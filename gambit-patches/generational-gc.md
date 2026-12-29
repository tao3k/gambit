# Generational collection on a single processor

This experiment isolates the generational collector from
[Guangtao’s work on Gambit](https://github.com/tao3k/gambit/pull/16)
at [f26cbf3d](https://github.com/tao3k/gambit/commit/f26cbf3d9f00dd62e117df5f32467865760296bc).
It runs the existing Gerbil fork with one processor in one VM. Collection
stops that processor. The scheduler, compiler and I/O system stay on
`gerbil-patches`. The concurrent marker, SMP coordination and local allocation
buffers are outside this experiment.

## Building and checking

Add `--enable-generational-gc` to the Gambit configure command in a fresh
build tree. The option defaults to off. Configure rejects combinations with
SMP, multiple VMs or multiple-threaded VMs. The runtime layout and generated
stores depend on the configured header. Compile all native code, including
dynamically loaded modules, against that same header. Keep stock and
experimental load paths separate.

With a configured Gambit build containing gsi and gsc, run

```sh
gambit-patches/test-generational-gc.sh
```

The optional first argument names another configured build directory. The
test retains newly allocated values through mutations of old objects, then
checks them after nursery and full collections in interpreted, compiled
and dynamically loaded code. The scheduler test ages 64 threads and checks
8,192 messages and replies with a small nursery and again with a heap cap.
A separate native test compiles an unchecked structure store with the
scheduler flag. Its only reference to a young pair is in a slot at least
4 KiB beyond the start of an old still structure.
A C test covers every header tag as the barrier changes modes, including
the dormant evacuation tracking path.

The overflow test runs with a 24 MiB heap cap.
It catches heap overflow from a growing list and an oversized vector,
drops the retained data and checks that allocation can resume.

## How a collection works

The entry point is in `lib/_mem/collection-round.inc.c`. The ordinary allocator
uses Eden. During a minor collection the collector scans roots, the stack
and remembered old-to-young edges. It copies reachable young objects and
leaves mature objects in place. The survivor policy can promote immediately
or keep a band of young objects for another collection. The band is useful
when many objects live just long enough to outlast their first collection.
See `generational-minor.inc.c` and `generational-survivor.inc.c`.

An explicit collection, a pending still allocation that needs GC, a shortage
of promotion space or reaching the mature section threshold can trigger a
full collection. A full collection copies the reachable movable graph and
sweeps still objects. Each movable section reserves the opposite half for
copying. The experiment retains some of the original Immix accounting and
policy code, but does not select an Immix major collection.

## Bounded heaps

The collector budgets whole sections against `-:h`. A partly occupied
mature or survivor section still owns its copying half. After sealing the
live sections and stack, the runtime needs a fresh Eden section and space
to run the heap-overflow handler. If a minor collection cannot leave that
space, the collector first retries with a full collection to reclaim dead
mature objects. If the full collection also falls short, the runtime
releases part of the reserve and raises a heap-overflow exception.

The minimum depends on section size, word size and the exception reserve.
On the current 64-bit build the initial budget needs at least five sections.
A 4 MiB cap fails at startup. Live still objects also count against the cap.

## Nursery sizing

The heap minimum (`-:m`) covers the whole heap. A program can have a large
heap and still collect frequently if most of it holds long-lived objects.
The nursery floor (`-:n` or `-:nursery=`) reserves room for new allocations
after an automatic collection. The collector can grow Eden above this floor.
It rounds to sections and budgets a second half for copying, so 8 MiB of
usable Eden takes roughly 16 MiB of section space.

| Runtime options | Whole-heap minimum | Usable Eden floor |
|---|---|---|
| Defaults | Automatic | 8 MiB |
| `-:m128M` | 128 MiB | 8 MiB |
| `-:m128M,n16M` | 128 MiB | 16 MiB |
| `-:nursery=4096K` | Automatic | 4 MiB |
| `-:m128M,n0` | 128 MiB | Disabled |

The floor applies after automatic collection. Startup and explicit
contractions can use less space. An explicit heap cap (`-:h`), live ratio
(`-:l`) or positive `GAMBIT_GC_PAUSE_US` retains its existing policy and
bypasses this floor. A zero nursery setting disables this reservation and
its stable-live-set growth rule. It leaves generational collection enabled.
The legacy collector accepts the same options and ignores the nursery size.

For long-running workloads, full collections give us a better estimate
of live data than the amount left in mature sections after a minor GC.
When an automatic full collection confirms the previous live size within
10%, the experimental policy budgets two live sets of usable Eden, plus
copying space, rounded to sections. The hardware soft cap limits this
additional allowance. The configured floor still applies on small heaps.

The extra allowance is inactive while the collector sees high survival
or needs a survivor band. A change outside the 10% band, forced collection,
overflow retry or pending still allocation resets the confirmation count.
The usual contraction rules govern when the heap actually shrinks.

## Stores

Generated pointer stores use a software write barrier in `include/gambit.h.in`.
The common path skips immediates and recognizes writes to the current
allocation area, cached dirty cards and a cached still object. The slow
path in `lib/_mem/write-barrier.inc.c` records work for the next minor
collection. A card covers 64 words. Bulk moves need range coverage and
compare-and-swap can conservatively dirty a card even when it fails.

Only the scheduler in `_thread.c` uses `___GC_SCHEDULER`. In a
single-VM, single-processor build its unchecked structure stores mark
the page containing the destination slot. The store sets one byte in
a 512 KiB table without reading the incoming value's header. Each byte
covers 4 KiB and repeats every 2 GiB of virtual address space. Collisions
can add scanning work. Every matching page sees the mark before it is
cleared.

Before a minor collection snapshots the dirty cards, the collector
skips an empty table and checks the address ranges of the remaining
sections. It marks overlapping cards in mature and stationary survivor
sections. The collector partitions survivors before this step. It copies
and traces live objects from the oldest cohort (role 6). Younger cohorts
stay in place (role 7) and need the card marks.

Still structures can also hold scheduler fields. Promotion groups them
at the front of the mature still list. A single pointer records the last
structure, so inserting either kind of object takes constant time. A full
sweep rebuilds the group and its boundary. The scheduler flush walks only
this prefix, checking all pages covered by each structure until it finds
a hit. One hit queues the whole structure. An unrelated still byte buffer
does not add another object to this walk.

The page shortcut cannot preserve overwritten references during concurrent
marking or record incoming references during evacuation tracking. At setup
and before resuming the mutator the UP collector rejects incompatible
barrier modes, even with heap verification off.

Other single-slot stores in the scheduler can skip the destination
lookup for mature movable or permanent values. The mask for that
optimization is zero during snapshot marking, evacuation tracking
or SMP. Raw stack addresses, bulk writes and atomic updates keep their
own paths.

Still vectors with at least 1,024 slots reserve a bitmap after the Scheme
body, charged to the heap. Each bit covers one address-aligned 64-word
card. An ordinary minor collection scans the marked ranges and keeps
cards pointing into survivor space. The bitmap is indexed backwards
from the allocation end so a shrink leaves the remaining bits in place.
The scanner clips both boundary cards to the current vector length.

The barrier switches to whole-object tracking after roughly one eighth
of the cards have been dirtied in an interval, or for a comparably wide
bulk move. This threshold is experimental. The whole-object cache must
never suppress writes to a partially tracked vector. Evacuation scans
the entire body to repair mature pointers. GC hash tables still need
their own key, value and weak-reference processing.

Use the ordinary mutators in C, including `___SETCDR`, `___VECTORSET` and
`___UNCHECKEDSTRUCTURESET`. They obtain the processor state through
`___PSTATE` when the generational collector is enabled. With the stock
collector they expand to plain assignments.

For fields without a dedicated mutator, use `___FIELD_SET(type,obj,i,val)`
with the same C word index as `___FIELD`, or `___NAMED_FIELD_SET(field,obj,val)`
with a field accessor such as `___SOCKET_INFO_ADDRESS_FIELD`. Assigning
directly through `___FIELD` bypasses the barrier and can hide a young
object from the next minor collection. Bulk copies still require an
explicit range barrier. Use `___CONTINUATIONFRAMESET` for continuation
frames because a raw stack pointer can pass the immediate-value test.

Minor collections do not trace the entire mature generation. A weak
reference to a mature object can therefore remain live until the next
full collection. The same applies to the eligibility of a will whose
testator is mature.

## Diagnostics

* `GAMBIT_GC_VERIFY=1` enables structural checks. Level 2 also checks internal
  indexes, object headers and barrier state.
* `GAMBIT_GC_TRACE=1` prints the collection kind and section counts during
  setup. Those counts precede marking. In particular a full collection
  resets the mature count before printing it.
* `-:d5,-n,tn` prints Gambit’s collection reports. Measure throughput in
  separate runs with tracing and verification disabled.

The stock collector counts both copying halves in its movable occupancy.
The experiment counts mature and survivor storage once and the stack twice.
Minor collections can retain unreachable mature objects until the next
full collection. Compare resident memory separately and use full collections
to estimate the live set.

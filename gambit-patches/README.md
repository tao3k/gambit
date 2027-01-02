# Our fixes for Gambit

This branch carries changes for Gerbil. The table tracks fixes submitted to
Gambit and the changes we maintain in this fork.

The [experimental generational collector](generational-gc.md) is available
with `--enable-generational-gc` on a single processor in a single VM.
The default collector is unchanged. Switching collectors requires a clean
build of Gambit and all native modules, including dynamically loaded code.

| Commit | Change | Upstream |
|---|---|---|
| [`aac2800b`](https://git.cons.io/mighty-gerbils/gambit/commit/aac2800ba03e4909b124e2a1962be70672ec2f54) | [js] Make flexpt return 1 in the same special cases as pow in C | [#1075](https://github.com/gambit/gambit/pull/1075) (merged) |
| [`7e1dc81e`](https://git.cons.io/mighty-gerbils/gambit/commit/7e1dc81eb943e14a8941e12b7e4de9b0dcdc2503) | [js] Don't overflow the JavaScript stack when a deep recursion returns | [#1078](https://github.com/gambit/gambit/pull/1078) |
| [`61d84451`](https://git.cons.io/mighty-gerbils/gambit/commit/61d844518225d0985a12776f3c82a96febe6c7d0) | [js] Fix the decoding of 4-byte UTF-8 and of u8vector ports | [#1077](https://github.com/gambit/gambit/pull/1077) |
| [`bd66b3ae`](https://git.cons.io/mighty-gerbils/gambit/commit/bd66b3ae05c99b84e55aec0524ae449f439c4787) | Count the largest flonum as finite on the universal targets | merged as [`4daa37ef`](https://github.com/gambit/gambit/commit/4daa37ef747e4b5baed976a4d29f3bf96aa7c185) |
| [`cdd19d54`](https://git.cons.io/mighty-gerbils/gambit/commit/cdd19d54f7d6eb57d79441daa81314ea697fd9f7) | Accept any number of arguments in inlined fxmax, fxmin, flmax and flmin | no PR yet |
| [`66dc01e9`](https://git.cons.io/mighty-gerbils/gambit/commit/66dc01e94465a2043992a65198c389d62e1a8c59) | Use typed arrays for the constants that are homogeneous vectors | no PR yet |
| [`ad45308e`](https://git.cons.io/mighty-gerbils/gambit/commit/ad45308e2ce3f10b30acfc7ffb0fb78b653a06ec) | [js] Intern the symbol and the keyword named `__proto__` | no PR yet |
| [`e6e1cf1d`](https://git.cons.io/mighty-gerbils/gambit/commit/e6e1cf1da5ea296b01a8b60162067ad94a1e87a5) | Define ##fast-call on the universal targets | [#1076](https://github.com/gambit/gambit/pull/1076) (closed) |
| [`146d94a8`](https://git.cons.io/mighty-gerbils/gambit/commit/146d94a855aa76ef5140f39731579960eb0e5e4d) | Check the type of the index in safe vector accesses on the universal targets | no PR yet |
| [`aa4af260`](https://git.cons.io/mighty-gerbils/gambit/commit/aa4af260aca8c03151f99899ddf0506c9f4155cb) | Return the old value from vector-inc! on the universal targets | no PR yet |
| [`82936c2c`](https://git.cons.io/mighty-gerbils/gambit/commit/82936c2c0a3f6af986668eed6b6e63c7c2865f2f) | [js, python] Put a number in parentheses before a member access | no PR yet |
| [`dc2ee68d`](https://git.cons.io/mighty-gerbils/gambit/commit/dc2ee68d97deea09f238efa0e45cd425d7a33c11) | Define the portable procedures of _kernel.scm on all targets | no PR yet |
| [`e7ef6bfd`](https://git.cons.io/mighty-gerbils/gambit/commit/e7ef6bfd3bc0956727be9d9acc566f40f07a545e) | [js] Support file times, and closing an event queue | no PR yet |
| [`371ba3b8`](https://git.cons.io/mighty-gerbils/gambit/commit/371ba3b871428f08df599558b12d78865f376fd6) | [js] Preempt threads in compiled code, and do not sleep in interpreted code | no PR yet |
| [`87e8cdce`](https://git.cons.io/mighty-gerbils/gambit/commit/87e8cdce32f1e6333a3dba4389512c348710de23) | [js] Move the elements of vectors without a Scheme loop | no PR yet |
| [`8e6fa11c`](https://git.cons.io/mighty-gerbils/gambit/commit/8e6fa11ca0775d62b1667254b9d7c79768d8d3b0) | Convert whole flonums to exact integers faster | [#1079](https://github.com/gambit/gambit/pull/1079) (merged) |
| [`9972e5ad`](https://git.cons.io/mighty-gerbils/gambit/commit/9972e5add3593a4444708af775db84c3cb8d7965) | Use named constants in the fast path of ##flonum->exact | [#1081](https://github.com/gambit/gambit/pull/1081) (closed) |
| [`867d6769`](https://git.cons.io/mighty-gerbils/gambit/commit/867d6769b1554cd8c187407e9ca8036be5567063) | Implement ##structure-instance-of? in the universal backend | [#1080](https://github.com/gambit/gambit/pull/1080) |
| [`4f3b1963`](https://git.cons.io/mighty-gerbils/gambit/commit/4f3b1963ef1b16639358e2f7a8b8280047bef480) | Use GCC `preserve_none` for Scheme hosts on x86-64 and AArch64 Linux | Gerbil fork only |
| [`58d3bf7d`](https://git.cons.io/mighty-gerbils/gambit/commit/58d3bf7d635a742143a0342ee76e74c446d806ac) | Add the `#!missing-argument` special object | Gerbil fork only |
| [`35d81919`](https://git.cons.io/mighty-gerbils/gambit/commit/35d81919d3e17f54e302c2c6707301b501c2817a) | [js] Read more JavaScript in SIX: objects, arrow functions, `??`, `?.`, spread, regular expressions and template literals; with [`04e456e4`](https://git.cons.io/mighty-gerbils/gambit/commit/20c242fb), `a?.5:b` is `a ? .5 : b` | [#1082](https://github.com/gambit/gambit/pull/1082) |
| [`545a84c1`](https://git.cons.io/mighty-gerbils/gambit/commit/545a84c1aeb2e7f8c5c8fd25fd4217a7590323f4) | [js] SIX: a lone `\` escapes to Scheme and a backquote opens a template literal; `##six-escape-to-scheme` set to `` #\` `` gives the old syntax | [#1082](https://github.com/gambit/gambit/pull/1082), as asked in its review |
| [`9ae782f6`](https://git.cons.io/mighty-gerbils/gambit/commit/9ae782f66fc7eeee95364f846448153042edb288) | Preserve inherited CPU affinity in single-threaded VMs and their child processes | Gerbil fork only |
| [#15](https://git.cons.io/mighty-gerbils/gambit/pulls/15) | Synchronize the heap pointer around C calls that can trigger GC when passing hot state in registers | Gerbil fork only |
| [`2503463f`](https://git.cons.io/mighty-gerbils/gambit/commit/2503463f0860ec5c9206ba0a021edf0b693421f9) | Use `-mpc64` only on 32-bit x86, so the x87 stays in extended precision on x86-64 (musl's `strtod` and `printf` need it) | no PR yet |
| [Split C entries](#split-c-entries) | Give externally reachable GVM labels their own C entry points with `gsc -c-entries` | Gerbil fork only |
| [Entry wrappers](#split-c-entries) | Preserve proper tail calls through split and grouped C entries at `-O0` | Gerbil fork only |
| [#20](https://git.cons.io/mighty-gerbils/gambit/pulls/20) | Run the host code of an `##inline-host-expression` whose value is not used, on the universal targets | no PR yet |
| [Entries named `~`](#deleting-entries-with-a-tilde) | Don't delete the home directory when `delete-file-or-directory` finds an entry named `~` | [#1086](https://github.com/gambit/gambit/pull/1086) |
| [End of program](#testing-the-end-of-a-program) | [js, python] Force the output of stdout and stderr when a program ends without calling `exit` | no PR yet |
| [File timestamps](#file-timestamps) | Preserve subsecond access, modification and change times in POSIX file-info | Gerbil fork only |
| [Raw descriptor ownership](test-raw-ownership.sh) | Leave the descriptor open for the caller when allocating the Scheme wrapper fails | Gerbil fork only |
| [Releasing a raw descriptor](test-raw-release.sh) | `##os-device-release-fd!` gives the descriptor of a device back to the caller when making its port fails | Gerbil fork only |
| [#26](https://git.cons.io/mighty-gerbils/gambit/pulls/26) | Add a new top-level macro without copying the environment, which interpreted code kept alive | no PR yet |
| [`c7336750`](https://git.cons.io/mighty-gerbils/gambit/commit/c73367504afc57f02b5e0347e98cf2db07b03857) | Report the failure of the C compiler on Windows: [`gambuild-C.bat`](#small-faults-on-windows) always exited with 0 | no PR yet |
| [`73224ae9`](https://git.cons.io/mighty-gerbils/gambit/commit/73224ae96760d0ec941ab564dbc26482b54f1602) | Pass empty arguments, and arguments with a tab, to [processes on Windows](#small-faults-on-windows) | no PR yet |
| [`928c5aa5`](https://git.cons.io/mighty-gerbils/gambit/commit/928c5aa540ef905f447bf2c8287f69adf168501f) | End processes with [`##os-device-process-signal`](#small-faults-on-windows) on Windows | Gerbil fork only |
| [Characters above U+FFFF](#characters-above-uffff) | Don't damage them in the arguments of a program, and on Windows in the environment and the names of files | no PR yet |
| [Split UTF-16 characters](#characters-above-uffff-in-utf-16) | Wait for the second half of a UTF-16 surrogate pair | no PR yet |
| [Windows console](#characters-above-uffff-in-utf-16) | Write and read all characters on a Windows console | no PR yet |
| [Replacing an open file](#replacing-an-open-file-on-windows) | Let `rename-file` replace a file on Windows while a process has it open | no PR yet |
| [C UTF-8 results](#c-utf-8-results) | Preserve the suffix after malformed bytes in UTF-8 strings returned from C | Gerbil fork only |
| [I/O waiters](#io-waiters) | Grow the scheduler's scratch arrays for large wait sets | Gerbil fork only |
| [epoll in js](#waiting-for-devices-with-epoll) | [js] Keep epoll off on the universal targets: since it came, a program in js stopped at its start | Gerbil fork only |
| [Host ABI & switch dispatch](#testing-the-scheme-host-calling-convention) | Unify GCC 16+ and LLVM Clang `preserve_none` 9-register host ABI with zero-`indirectbr` C switch dispatch | Gerbil fork only |
| [Single-pass C11 dispatch](#single-pass-c11-dispatch) | Emit acyclic centralized-trampoline C11 switch dispatch and `__MIRC__` guards under `--disable-trust-c-tco` | Gerbil fork only |

When you add a fix, commit it with its tests, and then add it to this table. When Gambit merges one,
write that here too: the next merge of upstream may conflict with our version, and then upstream's
is the one to keep.

## Split C entries

With multiple hosts, several Scheme entry points can share a C function.
A call or return then has to dispatch on the Scheme program counter inside
that function. With `gsc -c-entries`, each externally reachable label of a
small procedure gets a C function that supplies a constant entry index.
Inlining lets the C compiler eliminate the dispatch. Local branches stay
inside the function.

The ordinary entry still checks arity. Known fixed-arity calls within the
module can jump straight to the fixed entry. Separately compiled callers
continue to use the original host symbol and the INTRO record for fixed
calls. Closures retain their environments and saved continuations retain
their frame and GC information. Modules compiled with and without this
option can call each other in the same build.

The option requires multiple hosts, `--enable-trust-c-tco`, a host
convention that passes the PC as an argument and a C compiler with the
`musttail` statement attribute. Single-host modules keep their usual
layout. If a module exceeds `___SINGLE_HOST_LIMIT` and falls back to
multiple hosts, the entry option applies.

Configure Gambit with `--enable-c-entries=32` to make this the default
for the installed compiler. A plain `--enable-c-entries` chooses 16.
Standalone Gambit leaves the option off unless requested. A bootstrap
compiler with a reduced register convention, or a compiler built without
the necessary tail call support, keeps the ordinary dispatch.

Use `gsc -c-entries` to opt in for a compilation and `gsc -no-c-entries`
to opt out. On an enabled compilation, `-c-entry-limit N` overrides the
configured limit. The limit counts externally reachable labels per outer
GVM procedure, including the main entry, nested lambdas, continuations
and poll returns. Ordinary local branch targets do not count. Procedures
above the limit share one body and dispatch on the entry index. Zero
removes the limit. A shared loop can end up in many copies of the body,
increasing code size and C compilation time.

Both split and grouped entries call the inline body through
`___TAIL_CALL_VOID`. GCC 16.2 can lose the body's `musttail` guarantee
when it inlines the body into an ordinary call. At `-O0`, a long chain
of Scheme tail calls can then exhaust the C stack.

From a configured build directory, run `./gambit-patches/test-c-entries.sh`
to check mixed calls, forced splitting, grouping and the single-host limit.
Pass the expected default as an argument (`off` or a number) to check
the configuration and command-line overrides too.

## Testing the Scheme host calling convention

With `--enable-trust-c-tco`, configure probes GCC 16+ and LLVM Clang for
9-parameter `preserve_none` + `musttail` host calls on 64-bit x86 and
AArch64 (Linux and macOS). Check the result with
`grep '^CONF_PRESERVE_NONE=' config.log`. A value of `1` selects the
9-register convention (`___ps`, `___pc`, `___fp`, `___r0`–`___r4`, `___hp`)
in multi-host mode and defaults Clang and multi-host `preserve_none`
builds to standard C `switch` dispatch (`___NOT_USE_LABEL_VALUES`),
avoiding `indirectbr`/`blockaddress` CFG blowup while supporting fixed-arity
`___FIXED_ENTRY` dispatch across both single-host and multi-host modules.
For a control build, set `gambit_cv_host_preserve_none=no` in the
environment before configuring.

Use separate clean builds for the comparison. The runtime, executables
and dynamically loaded modules must agree on the calling convention.
After building, run `./gambit-patches/test-host-abi.sh` and
`./gambit-patches/test-c-entries.sh` from the Gambit source root to
exercise calls between single, multiple, and split-entry hosts.

The memory tests (`make -C tests test7`) include a forced collection
inside a `c-lambda` call (`tests/c-lambda-gc.scm`). The wrapper must
synchronize all hot host-parameter registers and reload the heap pointer
before returning to Scheme. Rebuild the runtime and native modules after
updating the C interface header.

## Single-pass C11 dispatch

With `--disable-trust-c-tco` in multiple-host mode, host functions now
exit forward through `___jumpext:` instead of looping back to
`goto ___jump;`, eliminating cyclic switch CFGs and GNU-only constructs
(`__MIRC__` guards for builtins and C11 union bit-casts). Generated C
contains zero `indirectbr`, `blockaddress`, `preserve_none`, or `musttail`
annotations, keeping host functions directly eligible for single-pass
backends (`MIR`/`c2mir`, `TPDE-LLVM`, and LLVM `-direct-codegen`).

From a Gambit build configured with `--disable-trust-c-tco`, run
`./gambit-patches/test-single-pass-c11.sh`.

## Testing CPU affinity

On Linux, run `./gambit-patches/test-thread-affinity.sh` from the root of
a single-threaded Gambit build. It checks that both `gsi` and a command
launched with `shell-command` inherit the launcher's CPU mask. It repeats
the check with `taskset` restricting execution to one allowed CPU.

## Testing an unused ##inline-host-expression

`##inline-host-expression` has side effects, but the universal backend
dropped its host code when the value was not used, so
`(begin (##inline-host-expression "globalThis.x = 1") (void))` did nothing.
The primitive now tells the backend to emit its code as a statement. The
other primitives with side effects already emit their effect as statements
and return a value, which stays dropped when unused.

JavaScript wraps the discarded expression in parentheses so an anonymous
function or an object literal still parses as an expression.

From the root of a Gambit build, run `make _gambit.js` to prepare the
runtime for Node, then run `./gambit-patches/test-inline-host-expression.sh`. It compiles with
`-target js`, checks that the host code is emitted and that an unused
`##fx+` is not, and runs the program with node if it is installed.
`make ut-js` runs `tests/unit-tests/15-misc/inline_host_expression.scm`.

## C UTF-8 results

When converting a NUL-terminated UTF-8 string from C to Scheme, replace
each malformed byte with U+FFFD and resume at the next byte. Previously
a decoding error looked like the end of the string. The length and copy
passes now use the same decoder, without a shared repair buffer. The
low-level decoder used by other parts of the runtime is unchanged.

Run test 7 in the C test suite for the foreign result cases in
`tests/c-lambda-utf8.scm`.

## File timestamps

Two writes of the same size within a second can look identical to a file
cache when the runtime discards fractional seconds. Configure checks for
the POSIX and BSD timestamp fields on the stat structure used by the build.
Older systems without either layout keep whole-second timestamps.

On a filesystem with subsecond timestamps, run
`./gambit-patches/test-file-times.sh` from the build directory. It sets
two distinct modification times in one second and checks both readings.

## Testing the end of a program

A program compiled to C runs `##exit-cleanup` after its last module, which
forces the output of the predefined ports. The universal targets only did
that in `exit`, so `(display "x")` as a whole program printed nothing.
They now have the same default `##main` as C.

From the root of a Gambit build, run `make _gambit.js` and then
`./gambit-patches/test-js-end-of-program.sh`. It needs node. `make ut-js`
can't check this, because it adds a call to `##exit` to each test.

## Testing x87 precision

On x86-64, run `./gambit-patches/test-x87-precision.sh` from the root of a
Gambit build. It compiles a program that reads the x87 control word and
calls the C library's `strtod`. With `-mpc64` the program starts in double
precision, and musl's `strtod("0.1")` returns 0.099999999999994316.

## Deleting entries with a tilde

`(delete-file-or-directory dir #t)` called `path-expand` on the name of each
entry, so an entry named `~` deleted the content of the home directory, and
`~~` the content of the installation directory. The names are now appended to
the path of the directory as they are. The path given by the caller still
expands `~`.

`make ut` runs `tests/unit-tests/12-os/delete_file_or_directory.scm`. The
test sets `HOME` to a temporary directory, and it doesn't try `~~` if an
earlier check failed. Run it in a container if you test a Gambit that lacks
the fix.

## Small faults on Windows

These are three separate changes. The first two apply to upstream's master.

`gambuild-C.bat` kept the exit status of the C compiler, but ended with
`exit /b 0`. So `gsc` exited with 0 when the C compiler or `pkg-config`
failed, and the object file was missing. It now ends with that status.
`tests/unit-tests/12-os/c_compiler_status.scm` compiles C code with an
`#error` as an object file, a dynamic file and a program.

A process on Windows gets one command line, which it splits by itself. An
argument was only quoted if it had a space, a quote or a trailing backslash.
An empty argument disappeared, so the next one took its place, and a tab
split an argument in two. Both are quoted now, and newlines too. Quotes and
the backslashes before them were already right. This holds for programs that
split their command line like the C library of Microsoft. `cmd` and batch
files have rules of their own, which Gambit doesn't follow.
`tests/unit-tests/12-os/process_arguments.scm` starts `gsi` with arguments of
each kind and compares what it gets.

`##os-device-process-signal`, which only this fork has, returned an
unimplemented error on Windows. Windows has no signals, so:

- 0 checks the process, without ending it;
- 9 (`SIGKILL`) and 15 (`SIGTERM`) end it at once. It can't clean up, and
  the processes it has started go on;
- the others return `-EINVAL`, `SIGCONT` too;
- a process that has ended isn't an error, as on POSIX.

The exit code of a process ended this way is 128 plus the signal, for other
programs that wait for it. In Gambit its status is the number of the signal,
as from `waitpid`. `tests/unit-tests/12-os/process_signal.scm` checks this on
all systems.

`make ut` in `tests` runs all three. To run one, with `X` for its name:

    cd tests
    ../gsi/gsi -:~~bin=../bin,~~lib=../lib,~~include=../include -f unit-tests/12-os/X.scm

The third one needs a bootstrapped Gambit (`make bootstrap`, `make bootclean`,
twice, then `make core`, as in Gerbil's `build.sh`). The C files in the
repository are older than `_io.scm`, and a first `make core` uses them as they
are.

## Characters above U+FFFF

Gambit handled the 16 bit strings of the operating system as UCS-2, which
has no characters above U+FFFF. With `LANG=C.UTF-8`, `gsi` got the argument
`😀` (U+1F600) as U+F600, and U+10000 ended an argument. On Windows such a
character became two surrogates in the arguments, the environment and the
names of files, and a file with that name couldn't be opened from its real
name.

They are UTF-16 now. `UCS-2-string` and `wchar_t-string` of the C interface
don't change.

Windows also allows a surrogate without its pair, which isn't a character:

- a program with such an argument stops with a message;
- listing a directory with such a name raises an exception, and so does
  `get-environment-variables` with such a variable. The other files and
  variables can still be used by name;
- such a name can't be opened, renamed or deleted, which was possible before.

The name isn't replaced with U+FFFD in a list, because a file with that name
can exist too, and a program would then change the wrong file.

`make ut` runs `tests/unit-tests/12-os/unicode_above_bmp.scm`. It can't make
a name with a surrogate alone. A C program did that for the test of the lists.

## Characters above U+FFFF in UTF-16

UTF-16 has two units for a character above U+FFFF, such as an emoji. When a
port got the first unit alone, reading raised an error instead of waiting
for the second. This is for all systems, and `make ut` runs
`tests/unit-tests/09-io/split_char.scm` for it. An input that ends after the
first unit is still an error.

On a Windows console:

- Output was UCS-2, so writing such a character raised an error, "Can't
  convert to C char-string". It is UTF-16 now, as the wide functions of
  Windows have it.
- Input dropped each character that isn't on the keyboard, such as `→`.
  Windows sends it with the release of the Alt key, and releases were
  ignored.

There is no unit test for the console, as Gambit can't start a program with
a console of its own on Windows. To see it, type or paste such a character
in `gsi`.

## Replacing an open file on Windows

`rename-file` replaces the target unless its third argument is `#f`. On
Windows it called `MoveFileEx`, which can't replace a file that a process
has open. It fails with "Permission denied", even when the process only
reads the file and shares its deletion, as Gambit does. So a program that
writes a new version under a temporary name and renames it failed whenever
another one was reading.

When it may replace the target, it now tries the rename with POSIX semantics
first, which Windows 10 (1607) and later have on NTFS. Readers keep the file
that they opened. If that fails, `MoveFileEx` is called as before: for
another file system, another volume, or an older Windows.

Two cases still fail, and leave the target as it was: a file that a program
opened without sharing its deletion, as `fopen` of the C library does, and
an object file that is loaded. When several processes replace the same file
all the time, a reader can now and then get an error as it opens the file.

`make ut` runs `tests/unit-tests/12-os/rename_file.scm`.

## I/O waiters

The select and poll schedulers used to report every waiter past 8,191 as
ready and retry immediately. A server with many idle connections could
keep an entire core busy. The scheduler now grows its temporary storage
when the stack arrays fill. The common path still avoids allocation.

Run `gambit-patches/test-condvar-overflow.sh` from a POSIX Gambit build
with one processor and epoll disabled. It checks that 10,000 waiters on
an empty pipe stay asleep until a write wakes them all.

## Waiting for devices with epoll

`-:epoll=yes`, or `(##io-epoll-set! #t)` in a program, on Linux and with the
scheduler for one processor. It is off by default, and nothing changes then.

With `select` each wait costs more the more threads are waiting for a device:
the kernel looks at each file descriptor, and the runtime system goes through
its list of I/O condition variables several times, in C and in Scheme. With more
of them than its arrays on the stack hold it also allocates memory at each wait.

With epoll the kernel keeps the set of file descriptors, and the condition
variables of sockets and raw devices are visited only when they are ready.
Those of other devices (pipes, processes, files, terminals, connections that
aren't made yet) are visited at each wait, as before. The comment at the
beginning of the code in `lib/os_io.c` has the design.

A file descriptor of an open port that is closed, or replaced with `dup2`, by
other code than the runtime system isn't noticed. With `select` a closed one
was an error.

The other targets have no epoll: in js, `##os-epoll-state` is always 0 and
`##io-epoll-set!` returns `#f`. Without these each program in js stopped at
its start, in the first wait for devices; `test-js-end-of-program.sh` shows
it.

`tests/unit-tests/11-network/epoll.scm` runs with and without it, and changes
from one to the other while threads wait. To run all tests with it, set
`GAMBOPT=epoll=yes`.

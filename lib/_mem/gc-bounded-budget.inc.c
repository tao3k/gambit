/*---------------------------------------------------------------------------*/

/*
 * Unified Bounded-Heap Budget & Continuity Algebra.
 *
 * Replaces scattered binary `max_heap != 0` emergency switches with a single
 * headroom-continuous budget abstraction parameterized by the canonical
 * movable section cap `cap_secs`:
 *   1. Budget Safety: on-demand splicing, `FULL_COMPACT`, full-span Eden,
 *      local nursery/PLAB, and young runway strictly respect `cap_secs`.
 *   2. Continuity: whenever remaining budget headroom satisfies the safety
 *      precondition, bounded behavior is identical to `max_heap == 0`.
 *   3. Monotonicity: increasing `cap_secs` never disables a gate or shrinks
 *      runway (eliminating non-monotonic `Heap overflow` and GC-count cliffs).
 */

#ifndef ___GC_BOUNDED_BUDGET_INC
#define ___GC_BOUNDED_BUDGET_INC

/*
 * Canonical section cap derived from `max_heap` (bytes) and live `still_words`.
 * Returns `0` when `max_heap == 0` (unbounded) OR when `still_words` already
 * consumes `max_heap` (caller pairs with `max_heap == 0` to distinguish).
 */
static inline int gc_policy_heap_cap_sections
   ___P((___SIZE_TS max_heap,
         ___SIZE_TS still_words),
        (max_heap,
         still_words)
___SIZE_TS max_heap;
___SIZE_TS still_words;)
{
  if (max_heap == 0)
    return 0;
  {
    ___SIZE_TS max_w = max_heap >> ___LWS;
    if (still_words >= max_w)
      return 0;
    {
      ___SIZE_TS avail = (max_w - still_words) / ___MSECTION_SIZE;
      return (avail > ___CAST(___SIZE_TS, 0x3fffffff))
             ? 0x3fffffff
             : ___CAST(int, avail);
    }
  }
}


/*
 * Unified On-Demand Copy To-Space Gate:
 *   - Unbounded (`max_heap == 0`): allows splicing fresh 1 MiB virgin sections
 *     on demand strictly for surviving objects.
 *   - Bounded (`max_heap > 0`): allows splicing smoothly up to `cap_secs`
 *     (`current_total_secs < cap_secs`), strictly forbidding allocation past
 *     `cap_secs` while preventing spurious `Heap overflow` with unused budget.
 */
static inline ___BOOL gc_policy_allow_ondemand_copy_tospace
   ___P((___SIZE_TS max_heap,
         ___BOOL has_custom_alloc,
         int gc_mode,
         int current_total_secs,
         int cap_secs),
        (max_heap,
         has_custom_alloc,
         gc_mode,
         current_total_secs,
         cap_secs)
___SIZE_TS max_heap;
___BOOL has_custom_alloc;
int gc_mode;
int current_total_secs;
int cap_secs;)
{
  if (has_custom_alloc)
    return 0;
  if (gc_mode != ___GC_MODE_FULL &&
      gc_mode != ___GC_MODE_MINOR &&
      gc_mode != ___GC_MODE_MINOR_EVAC &&
      gc_mode != ___GC_MODE_FULL_IMMIX)
    return 0;
  if (max_heap == 0)
    return 1;
  return (current_total_secs < cap_secs) ? 1 : 0;
}


/*
 * Exact Bounded `FULL_COMPACT` Word-Capacity Conservation Gate:
 *
 * Compacting Cheney GC (`___GC_MODE_FULL`) partitions all `total_secs` sections into:
 *   - `Q` full-span quarantined sections (`gc_full_span != 0`, 0 copy capacity),
 *   - `half_secs` non-virgin half-span sections (`gc_full_span == 0`, each holds
 *     `half_cap_words` words),
 *   - `virgin_secs` existing virgin-empty sections (`gc_gen == 0 && gc_full_span == 0 &&
 *     VIRGIN_EMPTY`), plus `V_splice = max(0, cap_secs - total_secs)` fresh on-demand
 *     virgin sections under `cap_secs` (`V_tot = virgin_secs + V_splice`).
 *
 * `prepare_msections` draws `np` stack sections from `half_secs` first (spilling into
 * `V_tot` only when `half_secs < np`) so virgin sections preserve full 128K copy capacity.
 * Admitted iff `half_secs + V_tot >= 2*np` (never sharing `stack_msection` in Tier 2) AND
 * `required_words <= V_promo * dest_v_cap + H_promo * half_cap_words`.
 */
static inline ___BOOL gc_policy_bounded_full_compact_safe
   ___P((___SIZE_TS max_heap,
         ___BOOL has_custom_alloc,
         int cap_secs,
         int total_secs,
         int half_secs,
         int virgin_secs,
         ___BOOL full_dest,
         ___SIZE_TS half_cap_words,
         ___SIZE_TS full_cap_words,
         ___SIZE_TS required_words,
         int np),
        (max_heap,
         has_custom_alloc,
         cap_secs,
         total_secs,
         half_secs,
         virgin_secs,
         full_dest,
         half_cap_words,
         full_cap_words,
         required_words,
         np)
___SIZE_TS max_heap;
___BOOL has_custom_alloc;
int cap_secs;
int total_secs;
int half_secs;
int virgin_secs;
___BOOL full_dest;
___SIZE_TS half_cap_words;
___SIZE_TS full_cap_words;
___SIZE_TS required_words;
int np;)
{
  int eff_np = (np > 0) ? np : 1;
  long long v_splice;
  long long v_tot;
  long long stacks_from_h;
  long long h_promo;
  long long v_promo;
  ___SIZE_TS dest_v_cap;
  if (has_custom_alloc)
    return 0;
  if (max_heap == 0)
    return 1;
  if (cap_secs <= 0 || total_secs < 0 || half_secs < 0 || virgin_secs < 0 ||
      half_cap_words == 0 || full_cap_words == 0)
    return 0;
  v_splice = (cap_secs > total_secs) ? (___CAST(long long, cap_secs) - ___CAST(long long, total_secs)) : 0;
  v_tot = ___CAST(long long, virgin_secs) + v_splice;
  if (___CAST(long long, half_secs) + v_tot < (___CAST(long long, eff_np) << 1))
    return 0;
  stacks_from_h = (half_secs < eff_np) ? ___CAST(long long, half_secs) : ___CAST(long long, eff_np);
  h_promo = ___CAST(long long, half_secs) - stacks_from_h;
  v_promo = v_tot - (___CAST(long long, eff_np) - stacks_from_h);
  if (v_promo < 0 || h_promo + v_promo < ___CAST(long long, eff_np))
    return 0;
  dest_v_cap = full_dest ? full_cap_words : half_cap_words;
  if (required_words == 0)
    return 1;
  {
    /* Exact 64-bit word-capacity check (zero division; cap_secs <= 0x3fffffff and
     * section capacity <= ___MSECTION_SIZE, so products stay < 2^48 << 2^64). */
    unsigned long long v_cap_w =
      ___CAST(unsigned long long, v_promo) * ___CAST(unsigned long long, dest_v_cap);
    unsigned long long h_cap_w =
      ___CAST(unsigned long long, h_promo) * ___CAST(unsigned long long, half_cap_words);
    return (___CAST(unsigned long long, required_words) <= v_cap_w + h_cap_w) ? 1 : 0;
  }
}


/*
 * Full-Span 1 MiB Mature / Survivor Section Gate:
 * Virgin mature/survivor sections pack 100% of 128K words whenever no custom
 * allocator is installed and (unbounded OR `cap_secs >= 4 * np + 4`).
 * Ultra-tiny bounded heaps (< 4*np + 4 sections) retain in-section half-flip.
 */
static inline ___BOOL gc_policy_allow_full_span_mature
   ___P((___SIZE_TS max_heap,
         ___BOOL has_custom_alloc,
         int cap_secs,
         int np),
        (max_heap,
         has_custom_alloc,
         cap_secs,
         np)
___SIZE_TS max_heap;
___BOOL has_custom_alloc;
int cap_secs;
int np;)
{
  int eff_np = (np > 0) ? np : 1;
  if (has_custom_alloc)
    return 0;
  if (max_heap == 0)
    return 1;
  return (cap_secs >= (eff_np << 2) + 4) ? 1 : 0;
}


/*
 * Full-Span 1 MiB Eden Allocation Gate:
 * Half-span Eden sections are self-financing (each provides 0.5 inactive half
 * for its own copying), whereas full-span Eden sections (`next_f = used + 1`)
 * and Survivor sections require untouched virgin splice sections below `cap_secs`:
 *   - `full_dest != 0`: `evac_reserve = next_f + surv_secs + (next_f >> 3)`
 *   - `full_dest == 0`: `evac_reserve = 2*next_f + 2*surv_secs` (half-span dest)
 * guaranteeing `V_splice = cap_secs - total_secs >= evac_reserve + 2*np + 2`.
 */
static inline ___BOOL gc_policy_allow_full_span_eden
   ___P((int processor_count,
         int mat_secs,
         int surv_secs,
         int used_full_eden,
         int total_secs,
         int l2_secs,
         ___SIZE_TS max_heap,
         ___BOOL has_custom_alloc,
         ___BOOL full_dest,
         int cap_secs),
        (processor_count,
         mat_secs,
         surv_secs,
         used_full_eden,
         total_secs,
         l2_secs,
         max_heap,
         has_custom_alloc,
         full_dest,
         cap_secs)
int processor_count;
int mat_secs;
int surv_secs;
int used_full_eden;
int total_secs;
int l2_secs;
___SIZE_TS max_heap;
___BOOL has_custom_alloc;
___BOOL full_dest;
int cap_secs;)
{
  int unit = (l2_secs > 0) ? l2_secs : 1;
  int eff_np = (processor_count > 0) ? processor_count : 1;
  int retained = mat_secs + surv_secs;
  int next_f = used_full_eden + 1;
  int evac_reserve;
  if (has_custom_alloc || retained < unit)
    return 0;
  if (max_heap == 0)
    return 1;
  if (mat_secs < 0 || surv_secs < 0 || used_full_eden < 0 || total_secs < 0 || cap_secs <= 0)
    return 0;
  evac_reserve = full_dest
                 ? (next_f + surv_secs + (next_f >> 3))
                 : ((next_f << 1) + (surv_secs << 1));
  return (total_secs + evac_reserve + (eff_np << 1) + 2 <= cap_secs)
         ? 1 : 0;
}


/*
 * Core-Private Local Nursery + Mature PLAB Continuity Gate:
 * Stays enabled under `max_heap > 0` whenever `cap_secs` provides comfortable
 * headroom above retained live sections (`cap >= 4*np + 4`, `cur_total <= cap`,
 * `retained + 2*np < cap`), smoothly yielding only under tight memory pressure.
 */
static inline ___BOOL gc_policy_allow_local_nursery_plab
   ___P((___SIZE_TS max_heap,
         ___BOOL has_custom_alloc,
         int retained_secs,
         int cur_total_secs,
         int cap_secs,
         int np),
        (max_heap,
         has_custom_alloc,
         retained_secs,
         cur_total_secs,
         cap_secs,
         np)
___SIZE_TS max_heap;
___BOOL has_custom_alloc;
int retained_secs;
int cur_total_secs;
int cap_secs;
int np;)
{
  int eff_np = (np > 0) ? np : 1;
  if (has_custom_alloc)
    return 0;
  if (max_heap == 0)
    return 1;
  if (cap_secs < (eff_np << 2) + 4)
    return 0;
  return (cur_total_secs <= cap_secs &&
          retained_secs + (eff_np << 1) < cap_secs &&
          (retained_secs + (eff_np << 1)) * 2 <= cap_secs) ? 1 : 0;
}


/*
 * Hardware-Parameterized & Decoupled Minimum Post-GC Young Runway:
 *   - Forced contraction: `0`.
 *   - Automatic GCs: `max(explicit_nursery_secs, retained >= l2 ? min(l2, retained/2) : 0)`,
 *     completely decoupled from `min_heap` (`-:m`) so large explicit `-:m` heaps
 *     never starve Eden as Mature grows.
 *   - Bounded (`max_heap > 0`): clamped smoothly to remaining budget
 *     `max(0, cap_secs - (retained_secs + min_proc_secs + reserve_secs))`.
 */
static inline int gc_policy_min_young_runway
   ___P((int retained_secs,
         int l2_secs,
         int explicit_nursery_secs,
         ___BOOL force_contract,
         ___SIZE_TS max_heap,
         int cap_secs,
         int min_proc_secs,
         int reserve_secs),
        (retained_secs,
         l2_secs,
         explicit_nursery_secs,
         force_contract,
         max_heap,
         cap_secs,
         min_proc_secs,
         reserve_secs)
int retained_secs;
int l2_secs;
int explicit_nursery_secs;
___BOOL force_contract;
___SIZE_TS max_heap;
int cap_secs;
int min_proc_secs;
int reserve_secs;)
{
  int unit = (l2_secs > 0) ? l2_secs : 1;
  int auto_raw = 0;
  int raw;
  if (force_contract)
    return 0;
  if (retained_secs >= unit)
    {
      int half = retained_secs >> 1;
      auto_raw = (half < unit) ? half : unit;
    }
  raw = (explicit_nursery_secs > auto_raw) ? explicit_nursery_secs : auto_raw;
  if (raw <= 0)
    return 0;
  if (max_heap == 0)
    return raw;
  {
    int base = retained_secs + min_proc_secs + reserve_secs;
    int rem = cap_secs - base;
    if (rem <= 0)
      return 0;
    return (raw < rem) ? raw : rem;
  }
}


/*
 * Maximum Bounded Survivor Band Capacity:
 * Every live Survivor section (`S`) requires `backing = full_dest ? 1 : 2`
 * unallocated virgin splice sections below `cap_secs` so `Minor`/`FULL_IMMIX`
 * can evacuate all `S` Survivors even under 100% live half-span Eden, plus
 * an Eden allocation runway.
 *   - Unbounded (`max_heap == 0`): unlimited (`0x3fffffff`).
 *   - Bounded (`max_heap > 0`): `headroom / (full_dest ? 3 : 4)` where
 *     `headroom = max(0, cap_secs - mat_secs - 2*np - 2)`.
 * Guarantees `M + S + backing*S + 2*np + 2 <= cap_secs` and monotonically
 * approaches unbounded capacity as `cap_secs` grows.
 */
static inline int gc_policy_max_survivor_sections
   ___P((___SIZE_TS max_heap,
         ___BOOL has_custom_alloc,
         int cap_secs,
         int mat_secs,
         ___BOOL full_dest,
         int np),
        (max_heap,
         has_custom_alloc,
         cap_secs,
         mat_secs,
         full_dest,
         np)
___SIZE_TS max_heap;
___BOOL has_custom_alloc;
int cap_secs;
int mat_secs;
___BOOL full_dest;
int np;)
{
  int eff_np = (np > 0) ? np : 1;
  int base;
  int headroom;
  int div;
  if (has_custom_alloc)
    return 0;
  if (max_heap == 0)
    return 0x3fffffff;
  if (cap_secs <= 0 || mat_secs < 0)
    return 0;
  base = mat_secs + (eff_np << 1) + 2;
  if (cap_secs <= base)
    return 0;
  headroom = cap_secs - base;
  div = full_dest ? 3 : 4;
  return headroom / div;
}


/*
 * Bounded Mutator Section Cap with Survivor Splice Reserve:
 * Under `max_heap > 0`, strictly conserves `surv_backing = full_dest ? surv_secs : 2*surv_secs`
 * unallocated virgin splice sections below `cap_secs` (`mut_cap + surv_backing <= cap_secs`)
 * so mutator Eden allocation never cannibalizes the To-Space required to evacuate
 * live Survivors on the next `Minor` or `FULL_IMMIX` GC.
 */
static inline int gc_policy_mutator_section_cap
   ___P((___SIZE_TS max_heap,
         int cap_secs,
         int mat_secs,
         int surv_secs,
         ___BOOL full_dest,
         int np),
        (max_heap,
         cap_secs,
         mat_secs,
         surv_secs,
         full_dest,
         np)
___SIZE_TS max_heap;
int cap_secs;
int mat_secs;
int surv_secs;
___BOOL full_dest;
int np;)
{
  int backing;
  (void)mat_secs;
  (void)np;
  if (max_heap == 0 || cap_secs <= 0)
    return cap_secs;
  if (surv_secs <= 0)
    return cap_secs;
  backing = full_dest ? surv_secs : (surv_secs << 1);
  return (cap_secs > backing) ? (cap_secs - backing) : 0;
}


/*
 * Work-Proportional Idle-Parked STW GC Worker Enlistment:
 * Waking sleeping OS threads (`idle_parked_`) via kernel futex/ulock and
 * synchronizing across lockstep STW barriers is profitable only when actual
 * STW collection work (`work_secs`) spans at least `2 * max(1, l2_secs)` per
 * worker. Dormant clean Mature sections are excluded during Minor GC.
 */
static inline int gc_policy_stw_enlist_idle_workers
   ___P((int work_secs,
         int l2_secs,
         int active_mutators,
         int avail_idle_parked),
        (work_secs,
         l2_secs,
         active_mutators,
         avail_idle_parked)
int work_secs;
int l2_secs;
int active_mutators;
int avail_idle_parked;)
{
  int unit = (l2_secs > 0) ? l2_secs : 1;
  int eff_active = (active_mutators > 0) ? active_mutators : 1;
  int desired;
  int extra;
  if (work_secs <= 0 || avail_idle_parked <= 0)
    return 0;
  desired = work_secs / (unit << 1);
  if (desired <= eff_active)
    return 0;
  extra = desired - eff_active;
  return (extra < avail_idle_parked) ? extra : avail_idle_parked;
}


/*
 * Blackburn-McKinley Stranded-Waste Immix Defragmentation Criterion:
 *
 * Partitions `sec_cap` into `live_words + hole_words + stranded_words`, where
 * `hole_words` are clean 64-word Immix lines already available for zero-copy
 * multi-hole cursor bump promotion and `stranded_words` are dead words trapped
 * inside partially-occupied 64-word lines:
 *   1. Clean-Hole Preservation: never destroys a clean recyclable hole section
 *      (`stranded_words * 4 < sec_cap`) unless extreme `< 12.5%`-live sparsity
 *      requires consolidating whole 1 MiB sections above `major_trigger_secs`.
 *   2. Sub-Line Fragmentation Evacuation: queues `gc_role = 2` whenever trapped
 *      sub-line waste dominates (`stranded_words * 2 >= sec_cap`, or `>= 33%`
 *      stranded with `< 50%` copy cost).
 *   3. Bounded-Heap Headroom Continuity: under tight `cap_secs` runway, queues
 *      evacuation for `>= 25%` stranded waste or `< 25%`-live sections so whole
 *      1 MiB virgin sections are recovered before `max_heap` exhaustion.
 */
static inline ___BOOL gc_policy_immix_should_evacuate_section
   ___P((___SIZE_TS sec_cap,
         ___SIZE_TS live_words,
         ___SIZE_TS hole_words,
         ___SIZE_TS max_heap,
         int mat_and_surv_secs,
         int major_trigger_secs,
         int cap_secs,
         int np),
        (sec_cap,
         live_words,
         hole_words,
         max_heap,
         mat_and_surv_secs,
         major_trigger_secs,
         cap_secs,
         np)
___SIZE_TS sec_cap;
___SIZE_TS live_words;
___SIZE_TS hole_words;
___SIZE_TS max_heap;
int mat_and_surv_secs;
int major_trigger_secs;
int cap_secs;
int np;)
{
  ___SIZE_TS usable;
  ___SIZE_TS stranded;
  int eff_np = (np > 0) ? np : 1;
  ___BOOL bounded_tight;

  if (live_words == 0 || sec_cap == 0 || live_words >= sec_cap)
    return 0;

  usable = live_words + hole_words;
  stranded = (sec_cap > usable) ? (sec_cap - usable) : 0;

  /* 1. Trapped sub-line waste dominates section capacity (`swiss` / 1-per-line). */
  if (stranded * 2 >= sec_cap)
    return 1;
  if (stranded * 3 >= sec_cap && live_words * 2 < sec_cap)
    return 1;

  /* 2. Bounded-heap pressure: reclaim trapped waste or consolidate sparse sections
   *    before runway under `cap_secs` runs out. */
  bounded_tight =
    (max_heap > 0 && cap_secs > 0 &&
     (mat_and_surv_secs + (eff_np << 2)) >= cap_secs);
  if (bounded_tight &&
      (stranded * 4 >= sec_cap ||
       (live_words * 4 < sec_cap && hole_words * 2 < sec_cap)))
    return 1;

  /* 3. Over-provisioned extreme sparse consolidation (>7:1 reclaim-to-copy ratio)
   *    to return whole 1 MiB sections for RSS contraction above trigger floor. */
  if (live_words * 8 < sec_cap &&
      major_trigger_secs > 0 &&
      mat_and_surv_secs > major_trigger_secs)
    return 1;

  return 0;
}


/*
 * Bounded-Heap Continuity Predicate for Immix Selective Evacuation:
 * Returns 1 ONLY when `max_heap > 0` AND remaining movable budget headroom is
 * genuinely tight (`cap_secs <= 0`, `retained + 4*np >= cap_secs`, or
 * `total_secs + mature_secs/8 + 4*np >= cap_secs`).
 * Under ample headroom, bounded behavior is identical to `max_heap == 0`,
 * preserving the normal `total_live_mature >> 3` reclaim threshold and 2-cycle
 * tracked inbound-RemSet deferral instead of triggering spurious full-heap
 * MINOR_EVAC scans after every Major cycle.
 */
static inline ___BOOL gc_policy_bounded_evac_tight_pressure
   ___P((___SIZE_TS max_heap,
         int cap_secs,
         int total_secs,
         int mature_secs,
         int surv_secs,
         int np),
        (max_heap,
         cap_secs,
         total_secs,
         mature_secs,
         surv_secs,
         np)
___SIZE_TS max_heap;
int cap_secs;
int total_secs;
int mature_secs;
int surv_secs;
int np;)
{
  int eff_np = (np > 0) ? np : 1;
  int retained = mature_secs + surv_secs;
  int margin = (mature_secs >> 3) + (eff_np << 2);

  if (max_heap == 0)
    return 0;
  if (cap_secs <= 0)
    return 1;
  return (retained + (eff_np << 2) >= cap_secs ||
          total_secs + margin >= cap_secs) ? 1 : 0;
}


/*
 * Unified Headroom-Continuous Immix Major Evacuation Scheduling Gate:
 * Unifies synchronous Remark Phase D and asynchronous Concurrent Sweep
 * finalization under a single pure predicate satisfying Bounded-Heap Continuity
 * and Monotonicity.
 */
static inline ___BOOL gc_policy_should_schedule_major_evac
   ___P((___BOOL tracked_ready,
         ___SIZE_TS queued_reclaim,
         ___SIZE_TS total_live_mature,
         ___SIZE_TS max_min_reclaim,
         int mature_secs,
         int surv_secs,
         int total_secs,
         ___SIZE_TS max_heap,
         int cap_secs,
         ___BOOL has_custom_alloc,
         ___BOOL evac_cand_overflow,
         int np),
        (tracked_ready,
         queued_reclaim,
         total_live_mature,
         max_min_reclaim,
         mature_secs,
         surv_secs,
         total_secs,
         max_heap,
         cap_secs,
         has_custom_alloc,
         evac_cand_overflow,
         np)
___BOOL tracked_ready;
___SIZE_TS queued_reclaim;
___SIZE_TS total_live_mature;
___SIZE_TS max_min_reclaim;
int mature_secs;
int surv_secs;
int total_secs;
___SIZE_TS max_heap;
int cap_secs;
___BOOL has_custom_alloc;
___BOOL evac_cand_overflow;
int np;)
{
  ___BOOL tight = gc_policy_bounded_evac_tight_pressure (
    max_heap, cap_secs, total_secs, mature_secs, surv_secs, np);
  ___SIZE_TS min_reclaim;
  ___BOOL defer_for_tracking;

  if (tracked_ready)
    return 1;
  if (queued_reclaim == 0)
    return 0;

  min_reclaim = tight ? 1u : (total_live_mature >> 3);
  if (max_min_reclaim > 0 && min_reclaim > max_min_reclaim)
    min_reclaim = max_min_reclaim;

  defer_for_tracking =
    (!tight &&
     !has_custom_alloc &&
     !evac_cand_overflow &&
     total_live_mature * 16u >=
       ___CAST(___SIZE_TS, mature_secs) * ___MSECTION_SIZE);

  return (!defer_for_tracking && queued_reclaim >= min_reclaim) ? 1 : 0;
}

#endif

/*---------------------------------------------------------------------------*/

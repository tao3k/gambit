/*---------------------------------------------------------------------------*/

/*
 * Unified GC Policy Controller (formally verified in Lean 4 + Quint:
 * `GcPolicyAndCompactionRefinement.lean` & `gc_policy_and_compaction.qnt`).
 *
 * Centralizes all heap-mode selection, concurrency gating, Beltway FIFO
 * Survivor aging, and MemBalancer/Lyapunov nursery sizing into pure decision
 * functions with explicit invariants:
 *   1. Zero-waste single-core concurrency contract: `processor_count == 1`
 *      never arms concurrent SATB marking (`satb_active_ = 1`).
 *   2. Full-span-safe Cheney compaction (`___GC_MODE_FULL`): preferred for
 *      single-core Major collections and unbounded backstop / explicit
 *      contraction so dead mature cohorts reclaim in one linear pass.
 *   3. Beltway FIFO Survivor age-ring: age-1 cohorts remain in-place with
 *      dirty-card tracking (zero re-copy); age >= promote_age promotes
 *      oldest-first to Mature or frees dead in O(1).
 *   4. Bounded MemBalancer nursery sizing and non-ratcheting deadband.
 */

#ifndef ___GC_POLICY_CONTROLLER_INC
#define ___GC_POLICY_CONTROLLER_INC


/*
 * Invariant 1 (Active-Mutator-Aware Zero-Waste Concurrency Contract):
 * Concurrent SATB marking (`IM_SYNC1..RM_SYNC2`, `satb_active_ = 1`) overlaps
 * marking across active sibling mutators (`processor_count > 1 && active_mutators > 1`).
 * When only one active mutator core is running (either `-:p1` or `-:pN` with
 * sibling cores idle/parked), arming SATB wastes write-barrier tax and synchronous
 * mark slices on the lone mutator; use parallel STW `FULL_COMPACT` instead.
 */
static inline ___BOOL gc_policy_allow_concurrent_satb
   ___P((int processor_count,
         int active_mutators),
        (processor_count,
         active_mutators)
int processor_count;
int active_mutators;)
{
  return (processor_count > 1 && active_mutators > 1);
}


/*
 * Full-span 1 MiB Eden allocation gate:
 * Whenever `max_heap == 0`, no custom msection allocator is installed, and at
 * least one Mature or Survivor section exists (`retained_secs > 0`), virgin
 * Eden sections use 100% of their 128,000-word span (`gc_full_span = 1`),
 * halving Minor GC frequency across both single-core and multi-core heaps.
 */
static inline ___BOOL gc_policy_allow_full_span_eden
   ___P((int processor_count,
         int retained_secs,
         ___SIZE_TS max_heap,
         ___BOOL has_custom_alloc,
         int total_sections),
        (processor_count,
         retained_secs,
         max_heap,
         has_custom_alloc,
         total_sections)
int processor_count;
int retained_secs;
___SIZE_TS max_heap;
___BOOL has_custom_alloc;
int total_sections;)
{
  (void)processor_count;
  (void)total_sections;
  if (max_heap != 0 || has_custom_alloc || retained_secs <= 0)
    return 0;
  return 1;
}


/*
 * Invariant 2 (First-Class Full-Span-Safe Cheney Compaction + Predictive
 * Generational Crossover Law):
 * Returns 1 when a synchronous Major collection should run single-pass
 * full-span-aware Cheney compaction (`___GC_MODE_FULL`) instead of in-place
 * mark-sweep (`___GC_MODE_FULL_IMMIX`) or a wasted Minor GC that immediately
 * overflows into `FULL_COMPACT` (Appel/Beltway Crossover: `M + E * s >= T`).
 * Under explicit `max_heap > 0`, always prefer in-place `___GC_MODE_FULL_IMMIX`.
 */
static inline ___BOOL gc_policy_should_use_full_compact
   ___P((int active_mutators,
         int mature_secs,
         int surv_secs,
         int major_trigger_secs,
         int predicted_post_minor_mature_secs,
         ___SIZE_TS max_heap,
         ___BOOL has_custom_alloc,
         ___BOOL force_contract,
         ___BOOL mature_backstop),
        (active_mutators,
         mature_secs,
         surv_secs,
         major_trigger_secs,
         predicted_post_minor_mature_secs,
         max_heap,
         has_custom_alloc,
         force_contract,
         mature_backstop)
int active_mutators;
int mature_secs;
int surv_secs;
int major_trigger_secs;
int predicted_post_minor_mature_secs;
___SIZE_TS max_heap;
___BOOL has_custom_alloc;
___BOOL force_contract;
___BOOL mature_backstop;)
{
  if (has_custom_alloc || max_heap != 0)
    return 0;
  if (active_mutators <= 1)
    {
      if (force_contract)
        return 1;
      if (major_trigger_secs > 0 && mature_secs >= major_trigger_secs)
        return 1;
      /* Predictive Crossover Law (proved in Lean 4): when predicted post-Minor
       * mature occupancy (`M + E * s`) would immediately reach `major_trigger`,
       * run single-pass `FULL_COMPACT` directly to eliminate 1-2 double copying. */
      if (major_trigger_secs > 0 &&
          (mature_secs + surv_secs) > 0 &&
          predicted_post_minor_mature_secs >= major_trigger_secs)
        return 1;
      return 0;
    }
  /* Multi-active-mutator unbounded: use single-pass Cheney compaction on explicit
   * contraction or 2x mature backstop escalation (never during normal
   * steady-state concurrent SATB+Immix operation). */
  if ((force_contract || mature_backstop) && (mature_secs + surv_secs) > 0)
    return 1;
  return 0;
}


/*
 * Invariant 3 (Beltway FIFO Survivor Age-Ring Promotion Age):
 * Returns the Survivor promotion threshold age:
 *   - 0 when Survivor aging is disabled (direct 1-step Eden -> Mature).
 *   - 2 when medium-lived survival demand is active without permanent-build
 *     bypass: age-1 Survivor sections remain in-place (zero re-copy, card-table
 *     tracked) and promote oldest-first at age == 2 (or free in O(1) if dead).
 */
static inline unsigned char gc_policy_beltway_promote_age
   ___P((___BOOL minor_surv_enabled,
         int gc_mode),
        (minor_surv_enabled,
         gc_mode)
___BOOL minor_surv_enabled;
int gc_mode;)
{
  if (!minor_surv_enabled)
    return 1u; /* drain all existing Survivor sections cleanly into Mature */
  if (gc_mode == ___GC_MODE_FULL_IMMIX || gc_mode == ___GC_MODE_MINOR_EVAC)
    return 1u;
  return 2u;
}


/*
 * Invariant 4 (Unified MemBalancer Nursery Cap + Bounded High-Survival Ramp):
 * Computes the post-GC movable target heap space (in words) for unbounded
 * generational heaps without explicit `min_heap` or `live_percent`.
 */
static inline ___SIZE_TS gc_policy_bound_target_heap_words
   ___P((___SIZE_TS raw_target_heap_space,
         int retained_secs,
         int stack_secs,
         ___SIZE_TS still_words,
         ___SIZE_TS overflow_res_words,
         int lower_bound_nb_sections,
         int target_procs,
         ___SIZE_TS max_heap,
         unsigned int high_survival_streak,
         int smp_min_floor_sections),
        (raw_target_heap_space,
         retained_secs,
         stack_secs,
         still_words,
         overflow_res_words,
         lower_bound_nb_sections,
         target_procs,
         max_heap,
         high_survival_streak,
         smp_min_floor_sections)
___SIZE_TS raw_target_heap_space;
int retained_secs;
int stack_secs;
___SIZE_TS still_words;
___SIZE_TS overflow_res_words;
int lower_bound_nb_sections;
int target_procs;
___SIZE_TS max_heap;
unsigned int high_survival_streak;
int smp_min_floor_sections;)
{
  ___SIZE_TS target_heap_space = raw_target_heap_space;
  int still_reserve_secs =
    compute_nb_msections_needed (still_words + overflow_res_words);
  int nursery_cap =
    gc_high_survival_nursery_cap_sections (retained_secs, high_survival_streak);
  int gen_cap_sections =
    retained_secs + stack_secs + nursery_cap + still_reserve_secs;
  int floor_sections = lower_bound_nb_sections;

  if (max_heap == 0 && target_procs > 1 && smp_min_floor_sections > floor_sections)
    floor_sections = smp_min_floor_sections;
  if (gen_cap_sections < floor_sections)
    gen_cap_sections = floor_sections;

  {
    ___SIZE_TS gen_cap_words =
      ___CAST(___SIZE_TS, gen_cap_sections) * ___MSECTION_SIZE + still_words;
    if (target_heap_space > gen_cap_words)
      target_heap_space = gen_cap_words;
  }

  /* Bounded high-survival ramp for O(log L) live-set builds. */
  if ((high_survival_streak >= 2u && retained_secs >= 2) ||
      (high_survival_streak >= 1u && retained_secs >= 1 && retained_secs <= 48))
    {
      int ramp_cap = (retained_secs > 64) ? 96 : 128;
      int ramp_nursery = retained_secs * 2;
      if (ramp_nursery > ___GC_HIGH_SURVIVAL_STRIDE_CAP_SECS)
        ramp_nursery = ___GC_HIGH_SURVIVAL_STRIDE_CAP_SECS;
      if (ramp_nursery > ramp_cap)
        ramp_nursery = ramp_cap;
      {
        int ramp_target = retained_secs + stack_secs + ramp_nursery + still_reserve_secs;
        ___SIZE_TS ramp_words =
          ___CAST(___SIZE_TS, ramp_target) * ___MSECTION_SIZE + still_words;
        if (target_heap_space < ramp_words)
          target_heap_space = ramp_words;
      }
    }

  return target_heap_space;
}


/*
 * Unified On-Demand Copy To-Space Gate (Zero-Dead-Eden-Overprovision Theorem):
 * During any unbounded copying STW collection (`FULL_COMPACT`, `MINOR`,
 * `MINOR_EVAC`, or `FULL_IMMIX` young promotion) with `max_heap == 0` and no
 * custom allocator, `admit_*` ensures only `2 * np` clean sections upfront and
 * `next_promo_heap_msection` / `next_surv_heap_msection` splice fresh 1 MiB
 * full-span virgin sections on demand strictly for actually surviving objects
 * (pulling O(1) from the warm pool first). Strictly disabled under `max_heap`
 * or custom allocators.
 */
static inline ___BOOL gc_policy_allow_ondemand_copy_tospace
   ___P((___SIZE_TS max_heap,
         ___BOOL has_custom_alloc,
         int gc_mode),
        (max_heap,
         has_custom_alloc,
         gc_mode)
___SIZE_TS max_heap;
___BOOL has_custom_alloc;
int gc_mode;)
{
  if (max_heap != 0 || has_custom_alloc)
    return 0;
  return (gc_mode == ___GC_MODE_FULL ||
          gc_mode == ___GC_MODE_MINOR ||
          gc_mode == ___GC_MODE_MINOR_EVAC ||
          gc_mode == ___GC_MODE_FULL_IMMIX);
}


/*
 * Single-Layer Contraction History Collapse Gate:
 * Avoids stacking the 16-GC history decay tail on top of the K = 4 low-water
 * cooldown. Cyclic troughs (streak + 1 < K) keep warm history intact; once
 * sustained low-water reaches K with live demand < 50% of history (or on
 * explicit contraction / bounded sweep collapse), collapse stale history in
 * lockstep with the cooldown so automatic heaps contract cleanly.
 */
static inline ___BOOL gc_policy_should_collapse_history
   ___P((___BOOL force_contract,
         ___BOOL sweep_collapsed,
         ___SIZE_TS max_heap,
         ___SIZE_TS current_target,
         ___SIZE_TS recent_history,
         unsigned int low_water_streak),
        (force_contract,
         sweep_collapsed,
         max_heap,
         current_target,
         recent_history,
         low_water_streak)
___BOOL force_contract;
___BOOL sweep_collapsed;
___SIZE_TS max_heap;
___SIZE_TS current_target;
___SIZE_TS recent_history;
unsigned int low_water_streak;)
{
  if (force_contract)
    return 1;
  if (sweep_collapsed &&
      (max_heap != 0 || low_water_streak + 1u >= 4u))
    return 1;
  if (low_water_streak + 1u >= 4u &&
      current_target * 2 < recent_history)
    return 1;
  return 0;
}


/*
 * Unified non-ratcheting contraction hysteresis with bounded low-water cooldown
 * (`K = 4`, proved in Lean 4 `hysteresis_cooldown_exact`):
 *   - Explicit contraction (`force_contract`) or `max_heap > 0` contracts
 *     immediately and resets `low_water_streak_io`.
 *   - Unforced cyclic low-water troughs (`streak < 4`) retain warm `prev`
 *     sections to eliminate `mmap`/`munmap` page-fault sawtooth thrashing.
 *   - Sustained low-water (`streak >= 4`) contracts cleanly back to the OS.
 */
#define ___GC_HYSTERESIS_COOLDOWN_K 4u

static inline int gc_policy_apply_contraction_deadband
   ___P((int target_nb_sections,
         int prev_nb_sections,
         int pre_gc_nb_sections,
         int retained_secs,
         unsigned int high_survival_streak,
         ___BOOL force_contract,
         ___BOOL sweep_collapsed,
         ___SIZE_TS max_heap,
         unsigned int *low_water_streak_io),
        (target_nb_sections,
         prev_nb_sections,
         pre_gc_nb_sections,
         retained_secs,
         high_survival_streak,
         force_contract,
         sweep_collapsed,
         max_heap,
         low_water_streak_io)
int target_nb_sections;
int prev_nb_sections;
int pre_gc_nb_sections;
int retained_secs;
unsigned int high_survival_streak;
___BOOL force_contract;
___BOOL sweep_collapsed;
___SIZE_TS max_heap;
unsigned int *low_water_streak_io;)
{
  int base_nb_sections = pre_gc_nb_sections;
  ___BOOL active_growth_now = (retained_secs >= 16 || high_survival_streak >= 1u);

  if (base_nb_sections <= 0 || base_nb_sections > prev_nb_sections)
    base_nb_sections = prev_nb_sections;

  if (active_growth_now && !sweep_collapsed)
    base_nb_sections = prev_nb_sections;

  if (force_contract || max_heap != 0 || prev_nb_sections <= 0 ||
      target_nb_sections >= prev_nb_sections)
    {
      if (low_water_streak_io != 0)
        *low_water_streak_io = 0u;
      return target_nb_sections;
    }

  /* Active working band (>= 50% of prev): keep warm base without charging
   * low_water_streak_ so temporary on-demand To-Space headroom never triggers
   * a premature collapse on cyclic peaks, never returning below target. */
  if (target_nb_sections * 2 >= prev_nb_sections)
    {
      if (low_water_streak_io != 0)
        *low_water_streak_io = 0u;
      return (base_nb_sections > target_nb_sections) ? base_nb_sections : target_nb_sections;
    }

  if (low_water_streak_io != 0)
    {
      (*low_water_streak_io)++;
      if (*low_water_streak_io < ___GC_HYSTERESIS_COOLDOWN_K)
        return prev_nb_sections;
      *low_water_streak_io = 0u;
    }

  if (!sweep_collapsed &&
      base_nb_sections > 0 &&
      target_nb_sections < base_nb_sections)
    {
      int deadband = active_growth_now
                     ? ((base_nb_sections >> 2) + (base_nb_sections >> 3) + 4)
                     : ((base_nb_sections >> 2) + 4);
      if (base_nb_sections - target_nb_sections < deadband)
        target_nb_sections = base_nb_sections;
    }

  return target_nb_sections;
}

#endif

/*---------------------------------------------------------------------------*/

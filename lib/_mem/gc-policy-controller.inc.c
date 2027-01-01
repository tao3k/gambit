/*---------------------------------------------------------------------------*/

/*
 * Unified GC Policy Controller.
 * Centralizes heap-mode selection, SATB gating, Beltway Survivor aging, and
 * MemBalancer/Lyapunov nursery sizing into pure hardware-parameterized predicates.
 */

#ifndef ___GC_POLICY_CONTROLLER_INC
#define ___GC_POLICY_CONTROLLER_INC

#include "gc-bounded-budget.inc.c"


/* Invariant 1: concurrent SATB only overlaps when >1 mutators are active. */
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
 * Hardware-parameterized concurrent SATB / major pacing mature-section floor:
 * `2 * max(1, l2_secs)`. Keeps concurrent SATB and idle-contraction thresholds
 * strictly anchored to per-core L2 cache capacity with zero magic numbers.
 */
static inline int gc_policy_satb_min_mature_sections
   ___P((int l2_secs),
        (l2_secs)
int l2_secs;)
{
  int unit = (l2_secs > 0) ? l2_secs : 1;
  return unit << 1;
}


/*
 * Hardware-parameterized Major GC allocation pacing floor (in words):
 * `satb_floor` sections under still-object pressure, `2 * satb_floor` sections
 * otherwise.
 */
static inline ___SIZE_TS gc_policy_major_min_pacing_words
   ___P((int l2_secs,
         ___BOOL has_still_pressure),
        (l2_secs,
         has_still_pressure)
int l2_secs;
___BOOL has_still_pressure;)
{
  int satb_floor = gc_policy_satb_min_mature_sections (l2_secs);
  int secs = has_still_pressure ? satb_floor : (satb_floor << 1);
  return ___CAST(___SIZE_TS, secs) * ___MSECTION_SIZE;
}


/*
 * Effective-Occupancy Mature Pacing Gate:
 * Evaluates whether Major SATB / Immix pacing work exists using Immix-effective
 * mature sections (excluding still-open tail/interior holes) rather than raw
 * per-processor promotion section counts, preventing np >= satb_floor parallel
 * promotion buffers with tiny live data from entering runaway hole-reset loops.
 */
static inline ___BOOL gc_policy_has_mature_pacing_work
   ___P((int eff_mature_secs,
         ___SIZE_TS mature_movable_words,
         ___SIZE_TS still_words,
         int l2_secs),
        (eff_mature_secs,
         mature_movable_words,
         still_words,
         l2_secs)
int eff_mature_secs;
___SIZE_TS mature_movable_words;
___SIZE_TS still_words;
int l2_secs;)
{
  int unit = (l2_secs > 0) ? l2_secs : 1;
  int satb_floor = gc_policy_satb_min_mature_sections (unit);
  if (still_words >= (___MSECTION_SIZE >> 1))
    return 1;
  if (eff_mature_secs >= unit &&
      mature_movable_words >= (___CAST(___SIZE_TS, unit) * ___MSECTION_SIZE))
    return 1;
  return (eff_mature_secs >= satb_floor);
}


/*
 * Severe-Sparse Evacuation Gate:
 * Protects per-core parallel promotion buffers (`<= 2*np + l2_secs` on SMP,
 * `<= satb_floor` on UP) from pointless MINOR_EVAC churn while still triggering
 * immediate evacuation when genuine fragmented mature excess accumulates with
 * `< 1/16` live density.
 */
static inline ___BOOL gc_policy_severe_sparse_mature
   ___P((int mature_secs,
         ___SIZE_TS occupied_mature_words,
         int l2_secs,
         int processor_count),
        (mature_secs,
         occupied_mature_words,
         l2_secs,
         processor_count)
int mature_secs;
___SIZE_TS occupied_mature_words;
int l2_secs;
int processor_count;)
{
  int unit = (l2_secs > 0) ? l2_secs : 1;
  int satb_floor = gc_policy_satb_min_mature_sections (unit);
  int min_secs = (processor_count > 1) ? ((processor_count << 1) + unit) : satb_floor;
  if (min_secs < satb_floor)
    min_secs = satb_floor;
  return (mature_secs > min_secs &&
          occupied_mature_words * 16 < ___CAST(___SIZE_TS, mature_secs) * ___MSECTION_SIZE);
}


/*
 * MemBalancer Work-Amortized Multi-Mutator Young Nursery Budget (in half-sections):
 * Combines the cache-resident per-mutator L2 baseline (`l2_unit * active_muts`)
 * with sub-linear `O(sqrt(M))` mature amortization (`2 * l2_unit * isqrt(M)`
 * capped at `soft_cap_secs`) so ultra-large 10M-100M node heaps amortize
 * dirty-card scanning instead of hitting an 80%+ Minor GC storm every 6 MiB,
 * while preserving compact sub-ms pauses on small heaps and honoring explicit
 * `GAMBIT_GC_PAUSE_US` SLA budgets.
 */
static inline int gc_policy_multi_mutator_young_budget_secs
   ___P((int active_muts,
         int mature_secs,
         int l2_secs,
         int soft_cap_secs,
         unsigned int minor_surv_rate_ema),
        (active_muts,
         mature_secs,
         l2_secs,
         soft_cap_secs,
         minor_surv_rate_ema)
int active_muts;
int mature_secs;
int l2_secs;
int soft_cap_secs;
unsigned int minor_surv_rate_ema;)
{
  int l2_unit = (l2_secs > 1) ? l2_secs : 2;
  int base_secs =
    (minor_surv_rate_ema >= 250u)
    ? (l2_unit << 1)
    : (l2_unit * active_muts);
  int mem_secs = 0;

  if (base_secs < (active_muts << 1))
    base_secs = active_muts << 1;

  if (mature_secs >= l2_unit)
    {
      int scaled = (l2_unit << 1) * ___CAST(int, gc_isqrt_u32 (___CAST(uint32_t, mature_secs)));
      if (minor_surv_rate_ema >= 240u)
        scaled >>= 1;
      if (soft_cap_secs > 0 && scaled > soft_cap_secs)
        scaled = soft_cap_secs;
      mem_secs = scaled;
    }

  return (mem_secs > base_secs) ? mem_secs : base_secs;
}


/*
 * Hardware-parameterized idle-heap bloat predicate:
 * True iff total sections exceed `2 * active_secs + 2 * satb_floor`.
 */
static inline ___BOOL gc_policy_is_idle_heap_bloated
   ___P((int total_secs,
         int active_secs,
         int l2_secs),
        (total_secs,
         active_secs,
         l2_secs)
int total_secs;
int active_secs;
int l2_secs;)
{
  int satb_floor = gc_policy_satb_min_mature_sections (l2_secs);
  return (total_secs > (active_secs << 1) + (satb_floor << 1));
}


/*
 * Local-nursery contraction anti-starvation predicate: yield unconditionally when an
 * active K-step contraction cooldown (`low_water_streak > 0`) or freshly
 * collapsed Major sweep is waiting on `resize_heap`, or when the idle heap
 * exceeds the non-double-counted bloat bound `2 * active + 2 * satb_floor`.
 */
static inline ___BOOL gc_policy_local_nursery_must_yield_contraction
   ___P((int total_secs,
         int active_secs,
         int l2_secs,
         int mature_secs,
         unsigned int low_water_streak,
         unsigned int high_survival_streak,
         ___BOOL sweep_collapsed),
        (total_secs,
         active_secs,
         l2_secs,
         mature_secs,
         low_water_streak,
         high_survival_streak,
         sweep_collapsed)
int total_secs;
int active_secs;
int l2_secs;
int mature_secs;
unsigned int low_water_streak;
unsigned int high_survival_streak;
___BOOL sweep_collapsed;)
{
  int satb_floor = gc_policy_satb_min_mature_sections (l2_secs);
  if (low_water_streak > 0u || sweep_collapsed)
    return 1;
  return (mature_secs < satb_floor &&
          high_survival_streak == 0u &&
          gc_policy_is_idle_heap_bloated (total_secs, active_secs, l2_secs));
}


/* Full-span Eden & minimum young runway predicates are defined in
 * `gc-bounded-budget.inc` (included above) via the unified bounded-heap
 * continuity & conservation algebra. */


/*
 * Path 4 — Hardware-parameterized lazy multi-core nursery headroom:
 * Cache-resident SMP heaps (`retained_secs < l2_secs`) and explicit contraction
 * (`force_contract != 0`) pay 0 extra headroom; larger automatic workloads retain
 * full `2 + isqrt(P)` headroom.
 */
static inline int gc_policy_lazy_smp_nursery_headroom
   ___P((int target_procs,
         int retained_secs,
         int l2_secs,
         ___BOOL force_contract,
         int raw_headroom),
        (target_procs,
         retained_secs,
         l2_secs,
         force_contract,
         raw_headroom)
int target_procs;
int retained_secs;
int l2_secs;
___BOOL force_contract;
int raw_headroom;)
{
  int unit = (l2_secs > 0) ? l2_secs : 1;
  if (force_contract || target_procs <= 1 || retained_secs < unit || raw_headroom <= 0)
    return 0;
  return raw_headroom;
}


/*
 * Hardware-parameterized Beltway Survivor ring gate:
 * Cache-resident heaps (`retained_secs < l2_secs`) pack directly into Mature
 * without allocating separate sparse Survivor cohorts; larger heaps engage
 * Beltway Survivor aging whenever medium-lived demand is active without
 * perm-build bypass.
 */
static inline ___BOOL gc_policy_allow_survivor_ring
   ___P((int retained_secs,
         int l2_secs,
         ___BOOL surv_demand_active,
         unsigned int perm_build_streak),
        (retained_secs,
         l2_secs,
         surv_demand_active,
         perm_build_streak)
int retained_secs;
int l2_secs;
___BOOL surv_demand_active;
unsigned int perm_build_streak;)
{
  int unit = (l2_secs > 0) ? l2_secs : 1;
  return (retained_secs >= unit && surv_demand_active && perm_build_streak < 2u);
}


/*
 * Tier 1 -> Tier 2 Copy-Work Crossover Escalation Law:
 * Escalates barrier-free Flat-Copy to Generational-Concurrent when live movable
 * words reach T_up = ___MSECTION_SIZE / 2 (100% of a half-section nursery, where
 * Flat-Copy copying work equals allocation volume), OR when an explicit Pause-SLA
 * budget is exceeded for >= 2 consecutive GCs above T_down.
 */
static inline ___BOOL gc_policy_tier1_should_escalate
   ___P((___SIZE_TS live_movable_words,
         int l2_secs,
         ___SIZE_TS pause_budget_us,
         ___SIZE_TS last_pause_us,
         unsigned char *high_pause_streak),
        (live_movable_words,
         l2_secs,
         pause_budget_us,
         last_pause_us,
         high_pause_streak)
___SIZE_TS live_movable_words;
int l2_secs;
___SIZE_TS pause_budget_us;
___SIZE_TS last_pause_us;
unsigned char *high_pause_streak;)
{
  ___SIZE_TS half_sec = ___MSECTION_SIZE >> 1;
  ___SIZE_TS t_up = half_sec;
  ___SIZE_TS t_down = half_sec >> 1;
  ___SIZE_TS live_w = live_movable_words;
  (void)l2_secs;

  if (live_w >= t_up)
    return 1;
  if (pause_budget_us > 0 && live_w >= t_down && last_pause_us > pause_budget_us)
    {
      if (high_pause_streak != 0)
        {
          if (*high_pause_streak < 255u)
            (*high_pause_streak)++;
          if (*high_pause_streak >= 2u)
            return 1;
        }
    }
  else if (high_pause_streak != 0)
    {
      *high_pause_streak = 0u;
    }
  return 0;
}


/*
 * Tier 2 -> Tier 1 Quiescent Hysteresis De-escalation Law:
 * Collapses Generational-Concurrent back to barrier-free Flat-Copy ONLY when
 * Major SATB and incremental Evac are strictly idle AND live movable words stay
 * at or below T_down = T_up / 2 = ___MSECTION_SIZE / 4 for >= 2 consecutive
 * cycles (or explicit force_contract).
 */
static inline ___BOOL gc_policy_tier2_should_deescalate
   ___P((___SIZE_TS live_movable_words,
         int l2_secs,
         ___BOOL major_idle,
         ___BOOL evac_idle,
         ___BOOL force_contract,
         unsigned char *down_streak),
        (live_movable_words,
         l2_secs,
         major_idle,
         evac_idle,
         force_contract,
         down_streak)
___SIZE_TS live_movable_words;
int l2_secs;
___BOOL major_idle;
___BOOL evac_idle;
___BOOL force_contract;
unsigned char *down_streak;)
{
  ___SIZE_TS t_up = ___MSECTION_SIZE >> 1;
  ___SIZE_TS t_down = t_up >> 1;
  (void)l2_secs;

  if (!major_idle || !evac_idle)
    {
      if (down_streak != 0)
        *down_streak = 0u;
      return 0;
    }
  if (live_movable_words <= t_down)
    {
      if (force_contract)
        {
          if (down_streak != 0)
            *down_streak = 0u;
          return 1;
        }
      if (down_streak != 0)
        {
          if (*down_streak < 255u)
            (*down_streak)++;
          if (*down_streak >= 2u)
            {
              *down_streak = 0u;
              return 1;
            }
        }
    }
  else if (down_streak != 0)
    {
      *down_streak = 0u;
    }
  return 0;
}


/*
 * Closed-Loop Pause-SLA Controller:
 * Computes max allowable copied words and survival-adjusted nursery section cap
 * strictly from runtime-measured copy bandwidth and root overhead (0 magic speeds).
 */
static inline ___SIZE_TS gc_policy_pause_sla_max_copy_words
   ___P((___SIZE_TS pause_budget_us,
         ___SIZE_TS root_overhead_us,
         ___SIZE_TS copy_rate_wpus),
        (pause_budget_us,
         root_overhead_us,
         copy_rate_wpus)
___SIZE_TS pause_budget_us;
___SIZE_TS root_overhead_us;
___SIZE_TS copy_rate_wpus;)
{
  if (pause_budget_us == 0 || pause_budget_us <= root_overhead_us || copy_rate_wpus == 0)
    return 0;
  return (pause_budget_us - root_overhead_us) * copy_rate_wpus;
}


static inline int gc_policy_pause_sla_nursery_cap_secs
   ___P((___SIZE_TS pause_budget_us,
         ___SIZE_TS root_overhead_us,
         ___SIZE_TS copy_rate_wpus,
         unsigned int surv_permille,
         int procs),
        (pause_budget_us,
         root_overhead_us,
         copy_rate_wpus,
         surv_permille,
         procs)
___SIZE_TS pause_budget_us;
___SIZE_TS root_overhead_us;
___SIZE_TS copy_rate_wpus;
unsigned int surv_permille;
int procs;)
{
  ___SIZE_TS max_copy;
  unsigned int eff_surv;
  int raw_secs;

  (void)procs;
  if (pause_budget_us == 0 || copy_rate_wpus == 0)
    return 0;
  max_copy = gc_policy_pause_sla_max_copy_words (pause_budget_us, root_overhead_us, copy_rate_wpus);
  if (max_copy == 0)
    return 1;
  eff_surv = (surv_permille >= 100u) ? surv_permille : 100u;
  {
    ___SIZE_T max_copy_u = ___CAST(___SIZE_T, max_copy);
    ___SIZE_T raw_words_u = (max_copy_u <= ((~___CAST(___SIZE_T, 0)) / 1000u))
                            ? ((max_copy_u * 1000u) / eff_surv)
                            : ((max_copy_u / eff_surv) * 1000u);
    raw_secs = ___CAST(int, raw_words_u / ___CAST(___SIZE_T, ___MSECTION_SIZE));
  }
  return (raw_secs > 1) ? raw_secs : 1;
}


static inline ___BOOL gc_policy_pause_sla_allow_full_compact
   ___P((___SIZE_TS pause_budget_us,
         ___SIZE_TS mature_words,
         ___SIZE_TS max_copy_words),
        (pause_budget_us,
         mature_words,
         max_copy_words)
___SIZE_TS pause_budget_us;
___SIZE_TS mature_words;
___SIZE_TS max_copy_words;)
{
  return (pause_budget_us == 0 || mature_words <= max_copy_words);
}


static inline void gc_policy_update_pause_telemetry
   ___P((___SIZE_TS copied_words,
         ___SIZE_TS pause_us,
         ___SIZE_TS *copy_rate_wpus_ewma,
         ___SIZE_TS *root_overhead_us_ewma),
        (copied_words,
         pause_us,
         copy_rate_wpus_ewma,
         root_overhead_us_ewma)
___SIZE_TS copied_words;
___SIZE_TS pause_us;
___SIZE_TS *copy_rate_wpus_ewma;
___SIZE_TS *root_overhead_us_ewma;)
{
  if (pause_us == 0 || copy_rate_wpus_ewma == 0 || root_overhead_us_ewma == 0)
    return;
  if (copied_words >= ___MSECTION_FUDGE)
    {
      ___SIZE_TS inst_rate = copied_words / pause_us;
      if (inst_rate < 1)
        inst_rate = 1;
      if (*copy_rate_wpus_ewma == 0)
        *copy_rate_wpus_ewma = inst_rate;
      else
        *copy_rate_wpus_ewma = (*copy_rate_wpus_ewma * 3 + inst_rate) >> 2;
    }
  else
    {
      if (*root_overhead_us_ewma == 0)
        *root_overhead_us_ewma = pause_us;
      else
        *root_overhead_us_ewma = (*root_overhead_us_ewma * 3 + pause_us) >> 2;
    }
}

/*
 * Dimensionless Small-Heap Nepotism Compaction Law (Cost-Optimal MemBalancer
 * Work Bound):
 * Below `major_trigger_secs`, low-survival workloads (`high_survival_streak == 0`)
 * can slowly promote dead nepotistic objects across Minor GCs.
 * Triggers one sub-ms `FULL_COMPACT` strictly by dimensionless growth & churn ratios:
 *   - current mature words >= 2x the last Major-confirmed live mature baseline
 *     (floored at 1 full section = ___MSECTION_SIZE), AND
 *   - amortized young allocation churn >= 8x current mature words (strictly
 *     bounding compaction work fraction to <= 1/9 = 11.1% of total work).
 * Zero hardcoded section counts or benchmark thresholds.
 */
static inline ___BOOL gc_policy_small_heap_nepotism_compact
   ___P((int mature_secs,
         ___SIZE_TS mature_words,
         ___SIZE_TS confirmed_live_words,
         int major_trigger_secs,
         unsigned int high_survival_streak,
         ___SIZE_TS minor_young_words_since_major,
         ___BOOL bounded_fc_safe,
         ___BOOL has_custom_alloc),
        (mature_secs,
         mature_words,
         confirmed_live_words,
         major_trigger_secs,
         high_survival_streak,
         minor_young_words_since_major,
         bounded_fc_safe,
         has_custom_alloc)
int mature_secs;
___SIZE_TS mature_words;
___SIZE_TS confirmed_live_words;
int major_trigger_secs;
unsigned int high_survival_streak;
___SIZE_TS minor_young_words_since_major;
___BOOL bounded_fc_safe;
___BOOL has_custom_alloc;)
{
  ___SIZE_TS baseline =
    (confirmed_live_words > ___MSECTION_SIZE) ? confirmed_live_words : ___MSECTION_SIZE;
  if (!bounded_fc_safe || has_custom_alloc || high_survival_streak != 0u)
    return 0;
  if (mature_secs <= 0 ||
      (major_trigger_secs > 0 && mature_secs >= major_trigger_secs))
    return 0;
  if (mature_words < (baseline << 1))
    return 0;
  return (minor_young_words_since_major >= (mature_words << 3));
}


/*
 * Record confirmed live Mature+Still baseline after a Major or Full GC and
 * update the dimensionless steady-state immortal-heap pacing backoff (`0..4`).
 * Only automatic (`!is_explicit`) Major GCs that re-confirm the same live set
 * within +-10% increment backoff; explicit GCs or any live-set change reset it
 * to 0 so post-spike reclamation (`exp3`, hysteresis) never experiences delay.
 */
static inline void gc_policy_record_major_confirmed_live
   ___P((___SIZE_TS new_mature_words,
         ___SIZE_TS new_still_words,
         ___BOOL is_explicit,
         ___SIZE_TS *confirmed_mature_io,
         ___SIZE_TS *confirmed_still_io,
         ___SIZE_TS *backoff_anchor_io,
         unsigned int *idle_backoff_io),
        (new_mature_words,
         new_still_words,
         is_explicit,
         confirmed_mature_io,
         confirmed_still_io,
         backoff_anchor_io,
         idle_backoff_io)
___SIZE_TS new_mature_words;
___SIZE_TS new_still_words;
___BOOL is_explicit;
___SIZE_TS *confirmed_mature_io;
___SIZE_TS *confirmed_still_io;
___SIZE_TS *backoff_anchor_io;
unsigned int *idle_backoff_io;)
{
  ___SIZE_TS prev_anchor =
    (*idle_backoff_io > 0u && *backoff_anchor_io > 0)
    ? *backoff_anchor_io
    : (*confirmed_mature_io + *confirmed_still_io);
  ___SIZE_TS new_total = new_mature_words + new_still_words;

  if (!is_explicit && prev_anchor > 0 &&
      new_total * 10u >= prev_anchor * 9u &&
      new_total * 10u <= prev_anchor * 11u)
    {
      if (*idle_backoff_io == 0u)
        *backoff_anchor_io = prev_anchor;
      if (*idle_backoff_io < 4u)
        (*idle_backoff_io)++;
    }
  else
    {
      *idle_backoff_io = 0u;
      *backoff_anchor_io = new_total;
    }

  *confirmed_mature_io = new_mature_words;
  *confirmed_still_io = new_still_words;
}


/*
 * Effective Major GC pacing backoff shift (`0..4`): returns 0 immediately if
 * wills are pending or if Mature/Still grew by > 25% above the last Major-confirmed
 * live baseline.
 */
static inline unsigned int gc_policy_effective_major_backoff
   ___P((___SIZE_TS cur_mature_words,
         ___SIZE_TS cur_still_words,
         ___SIZE_TS confirmed_mature_words,
         ___SIZE_TS confirmed_still_words,
         unsigned int idle_backoff,
         ___BOOL has_wills),
        (cur_mature_words,
         cur_still_words,
         confirmed_mature_words,
         confirmed_still_words,
         idle_backoff,
         has_wills)
___SIZE_TS cur_mature_words;
___SIZE_TS cur_still_words;
___SIZE_TS confirmed_mature_words;
___SIZE_TS confirmed_still_words;
unsigned int idle_backoff;
___BOOL has_wills;)
{
  if (has_wills || idle_backoff == 0u)
    return 0u;
  if (cur_mature_words > confirmed_mature_words + (confirmed_mature_words >> 2) ||
      cur_still_words > confirmed_still_words + (confirmed_still_words >> 2))
    return 0u;
  return (idle_backoff <= 4u) ? idle_backoff : 4u;
}


/*
 * Hardware-parameterized hot warm-pool cap:
 * `clamp(active_sections / 2, 2, min(soft_cap_secs / 4, 8 * l2_secs))`.
 */
static inline int gc_policy_warm_hot_cap
   ___P((int active_sections,
         int l2_secs,
         int soft_cap_secs),
        (active_sections,
         l2_secs,
         soft_cap_secs)
int active_sections;
int l2_secs;
int soft_cap_secs;)
{
  int unit = (l2_secs > 0) ? l2_secs : 1;
  int max_hot = unit << 3;
  int soft_quarter = soft_cap_secs >> 2;
  int cap;
  if (soft_quarter > 0 && max_hot > soft_quarter)
    max_hot = soft_quarter;
  if (max_hot < 2)
    max_hot = 2;
  cap = (active_sections > 0) ? (active_sections >> 1) : 2;
  if (cap < 2)
    cap = 2;
  if (cap > max_hot)
    cap = max_hot;
  return cap;
}


/*
 * Invariant 2 (First-Class Full-Span-Safe Cheney Compaction + Predictive
 * Generational Crossover Law + Bounded Continuity):
 * Returns 1 when a synchronous Major collection should run single-pass
 * full-span-aware Cheney compaction (`___GC_MODE_FULL`) instead of in-place
 * mark-sweep (`___GC_MODE_FULL_IMMIX`) or a wasted Minor GC that immediately
 * overflows into `FULL_COMPACT` (Appel/Beltway Crossover: `M + E * s >= T`).
 * Under `max_heap > 0`, admits `FULL_COMPACT` iff `bounded_fc_safe != 0`
 * (conservation law `Q + live_copy + 2*np <= cap_secs`), smoothly yielding to
 * in-place `___GC_MODE_FULL_IMMIX` only under tight memory pressure.
 */
static inline ___BOOL gc_policy_should_use_full_compact
   ___P((int active_mutators,
         int mature_secs,
         int surv_secs,
         int major_trigger_secs,
         int predicted_post_minor_mature_secs,
         unsigned int high_survival_streak,
         ___BOOL bounded_fc_safe,
         ___BOOL has_custom_alloc,
         ___BOOL force_contract,
         ___BOOL mature_backstop),
        (active_mutators,
         mature_secs,
         surv_secs,
         major_trigger_secs,
         predicted_post_minor_mature_secs,
         high_survival_streak,
         bounded_fc_safe,
         has_custom_alloc,
         force_contract,
         mature_backstop)
int active_mutators;
int mature_secs;
int surv_secs;
int major_trigger_secs;
int predicted_post_minor_mature_secs;
unsigned int high_survival_streak;
___BOOL bounded_fc_safe;
___BOOL has_custom_alloc;
___BOOL force_contract;
___BOOL mature_backstop;)
{
  if (has_custom_alloc || !bounded_fc_safe)
    return 0;
  if (active_mutators <= 1)
    {
      if (force_contract)
        return 1;
      if (major_trigger_secs > 0 && mature_secs >= major_trigger_secs)
        return 1;
      /* Copy-Work-Dominated Predictive Crossover Law:
       * below 3/4 of trigger, fire predictive crossover only during a high-survival
       * ramp OR when predicted Eden promotion alone >= mature_secs (E*s >= M), so
       * FULL_COMPACT strictly dominates Minor+Full without gcbench false positives. */
      if (major_trigger_secs > 0 &&
          (mature_secs + surv_secs) > 0 &&
          predicted_post_minor_mature_secs >= major_trigger_secs &&
          (high_survival_streak >= 1u ||
           mature_secs * 4 >= major_trigger_secs * 3 ||
           predicted_post_minor_mature_secs >= (mature_secs << 1) + surv_secs))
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
 * Large Dense Mature Graph Non-Moving Major Immix Law (mperm regime):
 * When an unforced Major collection fires on a large mature heap at or above
 * `max(soft_cap_secs, 4 * satb_floor)` whose average occupancy is >= 75% of
 * section capacity, copying the entire dense graph wastes O(Live) copy bandwidth
 * and 2x To-Space reservation for < 25% compaction yield. Route directly to
 * in-place Major Immix mark-sweep (keeping dense sections untouched in place
 * while queuing any < 25% sparse sections for word-budgeted MINOR_EVAC).
 */
static inline ___BOOL gc_policy_should_prefer_inplace_immix_major
   ___P((int mature_secs,
         ___SIZE_TS mature_words,
         ___SIZE_TS sec_cap_words,
         int soft_cap_secs,
         int l2_secs,
         ___BOOL force_contract),
        (mature_secs,
         mature_words,
         sec_cap_words,
         soft_cap_secs,
         l2_secs,
         force_contract)
int mature_secs;
___SIZE_TS mature_words;
___SIZE_TS sec_cap_words;
int soft_cap_secs;
int l2_secs;
___BOOL force_contract;)
{
  int satb_floor = gc_policy_satb_min_mature_sections (l2_secs);
  int four_satb = satb_floor << 2;
  int eff_floor = (soft_cap_secs > four_satb) ? soft_cap_secs : four_satb;
  ___SIZE_TS total_cap;

  if (force_contract || mature_secs < eff_floor || sec_cap_words == 0)
    return 0;
  total_cap = ___CAST(___SIZE_TS, mature_secs) * sec_cap_words;
  return (mature_words >= (total_cap >> 1) + (total_cap >> 2));
}


/*
 * Post-Spike Quiet Minor Liveness Probe Law (earley vs mperm separation):
 * After a large unconfirmed mature spike (`major_idle_backoff == 0`,
 * `mature_secs >= max(soft_cap_secs, 4 * satb_floor)`), if the mutator runs
 * `___GC_HYSTERESIS_COOLDOWN_K` (4) consecutive low-survival Minor GCs, run
 * one O(Live) in-place Major Immix pass:
 *   - If the spike died (earley), O(Live) mark sweeps dead sections immediately
 *     so contraction hysteresis releases physical memory back to the OS.
 *   - If the graph is genuinely immortal (mperm), Major confirmation increments
 *     `major_idle_backoff` (0 -> 1), disarming further post-spike probes.
 */
#define ___GC_HYSTERESIS_COOLDOWN_K 4u

static inline ___BOOL gc_policy_should_probe_post_spike_immix
   ___P((int mature_secs,
         int soft_cap_secs,
         int l2_secs,
         unsigned int major_idle_backoff,
         unsigned int quiet_minor_streak),
        (mature_secs,
         soft_cap_secs,
         l2_secs,
         major_idle_backoff,
         quiet_minor_streak)
int mature_secs;
int soft_cap_secs;
int l2_secs;
unsigned int major_idle_backoff;
unsigned int quiet_minor_streak;)
{
  int satb_floor = gc_policy_satb_min_mature_sections (l2_secs);
  int four_satb = satb_floor << 2;
  int eff_floor = (soft_cap_secs > four_satb) ? soft_cap_secs : four_satb;

  return (major_idle_backoff == 0u &&
          mature_secs >= eff_floor &&
          quiet_minor_streak >= ___GC_HYSTERESIS_COOLDOWN_K);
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
         ___SIZE_TS movable_words,
         ___SIZE_TS still_words,
         ___SIZE_TS requested_still_words,
         ___SIZE_TS overflow_res_words,
         int lower_bound_nb_sections,
         int target_procs,
         ___SIZE_TS max_heap,
         unsigned int high_survival_streak,
         int smp_min_floor_sections,
         int l2_secs,
         int soft_cap_secs),
        (raw_target_heap_space,
         retained_secs,
         stack_secs,
         movable_words,
         still_words,
         requested_still_words,
         overflow_res_words,
         lower_bound_nb_sections,
         target_procs,
         max_heap,
         high_survival_streak,
         smp_min_floor_sections,
         l2_secs,
         soft_cap_secs)
___SIZE_TS raw_target_heap_space;
int retained_secs;
int stack_secs;
___SIZE_TS movable_words;
___SIZE_TS still_words;
___SIZE_TS requested_still_words;
___SIZE_TS overflow_res_words;
int lower_bound_nb_sections;
int target_procs;
___SIZE_TS max_heap;
unsigned int high_survival_streak;
int smp_min_floor_sections;
int l2_secs;
int soft_cap_secs;)
{
  ___SIZE_TS target_heap_space = raw_target_heap_space;
  ___SIZE_TS usable = ___MSECTION_SIZE - (2 * ___MSECTION_FUDGE);
  int unit = (l2_secs > 0) ? l2_secs : 1;
  int movable_secs = compute_nb_msections_needed (movable_words);
  int live_base_secs = (retained_secs > movable_secs) ? retained_secs : movable_secs;
  /* Already-live still objects reside in C malloc (outside movable msections)
   * and cancel identically in `compute_free_heap_space_approximately()`; only
   * the pending `requested_still_words` + `overflow_res_words` require movable
   * msection headroom. */
  int still_reserve_secs =
    compute_nb_msections_needed (requested_still_words + overflow_res_words);
  int nursery_cap =
    gc_high_survival_nursery_cap_sections (live_base_secs, unit, soft_cap_secs, high_survival_streak);
  int gen_cap_sections =
    live_base_secs + stack_secs + nursery_cap + still_reserve_secs;
  int floor_sections = lower_bound_nb_sections;
  int non_stack_cap;
  int min_no_overflow_non_stack;

  if (target_procs > 1 && smp_min_floor_sections > floor_sections)
    floor_sections = smp_min_floor_sections;
  (void)max_heap;
  if (gen_cap_sections < floor_sections)
    gen_cap_sections = floor_sections;

  non_stack_cap = (gen_cap_sections > stack_secs) ? (gen_cap_sections - stack_secs) : 0;
  min_no_overflow_non_stack = compute_nb_msections_needed (movable_words + overflow_res_words);
  if (non_stack_cap < min_no_overflow_non_stack)
    non_stack_cap = min_no_overflow_non_stack;
  {
    ___SIZE_TS gen_cap_words =
      ___CAST(___SIZE_TS, non_stack_cap) * usable + still_words;
    if (target_heap_space > gen_cap_words)
      target_heap_space = gen_cap_words;
  }

  /* Bounded 2x geometric ramp for sustained O(log L) live-set builds (`hs >= 2`). */
  if (live_base_secs >= unit && high_survival_streak >= 2u)
    {
      int ramp_nursery = live_base_secs;
      if (soft_cap_secs > 0 && ramp_nursery > soft_cap_secs)
        ramp_nursery = soft_cap_secs;
      {
        int non_stack_ramp = live_base_secs + ramp_nursery + still_reserve_secs;
        ___SIZE_TS ramp_words =
          ___CAST(___SIZE_TS, non_stack_ramp) * usable + still_words;
        if (target_heap_space < ramp_words)
          target_heap_space = ramp_words;
      }
    }

  return target_heap_space;
}


/*
 * Still-Allocation Major Escalation Gate:
 * When `requested_words_still > 0` triggers GC, a fast Minor GC already sweeps
 * all ephemeral `young_still_objs` in O(young_still) time without scanning the
 * mature heap. Escalate to synchronous Full/Major GC ONLY when:
 *   1. Bounded-heap headroom is genuinely crowded by mature+survivor+still demand, OR
 *   2. Mature stills grew materially above the last Major-confirmed live still
 *      footprint (`> confirmed + max(confirmed / 4, 512 KiB)`), OR
 *   3. Post-Major allocation churn (scaled by exponential idle backoff) reaches
 *      `>= 2x` mature still footprint, guaranteeing bounded dead-still reclamation
 *      without triggering back-to-back STW Full Immix pauses right after `(##gc)`
 *      when `major_idle_backoff_ == 0`.
 */
static inline ___BOOL gc_policy_still_alloc_needs_full
   ___P((___SIZE_TS requested_words_still,
         ___SIZE_TS mat_still_words,
         ___SIZE_TS confirmed_still_words,
         ___SIZE_TS minor_young_words_since_major,
         unsigned int major_idle_backoff,
         ___SIZE_TS max_heap_bytes,
         int mature_secs,
         int surv_secs,
         int min_still_young_secs,
         int still_cap_secs),
        (requested_words_still,
         mat_still_words,
         confirmed_still_words,
         minor_young_words_since_major,
         major_idle_backoff,
         max_heap_bytes,
         mature_secs,
         surv_secs,
         min_still_young_secs,
         still_cap_secs)
___SIZE_TS requested_words_still;
___SIZE_TS mat_still_words;
___SIZE_TS confirmed_still_words;
___SIZE_TS minor_young_words_since_major;
unsigned int major_idle_backoff;
___SIZE_TS max_heap_bytes;
int mature_secs;
int surv_secs;
int min_still_young_secs;
int still_cap_secs;)
{
  if (requested_words_still == 0)
    return 0;

  if (max_heap_bytes > 0 &&
      mature_secs + surv_secs + min_still_young_secs > still_cap_secs)
    return 1;

  if (mat_still_words >= (___MSECTION_SIZE >> 2))
    {
      ___SIZE_TS growth_margin = confirmed_still_words >> 2;
      if (growth_margin < (___MSECTION_SIZE >> 1))
        growth_margin = (___MSECTION_SIZE >> 1);
      if (mat_still_words > confirmed_still_words + growth_margin)
        return 1;
      {
        unsigned int sh = (major_idle_backoff <= 4u) ? major_idle_backoff : 4u;
        ___SIZE_T max_u = ~___CAST(___SIZE_T, 0);
        ___SIZE_T churn_thresh = ___CAST(___SIZE_T, mat_still_words) << 1;
        ___SIZE_T myw_u = (minor_young_words_since_major > 0)
                          ? ___CAST(___SIZE_T, minor_young_words_since_major)
                          : 0;
        ___SIZE_T req_u = ___CAST(___SIZE_T, requested_words_still);
        while (sh > 0u)
          {
            if (churn_thresh > (max_u >> 1))
              {
                churn_thresh = max_u;
                break;
              }
            churn_thresh <<= 1;
            sh--;
          }
        if (myw_u >= churn_thresh ||
            req_u >= churn_thresh - myw_u)
          return 1;
      }
    }

  return 0;
}


/* `gc_policy_allow_ondemand_copy_tospace` is defined in `gc-bounded-budget.inc`. */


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
  if (sweep_collapsed && low_water_streak + 1u >= 4u)
    return 1;
  (void)max_heap;
  if (low_water_streak + 1u >= 4u &&
      current_target * 2 < recent_history)
    return 1;
  return 0;
}


/*
 * Unified non-ratcheting contraction hysteresis with bounded low-water cooldown
 * (`K = 4`):
 *   - Explicit contraction (`force_contract`) or `max_heap > 0` contracts
 *     immediately and resets `low_water_streak_io`.
 *   - Unforced cyclic low-water troughs (`streak < 4`) retain warm `prev`
 *     sections to eliminate `mmap`/`munmap` page-fault sawtooth thrashing.
 *   - Sustained low-water (`streak >= 4`) contracts cleanly back to the OS.
 */
static inline int gc_policy_apply_contraction_deadband
   ___P((int target_nb_sections,
         int prev_nb_sections,
         int pre_gc_nb_sections,
         int retained_secs,
         int l2_secs,
         unsigned int high_survival_streak,
         ___BOOL force_contract,
         ___BOOL sweep_collapsed,
         ___SIZE_TS max_heap,
         int cap_secs,
         unsigned int *low_water_streak_io),
        (target_nb_sections,
         prev_nb_sections,
         pre_gc_nb_sections,
         retained_secs,
         l2_secs,
         high_survival_streak,
         force_contract,
         sweep_collapsed,
         max_heap,
         cap_secs,
         low_water_streak_io)
int target_nb_sections;
int prev_nb_sections;
int pre_gc_nb_sections;
int retained_secs;
int l2_secs;
unsigned int high_survival_streak;
___BOOL force_contract;
___BOOL sweep_collapsed;
___SIZE_TS max_heap;
int cap_secs;
unsigned int *low_water_streak_io;)
{
  int unit = (l2_secs > 0) ? l2_secs : 1;
  int base_nb_sections = pre_gc_nb_sections;
  ___BOOL active_growth_now = (retained_secs >= (unit << 2) || high_survival_streak >= 1u);

  if (base_nb_sections <= 0 || base_nb_sections > prev_nb_sections)
    base_nb_sections = prev_nb_sections;
  if (max_heap != 0 && cap_secs > 0 && base_nb_sections > cap_secs)
    base_nb_sections = cap_secs;

  if (force_contract || (max_heap != 0 && cap_secs <= 0) || prev_nb_sections <= 0 ||
      target_nb_sections >= prev_nb_sections)
    {
      if (low_water_streak_io != 0)
        *low_water_streak_io = 0u;
      return target_nb_sections;
    }

  /* Active working band (>= 50% of prev): keep warm base without charging
   * low_water_streak_ so temporary on-demand To-Space headroom never triggers
   * a premature collapse on cyclic peaks, never returning below target
   * and strictly respecting cap_secs when max_heap > 0. */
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
        return (base_nb_sections > target_nb_sections) ? base_nb_sections : target_nb_sections;
      *low_water_streak_io = 0u;
    }

  if (!sweep_collapsed &&
      base_nb_sections > 0 &&
      target_nb_sections < base_nb_sections)
    {
      int deadband = active_growth_now
                     ? ((base_nb_sections >> 2) + (base_nb_sections >> 3) + unit)
                     : ((base_nb_sections >> 2) + unit);
      if (base_nb_sections - target_nb_sections < deadband)
        target_nb_sections = base_nb_sections;
    }

  return target_nb_sections;
}

#endif

/*---------------------------------------------------------------------------*/

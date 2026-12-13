/* File: "_conc/concurrent_ds.h" */

/* Lock-free queue, Chase-Lev work-stealing deque, and concurrent hash-table helpers. */

#ifndef ___CONC_CONCURRENT_DS_H
#define ___CONC_CONCURRENT_DS_H

#include "prologue.h"

#define ___CONC_LFQ_SEG_SLOTS    448

#define ___CONC_LFQ_HEADER_SLOTS  48

#define ___CONC_LFQ_STRIPES       16

#define ___CONC_LFQ_STRIPE_LEN    28

/* Bijection [0, 448) <-> [48, 496) separating any 16 consecutive tickets by
 * at least 27 words (>= 216 B on 64-bit, exceeding 128 B cache lines). */
static inline int64_t ___conc_lfq_phys_slot(int64_t idx)
{
  return (int64_t)___CONC_LFQ_HEADER_SLOTS
       + ((idx & 15) * (int64_t)___CONC_LFQ_STRIPE_LEN)
       + (idx >> 4);
}

typedef enum ___conc_lfq_deq_action_enum {
  ___CONC_LFQ_DEQ_CLOSED_FAA = 0,
  ___CONC_LFQ_DEQ_ADVANCE = 1,
  ___CONC_LFQ_DEQ_EMPTY = 2,
  ___CONC_LFQ_DEQ_SHALLOW_CAS = 3,
  ___CONC_LFQ_DEQ_DEEP_FAA = 4
} ___conc_lfq_deq_action;

typedef struct ___conc_lfq_deq_decision_struct {
  ___conc_lfq_deq_action action;
  int64_t t_eff;
  unsigned int cache_store;
  int64_t cache_val;
} ___conc_lfq_deq_decision;

/* Consumer dequeue action selection with monotonic closed-segment tail-cache
 * latch and shallow-CAS hysteresis (preventing FAA overshoot when depth <= 2). */
static inline ___conc_lfq_deq_decision ___conc_lfq_deq_decide(
    int64_t t0, int64_t h0, int64_t t_live)
{
  ___conc_lfq_deq_decision d;
  d.t_eff = t0;
  d.cache_store = 0u;
  d.cache_val = t0;

  if (t0 >= ___CONC_LFQ_SEG_SLOTS)
    {
      d.action = ___CONC_LFQ_DEQ_CLOSED_FAA;
      d.t_eff = ___CONC_LFQ_SEG_SLOTS;
      d.cache_val = ___CONC_LFQ_SEG_SLOTS;
      return d;
    }

  if (h0 >= ___CONC_LFQ_SEG_SLOTS)
    {
      d.action = ___CONC_LFQ_DEQ_ADVANCE;
      return d;
    }

  if (h0 + 2 >= t0)
    {
      if (t_live > t0)
        {
          if (t_live >= ___CONC_LFQ_SEG_SLOTS)
            {
              d.cache_store = 1u;
              d.cache_val = ___CONC_LFQ_SEG_SLOTS;
              d.t_eff = ___CONC_LFQ_SEG_SLOTS;
            }
          else
            {
              if (t_live >= t0 + 16 && (t_live - h0) >= 16)
                {
                  d.cache_store = 1u;
                  d.cache_val = t_live;
                }
              d.t_eff = t_live;
            }
        }
      if (h0 >= d.t_eff)
        {
          d.action = ___CONC_LFQ_DEQ_EMPTY;
          return d;
        }
    }

  if (d.t_eff > h0 && (d.t_eff - h0) <= 2)
    d.action = ___CONC_LFQ_DEQ_SHALLOW_CAS;
  else
    d.action = ___CONC_LFQ_DEQ_DEEP_FAA;
  return d;
}

/* Amortized-fence half-batch work-stealing count: min(max_n, max(1, avail/2))
 * when avail > 0 and max_n > 0, else 0. */
static inline int64_t ___conc_ws_steal_batch_count(int64_t avail, int64_t max_n)
{
  if (avail <= 0 || max_n <= 0)
    return 0;
  {
    int64_t half = avail >> 1;
    int64_t want = (half > 1) ? half : 1;
    return (want < max_n) ? want : max_n;
  }
}

/* Exact Chase-Lev single-peer retry eligibility predicate after a failed
 * steal CAS: returns 1 iff exactly one peer raced ahead (prev_t - t_raw ==
 * fix_one) and >= 2 items remain (b_raw - prev_t > fix_one), else 0 for
 * immediate empty/thin/storm exit. */
static inline int ___conc_ws_steal_retry_eligible(
    int64_t prev_t,
    int64_t t_raw,
    int64_t b_raw,
    int64_t fix_one)
{
  return ((prev_t - t_raw) == fix_one &&
          prev_t < b_raw &&
          (b_raw - prev_t) > fix_one) ? 1 : 0;
}

/* Exact fast-path eligibility for single-pass nursery-bump concurrent-table
 * updates: admits iff concurrent SATB marking is inactive, replacement bucket
 * length is positive and does not exceed `max_fast_len`, and the local nursery
 * has at least `need_bytes` contiguous free bytes. */
static inline int ___conc_ct_set_fast_eligible(
    int satb_active,
    int64_t new_len,
    uint64_t hp_avail_bytes,
    uint64_t need_bytes,
    int64_t max_fast_len)
{
  return (satb_active == 0 &&
          new_len > 0 &&
          new_len <= max_fast_len &&
          hp_avail_bytes >= need_bytes) ? 1 : 0;
}

/* Direct-type single-pointer hot-path router for concurrent data structures:
 *   0 = exact in-module structure type pointer match + fast predicate
 *   1 = unified outlined slow host (handles cross-module UUID match,
 *       generic/slow mode, and bad-type exceptions without bloating entry) */
___CONC_ALWAYS_INLINE unsigned int ___conc_conc_direct_route(
    int is_struct,
    int same_type_ptr,
    int fast_pred)
{
  if (is_struct != 0 && same_type_ptr != 0 && fast_pred != 0)
    return 0u;
  return 1u;
}

/* Bounded retry attempt budget for outlined Chase-Lev steal retry: drops to 1
 * attempt under sustained multi-thief contention (streak >= 6) while keeping 2
 * attempts across light-to-moderate bursts so thieves spread before rotating. */
___CONC_ALWAYS_INLINE int ___conc_ws_retry_max_attempts(unsigned int streak)
{
  return (streak >= 6u) ? 1 : 2;
}

/* Post-backoff relaxed empty/thin abort guard for Chase-Lev steal retry: returns
 * 1 to abort without issuing serializing acquire/CAS barriers when the deque has
 * drained (t_cur >= b_cur) or thinned to <= step items (owner-pop contention). */
___CONC_ALWAYS_INLINE int ___conc_ws_retry_precheck_abort(
    int64_t t_cur,
    int64_t b_cur,
    int64_t step)
{
  if (step <= 0 || t_cur >= b_cur || (b_cur - t_cur) <= step)
    return 1;
  return 0;
}

/* Bounded exponential jitter spin count for Chase-Lev steal retry: effective
 * streak is clamped to [2..7] so spins stay strictly in [4..131], preserving
 * full multi-core MESI cache-line spreading while preventing unbounded stalls. */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_retry_backoff_spins(
    unsigned int streak,
    unsigned int rng)
{
  unsigned int s = (streak > 7u) ? 7u : ((streak < 2u) ? 2u : streak);
  return 4u + (rng & ((1u << s) - 1u));
}

/* Preemption-aware wrapper around `___conc_ws_retry_max_attempts`: preserves
 * full retry budget on calm hosts (`yield_thr > 64`) and caps retries to 1
 * when live AIMD feedback signals external OS preemption (`yield_thr <= 64`). */
___CONC_ALWAYS_INLINE int ___conc_ws_retry_max_attempts_adaptive(
    int base_attempts,
    unsigned int yield_thr)
{
  if (base_attempts <= 1)
    return base_attempts;
  return (yield_thr <= 64u) ? 1 : base_attempts;
}

/* Preemption-aware cap on Chase-Lev retry backoff spins: keeps full jitter
 * `[4..131]` on calm hosts (`yield_thr > 64`) and caps at 4 when external OS
 * preemption is active (`yield_thr <= 64`) so thieves rotate promptly. */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_retry_backoff_spins_adaptive(
    unsigned int base_spins,
    unsigned int yield_thr)
{
  if (yield_thr <= 64u && base_spins > 4u)
    return 4u;
  return base_spins;
}

/* Balanced preemption-aware cap on Chase-Lev steal retry backoff spins: keeps
 * full jitter [4..131] on calm hosts (`yield_thr > 64`) and caps at 16 under
 * OS preemption (`yield_thr <= 64`) so thieves avoid both long stalls and
 * aggressive victim cache-line re-bouncing. */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_retry_backoff_spins_balanced(
    unsigned int base_spins,
    unsigned int yield_thr)
{
  if (yield_thr <= 64u && base_spins > 16u)
    return 16u;
  return base_spins;
}

/* Preemption-aware producer-lag spin cap inside lock-free queue dequeue:
 * polls 16 times on calm hosts (`yield_thr > 64`) and cuts to 4 tight polls
 * (no inline relax flush) when external OS preemption is signaled. */
___CONC_ALWAYS_INLINE unsigned int ___conc_lfq_lag_spin_limit(
    unsigned int yield_thr)
{
  return (yield_thr <= 64u) ? 4u : 16u;
}

/* Dual-tier calm/preempted cap on Chase-Lev steal retry backoff spins:
 *   - preempted (`yield_thr <= 64`): cap at 16 spins
 *   - calm (`yield_thr > 64`): cap at 32 spins (eliminating ~700 ns 131-isb
 *     pipeline stalls while still covering L2 cache-line handoff latency). */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_retry_backoff_spins_dual(
    unsigned int base_spins,
    unsigned int yield_thr)
{
  unsigned int cap = (yield_thr <= 64u) ? 16u : 32u;
  return (base_spins > cap) ? cap : base_spins;
}

/* Three-tier maximum backoff shift for mask-first uniform Chase-Lev steal
 * retry backoff (avoids clamping probability-mass pile-up at the upper bound):
 *   - severe preemption   (`yield_thr <= 32`): shift 4 -> uniform [4..19] (16 slots)
 *   - moderate preemption (`yield_thr <= 64`): shift 5 -> uniform [4..35] (32 slots)
 *   - calm host           (`yield_thr >  64`): shift 6 -> uniform [4..67] (64 slots) */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_retry_backoff_max_shift(
    unsigned int yield_thr)
{
  if (yield_thr <= 32u)
    return 4u;
  if (yield_thr <= 64u)
    return 5u;
  return 6u;
}

/* Mask-first uniform three-tier Chase-Lev steal retry backoff spins:
 * clamps effective shift `eff_s` into `[2..max_shift(yield_thr)]` BEFORE
 * masking `rng`, so all `2^eff_s` spin counts in `[4, 4 + 2^eff_s - 1]` are
 * strictly equiprobable with zero convoy pile-up at the tier ceiling. */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_retry_backoff_spins_uniform(
    unsigned int streak,
    unsigned int rng,
    unsigned int yield_thr)
{
  unsigned int s = (streak < 2u) ? 2u : ((streak > 7u) ? 7u : streak);
  unsigned int max_s = ___conc_ws_retry_backoff_max_shift(yield_thr);
  unsigned int eff_s = (s > max_s) ? max_s : s;
  return 4u + (rng & ((1u << eff_s) - 1u));
}

/* Three-state decoder for a lock-free queue segment's cached consumer tail
 * slot (`svec[33]` on cache line 2, segment capacity `seg_cap = 448`):
 *   0 = open (`t0 < seg_cap`, dynamic producer tail lower bound)
 *   1 = tail-sealed (`t0 == seg_cap`, all producer tickets issued; direct FAA)
 *   2 = head-drained (`t0 > seg_cap`, all consumer tickets `0..seg_cap-1`
 *       already claimed; skip head-ticket FAA and advance segment). */
___CONC_ALWAYS_INLINE unsigned int ___conc_lfq_ct_state(
    int64_t t0,
    int64_t seg_cap)
{
  if (t0 < seg_cap)
    return 0u;
  if (t0 == seg_cap)
    return 1u;
  return 2u;
}

/* Guarded early lock-free queue segment tail-seal trigger (`svec[33]`):
 * returns 1 iff `seg_cap > 0`, `ticket` is either the final fillable ticket
 * (`seg_cap - 1`) or the first overflow ticket (`seg_cap`), and the observed
 * cached tail `cur_ct` is still strictly open (`cur_ct < seg_cap`), avoiding
 * unnecessary writes over an already sealed (`seg_cap`) or head-drained
 * (`seg_cap + 1`) latch. */
___CONC_ALWAYS_INLINE int ___conc_lfq_enq_ct_seal_needed(
    int64_t ticket,
    int64_t cur_ct,
    int64_t seg_cap)
{
  if (seg_cap <= INT64_C(0) || cur_ct >= seg_cap)
    return 0;
  return (ticket == (seg_cap - INT64_C(1)) || ticket == seg_cap) ? 1 : 0;
}

/* Preemption-aware bounded spin budget for lock-free queue successor-segment
 * linking (`svec[34]` TTAS `#f -> #t` single-allocator election):
 *   - `elected != 0`      -> 0 spins (winner allocates immediately)
 *   - `yield_thr <= 32u`  -> 8 spins (severe OS preemption)
 *   - `yield_thr <= 64u`  -> 16 spins (moderate OS preemption)
 *   - `yield_thr >  64u`  -> 24 spins (calm host, avoids stalling under oversubscription).
 * Waiters always fall back to lock-free CAS on `svec[32]` upon expiration. */
___CONC_ALWAYS_INLINE unsigned int ___conc_lfq_link_wait_spins(
    int elected,
    unsigned int yield_thr)
{
  if (elected != 0)
    return 0u;
  if (yield_thr <= 32u)
    return 8u;
  if (yield_thr <= 64u)
    return 16u;
  return 24u;
}

/* Strictly monotone latch-preserving guard for lock-free queue cached-tail
 * (`svec[33]`) updates: returns 1 iff `seg_cap > 0`, `cur_ct < seg_cap`
 * (never clobbers sealed `seg_cap` or consumer-latched head-drained
 * `seg_cap + 1`), `next_ct > cur_ct`, and `next_ct <= seg_cap`. */
___CONC_ALWAYS_INLINE int ___conc_lfq_ct_monotone_advance_needed(
    int64_t cur_ct,
    int64_t next_ct,
    int64_t seg_cap)
{
  if (seg_cap <= INT64_C(0) || cur_ct >= seg_cap)
    return 0;
  return (next_ct > cur_ct && next_ct <= seg_cap) ? 1 : 0;
}

/* Overflow-safe single-pass Chase-Lev steal bounds classifier (eliminates
 * redundant relaxed peek loads prior to acquire reads):
 *   0 = empty (`t >= b`)
 *   1 = thin (`t < b` and `min_avail > 0` and unsigned `(b - t) <= min_avail`)
 *   2 = eligible (`t < b` and either `min_avail <= 0` or `(b - t) > min_avail`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_steal_bounds_state(
    int64_t t,
    int64_t b,
    int64_t min_avail)
{
  uint64_t avail;
  if (t >= b)
    return 0u;
  if (min_avail <= INT64_C(0))
    return 2u;
  avail = (uint64_t)b - (uint64_t)t;
  return (avail <= (uint64_t)min_avail) ? 1u : 2u;
}

/* Single-use monotonic-ticket LFQ slot clearing gate: heap-allocated dequeued
 * values (`is_mem_allocated != 0`) must overwrite the consumed slot with the
 * deleted sentinel to avoid retaining dead objects until segment retirement;
 * immediate values retain no heap references and safely skip the RFO store. */
___CONC_ALWAYS_INLINE int ___conc_lfq_slot_clear_needed(
    int is_mem_allocated)
{
  return (is_mem_allocated != 0) ? 1 : 0;
}

/* Depth-matched single-peer Chase-Lev steal retry gate aligning the inline
 * fast steal abort floor with `ws_steal_retry_slow`'s post-backoff threshold:
 * returns 1 iff `prev_t > t` by exactly 1 step (`prev_t - t == 1`, rejecting
 * multi-peer CAS storms), `prev_t < b`, and remaining depth satisfies
 * `(uint64_t)b - (uint64_t)prev_t > (uint64_t)min_after_loss` (or any
 * positive remaining depth when `min_after_loss <= 0`). */
___CONC_ALWAYS_INLINE int ___conc_ws_steal_retry_depth_ok(
    int64_t prev_t,
    int64_t t,
    int64_t b,
    int64_t min_after_loss)
{
  if (prev_t <= t || prev_t >= b)
    return 0;
  if (((uint64_t)prev_t - (uint64_t)t) != UINT64_C(1))
    return 0;
  if (min_after_loss <= INT64_C(0))
    return 1;
  return (((uint64_t)b - (uint64_t)prev_t) > (uint64_t)min_after_loss) ? 1 : 0;
}

/* Post-CAS-loss continuation guard inside `ws_steal_retry_slow`: returns 1 iff
 * another retry iteration remains (`retry_idx >= 0 && max_retries > 0 &&
 * retry_idx < max_retries - 1`, overflow-safe) AND the observed steal-CAS
 * witness still satisfies `___conc_ws_steal_retry_depth_ok` with the same
 * `min_after_loss` floor enforced at loop entry (eliminating redundant backoff
 * when `b - prev_t == min_after_loss`). */
___CONC_ALWAYS_INLINE int ___conc_ws_steal_retry_continue(
    int retry_idx,
    int max_retries,
    int64_t prev_t,
    int64_t t,
    int64_t b,
    int64_t min_after_loss)
{
  if (retry_idx < 0 || max_retries <= 0 || retry_idx >= max_retries - 1)
    return 0;
  return ___conc_ws_steal_retry_depth_ok(prev_t, t, b, min_after_loss);
}

/* Classifies whether consumer cached tail `ct_p` should be refreshed after
 * observing live producer tail `t_live`:
 *   0 = no update (invalid domain, `t_live <= t0`, or sub-stride open depth)
 *   1 = open monotone advance (`t_live < cap`, `(t_live - t0) >= min_stride`,
 *       `t_live > h0`, and `(t_live - h0) >= min_stride`)
 *   2 = tail-seal candidate (`t_live >= cap`; caller still checks `cur_ct < cap`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_lfq_ct_refresh_needed(
    int64_t t0,
    int64_t h0,
    int64_t t_live,
    int64_t min_stride,
    int64_t cap)
{
  if (cap <= INT64_C(0) || min_stride <= INT64_C(0) ||
      t0 < INT64_C(0) || h0 < INT64_C(0) ||
      t0 >= cap || t_live <= t0)
    return 0u;
  if (t_live >= cap)
    return 2u;
  if ((t_live - t0) >= min_stride &&
      t_live > h0 &&
      (t_live - h0) >= min_stride)
    return 1u;
  return 0u;
}

/* Classifies the result `prev_h` of a shallow-tail head CAS (`h0 -> h0 + 1`):
 *   0 = CAS won (`prev_h == h0` and `0 <= h0 < cap`)
 *   1 = head-drained (`cap <= 0 || prev_h >= cap`; caller seals `ct_p = cap + 1`)
 *   2 = candidate-empty (`prev_h != h0`, `0 <= prev_h < cap`, `t0 < cap`, and
 *       `prev_h >= t0`; caller re-reads live `t_now` strictly after the failed
 *       CAS and returns empty iff `prev_h >= t_now` for strict linearizability)
 *   3 = contended-nonempty (route to outlined slow dequeue retry path). */
___CONC_ALWAYS_INLINE unsigned int ___conc_lfq_deq_shallow_cas_outcome(
    int64_t prev_h,
    int64_t h0,
    int64_t t0,
    int64_t cap)
{
  if (cap <= INT64_C(0) || prev_h >= cap)
    return 1u;
  if (h0 < INT64_C(0) || h0 >= cap || prev_h < INT64_C(0))
    return 3u;
  if (prev_h == h0)
    return 0u;
  if (t0 < cap && prev_h >= t0)
    return 2u;
  return 3u;
}

/* Validates even-length flat `(key, val)` bucket-vector layout and returns the
 * pair count `len / 2` iff `0 <= len <= max_len` and `(len & 1) == 0`, or `-1`
 * if negative, out of bounds, or odd. */
___CONC_ALWAYS_INLINE int64_t ___conc_ct_set_pair_copy_count(
    int64_t len,
    int64_t max_len)
{
  if (len < INT64_C(0) || max_len < INT64_C(0) ||
      len > max_len || (len & INT64_C(1)) != INT64_C(0))
    return INT64_C(-1);
  return len >> 1;
}

/* Tightened three-tier maximum backoff shift for mask-first uniform Chase-Lev
 * steal retries (1 shift step below `___conc_ws_retry_backoff_max_shift`,
 * halving dead pipeline-flush spin latency on short parallel task waves while
 * preserving uniform multi-core cache-line spreading):
 *   - severe preemption   (`yield_thr <= 32`): shift 3 -> uniform [2..9]  (8 slots)
 *   - moderate preemption (`yield_thr <= 64`): shift 4 -> uniform [2..17] (16 slots)
 *   - calm host           (`yield_thr >  64`): shift 5 -> uniform [2..33] (32 slots) */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_steal_retry_backoff_shift_tight(
    unsigned int yield_thr)
{
  if (yield_thr <= 32u)
    return 3u;
  if (yield_thr <= 64u)
    return 4u;
  return 5u;
}

/* Mask-first uniform tightened three-tier Chase-Lev steal retry backoff spins:
 * clamps effective shift `eff_s` into `[2..shift_tight(yield_thr)]` BEFORE
 * masking `rng`, so all `2^eff_s` spin counts in `[2, 2 + 2^eff_s - 1]` are
 * strictly equiprobable with zero convoy pile-up at the tier ceiling. */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_steal_retry_spins_tight(
    unsigned int streak,
    unsigned int rng,
    unsigned int yield_thr)
{
  unsigned int s = (streak < 2u) ? 2u : ((streak > 7u) ? 7u : streak);
  unsigned int max_s = ___conc_ws_steal_retry_backoff_shift_tight(yield_thr);
  unsigned int eff_s = (s > max_s) ? max_s : s;
  return 2u + (rng & ((1u << eff_s) - 1u));
}

/* Overflow-safe tiered Chase-Lev steal-CAS loss retry classifier:
 *   0 = abort immediately (empty/thin deque, `prev_t <= t`, `prev_t >= b`,
 *       or 3+-peer CAS storm `prev_t - t >= 3`)
 *   1 = single-peer race (`prev_t - t == 1` and remaining depth `> min_single`,
 *       or any positive depth when `min_single <= 0`)
 *   2 = deep two-peer race (`prev_t - t == 2`, `min_dual >= 0`, and remaining
 *       depth `> min_dual`), steering the second runner-up into jittered
 *       backoff instead of an immediate zero-backoff CAS collision. */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_steal_retry_depth_tiered(
    int64_t prev_t,
    int64_t t,
    int64_t b,
    int64_t min_single,
    int64_t min_dual)
{
  uint64_t diff;
  uint64_t rem;
  if (prev_t <= t || prev_t >= b)
    return 0u;
  diff = (uint64_t)prev_t - (uint64_t)t;
  rem = (uint64_t)b - (uint64_t)prev_t;
  if (diff == UINT64_C(1)) {
    if (min_single <= INT64_C(0))
      return 1u;
    return (rem > (uint64_t)min_single) ? 1u : 0u;
  }
  if (diff == UINT64_C(2) && min_dual >= INT64_C(0))
    return (rem > (uint64_t)min_dual) ? 2u : 0u;
  return 0u;
}

/* Unified strictly monotone target resolver for lock-free queue cached-tail
 * `ct_p` updates after `ract = ___conc_lfq_ct_refresh_needed(...)`:
 *   - returns `-1` when no store is permitted (invalid `cap`, negative or
 *     already sealed/head-drained `cur_ct >= cap`, `ract == 0`, unknown
 *     `ract > 2`, or non-advancing `t_live`)
 *   - returns `cap` when `ract == 2` and `0 <= cur_ct < cap` (monotone seal)
 *   - returns `t_live` when `ract == 1` and `0 <= cur_ct < t_live < cap`. */
___CONC_ALWAYS_INLINE int64_t ___conc_lfq_ct_refresh_store_val(
    int64_t cur_ct,
    int64_t t_live,
    unsigned int ract,
    int64_t cap)
{
  if (cap <= INT64_C(0) || cur_ct < INT64_C(0) || cur_ct >= cap || ract == 0u)
    return INT64_C(-1);
  if (ract == 2u)
    return cap;
  if (ract == 1u && t_live > cur_ct && t_live < cap)
    return t_live;
  return INT64_C(-1);
}

/* Segment-transition step resolver for outlined lock-free queue dequeue loops:
 *   0 = stay in current segment (`cap > 0 && 0 <= h0 < cap`)
 *   1 = queue empty (`cap <= 0 || (h0 >= cap && !has_next)`)
 *   2 = CAS matched: advance directly to already-acquired `nxt` without
 *       reloading `hc[0]`
 *   3 = CAS missed (`h0 >= cap && has_next && !cas_matched`) or negative `h0`:
 *       reload `hc[0]` with acquire ordering before retrying. */
___CONC_ALWAYS_INLINE unsigned int ___conc_lfq_seg_advance_action(
    int64_t h0,
    int64_t cap,
    int has_next,
    int cas_matched)
{
  if (cap <= INT64_C(0))
    return 1u;
  if (h0 < INT64_C(0))
    return 3u;
  if (h0 < cap)
    return 0u;
  if (!has_next)
    return 1u;
  return cas_matched ? 2u : 3u;
}

/* Non-reentrant persistent-list CAS retry classifier for acquire-loaded
 * 1-slot kernel registries (e.g., finalizing threads and final-will lists):
 *   0 = no-op exit (enter when already present, or leave when absent)
 *   1 = committed exit (CAS matched the acquire-loaded head)
 *   2 = retry with the acquire-loaded `prev` head returned by failed CAS. */
___CONC_ALWAYS_INLINE unsigned int ___conc_cas_list_retry_action(
    int is_enter,
    int member_found,
    int cas_matched)
{
  if (is_enter != 0) {
    if (member_found != 0)
      return 0u;
    return (cas_matched != 0) ? 1u : 2u;
  }
  if (member_found == 0)
    return 0u;
  return (cas_matched != 0) ? 1u : 2u;
}

/* Exact trichotomy of a lock-free queue segment slot word:
 *   0 = empty (producer lag or unclaimed)
 *   1 = deleted (consumed or cancelled)
 *   2 = published payload value. */
___CONC_ALWAYS_INLINE unsigned int ___conc_lfq_slot_state(
    uint64_t val,
    uint64_t empty_sent,
    uint64_t del_sent)
{
  if (val == empty_sent)
    return 0u;
  if (val == del_sent)
    return 1u;
  return 2u;
}

/* Single unsigned range predicate identifying the two segment enqueue tickets
 * that trigger a cached-tail seal (t == cap - 1 or t == cap, for cap >= 1). */
___CONC_ALWAYS_INLINE int ___conc_lfq_enq_ticket_is_seal_edge(
    int64_t t,
    int64_t cap)
{
  if (cap <= INT64_C(0) || t < cap - INT64_C(1))
    return 0;
  return (((uint64_t)t - (uint64_t)(cap - INT64_C(1))) <= UINT64_C(1)) ? 1 : 0;
}

#define ___CONC_LFQ_CL28_STRIPES           28u

#define ___CONC_LFQ_CL28_WORDS             16u

/* Bijection `[0, 448) <-> [48, 496)` arranging 448 slots as 28 stripes of
 * 16 words (128 bytes per stripe on 64-bit) so any 28 consecutive tickets land
 * on 28 distinct 128-byte cache lines (+75% separation over 16x28). */
___CONC_ALWAYS_INLINE int64_t ___conc_lfq_phys_slot_cl28(int64_t idx)
{
  uint32_t u = (uint32_t)idx;
  uint32_t stripe = u % ___CONC_LFQ_CL28_STRIPES;
  uint32_t within = u / ___CONC_LFQ_CL28_STRIPES;
  return (int64_t)___CONC_LFQ_HEADER_SLOTS
       + (int64_t)(stripe << 4u)
       + (int64_t)within;
}

/* Exact inverse of `___conc_lfq_phys_slot_cl28` mapping `[48, 496) -> [0, 448)`,
 * returning -1 for out-of-range physical indices. */
___CONC_ALWAYS_INLINE int64_t ___conc_lfq_phys_slot_cl28_inv(int64_t phys)
{
  uint32_t off;
  if (phys < (int64_t)___CONC_LFQ_HEADER_SLOTS ||
      phys >= (int64_t)(___CONC_LFQ_HEADER_SLOTS + ___CONC_LFQ_SEG_SLOTS))
    return INT64_C(-1);
  off = (uint32_t)(phys - (int64_t)___CONC_LFQ_HEADER_SLOTS);
  return (int64_t)((off & 15u) * ___CONC_LFQ_CL28_STRIPES + (off >> 4u));
}

/* Unified single-path Chase-Lev steal retry backoff spins algebraically equal
 * to `(streak <= 3) ? spins_tight : spins_uniform` for all inputs, eliminating
 * duplicated clamp/shift/mask branches while keeping sustained backoff intact. */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_steal_retry_spins_unified(
    unsigned int streak,
    unsigned int rng,
    unsigned int yield_thr)
{
  unsigned int s = (streak < 2u) ? 2u : ((streak > 7u) ? 7u : streak);
  unsigned int light = (streak <= 3u) ? 1u : 0u;
  unsigned int base_max = (yield_thr <= 32u) ? 4u : ((yield_thr <= 64u) ? 5u : 6u);
  unsigned int max_s = base_max - light;
  unsigned int eff_s = (s > max_s) ? max_s : s;
  unsigned int base_spins = 4u - (light << 1u);
  return base_spins + (rng & ((1u << eff_s) - 1u));
}

/* Order-preserving tagged fixnum non-empty check (`t_raw < b_raw` iff `t < b`
 * for zero-tagged signed fixnums), skipping two arithmetic shifts on empty polls. */
___CONC_ALWAYS_INLINE int ___conc_ws_steal_raw_nonempty(
    int64_t t_raw,
    int64_t b_raw)
{
  return (t_raw < b_raw) ? 1 : 0;
}

#define ___CONC_LFQ_CL28_RECIP 73u

#define ___CONC_LFQ_CL28_RSHIFT 9u

/* Exact small-domain 28-stripe cache-line-spread bijection `[0, 448) -> [48, 496)`.
 * Uses `within = (((u >> 2) + 1) * 73) >> 9`, which equals `u / 28` exactly for
 * all `0 <= u < 2072` (covering `[0, 448)`), replacing 64-bit magic `umull`. */
___CONC_ALWAYS_INLINE int64_t ___conc_lfq_phys_slot_cl28_fast(int64_t idx)
{
  uint32_t u = (uint32_t)idx;
  uint32_t within = (((u >> 2u) + 1u) * ___CONC_LFQ_CL28_RECIP) >> ___CONC_LFQ_CL28_RSHIFT;
  uint32_t stripe = u - (within * ___CONC_LFQ_CL28_STRIPES);
  return (int64_t)___CONC_LFQ_HEADER_SLOTS
       + (int64_t)(stripe << 4u)
       + (int64_t)within;
}

/* Three-tier preemption-aware producer-lag spin cap inside LFQ dequeue:
 * aborts fast (4 polls) under severe OS preemption (`yield_thr <= 16`), polls
 * 12 tight cycles under moderate contention (`<= 64`) to ride out cross-core
 * L2 transfers without premature slot cancellation, and caps calm polls at 24. */
___CONC_ALWAYS_INLINE unsigned int ___conc_lfq_lag_spin_limit_tiered(
    unsigned int yield_thr)
{
  if (yield_thr <= 16u)
    return 4u;
  if (yield_thr <= 64u)
    return 12u;
  return 24u;
}

/* Returns 1 to emit a polite CPU relax during calm producer-lag polling once
 * `wspins >= 12`, avoiding pipeline-flush stalls on short tight polls. */
___CONC_ALWAYS_INLINE int ___conc_lfq_lag_relax_due(
    unsigned int wspins,
    unsigned int yield_thr)
{
  return (yield_thr > 64u && wspins >= 12u) ? 1 : 0;
}

/* Overflow-safe tagged-fixnum near-tail predicate: equivalent to
 * `h0 + margin >= t0` for zero-tagged signed fixnums (`x_raw = x << 3`)
 * when `margin_raw >= 0`, skipping two arithmetic right shifts on deep polls. */
___CONC_ALWAYS_INLINE int ___conc_lfq_raw_near_tail(
    int64_t h0_raw,
    int64_t t0_raw,
    int64_t margin_raw)
{
  if (t0_raw <= h0_raw)
    return 1;
  if (margin_raw < INT64_C(0))
    return 0;
  return (((uint64_t)t0_raw - (uint64_t)h0_raw) <= (uint64_t)margin_raw) ? 1 : 0;
}

/* Pre-hoisted Chase-Lev steal-retry exponent ceiling derived from `yield_thr`
 * (`4` severe `<= 32`, `5` moderate `<= 64`, `6` calm `> 64`), freeing the
 * `yield_thr` register before entering the retry loop. */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_retry_base_max(
    unsigned int yield_thr)
{
  return (yield_thr <= 32u) ? 4u : ((yield_thr <= 64u) ? 5u : 6u);
}

/* Unified Chase-Lev steal-retry jitter spins using pre-hoisted `base_max`.
 * Algebraically equal to `___conc_ws_steal_retry_spins_unified(streak, rng, yield_thr)`
 * whenever `base_max == ___conc_ws_retry_base_max(yield_thr)`. */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_steal_retry_spins_premax(
    unsigned int streak,
    unsigned int rng,
    unsigned int base_max)
{
  unsigned int s = (streak < 2u) ? 2u : ((streak > 7u) ? 7u : streak);
  unsigned int light = (streak <= 3u) ? 1u : 0u;
  unsigned int bmax = (base_max < 1u) ? 1u : ((base_max > 6u) ? 6u : base_max);
  unsigned int max_s = bmax - light;
  unsigned int eff_s = (s > max_s) ? max_s : s;
  unsigned int base_spins = 4u - (light << 1u);
  return base_spins + (rng & ((1u << eff_s) - 1u));
}

/* Overflow-safe tagged-fixnum Chase-Lev depth guard: equivalent to
 * `___conc_ws_steal_bounds_state(t, b, min_depth) == 2u` for zero-tagged
 * signed fixnums (`x_raw = x << 3`) when `min_raw >= 0`. */
___CONC_ALWAYS_INLINE int ___conc_ws_steal_raw_deep(
    int64_t t_raw,
    int64_t b_raw,
    int64_t min_raw)
{
  if (b_raw <= t_raw)
    return 0;
  if (min_raw < INT64_C(0))
    return 1;
  return (((uint64_t)b_raw - (uint64_t)t_raw) > (uint64_t)min_raw) ? 1 : 0;
}

/* Zero-shift tagged-mask concurrent-table bucket byte offset: equals
 * `((hash64 >> 32) & mask) << tag_bits` whenever `mask_tagged == mask << tag_bits`
 * with `mask < 2^32` and `tag_bits < 32`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_ct_hash_byte_off(
    uint64_t hash64,
    uint64_t mask_tagged,
    unsigned int tag_bits)
{
  if (tag_bits >= 32u)
    return UINT64_C(0);
  return (hash64 >> (32u - tag_bits)) & mask_tagged;
}

#define ___CONC_LFQ_CT_REFRESH_STRIDE 8

/* Tightened three-tier Chase-Lev steal-retry exponent ceiling (`3` severe
 * `<= 32`, `4` moderate `<= 64`, `5` calm `> 64`), bounding pipeline-flush
 * backoff inside `[2..11]` severe, `[2..19]` moderate, and `[2..35]` calm. */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_retry_base_max_tight(
    unsigned int yield_thr)
{
  return (yield_thr <= 32u) ? 3u : ((yield_thr <= 64u) ? 4u : 5u);
}

/* Pure Chase-Lev steal-retry per-slot streak update with periodic 1/8 decay
 * from ceiling 7 back to 4 (always yielding a value in `[1, 7]`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_retry_next_streak(
    int same_slot,
    unsigned int cur_streak,
    unsigned int rng)
{
  if (same_slot == 0)
    return 2u;
  if (cur_streak < 7u)
    return cur_streak + 1u;
  return ((rng & 7u) == 0u) ? 4u : 7u;
}

/* Overflow-safe tagged-fixnum Chase-Lev retry continuation predicate using a
 * single countdown (`rem_after = rem_retries - 1`) and explicit tagged unit
 * `step_raw` (`___FIX(1)`), avoiding three right-shifts and one live counter. */
___CONC_ALWAYS_INLINE int ___conc_ws_steal_retry_raw_continue(
    int rem_after,
    int64_t prev_t_raw,
    int64_t t_raw,
    int64_t b_raw,
    int64_t step_raw,
    int64_t min_raw)
{
  if (rem_after <= 0 || step_raw <= INT64_C(0) ||
      prev_t_raw <= t_raw || b_raw <= prev_t_raw)
    return 0;
  if (((uint64_t)prev_t_raw - (uint64_t)t_raw) != (uint64_t)step_raw)
    return 0;
  if (min_raw < INT64_C(0))
    return 1;
  return (((uint64_t)b_raw - (uint64_t)prev_t_raw) > (uint64_t)min_raw) ? 1 : 0;
}

/* Tagged-fixnum 3-state consumer cached tail classifier:
 *   0 = open (`t0_raw < cap_raw`)
 *   1 = tail-sealed (`t0_raw == cap_raw`)
 *   2 = head-drained (`t0_raw > cap_raw`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_lfq_ct_raw_state(
    int64_t t0_raw,
    int64_t cap_raw)
{
  if (t0_raw < cap_raw)
    return 0u;
  if (t0_raw == cap_raw)
    return 1u;
  return 2u;
}

/* Overflow-safe tagged-fixnum consumer cached tail refresh classifier,
 * algebraically isomorphic to `___conc_lfq_ct_refresh_needed` when scaled by
 * `1 << TB`:
 *   0 = skip write
 *   1 = open monotone advance (`t_live_raw < cap_raw`, advance >= stride_raw)
 *   2 = monotone seal at `cap_raw` (`t_live_raw >= cap_raw`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_lfq_ct_refresh_raw_needed(
    int64_t t0_raw,
    int64_t h0_raw,
    int64_t t_live_raw,
    int64_t stride_raw,
    int64_t cap_raw)
{
  if (cap_raw <= INT64_C(0) || stride_raw <= INT64_C(0) ||
      t0_raw < INT64_C(0) || h0_raw < INT64_C(0) ||
      t0_raw >= cap_raw || t_live_raw <= t0_raw)
    return 0u;
  if (t_live_raw >= cap_raw)
    return 2u;
  if (((uint64_t)t_live_raw - (uint64_t)t0_raw) >= (uint64_t)stride_raw &&
      t_live_raw > h0_raw &&
      ((uint64_t)t_live_raw - (uint64_t)h0_raw) >= (uint64_t)stride_raw)
    return 1u;
  return 0u;
}

/* Tagged-fixnum monotone consumer cached tail store value resolver: returns
 * `-1` when no write is allowed (strictly preserving sealed `== cap_raw` and
 * head-drained `> cap_raw` sentinels), `cap_raw` on seal (`ract == 2`), or
 * `t_live_raw` on open monotone advance (`ract == 1`, `cur_ct_raw < t_live_raw < cap_raw`). */
___CONC_ALWAYS_INLINE int64_t ___conc_lfq_ct_refresh_raw_store(
    int64_t cur_ct_raw,
    int64_t t_live_raw,
    unsigned int ract,
    int64_t cap_raw)
{
  if (cap_raw <= INT64_C(0) || cur_ct_raw < INT64_C(0) ||
      cur_ct_raw >= cap_raw || ract == 0u)
    return INT64_C(-1);
  if (ract == 2u)
    return cap_raw;
  if (ract == 1u && t_live_raw > cur_ct_raw && t_live_raw < cap_raw)
    return t_live_raw;
  return INT64_C(-1);
}

/* Tagged-fixnum shallow dequeue CAS outcome classifier, algebraically
 * isomorphic to `___conc_lfq_deq_shallow_cas_outcome`:
 *   0 = won CAS (`prev_h_raw == h0_raw`)
 *   1 = segment closed (`cap_raw <= 0` or `prev_h_raw >= cap_raw`)
 *   2 = lost CAS at/past open cached tail (`t0_raw < cap_raw && prev_h_raw >= t0_raw`)
 *   3 = lost CAS below cached tail or invalid negative index (retry). */
___CONC_ALWAYS_INLINE unsigned int ___conc_lfq_deq_shallow_cas_raw_outcome(
    int64_t prev_h_raw,
    int64_t h0_raw,
    int64_t t0_raw,
    int64_t cap_raw)
{
  if (cap_raw <= INT64_C(0) || prev_h_raw >= cap_raw)
    return 1u;
  if (h0_raw < INT64_C(0) || h0_raw >= cap_raw || prev_h_raw < INT64_C(0))
    return 3u;
  if (prev_h_raw == h0_raw)
    return 0u;
  if (t0_raw < cap_raw && prev_h_raw >= t0_raw)
    return 2u;
  return 3u;
}

/* Direct tagged-fixnum LFQ enqueue seal-edge predicate: returns 1 iff `t_raw`
 * equals the final live slot `last_raw` (`___FIX(cap - 1)`) or the first
 * closed ticket `cap_raw` (`___FIX(cap)`), skipping a shift on non-edge tickets. */
___CONC_ALWAYS_INLINE int ___conc_lfq_enq_ticket_raw_seal_edge(
    int64_t t_raw,
    int64_t last_raw,
    int64_t cap_raw)
{
  if (cap_raw <= INT64_C(0) || last_raw >= cap_raw)
    return 0;
  return (t_raw == last_raw || t_raw == cap_raw) ? 1 : 0;
}

/* Overflow-free byte-domain eligibility check for inline copy-on-write
 * concurrent-table fast updates, eliminating parallel word/pair counters. */
___CONC_ALWAYS_INLINE int ___conc_ct_set_fast_bytes_ok(
    int satb_act,
    uint64_t cur_bytes,
    int is_insert,
    uint64_t avail_bytes,
    uint64_t hdr_bytes,
    uint64_t pair_bytes,
    uint64_t max_bytes)
{
  uint64_t add_b;
  uint64_t new_b;
  if (satb_act != 0 || pair_bytes == UINT64_C(0) ||
      (cur_bytes % pair_bytes) != UINT64_C(0))
    return 0;
  add_b = (is_insert != 0) ? pair_bytes : UINT64_C(0);
  if (cur_bytes > max_bytes || add_b > max_bytes - cur_bytes)
    return 0;
  new_b = cur_bytes + add_b;
  if (new_b == UINT64_C(0) || avail_bytes < hdr_bytes ||
      new_b > avail_bytes - hdr_bytes)
    return 0;
  return 1;
}

#define ___CONC_LFQ_CT_REFRESH_STRIDE_LOW 4

/* Preemption-adaptive consumer cached-tail refresh stride (tagged or untagged):
 * returns `stride_low_raw` under host contention (`yield_thr <= 64`) so
 * consumers avoid repeating cross-line live-tail reads, and `stride_hi_raw`
 * on calm hosts (`yield_thr > 64`) to coalesce CL2 writes. */
___CONC_ALWAYS_INLINE int64_t ___conc_lfq_ct_refresh_stride_raw_adaptive(
    unsigned int yield_thr,
    int64_t stride_low_raw,
    int64_t stride_hi_raw)
{
  return (yield_thr <= 64u) ? stride_low_raw : stride_hi_raw;
}

/* Open-branch LFQ enqueue seal-edge predicate: returns 1 iff `cap > 0` and
 * `t == cap - 1` (final live slot). Safe against signed overflow because
 * `cap > 0` implies `cap - 1 >= 0`. */
___CONC_ALWAYS_INLINE int ___conc_lfq_enq_open_ticket_is_last(
    int64_t t,
    int64_t cap)
{
  return (cap > INT64_C(0) && t == (cap - INT64_C(1))) ? 1 : 0;
}

/* Closed-branch LFQ enqueue seal-edge predicate: returns 1 iff `cap > 0` and
 * `t == cap` (first closed ticket). Together with the open-branch predicate,
 * exactly partitions `___conc_lfq_enq_ticket_is_seal_edge`. */
___CONC_ALWAYS_INLINE int ___conc_lfq_enq_closed_ticket_is_first(
    int64_t t,
    int64_t cap)
{
  return (cap > INT64_C(0) && t == cap) ? 1 : 0;
}

/* Tagged-fixnum open-branch LFQ enqueue seal-edge predicate (`t_raw == last_raw`
 * when `cap_raw > 0 && last_raw < cap_raw`). */
___CONC_ALWAYS_INLINE int ___conc_lfq_enq_open_ticket_is_last_raw(
    int64_t t_raw,
    int64_t last_raw,
    int64_t cap_raw)
{
  return (cap_raw > INT64_C(0) && last_raw < cap_raw && t_raw == last_raw) ? 1 : 0;
}

/* Tagged-fixnum closed-branch LFQ enqueue seal-edge predicate (`t_raw == cap_raw`
 * when `cap_raw > 0`). */
___CONC_ALWAYS_INLINE int ___conc_lfq_enq_closed_ticket_is_first_raw(
    int64_t t_raw,
    int64_t cap_raw)
{
  return (cap_raw > INT64_C(0) && t_raw == cap_raw) ? 1 : 0;
}

/* Saturating relax-cadence period (`4 * lag_lim`) for bounded producer-lag
 * dequeue waiting, preventing unsigned shift overflow on large inputs. */
___CONC_ALWAYS_INLINE unsigned int ___conc_lfq_lag_spin_relax_period(
    unsigned int lag_lim)
{
  const unsigned int umax = ~0u;
  return (lag_lim > (umax >> 2u)) ? umax : (lag_lim << 2u);
}

/* Overflow-free byte-domain predicate verifying that a `(key, val)` pair of
 * size `pair_bytes` starting at `off_bytes` fits inside a bucket vector of
 * length `bbytes`. */
___CONC_ALWAYS_INLINE int ___conc_ct_bucket_has_pair_at(
    uint64_t bbytes,
    uint64_t off_bytes,
    uint64_t pair_bytes)
{
  return (pair_bytes != UINT64_C(0) &&
          off_bytes <= bbytes &&
          pair_bytes <= (bbytes - off_bytes)) ? 1 : 0;
}

/* Overflow-free byte-domain predicate certifying that `pos_bytes` denotes an
 * aligned, in-bounds existing `(key, val)` pair inside `cur_bytes`. */
___CONC_ALWAYS_INLINE int ___conc_ct_update_found_valid(
    uint64_t pos_bytes,
    uint64_t cur_bytes,
    uint64_t pair_bytes)
{
  return (pair_bytes != UINT64_C(0) &&
          pos_bytes < cur_bytes &&
          (pos_bytes % pair_bytes) == UINT64_C(0) &&
          pair_bytes <= (cur_bytes - pos_bytes)) ? 1 : 0;
}

/* Overflow-free byte-domain eligibility check for update-only inline
 * copy-on-write concurrent-table writes (existing key; vector length stays
 * equal to `cur_bytes`). Strictly isomorphic to `___conc_ct_set_fast_bytes_ok`
 * with `is_insert == 0`. */
___CONC_ALWAYS_INLINE int ___conc_ct_update_fast_bytes_ok(
    int satb_act,
    uint64_t cur_bytes,
    uint64_t avail_bytes,
    uint64_t hdr_bytes,
    uint64_t pair_bytes,
    uint64_t max_bytes)
{
  if (satb_act != 0 || pair_bytes == UINT64_C(0) ||
      cur_bytes == UINT64_C(0) || cur_bytes > max_bytes ||
      (cur_bytes % pair_bytes) != UINT64_C(0))
    return 0;
  if (avail_bytes < hdr_bytes || cur_bytes > (avail_bytes - hdr_bytes))
    return 0;
  return 1;
}

/* Exact tagged-fixnum (`tag_bits == 3, word_size == 8`) 28-stripe cache-line-
 * spread byte-offset bijection `{0, 8, ..., 447*8} -> {48*8, ..., 495*8}`.
 * Equals `(uint64_t)___conc_lfq_phys_slot_cl28_fast(idx) << 3` for all
 * `0 <= idx < 448` with `idx_raw == idx << 3`, avoiding both input untag and
 * output word-index scaling shifts. */
___CONC_ALWAYS_INLINE uint64_t ___conc_lfq_phys_slot_byte_off_cl28_raw(
    int64_t idx_raw)
{
  uint32_t u_raw = (uint32_t)idx_raw;
  uint32_t within = (((u_raw >> 5u) + 1u) * ___CONC_LFQ_CL28_RECIP) >> ___CONC_LFQ_CL28_RSHIFT;
  uint32_t stripe_b = u_raw - (within * (___CONC_LFQ_CL28_STRIPES << 3u));
  return ((uint64_t)___CONC_LFQ_HEADER_SLOTS << 3u)
       + ((uint64_t)stripe_b << 4u)
       + ((uint64_t)within << 3u);
}

/* Overflow-safe tagged-fixnum open-ticket predicate for LFQ enqueue: returns 1
 * iff `cap_raw > 0` and `0 <= t_raw < cap_raw`. */
___CONC_ALWAYS_INLINE int ___conc_lfq_enq_ticket_open_raw(
    int64_t t_raw,
    int64_t cap_raw)
{
  return (cap_raw > INT64_C(0) && t_raw >= INT64_C(0) && t_raw < cap_raw) ? 1 : 0;
}

/* Direct LFQ slot value predicate: returns 1 iff `raw_val` is neither
 * `empty_sent` nor `del_sent` (identical to `___conc_lfq_slot_state == 2u`). */
___CONC_ALWAYS_INLINE int ___conc_lfq_slot_is_value(
    uint64_t raw_val,
    uint64_t empty_sent,
    uint64_t del_sent)
{
  return (raw_val != empty_sent && raw_val != del_sent) ? 1 : 0;
}

/* Zero-shift tagged-fixnum (`tag_bits == log2(word_size)`) ring-buffer byte
 * offset for Chase-Lev deques: `(idx << k) & (mask << k) == (idx & mask) << k`
 * for every non-negative shift width `k` and arbitrary signed `idx`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_ws_slot_byte_off_raw(
    int64_t idx_raw,
    int64_t mask_raw)
{
  return (uint64_t)idx_raw & (uint64_t)mask_raw;
}

/* Overflow-safe zero-shift tagged-fixnum initial Chase-Lev steal retry guard:
 * strictly isomorphic to `___conc_ws_steal_retry_depth_tiered(prev_t, t, b,
 * min_single, -1) != 0u` for zero-tagged fixnums (`x_raw = x << k`,
 * `step_raw = 1 << k`, `min_raw = min_single << k`). */
___CONC_ALWAYS_INLINE int ___conc_ws_steal_raw_retry_single(
    int64_t prev_t_raw,
    int64_t t_raw,
    int64_t b_raw,
    int64_t step_raw,
    int64_t min_raw)
{
  uint64_t diff;
  uint64_t rem;
  if (step_raw <= INT64_C(0) || prev_t_raw <= t_raw || prev_t_raw >= b_raw)
    return 0;
  diff = (uint64_t)prev_t_raw - (uint64_t)t_raw;
  if (diff != (uint64_t)step_raw)
    return 0;
  if (min_raw <= INT64_C(0))
    return 1;
  rem = (uint64_t)b_raw - (uint64_t)prev_t_raw;
  return (rem > (uint64_t)min_raw) ? 1 : 0;
}

/* Tagged-fixnum three-way Dekker owner-pop classifier for Chase-Lev deques:
 *   0 = empty (`t_raw > b_raw`)
 *   1 = single-element last-item CAS race (`t_raw == b_raw`)
 *   2 = exclusive owner pop (`t_raw < b_raw`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_pop_raw_state(
    int64_t t_raw,
    int64_t b_raw)
{
  if (t_raw > b_raw)
    return 0u;
  return (t_raw == b_raw) ? 1u : 2u;
}

/* Overflow-safe tagged-fixnum capacity check for Chase-Lev owner push:
 * returns 1 iff `cap_raw <= 0` or `b_raw - cached_t_raw >= cap_raw`. */
___CONC_ALWAYS_INLINE int ___conc_ws_push_raw_full(
    int64_t b_raw,
    int64_t cached_t_raw,
    int64_t cap_raw)
{
  if (cap_raw <= INT64_C(0))
    return 1;
  if (b_raw < cached_t_raw)
    return 0;
  return (((uint64_t)b_raw - (uint64_t)cached_t_raw) >= (uint64_t)cap_raw) ? 1 : 0;
}

/* Pure non-degenerate xorshift32 backoff PRNG step with zero-state seeding so
 * callers can hoist RNG state into a local register across retry loops and
 * never stall at zero (even when `ps_seed == 0x9e3779b9u`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_ws_retry_rng_step(
    unsigned int rng,
    unsigned int ps_seed)
{
  uint32_t r = (uint32_t)rng;
  if (r == UINT32_C(0))
    {
      r = (uint32_t)ps_seed ^ UINT32_C(0x9e3779b9);
      if (r == UINT32_C(0))
        r = UINT32_C(0x9e3779b9);
    }
  r ^= r << 13u;
  r ^= r >> 17u;
  r ^= r << 5u;
  return (unsigned int)r;
}

/* Atomic memory-order code for copy-on-write concurrent-table bucket
 * publication CAS when the prior bucket was already acquire-loaded:
 *   - `need_prev_read == 0`: release (`2`, fail relaxed) when CAS losers
 *     discard `prev` and reload with acquire on retry.
 *   - `need_prev_read != 0`: acquire-release (`3`, fail acquire) when a caller
 *     inspects the returned `prev` bucket directly. */
___CONC_ALWAYS_INLINE int ___conc_ct_cow_publish_cas_order(int need_prev_read)
{
  return (need_prev_read == 0) ? 2 : 3;
}

/* Direct preemption-aware relax predicate for LFQ producer-lag polling:
 * algebraically identical to passing
 * `___conc_lfq_lag_spin_relax_period(___conc_lfq_lag_spin_limit_tiered(ythr))`
 * into `___conc_lfq_lag_relax_due`, without the redundant multiply by 4. */
___CONC_ALWAYS_INLINE int ___conc_lfq_lag_relax_due_direct(
    unsigned int wspins,
    unsigned int yield_thr)
{
  return (yield_thr > 64u && wspins >= 12u) ? 1 : 0;
}

/* Bounded loop continuation predicate for LFQ producer-lag polling:
 * continues strictly while slot holds `empty_sent` and `wspins < lag_lim`. */
___CONC_ALWAYS_INLINE int ___conc_lfq_lag_spin_leaf_continue(
    unsigned int wspins,
    unsigned int lag_lim,
    uint64_t val_raw,
    uint64_t empty_sent)
{
  return (val_raw == empty_sent && wspins < lag_lim) ? 1 : 0;
}

#endif /* ___CONC_CONCURRENT_DS_H */

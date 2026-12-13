/* File: "_conc/sched_yield.h" */

/* SMP scheduler yield/steal, AIMD contention control, interrupt spin, and barrier helpers. */

#ifndef ___CONC_SCHED_YIELD_H
#define ___CONC_SCHED_YIELD_H

#include "prologue.h"

typedef enum ___conc_yield_kind_enum {
  ___CONC_YIELD_RELAX = 0,
  ___CONC_YIELD_OS_HINT = 1,
  ___CONC_YIELD_STEAL_LO = 2,
  ___CONC_YIELD_STEAL_HI = 3
} ___conc_yield_kind;

typedef struct ___conc_yield_decision_struct {
  ___conc_yield_kind kind;
  int64_t target;         /* victim id (>= 0) for STEAL_LO, encoded hi offset (< 0) for STEAL_HI */
  unsigned int relax_n;   /* CPU_RELAX iterations in [1..16] when kind == RELAX */
  unsigned int next_streak;
} ___conc_yield_decision;

/* Capped 3-tier empty-yield relax budget (max 4): on Apple Silicon / ARM64
 * each ISB flushes the fetch/ROB pipeline (~40-60 cycles), so capping at 4
 * avoids multi-hundred-cycle stalls before peer/work rechecks while keeping
 * OS-hint cadence controlled by `thr`. */
static inline unsigned int ___conc_yield_relax_iters(unsigned int streak)
{
  if (streak < 8u) return 1u;
  if (streak < 24u) return 2u;
  return 4u;
}

/* Compute next empty-runqueue yield action given:
 *   streak      : already-incremented empty-yield streak (>= 1)
 *   thr         : OS-hint yield threshold (>= 1)
 *   np          : active VM processor count (>= 1)
 *   sid         : caller processor id (0 <= sid < np)
 *   word_width  : bit width of runq_nonempty_mask_ (32 or 64)
 *   runq_mask   : low-bank nonempty peer bitmap
 *   runq_hi     : count of nonempty peers with id >= word_width */
static inline ___conc_yield_decision ___conc_yield_decide(
    unsigned int streak,
    unsigned int thr,
    int64_t np,
    int64_t sid,
    unsigned int word_width,
    uint64_t runq_mask,
    int64_t runq_hi)
{
  ___conc_yield_decision d;
  d.kind = ___CONC_YIELD_RELAX;
  d.target = 0;
  d.relax_n = 0u;
  d.next_streak = streak;

  if (np > 1 && (streak == 1u || (streak & 7u) == 0u))
    {
      uint64_t valid;
      uint64_t peers;
      if (word_width >= 64u)
        {
          valid = (np >= 64) ? ~UINT64_C(0) : ((UINT64_C(1) << (unsigned int)np) - UINT64_C(1));
        }
      else
        {
          uint64_t full = (UINT64_C(1) << word_width) - UINT64_C(1);
          valid = (np >= (int64_t)word_width) ? full : ((UINT64_C(1) << (unsigned int)np) - UINT64_C(1));
        }
      peers = runq_mask & valid;
      if (sid >= 0 && sid < (int64_t)word_width)
        peers &= ~(UINT64_C(1) << (unsigned int)sid);

      if (peers != 0u)
        {
          int64_t lo_n = (np < (int64_t)word_width) ? np : (int64_t)word_width;
          uint64_t sid_u = (sid >= 0) ? (uint64_t)sid : UINT64_C(0);
          unsigned int rot = (unsigned int)((sid_u + UINT64_C(1) + (uint64_t)(streak >> 2u)) % (uint64_t)lo_n);
          uint64_t hi_bits = (rot < 64u) ? (peers >> rot) : 0u;
          uint64_t bits = (hi_bits != 0u) ? hi_bits : peers;
          int64_t off = (hi_bits != 0u) ? (int64_t)rot : 0;
          unsigned int bit = ___conc_ctz_u64(bits);
          if (streak >= thr)
            d.next_streak = 0u;
          d.kind = ___CONC_YIELD_STEAL_LO;
          d.target = off + (int64_t)bit;
          return d;
        }
      else if (np > (int64_t)word_width && runq_hi > 0)
        {
          if (streak >= thr)
            d.next_streak = 0u;
          d.kind = ___CONC_YIELD_STEAL_HI;
          d.target = -1 - (int64_t)((streak >> 2u) & 0x3fffu);
          return d;
        }
    }

  if (streak >= thr)
    {
      d.kind = ___CONC_YIELD_OS_HINT;
      d.next_streak = 0u;
    }
  else
    {
      d.kind = ___CONC_YIELD_RELAX;
      d.relax_n = ___conc_yield_relax_iters(streak);
    }
  return d;
}

/* Exact 1-argument fast-route guard for public mutex-lock! / mutex-unlock!:
 * admits the uncontended 1-argument fast path iff arg1 is a mutex and the
 * first optional argument (timeout or condvar) is absent. */
static inline int ___conc_mutex_public_fast_route(
    int is_mutex,
    int opt1_absent)
{
  return (is_mutex != 0 && opt1_absent != 0) ? 1 : 0;
}

/* Exact unlock-path classifier for anonymously locked mailbox mutexes:
 *   0 = fast anonymous unlock (no waiter, non-thread owner)
 *   1 = waiter out-of-line handoff (at least one blocked thread)
 *   2 = defensive thread-owner slow fallback (invariant violation guard) */
static inline unsigned int ___conc_mailbox_unlock_kind(
    int has_waiter,
    int is_thread_owner)
{
  if (has_waiter != 0)
    return 1u;
  if (is_thread_owner != 0)
    return 2u;
  return 0u;
}

/* Contended mutex-unlock waiter handoff classifier:
 *   0 = fast anonymous non-timed handoff (no new_owner, no cur_owner, not in toq)
 *   1 = general handoff (thread owner, explicit new_owner, or timeout-queue waiter) */
___CONC_ALWAYS_INLINE unsigned int ___conc_mutex_unlock_handoff_kind(
    int has_new_owner,
    int has_cur_owner,
    int in_toq)
{
  return (has_new_owner == 0 && has_cur_owner == 0 && in_toq == 0) ? 0u : 1u;
}

/* Single-spinlock linearizable mailbox-send classifier:
 *   0 = fast single-lock FIFO link + void return (no condvar waiter)
 *   1 = fast single-lock FIFO link + tail-call condvar signal (waiter present)
 *   2 = slow fallback (uninitialized mailbox, lock contention, active owner,
 *       or queued mutex waiter) */
___CONC_ALWAYS_INLINE unsigned int ___conc_mailbox_send_fast_kind(
    int has_mb,
    int trylock_ok,
    int owner_not_abandoned,
    int btq_empty,
    int need_signal)
{
  if (has_mb == 0 || trylock_ok == 0 || owner_not_abandoned == 0 || btq_empty == 0)
    return 2u;
  return (need_signal != 0) ? 1u : 0u;
}

/* Single-spinlock linearizable mailbox-receive classifier:
 *   0 = fast single-lock FIFO pop + direct return (non-empty mailbox)
 *   1 = fast empty handoff (claim logical ownership & tail-call wait loop)
 *   2 = slow fallback (uninitialized mailbox, lock contention, active owner,
 *       or queued mutex waiter) */
___CONC_ALWAYS_INLINE unsigned int ___conc_mailbox_recv_fast_kind(
    int has_mb,
    int trylock_ok,
    int owner_not_abandoned,
    int btq_empty,
    int has_elem)
{
  if (has_mb == 0 || trylock_ok == 0 || owner_not_abandoned == 0 || btq_empty == 0)
    return 2u;
  return (has_elem != 0) ? 0u : 1u;
}

/* Adaptive OS-scheduler yield escalation for outlined ##thread-yield-os-hint!:
 * returns 1 to invoke the OS scheduler yield (`___gc_yield_os_hint`) whenever
 * the VM is oversubscribed (`np > host_cpus`), `host_cpus <= 0`, `period <= 1`,
 * or the consecutive non-progress OS-hint burst count reaches `period`;
 * returns 0 otherwise so non-oversubscribed idle workers issue bounded
 * user-space relax hints instead of hammering Mach `swtch_pri`. */
___CONC_ALWAYS_INLINE int ___conc_os_hint_escalate(
    unsigned int burst,
    int64_t np,
    int64_t host_cpus,
    unsigned int non_oversub_period)
{
  if (host_cpus <= 0 || np > host_cpus || non_oversub_period <= 1u)
    return 1;
  return (burst >= non_oversub_period) ? 1 : 0;
}

/* Hop-0 work-stealing classifier for ##thread-yield-steal!:
 *   0 = immediate hop-0 steal + tail-call ##thread-yield-steal-switch!
 *   1 = victim trylock failed (unlock local processor & thread, return void)
 *   2 = victim queue empty (clear runq-nonempty bit, unlock all, return void)
 *   3 = hop-0 candidate pinned or locked (tail-call multi-hop scan helper) */
___CONC_ALWAYS_INLINE unsigned int ___conc_steal_hop0_kind(
    int trylock_victim_ok,
    int cand_is_victim,
    int cand_pinned,
    int trylock_cand_ok)
{
  if (trylock_victim_ok == 0)
    return 1u;
  if (cand_is_victim != 0)
    return 2u;
  if (cand_pinned != 0 || trylock_cand_ok == 0)
    return 3u;
  return 0u;
}

typedef enum ___conc_steal_preflight_kind_enum {
  ___CONC_STEAL_PREFLIGHT_SKIP = 0,
  ___CONC_STEAL_PREFLIGHT_CLEAR_BIT = 1,
  ___CONC_STEAL_PREFLIGHT_ATTEMPT = 2
} ___conc_steal_preflight_kind;

/* Lock-free pre-flight gate for remote processor run-queue stealing:
 *   - SKIP when victim's ticket lock is already held/contended (next != cur),
 *     avoiding two SEQ_CST local locks and a failing victim CAS.
 *   - CLEAR_BIT when victim is unlocked and lock-free empty, yet its lazy
 *     run-queue summary bit is still active: caller may trylock only victim
 *     and re-verify emptiness under victim's lock to clear the stale bit.
 *   - ATTEMPT when victim is unlocked and lock-free non-empty. */
___CONC_ALWAYS_INLINE ___conc_steal_preflight_kind ___conc_steal_preflight(
    int victim_nonempty,
    uint64_t next_ticket,
    uint64_t cur_ticket,
    int bit_active)
{
  if (next_ticket != cur_ticket)
    return ___CONC_STEAL_PREFLIGHT_SKIP;
  if (victim_nonempty)
    return ___CONC_STEAL_PREFLIGHT_ATTEMPT;
  if (bit_active)
    return ___CONC_STEAL_PREFLIGHT_CLEAR_BIT;
  return ___CONC_STEAL_PREFLIGHT_SKIP;
}

/* Fast-skip guard for empty-runqueue yield polls: when true (7 of every 8
 * iterations strictly below `thr`), peer bitmap polling is inactive and
 * ___conc_yield_decide always returns ___CONC_YIELD_RELAX with unchanged
 * streak, so callers skip loading processor_count and computing processor id. */
___CONC_ALWAYS_INLINE int ___conc_yield_fast_relax_due(
    unsigned int streak,
    unsigned int thr)
{
  return (streak > 1u && (streak & 7u) != 0u && streak < thr) ? 1 : 0;
}

typedef struct ___conc_local_switch_decision_struct {
  int emit_os_hint;
  unsigned int next_streak;
} ___conc_local_switch_decision;

/* Cooperative local-switch convoy guard: when local run queues are non-empty,
 * processors switching strictly among zero-allocation spinning threads
 * (`hp_unchanged != 0`) still escalate to an unlocked OS scheduler yield every
 * `eff_thr = max(thr, 16)` consecutive switches so preempted peer processors
 * holding turn/producer state are not starved on oversubscribed hosts.
 * Returns `emit_os_hint = 1` when an OS hint should execute BEFORE acquiring
 * local locks, along with the updated `next_streak`. */
___CONC_ALWAYS_INLINE ___conc_local_switch_decision ___conc_yield_local_switch_os_hint(
    int hp_unchanged,
    unsigned int cur_streak,
    unsigned int thr)
{
  ___conc_local_switch_decision d;
  if (!hp_unchanged)
    {
      d.emit_os_hint = 0;
      d.next_streak = 0u;
      return d;
    }
  {
    unsigned int eff_thr = (thr < 16u) ? 16u : thr;
    unsigned int next_s = cur_streak + 1u;
    if (next_s >= eff_thr)
      {
        d.emit_os_hint = 1;
        d.next_streak = 0u;
        return d;
      }
    d.emit_os_hint = 0;
    d.next_streak = next_s;
    return d;
  }
}

/* AIMD self-measuring OS-yield threshold controller driven by the wall latency
 * `dt_ns` of `___gc_yield_os_hint()` (sched_yield):
 *   - `dt_ns >= 25000` (25 us): kernel descheduled this core for a competing
 *     runnable thread (live oversubscription) -> halve threshold down to 32.
 *   - `dt_ns <= 10000` (10 us): quiet dedicated host -> add +16 up to max_thr
 *     (256 when np <= host_cpus, else 32).
 *   - (10000, 25000): hysteresis deadband -> hold current clamped threshold. */
___CONC_ALWAYS_INLINE unsigned int ___conc_yield_adapt_threshold(
    unsigned int cur_thr,
    uint64_t dt_ns,
    int64_t np,
    int64_t host_cpus)
{
  const unsigned int min_thr = 32u;
  unsigned int max_thr = (host_cpus > 0 && np <= host_cpus) ? 256u : 32u;
  unsigned int clamped = (cur_thr < min_thr) ? min_thr
                       : ((cur_thr > max_thr) ? max_thr : cur_thr);
  if (dt_ns >= UINT64_C(25000))
    {
      unsigned int halved = clamped >> 1u;
      return (halved < min_thr) ? min_thr : halved;
    }
  if (dt_ns <= UINT64_C(10000))
    {
      unsigned int inc = clamped + 16u;
      return (inc > max_thr) ? max_thr : inc;
    }
  return clamped;
}

/* Unified overflow-free spin budget combining static topology oversubscription
 * (`nproc > host_cpus`) with the live per-VM AIMD preemption sensor
 * (`yield_thr` in [32, 256]).
 *   - Quiet dedicated host (`yield_thr >= 256`, `nproc <= host_cpus`): returns
 *     `dedicated_cap` unchanged.
 *   - Static oversubscription or heavy external preemption (`yield_thr <= 64`):
 *     returns `min(oversub_cap, dedicated_cap)`.
 *   - Intermediate preemption (`64 < yield_thr < 256`): shift-only linear
 *     scaling `(dedicated_cap * yield_thr) >> 8`, clamped below at `lo`. */
___CONC_ALWAYS_INLINE unsigned int ___conc_sync_spin_budget(
    unsigned int dedicated_cap,
    unsigned int oversub_cap,
    int nproc,
    int host_cpus,
    unsigned int yield_thr)
{
  unsigned int lo = (oversub_cap <= dedicated_cap) ? oversub_cap : dedicated_cap;
  if (host_cpus <= 0 || nproc > host_cpus || yield_thr <= 64u)
    return lo;
  if (yield_thr >= 256u)
    return dedicated_cap;
  {
    uint64_t scaled = ((uint64_t)dedicated_cap * (uint64_t)yield_thr) >> 8u;
    return (scaled < (uint64_t)lo) ? lo : (unsigned int)scaled;
  }
}

/* Cold-path AIMD decrease invoked only when a thread enters the OS futex park
 * path of a noop STW barrier. A wait >= 50 us indicates OS preemption of a
 * peer worker even on workloads that never call `thread-yield!`. */
___CONC_ALWAYS_INLINE unsigned int ___conc_barrier_adapt_on_park(
    unsigned int cur_thr,
    uint64_t wait_dt_ns,
    int nproc,
    int host_cpus)
{
  unsigned int min_thr = 32u;
  unsigned int max_thr = (host_cpus > 0 && nproc <= host_cpus) ? 256u : 32u;
  unsigned int clamped = cur_thr;
  if (clamped < min_thr)
    clamped = min_thr;
  if (clamped > max_thr)
    clamped = max_thr;
  if (wait_dt_ns >= UINT64_C(50000))
    {
      unsigned int halved = clamped >> 1u;
      return (halved < min_thr) ? min_thr : halved;
    }
  return clamped;
}

/* Additive recovery invoked by the last arriver of a zero-park noop STW
 * barrier so spin budgets smoothly return to `max_thr` once external host
 * contention subsides (no store when `cur_thr == max_thr`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_barrier_recover_on_clean(
    unsigned int cur_thr,
    int nproc,
    int host_cpus)
{
  unsigned int min_thr = 32u;
  unsigned int max_thr = (host_cpus > 0 && nproc <= host_cpus) ? 256u : 32u;
  unsigned int clamped;
  unsigned int inc;
  if (cur_thr == max_thr)
    return max_thr;
  clamped = cur_thr;
  if (clamped < min_thr)
    clamped = min_thr;
  if (clamped > max_thr)
    clamped = max_thr;
  inc = clamped + 16u;
  return (inc > max_thr) ? max_thr : inc;
}

/* Single-waiter two-tier barrier park hysteresis:
 *   - Only the single CAS winner (`is_first_waiter != 0`) that flips the
 *     barrier waiter bit adapts `yield_os_hint_threshold_`, eliminating
 *     N-way wake-storm cascades and follower monotonic-clock queries.
 *   - `wait_dt_ns < 150000` (150 us): normal multi-core GC arrival skew ->
 *     hold clamped threshold steady (no false-positive decay).
 *   - `150000 <= wait_dt_ns < 500000` (150..500 us): moderate external delay
 *     -> gentle 3/4 decay `clamped - (clamped >> 2)`, clamped at 32.
 *   - `wait_dt_ns >= 500000` (500 us): severe OS preemption slice -> halve
 *     `clamped >> 1`, clamped at 32. */
___CONC_ALWAYS_INLINE unsigned int ___conc_barrier_adapt_on_park_hyst(
    unsigned int cur_thr,
    uint64_t wait_dt_ns,
    int nproc,
    int host_cpus,
    int is_first_waiter)
{
  unsigned int min_thr = 32u;
  unsigned int max_thr = (host_cpus > 0 && nproc <= host_cpus) ? 256u : 32u;
  unsigned int clamped;
  if (is_first_waiter == 0)
    return cur_thr;
  clamped = cur_thr;
  if (clamped < min_thr)
    clamped = min_thr;
  if (clamped > max_thr)
    clamped = max_thr;
  if (wait_dt_ns >= UINT64_C(500000))
    {
      unsigned int halved = clamped >> 1u;
      return (halved < min_thr) ? min_thr : halved;
    }
  if (wait_dt_ns >= UINT64_C(150000))
    {
      unsigned int decayed = clamped - (clamped >> 2u);
      return (decayed < min_thr) ? min_thr : decayed;
    }
  return clamped;
}

/* Preemption-aware inline relax iteration count for empty-runqueue yields:
 * preserves progressive 1/2/4 `___CPU_RELAX()` on calm hosts (`yield_thr > 64`)
 * and caps to 1 under live OS preemption (`yield_thr <= 64`) so waiting loops
 * reach the OS scheduler yield without burning 4x pipeline-flush cycles. */
___CONC_ALWAYS_INLINE unsigned int ___conc_yield_relax_iters_adaptive(
    unsigned int streak,
    unsigned int yield_thr)
{
  if (yield_thr <= 64u)
    return 1u;
  return ___conc_yield_relax_iters(streak);
}

/* Decoupled single-waiter two-tier STW barrier park hysteresis:
 * Because `barrier_thr` lives in its own 16-bit half independent of mutator
 * `yield_thr`, moderate delays react promptly without triggering excess
 * mutator spin relax flushes:
 *   - follower (`is_first_waiter == 0`): unchanged `cur_bthr` (no clock read).
 *   - `wait_dt_ns < 75000` (75 us): normal multi-core arrival skew -> steady.
 *   - `75000 <= wait_dt_ns < 250000`: moderate preemption -> 3/4 decay (>= 32).
 *   - `wait_dt_ns >= 250000`: severe preemption -> halve (>= 32). */
___CONC_ALWAYS_INLINE unsigned int ___conc_barrier_adapt_on_park_v2(
    unsigned int cur_bthr,
    uint64_t wait_dt_ns,
    int nproc,
    int host_cpus,
    int is_first_waiter)
{
  unsigned int min_thr = 32u;
  unsigned int max_thr = (host_cpus > 0 && nproc <= host_cpus) ? 256u : 32u;
  unsigned int clamped;
  if (is_first_waiter == 0)
    return cur_bthr;
  clamped = cur_bthr;
  if (clamped < min_thr)
    clamped = min_thr;
  if (clamped > max_thr)
    clamped = max_thr;
  if (wait_dt_ns >= UINT64_C(250000))
    {
      unsigned int halved = clamped >> 1u;
      return (halved < min_thr) ? min_thr : halved;
    }
  if (wait_dt_ns >= UINT64_C(75000))
    {
      unsigned int decayed = clamped - (clamped >> 2u);
      return (decayed < min_thr) ? min_thr : decayed;
    }
  return clamped;
}

/* Capped dual-sensor empty-runqueue relax iterations: returns 1 when preempted
 * (`yield_thr <= 64`) or early in a streak (`streak < 16`), and caps calm
 * high-streak relax at 2 (halving pipeline-flush burn versus 4). */
___CONC_ALWAYS_INLINE unsigned int ___conc_yield_relax_iters_dual(
    unsigned int streak,
    unsigned int yield_thr)
{
  if (yield_thr <= 64u || streak < 16u)
    return 1u;
  return 2u;
}

/* AIMD mutator yield threshold update with a severe-preemption floor of 16:
 *   - Calm/moderate (`dt_ns < 250000`) matches [32, max_thr] when `cur >= 32`.
 *   - Severe OS preemption (`dt_ns >= 250000`, 250 us yield stall) allows one
 *     extra halving notch `32 -> 16` so spinning workers yield twice as early
 *     to preempted peers on heavily oversubscribed hosts.
 *   - Recovers +16 smoothly (`16 -> 32 -> ... -> max_thr`) when `dt_ns <= 10 us`. */
___CONC_ALWAYS_INLINE unsigned int ___conc_yield_adapt_threshold_severe(
    unsigned int cur_thr,
    uint64_t dt_ns,
    int64_t np,
    int64_t host_cpus)
{
  const unsigned int severe_min = 16u;
  const unsigned int normal_min = 32u;
  unsigned int max_thr = (host_cpus > 0 && np <= host_cpus) ? 256u : 32u;
  unsigned int clamped = (cur_thr < severe_min) ? severe_min
                       : ((cur_thr > max_thr) ? max_thr : cur_thr);
  if (dt_ns >= UINT64_C(250000))
    {
      unsigned int halved = clamped >> 1u;
      return (halved < severe_min) ? severe_min : halved;
    }
  if (dt_ns >= UINT64_C(25000))
    {
      unsigned int halved;
      if (clamped < normal_min)
        return severe_min;
      halved = clamped >> 1u;
      return (halved < normal_min) ? normal_min : halved;
    }
  if (dt_ns <= UINT64_C(10000))
    {
      unsigned int inc = clamped + 16u;
      return (inc > max_thr) ? max_thr : inc;
    }
  return clamped;
}

/* AIMD mutator yield threshold update preserving identical severe/normal
 * halving floors (16 at >= 250 us, 32 at >= 25 us) and oversubscription cap
 * (32 when `np > host_cpus` or `host_cpus <= 0`), while doubling calm recovery
 * (`+32` when `dt_ns <= 10 us`) so idle threads exit transient traps faster. */
___CONC_ALWAYS_INLINE unsigned int ___conc_yield_adapt_threshold_fast_recover(
    unsigned int cur_thr,
    uint64_t dt_ns,
    int64_t np,
    int64_t host_cpus)
{
  const unsigned int severe_min = 16u;
  const unsigned int normal_min = 32u;
  unsigned int max_thr = (host_cpus > 0 && np <= host_cpus) ? 256u : 32u;
  unsigned int clamped = (cur_thr < severe_min) ? severe_min
                       : ((cur_thr > max_thr) ? max_thr : cur_thr);
  if (dt_ns >= UINT64_C(250000))
    {
      unsigned int halved = clamped >> 1u;
      return (halved < severe_min) ? severe_min : halved;
    }
  if (dt_ns >= UINT64_C(25000))
    {
      unsigned int halved;
      if (clamped < normal_min)
        return severe_min;
      halved = clamped >> 1u;
      return (halved < normal_min) ? normal_min : halved;
    }
  if (dt_ns <= UINT64_C(10000))
    {
      unsigned int inc = clamped + 32u;
      return (inc > max_thr) ? max_thr : inc;
    }
  return clamped;
}

/* AIMD mutator yield threshold update raising the calm dedicated-host ceiling
 * to 512 (still fitting inside the low 16-bit field of the dual threshold word)
 * with two-slope quiet recovery (+32 below 128, +64 at/above 128 when
 * `dt_ns <= 10 us`), while preserving exact severe/moderate halving floors
 * (16 at >= 250 us, 32 at >= 25 us) and the oversubscription cap (32 when
 * `np > host_cpus` or `host_cpus <= 0`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_yield_adapt_threshold_calm512(
    unsigned int cur_thr,
    uint64_t dt_ns,
    int64_t np,
    int64_t host_cpus)
{
  const unsigned int severe_min = 16u;
  const unsigned int normal_min = 32u;
  unsigned int max_thr = (host_cpus > 0 && np <= host_cpus) ? 512u : 32u;
  unsigned int clamped = (cur_thr < severe_min) ? severe_min
                       : ((cur_thr > max_thr) ? max_thr : cur_thr);
  if (dt_ns >= UINT64_C(250000))
    {
      unsigned int halved = clamped >> 1u;
      return (halved < severe_min) ? severe_min : halved;
    }
  if (dt_ns >= UINT64_C(25000))
    {
      unsigned int halved;
      if (clamped < normal_min)
        return severe_min;
      halved = clamped >> 1u;
      return (halved < normal_min) ? normal_min : halved;
    }
  if (dt_ns <= UINT64_C(10000))
    {
      unsigned int step = (clamped >= 128u) ? 64u : 32u;
      unsigned int inc = clamped + step;
      return (inc > max_thr) ? max_thr : inc;
    }
  return clamped;
}

/* Bi-monotone (non-decreasing in `cur_thr`, non-increasing in `dt_ns`) AIMD
 * mutator yield threshold update with deep-calm hysteresis above 256:
 *   - dedicated host (`host_cpus > 0 && np <= host_cpus`): ceiling 512,
 *     mid-ceiling 256; oversubscribed host: ceiling 32 (matches prior cap).
 *   - severe (`dt_ns >= 250 us`): `max(16, min(128, clamped >> 1))`
 *     (collapses 512 -> 128 in one step).
 *   - moderate (`25 us <= dt_ns < 250 us`): `16` if `< 32`, else
 *     `max(32, min(128, clamped >> 1))` (collapses 512 -> 128 in one step).
 *   - warm (`10 us < dt_ns < 25 us`): bleeds `> 256` down by `-32` toward 256;
 *     holds `<= 256`.
 *   - normal calm (`5 us < dt_ns <= 10 us`): climbs `+32/+64` up to `mid_cap`
 *     (256 dedicated, 32 oversubscribed); holds `>= 256`.
 *   - deep calm (`dt_ns <= 5 us`): climbs `+32/+64` up to `mid_cap`, and `+32`
 *     above 256 up to `max_thr` (512). */
___CONC_ALWAYS_INLINE unsigned int ___conc_yield_adapt_threshold_calm512_hyst(
    unsigned int cur_thr,
    uint64_t dt_ns,
    int64_t np,
    int64_t host_cpus)
{
  const unsigned int severe_min = 16u;
  const unsigned int normal_min = 32u;
  unsigned int max_thr = (host_cpus > 0 && np <= host_cpus) ? 512u : 32u;
  unsigned int mid_cap = (max_thr < 256u) ? max_thr : 256u;
  unsigned int clamped = (cur_thr < severe_min) ? severe_min
                       : ((cur_thr > max_thr) ? max_thr : cur_thr);
  if (dt_ns >= UINT64_C(250000))
    {
      unsigned int halved = clamped >> 1u;
      if (halved > 128u)
        halved = 128u;
      return (halved < severe_min) ? severe_min : halved;
    }
  if (dt_ns >= UINT64_C(25000))
    {
      unsigned int halved;
      if (clamped < normal_min)
        return severe_min;
      halved = clamped >> 1u;
      if (halved > 128u)
        halved = 128u;
      return (halved < normal_min) ? normal_min : halved;
    }
  if (dt_ns > UINT64_C(10000))
    {
      if (clamped > mid_cap)
        {
          unsigned int dec = clamped - 32u;
          return (dec < mid_cap) ? mid_cap : dec;
        }
      return clamped;
    }
  if (dt_ns > UINT64_C(5000))
    {
      unsigned int step;
      unsigned int inc;
      if (clamped >= mid_cap)
        return clamped;
      step = (clamped >= 128u) ? 64u : 32u;
      inc = clamped + step;
      return (inc > mid_cap) ? mid_cap : inc;
    }
  if (clamped >= mid_cap)
    {
      unsigned int inc = clamped + 32u;
      return (inc > max_thr) ? max_thr : inc;
    }
  {
    unsigned int step = (clamped >= 128u) ? 64u : 32u;
    unsigned int inc = clamped + step;
    return (inc > mid_cap) ? mid_cap : inc;
  }
}

/* Two-tier bi-monotone (non-decreasing in `cur_thr`, non-increasing in `dt_ns`)
 * AIMD mutator yield threshold update:
 *   - dedicated host (`host_cpus > 0 && np <= host_cpus`): ceiling 512,
 *     mid-ceiling 256; oversubscribed host: ceiling 32.
 *   - severe (`dt_ns >= 250 us`): `max(16, min(128, clamped >> 1))`
 *     (collapses 512 -> 128 in one step under hard OS preemption).
 *   - moderate (`25 us <= dt_ns < 250 us`): `16` if `< 32`, else
 *     `max(32, clamped >> 1)` (smooth halving 512 -> 256 -> 128; identical to
 *     the single-tier variant for all `clamped <= 256`).
 *   - warm (`10 us < dt_ns < 25 us`): bleeds `> 256` down by `-32` toward 256;
 *     holds `<= 256`.
 *   - normal calm (`5 us < dt_ns <= 10 us`): climbs `+32/+64` up to `mid_cap`;
 *     holds `>= 256`.
 *   - deep calm (`dt_ns <= 5 us`): climbs `+32/+64` up to `mid_cap`, and `+32`
 *     above 256 up to `max_thr` (512). */
___CONC_ALWAYS_INLINE unsigned int ___conc_yield_adapt_threshold_calm512_hyst2(
    unsigned int cur_thr,
    uint64_t dt_ns,
    int64_t np,
    int64_t host_cpus)
{
  const unsigned int severe_min = 16u;
  const unsigned int normal_min = 32u;
  unsigned int max_thr = (host_cpus > 0 && np <= host_cpus) ? 512u : 32u;
  unsigned int mid_cap = (max_thr < 256u) ? max_thr : 256u;
  unsigned int clamped = (cur_thr < severe_min) ? severe_min
                       : ((cur_thr > max_thr) ? max_thr : cur_thr);
  if (dt_ns >= UINT64_C(250000))
    {
      unsigned int halved = clamped >> 1u;
      if (halved > 128u)
        halved = 128u;
      return (halved < severe_min) ? severe_min : halved;
    }
  if (dt_ns >= UINT64_C(25000))
    {
      unsigned int halved;
      if (clamped < normal_min)
        return severe_min;
      halved = clamped >> 1u;
      return (halved < normal_min) ? normal_min : halved;
    }
  if (dt_ns > UINT64_C(10000))
    {
      if (clamped > mid_cap)
        {
          unsigned int dec = clamped - 32u;
          return (dec < mid_cap) ? mid_cap : dec;
        }
      return clamped;
    }
  if (dt_ns > UINT64_C(5000))
    {
      unsigned int step;
      unsigned int inc;
      if (clamped >= mid_cap)
        return clamped;
      step = (clamped >= 128u) ? 64u : 32u;
      inc = clamped + step;
      return (inc > mid_cap) ? mid_cap : inc;
    }
  if (clamped >= mid_cap)
    {
      unsigned int inc = clamped + 32u;
      return (inc > max_thr) ? max_thr : inc;
    }
  {
    unsigned int step = (clamped >= 128u) ? 64u : 32u;
    unsigned int inc = clamped + step;
    return (inc > mid_cap) ? mid_cap : inc;
  }
}

/* Interrupt-aware empty-yield short-circuit:
 * returns 1 iff any processor interrupt flag (SYNC_OP, TERMINATE, HEARTBEAT,
 * USER, GC, OTHER) is already pending, allowing ##thread-yield! to reset
 * empty_yield_streak_ and return immediately without CPU relax or OS yield. */
___CONC_ALWAYS_INLINE int ___conc_yield_intr_abort_needed(uint64_t pending_intr_or)
{
  return (pending_intr_or != UINT64_C(0)) ? 1 : 0;
}

/* Bounded adaptive spin-wait budget for synchronous ##thread-intr!:
 * permits up to 256 short relax polls ONLY when running on a multiprocessor VM,
 * the target thread was just observed executing on a remote processor, and the
 * caller's local processor run-queue is empty. */
#define ___CONC_INTR_SPIN_MAX 256u

___CONC_ALWAYS_INLINE unsigned int ___conc_intr_spin_budget(
    int processor_count,
    int remote_running,
    int local_runq_empty)
{
  if (processor_count > 1 && remote_running != 0 && local_runq_empty != 0)
    return ___CONC_INTR_SPIN_MAX;
  return 0u;
}

/* Bounded adaptive spin-wait continuation predicate:
 * stops immediately once step reaches budget, request state reaches returned,
 * or a SYNC_OP / OTHER interrupt arrives on the caller processor (preserving
 * GC STW responsiveness and mutual cross-thread interrupt deadlock freedom). */
___CONC_ALWAYS_INLINE int ___conc_intr_spin_continue(
    unsigned int step,
    unsigned int budget,
    int req_returned,
    uint64_t sync_or_other_intr)
{
  return (step < budget && req_returned == 0 && sync_or_other_intr == UINT64_C(0)) ? 1 : 0;
}


/* Underflow-safe monotonic elapsed nanoseconds `max(0, t1 - t0)`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_monotonic_elapsed_ns(
    uint64_t t0,
    uint64_t t1)
{
  return (t1 >= t0) ? (t1 - t0) : UINT64_C(0);
}

/* Convoy-resistant bi-monotone AIMD OS-yield threshold controller:
 *   - Oversubscribed or unknown host (`host_cpus <= 0 || np > host_cpus`):
 *     strictly bounded to [16, 32] (identical to prior oversubscription law).
 *   - Dedicated host (`host_cpus > 0 && np <= host_cpus`):
 *     floors raised to (severe_min = 64, normal_min = 128) with mid_cap = 256
 *     and max_thr = 512, preventing sub-microsecond priority-depression yield
 *     convoy storms while preserving the <= 64 severe-contention tier signal,
 *     one-step 512 -> 128 collapse at >= 250 us, and strict bi-monotonicity. */
___CONC_ALWAYS_INLINE unsigned int ___conc_yield_adapt_threshold_calm512_hyst3(
    unsigned int cur_thr,
    uint64_t dt_ns,
    int64_t np,
    int64_t host_cpus)
{
  const int dedicated = (host_cpus > 0 && np <= host_cpus);
  const unsigned int severe_min = dedicated ? 64u : 16u;
  const unsigned int normal_min = dedicated ? 128u : 32u;
  const unsigned int max_thr = dedicated ? 512u : 32u;
  const unsigned int mid_cap = dedicated ? 256u : 32u;
  unsigned int clamped = (cur_thr < severe_min) ? severe_min
                       : ((cur_thr > max_thr) ? max_thr : cur_thr);
  if (dt_ns >= UINT64_C(250000))
    {
      unsigned int halved = clamped >> 1u;
      if (halved > 128u)
        halved = 128u;
      return (halved < severe_min) ? severe_min : halved;
    }
  if (dt_ns >= UINT64_C(25000))
    {
      unsigned int halved;
      if (clamped < normal_min)
        return severe_min;
      halved = clamped >> 1u;
      return (halved < normal_min) ? normal_min : halved;
    }
  if (dt_ns > UINT64_C(10000))
    {
      if (clamped > mid_cap)
        {
          unsigned int dec = clamped - 32u;
          return (dec < mid_cap) ? mid_cap : dec;
        }
      return clamped;
    }
  if (dt_ns > UINT64_C(5000))
    {
      unsigned int step;
      unsigned int inc;
      if (clamped >= mid_cap)
        return clamped;
      step = (clamped >= 128u) ? 64u : 32u;
      inc = clamped + step;
      return (inc > mid_cap) ? mid_cap : inc;
    }
  if (clamped >= mid_cap)
    {
      unsigned int inc = clamped + 32u;
      return (inc > max_thr) ? max_thr : inc;
    }
  {
    unsigned int step = (clamped >= 128u) ? 64u : 32u;
    unsigned int inc = clamped + step;
    return (inc > mid_cap) ? mid_cap : inc;
  }
}

/* Packed per-processor empty-yield state layout inside `empty_yield_streak_`:
 *   - low  16 bits [0..15] : empty-runqueue poll streak (`0..65535`)
 *   - high 16 bits [16..31]: consecutive non-progress OS-hint burst count
 *                            (`0..65535`).
 * Both halves clear atomically in one zero store (`0u`) whenever heap
 * allocation advances (`___hp != last_empty_yield_hp_`) or any processor
 * interrupt is pending. */
___CONC_ALWAYS_INLINE unsigned int ___conc_yield_streak_low(uint32_t packed)
{
  return (unsigned int)(packed & UINT32_C(0xffff));
}

___CONC_ALWAYS_INLINE unsigned int ___conc_yield_burst_high(uint32_t packed)
{
  return (unsigned int)((packed >> 16u) & UINT32_C(0xffff));
}

___CONC_ALWAYS_INLINE uint32_t ___conc_yield_pack_state(
    unsigned int streak,
    unsigned int burst)
{
  uint32_t lo = (streak > 0xffffu) ? UINT32_C(0xffff) : (uint32_t)streak;
  uint32_t hi = (burst > 0xffffu) ? UINT32_C(0xffff) : (uint32_t)burst;
  return (hi << 16u) | lo;
}

/* Update the low 16-bit streak saturating at 65535 while preserving the
 * caller's high 16-bit OS-hint burst counter verbatim. */
___CONC_ALWAYS_INLINE uint32_t ___conc_yield_streak_keep_burst(
    unsigned int next_streak,
    uint32_t old_packed)
{
  return ___conc_yield_pack_state(next_streak, ___conc_yield_burst_high(old_packed));
}

/* Anti-spiral OS-hint escalation period:
 *   - oversubscribed VM (`host_cpus <= 0 || np > host_cpus`): period 1
 *     (immediate OS scheduler yield to prevent spinlock convoys).
 *   - non-oversubscribed VM with depressed threshold (`yield_thr <= 64`):
 *     period 8 (compensates for low `yield_thr` so tight spin-waiters do not
 *     fire OS yield every sub-microsecond and trigger priority-depression
 *     runaway, while still escalating in bounded finite time).
 *   - non-oversubscribed calm VM (`yield_thr > 64`): period 4 (absorbs brief
 *     work-stealing wave barriers in user-space relax before OS yield). */
___CONC_ALWAYS_INLINE unsigned int ___conc_yield_os_hint_period(
    int64_t np,
    int64_t host_cpus,
    unsigned int yield_thr)
{
  if (host_cpus <= INT64_C(0) || np > host_cpus)
    return 1u;
  return (yield_thr <= 64u) ? 8u : 4u;
}

/* Progressive interrupt-checked user-space relax count on non-escalating
 * OS-hint hits (`8, 16, 24, 32` for `burst = 1, 2, 3, >= 4`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_yield_os_hint_relax_iters(
    unsigned int burst)
{
  unsigned int b = (burst == 0u) ? 1u : ((burst > 4u) ? 4u : burst);
  return b << 3u;
}

typedef struct ___conc_os_hint_step_struct {
  int call_os_yield;
  unsigned int relax_iters;
  uint32_t next_packed;
} ___conc_os_hint_step;

/* Single-step packed-burst OS-hint escalation controller for
 * `##thread-yield-os-hint!`. Guarantees bounded finite escalation to an OS
 * scheduler yield (`<= period <= 8` non-progress hits; `== 1` when
 * oversubscribed) and resets both halves to `0u` upon OS-yield escalation. */
___CONC_ALWAYS_INLINE ___conc_os_hint_step ___conc_yield_os_hint_step(
    uint32_t packed,
    int64_t np,
    int64_t host_cpus,
    unsigned int yield_thr)
{
  ___conc_os_hint_step st;
  unsigned int cur_b = ___conc_yield_burst_high(packed);
  unsigned int next_b = (cur_b < 0xffffu) ? (cur_b + 1u) : 0xffffu;
  unsigned int period = ___conc_yield_os_hint_period(np, host_cpus, yield_thr);
  if (___conc_os_hint_escalate(next_b, np, host_cpus, period) != 0)
    {
      st.call_os_yield = 1;
      st.relax_iters = 0u;
      st.next_packed = UINT32_C(0);
    }
  else
    {
      st.call_os_yield = 0;
      st.relax_iters = ___conc_yield_os_hint_relax_iters(next_b);
      st.next_packed = ___conc_yield_pack_state(0u, next_b);
    }
  return st;
}

#endif /* ___CONC_SCHED_YIELD_H */

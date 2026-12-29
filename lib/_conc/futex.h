/* File: "_conc/futex.h" */

/* Three-state futex mutex, generation+waiter-bit condition variable, and
 * single-word Dekker epoch/waiter work-parker primitives.
 */

#ifndef ___CONC_FUTEX_H
#define ___CONC_FUTEX_H

#include "prologue.h"

#if defined(___CONC_HAVE_U32_ATOMICS)

/*
 * Three-state futex mutex:
 *   0 = unlocked
 *   1 = locked, no known waiters
 *   2 = locked, one or more waiters may be parked in the kernel
 */

static inline int ___conc_futex_mutex_trylock(___CONC_VOLATILE uint32_t *state)
{
  uint32_t expected = 0u;
  return ___CONC_U32_CAS_ACQ(state, &expected, 1u) ? 1 : 0;
}

static inline void ___conc_futex_mutex_lock(___CONC_VOLATILE uint32_t *state)
{
  uint32_t c = 0u;
  if (___CONC_LIKELY(___CONC_U32_CAS_ACQ(state, &c, 1u)))
    return;
  for (;;)
    {
      unsigned int spins = 0u;
      while (___CONC_U32_LOAD_RELAXED(state) != 0u &&
             spins < ___CONC_MUTEX_SPIN_LIMIT)
        {
          ___CONC_CPU_RELAX();
          spins++;
        }
      c = 0u;
      if (___CONC_U32_CAS_ACQ(state, &c, 2u))
        return;
      if (c == 1u)
        {
          if (!___CONC_U32_CAS_RELAXED(state, &c, 2u))
            continue;
        }
      ___CONC_FUTEX_WAIT_U32(state, 2u);
    }
}

static inline void ___conc_futex_mutex_unlock(___CONC_VOLATILE uint32_t *state)
{
  if (___CONC_UNLIKELY(___CONC_U32_XCHG_RELEASE(state, 0u) == 2u))
    ___CONC_FUTEX_WAKE_ONE_U32(state);
}

/*
 * Generation + waiter-bit futex condition variable paired with
 * ___conc_futex_mutex.
 *
 * Bit 0 records whether at least one waiter has parked on the current
 * generation; bits 31..1 hold the monotonic generation counter.
 * Broadcasters call ___conc_futex_cond_bump_locked while holding the mutex
 * and call ___conc_futex_cond_wake_all_unlocked strictly after releasing it
 * to avoid waking waiters into a contended lock.
 */

static inline void ___conc_futex_cond_wait(
    ___CONC_VOLATILE uint32_t *cv_seq,
    ___CONC_VOLATILE uint32_t *mtx_state)
{
  uint32_t seq = ___CONC_U32_LOAD_RELAXED(cv_seq);
  uint32_t wait_val = seq | 1u;
  if ((seq & 1u) == 0u)
    ___CONC_U32_STORE_RELEASE(cv_seq, wait_val);
  ___conc_futex_mutex_unlock(mtx_state);
  {
    unsigned int spins = 0u;
    while (___CONC_U32_LOAD_ACQUIRE(cv_seq) == wait_val &&
           spins < ___CONC_COND_SPIN_LIMIT)
      {
        ___CONC_CPU_RELAX();
        spins++;
      }
    if (___CONC_U32_LOAD_ACQUIRE(cv_seq) == wait_val)
      ___CONC_FUTEX_WAIT_U32(cv_seq, wait_val);
  }
  ___conc_futex_mutex_lock(mtx_state);
}

static inline uint32_t ___conc_futex_cond_bump_locked(
    ___CONC_VOLATILE uint32_t *cv_seq)
{
  uint32_t cur = ___CONC_U32_LOAD_RELAXED(cv_seq);
  uint32_t next = (cur + 2u) & ~1u;
  ___CONC_U32_STORE_RELEASE(cv_seq, next);
  return cur;
}

static inline void ___conc_futex_cond_wake_all_unlocked(
    ___CONC_VOLATILE uint32_t *cv_seq,
    uint32_t prev_seq)
{
  if (prev_seq & 1u)
    ___CONC_FUTEX_WAKE_ALL_U32(cv_seq);
}

/*
 * Single-word Dekker work-parker:
 *   bits 31..16: monotonic publication epoch
 *   bits 15..0:  number of parked or parking waiters
 *
 * SeqCst RMW on both notify (epoch += 1) and park_prepare (waiters += 1)
 * guarantees that either the producer observes a non-zero waiter count and
 * wakes the futex, or the consumer observes the advanced epoch during its
 * recheck / commit and avoids sleeping.
 */

static inline int ___conc_work_notify_one(___CONC_VOLATILE uint32_t *word)
{
  uint32_t old = ___CONC_U32_FETCH_ADD_SEQ_CST(word, 0x10000u);
  if (___CONC_UNLIKELY((old & 0xffffu) != 0u))
    {
      ___CONC_FUTEX_WAKE_ONE_U32(word);
      return 1;
    }
  return 0;
}

/* Dekker wakeup-elision producer fast path: caller has already release-published
 * work (e.g. runq_nonempty_bits_); after a full fence, skip atomic RMW and
 * futex wake when zero consumers are parked or preparing to park. */
static inline int ___conc_work_notify_one_if_waiting(___CONC_VOLATILE uint32_t *word)
{
  ___conc_full_fence();
  if (___CONC_UNLIKELY((___CONC_U32_LOAD_ACQUIRE(word) & 0xffffu) != 0u))
    return ___conc_work_notify_one(word);
  return 0;
}

static inline int ___conc_work_notify_all(___CONC_VOLATILE uint32_t *word)
{
  uint32_t old = ___CONC_U32_FETCH_ADD_SEQ_CST(word, 0x10000u);
  if (___CONC_UNLIKELY((old & 0xffffu) != 0u))
    {
      ___CONC_FUTEX_WAKE_ALL_U32(word);
      return 1;
    }
  return 0;
}

static inline uint32_t ___conc_work_park_prepare(___CONC_VOLATILE uint32_t *word)
{
  return ___CONC_U32_FETCH_ADD_SEQ_CST(word, 1u) + 1u;
}

static inline void ___conc_work_park_cancel(___CONC_VOLATILE uint32_t *word)
{
  (void)___CONC_U32_FETCH_SUB_SEQ_CST(word, 1u);
}

static inline int ___conc_work_park_commit(
    ___CONC_VOLATILE uint32_t *word,
    uint32_t snap)
{
  uint32_t snap_epoch = snap >> 16;
  uint32_t cur = ___CONC_U32_LOAD_ACQUIRE(word);
  int waited = 0;
  if ((cur >> 16) == snap_epoch)
    {
      ___CONC_FUTEX_WAIT_U32(word, cur);
      waited = 1;
    }
  (void)___CONC_U32_FETCH_SUB_SEQ_CST(word, 1u);
  return waited ? 0 : 1;
}

#endif /* ___CONC_HAVE_U32_ATOMICS */

#endif /* ___CONC_FUTEX_H */

/* File: "conc_primitives.h" */

/* Shared C23 concurrency primitives for Gambit SMP runtime and formal
 * bounded model checking. When compiled inside the Gambit runtime, this
 * header adapts directly to Gambit's atomic, futex, and CPU-relax hooks.
 * When compiled standalone with -D___CONC_STANDALONE_MODEL, callers supply
 * those hooks so bounded model checkers verify the exact production C logic. */

#ifndef ___CONC_PRIMITIVES_H
#define ___CONC_PRIMITIVES_H

#include <stdint.h>

#ifndef ___CONC_STANDALONE_MODEL
#  define ___CONC_VOLATILE ___VOLATILE
#  define ___CONC_LIKELY(x) __builtin_expect(!!(x), 1)
#  define ___CONC_UNLIKELY(x) __builtin_expect(!!(x), 0)
#  define ___CONC_CPU_RELAX() ___CPU_RELAX()
#  define ___CONC_FUTEX_WAIT_U32(addr, expected) ___gc_futex_wait_u32((addr), (expected))
#  define ___CONC_FUTEX_WAKE_ONE_U32(addr) ___gc_futex_wake_one_u32((addr))
#  define ___CONC_FUTEX_WAKE_ALL_U32(addr) ___gc_futex_wake_all_u32((addr))
#  define ___CONC_U32_LOAD_RELAXED(p) __atomic_load_n((p), __ATOMIC_RELAXED)
#  define ___CONC_U32_LOAD_ACQUIRE(p) __atomic_load_n((p), __ATOMIC_ACQUIRE)
#  define ___CONC_U32_STORE_RELEASE(p, v) __atomic_store_n((p), (v), __ATOMIC_RELEASE)
#  define ___CONC_U32_XCHG_RELEASE(p, v) __atomic_exchange_n((p), (v), __ATOMIC_RELEASE)
#  define ___CONC_U32_CAS_ACQ(p, exp_p, des) \
     __atomic_compare_exchange_n((p), (exp_p), (des), 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)
#  define ___CONC_U32_CAS_RELAXED(p, exp_p, des) \
     __atomic_compare_exchange_n((p), (exp_p), (des), 0, __ATOMIC_RELAXED, __ATOMIC_RELAXED)
#  ifndef ___CONC_MUTEX_SPIN_LIMIT
#    define ___CONC_MUTEX_SPIN_LIMIT 128u
#  endif
#  ifndef ___CONC_COND_SPIN_LIMIT
#    define ___CONC_COND_SPIN_LIMIT 64u
#  endif
#endif

/* ---------------------------------------------------------------------------
 * 1. 3-State Futex Mutex (0 = unlocked, 1 = locked uncontended, 2 = contended)
 *    and Generation + Bit-0 Waiter-Bit Futex Condition Variable.
 * --------------------------------------------------------------------------- */

#if defined(___CONC_STANDALONE_MODEL) || \
    (defined(___LIFECYCLE_H) && \
     defined(__ATOMIC_ACQ_REL) && defined(__ATOMIC_ACQUIRE) && defined(__ATOMIC_RELEASE))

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

/* Generation + waiter-bit OS-futex condition variable paired with
 * ___conc_futex_mutex. Bit 0 records whether at least one waiter is parked
 * on the current generation; bits 31..1 hold the monotonic generation counter.
 * Broadcasters bump under the mutex and issue wake_all strictly after
 * unlocking to avoid mutex-held thundering herds. */

static inline void ___conc_futex_cond_wait(___CONC_VOLATILE uint32_t *cv_seq,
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

static inline uint32_t ___conc_futex_cond_bump_locked(___CONC_VOLATILE uint32_t *cv_seq)
{
  uint32_t cur = ___CONC_U32_LOAD_RELAXED(cv_seq);
  uint32_t next = (cur + 2u) & ~1u;
  ___CONC_U32_STORE_RELEASE(cv_seq, next);
  return cur;
}

static inline void ___conc_futex_cond_wake_all_unlocked(___CONC_VOLATILE uint32_t *cv_seq,
                                                        uint32_t prev_seq)
{
  if (prev_seq & 1u)
    ___CONC_FUTEX_WAKE_ALL_U32(cv_seq);
}

#endif

/* ---------------------------------------------------------------------------
 * 2. Adaptive Empty-Runqueue Peer-Steal Selection & Relax-Budget Shaping
 * --------------------------------------------------------------------------- */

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

static inline unsigned int ___conc_ctz_u64(uint64_t bits)
{
#if (defined(__GNUC__) || defined(__clang__)) && !defined(___CONC_STANDALONE_MODEL)
  return (unsigned int)__builtin_ctzll((unsigned long long)bits);
#else
  unsigned int bit = 0u;
  if ((bits & UINT64_C(0xffffffff)) == 0u) { bit += 32u; bits >>= 32u; }
  if ((bits & UINT64_C(0x0000ffff)) == 0u) { bit += 16u; bits >>= 16u; }
  if ((bits & UINT64_C(0x000000ff)) == 0u) { bit += 8u;  bits >>= 8u;  }
  if ((bits & UINT64_C(0x0000000f)) == 0u) { bit += 4u;  bits >>= 4u;  }
  if ((bits & UINT64_C(0x00000003)) == 0u) { bit += 2u;  bits >>= 2u;  }
  if ((bits & UINT64_C(0x00000001)) == 0u) { bit += 1u; }
  return bit;
#endif
}

static inline unsigned int ___conc_yield_relax_iters(unsigned int streak)
{
  if (streak < 8u) return 1u;
  if (streak < 24u) return 2u;
  if (streak < 48u) return 4u;
  if (streak < 80u) return 8u;
  return 16u;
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
          unsigned int rot_step = (streak >> 2u) % (unsigned int)lo_n;
          unsigned int rot = (unsigned int)((sid + 1 + (int64_t)rot_step) % lo_n);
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

#endif /* ___CONC_PRIMITIVES_H */

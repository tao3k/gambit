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
#  define ___CONC_U32_FETCH_ADD_SEQ_CST(p, v) __atomic_fetch_add((p), (v), __ATOMIC_SEQ_CST)
#  define ___CONC_U32_FETCH_SUB_SEQ_CST(p, v) __atomic_fetch_sub((p), (v), __ATOMIC_SEQ_CST)
#  ifndef ___CONC_MUTEX_SPIN_LIMIT
#    define ___CONC_MUTEX_SPIN_LIMIT 128u
#  endif
#  ifndef ___CONC_COND_SPIN_LIMIT
#    define ___CONC_COND_SPIN_LIMIT 64u
#  endif
#endif

#if !defined(___CONC_STANDALONE_MODEL) && (defined(__GNUC__) || defined(__clang__))
#  define ___CONC_ALWAYS_INLINE static inline __attribute__((always_inline))
#else
#  define ___CONC_ALWAYS_INLINE static inline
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

/* ---------------------------------------------------------------------------
 * 3. O(1) Unsigned 64-Bit Base-10 Length & Direct-to-String Decimal Formatter
 * --------------------------------------------------------------------------- */

static inline unsigned int ___conc_clz_u64(uint64_t bits)
{
#if (defined(__GNUC__) || defined(__clang__)) && !defined(___CONC_STANDALONE_MODEL)
  return (unsigned int)__builtin_clzll((unsigned long long)bits);
#else
  unsigned int n = 0u;
  if ((bits & UINT64_C(0xffffffff00000000)) == 0u) { n += 32u; bits <<= 32u; }
  if ((bits & UINT64_C(0xffff000000000000)) == 0u) { n += 16u; bits <<= 16u; }
  if ((bits & UINT64_C(0xff00000000000000)) == 0u) { n += 8u;  bits <<= 8u;  }
  if ((bits & UINT64_C(0xf000000000000000)) == 0u) { n += 4u;  bits <<= 4u;  }
  if ((bits & UINT64_C(0xc000000000000000)) == 0u) { n += 2u;  bits <<= 2u;  }
  if ((bits & UINT64_C(0x8000000000000000)) == 0u) { n += 1u; }
  return n;
#endif
}

static inline uint64_t ___conc_i64_abs_u64(int64_t x)
{
  return (x < 0)
    ? ((uint64_t)(-(x + 1)) + UINT64_C(1))
    : (uint64_t)x;
}

/* Exact decimal digit count in [1..20] for any uint64_t in O(1) without loops.
 * Small values (< 10000) resolve via register compares with zero table load. */
___CONC_ALWAYS_INLINE unsigned int ___conc_u64_digits10(uint64_t u)
{
  static const uint64_t pow10[20] = {
    UINT64_C(0),
    UINT64_C(10),
    UINT64_C(100),
    UINT64_C(1000),
    UINT64_C(10000),
    UINT64_C(100000),
    UINT64_C(1000000),
    UINT64_C(10000000),
    UINT64_C(100000000),
    UINT64_C(1000000000),
    UINT64_C(10000000000),
    UINT64_C(100000000000),
    UINT64_C(1000000000000),
    UINT64_C(10000000000000),
    UINT64_C(100000000000000),
    UINT64_C(1000000000000000),
    UINT64_C(10000000000000000),
    UINT64_C(100000000000000000),
    UINT64_C(1000000000000000000),
    UINT64_C(10000000000000000000)
  };
  if (___CONC_LIKELY(u < UINT64_C(10000)))
    {
      if (u < UINT64_C(100))
        return (u < UINT64_C(10)) ? 1u : 2u;
      return (u < UINT64_C(1000)) ? 3u : 4u;
    }
  {
    unsigned int bit = 63u - ___conc_clz_u64(u | UINT64_C(1));
    unsigned int t = ((bit + 1u) * 1233u) >> 12u;
    return t + (unsigned int)(u >= pow10[t]);
  }
}

static inline const uint8_t *___conc_dec_pairs_table(void)
{
  static const uint8_t pairs[200] = {
    '0','0','0','1','0','2','0','3','0','4','0','5','0','6','0','7','0','8','0','9',
    '1','0','1','1','1','2','1','3','1','4','1','5','1','6','1','7','1','8','1','9',
    '2','0','2','1','2','2','2','3','2','4','2','5','2','6','2','7','2','8','2','9',
    '3','0','3','1','3','2','3','3','3','4','3','5','3','6','3','7','3','8','3','9',
    '4','0','4','1','4','2','4','3','4','4','4','5','4','6','4','7','4','8','4','9',
    '5','0','5','1','5','2','5','3','5','4','5','5','5','6','5','7','5','8','5','9',
    '6','0','6','1','6','2','6','3','6','4','6','5','6','6','6','7','6','8','6','9',
    '7','0','7','1','7','2','7','3','7','4','7','5','7','6','7','7','7','8','7','9',
    '8','0','8','1','8','2','8','3','8','4','8','5','8','6','8','7','8','8','8','9',
    '9','0','9','1','9','2','9','3','9','4','9','5','9','6','9','7','9','8','9','9'
  };
  return pairs;
}

/* Pre-widened UTF-32 two-digit table enabling paired 32-bit (64-bit) loads and
 * stores directly into Gambit UTF-32 string bodies without byte widening. */
static inline const uint32_t (*___conc_dec_pairs_u32_table(void))[2]
{
  static const uint32_t pairs_u32[100][2] = {
    {'0','0'},{'0','1'},{'0','2'},{'0','3'},{'0','4'},{'0','5'},{'0','6'},{'0','7'},{'0','8'},{'0','9'},
    {'1','0'},{'1','1'},{'1','2'},{'1','3'},{'1','4'},{'1','5'},{'1','6'},{'1','7'},{'1','8'},{'1','9'},
    {'2','0'},{'2','1'},{'2','2'},{'2','3'},{'2','4'},{'2','5'},{'2','6'},{'2','7'},{'2','8'},{'2','9'},
    {'3','0'},{'3','1'},{'3','2'},{'3','3'},{'3','4'},{'3','5'},{'3','6'},{'3','7'},{'3','8'},{'3','9'},
    {'4','0'},{'4','1'},{'4','2'},{'4','3'},{'4','4'},{'4','5'},{'4','6'},{'4','7'},{'4','8'},{'4','9'},
    {'5','0'},{'5','1'},{'5','2'},{'5','3'},{'5','4'},{'5','5'},{'5','6'},{'5','7'},{'5','8'},{'5','9'},
    {'6','0'},{'6','1'},{'6','2'},{'6','3'},{'6','4'},{'6','5'},{'6','6'},{'6','7'},{'6','8'},{'6','9'},
    {'7','0'},{'7','1'},{'7','2'},{'7','3'},{'7','4'},{'7','5'},{'7','6'},{'7','7'},{'7','8'},{'7','9'},
    {'8','0'},{'8','1'},{'8','2'},{'8','3'},{'8','4'},{'8','5'},{'8','6'},{'8','7'},{'8','8'},{'8','9'},
    {'9','0'},{'9','1'},{'9','2'},{'9','3'},{'9','4'},{'9','5'},{'9','6'},{'9','7'},{'9','8'},{'9','9'}
  };
  return pairs_u32;
}

/* Exact division-free reciprocal u / 100 for all u < 10000 (exact up to 43698):
 * eliminates 64-bit udiv latency on 3- and 4-digit decimal fixnum formatting. */
___CONC_ALWAYS_INLINE uint32_t ___conc_u32_div100_fast(uint32_t u)
{
  return (u * 5243u) >> 19u;
}

/* Exact division-free reciprocal u / 10000 for all u < 100000000 (exact up to
 * 301236061): splits 5..8-digit decimal values into two <10000 chunks without
 * entering the 64-bit general division loop. */
___CONC_ALWAYS_INLINE uint32_t ___conc_u32_div10000_fast(uint32_t u)
{
  return (uint32_t)(((uint64_t)u * UINT64_C(3518437209)) >> 45u);
}

/* Direct backwards base-10 formatting into destination string bodies (zero
 * intermediate stack buffer and zero secondary copy loop). Precondition:
 * len == ___conc_u64_digits10(u) + (sign_ch != 0u ? 1u : 0u). Returns 0u. */
___CONC_ALWAYS_INLINE unsigned int ___conc_format_u64_dec_u32(
    uint32_t *dst, unsigned int len, uint64_t u, uint32_t sign_ch)
{
  const uint32_t (*pairs)[2] = ___conc_dec_pairs_u32_table();
  unsigned int pos = len;
  if (___CONC_LIKELY(u < UINT64_C(10000)))
    {
      uint32_t v = (uint32_t)u;
      if (v >= 100u)
        {
          uint32_t q = ___conc_u32_div100_fast(v);
          uint32_t r = v - q * 100u;
          pos -= 2u;
          dst[pos] = pairs[r][0];
          dst[pos + 1u] = pairs[r][1];
          v = q;
        }
      if (v >= 10u)
        {
          pos -= 2u;
          dst[pos] = pairs[v][0];
          dst[pos + 1u] = pairs[v][1];
        }
      else
        dst[--pos] = (uint32_t)('0' + v);
      if (sign_ch != 0u)
        dst[--pos] = sign_ch;
      return pos;
    }
  if (___CONC_LIKELY(u < UINT64_C(100000000)))
    {
      uint32_t v = (uint32_t)u;
      uint32_t hi = ___conc_u32_div10000_fast(v);
      uint32_t lo = v - hi * 10000u;
      uint32_t lo_q = ___conc_u32_div100_fast(lo);
      uint32_t lo_r = lo - lo_q * 100u;
      pos -= 2u;
      dst[pos] = pairs[lo_r][0];
      dst[pos + 1u] = pairs[lo_r][1];
      pos -= 2u;
      dst[pos] = pairs[lo_q][0];
      dst[pos + 1u] = pairs[lo_q][1];
      if (hi >= 100u)
        {
          uint32_t q = ___conc_u32_div100_fast(hi);
          uint32_t r = hi - q * 100u;
          pos -= 2u;
          dst[pos] = pairs[r][0];
          dst[pos + 1u] = pairs[r][1];
          hi = q;
        }
      if (hi >= 10u)
        {
          pos -= 2u;
          dst[pos] = pairs[hi][0];
          dst[pos + 1u] = pairs[hi][1];
        }
      else
        dst[--pos] = (uint32_t)('0' + hi);
      if (sign_ch != 0u)
        dst[--pos] = sign_ch;
      return pos;
    }
  while (u >= UINT64_C(100))
    {
      uint64_t q = u / UINT64_C(100);
      unsigned int r = (unsigned int)(u - q * UINT64_C(100));
      u = q;
      pos -= 2u;
      dst[pos] = pairs[r][0];
      dst[pos + 1u] = pairs[r][1];
    }
  if (u >= UINT64_C(10))
    {
      unsigned int r = (unsigned int)u;
      pos -= 2u;
      dst[pos] = pairs[r][0];
      dst[pos + 1u] = pairs[r][1];
    }
  else
    dst[--pos] = (uint32_t)('0' + (unsigned int)u);
  if (sign_ch != 0u)
    dst[--pos] = sign_ch;
  return pos;
}

___CONC_ALWAYS_INLINE unsigned int ___conc_format_u64_dec_u16(
    uint16_t *dst, unsigned int len, uint64_t u, uint16_t sign_ch)
{
  const uint8_t *pairs = ___conc_dec_pairs_table();
  unsigned int pos = len;
  if (___CONC_LIKELY(u < UINT64_C(10000)))
    {
      uint32_t v = (uint32_t)u;
      if (v >= 100u)
        {
          uint32_t q = ___conc_u32_div100_fast(v);
          uint32_t r = v - q * 100u;
          pos -= 2u;
          dst[pos] = (uint16_t)pairs[r * 2u];
          dst[pos + 1u] = (uint16_t)pairs[r * 2u + 1u];
          v = q;
        }
      if (v >= 10u)
        {
          pos -= 2u;
          dst[pos] = (uint16_t)pairs[v * 2u];
          dst[pos + 1u] = (uint16_t)pairs[v * 2u + 1u];
        }
      else
        dst[--pos] = (uint16_t)('0' + v);
      if (sign_ch != 0u)
        dst[--pos] = sign_ch;
      return pos;
    }
  while (u >= UINT64_C(100))
    {
      uint64_t q = u / UINT64_C(100);
      unsigned int r = (unsigned int)(u - q * UINT64_C(100));
      u = q;
      pos -= 2u;
      dst[pos] = (uint16_t)pairs[r * 2u];
      dst[pos + 1u] = (uint16_t)pairs[r * 2u + 1u];
    }
  if (u >= UINT64_C(10))
    {
      unsigned int r = (unsigned int)u;
      pos -= 2u;
      dst[pos] = (uint16_t)pairs[r * 2u];
      dst[pos + 1u] = (uint16_t)pairs[r * 2u + 1u];
    }
  else
    dst[--pos] = (uint16_t)('0' + (unsigned int)u);
  if (sign_ch != 0u)
    dst[--pos] = sign_ch;
  return pos;
}

___CONC_ALWAYS_INLINE unsigned int ___conc_format_u64_dec_u8(
    uint8_t *dst, unsigned int len, uint64_t u, uint8_t sign_ch)
{
  const uint8_t *pairs = ___conc_dec_pairs_table();
  unsigned int pos = len;
  if (___CONC_LIKELY(u < UINT64_C(10000)))
    {
      uint32_t v = (uint32_t)u;
      if (v >= 100u)
        {
          uint32_t q = ___conc_u32_div100_fast(v);
          uint32_t r = v - q * 100u;
          pos -= 2u;
          dst[pos] = pairs[r * 2u];
          dst[pos + 1u] = pairs[r * 2u + 1u];
          v = q;
        }
      if (v >= 10u)
        {
          pos -= 2u;
          dst[pos] = pairs[v * 2u];
          dst[pos + 1u] = pairs[v * 2u + 1u];
        }
      else
        dst[--pos] = (uint8_t)('0' + v);
      if (sign_ch != 0u)
        dst[--pos] = sign_ch;
      return pos;
    }
  while (u >= UINT64_C(100))
    {
      uint64_t q = u / UINT64_C(100);
      unsigned int r = (unsigned int)(u - q * UINT64_C(100));
      u = q;
      pos -= 2u;
      dst[pos] = pairs[r * 2u];
      dst[pos + 1u] = pairs[r * 2u + 1u];
    }
  if (u >= UINT64_C(10))
    {
      unsigned int r = (unsigned int)u;
      pos -= 2u;
      dst[pos] = pairs[r * 2u];
      dst[pos + 1u] = pairs[r * 2u + 1u];
    }
  else
    dst[--pos] = (uint8_t)('0' + (unsigned int)u);
  if (sign_ch != 0u)
    dst[--pos] = sign_ch;
  return pos;
}

/* ---------------------------------------------------------------------------
 * 4. 16-Way Striped Lock-Free Queue Slot Bijection & Dequeue Decision Logic
 * --------------------------------------------------------------------------- */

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

/* ---------------------------------------------------------------------------
 * 5. Keyword-Mask & Rest-Grant Admission + Half-Batch Work-Stealing Sizing
 * --------------------------------------------------------------------------- */

/* Full bitmask covering nb_key in [1..64] keyword parameters without shift UB. */
static inline uint64_t ___conc_key_all_mask(unsigned int nb_key)
{
  if (nb_key == 0u)
    return UINT64_C(0);
  if (nb_key >= 64u)
    return ~UINT64_C(0);
  return (UINT64_C(1) << nb_key) - UINT64_C(1);
}

/* Cyclic next-keyword prediction index in [0..nb_key-1] for nb_key >= 1. */
static inline unsigned int ___conc_key_next_hint(unsigned int j, unsigned int nb_key)
{
  return (j + 1u < nb_key) ? (j + 1u) : 0u;
}

/* Total nursery + frame word demand for building rest_pairs cons cells (3 words
 * each on Gambit's boxed-pair layout) plus np parameter slots and extra_words. */
static inline int64_t ___conc_rest_grant_words(
    int64_t rest_pairs, int64_t np, int64_t extra_words)
{
  int64_t pairs_n = (rest_pairs > 0) ? rest_pairs : 0;
  return pairs_n * 3 + np + extra_words;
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

/* Lossless packing of (nb_req_opt, dsssl_flag) for fast-to-slow handoff in
 * handler_get_key_rest: nb_req_opt fits in 12 bits (0..4095) and dsssl_flag
 * is normalized to 0 or 1. */
static inline int64_t ___conc_rest_key_pack(int64_t nb_req_opt, int dsssl_flag)
{
  return ((int64_t)((uint64_t)nb_req_opt << 1u)) | (dsssl_flag ? 1 : 0);
}

static inline int64_t ___conc_rest_key_unpack_req(int64_t packed)
{
  return (int64_t)((uint64_t)packed >> 1u);
}

static inline int ___conc_rest_key_unpack_dsssl(int64_t packed)
{
  return (int)((uint64_t)packed & UINT64_C(1));
}

/* ---------------------------------------------------------------------------
 * 6. Single-Word Dekker Work-Notification Futex Park/Wake Controller
 *    Low 16 bits: parked_count (0..65535); High 16 bits: work_epoch (mod 2^16).
 * --------------------------------------------------------------------------- */

#if (defined(___CONC_STANDALONE_MODEL) && \
     defined(___CONC_U32_FETCH_ADD_SEQ_CST) && \
     defined(___CONC_U32_FETCH_SUB_SEQ_CST)) || \
    (!defined(___CONC_STANDALONE_MODEL) && \
     defined(___LIFECYCLE_H) && \
     defined(__ATOMIC_SEQ_CST) && defined(__ATOMIC_ACQUIRE))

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
  while ((cur >> 16) == snap_epoch)
    {
      ___CONC_FUTEX_WAIT_U32(word, cur);
      waited = 1;
      cur = ___CONC_U32_LOAD_ACQUIRE(word);
    }
  (void)___CONC_U32_FETCH_SUB_SEQ_CST(word, 1u);
  return waited ? 0 : 1;
}

#endif

/* ---------------------------------------------------------------------------
 * 7. Fast-Path Movable Allocator Admission & Single-Word GC Census Helpers
 *    Pure integer arithmetic shared by kernel allocators, GC census, and
 *    formal models (zero shift UB, zero external calls).
 * --------------------------------------------------------------------------- */

/* Return exact movable allocation word count in [subtyped_body, msection_biggest]
 * when a vector/string allocation qualifies for the zero-call nursery fast path,
 * or 0 if it must take the slow path (negative/overflow count or still object). */
static inline uint64_t ___conc_alloc_fast_words(
    int64_t nb_elems,
    uint64_t elem_size,
    uint64_t word_size,
    uint64_t subtyped_body,
    int align64,
    uint64_t max_bytes,
    uint64_t msection_biggest)
{
  if (nb_elems < 0 || elem_size == 0u || word_size == 0u)
    return 0u;
  if ((uint64_t)nb_elems > max_bytes / elem_size)
    return 0u;
  uint64_t bytes = (uint64_t)nb_elems * elem_size;
  uint64_t words = ((bytes + (word_size - 1u)) / word_size) + subtyped_body;
  if (word_size == 4u && align64)
    words++;
  if (words > msection_biggest)
    return 0u;
  return words;
}

/* Compute exact 2-bit-per-word occupancy mask for a single-word census span
 * starting at slot `off` (0 <= off < spw) with `1 <= span <= spw - off`
 * (spw = 32 on 64-bit, 16 on 32-bit), avoiding shift-width UB when span == spw. */
static inline uint64_t ___conc_census_single_word_mask(
    unsigned int off,
    uint64_t span,
    unsigned int spw)
{
  if (span >= (uint64_t)spw)
    return ~UINT64_C(0);
  unsigned int shift = 2u * off;
  return ((UINT64_C(1) << (unsigned int)(2u * span)) - UINT64_C(1)) << shift;
}

/* Compute exact 2-bit-per-word occupancy pattern for a single-word census span:
 * slot `off` receives `head_val` (2 = frame, 3 = object), trailing `span - 1`
 * interior slots receive `1` (occupied body word). */
static inline uint64_t ___conc_census_single_word_pat(
    unsigned int off,
    uint64_t span,
    unsigned int spw,
    uint64_t head_val)
{
  const uint64_t ones = (~UINT64_C(0)) / UINT64_C(3);
  uint64_t mask = ___conc_census_single_word_mask(off, span, spw);
  unsigned int shift = 2u * off;
  return ((ones & mask) & ~(UINT64_C(3) << shift)) | ((head_val & UINT64_C(3)) << shift);
}

/* Overflow-safe non-negative counter addition bounded by `max_fix`. */
static inline int ___conc_census_checked_add_u64(
    int64_t *sum,
    int64_t value,
    int64_t max_fix)
{
  if (value < 0 || *sum > max_fix - value)
    return 0;
  *sum += value;
  return 1;
}

/* ---------------------------------------------------------------------------
 * 8. Pure-Leaf Concurrent Deferred-Barrier Predicates, RBTree Fast-Path
 *    Classifier, & Bounded Fixnum Arithmetic Right-Shift Helpers
 *    Shared by concurrent.scm, _thread rbtree, _num bitwise, and CBMC PSO.
 * --------------------------------------------------------------------------- */

/* Exact inline generational write-barrier slow-path filter: returns 1 iff
 * `slot_addr` lies outside the processor-private nursery, last-marked card,
 * and cached young-object range (requiring the cold generational WB). */
static inline int ___conc_wb_slow_needed(
    uintptr_t slot_addr,
    uintptr_t heap_lo,
    uintptr_t heap_hi,
    uintptr_t last_card_lo,
    uintptr_t card_bytes,
    uintptr_t young_lo,
    uintptr_t young_span)
{
  return ((slot_addr - heap_lo) >= (heap_hi - heap_lo) &&
          (slot_addr - last_card_lo) >= card_bytes &&
          (slot_addr - young_lo) >= young_span) ? 1 : 0;
}

/* Exact SATB shade guard for overwritten/consumed references on pure-leaf
 * concurrent operations (0 on normal mutator execution, 1 iff concurrent
 * major marking is active and the reference is heap-allocated). */
static inline int ___conc_satb_shade_needed(int satb_active, int val_mem_allocated)
{
  return (satb_active != 0 && val_mem_allocated != 0) ? 1 : 0;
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

/* Exact RBTree empty-insert (bit 0) and singleton-remove (bit 1) fast-path
 * classifier used to outline multi-node rebalance/FP comparison hosts. */
static inline unsigned int ___conc_rbtree_fast_kind(
    uint64_t root_id,
    uint64_t rbtree_id,
    uint64_t parent_id,
    uint64_t left_id,
    uint64_t right_id)
{
  unsigned int mask = 0u;
  if (root_id == rbtree_id)
    mask |= 1u;
  if (parent_id == rbtree_id && left_id == rbtree_id && right_id == rbtree_id)
    mask |= 2u;
  return mask;
}

/* Exact Scheme arithmetic right-shift semantics on signed fixnums for
 * non-negative right-shift amount `shift` and bit width `fx_width`. */
static inline int64_t ___conc_fx_ash_right(
    int64_t x,
    uint32_t shift,
    uint32_t fx_width)
{
  if (shift == 0u)
    return x;
  if (shift < fx_width)
    return x >> shift;
  return (x < 0) ? -1 : 0;
}

/* ---------------------------------------------------------------------------
 * 9. Pure-Leaf Concurrent-Table Admission, Public Vector-Constructor Fast-Path
 *    Guard, Public Mutex Fast-Route Classifier, & Anonymous Mailbox Unlock
 *    Shared by concurrent.scm, _std/_thread fast/slow splits, and CBMC PSO.
 * --------------------------------------------------------------------------- */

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

/* Exact fast-path guard for public make-*vector / make-string constructors:
 * admits iff `k` is a non-negative fixnum and either `fill` is absent (default
 * fill) or `fill` satisfies the type's fast-path element predicate. */
static inline int ___conc_vec_make_fast_valid(
    int k_is_fixnum,
    int64_t k_val,
    int fill_absent,
    int fill_elem_ok)
{
  return (k_is_fixnum != 0 &&
          k_val >= 0 &&
          (fill_absent != 0 || fill_elem_ok != 0)) ? 1 : 0;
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

/* ---------------------------------------------------------------------------
 * 10. Multi-Card Still Write-Barrier Already-Dirty Filter, Bounded List-Length
 *     Fast Route, & Contended Anonymous Mutex-Unlock Handoff Classifier
 *     Shared by concurrent.scm, _mem/generational.inc, list.scm, _thread, CBMC.
 * --------------------------------------------------------------------------- */

#define ___CONC_STILL_LENGTH        2
#define ___CONC_STILL_DIRTY         4
#define ___CONC_STILL_BODY          6
#define ___CONC_STILL_FLAG_DIRTY    UINT64_C(1)
#define ___CONC_STILL_FLAG_YOUNG    UINT64_C(2)
#define ___CONC_STILL_FLAG_CARD_MAP UINT64_C(32)

/* Exact bijective trailing card-bitmap word count for pointer-array still
 * objects: given L = base[___STILL_LENGTH] - ___STILL_BODY = orig_payload + b
 * and K = ___GC_CARD_WORDS * ___WORD_WIDTH, returns b = (L + K - 1) / (K + 1). */
___CONC_ALWAYS_INLINE uint64_t ___conc_still_card_bitmap_words(
    uint64_t still_len_minus_body,
    uint64_t cards_per_word_span)
{
  if (cards_per_word_span == UINT64_C(0))
    return UINT64_C(0);
  return (still_len_minus_body + cards_per_word_span - UINT64_C(1)) /
         (cards_per_word_span + UINT64_C(1));
}

/* Exact already-dirty still-object write-barrier fast-exit predicate:
 * returns 1 iff this processor has already latched both local young & still
 * escape flags and either the still object is young, or it is already marked
 * dirty and (lacks a card map or its target card bit is already set).
 * Never mutates wb_young_lo_ / wb_young_span_, preserving full SATB isolation. */
___CONC_ALWAYS_INLINE int ___conc_still_wb_already_dirty(
    int local_young_esc,
    int local_still_esc,
    uint64_t still_flags,
    uint64_t card_word,
    unsigned int card_bit_idx)
{
  if (local_young_esc == 0 || local_still_esc == 0)
    return 0;
  if ((still_flags & ___CONC_STILL_FLAG_YOUNG) != UINT64_C(0))
    return 1;
  if ((still_flags & ___CONC_STILL_FLAG_DIRTY) == UINT64_C(0))
    return 0;
  if ((still_flags & ___CONC_STILL_FLAG_CARD_MAP) == UINT64_C(0))
    return 1;
  if (card_bit_idx >= 64u)
    return 0;
  return ((card_word >> card_bit_idx) & UINT64_C(1)) != UINT64_C(0) ? 1 : 0;
}

/* Bounded fast-path admission for list length: returns 1 iff the inline
 * pointer-chasing scan reached the empty list (`is_null != 0`) within
 * `max_steps`, else 0 to delegate long/improper/promise/cyclic lists to the
 * interruptible checked slow host. */
___CONC_ALWAYS_INLINE int ___conc_list_len_fast_route(
    int is_null,
    int64_t steps,
    int64_t max_steps)
{
  return (is_null != 0 && steps >= 0 && steps <= max_steps) ? 1 : 0;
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

/* ---------------------------------------------------------------------------
 * 11. Pre-Push Rest/Key Leaf-Host Stack Guard, Single-Spinlock Mailbox Fast
 *     Classifiers, Adaptive Non-Oversubscribed OS-Hint Escalation, & Hop-0
 *     Work-Stealing Classifier
 *     Shared by _setup/rest-fast-hosts.inc, _thread/smp-{mailbox,thread-ops},
 *     and direct-include CBMC PSO models.
 * --------------------------------------------------------------------------- */

/* Exact pre-push stack slot demand for direct leaf rest/key hosts: computes
 * min(max(na, 0), max(max_arg_regs, 0)) + max(post_slots, 0) so bounds can be
 * verified before mutating `ctx->fp` or `ctx->r[]`, preserving zero-mutation
 * slow-path delegation on any failure. */
___CONC_ALWAYS_INLINE int64_t ___conc_rest_prepush_slots(
    int64_t na,
    int64_t max_arg_regs,
    int64_t post_slots)
{
  int64_t clamped_na = (na > 0) ? na : 0;
  int64_t clamped_regs = (max_arg_regs > 0) ? max_arg_regs : 0;
  int64_t pushed = (clamped_na <= clamped_regs) ? clamped_na : clamped_regs;
  int64_t extra = (post_slots > 0) ? post_slots : 0;
  return pushed + extra;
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

/* ---------------------------------------------------------------------------
 * 12. Register-Direct Rest/Key Dispatch, Single-Check Key-Rest Heap Bound,
 *     Direct-Type Concurrent Routing, & Zero-Double-Fetch Chunk-Scan Queuing
 *     Shared by _setup/rest-fast-hosts.inc, gambit/concurrent,
 *     _mem/object-scanning.inc, and direct-include CBMC PSO models.
 * --------------------------------------------------------------------------- */

/* Classifies register-direct rest-argument marshalling for direct leaf hosts:
 *   0 = i >= max_arg_regs: build tail `max_arg_regs` pairs directly from
 *       `ctx->r[1..max_arg_regs]` with zero stack pushes (fp strictly rises)
 *   1 = na <= max_arg_regs && np <= max_arg_regs && i < max_arg_regs: all
 *       input and output args live in registers, zero stack pushes/reads
 *   2 = general push/pop fast path (na > max_arg_regs or np > max_arg_regs
 *       with i < max_arg_regs)
 *   3 = invalid or insufficient arguments (delegate to fallback host) */
___CONC_ALWAYS_INLINE unsigned int ___conc_rest_direct_mode(
    int64_t na,
    int64_t np,
    int64_t max_arg_regs)
{
  int64_t i;
  if (na < 0 || np < 1 || max_arg_regs < 1 || na < np - 1)
    return 3u;
  i = na - np + 1;
  if (i >= max_arg_regs)
    return 0u;
  if (na <= max_arg_regs && np <= max_arg_regs)
    return 1u;
  return 2u;
}

/* Conservative upfront heap word demand for single-check key-rest marshalling:
 * since `0 <= i <= k` always holds, reserving `3 * k + np + vec_body` words
 * before keyword parsing upper-bounds `___conc_rest_grant_words(i, np, vec_body)`
 * and eliminates the duplicate post-parse heap/stack grant check. */
___CONC_ALWAYS_INLINE int64_t ___conc_key_rest_upfront_words(
    int64_t k,
    int64_t np,
    int64_t vec_body)
{
  int64_t ck = (k > 0) ? k : 0;
  int64_t cnp = (np > 0) ? np : 0;
  int64_t cvb = (vec_body > 0) ? vec_body : 0;
  return ck * 3 + cnp + cvb;
}

/* Exact count of leading `key_vals` entries to push onto `fp` when the final
 * `min(nb_key, max_arg_regs - 1)` keyword values and `rest_param_list` are
 * placed directly into `ctx->r[1..max_arg_regs]` without bouncing through `fp`. */
___CONC_ALWAYS_INLINE int64_t ___conc_key_rest_direct_push_count(
    int64_t nb_key,
    int64_t max_arg_regs)
{
  int64_t direct_keys = (max_arg_regs > 1) ? (max_arg_regs - 1) : 0;
  if (nb_key <= direct_keys)
    return 0;
  return nb_key - direct_keys;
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

/* Zero-double-fetch chunk-scan slot decision:
 *   0 = skip immediate or zero-deref mature-skipped slot
 *   1 = queue slot directly into `pending_cells` for 4-ahead prefetched
 *       `mark_cells_slow` without un-prefetched child header dereference */
___CONC_ALWAYS_INLINE unsigned int ___conc_scan_chunk_queue_kind(
    int is_mem_alloc,
    int is_mature_skipped)
{
  if (is_mem_alloc == 0 || is_mature_skipped != 0)
    return 0u;
  return 1u;
}

/* ---------------------------------------------------------------------------
 * 13. Batched Chunk-Scan Pending Capacity & Quad-Immediate Fast-Skip,
 *     Storm-Bounded Chase-Lev Steal Retry, & Fast 8-Digit Decimal Formatting
 *     Shared by _mem/object-scanning.inc, gambit/concurrent, _num/c-decls.scm,
 *     and direct-include CBMC PSO models.
 * --------------------------------------------------------------------------- */

#define ___CONC_SCAN_PENDING_CAP 256
#define ___CONC_SCAN_INLINE_MAX_WORDS 64

/* Exact 4-word non-heap immediate fast-skip test: in Gambit's bit-0 heap tag
 * encoding (even tags for fixnum/special immediates, odd tags for heap-allocated
 * subtyped/pair objects), bitwise OR of 4 adjacent slots has bit 0 == 0 iff all
 * 4 words are non-heap immediates requiring zero GC marking or mature-skip work. */
___CONC_ALWAYS_INLINE int ___conc_scan_quad_all_imm(
    uint64_t w0,
    uint64_t w1,
    uint64_t w2,
    uint64_t w3)
{
  return (((w0 | w1 | w2 | w3) & UINT64_C(1)) == UINT64_C(0)) ? 1 : 0;
}

/* Pending-cell batch flush predicate keeping index strictly within [0, cap). */
___CONC_ALWAYS_INLINE int ___conc_scan_pending_flush_needed(
    int n_pending,
    int cap)
{
  return (cap > 0 && n_pending >= cap) ? 1 : 0;
}

/* Admits movable objects up to ___CONC_SCAN_INLINE_MAX_WORDS remaining slots
 * into the batched quad-skip + pending_cells[256] scanner before falling back
 * to mark_array for large vectors. */
___CONC_ALWAYS_INLINE int ___conc_scan_inline_admit(uint64_t rem_w)
{
  return (rem_w <= (uint64_t)___CONC_SCAN_INLINE_MAX_WORDS) ? 1 : 0;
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

/* ---------------------------------------------------------------------------
 * 14. Two-Word Boundary-Crossing Census Occupancy Helpers, Quad-Unrolled GC
 *     Object Copy Partition, & Small-Arity Register Keyword Fast-Path Guard
 *     Shared by copy-planning.inc, copy-reservations.inc, rest-fast-hosts.inc,
 *     and direct-include CBMC PSO verification.
 * --------------------------------------------------------------------------- */

/* Returns 1 iff a 2-bit-per-word census occupancy span starting at `off`
 * (< spw) crosses strictly one bitmap word boundary (words w and w + 1),
 * avoiding out-of-line multiword spills for ordinary boundary-straddling
 * movable objects. */
___CONC_ALWAYS_INLINE int ___conc_census_two_word_eligible(
    unsigned int off,
    uint64_t span,
    unsigned int spw)
{
  if (spw == 0u || off >= spw)
    return 0;
  uint64_t first_take = (uint64_t)(spw - off);
  return (span > first_take && span <= first_take + (uint64_t)spw) ? 1 : 0;
}

/* Exact first-word (bits[w]) 2-bit occupancy mask covering slots [off, spw).
 * Explicit zero-offset branch avoids undefined 64-bit left shifts when spw=32. */
___CONC_ALWAYS_INLINE uint64_t ___conc_census_two_word_first_mask(
    unsigned int off,
    unsigned int spw)
{
  if (spw == 0u || off >= spw)
    return UINT64_C(0);
  if (off == 0u)
    return (spw >= 32u) ? ~UINT64_C(0) : ((UINT64_C(1) << (2u * spw)) - UINT64_C(1));
  {
    unsigned int first_take = spw - off;
    return ((UINT64_C(1) << (2u * first_take)) - UINT64_C(1)) << (2u * off);
  }
}

/* Exact first-word (bits[w]) 2-bit occupancy pattern: slot `off` receives
 * `head_val` (2 = frame, 3 = object); interior slots [off + 1, spw) receive 1. */
___CONC_ALWAYS_INLINE uint64_t ___conc_census_two_word_first_pat(
    unsigned int off,
    unsigned int spw,
    uint64_t head_val)
{
  if (spw == 0u || off >= spw)
    return UINT64_C(0);
  {
    const uint64_t ones = (~UINT64_C(0)) / UINT64_C(3);
    uint64_t mask = ___conc_census_two_word_first_mask(off, spw);
    unsigned int shift = 2u * off;
    return ((ones & mask) & ~(UINT64_C(3) << shift)) | ((head_val & UINT64_C(3)) << shift);
  }
}

/* Exact second-word (bits[w + 1]) 2-bit occupancy mask covering tail slots
 * [0, span - (spw - off)). Explicit full-word branch avoids shifting by 64. */
___CONC_ALWAYS_INLINE uint64_t ___conc_census_two_word_second_mask(
    unsigned int off,
    uint64_t span,
    unsigned int spw)
{
  if (!___conc_census_two_word_eligible(off, span, spw))
    return UINT64_C(0);
  {
    uint64_t rem = span - (uint64_t)(spw - off);
    if (rem >= (uint64_t)spw && spw >= 32u)
      return ~UINT64_C(0);
    return (UINT64_C(1) << (unsigned int)(2u * rem)) - UINT64_C(1);
  }
}

/* Exact second-word (bits[w + 1]) 2-bit occupancy pattern: every tail slot in
 * [0, span - (spw - off)) is an interior occupied body word (value 1). */
___CONC_ALWAYS_INLINE uint64_t ___conc_census_two_word_second_pat(
    unsigned int off,
    uint64_t span,
    unsigned int spw)
{
  const uint64_t ones = (~UINT64_C(0)) / UINT64_C(3);
  return ones & ___conc_census_two_word_second_mask(off, span, spw);
}

/* Exact 4-word (quad) partition helpers for unrolled movable GC object copy. */
___CONC_ALWAYS_INLINE uint64_t ___conc_gc_copy_quads(uint64_t words)
{
  return words >> 2u;
}

___CONC_ALWAYS_INLINE unsigned int ___conc_gc_copy_tail(uint64_t words)
{
  return (unsigned int)(words & UINT64_C(3));
}

/* Register-only 1..2 keyword fast-path guard for direct key+rest entry host:
 * retains parsed keyword values in CPU registers without touching scratch memory. */
___CONC_ALWAYS_INLINE int ___conc_key_rest_reg2_eligible(
    int64_t nb_key,
    int64_t k)
{
  return (nb_key >= 1 && nb_key <= 2 && k >= 0) ? 1 : 0;
}

/* ---------------------------------------------------------------------------
 * 15. Lock-Free Work-Stealing Preflight Gate, Fast Empty-Yield Relax Guard,
 *     Sentinel-Eliminated Reg-2 Keyword Matching, & Two-Stage GC Prefetch
 *     Shared by smp-thread-ops.scm, rest-fast-hosts.inc, copy-reservations.inc,
 *     copy-planning.inc, and direct-include CBMC PSO verification.
 * --------------------------------------------------------------------------- */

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

/* Algebraic sentinel match for 1..2 keyword fast path: caller sets
 * `kw1_sentinel = (nb_key == 2) ? kdp[2] : kw0`. Returns 0 for slot 0
 * (`key == kw0`), 1 for slot 1 (`key != kw0 && key == kw1_sentinel`, which is
 * algebraically unreachable when `nb_key == 1`), or -1 otherwise. */
___CONC_ALWAYS_INLINE int ___conc_key_rest_reg2_match_sentinel(
    uint64_t key,
    uint64_t kw0,
    uint64_t kw1_sentinel)
{
  if (key == kw0)
    return 0;
  if (key == kw1_sentinel)
    return 1;
  return -1;
}

/* Exact overflow-free remaining argument count for descending pair-pointer
 * keyword scanning after `consumed_pairs` pairs from `k` candidate slots. */
___CONC_ALWAYS_INLINE int64_t ___conc_key_rest_pair_rem(
    int64_t k,
    int64_t consumed_pairs)
{
  if (k <= 0)
    return 0;
  if (consumed_pairs <= 0)
    return k;
  if (consumed_pairs > (k >> 1))
    return k & 1;
  return k - (consumed_pairs * 2);
}

/* Bounds predicate for multi-stage read-only GC prefetch lookahead:
 * guarantees `0 <= distance - 1 < remaining` before reading `buf[distance - 1]`. */
___CONC_ALWAYS_INLINE int ___conc_gc_prefetch_stage_valid(
    int64_t remaining,
    int64_t distance)
{
  return (distance >= 1 && remaining >= distance) ? 1 : 0;
}

/* ---------------------------------------------------------------------------
 * 16. Zero-Alloc Local-Switch Convoy Escalation, AIMD OS-Yield Contention
 *     Threshold Adaptation, & Register-Direct Zero-Push Key-Rest Partition
 *     Shared by smp-thread-ops.scm, rest-fast-hosts.inc, and direct-include
 *     CBMC PSO verification.
 * --------------------------------------------------------------------------- */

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

/* Eligibility predicate for register-direct zero-push 1..2 keyword+rest host:
 * when `nb_arg_regs == 3`, `nb_key in {1,2}`, `k >= 3`, and `dsssl_flag == 0`,
 * `fp` strictly rises by `k - 3` (zero writes below `fp`, zero stack-limit
 * check, and zero store-to-load forwarding stalls on `r[1..3]`). */
___CONC_ALWAYS_INLINE int ___conc_key_rest_zeropush_eligible(
    int64_t nb_key,
    int64_t k,
    int64_t dsssl_flag,
    int64_t nb_arg_regs)
{
  return (nb_arg_regs == 3 && nb_key >= 1 && nb_key <= 2 &&
          k >= 3 && dsssl_flag == 0) ? 1 : 0;
}

/* Exact count of candidate keyword/rest words already resident on the stack
 * (`fp_cur[0 .. m-1]`) before the trailing `nb_arg_regs` register arguments. */
___CONC_ALWAYS_INLINE int64_t ___conc_key_rest_zeropush_stk_words(
    int64_t k,
    int64_t nb_arg_regs)
{
  return (nb_arg_regs >= 0 && k >= nb_arg_regs) ? (k - nb_arg_regs) : 0;
}

/* ---------------------------------------------------------------------------
 * 17. Live Preemption-Aware Barrier & GC Tail-Wait Spin Budgets, Self-Healing
 *     Barrier Threshold Feedback, Restricted-Alias Copy Prefetch Bounds, &
 *     Adaptive Chase-Lev Retry Bound
 *     Shared by sync-ops.inc, collection-round.inc, copy-reservations.inc,
 *     object-scanning.inc, concurrent.scm, and direct-include CBMC PSO checks.
 * --------------------------------------------------------------------------- */

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 199901L && !defined(__cplusplus)
#define ___CONC_RESTRICT restrict
#elif defined(__GNUC__) || defined(__clang__)
#define ___CONC_RESTRICT __restrict__
#else
#define ___CONC_RESTRICT
#endif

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

/* Strictly in-bounds read-only source prefetch guard for quad-unrolled GC
 * payload copying: returns 1 iff quad `lookahead_quads` (`4 * lookahead_quads`
 * words ahead of current `src`) lies strictly inside the remaining payload. */
___CONC_ALWAYS_INLINE int ___conc_gc_copy_prefetch_valid(
    uint64_t rem_quads,
    uint64_t lookahead_quads)
{
  return (lookahead_quads >= UINT64_C(1) && rem_quads > lookahead_quads) ? 1 : 0;
}

/* Strictly in-bounds destination-half lookahead guard for chunk scanning. */
___CONC_ALWAYS_INLINE int ___conc_scan_span_prefetch_valid(
    uint64_t word_end_off,
    uint64_t dest_end_off)
{
  return (word_end_off < dest_end_off) ? 1 : 0;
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

/* ---------------------------------------------------------------------------
 * 18. Single-Waiter Two-Tier Barrier Park Hysteresis, Preemption-Capped
 *     Yield & Chase-Lev Relax Iterations, Small-Object Copy Classifier, &
 *     Mixed-Object Quad Immediate-Skip Re-Entry
 *     Shared by sync-ops.inc, smp-thread-ops.scm, copy-reservations.inc,
 *     object-scanning.inc, concurrent.scm, and direct-include CBMC PSO checks.
 * --------------------------------------------------------------------------- */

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

/* Exact branch-minimal small movable object copy classifier: returns exact
 * word count in `{0,1,2,3,4}` for pair/box/4-slot fast paths, or `5` for the
 * quad-unrolled copy path (`words > 4`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_gc_copy_small_class(uint64_t words)
{
  return (words <= UINT64_C(4)) ? (unsigned int)words : 5u;
}

/* Strictly in-bounds re-entry guard for mid-object 4-word immediate skipping
 * during chunk scanning: returns 1 iff the preceding slot was non-allocated
 * (`slot_is_imm != 0`) and at least 4 unread words remain (`rem_w >= 4`). */
___CONC_ALWAYS_INLINE int ___conc_scan_quad_reenter(
    int slot_is_imm,
    uint64_t rem_w)
{
  return (slot_is_imm != 0 && rem_w >= UINT64_C(4)) ? 1 : 0;
}

/* ---------------------------------------------------------------------------
 * 19. Dual-Sensor 16-Bit Threshold Packing, Decoupled Barrier Park Hysteresis
 *     (75 us / 250 us), Capped Calm Yield Relax, Balanced Chase-Lev Steal
 *     Backoff Cap, & Preemption-Aware Lock-Free Queue Lag Spin Limit
 *     Shared by sync-ops.inc, collection-round.inc, memory-lifecycle.inc,
 *     runtime-options.inc, smp-thread-ops.scm, concurrent.scm, and CBMC PSO.
 * --------------------------------------------------------------------------- */

/* Pack independent 16-bit mutator `yield_thr` (low 16 bits) and STW
 * `barrier_thr` (high 16 bits) into the existing single-word
 * `yield_os_hint_threshold_` slot without changing VM struct ABI layout.
 * For values in [32, 256], the packed word fits cleanly in positive 32-bit
 * signed words (max 0x01000100). */
___CONC_ALWAYS_INLINE uint64_t ___conc_pack_dual_thr(
    unsigned int yield_thr,
    unsigned int barrier_thr)
{
  return ((uint64_t)(barrier_thr & 0xFFFFu) << 16u) |
         (uint64_t)(yield_thr & 0xFFFFu);
}

/* Extract the low 16-bit mutator yield threshold (defaulting 0 -> 256). */
___CONC_ALWAYS_INLINE unsigned int ___conc_unpack_yield_thr(uint64_t packed)
{
  unsigned int lo = (unsigned int)(packed & UINT64_C(0xFFFF));
  return (lo == 0u) ? 256u : lo;
}

/* Extract the high 16-bit STW barrier threshold (defaulting 0 -> 256 for
 * backward compatibility with legacy unshifted 256 initialization). */
___CONC_ALWAYS_INLINE unsigned int ___conc_unpack_barrier_thr(uint64_t packed)
{
  unsigned int hi = (unsigned int)((packed >> 16u) & UINT64_C(0xFFFF));
  return (hi == 0u) ? 256u : hi;
}

/* Replace only the low 16-bit mutator yield threshold, preserving the high
 * 16-bit STW barrier threshold verbatim. */
___CONC_ALWAYS_INLINE uint64_t ___conc_replace_yield_thr(
    uint64_t packed,
    unsigned int new_yield_thr)
{
  return ___conc_pack_dual_thr(new_yield_thr, ___conc_unpack_barrier_thr(packed));
}

/* Replace only the high 16-bit STW barrier threshold, preserving the low
 * 16-bit mutator yield threshold verbatim. */
___CONC_ALWAYS_INLINE uint64_t ___conc_replace_barrier_thr(
    uint64_t packed,
    unsigned int new_barrier_thr)
{
  return ___conc_pack_dual_thr(___conc_unpack_yield_thr(packed), new_barrier_thr);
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

/* ---------------------------------------------------------------------------
 * 20. Batched Prefetched Census Drain, Mature-Skip Mark Prefetch Filter, &
 *     Severe-Preemption Mutator Yield Threshold Floor (16)
 *     Shared by copy-planning.inc, copy-reservations.inc, smp-thread-ops.scm,
 *     and direct-include CBMC PSO weak-memory verification models.
 * --------------------------------------------------------------------------- */

/* Overflow-safe read-only lookahead guard for census BFS queue prefetching:
 * returns 1 iff `next_idx + lookahead < count` without uint64_t wraparound. */
___CONC_ALWAYS_INLINE int ___conc_census_queue_prefetch_valid(
    uint64_t next_idx,
    uint64_t count,
    uint64_t lookahead)
{
  return (count > next_idx && (count - next_idx) > lookahead) ? 1 : 0;
}

/* Exact read-only census drain subtype/size classifier:
 *   0 = empty or non-pointer leaf (`subtype >= min_leaf_subtype || words == 0`)
 *   1 = small plain pointer object (`subtype <= max_plain_subtype && words <= max_batch_words`)
 *   2 = large plain pointer object (`subtype <= max_plain_subtype && words > max_batch_words`)
 *   3 = special subtype requiring full `scan()` dispatch */
___CONC_ALWAYS_INLINE unsigned int ___conc_census_drain_dispatch(
    unsigned int subtype,
    uint64_t words,
    unsigned int max_plain_subtype,
    unsigned int min_leaf_subtype,
    uint64_t max_batch_words)
{
  if (words == UINT64_C(0) || subtype >= min_leaf_subtype)
    return 0u;
  if (subtype <= max_plain_subtype)
    return (words <= max_batch_words) ? 1u : 2u;
  return 3u;
}

/* Overflow-safe stack-batch flush predicate before appending up to `add_words`
 * candidate pointers into a fixed buffer of capacity `cap`. */
___CONC_ALWAYS_INLINE int ___conc_census_batch_flush_needed(
    unsigned int bcnt,
    unsigned int add_words,
    unsigned int cap)
{
  return (bcnt > 0u && (add_words > cap || bcnt > cap - add_words)) ? 1 : 0;
}

/* Exact termination predicate for batched census BFS drain: traversal must
 * continue while not failed and either queued objects or buffered child
 * pointers remain (flushing the tail batch can enqueue new descendants). */
___CONC_ALWAYS_INLINE int ___conc_census_drain_must_continue(
    uint64_t next_idx,
    uint64_t count,
    unsigned int bcnt,
    int failed)
{
  return (failed == 0 && (next_idx < count || bcnt > 0u)) ? 1 : 0;
}

/* Suppress wasted read-only header prefetches during Minor GC cell marking
 * when `pf_hdr` lies inside the MRU skipped non-evacuating mature half. */
___CONC_ALWAYS_INLINE int ___conc_mark_prefetch_useful(
    uint64_t pf_hdr,
    uint64_t mskip_lo,
    uint64_t half_bytes)
{
  return (mskip_lo != UINT64_C(0) && (pf_hdr - mskip_lo) < half_bytes) ? 0 : 1;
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

/* ---------------------------------------------------------------------------
 * 21. Dual-Target Census Bitmap Prefetch, Unrolled Pair/Triple Census Arity,
 *     TTAS Chunk-FIFO Trylock Pre-Peek, & Dual-Tier Chase-Lev Backoff Cap
 *     Shared by copy-planning.inc, heap-sections.inc, concurrent.scm, and
 *     direct-include CBMC PSO weak-memory verification models.
 * --------------------------------------------------------------------------- */

/* Strictly in-bounds check before computing and prefetching the 2-bit-per-word
 * census occupancy bitmap line corresponding to header address `pf_hdr`. */
___CONC_ALWAYS_INLINE int ___conc_census_bitmap_prefetch_valid(
    uint64_t pf_hdr,
    uint64_t census_lo,
    uint64_t half_bytes,
    int has_bits)
{
  return (has_bits != 0 && (pf_hdr - census_lo) < half_bytes) ? 1 : 0;
}

/* Exact bitmap word index `((rel_bytes >> word_shift) / spw)` for a valid
 * section-relative byte offset `rel_bytes < half_bytes` (returns 0 if spw=0). */
___CONC_ALWAYS_INLINE uint64_t ___conc_census_bitmap_word_index(
    uint64_t rel_bytes,
    unsigned int word_shift,
    unsigned int spw)
{
  if (spw == 0u || word_shift >= 64u)
    return UINT64_C(0);
  return (rel_bytes >> word_shift) / (uint64_t)spw;
}

/* Classify small plain pointer-only census objects for inline branch-minimal
 * unrolling: 2 = pair/2-word, 3 = binary-tree/3-word, 0 = generic loop. */
___CONC_ALWAYS_INLINE unsigned int ___conc_census_drain_fast_arity(uint64_t words)
{
  if (words == UINT64_C(2))
    return 2u;
  if (words == UINT64_C(3))
    return 3u;
  return 0u;
}

/* Read-only TTAS pre-peek eligibility before attempting a CAS trylock on a
 * GC worker's chunk-FIFO gate: skips futile bus-invalidating CAS instructions
 * when the queue is empty (`queued <= 0`) or the gate is held (`gate != 0`). */
___CONC_ALWAYS_INLINE int ___conc_chunk_trylock_eligible(
    int64_t queued,
    uint64_t gate_val)
{
  return (queued > 0 && gate_val == UINT64_C(0)) ? 1 : 0;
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

/* ---------------------------------------------------------------------------
 * 22. Aligned BFS Queue-Tail Write-Intent Prefetch, Quad Census Arity &
 *     Immediate Skip, & Uniform Mask-First Three-Tier Chase-Lev Backoff
 *     Shared by copy-planning.inc, concurrent.scm, and direct-include CBMC
 *     PSO weak-memory verification models.
 * --------------------------------------------------------------------------- */

/* Overflow-safe cache-line-aligned write-intent prefetch guard for the census
 * BFS queue tail: returns 1 iff `q_cnt` is aligned to `(stride_mask + 1)`
 * elements (e.g. `stride_mask = 15` = one prefetch per 128-byte cache line)
 * and `q_cnt + ahead < q_cap` without uint64_t wraparound. */
___CONC_ALWAYS_INLINE int ___conc_census_queue_store_prefetch_valid(
    uint64_t q_cnt,
    uint64_t q_cap,
    uint64_t ahead,
    uint64_t stride_mask)
{
  return ((q_cnt & stride_mask) == UINT64_C(0) &&
          q_cap > q_cnt &&
          (q_cap - q_cnt) > ahead) ? 1 : 0;
}

/* Classify small plain pointer-only census objects for inline branch-minimal
 * unrolling: 2 = pair/2-word, 3 = 3-word, 4 = 4-word vector/record, 0 = loop. */
___CONC_ALWAYS_INLINE unsigned int ___conc_census_drain_fast_arity_v2(
    uint64_t words)
{
  if (words == UINT64_C(2))
    return 2u;
  if (words == UINT64_C(3))
    return 3u;
  if (words == UINT64_C(4))
    return 4u;
  return 0u;
}

/* Overflow-safe bounds guard for 4-wide immediate-word skip inside the
 * generic small-object census drain loop (`idx + 4 <= words`). */
___CONC_ALWAYS_INLINE int ___conc_census_drain_quad_skip_valid(
    uint64_t idx,
    uint64_t words)
{
  return (words > idx && (words - idx) >= UINT64_C(4)) ? 1 : 0;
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

/* ---------------------------------------------------------------------------
 * 23. Cold-Stat Census Max Update Guard, Dual-Stage Queue-Slot Read Prefetch,
 *     Fused Power-of-Two Rest Bounds & Single-Sub Heap Window Check, &
 *     Quad-Unrolled Short-List Length Step Guard
 *     Shared by copy-planning.inc, rest-fast-hosts.inc,
 *     predicates-accessors-and-length.scm, and direct-include CBMC PSO models.
 * --------------------------------------------------------------------------- */

/* Returns 1 strictly when a newly observed request exceeds the monotonic peak
 * `cur_max`, allowing cold peak fields to live in the census struct without
 * occupying callee-saved registers across the hot enqueue loop. */
___CONC_ALWAYS_INLINE int ___conc_census_max_update_needed(
    uint64_t request,
    uint64_t cur_max)
{
  return (request > cur_max) ? 1 : 0;
}

/* Overflow-safe cache-line-aligned read prefetch guard for the census BFS
 * queue pointer array itself (`&c->queue[next_idx + ahead]` once per
 * `stride_mask + 1` popped items, strictly verifying `next_idx + ahead < count`). */
___CONC_ALWAYS_INLINE int ___conc_census_queue_slot_prefetch_valid(
    uint64_t next_idx,
    uint64_t count,
    uint64_t ahead,
    uint64_t stride_mask)
{
  return ((next_idx & stride_mask) == UINT64_C(0) &&
          count > next_idx &&
          (count - next_idx) > ahead) ? 1 : 0;
}

/* Fused non-negative pair upper-bound check for a power-of-two-minus-one mask
 * (`mask = (1ULL << k) - 1`, e.g. 1023): evaluates `0 <= a <= mask && 0 <= b <= mask`
 * in a single bitwise OR and unsigned compare when `mask` has contiguous low 1-bits. */
___CONC_ALWAYS_INLINE int ___conc_rest_pow2_pair_in_range(
    int64_t a,
    int64_t b,
    uint64_t mask)
{
  return (a >= 0 && b >= 0 &&
          (((uint64_t)a | (uint64_t)b) <= mask)) ? 1 : 0;
}

/* Single-subtraction overflow-safe fast nursery window check for positive
 * allocation requests (`need_bytes > 0`): returns 1 iff `hp_addr != 0`,
 * `need_bytes <= span_bytes`, and `(hp_addr - lo_addr) <= span_bytes - need_bytes`
 * (which implies `(hp_addr - lo_addr) < span_bytes` whenever `need_bytes > 0`). */
___CONC_ALWAYS_INLINE int ___conc_rest_heap_window_ok(
    uint64_t hp_addr,
    uint64_t lo_addr,
    uint64_t span_bytes,
    uint64_t need_bytes)
{
  if (hp_addr == UINT64_C(0) || need_bytes == UINT64_C(0) || need_bytes > span_bytes)
    return 0;
  return ((hp_addr - lo_addr) <= (span_bytes - need_bytes)) ? 1 : 0;
}

/* Overflow-safe guard for taking a 4-pair unrolled step inside bounded
 * short-list `length` / `##length` (`0 <= steps && steps + 4 <= max_steps`). */
___CONC_ALWAYS_INLINE int ___conc_list_len_quad_step_valid(
    int64_t steps,
    int64_t max_steps)
{
  return (steps >= 0 && max_steps >= 4 && steps <= max_steps - 4) ? 1 : 0;
}

/* ---------------------------------------------------------------------------
 * 24. Unconditional Three-in-One Census Peak Fast-Skip, Outlined Still-Object
 *     Classifier, Unaligned Pointer-Array Offset Guard, & Fused Tail-3 Rest Gate
 *     Shared by copy-planning.inc, network-host-and-services.inc,
 *     rest-fast-hosts.inc, and direct-include CBMC PSO verification models.
 * --------------------------------------------------------------------------- */

/* Computes `min(min(small_max, largest_req), small_limit)` so any object with
 * `request <= fast_peak` unconditionally satisfies all three bounds without
 * relying on external struct invariants or reloading `c->` peak fields. */
___CONC_ALWAYS_INLINE uint64_t ___conc_census_fast_peak_init(
    uint64_t small_max,
    uint64_t largest_req,
    uint64_t small_limit)
{
  uint64_t m = (small_max < largest_req) ? small_max : largest_req;
  return (m < small_limit) ? m : small_limit;
}

/* Single-compare three-in-one fast skip: returns 1 iff `request <= fast_peak`,
 * guaranteeing `request <= small_limit`, `request <= small_max`, and
 * `request <= largest_req` simultaneously. */
___CONC_ALWAYS_INLINE int ___conc_census_peak_fast_skip(
    uint64_t request,
    uint64_t fast_peak)
{
  return (request <= fast_peak) ? 1 : 0;
}

/* Exact classifier for outlined still-object census recording:
 *   0 = skip (unmarked non-young under minor GC, or already marked)
 *   1 = mark and increment still counter only (leaf subtype)
 *   2 = mark, increment still counter, and enqueue into BFS queue */
___CONC_ALWAYS_INLINE unsigned int ___conc_census_still_action(
    int is_minor,
    int is_young,
    int already_marked,
    int has_ptrs)
{
  if ((is_minor != 0 && is_young == 0) || already_marked != 0)
    return 0u;
  return (has_ptrs != 0) ? 2u : 1u;
}

/* Overflow-safe byte-offset guard for reading element `idx` of size `elem_size`
 * via strict-C23 `memcpy` from a potentially unaligned pointer/record array
 * within a buffer cap `max_bytes`. */
___CONC_ALWAYS_INLINE int ___conc_unaligned_ptr_elem_offset_valid(
    uint64_t idx,
    uint64_t elem_size,
    uint64_t max_bytes)
{
  if (elem_size == UINT64_C(0) || max_bytes < elem_size)
    return 0;
  return (idx <= (max_bytes - elem_size) / elem_size) ? 1 : 0;
}

/* Fused hot tail-3 rest-argument entry gate: returns 1 iff `np >= 1`,
 * `max_arg_regs >= 1`, `na >= np - 1`, `i = na - np + 1 >= max_arg_regs`,
 * and `((uint64_t)i | (uint64_t)np) <= mask` (for power-of-two-minus-one mask). */
___CONC_ALWAYS_INLINE int ___conc_rest_tail3_fast_eligible(
    int64_t na,
    int64_t np,
    int64_t max_arg_regs,
    uint64_t mask)
{
  int64_t i;
  if (na < 0 || np < 1 || max_arg_regs < 1 || na < np - 1)
    return 0;
  i = na - np + 1;
  if (i < max_arg_regs)
    return 0;
  return ((((uint64_t)i | (uint64_t)np) <= mask)) ? 1 : 0;
}

/* ---------------------------------------------------------------------------
 * 25. Source-Aware Mark Forwarding Write-Intent Prefetch, Exact Cache-Line
 *     Crossing Arena Store Prefetch, Hot-First Census Header Classifier, &
 *     Exclusive Bitmap Write-Intent Policy
 *     Shared by copy-reservations.inc, copy-planning.inc, and direct-include
 *     CBMC PSO verification models.
 * --------------------------------------------------------------------------- */

/* Returns 1 iff `hdr_addr` lies inside the worker's currently cached
 * evacuating from-space msection half `[census_lo, census_lo + half_bytes)`
 * (mod 2^64 unsigned difference, with non-zero base and span). Only such
 * headers are eligible for write-intent forwarding prefetch (`pstl1keep`),
 * preventing MESI S->M steals on shared permanent or read-only mature lines. */
___CONC_ALWAYS_INLINE int ___conc_mark_prefetch_write_intent(
    uint64_t hdr_addr,
    uint64_t census_lo,
    uint64_t half_bytes)
{
  return (census_lo != UINT64_C(0) &&
          half_bytes != UINT64_C(0) &&
          (hdr_addr - census_lo) < half_bytes)
           ? 1
           : 0;
}

/* Three-way source header prefetch classifier for batched GC marking:
 *   0 = skip (null header or non-evacuating mature-skip region hit)
 *   1 = read-only prefetch (`pldl1keep`, useful outside cached evac section)
 *   2 = write-intent prefetch (`pstl1keep`, useful inside cached evac section)
 * Mature-skip filtering strictly dominates write-intent promotion. */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_dual_prefetch_kind(
    uint64_t hdr_addr,
    uint64_t mskip_lo,
    uint64_t census_lo,
    uint64_t half_bytes)
{
  if (hdr_addr == UINT64_C(0) ||
      !___conc_mark_prefetch_useful(hdr_addr, mskip_lo, half_bytes))
    return 0u;
  return ___conc_mark_prefetch_write_intent(hdr_addr, census_lo, half_bytes)
           ? 2u
           : 1u;
}

/* Exact cache-line-crossing guard for variable-sized bump-allocated GC copy
 * destinations. Returns 1 iff advancing from `prev_addr` to `next_addr`
 * crosses a `2^line_shift`-byte boundary (`line_shift` in `[4, 12]`) and
 * `next_addr + lead_bytes <= limit_addr` without 64-bit wraparound. */
___CONC_ALWAYS_INLINE int ___conc_gc_arena_store_prefetch_valid(
    uint64_t prev_addr,
    uint64_t next_addr,
    uint64_t limit_addr,
    uint64_t lead_bytes,
    unsigned int line_shift)
{
  if (line_shift < 4u || line_shift > 12u)
    return 0;
  if (next_addr <= prev_addr)
    return 0;
  if ((prev_addr >> line_shift) == (next_addr >> line_shift))
    return 0;
  if (lead_bytes > limit_addr)
    return 0;
  return (next_addr <= limit_addr - lead_bytes) ? 1 : 0;
}

/* Hot-first header-type classifier for census traversal:
 *   0 = movable0 (common fast path, evaluated first)
 *   1 = permanent object (skip)
 *   2 = still object (cold outline)
 *   3 = unexpected / failure tag */
___CONC_ALWAYS_INLINE unsigned int ___conc_census_header_type_action(
    unsigned int hd_typ,
    unsigned int movable0_tag,
    unsigned int perm_tag,
    unsigned int still_tag)
{
  if (hd_typ == movable0_tag)
    return 0u;
  if (hd_typ == perm_tag)
    return 1u;
  if (hd_typ == still_tag)
    return 2u;
  return 3u;
}

/* Returns write-intent prefetch polarity (1 = `pstl1keep`) iff the census
 * occupancy bitmap is owned exclusively by the traversing worker; returns
 * read-only (0 = `pldl1keep`) otherwise. */
___CONC_ALWAYS_INLINE int ___conc_census_bitmap_prefetch_rw(int is_exclusive)
{
  return (is_exclusive != 0) ? 1 : 0;
}

/* ---------------------------------------------------------------------------
 * 26. Tail-Marked Spine Child Prefetch, Zero-Escape Census Queue Helpers,
 *     & Private vs Shared Destination Scan-Bitmap Write Policy
 *     Shared by copy-reservations.inc, copy-planning.inc, and direct-include
 *     CBMC PSO verification models.
 * --------------------------------------------------------------------------- */

/* Returns 1 iff a newly copied object is eligible for inline tail-marking
 * of its first slot (`body[0]`): non-empty payload (`words > 0`) and pointer-
 * bearing subtype (`subtype <= boxvalues_max`). */
___CONC_ALWAYS_INLINE int ___conc_gc_tail_mark_eligible(
    uint64_t words,
    unsigned int subtype,
    unsigned int boxvalues_max)
{
  return (words > UINT64_C(0) && subtype <= boxvalues_max) ? 1 : 0;
}

/* Three-way prefetch polarity for the first slot (`body[0]`) that will be
 * visited immediately on tail-mark `goto again;`:
 *   0 = skip (not tail-marked, immediate child, null hdr, or mature-skip hit)
 *   1 = read-only `pldl1keep` (outside cached evacuating from-space half)
 *   2 = write-intent `pstl1keep` (inside cached evacuating from-space half) */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_tail_child_prefetch_kind(
    int is_tail,
    int child_mem_alloc,
    uint64_t child_hdr_addr,
    uint64_t mskip_lo,
    uint64_t census_lo,
    uint64_t half_bytes)
{
  if (is_tail == 0 || child_mem_alloc == 0)
    return 0u;
  return ___conc_mark_dual_prefetch_kind(
           child_hdr_addr, mskip_lo, census_lo, half_bytes);
}

/* Returns 1 iff the census BFS queue has space for one more append (`count < cap`). */
___CONC_ALWAYS_INLINE int ___conc_census_queue_has_room(
    uint64_t count,
    uint64_t cap)
{
  return (count < cap) ? 1 : 0;
}

/* Returns 1 iff an outlined still-object census action (`___conc_census_still_action`)
 * enqueues into the BFS queue (`still_action == 2u`) and therefore requires
 * syncing/reloading caller-pinned `q_buf`, `q_cnt`, `q_cap`. */
___CONC_ALWAYS_INLINE int ___conc_census_queue_sync_needed(
    unsigned int still_action)
{
  return (still_action == 2u) ? 1 : 0;
}

/* Returns 1 iff writing a destination scan-bitmap word `sword` can use a plain
 * non-atomic load-or-store (`single_worker != 0` or `sword >= private_lo`),
 * versus 0 when multi-worker boundary overlap requires atomic release fetch-or. */
___CONC_ALWAYS_INLINE int ___conc_scan_word_is_private(
    int single_worker,
    uint64_t sword,
    uint64_t private_lo)
{
  return (single_worker != 0 || sword >= private_lo) ? 1 : 0;
}

/* ---------------------------------------------------------------------------
 * 27. Two-Entry Young From-Space MRU, Destination Scan-Bitmap Line Prefetch,
 *     Mark-Cells Cold-Start Priming, & Two-Tier Census Queue Store Stride
 *     Shared by copy-reservations.inc, object-scanning.inc, copy-planning.inc,
 *     and direct-include CBMC PSO verification models.
 * --------------------------------------------------------------------------- */

/* Two-entry MRU hit classifier for cached evacuating young from-space halves:
 *   1 = primary hit (`y0 != 0 && half_bytes != 0 && hdr_addr - y0 < half_bytes`)
 *   2 = secondary hit (`y1 != 0 && half_bytes != 0 && hdr_addr - y1 < half_bytes`)
 *   0 = miss (neither cached young from-space half contains `hdr_addr`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_young_mru2_hit(
    uint64_t hdr_addr,
    uint64_t y0,
    uint64_t y1,
    uint64_t half_bytes)
{
  if (___conc_mark_prefetch_write_intent(hdr_addr, y0, half_bytes))
    return 1u;
  if (___conc_mark_prefetch_write_intent(hdr_addr, y1, half_bytes))
    return 2u;
  return 0u;
}

/* Three-way source header prefetch classifier using a two-entry young MRU:
 *   0 = skip (null header or non-evacuating mature-skip region hit)
 *   1 = read-only prefetch (`pldl1keep`, outside both cached evac halves)
 *   2 = write-intent prefetch (`pstl1keep`, inside `y0` or `y1`)
 * Mature-skip filtering strictly dominates write-intent promotion for both
 * primary (`y0`) and secondary (`y1`) entries. */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_dual_prefetch_kind_mru2(
    uint64_t hdr_addr,
    uint64_t mskip_lo,
    uint64_t y0,
    uint64_t y1,
    uint64_t half_bytes)
{
  if (hdr_addr == UINT64_C(0) ||
      !___conc_mark_prefetch_useful(hdr_addr, mskip_lo, half_bytes))
    return 0u;
  return (___conc_mark_young_mru2_hit(hdr_addr, y0, y1, half_bytes) != 0u)
           ? 2u
           : 1u;
}

/* Overflow-safe cache-line-strided write-intent prefetch guard for the
 * destination scan-state bitmap (`scan_bits[word_idx + lookahead]`).
 * Returns 1 iff `(word_idx & stride_mask) == 0`, `lookahead > 0`, and
 * `word_idx + lookahead < total_words` without 64-bit wraparound. */
___CONC_ALWAYS_INLINE int ___conc_scan_bits_prefetch_valid(
    uint64_t word_idx,
    uint64_t total_words,
    uint64_t lookahead,
    uint64_t stride_mask)
{
  if ((word_idx & stride_mask) != UINT64_C(0))
    return 0;
  if (lookahead == UINT64_C(0) || word_idx >= total_words)
    return 0;
  return ((total_words - word_idx) > lookahead) ? 1 : 0;
}

/* Bounded prologue cold-start prefetch count for batched `mark_cells_slow`:
 * returns `0` when `n <= 0 || cap <= 0`, otherwise `min(n, cap)`. */
___CONC_ALWAYS_INLINE int64_t ___conc_mark_cells_prime_count(
    int64_t n,
    int64_t cap)
{
  if (n <= INT64_C(0) || cap <= INT64_C(0))
    return INT64_C(0);
  return (n < cap) ? n : cap;
}

/* Overflow-safe two-tier streaming store prefetch offset for the census BFS
 * queue (`q_buf[count + stride]`). Returns `far_dist` when `far_dist > near_dist`
 * and `count + far_dist < cap`, else `near_dist` when `near_dist > 0` and
 * `count + near_dist < cap`, else `0`. Fires only when `(count & stride_mask) == 0`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_census_queue_store_stride(
    uint64_t count,
    uint64_t cap,
    uint64_t near_dist,
    uint64_t far_dist,
    uint64_t stride_mask)
{
  uint64_t rem;
  if ((count & stride_mask) != UINT64_C(0) || count >= cap)
    return UINT64_C(0);
  rem = cap - count;
  if (far_dist > near_dist && rem > far_dist)
    return far_dist;
  if (near_dist > UINT64_C(0) && rem > near_dist)
    return near_dist;
  return UINT64_C(0);
}

/* ---------------------------------------------------------------------------
 * 28. Gated Mark-Cells Cold-Start Priming Window, Two-Tier Arena & Scan-Bits
 *     Write-Intent Prefetch Offsets, Fused Census Triple-Add Overflow Guard,
 *     & Three-State Lock-Free Queue Cached-Tail Sentinel Decoder
 *     Shared by copy-reservations.inc, object-scanning.inc, copy-planning.inc,
 *     lib/gambit/concurrent/concurrent.scm, and direct-include CBMC PSO models.
 * --------------------------------------------------------------------------- */

/* Gated cold-start prologue prefetch count for batched `mark_cells_slow`:
 * returns `0` when `n <= 0`, `min_n <= 0`, `cap <= 0`, or `n < min_n` so tiny
 * chunk tails pay zero priming call overhead; otherwise returns `min(n, cap)`. */
___CONC_ALWAYS_INLINE int64_t ___conc_mark_cells_prime_window(
    int64_t n,
    int64_t min_n,
    int64_t cap)
{
  if (n <= INT64_C(0) || min_n <= INT64_C(0) || cap <= INT64_C(0) || n < min_n)
    return INT64_C(0);
  return (n < cap) ? n : cap;
}

/* Overflow-safe two-tier write-intent prefetch byte offset emitted only when a
 * destination arena allocation crosses a `(1 << line_shift)`-byte cache-line
 * boundary (`prev_addr -> next_addr` within `limit_addr`).
 * Returns `far_bytes` when `far_bytes > near_bytes && next_addr + far_bytes < limit_addr`,
 * else `near_bytes` when `near_bytes > 0 && next_addr + near_bytes < limit_addr`,
 * else `0`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_gc_arena_store_prefetch_offset(
    uint64_t prev_addr,
    uint64_t next_addr,
    uint64_t limit_addr,
    uint64_t near_bytes,
    uint64_t far_bytes,
    unsigned int line_shift)
{
  uint64_t rem;
  if (next_addr <= prev_addr || line_shift >= 63u)
    return UINT64_C(0);
  if ((prev_addr >> line_shift) == (next_addr >> line_shift))
    return UINT64_C(0);
  if (next_addr >= limit_addr)
    return UINT64_C(0);
  rem = limit_addr - next_addr;
  if (far_bytes > near_bytes && rem > far_bytes)
    return far_bytes;
  if (near_bytes > UINT64_C(0) && rem > near_bytes)
    return near_bytes;
  return UINT64_C(0);
}

/* Overflow-safe two-tier cache-line-strided write-intent prefetch lookahead
 * (in bitmap words) for the destination scan-state bitmap (`scan_bits`).
 * Fires only when `(word_idx & stride_mask) == 0` and `word_idx < total_words`.
 * Returns `far_lookahead` when `far_lookahead > near_lookahead` and
 * `word_idx + far_lookahead < total_words`, else `near_lookahead` when
 * `near_lookahead > 0 && word_idx + near_lookahead < total_words`, else `0`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_bits_prefetch_offset(
    uint64_t word_idx,
    uint64_t total_words,
    uint64_t near_lookahead,
    uint64_t far_lookahead,
    uint64_t stride_mask)
{
  uint64_t rem;
  if ((word_idx & stride_mask) != UINT64_C(0) || word_idx >= total_words)
    return UINT64_C(0);
  rem = total_words - word_idx;
  if (far_lookahead > near_lookahead && rem > far_lookahead)
    return far_lookahead;
  if (near_lookahead > UINT64_C(0) && rem > near_lookahead)
    return near_lookahead;
  return UINT64_C(0);
}

/* Single-branch overflow guard for equal-increment 64-bit census accounting
 * (`src_w`, `dst_w`, `small_w` all incremented by `add_w`): returns 1 iff all
 * operands are non-negative, `add_w <= max_fix`, and
 * `max(src_w, dst_w, small_w) <= max_fix - add_w`. */
___CONC_ALWAYS_INLINE int ___conc_census_triple_add_safe(
    int64_t src_w,
    int64_t dst_w,
    int64_t small_w,
    int64_t add_w,
    int64_t max_fix)
{
  int64_t hi;
  if (add_w < INT64_C(0) || max_fix < INT64_C(0) ||
      src_w < INT64_C(0) || dst_w < INT64_C(0) || small_w < INT64_C(0) ||
      add_w > max_fix)
    return 0;
  hi = (src_w >= dst_w) ? src_w : dst_w;
  if (small_w > hi)
    hi = small_w;
  return (hi <= (max_fix - add_w)) ? 1 : 0;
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

/* ---------------------------------------------------------------------------
 * 29. Outlined Mark Source-Miss Dispatch, Unified MRU2 Tail-Child Prefetch,
 *     MRU2-Aware Mature Radix Filter, Monotone Card-Start Minimum, & Guarded
 *     Early Lock-Free Queue Tail-Seal Trigger
 *     Shared by copy-reservations.inc, lib/gambit/concurrent/concurrent.scm,
 *     and direct-include CBMC PSO weak-memory verification models.
 * --------------------------------------------------------------------------- */

/* Deterministic four-way outcome classifier for cold GC mark source-section
 * lookup misses (`ymru == 0`):
 *   1 = non-evacuating mature section skip (strictly dominates)
 *   0 = active young/evacuating from-space source hit
 *   2 = destination-half revisit skip
 *   3 = fallback to `require_fromspace_copy_source`. */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_resolve_miss_action(
    int is_mature_skip,
    int in_src,
    int in_dest)
{
  if (is_mature_skip != 0)
    return 1u;
  if (in_src != 0)
    return 0u;
  if (in_dest != 0)
    return 2u;
  return 3u;
}

/* Unified two-entry young-MRU tail-child header prefetch classifier for fused
 * movable object copying:
 *   0 = skip (not tail-eligible, immediate child, null header, or mature-skip)
 *   1 = read-only prefetch (`pldl1keep`, outside both `census_lo` and `census_lo_prev`)
 *   2 = write-intent prefetch (`pstl1keep`, inside `census_lo` or `census_lo_prev`).
 * Mature-skip (`mskip_lo`) strictly dominates write-intent promotion. */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_tail_child_prefetch_kind_mru2(
    int eligible,
    int tc_mem,
    uint64_t tc_hdr,
    uint64_t mskip_lo,
    uint64_t census_lo,
    uint64_t census_lo_prev,
    uint64_t half_bytes)
{
  if (eligible == 0 || tc_mem == 0)
    return 0u;
  return ___conc_mark_dual_prefetch_kind_mru2(
    tc_hdr, mskip_lo, census_lo, census_lo_prev, half_bytes);
}

/* Two-entry young-MRU filter gating minor-GC read-only mature radix lookups:
 * returns 1 iff `fast_m_span != 0`, `hdr_addr` misses both cached young
 * from-space halves (`census_lo`, `census_lo_prev`), and `(hdr_addr - m_lo) < fast_m_span`. */
___CONC_ALWAYS_INLINE int ___conc_mark_mature_radix_needed(
    uint64_t hdr_addr,
    uint64_t census_lo,
    uint64_t census_lo_prev,
    uint64_t half_bytes,
    uint64_t m_lo,
    uint64_t fast_m_span)
{
  if (fast_m_span == UINT64_C(0))
    return 0;
  if (___conc_mark_young_mru2_hit(hdr_addr, census_lo, census_lo_prev, half_bytes) != 0u)
    return 0;
  return ((hdr_addr - m_lo) < fast_m_span) ? 1 : 0;
}

/* Monotone idempotent minimum update for per-card first-object start offsets. */
___CONC_ALWAYS_INLINE unsigned int ___conc_gc_card_min_start(
    unsigned int cur_start,
    unsigned int in_card)
{
  return (in_card < cur_start) ? in_card : cur_start;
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

/* ---------------------------------------------------------------------------
 * 30. Outlined Scan/Census Mature-Radix Dispatch, Value-Only Census Slow-Add
 *     Overflow Guard, Lock-Free Queue Single-Allocator Election Wait Budget,
 *     & Monotone Cached-Tail Advance Guard
 *     Shared by object-scanning.inc, copy-planning.inc,
 *     lib/gambit/concurrent/concurrent.scm, and direct-include CBMC PSO
 *     weak-memory verification models.
 * --------------------------------------------------------------------------- */

/* Deterministic three-way dispatch for cold mature-radix miss resolution inside
 * complete-chunk scanning after both two-entry minor MRU bases miss:
 *   1 = minor-GC read-only mature radix probe (fast_minor != 0 && in_minor_span != 0)
 *   2 = concurrent major-marking probe (fast_minor == 0 && major_marking != 0 && in_major_span != 0)
 *   0 = no lookup needed.
 * Active minor-GC fast mode (`fast_minor != 0`) strictly masks major mode. */
___CONC_ALWAYS_INLINE unsigned int ___conc_scan_mature_miss_action(
    int fast_minor,
    int in_minor_span,
    int major_marking,
    int in_major_span)
{
  if (fast_minor != 0)
    return (in_minor_span != 0) ? 1u : 0u;
  if (major_marking != 0 && in_major_span != 0)
    return 2u;
  return 0u;
}

/* Overflow-safe single-subtraction minor-GC mature-radix lookup gate inside
 * `census_array`: returns 1 iff `m_span != 0`, `hdr_addr` lies outside the
 * active cached young from-space half `[census_lo, census_lo + half_bytes)`
 * (when `has_census_bits != 0 && half_bytes != 0`), and
 * `(hdr_addr - m_lo) < m_span`. */
___CONC_ALWAYS_INLINE int ___conc_census_mature_radix_needed(
    uint64_t hdr_addr,
    uint64_t census_lo,
    uint64_t half_bytes,
    int has_census_bits,
    uint64_t m_lo,
    uint64_t m_span)
{
  if (m_span == UINT64_C(0))
    return 0;
  if (has_census_bits != 0 && half_bytes != UINT64_C(0) &&
      (hdr_addr - census_lo) < half_bytes)
    return 0;
  return ((hdr_addr - m_lo) < m_span) ? 1 : 0;
}

/* Pure by-value overflow check for the rare 64-bit `census_array` peak-update
 * path (`request > fast_peak`), avoiding address-taken counter locals so hot
 * totals stay register-resident. Returns 1 iff all inputs are non-negative,
 * `src_w + span <= max_fix`, `dst_w + request <= max_fix`, and (whenever
 * `request <= small_limit`) `small_w + request <= max_fix`. */
___CONC_ALWAYS_INLINE int ___conc_census_slow_add_safe(
    int64_t src_w,
    int64_t dst_w,
    int64_t small_w,
    int64_t span,
    int64_t request,
    int64_t small_limit,
    int64_t max_fix)
{
  if (src_w < INT64_C(0) || dst_w < INT64_C(0) || small_w < INT64_C(0) ||
      span < INT64_C(0) || request < INT64_C(0) || max_fix < INT64_C(0))
    return 0;
  if (span > max_fix || request > max_fix)
    return 0;
  if (src_w > max_fix - span || dst_w > max_fix - request)
    return 0;
  if (request <= small_limit && small_w > max_fix - request)
    return 0;
  return 1;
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

/* ---------------------------------------------------------------------------
 * 31. Scan 2-Way LRU Mature-Skip Lookup, Mark Cold Secondary-Base Dispatch,
 *     Single-Pass RCpc Work-Stealing Bounds State, Single-Use LFQ Immediate
 *     Slot-Clear Gate, & Deferred Keyword-Default Descriptor Reload Mask
 *     Shared by object-scanning.inc, copy-reservations.inc,
 *     lib/gambit/concurrent/concurrent.scm, rest-fast-hosts.inc, and
 *     direct-include CBMC PSO weak-memory verification models.
 * --------------------------------------------------------------------------- */

/* Two-entry LRU mature-skip probe for complete-chunk scanning using wrap-safe
 * unsigned half-section subtraction (`half_bytes != 0`, zero base = empty):
 *   1 = primary MRU hit (`m0`, no swap required)
 *   2 = secondary hit (`m1`, caller swap-promotes `m1 <-> m0` for true LRU)
 *   0 = miss on both cached half bases. */
___CONC_ALWAYS_INLINE unsigned int ___conc_scan_mskip_mru2_lookup(
    uint64_t hdr_addr,
    uint64_t m0,
    uint64_t m1,
    uint64_t half_bytes)
{
  if (half_bytes == UINT64_C(0))
    return 0u;
  if (m0 != UINT64_C(0) && (hdr_addr - m0) < half_bytes)
    return 1u;
  if (m1 != UINT64_C(0) && (hdr_addr - m1) < half_bytes)
    return 2u;
  return 0u;
}

/* Cold mature-miss dispatch shared by outlined mark-loop resolution helpers
 * (`mark_array_slow` and `mark_cells_slow`):
 *   0 = minor fast-skip disabled (`fast_minor == 0 || half_bytes == 0`)
 *   1 = primary cached mature base hit (`m0`)
 *   2 = secondary cached mature base hit (`m1`, skip two-level radix walk)
 *   3 = both cached bases missed; probe read-only mature radix table. */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_mskip_resolve_action(
    int fast_minor,
    uint64_t hdr_addr,
    uint64_t m0,
    uint64_t m1,
    uint64_t half_bytes)
{
  if (fast_minor == 0 || half_bytes == UINT64_C(0))
    return 0u;
  if (m0 != UINT64_C(0) && (hdr_addr - m0) < half_bytes)
    return 1u;
  if (m1 != UINT64_C(0) && (hdr_addr - m1) < half_bytes)
    return 2u;
  return 3u;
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

/* Missing-default bitmask for zero-push 1- or 2-keyword rest handlers:
 *   - `nb_key <= 0` -> 0
 *   - `nb_key == 1` -> bit 0 set iff `(seen_mask & 1u) == 0u`
 *   - `nb_key >= 2` -> `(~seen_mask) & 3u` (bits 0..1 for missing kw0/kw1).
 * Returning 0 keeps the descriptor pointer reload strictly off the hot path. */
___CONC_ALWAYS_INLINE unsigned int ___conc_key_rest_default_reload_mask(
    unsigned int seen_mask,
    int64_t nb_key)
{
  if (nb_key <= INT64_C(0))
    return 0u;
  if (nb_key == INT64_C(1))
    return ((seen_mask & 1u) == 0u) ? 1u : 0u;
  return (~seen_mask) & 3u;
}

/* ---------------------------------------------------------------------------
 * 32. Still-Object Pointer-Subtype Scrub Gate, Two-Arg Mark Secondary-Base
 *     Dispatch, Key-Rest Epilogue Register Layout, Tagged Pair-End Address,
 *     & Depth-Matched Work-Stealing Single-Peer Retry Gate
 *     Shared by object-allocation.inc, copy-reservations.inc,
 *     rest-fast-hosts.inc, lib/gambit/concurrent/concurrent.scm, and
 *     direct-include CBMC PSO weak-memory verification models.
 * --------------------------------------------------------------------------- */

/* Returns 1 iff a newly allocated still object of `subtype` can contain
 * GC-traced Scheme references (`subtype < foreign_subtype`, covering
 * `___sVECTOR..___sRETURN`) and must have its payload zero-scrubbed to
 * immediate fixnum 0 before being linked onto `young_still_objs_`.
 * Leaf subtypes (`>= foreign_subtype`: foreign, strings, numeric/byte
 * vectors, flonums, bignums) carry zero traced edges and skip scrubbing. */
___CONC_ALWAYS_INLINE int ___conc_still_subtype_needs_scrub(
    unsigned int subtype,
    unsigned int foreign_subtype)
{
  return (subtype < foreign_subtype) ? 1 : 0;
}

/* Cold two-argument mark mature-miss classifier invoked strictly after the
 * inline primary cached base (`m0`) check missed:
 *   0 = invalid geometry (`half_bytes == 0`)
 *   1 = secondary cached mature base hit (`epoch_match != 0 && sec_m1 != 0 &&
 *       (hdr_addr - sec_m1) < half_bytes`; promote `sec_m1` without radix walk)
 *   2 = secondary missed or stale epoch; probe read-only mature radix table. */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_mskip_sec_action(
    int epoch_match,
    uint64_t hdr_addr,
    uint64_t sec_m1,
    uint64_t half_bytes)
{
  if (half_bytes == UINT64_C(0))
    return 0u;
  if (epoch_match != 0 && sec_m1 != UINT64_C(0) &&
      (hdr_addr - sec_m1) < half_bytes)
    return 1u;
  return 2u;
}

/* Epilogue register-placement layout for zero-push 1- or 2-keyword rest
 * handlers so `nb_req_opt` reload stays strictly off the hot `nb_key == 2`
 * path:
 *   0 = two-keyword (`nb_key >= 2`: `r[1]=kv0, r[2]=kv1, r[3]=rest`)
 *   1 = one-keyword, zero req/opt (`nb_key == 1 && nb_req_opt == 0`)
 *   2 = one-keyword, nonzero req/opt (`nb_key == 1 && nb_req_opt != 0`)
 *   3 = out-of-domain (`nb_key <= 0`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_key_rest_finish_layout(
    int64_t nb_key,
    int64_t nb_req_opt)
{
  if (nb_key <= INT64_C(0))
    return 3u;
  if (nb_key >= INT64_C(2))
    return 0u;
  return (nb_req_opt == INT64_C(0)) ? 1u : 2u;
}

/* Algebraic pair-from-end tagging matching `___PAIR_FROM_END(end)`:
 * computes `(end_addr - ref_offset_bytes) + pair_tag` in wrap-safe unsigned
 * 64-bit arithmetic so pair pointer tagging preserves exact alignment tags
 * without coupling raw heap-cursor stores to tagged-pointer IV bases. */
___CONC_ALWAYS_INLINE uint64_t ___conc_rest_pair_tag_addr(
    uint64_t end_addr,
    uint64_t ref_offset_bytes,
    uint64_t pair_tag)
{
  return (end_addr - ref_offset_bytes) + pair_tag;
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

/* ---------------------------------------------------------------------------
 * 33. Single-Register Mark Census Budget Countdown, Chase-Lev Retry-Loop
 *     Continuation Guard, Lock-Free Queue Cached-Tail Refresh Classifier,
 *     Linearizable Shallow-Tail CAS Outcome, & Flat Bucket Pair-Copy Count
 *     Shared by copy-reservations.inc, lib/gambit/concurrent/concurrent.scm,
 *     and direct-include CBMC PSO weak-memory verification models.
 * --------------------------------------------------------------------------- */

/* Returns 1 iff `required` words fit within the remaining copy-census budget
 * `rem` (`required <= rem`), enabling single-register countdown tracking in
 * mark loops without holding both copied-word sum and remaining limit live. */
___CONC_ALWAYS_INLINE int ___conc_mark_budget_fits(
    uint64_t rem,
    uint64_t required)
{
  return (required <= rem) ? 1 : 0;
}

/* Recovers exact words copied during a mark window from the initial census
 * headroom `init_rem` and current countdown `cur_rem` (saturating at 0 when
 * `cur_rem >= init_rem` so unsigned underflow is impossible). */
___CONC_ALWAYS_INLINE uint64_t ___conc_mark_budget_used(
    uint64_t init_rem,
    uint64_t cur_rem)
{
  return (init_rem > cur_rem) ? (init_rem - cur_rem) : UINT64_C(0);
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

/* ---------------------------------------------------------------------------
 * 34. Saturating Mark Budget Headroom, Census 2-Entry MRU Shift Guard,
 *     Tight Three-Tier Uniform Chase-Lev Backoff, Tiered Steal-Retry Depth,
 *     & Unified Lock-Free Queue Cached-Tail Refresh Store Resolver
 *     Shared by copy-reservations.inc, lib/gambit/concurrent/concurrent.scm,
 *     and direct-include CBMC PSO weak-memory verification models.
 * --------------------------------------------------------------------------- */

/* Saturating initial copy-census headroom (`dest_words - reserved_words`,
 * clamped to 0 when `dest_words <= reserved_words` so unsigned underflow is
 * impossible). Exact complement of `___conc_mark_budget_used`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_mark_budget_init(
    uint64_t dest_words,
    uint64_t reserved_words)
{
  return (dest_words > reserved_words) ? (dest_words - reserved_words) : UINT64_C(0);
}

/* Returns 1 iff a newly observed active census section base `new_lo` is
 * non-zero and distinct from the current MRU head `cur_lo`, guarding 2-entry
 * `(census_lo, census_lo_prev)` shift inside outlined slow copy paths. */
___CONC_ALWAYS_INLINE int ___conc_mark_census_mru_shift_needed(
    uint64_t cur_lo,
    uint64_t new_lo)
{
  return (new_lo != UINT64_C(0) && new_lo != cur_lo) ? 1 : 0;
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

/* ---------------------------------------------------------------------------
 * 35. Bitwise Word-Batch Scan Validation, LFQ Segment-Advance Step Resolver,
 *     and Lock-Free Persistent List CAS Retry Action Classifier
 *     Shared by object-scanning.inc, concurrent.scm, gc-and-vm.scm protocol
 *     proofs, and direct-include CBMC PSO weak-memory verification models.
 * --------------------------------------------------------------------------- */

/* Odd-bit done mask derived from an even-bit `GC_SCAN_READY` (1) lane mask
 * (`(ready_mask & 0xAAAAAAAAAAAAAAAAULL) == 0`). Eliminates per-object
 * `done_mask` accumulation inside hot word-batch scan loops. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_batch_done_mask(
    uint64_t ready_mask)
{
  return ready_mask << 1;
}

/* Returns 1 iff every even-bit lane selected by `ready_mask` holds state
 * `GC_SCAN_READY` (0b01) in `prev`, and 0 if any selected lane is unpublished
 * (0b00) or already claimed/done (0b10/0b11). */
___CONC_ALWAYS_INLINE unsigned int ___conc_scan_batch_all_ready(
    uint64_t prev,
    uint64_t ready_mask)
{
  return ((prev & (ready_mask | (ready_mask << 1))) == ready_mask) ? 1u : 0u;
}

/* Even-bit mask of lanes in `ready_mask` whose 2-bit state in `prev` is
 * `GC_SCAN_UNPUBLISHED` (0b00). Non-zero triggers fatal scan-before-init. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_batch_unpub_mask(
    uint64_t prev,
    uint64_t ready_mask)
{
  return ready_mask & ~(prev | (prev >> 1));
}

/* Odd-bit commit mask (`2 << sh`) for lanes in `ready_mask` whose 2-bit state
 * in `prev` is `GC_SCAN_READY` (0b01), used on cold partial single-worker
 * commits without maintaining an `all_shift[]` stack array. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_batch_commit_mask(
    uint64_t prev,
    uint64_t ready_mask)
{
  return (ready_mask & prev & ~(prev >> 1)) << 1;
}

/* Even-bit mask of lanes in `ready_mask` whose 2-bit state in `prev` is
 * already claimed (`GC_SCAN_OWNED` 0b10 or `GC_SCAN_DONE` 0b11). Popcount
 * equals the exact duplicate-scan increment for the word batch. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_batch_dup_mask(
    uint64_t prev,
    uint64_t ready_mask)
{
  return ready_mask & (prev >> 1);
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

/* ============================================================================
 * Section 36: Packed arena fast-state metadata, keyword-rest finish/meta
 * packing, atomic memory-order fast dispatch, and LFQ slot-state partition
 * ============================================================================ */

/* Pack fused-copy arena metadata into one 64-bit word to shrink live register
 * pressure inside moving collector loops:
 *   bits [15:0]  : last_card (0..65534, clamped sentinel 0xFFFF = uninitialized)
 *   bits [31:16] : private_scan_word_lo (0..65534, clamped sentinel 0xFFFF)
 *   bits [62:32] : gc_dest_offset in words (masked to 31 bits)
 *   bit  [63]    : single_worker flag (0 or 1).
 * For any card < 0xFFFF and sword < 0xFFFF, 16-bit saturation preserves exact
 * equality (card == last_card) and threshold (sword >= priv_lo) semantics. */
___CONC_ALWAYS_INLINE uint64_t ___conc_afs_meta_pack(
    uint32_t last_card,
    uint64_t priv_lo,
    uint64_t dest_off,
    int single_worker)
{
  uint64_t lc = (last_card >= 0xFFFFu) ? UINT64_C(0xFFFF) : (uint64_t)last_card;
  uint64_t pl = (priv_lo >= UINT64_C(0xFFFF)) ? UINT64_C(0xFFFF) : priv_lo;
  uint64_t df = dest_off & UINT64_C(0x7FFFFFFF);
  uint64_t sw = (single_worker != 0) ? (UINT64_C(1) << 63) : UINT64_C(0);
  return lc | (pl << 16) | (df << 32) | sw;
}

___CONC_ALWAYS_INLINE unsigned int ___conc_afs_meta_last_card(uint64_t meta)
{
  return (unsigned int)(meta & UINT64_C(0xFFFF));
}

___CONC_ALWAYS_INLINE uint64_t ___conc_afs_meta_set_last_card(
    uint64_t meta,
    uint32_t card)
{
  uint64_t lc = (card >= 0xFFFFu) ? UINT64_C(0xFFFF) : (uint64_t)card;
  return (meta & ~UINT64_C(0xFFFF)) | lc;
}

___CONC_ALWAYS_INLINE uint64_t ___conc_afs_meta_priv_lo(uint64_t meta)
{
  return (meta >> 16) & UINT64_C(0xFFFF);
}

___CONC_ALWAYS_INLINE uint64_t ___conc_afs_meta_set_priv_lo(
    uint64_t meta,
    uint64_t priv_lo)
{
  uint64_t pl = (priv_lo >= UINT64_C(0xFFFF)) ? UINT64_C(0xFFFF) : priv_lo;
  return (meta & ~(UINT64_C(0xFFFF) << 16)) | (pl << 16);
}

___CONC_ALWAYS_INLINE uint64_t ___conc_afs_meta_dest_off(uint64_t meta)
{
  return (meta >> 32) & UINT64_C(0x7FFFFFFF);
}

___CONC_ALWAYS_INLINE int ___conc_afs_meta_single_worker(uint64_t meta)
{
  return (int)(meta >> 63);
}

/* Fused exit predicate for register-direct 2-keyword + rest fast handler:
 * returns 1 iff nb_key == 2 and both keyword arguments were supplied so
 * neither default reload nor 1-keyword layout dispatch is required. */
___CONC_ALWAYS_INLINE int ___conc_key_rest_fast2_complete(
    unsigned int seen_mask,
    int64_t nb_key)
{
  return (nb_key == INT64_C(2) && (seen_mask & 3u) == 3u) ? 1 : 0;
}

/* Compact packing of (m, seen_mask, nb_key in {1,2}) into one 64-bit word so
 * outlined zero-push tail-3 rest builders fit strictly within register args:
 *   bits [1:0]  : seen_mask & 3
 *   bit  [2]    : 1 iff nb_key == 2 (0 encodes nb_key == 1)
 *   bits [19:4] : m & 0xFFFF (for m > 0, else 0). */
___CONC_ALWAYS_INLINE uint64_t ___conc_key_rest_pack_meta(
    int64_t m,
    unsigned int seen_mask,
    int64_t nb_key)
{
  uint64_t mm = (m > INT64_C(0)) ? ((uint64_t)m & UINT64_C(0xFFFF)) : UINT64_C(0);
  uint64_t sm = (uint64_t)(seen_mask & 3u);
  uint64_t k2 = (nb_key == INT64_C(2)) ? UINT64_C(4) : UINT64_C(0);
  return (mm << 4) | k2 | sm;
}

___CONC_ALWAYS_INLINE int64_t ___conc_key_rest_meta_m(uint64_t meta)
{
  return (int64_t)((meta >> 4) & UINT64_C(0xFFFF));
}

___CONC_ALWAYS_INLINE unsigned int ___conc_key_rest_meta_seen(uint64_t meta)
{
  return (unsigned int)(meta & UINT64_C(3));
}

___CONC_ALWAYS_INLINE int64_t ___conc_key_rest_meta_nb_key(uint64_t meta)
{
  return ((meta & UINT64_C(4)) != UINT64_C(0)) ? INT64_C(2) : INT64_C(1);
}

/* Unified fast-path memory-order code classifier matching two hot order
 * symbols plus omitted absent sentinel (-> 4, seq-cst), returning -1 for cold
 * or invalid order objects so callers merge all fast arms into one return. */
___CONC_ALWAYS_INLINE int ___conc_atomic_order_fast_code(
    uint64_t order,
    uint64_t sym0,
    uint64_t sym1,
    uint64_t absent_obj,
    int code0,
    int code1)
{
  if (order == sym0)
    return code0;
  if (order == sym1)
    return code1;
  if (order == absent_obj)
    return 4;
  return -1;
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

/* ============================================================================
 * Section 37: Still-vector card-map bounds/indexing, LFQ enqueue seal edge,
 * key-rest parity/slot bit, unified census triple budget, 64-bit circular
 * scan-steal rotate, and 3-symbol RMW memory-order fast dispatch
 * ============================================================================ */

/* Underflow-free card-map index bounds check for non-moving still vectors:
 * returns 1 iff slen >= still_body + bwords and idx < slen - still_body - bwords. */
___CONC_ALWAYS_INLINE int ___conc_still_card_in_bounds(
    uint64_t idx,
    uint64_t slen,
    uint64_t still_body,
    uint64_t bwords)
{
  if (slen < still_body)
    return 0;
  uint64_t avail = slen - still_body;
  if (avail < bwords)
    return 0;
  return (idx < (avail - bwords)) ? 1 : 0;
}

/* Word offset inside a still-vector trailing card bitmap via combined shift. */
___CONC_ALWAYS_INLINE uint64_t ___conc_still_card_word_index(
    uint64_t idx,
    unsigned int card_shift,
    unsigned int word_shift)
{
  unsigned int sh = card_shift + word_shift;
  return (sh >= 64u) ? UINT64_C(0) : (idx >> sh);
}

/* Bit offset inside the selected card-bitmap word (power-of-two word_bits). */
___CONC_ALWAYS_INLINE unsigned int ___conc_still_card_bit_index(
    uint64_t idx,
    unsigned int card_shift,
    unsigned int word_bits)
{
  if (card_shift >= 64u || word_bits == 0u)
    return 0u;
  return (unsigned int)((idx >> card_shift) & (uint64_t)(word_bits - 1u));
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

/* Positive odd remainder check for zero-push key-rest stack scanning. */
___CONC_ALWAYS_INLINE int ___conc_key_rest_is_odd_stk(int64_t rem_words)
{
  return (rem_words > INT64_C(0) &&
          (((uint64_t)rem_words & UINT64_C(1)) != UINT64_C(0))) ? 1 : 0;
}

/* First-seen keyword slot bit (1 or 2) when slot is in {0, 1} and unseen; else 0. */
___CONC_ALWAYS_INLINE unsigned int ___conc_key_rest_slot_first_bit(
    unsigned int seen_mask,
    int slot)
{
  if (slot != 0 && slot != 1)
    return 0u;
  unsigned int bit = 1u << (unsigned int)slot;
  return ((seen_mask & bit) == 0u) ? bit : 0u;
}

/* Unified remaining capacity across (source_words, destination_words, small_words)
 * relative to max_fix: returns -1 on negative/out-of-range inputs, else
 * max_fix - max(src_w, dst_w, small_w) >= 0 so 64-bit census fast paths track
 * one scalar decrement instead of three parallel overflow checks and live regs. */
___CONC_ALWAYS_INLINE int64_t ___conc_census_triple_budget(
    int64_t src_w,
    int64_t dst_w,
    int64_t small_w,
    int64_t max_fix)
{
  if (max_fix < INT64_C(0) ||
      src_w < INT64_C(0) || src_w > max_fix ||
      dst_w < INT64_C(0) || dst_w > max_fix ||
      small_w < INT64_C(0) || small_w > max_fix)
    return INT64_C(-1);
  int64_t hi = (src_w >= dst_w) ? src_w : dst_w;
  if (small_w > hi)
    hi = small_w;
  return max_fix - hi;
}

/* Exact fast-path triple addition guard using remaining budget. */
___CONC_ALWAYS_INLINE int ___conc_census_budget_fits(
    int64_t add_w,
    int64_t rem)
{
  return (add_w >= INT64_C(0) && rem >= INT64_C(0) && add_w <= rem) ? 1 : 0;
}

/* Non-negative delta consumed between initial and current census budget. */
___CONC_ALWAYS_INLINE int64_t ___conc_census_budget_used(
    int64_t init_rem,
    int64_t cur_rem)
{
  return (init_rem >= INT64_C(0) && cur_rem >= INT64_C(0) && init_rem >= cur_rem)
    ? (init_rem - cur_rem)
    : INT64_C(0);
}

/* 64-bit circular rotate-right of non-empty GC worker steal bitmask so cyclic
 * probing starting at `rot` reduces from two loops (hi/lo) to one ctz loop. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_steal_ror64(
    uint64_t mask,
    unsigned int rot)
{
  unsigned int r = rot & 63u;
  return (r == 0u) ? mask : ((mask >> r) | (mask << (64u - r)));
}

/* Inverse victim worker index (mod 64) for trailing-zero position `tz` in a
 * mask rotated right by `rot`. */
___CONC_ALWAYS_INLINE unsigned int ___conc_scan_steal_victim64(
    unsigned int rot,
    unsigned int tz)
{
  return (rot + tz) & 63u;
}

/* Fast-path memory-order classifier for atomic RMW operations matching the
 * three common explicit orders (acquire-release, release, relaxed) plus the
 * omitted absent sentinel (-> 4, seq-cst), returning -1 otherwise. */
___CONC_ALWAYS_INLINE int ___conc_atomic_rmw_order_fast_code(
    uint64_t order,
    uint64_t sym_acqrel,
    uint64_t sym_rel,
    uint64_t sym_rlx,
    uint64_t absent_obj)
{
  if (order == sym_acqrel)
    return 3;
  if (order == sym_rel)
    return 2;
  if (order == sym_rlx)
    return 0;
  if (order == absent_obj)
    return 4;
  return -1;
}

/* ---------------------------------------------------------------------------
 * 38. All-Cards-Dirty Still-Object WB Elision, 4-Entry Mature-Skip MRU,
 *     28-Stripe Full-Cache-Line LFQ Bijection, Unified Steal Retry Spins,
 *     Tight Tail-3 Rest Eligibility, & Down-Counted NEON Fill Chunks
 *     Shared by generational.inc, object-scanning.inc, copy-reservations.inc,
 *     rest-fast-hosts.inc, c-decls.scm, concurrent.scm, and direct-include
 *     CBMC PSO weak-memory verification models.
 * --------------------------------------------------------------------------- */

#define ___CONC_STILL_FLAG_ALL_CARDS_DIRTY UINT64_C(64)
#define ___CONC_LFQ_CL28_STRIPES           28u
#define ___CONC_LFQ_CL28_WORDS             16u

/* Overflow- and shift-UB-safe full-bitmap mask for single-word card-map still
 * objects (`1 <= ceil(payload_cap / 2^card_shift_words) <= word_bits`).
 * Returns 0 on invalid arguments or multi-word bitmaps so callers stay on the
 * exact per-card bitmap path. */
___CONC_ALWAYS_INLINE uint64_t ___conc_still_card_full_mask_w1(
    uint64_t payload_cap,
    unsigned int card_shift_words,
    unsigned int word_bits)
{
  uint64_t num_cards;
  if (payload_cap == UINT64_C(0) || card_shift_words >= 63u ||
      word_bits == 0u || word_bits > 64u)
    return UINT64_C(0);
  num_cards = ((payload_cap - UINT64_C(1)) >> card_shift_words) + UINT64_C(1);
  if (num_cards > (uint64_t)word_bits)
    return UINT64_C(0);
  if (num_cards == UINT64_C(64))
    return ~UINT64_C(0);
  return (UINT64_C(1) << (unsigned int)num_cards) - UINT64_C(1);
}

/* Returns 1 iff single-word still card bitmap word 0 has every valid card bit
 * `[0, num_cards)` already set to 1. */
___CONC_ALWAYS_INLINE int ___conc_still_card_word0_all_dirty(
    uint64_t cword,
    uint64_t payload_cap,
    unsigned int card_shift_words,
    unsigned int word_bits)
{
  uint64_t mask = ___conc_still_card_full_mask_w1(
    payload_cap, card_shift_words, word_bits);
  return (mask != UINT64_C(0) && (cword & mask) == mask) ? 1 : 0;
}

/* Fast-path generational write-barrier elision predicate for mature still
 * objects requiring no trailing card-bitmap read: both per-processor escape
 * flags are already raised, the still object is mature and dirty, and either
 * has no card bitmap or has every valid card already marked dirty. */
___CONC_ALWAYS_INLINE int ___conc_still_wb_all_cards_dirty_fast(
    int local_young_escaped,
    int local_still_escaped,
    uint64_t sflags)
{
  if (local_young_escaped == 0 || local_still_escaped == 0)
    return 0;
  if ((sflags & ___CONC_STILL_FLAG_YOUNG) != UINT64_C(0))
    return 0;
  if ((sflags & ___CONC_STILL_FLAG_DIRTY) == UINT64_C(0))
    return 0;
  return ((sflags & ___CONC_STILL_FLAG_CARD_MAP) == UINT64_C(0) ||
          (sflags & ___CONC_STILL_FLAG_ALL_CARDS_DIRTY) != UINT64_C(0))
    ? 1
    : 0;
}

/* Extended secondary 2-slot lookup over `mature_skip_bases_[2..3]` during
 * Minor GC scanning/marking: returns 1 on m2 hit, 2 on m3 hit, or 0 on miss. */
___CONC_ALWAYS_INLINE unsigned int ___conc_scan_mskip_ext2_lookup(
    uint64_t hdr_addr,
    uint64_t m2,
    uint64_t m3,
    uint64_t half_bytes)
{
  if (half_bytes == UINT64_C(0))
    return 0u;
  if (m2 != UINT64_C(0) && (hdr_addr - m2) < half_bytes)
    return 1u;
  if (m3 != UINT64_C(0) && (hdr_addr - m3) < half_bytes)
    return 2u;
  return 0u;
}

/* Updated `mature_skip_bases_[2]` when promoting `resolved` into slot `[0]`
 * (and prior `[0]` into slot `[1]`): clears on epoch change and prevents
 * duplicate entries matching `resolved`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_mskip_ext_next_m2(
    int epoch_match,
    uint64_t prev_m1,
    uint64_t prev_m2,
    uint64_t resolved)
{
  if (epoch_match == 0)
    return UINT64_C(0);
  if (prev_m1 != UINT64_C(0) && prev_m1 != resolved)
    return prev_m1;
  return (prev_m2 != resolved) ? prev_m2 : UINT64_C(0);
}

/* Updated `mature_skip_bases_[3]` paired with `___conc_scan_mskip_ext_next_m2`:
 * clears on epoch change and keeps exact duplicate-free 4-entry LRU rotation. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_mskip_ext_next_m3(
    int epoch_match,
    uint64_t prev_m1,
    uint64_t prev_m2,
    uint64_t prev_m3,
    uint64_t resolved)
{
  if (epoch_match == 0)
    return UINT64_C(0);
  if (prev_m1 != UINT64_C(0) && prev_m1 != resolved)
    {
      if (prev_m2 != UINT64_C(0) && prev_m2 != resolved && prev_m2 != prev_m1)
        return prev_m2;
      return (prev_m3 != resolved && prev_m3 != prev_m1) ? prev_m3 : UINT64_C(0);
    }
  return (prev_m3 != resolved && prev_m3 != prev_m2) ? prev_m3 : UINT64_C(0);
}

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

/* Overflow-free tight tail-3 rest-parameter fast-path predicate algebraically
 * equivalent to `___conc_rest_tail3_fast_eligible(na, np, 3, mask)` without
 * redundant `na < 0` or `na < np - 1` sequential branches. */
___CONC_ALWAYS_INLINE int ___conc_rest_tail3_fast_eligible_tight(
    int64_t na,
    int64_t np,
    uint64_t mask)
{
  uint64_t diff;
  uint64_t i_u;
  if (np < INT64_C(1) || na <= np)
    return 0;
  diff = (uint64_t)na - (uint64_t)np;
  if (diff < UINT64_C(2))
    return 0;
  i_u = diff + UINT64_C(1);
  return ((((uint64_t)np | i_u) <= mask)) ? 1 : 0;
}

/* Exact 8-element SIMD fill chunk count (`limit / 8`) for down-counted loops. */
___CONC_ALWAYS_INLINE uint64_t ___conc_vec_fill_chunks8(uint64_t limit)
{
  return limit >> 3u;
}

/* Exact scalar remainder element count (`limit % 8`) after 8-element chunks. */
___CONC_ALWAYS_INLINE uint64_t ___conc_vec_fill_tail8(uint64_t limit)
{
  return limit & UINT64_C(7);
}

/* ---------------------------------------------------------------------------
 * 39. Small-Domain 28-Stripe LFQ Reciprocal & Tiered Lag-Spin, Zero-Spill
 *     Pre-Hoisted WS Retry & Fast Yield Recovery, Fused Key+Rest Dispatch,
 *     Tagged List Length, 16-Lane Cache-Line Fill, Tagged-Mask Hash Offset,
 *     and Compact Extended Mature-Skip Base Resolution
 *     Shared by concurrent.scm, smp-thread-ops.scm, rest-fast-hosts.inc,
 *     predicates-accessors-and-length.scm, _kernel/c-decls.scm,
 *     copy-planning.inc, copy-reservations.inc, and CBMC PSO models.
 * --------------------------------------------------------------------------- */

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

/* Single-pass overflow-free key+rest entry dispatch classifier:
 *   0 = invalid / out-of-range (delegate to kernel fallback)
 *   1 = valid general wide fast path (`___rest_fast_get_key_rest_wide`)
 *   2 = register-direct zero-push path (`nb_key in {1,2}`, `k >= 3`, `dsssl_flag == 0`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_key_rest_dispatch_mode(
    int64_t na,
    int64_t nb_req_opt,
    int64_t np,
    int64_t dsssl_flag,
    int64_t small_cap,
    uint64_t mask)
{
  uint64_t k_u;
  uint64_t nb_key_u;
  if (na < INT64_C(0) || nb_req_opt < INT64_C(0) ||
      np < INT64_C(2) || small_cap < INT64_C(1))
    return 0u;
  if (na < nb_req_opt || nb_req_opt >= np - INT64_C(1))
    return 0u;
  k_u = (uint64_t)na - (uint64_t)nb_req_opt;
  nb_key_u = (uint64_t)(np - INT64_C(1)) - (uint64_t)nb_req_opt;
  if ((k_u | (uint64_t)np) > mask || nb_key_u > (uint64_t)small_cap)
    return 0u;
  if (nb_key_u <= UINT64_C(2) && k_u >= UINT64_C(3) && dsssl_flag == INT64_C(0))
    return 2u;
  return 1u;
}

/* Overflow-free tagged-fixnum list-length multi-step loop guard (`n_raw + step_raw <= cap_raw`). */
___CONC_ALWAYS_INLINE int ___conc_list_len_tagged_step_ok(
    uint64_t n_raw,
    uint64_t cap_raw,
    uint64_t step_raw)
{
  return (cap_raw >= step_raw && n_raw <= cap_raw - step_raw) ? 1 : 0;
}

/* Direct tagged-fixnum list-length fast-return guard (`is_null && n_raw <= cap_raw`). */
___CONC_ALWAYS_INLINE int ___conc_list_len_tagged_fast_ok(
    int is_null,
    uint64_t n_raw,
    uint64_t cap_raw)
{
  return (is_null != 0 && n_raw <= cap_raw) ? 1 : 0;
}

/* Exact 16-element (128-byte cache-line) SIMD fill chunk count (`limit / 16`). */
___CONC_ALWAYS_INLINE uint64_t ___conc_vec_fill_chunks16(uint64_t limit)
{
  return limit >> 4u;
}

/* Returns 1 iff a single 8-element SIMD middle chunk remains after 16-element chunks. */
___CONC_ALWAYS_INLINE uint64_t ___conc_vec_fill_has_chunk8(uint64_t limit)
{
  return (limit >> 3u) & UINT64_C(1);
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

/* Compact secondary 2-slot mature-skip base resolver: returns `m2` on slot-2
 * hit, `m3` on slot-3 hit, or `0` on miss (unifying mark and census cold probes). */
___CONC_ALWAYS_INLINE uint64_t ___conc_mskip_ext2_hit_base(
    uint64_t hdr_addr,
    uint64_t m2,
    uint64_t m3,
    uint64_t half_bytes)
{
  unsigned int hit = ___conc_scan_mskip_ext2_lookup(hdr_addr, m2, m3, half_bytes);
  if (hit == 1u)
    return m2;
  if (hit == 2u)
    return m3;
  return UINT64_C(0);
}

/* ---------------------------------------------------------------------------
 * 40. Dedicated-Host Calm-512 AIMD Yield Ceiling, Tight Zero-Spill Chase-Lev
 *     Retry Control, Full Tagged-Fixnum LFQ Tail-Cache & Coalesced Stride-8,
 *     Byte-Domain Concurrent-Table Fast Eligibility, Single-Counter SIMD Fill,
 *     Short-List 0..3 Length Peel, and Non-Subtyped Keyword-Rest Tag Fast Exit
 *     Shared by smp-thread-ops.scm, concurrent.scm, _kernel/c-decls.scm,
 *     predicates-accessors-and-length.scm, rest-fast-hosts.inc, and CBMC PSO.
 * --------------------------------------------------------------------------- */

#define ___CONC_LFQ_CT_REFRESH_STRIDE 8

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

/* Single-counter SIMD fill step predicate for 16-element (128-byte) chunks. */
___CONC_ALWAYS_INLINE int ___conc_vec_fill_has_chunk16(uint64_t rem)
{
  return (rem >= UINT64_C(16)) ? 1 : 0;
}

/* Single-counter SIMD fill predicate for a trailing 8-element middle chunk. */
___CONC_ALWAYS_INLINE int ___conc_vec_fill_has_chunk8_rem(uint64_t rem)
{
  return (rem >= UINT64_C(8)) ? 1 : 0;
}

/* Direct short-list peel fast-return predicate (`is_null && peeled_len <= cap_len`). */
___CONC_ALWAYS_INLINE int ___conc_list_len_peel_ok(
    int is_null,
    uint64_t peeled_len,
    uint64_t cap_len)
{
  return (is_null != 0 && peeled_len <= cap_len) ? 1 : 0;
}

/* Low-tag non-subtyped fast classifier: returns 1 iff `(raw_obj & tag_mask) !=
 * subtyped_tag`, proving `raw_obj` cannot be a subtyped keyword object. */
___CONC_ALWAYS_INLINE int ___conc_key_rest_non_subtyped_tag(
    uint64_t raw_obj,
    uint64_t tag_mask,
    uint64_t subtyped_tag)
{
  return ((raw_obj & tag_mask) != subtyped_tag) ? 1 : 0;
}

/* ---------------------------------------------------------------------------
 * 41. Bi-Monotone Calm-512 Yield Hysteresis, Preemption-Adaptive LFQ Refresh
 *     Stride, Split-Branch Enqueue Seal-Edge Predicates, Bounded Lag-Spin
 *     Relax Period, and Byte-Domain Concurrent-Table Pair & Update Helpers
 *     Shared by smp-thread-ops.scm, concurrent.scm, and CBMC PSO models.
 * --------------------------------------------------------------------------- */

#define ___CONC_LFQ_CT_REFRESH_STRIDE_LOW 4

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

/* ---------------------------------------------------------------------------
 * 42. Two-Tier Calm-512 Yield Decay, Zero-Shift Tagged-Fixnum LFQ/Chase-Lev
 *     Byte-Domain Addressing & Retry Predicates, Non-Zero Xorshift32 Step,
 *     and Release-Only CoW Concurrent-Table Publish Order
 *     Shared by smp-thread-ops.scm, concurrent.scm, and CBMC PSO models.
 * --------------------------------------------------------------------------- */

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

/* =========================================================================
 * Section 43: STW SATB Active-VM Gate for GCHT Ref, O(M+n) Fast Major GC
 * Adaptive Worker Sizing, Lock-Free Permanent Symkey Read Cache, Permanent
 * Write-Barrier Cache Gate, and Interrupt-Aware Yield / Bounded Intr Spin.
 * ========================================================================= */

/* Exact delta for global active-SATB VM counter across STW phase transitions:
 *   0 -> 1 (entering ___GC_MAJOR_MARKING): +1
 *   1 -> 0 (leaving  ___GC_MAJOR_MARKING): -1
 *   0 -> 0 or 1 -> 1                     :  0 */
___CONC_ALWAYS_INLINE int ___conc_satb_vm_delta(
    int prev_marking,
    int next_marking)
{
  int p = (prev_marking != 0) ? 1 : 0;
  int n = (next_marking != 0) ? 1 : 0;
  return n - p;
}

/* Zero-TLS GCHT read-barrier pre-filter: returns 1 iff `result` is heap
 * allocated AND at least one VM is currently inside STW-synchronized SATB
 * marking. Immediates and SATB-idle rounds skip ___PSTATE TLS lookup. */
___CONC_ALWAYS_INLINE int ___conc_gcht_satb_needed(
    int result_is_mem_alloc,
    int64_t satb_active_vms)
{
  return (result_is_mem_alloc != 0 && satb_active_vms > 0) ? 1 : 0;
}

/* O(M + n) adaptive copy-worker sizing for census-free fast Major GC:
 * derives worker demand from bounded section/stack usage and still occupancy
 * without serial full-graph census, clamping to [min_required_w, w]. */
___CONC_ALWAYS_INLINE int ___conc_major_fast_target_w(
    int w,
    uint64_t upper_small,
    uint64_t occupied_still,
    uint64_t half_cap,
    int min_required_w)
{
  uint64_t copy_demand;
  uint64_t still_demand;
  uint64_t demand;
  int target;
  int floor_w;
  if (w <= 1)
    return (w < 1) ? 1 : w;
  floor_w = (min_required_w < 1) ? 1 : ((min_required_w > w) ? w : min_required_w);
  copy_demand = UINT64_C(1) + ((half_cap > UINT64_C(0)) ? (upper_small / half_cap) : UINT64_C(0));
  still_demand = (occupied_still > UINT64_C(0) && half_cap > UINT64_C(0))
                   ? (UINT64_C(1) + (occupied_still / half_cap))
                   : UINT64_C(0);
  demand = (still_demand > copy_demand) ? still_demand : copy_demand;
  if (demand >= (uint64_t)w)
    target = w;
  else
    target = (int)demand;
  if (target < floor_w)
    target = floor_w;
  return target;
}

/* Overflow-safe admission predicate for O(M + n) census-free Major GC:
 * requires fast validation, stack bound, non-negative counts, and
 * n + want_yh + k_upper <= pool_budget without signed overflow. */
___CONC_ALWAYS_INLINE int ___conc_major_fast_admit(
    int n,
    int want_yh,
    int k_upper,
    int pool_budget,
    int fast_ok,
    int max_stack_ok)
{
  int rem;
  if (!fast_ok || !max_stack_ok)
    return 0;
  if (n < 1 || want_yh < 0 || k_upper < 0 || pool_budget < 0)
    return 0;
  if (k_upper > pool_budget)
    return 0;
  rem = pool_budget - k_upper;
  if (n > rem)
    return 0;
  rem -= n;
  return (want_yh <= rem) ? 1 : 0;
}

/* Lock-free permanent symkey table reader helpers:
 *   - 2 disjoint tables: 0 = symbol, 1 = keyword
 *   - Seqlock resize version: even => no resize in progress, odd => resizing
 *   - Bounded chain walk step limit guarantees termination even if a concurrent
 *     resize temporarily relinks NEXT pointers mid-walk (falls back to gate)
 *   - Hit on a published permanent symkey is permanently valid (immutable hash
 *     and permanent name string; symbols are never uninterned). */
#define ___CONC_SYMKEY_LF_MAX_STEPS 64u

___CONC_ALWAYS_INLINE unsigned int ___conc_symkey_table_bucket(int is_keyword)
{
  return (is_keyword != 0) ? 1u : 0u;
}

___CONC_ALWAYS_INLINE int ___conc_symkey_seq_readable(uint64_t seq)
{
  return ((seq & UINT64_C(1)) == UINT64_C(0)) ? 1 : 0;
}

___CONC_ALWAYS_INLINE unsigned int ___conc_symkey_chain_bucket_index(
    uint64_t hash_val,
    unsigned int num_buckets)
{
  if (num_buckets == 0u)
    return 0u;
  return (unsigned int)(hash_val % (uint64_t)num_buckets) + 1u;
}

___CONC_ALWAYS_INLINE int ___conc_symkey_lf_step_allowed(
    unsigned int step,
    unsigned int max_steps)
{
  return (step < max_steps) ? 1 : 0;
}

___CONC_ALWAYS_INLINE int ___conc_symkey_cache_hit(
    int cand_nonnull,
    int hash_eq,
    int name_eq)
{
  return (cand_nonnull != 0 && hash_eq != 0 && name_eq != 0) ? 1 : 0;
}

/* Permanent-object write-barrier inline-cache admissibility:
 * ___PERM objects (such as processor_scmobj and vm_scmobj) never become mature
 * or still and are always scanned as GC roots, so once both local-nursery
 * escape flags are latched they may safely occupy wb_young_lo_/wb_young_span_
 * (SATB pre-store checks execute prior to wb_young_lo_ in the inline macro,
 * and SATB value filtering already skips permanent objects). */
___CONC_ALWAYS_INLINE int ___conc_wb_perm_cache_admissible(
    int is_perm,
    int local_young_escaped,
    int local_still_escaped)
{
  return (is_perm != 0 && local_young_escaped != 0 && local_still_escaped != 0) ? 1 : 0;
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

/* =========================================================================
 * Section 44: Procedure-Host Eligibility, Direct-Threshold LFQ Lag Spin,
 * Full-Mask Still Card Strip Shortcut, and Positive-Rest Grant / Non-Null
 * Mapped Heap Window Fast Check.
 * ========================================================================= */

/* Certifies that a C-declared module satisfies whole-procedure host layout:
 * all raw c-declare forms carry `procedure-host`, zero c-initialize blocks,
 * only file-scope tag/object macros, and zero inline c-procs. */
___CONC_ALWAYS_INLINE int ___conc_srfi230_proc_host_eligible(
    int raw_decl_all_certified,
    int c_inits_empty,
    int c_objs_all_tag_or_obj,
    int c_procs_empty)
{
  return (raw_decl_all_certified != 0 &&
          c_inits_empty != 0 &&
          c_objs_all_tag_or_obj != 0 &&
          c_procs_empty != 0) ? 1 : 0;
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

/* Returns 1 iff every card in a mature still-object card strip is dirty
 * (`mask != 0 && word == mask`) and the strip start `slo` lies within `cur_words`,
 * allowing a single contiguous `mark_array` call without per-bit `ctz` peeling. */
___CONC_ALWAYS_INLINE int ___conc_still_strip_full_mask_valid(
    uint64_t word,
    uint64_t mask,
    uint64_t slo,
    uint64_t cur_words)
{
  return (mask != UINT64_C(0) && word == mask && slo < cur_words) ? 1 : 0;
}

/* Overflow-safe clamped end word index `min(card_hi << card_shift_words, cur_words)`
 * for the contiguous full-mask mature still-object card strip fast path. */
___CONC_ALWAYS_INLINE uint64_t ___conc_still_strip_full_end(
    uint64_t card_hi,
    unsigned int card_shift_words,
    uint64_t cur_words)
{
  if (card_shift_words >= 64u)
    return cur_words;
  if (card_hi > (UINT64_MAX >> card_shift_words))
    return cur_words;
  {
    uint64_t shi = card_hi << card_shift_words;
    return (shi < cur_words) ? shi : cur_words;
  }
}

/* Positive-domain rest-list grant bytes `(3 * i + np + vec_body) << word_shift`
 * for tail3-eligible calls (`i >= 3`, `np >= 1`, `(i | np) <= 1023`), eliminating
 * the redundant non-negative sign clamp on `i` while remaining identical to
 * `___conc_rest_grant_words(i, np, vec_body) << word_shift`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_rest_tail3_grant_bytes(
    int64_t i,
    int64_t np,
    int64_t vec_body,
    unsigned int word_shift)
{
  uint64_t iu = (uint64_t)i;
  uint64_t npu = (uint64_t)np;
  uint64_t vbu = (uint64_t)vec_body;
  return ((iu * UINT64_C(3)) + npu + vbu) << word_shift;
}

/* Non-wrapping mapped heap-window admission check: for any non-null,
 * non-wrapping heap window `[fast_lo_b, fast_lo_b + fast_bytes]`
 * (`0 < fast_lo_b`, `fast_lo_b + fast_bytes <= UINT64_MAX`), `hp_u == 0`
 * wraps `(0 - fast_lo_b) > fast_bytes >= fast_bytes - req_bytes` and is
 * automatically rejected without a separate `hp_u != 0` branch. */
___CONC_ALWAYS_INLINE int ___conc_rest_heap_window_nonnull_ok(
    uint64_t hp_u,
    uint64_t fast_lo_b,
    uint64_t fast_bytes,
    uint64_t req_bytes)
{
  if (req_bytes == UINT64_C(0) || req_bytes > fast_bytes)
    return 0;
  return ((hp_u - fast_lo_b) <= (fast_bytes - req_bytes)) ? 1 : 0;
}

#endif /* ___CONC_PRIMITIVES_H */

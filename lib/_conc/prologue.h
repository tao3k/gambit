/* File: "_conc/prologue.h" */

/* Platform atomic/futex/attribute prologue and shared bit/packing helpers
 * for Gambit SMP internal concurrency headers. */

#ifndef ___CONC_PROLOGUE_H
#define ___CONC_PROLOGUE_H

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

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 199901L && !defined(__cplusplus)
#define ___CONC_RESTRICT restrict
#elif defined(__GNUC__) || defined(__clang__)
#define ___CONC_RESTRICT __restrict__
#else
#define ___CONC_RESTRICT
#endif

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

#endif /* ___CONC_PROLOGUE_H */

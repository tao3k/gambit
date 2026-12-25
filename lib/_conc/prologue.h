/* File: "_conc/prologue.h" */

/* Platform atomic, futex, branch-hint, and bit-operation prologue for
 * Gambit SMP internal concurrency primitives.
 *
 * Compiles under standard C99, C11, C23, and C++11 without requiring
 * C23-only keywords. Define ___CONC_STANDALONE_MODEL to bind custom
 * verification hooks (for example, CBMC PSO models) without duplicating
 * production concurrency logic.
 */

#ifndef ___CONC_PROLOGUE_H
#define ___CONC_PROLOGUE_H

#include <stdint.h>

#ifndef ___CONC_STANDALONE_MODEL

#include "os_futex.h"
#if defined(__unix__) || defined(__APPLE__)
#  include <sched.h>
#endif

#define ___CONC_VOLATILE ___VOLATILE

#if defined(__GNUC__) || defined(__clang__)
#  define ___CONC_LIKELY(x) __builtin_expect(!!(x), 1)
#  define ___CONC_UNLIKELY(x) __builtin_expect(!!(x), 0)
#  define ___CONC_ALWAYS_INLINE static inline __attribute__((always_inline))
#else
#  define ___CONC_LIKELY(x) (!!(x))
#  define ___CONC_UNLIKELY(x) (!!(x))
#  define ___CONC_ALWAYS_INLINE static inline
#endif

#define ___CONC_CPU_RELAX() ___CPU_RELAX()

#define ___CONC_FUTEX_WAIT_U32(addr, expected) \
  ___conc_os_futex_wait_u32((addr), (expected))
#define ___CONC_FUTEX_WAIT_TIMEOUT_U32(addr, expected, timeout_us) \
  ___conc_os_futex_wait_timeout_u32((addr), (expected), (timeout_us))
#define ___CONC_FUTEX_WAKE_ONE_U32(addr) \
  ___conc_os_futex_wake_one_u32((addr))
#define ___CONC_FUTEX_WAKE_ALL_U32(addr) \
  ___conc_os_futex_wake_all_u32((addr))

#if defined(__ATOMIC_RELAXED) && defined(__ATOMIC_ACQUIRE) && \
    defined(__ATOMIC_RELEASE) && defined(__ATOMIC_SEQ_CST)

#  define ___CONC_HAVE_U32_ATOMICS 1
#  define ___CONC_U32_LOAD_RELAXED(p) \
     __atomic_load_n((p), __ATOMIC_RELAXED)
#  define ___CONC_U32_LOAD_ACQUIRE(p) \
     __atomic_load_n((p), __ATOMIC_ACQUIRE)
#  define ___CONC_U32_STORE_RELAXED(p, v) \
     __atomic_store_n((p), (v), __ATOMIC_RELAXED)
#  define ___CONC_U32_STORE_RELEASE(p, v) \
     __atomic_store_n((p), (v), __ATOMIC_RELEASE)
#  define ___CONC_U32_XCHG_RELEASE(p, v) \
     __atomic_exchange_n((p), (v), __ATOMIC_RELEASE)
#  define ___CONC_U32_XCHG_ACQ_REL(p, v) \
     __atomic_exchange_n((p), (v), __ATOMIC_ACQ_REL)
#  define ___CONC_U32_CAS_ACQ(p, exp_p, des) \
     __atomic_compare_exchange_n((p), (exp_p), (des), 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)
#  define ___CONC_U32_CAS_ACQ_REL(p, exp_p, des) \
     __atomic_compare_exchange_n((p), (exp_p), (des), 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)
#  define ___CONC_U32_CAS_RELAXED(p, exp_p, des) \
     __atomic_compare_exchange_n((p), (exp_p), (des), 0, __ATOMIC_RELAXED, __ATOMIC_RELAXED)
#  define ___CONC_U32_FETCH_ADD_SEQ_CST(p, v) \
     __atomic_fetch_add((p), (v), __ATOMIC_SEQ_CST)
#  define ___CONC_U32_FETCH_SUB_SEQ_CST(p, v) \
     __atomic_fetch_sub((p), (v), __ATOMIC_SEQ_CST)
#  define ___CONC_U32_FETCH_SUB_RELEASE(p, v) \
     __atomic_fetch_sub((p), (v), __ATOMIC_RELEASE)
#  define ___CONC_U32_FETCH_OR_ACQ_REL(p, v) \
     __atomic_fetch_or((p), (v), __ATOMIC_ACQ_REL)
#  define ___CONC_U32_FETCH_AND_RELEASE(p, v) \
     __atomic_fetch_and((p), (v), __ATOMIC_RELEASE)

#elif defined(_WIN32)

#  define ___CONC_HAVE_U32_ATOMICS 1

static inline uint32_t ___conc_win32_u32_load_acq(___CONC_VOLATILE uint32_t *p)
{
  return (uint32_t)InterlockedCompareExchange((volatile LONG *)p, 0, 0);
}

static inline void ___conc_win32_u32_store_rel(___CONC_VOLATILE uint32_t *p, uint32_t v)
{
  (void)InterlockedExchange((volatile LONG *)p, (LONG)v);
}

static inline int ___conc_win32_u32_cas(
    ___CONC_VOLATILE uint32_t *p,
    uint32_t *exp_p,
    uint32_t des)
{
  uint32_t expected = *exp_p;
  uint32_t prev = (uint32_t)InterlockedCompareExchange(
      (volatile LONG *)p, (LONG)des, (LONG)expected);
  if (prev == expected)
    return 1;
  *exp_p = prev;
  return 0;
}

#  define ___CONC_U32_LOAD_RELAXED(p) (*(p))
#  define ___CONC_U32_LOAD_ACQUIRE(p) ___conc_win32_u32_load_acq((p))
#  define ___CONC_U32_STORE_RELAXED(p, v) (*(p) = (v))
#  define ___CONC_U32_STORE_RELEASE(p, v) ___conc_win32_u32_store_rel((p), (v))
#  define ___CONC_U32_XCHG_RELEASE(p, v) \
     ((uint32_t)InterlockedExchange((volatile LONG *)(p), (LONG)(v)))
#  define ___CONC_U32_XCHG_ACQ_REL(p, v) \
     ((uint32_t)InterlockedExchange((volatile LONG *)(p), (LONG)(v)))
#  define ___CONC_U32_CAS_ACQ(p, exp_p, des) ___conc_win32_u32_cas((p), (exp_p), (des))
#  define ___CONC_U32_CAS_ACQ_REL(p, exp_p, des) ___conc_win32_u32_cas((p), (exp_p), (des))
#  define ___CONC_U32_CAS_RELAXED(p, exp_p, des) ___conc_win32_u32_cas((p), (exp_p), (des))
#  define ___CONC_U32_FETCH_ADD_SEQ_CST(p, v) \
     ((uint32_t)InterlockedExchangeAdd((volatile LONG *)(p), (LONG)(v)))
#  define ___CONC_U32_FETCH_SUB_SEQ_CST(p, v) \
     ((uint32_t)InterlockedExchangeAdd((volatile LONG *)(p), -(LONG)(v)))
#  define ___CONC_U32_FETCH_SUB_RELEASE(p, v) \
     ((uint32_t)InterlockedExchangeAdd((volatile LONG *)(p), -(LONG)(v)))
#  define ___CONC_U32_FETCH_OR_ACQ_REL(p, v) \
     ((uint32_t)InterlockedOr((volatile LONG *)(p), (LONG)(v)))
#  define ___CONC_U32_FETCH_AND_RELEASE(p, v) \
     ((uint32_t)InterlockedAnd((volatile LONG *)(p), (LONG)(v)))

#endif

#ifndef ___CONC_MUTEX_SPIN_LIMIT
#  define ___CONC_MUTEX_SPIN_LIMIT 128u
#endif

#ifndef ___CONC_COND_SPIN_LIMIT
#  define ___CONC_COND_SPIN_LIMIT 64u
#endif

/*
 * Signal-safe, non-SMP-safe word (intptr_t) and int atomics plus bounded
 * spin-then-yield backoff shared by VM registry, lifecycle gates, and
 * internal lock-free runtime structures.
 */

#if (defined(__LP64__) || defined(_LP64) || defined(__x86_64__) || defined(__aarch64__))
#  if defined(__GCC_HAVE_SYNC_COMPARE_AND_SWAP_8)
#    define ___CONC_HAVE_SYNC_INTPTR 1
#  endif
#else
#  if defined(__GCC_HAVE_SYNC_COMPARE_AND_SWAP_4)
#    define ___CONC_HAVE_SYNC_INTPTR 1
#  endif
#endif

static inline void ___conc_full_fence(void)
{
#if defined(__ATOMIC_SEQ_CST)
  __atomic_thread_fence(__ATOMIC_SEQ_CST);
#elif defined(_WIN32)
  MemoryBarrier();
#elif defined(___CONC_HAVE_SYNC_INTPTR) || defined(__GCC_HAVE_SYNC_COMPARE_AND_SWAP_4)
  __sync_synchronize();
#elif !defined(___SINGLE_THREADED_VMS) || defined(___MULTIPLE_VMS)
#  error "Lock-free memory fence is required for multiple-VM or multithreaded-VM builds"
#endif
}

static inline void ___conc_release_fence(void)
{
#if defined(__ATOMIC_RELEASE)
  __atomic_thread_fence(__ATOMIC_RELEASE);
#else
  ___conc_full_fence();
#endif
}

static inline void ___conc_acquire_fence(void)
{
#if defined(__ATOMIC_ACQUIRE)
  __atomic_thread_fence(__ATOMIC_ACQUIRE);
#else
  ___conc_full_fence();
#endif
}

static inline intptr_t ___conc_intptr_load_acq(___CONC_VOLATILE intptr_t *p)
{
#if defined(__ATOMIC_ACQUIRE)
  return __atomic_load_n(p, __ATOMIC_ACQUIRE);
#elif defined(_WIN32)
#  if defined(_WIN64)
  return (intptr_t)InterlockedCompareExchange64((volatile LONGLONG *)p, 0, 0);
#  else
  return (intptr_t)InterlockedCompareExchange((volatile LONG *)p, 0, 0);
#  endif
#elif defined(___CONC_HAVE_SYNC_INTPTR)
  return __sync_val_compare_and_swap(p, (intptr_t)0, (intptr_t)0);
#elif !defined(___SINGLE_THREADED_VMS) || defined(___MULTIPLE_VMS)
#  error "Lock-free intptr acquire load is required for multiple-VM or multithreaded-VM builds"
#else
  return *p;
#endif
}

static inline void ___conc_intptr_store_rel(___CONC_VOLATILE intptr_t *p, intptr_t v)
{
#if defined(__ATOMIC_RELEASE)
  __atomic_store_n(p, v, __ATOMIC_RELEASE);
#elif defined(_WIN32)
#  if defined(_WIN64)
  (void)InterlockedExchange64((volatile LONGLONG *)p, (LONGLONG)v);
#  else
  (void)InterlockedExchange((volatile LONG *)p, (LONG)v);
#  endif
#elif defined(___CONC_HAVE_SYNC_INTPTR)
  intptr_t cur = __sync_val_compare_and_swap(p, (intptr_t)0, (intptr_t)0);
  for (;;)
    {
      intptr_t found = __sync_val_compare_and_swap(p, cur, v);
      if (found == cur)
        break;
      cur = found;
    }
#elif !defined(___SINGLE_THREADED_VMS) || defined(___MULTIPLE_VMS)
#  error "Lock-free intptr release store is required for multiple-VM or multithreaded-VM builds"
#else
  *p = v;
#endif
}

static inline intptr_t ___conc_intptr_cas_acq_rel(
    ___CONC_VOLATILE intptr_t *p,
    intptr_t expected,
    intptr_t desired)
{
#if defined(__ATOMIC_ACQ_REL) && defined(__ATOMIC_ACQUIRE)
  intptr_t cur = expected;
  (void)__atomic_compare_exchange_n(p, &cur, desired, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);
  return cur;
#elif defined(_WIN32)
#  if defined(_WIN64)
  return (intptr_t)InterlockedCompareExchange64(
      (volatile LONGLONG *)p, (LONGLONG)desired, (LONGLONG)expected);
#  else
  return (intptr_t)InterlockedCompareExchange(
      (volatile LONG *)p, (LONG)desired, (LONG)expected);
#  endif
#elif defined(___CONC_HAVE_SYNC_INTPTR)
  return __sync_val_compare_and_swap(p, expected, desired);
#elif !defined(___SINGLE_THREADED_VMS) || defined(___MULTIPLE_VMS)
#  error "Lock-free intptr CAS is required for multiple-VM or multithreaded-VM builds"
#else
  intptr_t cur = *p;
  if (cur == expected)
    *p = desired;
  return cur;
#endif
}

static inline int ___conc_int_load_acq(___CONC_VOLATILE int *p)
{
#if defined(__ATOMIC_ACQUIRE)
  return __atomic_load_n(p, __ATOMIC_ACQUIRE);
#elif defined(_WIN32)
  return (int)InterlockedCompareExchange((volatile LONG *)p, 0, 0);
#elif defined(__GCC_HAVE_SYNC_COMPARE_AND_SWAP_4)
  return __sync_val_compare_and_swap(p, 0, 0);
#elif !defined(___SINGLE_THREADED_VMS) || defined(___MULTIPLE_VMS)
#  error "Lock-free int acquire load is required for multiple-VM or multithreaded-VM builds"
#else
  return *p;
#endif
}

static inline void ___conc_int_store_rel(___CONC_VOLATILE int *p, int v)
{
#if defined(__ATOMIC_RELEASE)
  __atomic_store_n(p, v, __ATOMIC_RELEASE);
#elif defined(_WIN32)
  (void)InterlockedExchange((volatile LONG *)p, (LONG)v);
#elif defined(__GCC_HAVE_SYNC_COMPARE_AND_SWAP_4)
  int cur = __sync_val_compare_and_swap(p, 0, 0);
  for (;;)
    {
      int found = __sync_val_compare_and_swap(p, cur, v);
      if (found == cur)
        break;
      cur = found;
    }
#elif !defined(___SINGLE_THREADED_VMS) || defined(___MULTIPLE_VMS)
#  error "Lock-free int release store is required for multiple-VM or multithreaded-VM builds"
#else
  *p = v;
#endif
}

static inline void ___conc_spin_backoff(unsigned int *spins)
{
  if (*spins < 64u)
    {
      (*spins)++;
      ___CONC_CPU_RELAX();
    }
  else
    {
#if defined(_WIN32)
      SwitchToThread();
#elif defined(__unix__) || defined(__APPLE__)
      (void)sched_yield();
#else
      ___CONC_CPU_RELAX();
#endif
    }
}

#else /* ___CONC_STANDALONE_MODEL */

#  define ___CONC_HAVE_U32_ATOMICS 1
#  define ___CONC_ALWAYS_INLINE static inline

#endif /* !___CONC_STANDALONE_MODEL */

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

/*
 * Single-source address-only 4096-bit (64 x 64-bit word) blocked Bloom filter
 * helpers for STW-frozen mature-block and mature-still snapshots.
 * Rejects young nursery, post-snapshot, and permanent addresses in one read-only
 * L1 load with zero header dereferences and zero false negatives.
 */
#define ___CONC_BLOOM_WORDS        64u
#define ___CONC_MATURE_BLOOM_SHIFT 18u

#ifndef ___GC_BLOOM_HELPERS_DEFINED
___CONC_ALWAYS_INLINE uint64_t ___conc_still_bloom_hash(uint64_t addr)
{
  return (addr >> 3) * UINT64_C(0x9E3779B97F4A7C15);
}

___CONC_ALWAYS_INLINE uint64_t ___conc_mature_bloom_block(uint64_t addr)
{
  return addr >> ___CONC_MATURE_BLOOM_SHIFT;
}

___CONC_ALWAYS_INLINE uint64_t ___conc_mature_bloom_hash(uint64_t block)
{
  return block * UINT64_C(0x9E3779B97F4A7C15);
}

___CONC_ALWAYS_INLINE unsigned int ___conc_bloom_word_idx(uint64_t h)
{
  return (unsigned int)((h >> 58) & UINT64_C(63));
}

___CONC_ALWAYS_INLINE uint64_t ___conc_bloom_mask(uint64_t h)
{
  unsigned int b1 = (unsigned int)((h >> 52) & UINT64_C(63));
  unsigned int b2 = (unsigned int)((h >> 46) & UINT64_C(63));
  return (UINT64_C(1) << b1) | (UINT64_C(1) << b2);
}

___CONC_ALWAYS_INLINE int ___conc_bloom_may_contain(uint64_t word, uint64_t mask)
{
  return ((word & mask) == mask) ? 1 : 0;
}
#endif /* !___GC_BLOOM_HELPERS_DEFINED */

#endif /* ___CONC_PROLOGUE_H */

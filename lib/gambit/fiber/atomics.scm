;;;============================================================================

;;; File: "atomics.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Inline C23 Atomics, Hardware Topology, OS Futex/Ulock Parker & Spinlocks

(macro-if-c-compiled
 (c-declare
  "#include <stdlib.h>
#include <stdint.h>
#ifdef __APPLE__
#include <sys/sysctl.h>
#include <pthread/qos.h>
extern int __ulock_wait(uint32_t operation, void *addr, uint64_t value, uint32_t timeout);
extern int __ulock_wake(uint32_t operation, void *addr, uint64_t wake_value);
#define FIBER_UL_COMPARE_AND_WAIT 1u
#define FIBER_ULF_WAKE_ALL        0x00000100u
#define FIBER_ULF_NO_ERRNO        0x01000000u
#elif defined(__linux__)
#include <unistd.h>
#include <time.h>
#include <sys/syscall.h>
#include <linux/futex.h>
#endif
#if defined(__APPLE__) || defined(__linux__) || defined(__unix__)
#include <sched.h>
#include <time.h>
#include <unistd.h>
#endif

static inline double fiber_monotonic_secs(void) {
#if defined(CLOCK_MONOTONIC)
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec + (double)ts.tv_nsec * 1e-9;
#else
  return (double)time(NULL);
#endif
}

static inline int64_t fiber_monotonic_us(void) {
#if defined(CLOCK_MONOTONIC)
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000000LL + (int64_t)(ts.tv_nsec / 1000L) + 1LL;
#else
  return (int64_t)time(NULL) * 1000000LL + 1LL;
#endif
}
#if defined(__APPLE__) || defined(__FreeBSD__) || defined(__NetBSD__) || defined(__OpenBSD__)
#include <sys/event.h>
#ifdef EVFILT_USER
#define FIBER_PARKER_KQUEUE_WAKE 1
#endif
#endif

#define FIBER_IO_MAX_SHARDS 8

typedef struct {
  uint32_t seq;
  char pad1[124];
  uint64_t park_state; /* packed: (waiters << 32) | waking */
  char pad2[120];
  int io_num_shards;
  int io_wake_is_kqueue;
  uint32_t *io_sleeping_arr[FIBER_IO_MAX_SHARDS];
  int io_wake_fd_arr[FIBER_IO_MAX_SHARDS];
  char pad3[24];
} fiber_os_parker_t;

static inline void fiber_parker_trigger_io_fd(int wfd, int is_kq) {
  if (wfd < 0) return;
#ifdef FIBER_PARKER_KQUEUE_WAKE
  if (is_kq) {
    struct kevent ev;
    EV_SET(&ev, 1, EVFILT_USER, 0, NOTE_TRIGGER, 0, NULL);
    (void)kevent(wfd, &ev, 1, NULL, 0, NULL);
    return;
  }
#else
  (void)is_kq;
#endif
#if defined(__APPLE__) || defined(__linux__) || defined(__unix__)
  char b = 1;
  ssize_t ign = write(wfd, &b, 1);
  (void)ign;
#endif
}

static inline void fiber_parker_wake_io_driver_once(fiber_os_parker_t *p) {
  if (!p) return;
  int ns = __atomic_load_n(&p->io_num_shards, __ATOMIC_ACQUIRE);
  if (ns <= 0) return;
  int is_kq = __atomic_load_n(&p->io_wake_is_kqueue, __ATOMIC_RELAXED);
  for (int i = 0; i < ns; i++) {
    uint32_t *sp = p->io_sleeping_arr[i];
    if (sp && __atomic_load_n(sp, __ATOMIC_SEQ_CST) == 1u) {
      uint32_t expected = 1u;
      if (__atomic_compare_exchange_n(sp, &expected, 2u, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED)) {
        fiber_parker_trigger_io_fd(p->io_wake_fd_arr[i], is_kq);
        return;
      }
    }
  }
}

static inline void fiber_parker_wake_all_io_drivers(fiber_os_parker_t *p) {
  if (!p) return;
  int ns = __atomic_load_n(&p->io_num_shards, __ATOMIC_ACQUIRE);
  if (ns <= 0) return;
  int is_kq = __atomic_load_n(&p->io_wake_is_kqueue, __ATOMIC_RELAXED);
  for (int i = 0; i < ns; i++) {
    uint32_t *sp = p->io_sleeping_arr[i];
    if (sp && __atomic_load_n(sp, __ATOMIC_SEQ_CST) == 1u) {
      uint32_t expected = 1u;
      if (__atomic_compare_exchange_n(sp, &expected, 2u, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED)) {
        fiber_parker_trigger_io_fd(p->io_wake_fd_arr[i], is_kq);
      }
    }
  }
}

static inline void fiber_parker_wake_one_ptr(fiber_os_parker_t *p, ___VOLATILE ___WORD *searching_p) {
  if (!p) return;
#ifdef __aarch64__
  /* ARMv8-A RCsc: prior STLR (dq.tail/global-pending) + LDAR (park_state, searching) is seq-cst ordered */
  if (!searching_p || ___INT(___atomic_word_load(searching_p, 4)) == 0) {
#else
  __atomic_thread_fence(__ATOMIC_SEQ_CST);
  if (!searching_p || ___INT(___atomic_word_load(searching_p, 4)) == 0) {
#endif
    uint64_t cur = __atomic_load_n(&p->park_state, __ATOMIC_SEQ_CST);
    for (;;) {
      uint32_t w = (uint32_t)(cur >> 32);
      uint32_t k = (uint32_t)(cur & 0xffffffffu);
      if (w == 0u) {
        fiber_parker_wake_io_driver_once(p);
        break;
      }
      if (k > 0u) break;
      uint64_t desired = (((uint64_t)w) << 32) | 1u;
      if (__atomic_compare_exchange_n(&p->park_state, &cur, desired, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) {
        __atomic_fetch_add(&p->seq, 1u, __ATOMIC_SEQ_CST);
#ifdef __APPLE__
        (void)__ulock_wake(FIBER_UL_COMPARE_AND_WAIT | FIBER_ULF_NO_ERRNO, &p->seq, 0);
#elif defined(__linux__)
        (void)syscall(SYS_futex, &p->seq, FUTEX_WAKE_PRIVATE, 1, NULL, NULL, 0);
#endif
        break;
      }
    }
  }
}

static inline void fiber_parker_wake_sleeper_only(fiber_os_parker_t *p) {
  if (!p) return;
  uint64_t cur = __atomic_load_n(&p->park_state, __ATOMIC_SEQ_CST);
  for (int it = 0; it < 64; it++) {
    uint32_t w = (uint32_t)(cur >> 32);
    uint32_t k = (uint32_t)(cur & 0xffffffffu);
    if (w == 0u || k > 0u) break;
    uint64_t desired = (((uint64_t)w) << 32) | 1u;
    if (__atomic_compare_exchange_n(&p->park_state, &cur, desired, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) {
      __atomic_fetch_add(&p->seq, 1u, __ATOMIC_SEQ_CST);
#ifdef __APPLE__
      (void)__ulock_wake(FIBER_UL_COMPARE_AND_WAIT | FIBER_ULF_NO_ERRNO, &p->seq, 0);
#elif defined(__linux__)
      (void)syscall(SYS_futex, &p->seq, FUTEX_WAKE_PRIVATE, 1, NULL, NULL, 0);
#endif
      break;
    }
  }
}

/* Atomically raises in-flight waking count `k` for parked OS sleepers ONLY
 * (never disturbing covered sibling I/O shard drivers), guaranteeing at least
 * `surplus` task thieves plus `uncovered` replacement shard driver(s) without
 * snowballing `k` beyond `surplus + uncovered + 1`. */
static inline void fiber_parker_wake_sleepers_io(fiber_os_parker_t *p, int surplus, int uncovered) {
  if (!p) return;
  if (surplus < 0) surplus = 0;
  if (uncovered < 0) uncovered = 0;
  if (surplus == 0 && uncovered == 0) return;
  uint64_t cur = __atomic_load_n(&p->park_state, __ATOMIC_SEQ_CST);
  for (int it = 0; it < 64; it++) {
    uint32_t w = (uint32_t)(cur >> 32);
    uint32_t k = (uint32_t)(cur & 0xffffffffu);
    if (w == 0u) break;
    uint32_t want;
    if (uncovered > 0) {
      uint32_t base = ((uint32_t)surplus > k) ? (uint32_t)surplus : k;
      want = base + (uint32_t)uncovered;
      uint32_t cap = (uint32_t)(surplus + uncovered + 1);
      if (want > cap) want = cap;
    } else {
      want = (uint32_t)surplus;
    }
    uint32_t target = (want < w) ? want : w;
    if (target <= k) break;
    uint32_t delta = target - k;
    uint64_t desired = (((uint64_t)w) << 32) | (uint64_t)target;
    if (__atomic_compare_exchange_n(&p->park_state, &cur, desired, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) {
      __atomic_fetch_add(&p->seq, 1u, __ATOMIC_SEQ_CST);
#ifdef __APPLE__
      if (target >= w) {
        (void)__ulock_wake(FIBER_UL_COMPARE_AND_WAIT | FIBER_ULF_WAKE_ALL | FIBER_ULF_NO_ERRNO, &p->seq, 0);
      } else {
        for (uint32_t i = 0; i < delta; i++) {
          (void)__ulock_wake(FIBER_UL_COMPARE_AND_WAIT | FIBER_ULF_NO_ERRNO, &p->seq, 0);
        }
      }
#elif defined(__linux__)
      (void)syscall(SYS_futex, &p->seq, FUTEX_WAKE_PRIVATE, (int)delta, NULL, NULL, 0);
#endif
      break;
    }
  }
}

static inline void fiber_parker_wake_sleepers_n(fiber_os_parker_t *p, int n) {
  fiber_parker_wake_sleepers_io(p, n, 0);
}

static inline void fiber_parker_wake_one_uncond_ptr(fiber_os_parker_t *p) {
  if (!p) return;
  uint64_t cur = __atomic_load_n(&p->park_state, __ATOMIC_SEQ_CST);
  for (;;) {
    uint32_t w = (uint32_t)(cur >> 32);
    uint32_t k = (uint32_t)(cur & 0xffffffffu);
    if (w == 0u) {
      fiber_parker_wake_io_driver_once(p);
      break;
    }
    if (k > 0u) break;
    uint64_t desired = (((uint64_t)w) << 32) | 1u;
    if (__atomic_compare_exchange_n(&p->park_state, &cur, desired, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) {
      __atomic_fetch_add(&p->seq, 1u, __ATOMIC_SEQ_CST);
#ifdef __APPLE__
      (void)__ulock_wake(FIBER_UL_COMPARE_AND_WAIT | FIBER_ULF_NO_ERRNO, &p->seq, 0);
#elif defined(__linux__)
      (void)syscall(SYS_futex, &p->seq, FUTEX_WAKE_PRIVATE, 1, NULL, NULL, 0);
#endif
      break;
    }
  }
}

static inline void fiber_parker_wake_n_ptr(fiber_os_parker_t *p, int n) {
  if (!p || n <= 0) return;
  uint64_t cur = __atomic_load_n(&p->park_state, __ATOMIC_SEQ_CST);
  for (;;) {
    uint32_t w = (uint32_t)(cur >> 32);
    uint32_t k = (uint32_t)(cur & 0xffffffffu);
    if (w == 0u) {
      fiber_parker_wake_io_driver_once(p);
      break;
    }
    uint32_t target = ((uint32_t)n < w) ? (uint32_t)n : w;
    if (target <= k) break;
    uint32_t delta = target - k;
    uint64_t desired = (((uint64_t)w) << 32) | (uint64_t)target;
    if (__atomic_compare_exchange_n(&p->park_state, &cur, desired, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) {
      __atomic_fetch_add(&p->seq, 1u, __ATOMIC_SEQ_CST);
#ifdef __APPLE__
      if (target >= w) {
        (void)__ulock_wake(FIBER_UL_COMPARE_AND_WAIT | FIBER_ULF_WAKE_ALL | FIBER_ULF_NO_ERRNO, &p->seq, 0);
      } else {
        for (uint32_t i = 0; i < delta; i++) {
          (void)__ulock_wake(FIBER_UL_COMPARE_AND_WAIT | FIBER_ULF_NO_ERRNO, &p->seq, 0);
        }
      }
#elif defined(__linux__)
      (void)syscall(SYS_futex, &p->seq, FUTEX_WAKE_PRIVATE, (int)delta, NULL, NULL, 0);
#endif
      break;
    }
  }
}

static inline void fiber_parker_wake_all_ptr(fiber_os_parker_t *p) {
  if (!p) return;
  fiber_parker_wake_all_io_drivers(p);
  uint64_t cur = __atomic_load_n(&p->park_state, __ATOMIC_SEQ_CST);
  for (;;) {
    uint32_t w = (uint32_t)(cur >> 32);
    uint64_t desired = (((uint64_t)w) << 32) | (uint64_t)w;
    if (cur == desired ||
        __atomic_compare_exchange_n(&p->park_state, &cur, desired, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) {
      break;
    }
  }
  __atomic_fetch_add(&p->seq, 1u, __ATOMIC_SEQ_CST);
#ifdef __APPLE__
  (void)__ulock_wake(FIBER_UL_COMPARE_AND_WAIT | FIBER_ULF_WAKE_ALL | FIBER_ULF_NO_ERRNO, &p->seq, 0);
#elif defined(__linux__)
  (void)syscall(SYS_futex, &p->seq, FUTEX_WAKE_PRIVATE, 0x7fffffff, NULL, NULL, 0);
#endif
}

static inline void fiber_parker_evict_waiters_ptr(fiber_os_parker_t *p) {
  if (!p) return;
  uint64_t cur = __atomic_load_n(&p->park_state, __ATOMIC_SEQ_CST);
  if ((uint32_t)(cur >> 32) > 0u) {
    for (;;) {
      uint32_t w = (uint32_t)(cur >> 32);
      if (w == 0u) break;
      uint64_t desired = (((uint64_t)w) << 32) | (uint64_t)w;
      if (cur == desired ||
          __atomic_compare_exchange_n(&p->park_state, &cur, desired, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) {
        break;
      }
    }
    __atomic_fetch_add(&p->seq, 1u, __ATOMIC_SEQ_CST);
#ifdef __APPLE__
    (void)__ulock_wake(FIBER_UL_COMPARE_AND_WAIT | FIBER_ULF_WAKE_ALL | FIBER_ULF_NO_ERRNO, &p->seq, 0);
#elif defined(__linux__)
    (void)syscall(SYS_futex, &p->seq, FUTEX_WAKE_PRIVATE, 0x7fffffff, NULL, NULL, 0);
#endif
  }
}

static inline void fiber_parker_finish_wait_post(fiber_os_parker_t *p) {
  uint64_t cur = __atomic_load_n(&p->park_state, __ATOMIC_ACQUIRE);
  for (;;) {
    uint32_t w = (uint32_t)(cur >> 32);
    uint32_t k = (uint32_t)(cur & 0xffffffffu);
    if (w == 0u) break;
    uint32_t nw = w - 1u;
    uint32_t nk = (k > 0u) ? (k - 1u) : 0u;
    if (nk > nw) nk = nw;
    uint64_t desired = (((uint64_t)nw) << 32) | (uint64_t)nk;
    if (__atomic_compare_exchange_n(&p->park_state, &cur, desired, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) {
      break;
    }
  }
}

static inline void fiber_parker_abort_wait_ptr(fiber_os_parker_t *p) {
  uint64_t cur = __atomic_load_n(&p->park_state, __ATOMIC_ACQUIRE);
  for (;;) {
    uint32_t w = (uint32_t)(cur >> 32);
    uint32_t k = (uint32_t)(cur & 0xffffffffu);
    if (w == 0u) break;
    uint32_t nw = w - 1u;
    uint32_t nk = (k > 0u) ? (k - 1u) : 0u;
    if (nk > nw) nk = nw;
    uint64_t desired = (((uint64_t)nw) << 32) | (uint64_t)nk;
    if (__atomic_compare_exchange_n(&p->park_state, &cur, desired, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) {
      break;
    }
  }
}

/* Canonical nursery-only %fiber-k freelist & oneshot-return helpers.
 * Guarantees across all carrier park/switch sites:
 *   1. Local nursery residency [alloc_heap_start_, alloc_heap_limit_)
 *   2. SATB-sound stale mature pool head flushing on pop and push
 *   3. Strict freelist capacity bound (len < 64)
 *   4. Unconditional fk[1]/fk[3] -> ___FAL clearing before oneshot stack
 *      reclamation (even on dropped mature fk) to avoid dangling mature pointers
 *   5. Exact rollback of pool & fk fields when ___try_return_oneshot_fiber_cont declines.
 */
#define FIBER_FK_PTR_IN_NURSERY(ps, ptr) \
  ((___CAST(___UWORD, (ptr)) - ___CAST(___UWORD, (ps)->mem.alloc_heap_start_)) < \
   (___CAST(___UWORD, (ps)->mem.alloc_heap_limit_) - ___CAST(___UWORD, (ps)->mem.alloc_heap_start_)))

static inline int fiber_fk_pool_flush_if_mature(
    ___processor_state ___ps, ___SCMOBJ ___ctx_obj, ___WORD *___ctx_f, ___WORD *___fk_ptr) {
  if (!FIBER_FK_PTR_IN_NURSERY(___ps, ___fk_ptr)) {
    if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
      ___GC_WRITE_BARRIER(___ps, ___ctx_obj, &___ctx_f[10], ___FAL);
    }
    ___WORD_STORE_RELAXED(&___ctx_f[10], ___FAL);
    ___ctx_f[11] = ___FIX(0);
    return 1;
  }
  return 0;
}

#if ___NB_GVM_REGS > 4
#define FIBER_ZERO_EXTRA_GVM_REGS() \
  ___SET_R2(___FIX(0L)) ___SET_R3(___FIX(0L)) ___SET_R4(___FIX(0L))
#elif ___NB_GVM_REGS > 3
#define FIBER_ZERO_EXTRA_GVM_REGS() \
  ___SET_R2(___FIX(0L)) ___SET_R3(___FIX(0L))
#elif ___NB_GVM_REGS > 2
#define FIBER_ZERO_EXTRA_GVM_REGS() \
  ___SET_R2(___FIX(0L))
#else
#define FIBER_ZERO_EXTRA_GVM_REGS()
#endif

#define FIBER_FK_RECYCLE_AND_TRY_ONESHOT_RETURN(ps, ctx_obj, ctx_f, fk_obj, fk_body) \
  do { \
    ___SCMOBJ ___ffk_nk = (fk_body)[1]; \
    ___SCMOBJ ___ffk_nval = (fk_body)[3]; \
    ___WORD ___ffk_plen = ___INT((ctx_f)[11]); \
    ___SCMOBJ ___ffk_phead = (ctx_f)[10]; \
    int ___ffk_satb = ((ps)->mem.satb_active_ != 0); \
    int ___ffk_recycled = (___ffk_plen < 64 && FIBER_FK_PTR_IN_NURSERY((ps), (fk_body))); \
    if (___EXPECT_FALSE(___ffk_satb)) { \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[1], ___FAL); \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[3], ___FAL); \
    } \
    ___WORD_STORE_RELAXED(&(fk_body)[1], ___FAL); \
    ___WORD_STORE_RELAXED(&(fk_body)[3], ___FAL); \
    if (___ffk_recycled) { \
      if (___ffk_phead != ___FAL) { \
        ___WORD *___ffk_phf = ___BODY_AS(___ffk_phead, ___tSTRUCTURE); \
        if (!FIBER_FK_PTR_IN_NURSERY((ps), ___ffk_phf)) { \
          ___ffk_phead = ___FAL; \
          ___ffk_plen = 0; \
        } \
      } \
      if (___EXPECT_FALSE(___ffk_satb)) { \
        ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[4], ___ffk_phead); \
      } \
      ___WORD_STORE_RELAXED(&(fk_body)[4], ___ffk_phead); \
      ___GC_WRITE_BARRIER((ps), (ctx_obj), &(ctx_f)[10], (fk_obj)); \
      ___WORD_STORE_RELAXED(&(ctx_f)[10], (fk_obj)); \
      (ctx_f)[11] = ___FIX(___ffk_plen + 1); \
    } \
    { \
      ___WORD ___ffk_ra; \
      ___WORD *___ffk_new_fp; \
      if (___EXT(___try_return_oneshot_fiber_cont)((ps), ___ffk_nk, &___ffk_ra, &___ffk_new_fp)) { \
        ___SET_FP(___ffk_new_fp) \
        ___SET_R1(___ffk_nval) \
        FIBER_ZERO_EXTRA_GVM_REGS() \
        ___JUMPEXTPRM(___NOTHING, ___ffk_ra) \
      } \
    } \
    if (___ffk_recycled) { \
      ___GC_WRITE_BARRIER((ps), (ctx_obj), &(ctx_f)[10], ___ffk_phead); \
      ___WORD_STORE_RELAXED(&(ctx_f)[10], ___ffk_phead); \
      (ctx_f)[11] = ___FIX(___ffk_plen); \
    } \
    ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[1], ___ffk_nk); \
    ___WORD_STORE_RELAXED(&(fk_body)[1], ___ffk_nk); \
    if (___EXPECT_FALSE(___ffk_satb) || ___MEM_ALLOCATED(___ffk_nval)) { \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[3], ___ffk_nval); \
    } \
    ___WORD_STORE_RELAXED(&(fk_body)[3], ___ffk_nval); \
    if (___EXPECT_FALSE(___ffk_satb)) { \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[4], ___FAL); \
    } \
    ___WORD_STORE_RELAXED(&(fk_body)[4], ___FAL); \
  } while (0)

/* Fused single-barrier freelist head swap for lock-free park-and-switch. */
#define FIBER_FK_SWAP_POOL_AND_TRY_ONESHOT_RETURN(ps, ctx_obj, ctx_f, fk_obj, fk_body, pool_nxt, rem_len) \
  do { \
    ___SCMOBJ ___ffk_nk = (fk_body)[1], ___ffk_nval = (fk_body)[3], ___ffk_phead = (pool_nxt); \
    ___WORD ___ffk_plen = (rem_len); \
    int ___ffk_satb = ((ps)->mem.satb_active_ != 0); \
    int ___ffk_recycled = (___ffk_plen < 64 && FIBER_FK_PTR_IN_NURSERY((ps), (fk_body))); \
    if (___EXPECT_FALSE(___ffk_satb)) { \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[1], ___FAL); \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[3], ___FAL); \
    } \
    ___WORD_STORE_RELAXED(&(fk_body)[1], ___FAL); ___WORD_STORE_RELAXED(&(fk_body)[3], ___FAL); \
    if (___ffk_recycled) { \
      if (___ffk_phead != ___FAL && !FIBER_FK_PTR_IN_NURSERY((ps), ___BODY_AS(___ffk_phead, ___tSTRUCTURE))) { \
        ___ffk_phead = ___FAL; ___ffk_plen = 0; \
      } \
      if (___EXPECT_FALSE(___ffk_satb)) ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[4], ___ffk_phead); \
      ___WORD_STORE_RELAXED(&(fk_body)[4], ___ffk_phead); \
      ___GC_WRITE_BARRIER((ps), (ctx_obj), &(ctx_f)[10], (fk_obj)); \
      ___WORD_STORE_RELAXED(&(ctx_f)[10], (fk_obj)); \
      (ctx_f)[11] = ___FIX(___ffk_plen + 1); \
    } else { \
      ___GC_WRITE_BARRIER((ps), (ctx_obj), &(ctx_f)[10], ___ffk_phead); \
      ___WORD_STORE_RELAXED(&(ctx_f)[10], ___ffk_phead); \
      (ctx_f)[11] = ___FIX(___ffk_plen); \
    } \
    { ___WORD ___ffk_ra; ___WORD *___ffk_new_fp; \
      if (___EXT(___try_return_oneshot_fiber_cont)((ps), ___ffk_nk, &___ffk_ra, &___ffk_new_fp)) { \
        ___SET_FP(___ffk_new_fp) ___SET_R1(___ffk_nval) FIBER_ZERO_EXTRA_GVM_REGS() ___JUMPEXTPRM(___NOTHING, ___ffk_ra) \
      } \
    } \
    if (___ffk_recycled) { \
      ___GC_WRITE_BARRIER((ps), (ctx_obj), &(ctx_f)[10], ___ffk_phead); \
      ___WORD_STORE_RELAXED(&(ctx_f)[10], ___ffk_phead); \
      (ctx_f)[11] = ___FIX(___ffk_plen); \
    } \
    ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[1], ___ffk_nk); \
    ___WORD_STORE_RELAXED(&(fk_body)[1], ___ffk_nk); \
    if (___EXPECT_FALSE(___ffk_satb) || ___MEM_ALLOCATED(___ffk_nval)) \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[3], ___ffk_nval); \
    ___WORD_STORE_RELAXED(&(fk_body)[3], ___ffk_nval); \
    if (___EXPECT_FALSE(___ffk_satb)) ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[4], ___FAL); \
    ___WORD_STORE_RELAXED(&(fk_body)[4], ___FAL); \
  } while (0)
")
 (begin))

(define %parker-finish-wait-ffi!
  (macro-if-c-compiled
   (c-lambda (unsigned-int64 unsigned-int32 unsigned-int32) void
     "fiber_os_parker_t *p = (fiber_os_parker_t *)(uintptr_t)___arg1;
      uint32_t seq = ___arg2;
      uint32_t timeout_us = ___arg3;
      if (p) {
        ___BEGIN_BLOCKING_FFI;
#ifdef __APPLE__
        (void)__ulock_wait(FIBER_UL_COMPARE_AND_WAIT | FIBER_ULF_NO_ERRNO, &p->seq, seq, timeout_us);
#elif defined(__linux__)
        struct timespec ts;
        ts.tv_sec = (time_t)(timeout_us / 1000000u);
        ts.tv_nsec = (long)(timeout_us % 1000000u) * 1000L;
        (void)syscall(SYS_futex, &p->seq, FUTEX_WAIT_PRIVATE, seq, &ts, NULL, 0);
#else
        sched_yield();
#endif
        ___END_BLOCKING_FFI;
        fiber_parker_finish_wait_post(p);
      }")
   (lambda (addr seq timeout-us) (thread-yield!))))

(define (%make-parker)
  (macro-if-c-compiled
   (let ((v (make-u64vector 1 0)))
     (##c-code
      "fiber_os_parker_t *___p = (fiber_os_parker_t *)calloc(1, sizeof(fiber_os_parker_t));
       if (___p) {
         for (int ___i = 0; ___i < FIBER_IO_MAX_SHARDS; ___i++) ___p->io_wake_fd_arr[___i] = -1;
       }
       (___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0] = (___U64)(uintptr_t)___p;
       ___RESULT = ___VOID;"
      v)
     v)
   #f))

(define (%destroy-parker! parker)
  (macro-if-c-compiled
   (if parker
       (##c-code
        "___U64 *___vp = ___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR));
         fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)___vp[0];
         ___vp[0] = 0;
         if (___p) free(___p);
         ___RESULT = ___VOID;"
        parker))
   #!void))

(define (%parker-wake-one! sched)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if parker
         (##c-code
          "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
           ___VOLATILE ___WORD *___sp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG2, ___tVECTOR));
           fiber_parker_wake_one_ptr(___p, ___sp);
           ___RESULT = ___VOID;"
          parker (%sched-searching sched))))
   #!void))

(define (%parker-wake-sleeper-only! sched)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if parker
         (##c-code
          "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
           fiber_parker_wake_sleeper_only(___p);
           ___RESULT = ___VOID;"
          parker)))
   #!void))

(define (%parker-wake-sleepers-n! sched n)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if (and parker (fx> n 0))
         (##c-code
          "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
           fiber_parker_wake_sleepers_n(___p, ___INT(___ARG2));
           ___RESULT = ___VOID;"
          parker n)))
   #!void))

(define (%parker-wake-sleepers-io! sched surplus uncovered)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if (and parker (or (fx> surplus 0) (fx> uncovered 0)))
         (##c-code
          "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
           fiber_parker_wake_sleepers_io(___p, ___INT(___ARG2), ___INT(___ARG3));
           ___RESULT = ___VOID;"
          parker surplus uncovered)))
   #!void))

(define (%parker-wake-n! sched n)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if (and parker (fx> n 0))
         (##c-code
          "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
           fiber_parker_wake_n_ptr(___p, ___INT(___ARG2));
           ___RESULT = ___VOID;"
          parker n)))
   #!void))

(define (%parker-wake-all! parker)
  (macro-if-c-compiled
   (if parker
       (##c-code
        "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
         fiber_parker_wake_all_ptr(___p);
         ___RESULT = ___VOID;"
        parker))
   #!void))

(define (%parker-evict-for-blocking! sched)
  (macro-if-c-compiled
   (let ((parker (%sched-parker sched)))
     (if parker
         (##c-code
          "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
           fiber_parker_evict_waiters_ptr(___p);
           ___RESULT = ___VOID;"
          parker)))
   #!void))

(define (%parker-begin-wait! parker)
  (macro-if-c-compiled
   (##c-code
    "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     uint32_t ___s = 0;
     if (___p) {
       ___s = __atomic_load_n(&___p->seq, __ATOMIC_ACQUIRE);
       __atomic_fetch_add(&___p->park_state, ((uint64_t)1u) << 32, __ATOMIC_SEQ_CST);
     }
     ___RESULT = ___FIX(___s);"
    parker)
   0))

(define (%parker-abort-wait! parker)
  (macro-if-c-compiled
   (##c-code
    "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     if (___p) fiber_parker_abort_wait_ptr(___p);
     ___RESULT = ___VOID;"
    parker)
   #!void))

(define (%parker-finish-wait! parker seq #!optional (timeout-us 2000))
  (macro-if-c-compiled
   (%parker-finish-wait-ffi! (u64vector-ref parker 0) seq timeout-us)
   (thread-yield!)))

;; Query physical performance-core count on heterogeneous Apple Silicon (e.g. 8 on 8P+4E),
;; falling back to VM processor count on homogeneous systems and non-C targets.
(define (fiber-performance-core-count)
  (let ((vm-procs (##current-vm-processor-count)))
    (macro-if-c-compiled
     (let ((pcores
            (##c-code
             "#ifdef __APPLE__
              int ___n = 0;
              size_t ___sz = sizeof(___n);
              if (sysctlbyname(\"hw.perflevel0.physicalcpu\", &___n, &___sz, NULL, 0) == 0 && ___n > 0) {
                ___RESULT = ___FIX(___n);
              } else {
                ___RESULT = ___FIX(0);
              }
#else
              ___RESULT = ___FIX(0);
#endif")))
       (if (fx> pcores 0)
           (if (fx< pcores vm-procs) pcores vm-procs)
           vm-procs))
     vm-procs)))

;; Request high-priority interactive QoS on carrier threads so heterogeneous OS
;; schedulers keep fiber workers resident on performance cores.
(define (%set-carrier-qos!)
  (macro-if-c-compiled
   (##c-code
    "#ifdef __APPLE__
     pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
#endif
     ___RESULT = ___VOID;")
   #!void))

(define (%os-sched-yield!)
  (macro-if-c-compiled
   (##c-code
    "#if defined(__APPLE__) || defined(__linux__) || defined(__unix__)
     sched_yield();
#endif
     ___RESULT = ___VOID;")
   (thread-yield!)))

;; 1-word fixnum atomic box
(define (%make-fxatom init)
  (##vector init))

;; 128-byte (16-word) cache-line-padded fixnum atomic box (eliminates L2 false sharing).
(define (%make-padded-fxatom init)
  (let ((v (##make-vector 16 0)))
    (##vector-set! v 0 init)
    v))

(define (%fxatom-load-rlx box)
  (macro-if-c-compiled
   (##c-code
    "___RESULT = ___CAST(___SCMOBJ,
       ___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)), 0));"
    box)
   (##vector-cas! box 0 #!unbound #!unbound)))

(define (%fxatom-load-acq box)
  (macro-if-c-compiled
   (##c-code
    "___RESULT = ___CAST(___SCMOBJ,
       ___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)), 1));"
    box)
   (##vector-cas! box 0 #!unbound #!unbound)))

(define (%fxatom-load-seq box)
  (macro-if-c-compiled
   (##c-code
    "___RESULT = ___CAST(___SCMOBJ,
       ___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)), 4));"
    box)
   (##vector-cas! box 0 #!unbound #!unbound)))

(define (%fxatom-set-rlx! box val)
  (macro-if-c-compiled
   (##c-code
    "___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)),
                          ___CAST(___WORD, ___ARG2), 0);
     ___RESULT = ___VOID;"
    box val)
   (let loop ((old (##vector-cas! box 0 #!unbound #!unbound)))
     (let ((prev (##vector-cas! box 0 val old)))
       (if (##eq? prev old) (##void) (loop prev))))))

(define (%fxatom-set-rel! box val)
  (macro-if-c-compiled
   (##c-code
    "___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)),
                          ___CAST(___WORD, ___ARG2), 2);
     ___RESULT = ___VOID;"
    box val)
   (let loop ((old (##vector-cas! box 0 #!unbound #!unbound)))
     (let ((prev (##vector-cas! box 0 val old)))
       (if (##eq? prev old) (##void) (loop prev))))))

(define (%fxatom-set-seq! box val)
  (macro-if-c-compiled
   (##c-code
    "___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)),
                          ___CAST(___WORD, ___ARG2), 4);
     ___RESULT = ___VOID;"
    box val)
   (let loop ((old (##vector-cas! box 0 #!unbound #!unbound)))
     (let ((prev (##vector-cas! box 0 val old)))
       (if (##eq? prev old) (##void) (loop prev))))))

(define (%fxatom-cas-rlx! box expected desired)
  (macro-if-c-compiled
   (##c-code
    "___RESULT = ___CAST(___SCMOBJ,
       ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)),
                          ___CAST(___WORD, ___ARG2),
                          ___CAST(___WORD, ___ARG3), 0));"
    box expected desired)
   (##vector-cas! box 0 desired expected)))

(define (%fxatom-cas-acq! box expected desired)
  (macro-if-c-compiled
   (##c-code
    "___RESULT = ___CAST(___SCMOBJ,
       ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)),
                          ___CAST(___WORD, ___ARG2),
                          ___CAST(___WORD, ___ARG3), 1));"
    box expected desired)
   (##vector-cas! box 0 desired expected)))

(define (%fxatom-cas-seq! box expected desired)
  (macro-if-c-compiled
   (##c-code
    "___RESULT = ___CAST(___SCMOBJ,
       ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)),
                          ___CAST(___WORD, ___ARG2),
                          ___CAST(___WORD, ___ARG3), 4));"
    box expected desired)
   (##vector-cas! box 0 desired expected)))

(define (%fxatom-add-acqrel! box delta)
  (macro-if-c-compiled
   (##c-code
    "___RESULT = ___CAST(___SCMOBJ,
       ___atomic_uword_fetch_add(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)),
                                 ___CAST(___WORD, ___ARG2), 3));"
    box delta)
   (##vector-inc! box 0 delta)))

(define (%fxatom-sub-acqrel! box delta)
  (macro-if-c-compiled
   (##c-code
    "___RESULT = ___CAST(___SCMOBJ,
       ___atomic_uword_fetch_sub(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)),
                                 ___CAST(___WORD, ___ARG2), 3));"
    box delta)
   (##vector-inc! box 0 (##fx- 0 delta))))

(define (%fxatom-sub-seq! box delta)
  (macro-if-c-compiled
   (##c-code
    "___RESULT = ___CAST(___SCMOBJ,
       ___atomic_uword_fetch_sub(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)),
                                 ___CAST(___WORD, ___ARG2), 4));"
    box delta)
   (##vector-inc! box 0 (##fx- 0 delta))))

;; Owner-only single-writer release increment (STLR on ARM64, zero LDADDAL RMW)
(define (%fxatom-inc-owner-rel! box)
  (%fxatom-set-rel! box (##fx+ (##vector-ref box 0) 1)))

;; Indexed fixnum-vector atomics for bounded MPMC ring sequence numbers
(define (%vec-fx-load-acq vec idx)
  (macro-if-c-compiled
   (##c-code
    "___RESULT = ___CAST(___SCMOBJ,
       ___atomic_word_load(
         ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)) + ___INT(___ARG2),
         1));"
    vec idx)
   (##vector-cas! vec idx #!unbound #!unbound)))

(define (%vec-fx-store-seq! vec idx val)
  (macro-if-c-compiled
   (##c-code
    "___atomic_word_store(
       ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)) + ___INT(___ARG2),
       ___CAST(___WORD, ___ARG3),
       4);
     ___RESULT = ___VOID;"
    vec idx val)
   (let loop ((old (##vector-cas! vec idx #!unbound #!unbound)))
     (let ((prev (##vector-cas! vec idx val old)))
       (if (##eq? prev old) (##void) (loop prev))))))

;; GC/SATB-safe atomic object-slot load/store/exchange/CAS
(define (%vec-slot-store-seq! vec idx val)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
     ___gc_atomic_slot_exchange(
       ___ps, ___ARG1, ___s, ___ARG3, 4,
       ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
     ___RESULT = ___VOID;"
    vec idx val)
   (##vector-set! vec idx val)))

(define (%vec-slot-xchg-seq! vec idx val)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
     ___RESULT = ___gc_atomic_slot_exchange(
       ___ps, ___ARG1, ___s, ___ARG3, 4,
       ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));"
    vec idx val)
   (let loop ((old (##vector-cas! vec idx #!unbound #!unbound)))
     (let ((prev (##vector-cas! vec idx val old)))
       (if (##eq? prev old) old (loop prev))))))

(define (%vec-slot-cas-seq! vec idx expected desired)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
     ___RESULT = ___gc_atomic_slot_cas(
       ___ps, ___ARG1, ___s, ___ARG3, ___ARG4, 4,
       ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));"
    vec idx expected desired)
   (##vector-cas! vec idx desired expected)))

(define (%dq-slot-load-acq vec idx)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
     ___RESULT = ___gc_atomic_slot_load(___s, 1);"
    vec idx)
   (##vector-cas! vec idx #!unbound #!unbound)))

(define (%dq-slot-store-rlx! vec idx val)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
     ___gc_atomic_slot_exchange(
       ___ps, ___ARG1, ___s, ___ARG3, 0,
       ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
     ___RESULT = ___VOID;"
    vec idx val)
   (##vector-set! vec idx val)))

;; GC/SATB-safe atomic object-box acquire load & release store (e.g. wait-free watch snapshot)
(define (%objbox-load-acq box)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___s = ___BODY_AS(___ARG1, ___tVECTOR);
     ___RESULT = ___gc_atomic_slot_load(___s, 1);"
    box)
   (##vector-cas! box 0 #!unbound #!unbound)))

(define (%objbox-store-rel! box val)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___s = ___BODY_AS(___ARG1, ___tVECTOR);
     ___gc_atomic_slot_exchange(
       ___ps, ___ARG1, ___s, ___ARG2, 2,
       ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
     ___RESULT = ___VOID;"
    box val)
   (let loop ((old (##vector-cas! box 0 #!unbound #!unbound)))
     (let ((prev (##vector-cas! box 0 val old)))
       (if (##eq? prev old) (##void) (loop prev))))))

(define (%seq-cst-fence!)
  (macro-if-c-compiled
   (##c-code "___atomic_fence_order(4); ___RESULT = ___VOID;")
   (atomic-fence (memory-order sequentially-consistent))))


;; Bounded CPU pause backoff for idle stealers to reduce cross-core coherence traffic.
(define (%idle-pause-c! spins)
  (macro-if-c-compiled
   (##c-code
    "___WORD ___s = ___INT(___ARG1);
     if (___s > 3) ___s = 3;
     int ___n = 4 << ___s;
     int ___i;
     for (___i = 0; ___i < ___n; ___i++) {
#if defined(__aarch64__)
       __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
       __asm__ __volatile__(\"pause\");
#endif
     }
     ___RESULT = ___VOID;"
    spins)
   #!void))

;;;----------------------------------------------------------------------------
;;; Inline C23 Non-Blocking Spinlock Helper (Bounded C Spin + Safepoint Yield)

(define (%spin-trylock-bounded! box)
  (macro-if-c-compiled
   (##c-code
    "___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR));
     int ___i;
     ___SCMOBJ ___ok = ___FAL;
     for (___i = 0; ___i < 64; ___i++) {
       if (___atomic_word_cas(___p, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) {
         ___ok = ___TRU;
         break;
       }
#if defined(__aarch64__)
       __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
       __asm__ __volatile__(\"pause\");
#endif
     }
     ___RESULT = ___ok;"
    box)
   (fx= (%fxatom-cas-acq! box 0 1) 0)))

(define (%spin-lock! box)
  (if (not (%spin-trylock-bounded! box))
      (let loop ()
        (thread-yield!)
        (if (not (%spin-trylock-bounded! box))
            (loop)))))

(define (%spin-unlock! box)
  (%fxatom-set-rel! box 0))

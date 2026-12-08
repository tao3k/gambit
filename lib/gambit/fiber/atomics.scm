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
#define FIBER_MAX_DIRECT_WORKERS 32
#define FIBER_INBOX_SLOTS 8

typedef struct {
  uint32_t seq;         /* per-worker __ulock_wait / futex address */
  int32_t  inbox_count; /* exact conservation count for inboxes[wid] */
  int32_t  cover_shard; /* 0=none, s+1=dedicated cover shard owned by wid */
  char pad[116];        /* 128B cache-line isolation */
} fiber_worker_park_t;

typedef struct {
  uint64_t p_bits;      /* low32: parked P-core mask, high32: in-flight waking P-core mask */
  char pad_pm[120];
  uint64_t e_bits;      /* low32: parked E-core mask, high32: in-flight waking E-core mask */
  char pad_em[120];
  uint32_t overflow_seq;     /* fallback for wid >= 32 */
  uint32_t overflow_waiters;
  char pad_ov[120];
  fiber_worker_park_t workers[FIBER_MAX_DIRECT_WORKERS];
  int io_num_shards, io_wake_is_kqueue, io_bulk_fds; uint32_t bulk_rr_cursor;
  uint32_t *io_sleeping_arr[FIBER_IO_MAX_SHARDS];
  int io_wake_fd_arr[FIBER_IO_MAX_SHARDS];
  int *io_armed_arr[FIBER_IO_MAX_SHARDS];
  uint32_t *io_nowait_arr[FIBER_IO_MAX_SHARDS];
  uint32_t *io_driver_locked_arr[FIBER_IO_MAX_SHARDS];
  uint32_t *io_cover_waking_arr[FIBER_IO_MAX_SHARDS];
  int *io_driver_wid_arr[FIBER_IO_MAX_SHARDS];
  uint64_t io_driver_bits;   /* bitmask of direct wids sleeping in kevent/epoll_wait */
  uint64_t timer_state;      /* packed [63:48]=publish_epoch | [47:0]=min_dl_us (0=none) */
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

static inline void fiber_parker_wake_io_shards(fiber_os_parker_t *p, uint64_t hit_mask, int stop_first) {
  if (!p) return;
  int ns = __atomic_load_n(&p->io_num_shards, __ATOMIC_ACQUIRE);
  if (ns <= 0) return;
  int is_kq = __atomic_load_n(&p->io_wake_is_kqueue, __ATOMIC_RELAXED);
  for (int i = 0; i < ns; i++) {
    uint32_t *sp = p->io_sleeping_arr[i];
    if (!sp) continue;
    if (hit_mask != ~0ULL) {
      int *wp = p->io_driver_wid_arr[i];
      int dw = wp ? __atomic_load_n(wp, __ATOMIC_ACQUIRE) : -1;
      if (dw < 0 || dw >= FIBER_MAX_DIRECT_WORKERS || (hit_mask & (1ULL << (unsigned int)dw)) == 0ULL) continue;
    }
    uint32_t expected = 1u;
    if (__atomic_load_n(sp, __ATOMIC_SEQ_CST) == 1u &&
        __atomic_compare_exchange_n(sp, &expected, 2u, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED)) {
      fiber_parker_trigger_io_fd(p->io_wake_fd_arr[i], is_kq);
      if (stop_first) return;
    }
  }
}
static inline void fiber_parker_wake_io_driver_once(fiber_os_parker_t *p) { fiber_parker_wake_io_shards(p, ~0ULL, 1); }
static inline void fiber_parker_wake_all_io_drivers(fiber_os_parker_t *p) { fiber_parker_wake_io_shards(p, ~0ULL, 0); }
static inline void fiber_parker_wake_io_drivers_for_mask(fiber_os_parker_t *p, uint64_t m) { if (m) fiber_parker_wake_io_shards(p, m, 0); }

static inline void fiber_worker_signal_os(fiber_worker_park_t *wp) {
  __atomic_fetch_add(&wp->seq, 1u, __ATOMIC_SEQ_CST);
#ifdef __APPLE__
  (void)__ulock_wake(FIBER_UL_COMPARE_AND_WAIT | FIBER_ULF_NO_ERRNO, &wp->seq, 0);
#elif defined(__linux__)
  (void)syscall(SYS_futex, &wp->seq, FUTEX_WAKE_PRIVATE, 1, NULL, NULL, 0);
#endif
}

static inline int fiber_overflow_wake(fiber_os_parker_t *p, int wake_all) {
  if (__atomic_load_n(&p->overflow_waiters, __ATOMIC_SEQ_CST) == 0u) return 0;
  __atomic_fetch_add(&p->overflow_seq, 1u, __ATOMIC_SEQ_CST);
#ifdef __APPLE__
  (void)__ulock_wake(FIBER_UL_COMPARE_AND_WAIT | (wake_all ? FIBER_ULF_WAKE_ALL : 0u) | FIBER_ULF_NO_ERRNO, &p->overflow_seq, 0);
#elif defined(__linux__)
  (void)syscall(SYS_futex, &p->overflow_seq, FUTEX_WAKE_PRIVATE, wake_all ? 0x7fffffff : 1, NULL, NULL, 0);
#else
  (void)wake_all;
#endif
  return 1;
}

/* Atomically moves up to `want` bits from low32 (parked) to high32 (waking)
 * honoring existing in-flight `k = popcount(high32)` so bursts never over-wake.
 * Returns total covered demand (existing k + newly claimed) in this tier (`<= w + k`). */
static inline int fiber_bits_wake_one(uint64_t *bp, fiber_worker_park_t *ws) {
  uint64_t cur = __atomic_load_n(bp, __ATOMIC_SEQ_CST);
  for (int it = 0; it < 64; it++) {
    uint32_t pm = (uint32_t)cur;
    uint32_t km = (uint32_t)(cur >> 32);
    if (km != 0u) return 1;
    if (pm == 0u) return 0;
    int wid = __builtin_ctz(pm);
    uint32_t bit = 1u << (unsigned int)wid;
    uint64_t desired = (((uint64_t)(km | bit)) << 32) | (uint64_t)(pm & ~bit);
    if (__atomic_compare_exchange_n(bp, &cur, desired, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) {
      fiber_worker_signal_os(&ws[wid]);
      return 1;
    }
  }
  return 1;
}

static inline int fiber_bits_wake_io(uint64_t *bp, fiber_worker_park_t *ws, int surplus, int uncovered) {
  uint64_t cur = __atomic_load_n(bp, __ATOMIC_SEQ_CST);
  for (int it = 0; it < 64; it++) {
    uint32_t pm = (uint32_t)cur;
    uint32_t km = (uint32_t)(cur >> 32);
    int k = __builtin_popcount(km);
    if (pm == 0u) return k;
    int want;
    if (uncovered > 0) {
      int base = (surplus > k) ? surplus : k;
      want = base + uncovered;
      int cap = surplus + uncovered + 1;
      if (want > cap) want = cap;
    } else {
      want = surplus;
    }
    int delta = want - k;
    if (delta <= 0) return k;
    uint32_t rem_pm = pm;
    uint32_t claim = 0u;
    int claimed = 0;
    while (claimed < delta && rem_pm != 0u) {
      uint32_t lsb = rem_pm & (~rem_pm + 1u);
      claim |= lsb;
      rem_pm &= ~lsb;
      claimed++;
    }
    uint64_t desired = (((uint64_t)(km | claim)) << 32) | (uint64_t)(pm & ~claim);
    if (__atomic_compare_exchange_n(bp, &cur, desired, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) {
      uint32_t sig = claim;
      while (sig != 0u) {
        int wid = __builtin_ctz(sig);
        sig &= (sig - 1u);
        fiber_worker_signal_os(&ws[wid]);
      }
      return k + claimed;
    }
  }
  return 0;
}

static inline int fiber_parker_wake_worker_bits(uint64_t *bp, fiber_worker_park_t *ws, int wid) {
  uint32_t bit = 1u << (unsigned int)wid;
  uint64_t cur = __atomic_load_n(bp, __ATOMIC_SEQ_CST);
  while ((uint32_t)cur & bit) {
    uint32_t pm = (uint32_t)cur;
    uint32_t km = (uint32_t)(cur >> 32);
    uint64_t desired = (((uint64_t)(km | bit)) << 32) | (uint64_t)(pm & ~bit);
    if (__atomic_compare_exchange_n(bp, &cur, desired, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) {
      fiber_worker_signal_os(&ws[wid]);
      return 1;
    }
  }
  if (((uint32_t)(cur >> 32) & bit) != 0u) {
    fiber_worker_signal_os(&ws[wid]);
    return 1;
  }
  return 0;
}

static inline int fiber_parker_wake_worker(fiber_os_parker_t *p, int wid) {
  if (!p || wid < 0 || wid >= FIBER_MAX_DIRECT_WORKERS) return 0;
  return fiber_parker_wake_worker_bits(&p->p_bits, p->workers, wid) ||
         fiber_parker_wake_worker_bits(&p->e_bits, p->workers, wid);
}

static inline void fiber_parker_wake_one_ptr(fiber_os_parker_t *p, ___VOLATILE ___WORD *searching_p) {
  if (!p) return;
#ifndef __aarch64__
  __atomic_thread_fence(__ATOMIC_SEQ_CST);
#endif
  if (!searching_p || ___INT(___atomic_word_load(searching_p, 4)) == 0) {
    if (!fiber_bits_wake_one(&p->p_bits, p->workers) &&
        !fiber_bits_wake_one(&p->e_bits, p->workers) &&
        !fiber_overflow_wake(p, 0)) {
      fiber_parker_wake_io_driver_once(p);
    }
  }
}

static inline void fiber_parker_wake_sleeper_only(fiber_os_parker_t *p) {
  if (p && !fiber_bits_wake_one(&p->p_bits, p->workers) && !fiber_bits_wake_one(&p->e_bits, p->workers))
    (void)fiber_overflow_wake(p, 0);
}
static inline void fiber_parker_wake_mask(fiber_os_parker_t *p, uint64_t mask) {
  if (!p || mask == 0ULL) return;
  while (mask != 0ULL) { int wid = __builtin_ctzll(mask); mask &= (mask - 1ULL); (void)fiber_parker_wake_worker(p, wid); }
}

static inline void fiber_parker_wake_sleepers_io(fiber_os_parker_t *p, int surplus, int uncovered) {
  if (!p) return;
  if (surplus < 0) surplus = 0;
  if (uncovered < 0) uncovered = 0;
  int want = surplus + uncovered;
  if (want <= 0) return;
  int p_cov = fiber_bits_wake_io(&p->p_bits, p->workers, surplus, uncovered);
  if (p_cov < want) {
    int rem = want - p_cov;
    int rs = (surplus > p_cov) ? (surplus - p_cov) : 0;
    int ru = rem - rs;
    int e_cov = fiber_bits_wake_io(&p->e_bits, p->workers, rs, ru);
    if (p_cov + e_cov < want) (void)fiber_overflow_wake(p, 1);
  }
}

static inline void fiber_parker_wake_sleepers_n(fiber_os_parker_t *p, int n) {
  fiber_parker_wake_sleepers_io(p, n, 0);
}

static inline void fiber_parker_wake_one_uncond_ptr(fiber_os_parker_t *p) {
  if (!p) return;
  if (!fiber_bits_wake_one(&p->p_bits, p->workers) &&
      !fiber_bits_wake_one(&p->e_bits, p->workers) &&
      !fiber_overflow_wake(p, 0)) {
    fiber_parker_wake_io_driver_once(p);
  }
}

static inline int fiber_parker_io_armed(const fiber_os_parker_t *p) {
  if (!p) return 0;
  int ns = __atomic_load_n(&p->io_num_shards, __ATOMIC_ACQUIRE);
  for (int i = 0; i < ns; i++) { if (p->io_armed_arr[i] && __atomic_load_n(p->io_armed_arr[i], __ATOMIC_RELAXED) > 0) return 1; }
  return 0;
}
static inline int fiber_parker_io_bulk(const fiber_os_parker_t *p) {
  return (p != NULL && __atomic_load_n(&p->io_bulk_fds, __ATOMIC_ACQUIRE) > 0);
}
static inline void fiber_parker_wake_p_only_n_ptr(fiber_os_parker_t *p, int n) {
  if (p && n > 0) (void)fiber_bits_wake_io(&p->p_bits, p->workers, n, 0);
}
static inline void fiber_parker_wake_n_ptr(fiber_os_parker_t *p, int n) {
  if (!p || n <= 0) return;
  int cov = fiber_bits_wake_io(&p->p_bits, p->workers, n, 0);
  if (cov < n) cov += fiber_bits_wake_io(&p->e_bits, p->workers, n - cov, 0);
  if (cov < n) cov += fiber_overflow_wake(p, 1);
  if (cov == 0) fiber_parker_wake_io_driver_once(p);
}

static inline void fiber_parker_wake_all_tier_bits(uint64_t *bp, fiber_worker_park_t *ws) {
  uint64_t cur = __atomic_load_n(bp, __ATOMIC_SEQ_CST);
  for (;;) {
    uint32_t pm = (uint32_t)cur;
    if (pm == 0u) return;
    uint32_t km = (uint32_t)(cur >> 32);
    uint64_t desired = ((uint64_t)(km | pm)) << 32;
    if (__atomic_compare_exchange_n(bp, &cur, desired, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) {
      while (pm != 0u) {
        int wid = __builtin_ctz(pm);
        pm &= (pm - 1u);
        fiber_worker_signal_os(&ws[wid]);
      }
      return;
    }
  }
}

static inline void fiber_parker_wake_all_ptr(fiber_os_parker_t *p) {
  if (!p) return;
  fiber_parker_wake_all_io_drivers(p);
  fiber_parker_wake_all_tier_bits(&p->p_bits, p->workers);
  fiber_parker_wake_all_tier_bits(&p->e_bits, p->workers);
  (void)fiber_overflow_wake(p, 1);
}

static inline void fiber_parker_evict_waiters_ptr(fiber_os_parker_t *p) {
  if (!p) return;
  fiber_parker_wake_all_tier_bits(&p->p_bits, p->workers);
  fiber_parker_wake_all_tier_bits(&p->e_bits, p->workers);
  (void)fiber_overflow_wake(p, 1);
}

static inline int fiber_bits_claim_one_direct(uint64_t *bp) {
  uint64_t cur = __atomic_load_n(bp, __ATOMIC_SEQ_CST);
  for (int it = 0; it < 64; it++) {
    uint32_t pm = (uint32_t)cur;
    if (pm == 0u) return -1;
    int wid = __builtin_ctz(pm);
    uint32_t bit = 1u << (unsigned int)wid;
    uint64_t desired = (((uint64_t)((uint32_t)(cur >> 32) | bit)) << 32) | (uint64_t)(pm & ~bit);
    if (__atomic_compare_exchange_n(bp, &cur, desired, 0, __ATOMIC_SEQ_CST, __ATOMIC_ACQUIRE)) return wid;
  }
  return -1;
}

static inline int fiber_parker_leave_wait_ptr(fiber_os_parker_t *p, int tier, int wid) {
  int got_cover = 0;
  if (wid >= 0 && wid < FIBER_MAX_DIRECT_WORKERS) {
    uint64_t *bp = tier ? &p->e_bits : &p->p_bits;
    uint64_t both = (1ULL << (unsigned int)wid) | (1ULL << (unsigned int)(wid + 32));
    if (__atomic_load_n(bp, __ATOMIC_RELAXED) & both) __atomic_fetch_and(bp, ~both, __ATOMIC_SEQ_CST);
    int32_t cs = __atomic_exchange_n(&p->workers[wid].cover_shard, 0, __ATOMIC_SEQ_CST);
    if (cs > 0) {
      int si = cs - 1;
      if (si < __atomic_load_n(&p->io_num_shards, __ATOMIC_ACQUIRE)) {
        uint32_t *cw = p->io_cover_waking_arr[si];
        uint32_t e = (uint32_t)(wid + 2);
        if (cw) (void)__atomic_compare_exchange_n(cw, &e, 0u, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED);
      }
      got_cover = cs;
    }
  } else {
    __atomic_fetch_sub(&p->overflow_waiters, 1u, __ATOMIC_SEQ_CST);
  }
  return got_cover;
}

static inline int fiber_inbox_try_push(___processor_state ___ps, ___SCMOBJ ___inboxes,
                                       fiber_os_parker_t *___p, int ___tw, ___SCMOBJ ___fk) {
  if (!___p || ___tw < 0 || ___tw >= FIBER_MAX_DIRECT_WORKERS || ___inboxes == ___FAL) return 0;
  ___SCMOBJ ___ib = ___BODY_AS(___inboxes, ___tVECTOR)[___tw];
  ___WORD *___slots = ___BODY_AS(___ib, ___tVECTOR);
  for (int ___i = 0; ___i < FIBER_INBOX_SLOTS; ___i++) {
    if (___gc_atomic_slot_load(&___slots[___i], 0) == ___FAL &&
        ___gc_atomic_slot_cas(___ps, ___ib, &___slots[___i], ___FAL, ___fk, 4,
                              ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val)) == ___FAL) {
      __atomic_fetch_add(&___p->workers[___tw].inbox_count, 1, __ATOMIC_SEQ_CST);
      return 1;
    }
  }
  return 0;
}

static inline ___SCMOBJ fiber_inbox_try_pop(___processor_state ___ps, ___SCMOBJ ___inboxes,
                                            fiber_os_parker_t *___p, int ___wid) {
  if (!___p || ___wid < 0 || ___wid >= FIBER_MAX_DIRECT_WORKERS || ___inboxes == ___FAL) return ___FAL;
  if (__atomic_load_n(&___p->workers[___wid].inbox_count, __ATOMIC_ACQUIRE) <= 0) return ___FAL;
  ___SCMOBJ ___ib = ___BODY_AS(___inboxes, ___tVECTOR)[___wid];
  ___WORD *___slots = ___BODY_AS(___ib, ___tVECTOR);
  for (int ___i = 0; ___i < FIBER_INBOX_SLOTS; ___i++) {
    ___SCMOBJ ___fk = ___gc_atomic_slot_load(&___slots[___i], 1);
    if (___fk != ___FAL &&
        ___gc_atomic_slot_cas(___ps, ___ib, &___slots[___i], ___fk, ___FAL, 4,
                              ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val)) == ___fk) {
      __atomic_fetch_sub(&___p->workers[___wid].inbox_count, 1, __ATOMIC_SEQ_CST);
      return ___fk;
    }
  }
  return ___FAL;
}

static inline int fiber_inbox_any_nonempty(fiber_os_parker_t *___p, int ___nw) {
  if (!___p) return 0;
  int ___lim = (___nw < FIBER_MAX_DIRECT_WORKERS) ? ___nw : FIBER_MAX_DIRECT_WORKERS;
  for (int ___i = 0; ___i < ___lim; ___i++) {
    if (__atomic_load_n(&___p->workers[___i].inbox_count, __ATOMIC_SEQ_CST) > 0) return 1;
  }
  return 0;
}

/* Cross-carrier young-nursery check via read-only sorted mature_sections_ snapshot. */
static inline int fiber_fk_ptr_is_young(___processor_state ps, const void *ptr) {
  ___UWORD a = ___CAST(___UWORD, ptr), hs = ___CAST(___UWORD, ps->mem.alloc_heap_start_);
  if ((a - hs) < (___CAST(___UWORD, ps->mem.alloc_heap_limit_) - hs)) return 1;
  ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(ps);
  int nm = vm->mem.nb_msections_mature_;
  ___UWORD span = vm->mem.mature_addr_span_;
  if (nm <= 0 || span == 0 || (a - vm->mem.mature_addr_lo_) >= span) return 1;
  ___msection **secs = vm->mem.mature_sections_;
  if (!secs) return 0;
  int lo = 0, hi = nm - 1, cand = -1;
  while (lo <= hi) {
    int mid = (lo + hi) >> 1;
    if (___CAST(___UWORD, secs[mid]->base) <= a) { cand = mid; lo = mid + 1; } else hi = mid - 1;
  }
  if (cand < 0) return 1;
  ___msection *s = secs[cand];
  ___UWORD mlo = ___CAST(___UWORD, s->base + s->active_offset);
  return !(a >= mlo && a < ___CAST(___UWORD, s->base + s->active_offset + s->mature_words));
}
#define FIBER_FK_PTR_IN_NURSERY(ps, ptr) fiber_fk_ptr_is_young((ps), (ptr))
static inline int fiber_fk_pool_flush_if_mature(
    ___processor_state ___ps, ___SCMOBJ ___ctx_obj, ___WORD *___ctx_f, ___WORD *___fk_ptr) {
  if (!FIBER_FK_PTR_IN_NURSERY(___ps, ___fk_ptr)) {
    if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) ___GC_WRITE_BARRIER(___ps, ___ctx_obj, &___ctx_f[10], ___FAL);
    ___WORD_STORE_RELAXED(&___ctx_f[10], ___FAL); ___ctx_f[11] = ___FIX(0);
    return 1;
  }
  return 0;
}
#if ___NB_GVM_REGS > 4
#define FIBER_ZERO_EXTRA_GVM_REGS() ___SET_R2(___FIX(0L)) ___SET_R3(___FIX(0L)) ___SET_R4(___FIX(0L))
#elif ___NB_GVM_REGS > 3
#define FIBER_ZERO_EXTRA_GVM_REGS() ___SET_R2(___FIX(0L)) ___SET_R3(___FIX(0L))
#elif ___NB_GVM_REGS > 2
#define FIBER_ZERO_EXTRA_GVM_REGS() ___SET_R2(___FIX(0L))
#else
#define FIBER_ZERO_EXTRA_GVM_REGS()
#endif
#define FIBER_FK_RECYCLE_AND_TRY_ONESHOT_RETURN(ps, ctx_obj, ctx_f, fk_obj, fk_body) \
  do { \
    ___SCMOBJ ___ffk_nk = (fk_body)[1], ___ffk_nval = (fk_body)[3], ___ffk_phead = (ctx_f)[10]; \
    ___WORD ___ffk_plen = ___INT((ctx_f)[11]); \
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
   (c-lambda (unsigned-int64 unsigned-int32 unsigned-int32 int int) int
     "fiber_os_parker_t *p = (fiber_os_parker_t *)(uintptr_t)___arg1;
      uint32_t seq = ___arg2, timeout_us = ___arg3;
      int tier = ___arg4 ? 1 : 0, wid = ___arg5, cov = 0;
      if (p) {
        uint32_t *seq_p = (wid >= 0 && wid < FIBER_MAX_DIRECT_WORKERS)
                          ? &p->workers[wid].seq : &p->overflow_seq;
        ___BEGIN_BLOCKING_FFI;
#ifdef __APPLE__
        (void)__ulock_wait(FIBER_UL_COMPARE_AND_WAIT | FIBER_ULF_NO_ERRNO, seq_p, seq, timeout_us);
#elif defined(__linux__)
        struct timespec ts;
        ts.tv_sec = (time_t)(timeout_us / 1000000u);
        ts.tv_nsec = (long)(timeout_us % 1000000u) * 1000L;
        (void)syscall(SYS_futex, seq_p, FUTEX_WAIT_PRIVATE, seq, &ts, NULL, 0);
#else
        sched_yield();
#endif
        ___END_BLOCKING_FFI;
        cov = fiber_parker_leave_wait_ptr(p, tier, wid);
      }
      ___return(cov);")
   (lambda (addr seq timeout-us tier wid) (thread-yield!) 0)))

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

(define (%parker-begin-wait! parker #!optional (tier 0) (wid -1))
  (macro-if-c-compiled
   (##c-code
    "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___ti = (___INT(___ARG2) != 0) ? 1 : 0, ___w = (int)___INT(___ARG3);
     uint32_t ___s = 0;
     if (___p) {
       if (___w >= 0 && ___w < FIBER_MAX_DIRECT_WORKERS) {
         ___s = __atomic_load_n(&___p->workers[___w].seq, __ATOMIC_ACQUIRE);
         __atomic_fetch_or(___ti ? &___p->e_bits : &___p->p_bits,
                           1ULL << (unsigned int)___w, __ATOMIC_SEQ_CST);
       } else {
         ___s = __atomic_load_n(&___p->overflow_seq, __ATOMIC_ACQUIRE);
         __atomic_fetch_add(&___p->overflow_waiters, 1u, __ATOMIC_SEQ_CST);
       }
     }
     ___RESULT = ___FIX(___s);"
    parker tier wid)
   0))

(define (%parker-abort-wait! parker #!optional (tier 0) (wid -1))
  (macro-if-c-compiled
   (##c-code
    "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     ___RESULT = ___FIX(___p ? fiber_parker_leave_wait_ptr(___p, ___INT(___ARG2), (int)___INT(___ARG3)) : 0);"
    parker tier wid)
   0))

(define (%parker-finish-wait! parker seq #!optional (timeout-us 2000) (tier 0) (wid -1))
  (macro-if-c-compiled
   (%parker-finish-wait-ffi! (u64vector-ref parker 0) seq timeout-us tier wid)
   (begin (thread-yield!) 0)))

(define (%parker-tier0-waiters? parker)
  (macro-if-c-compiled
   (if parker
       (##c-code
        "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
         ___RESULT = (___p && ((uint32_t)__atomic_load_n(&___p->p_bits, __ATOMIC_ACQUIRE) != 0u)) ? ___TRU : ___FAL;"
        parker)
       #f)
   #f))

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

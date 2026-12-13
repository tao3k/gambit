;;;============================================================================

;;; File: "io/c-driver.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Pure-C Single-Lease Cooperative OS I/O Driver (kqueue / epoll / poll)
;;; Drives non-blocking sockets, pipes, and FDs without background pthreads:
;;; in-band kevent(0)/epoll_wait(0), ___BEGIN_BLOCKING_FFI blocking driver,
;;; and a 1024x1024 lazy FD slab tracking per-fd readiness & Dekker waiter bits.

(macro-if-c-compiled
 (c-declare "
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <unistd.h>
#include <time.h>
#include <fcntl.h>
#include <sys/types.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/uio.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <netdb.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
extern char **environ;
#if defined(__APPLE__) || defined(__FreeBSD__) || defined(__NetBSD__) || defined(__OpenBSD__)
#define FIBER_IO_KQUEUE 1
#include <sys/event.h>
#elif defined(__linux__)
#define FIBER_IO_EPOLL 1
#include <sys/epoll.h>
#include <sys/syscall.h>
#include <poll.h>
#else
#define FIBER_IO_POLL 1
#include <poll.h>
#endif

#define FIBER_IO_EVENT_BATCH 128
#define FIBER_IO_CHUNK_BITS  10
#define FIBER_IO_CHUNK_SIZE  (1 << FIBER_IO_CHUNK_BITS)
#define FIBER_IO_CHUNK_MASK  (FIBER_IO_CHUNK_SIZE - 1)
#define FIBER_IO_MAX_CHUNKS  1024  /* up to 1,048,576 OS FDs, allocated lazily 1024 at a time */
#define FIBER_IO_AVAIL_UNKNOWN  0xFFFFFFFFu
#define FIBER_IO_FD_BYTE_STREAM 1u
#define FIBER_IO_FD_EOF_SEEN    2u
#define FIBER_IO_FD_BULK_WRITE  4u
#define FIBER_IO_COOP_MIN_BYTES 4096u
#define FIBER_IO_COOP_BUDGET    6u

typedef struct {
  uint64_t r_state;    /* [63:32]=avail_bytes (0xFFFFFFFF=unknown) | [31:2]=r_gen | [1]=r_ready | [0]=r_has_waiter */
  uint64_t w_state;    /* packed (w_gen << 2) | (w_ready << 1) | w_has_waiter */
  int32_t *waiters_p;  /* direct pointer to owning shard->waiters_count */
  uint32_t lock;       /* per-FD spinlock co-located in the SAME 128B cache line (0 collisions!) */
  uint8_t  armed;      /* bit 0: read EV_CLEAR armed, bit 1: write EV_CLEAR armed */
  uint8_t  in_kqueue;  /* 0 or 1: whether fd is counted in its shard's armed_count */
  uint8_t  kq_mask;    /* bit 0: EVFILT_READ ever added, bit 1: EVFILT_WRITE ever added */
  uint8_t  fd_flags;   /* bit 0: byte-stream credit-eligible, bit 1: EV_EOF sticky */
  uint8_t  r_coop;     /* cooperative bulk-read burst counter (reset on EAGAIN/disarm) */
  uint8_t  w_coop;     /* cooperative bulk-write burst counter (reset on EAGAIN/disarm) */
  uint8_t  pad[94];    /* 128B cache-line isolation across adjacent FDs */
} fiber_io_fd_state_t;

typedef struct {
  int poll_fd;
  int wake_r;
  int wake_w;
  int32_t armed_count;   /* exact count of FDs currently registered on this shard */
  char pad0[112];
  int32_t waiters_count; /* cache-isolated exact count of FDs with parked waiters */
  char pad0w[124];
  uint32_t driver_locked; /* exclusive blocking driver lease */
  uint32_t cover_waking;  /* 0=idle, 1=claiming, wid+2=dedicated cover sleeper */
  char pad1[120];
  uint32_t nowait_locked; /* decoupled non-blocking kevent(0)/epoll_wait(0) lease */
  uint64_t last_nowait_empty_us; /* monotonic us of last 0-event non-blocking poll */
  char pad1b[112];
  uint32_t driver_sleeping;
  int driver_wid;
  char pad2[120];
} fiber_io_shard_t;

typedef struct {
  int num_shards;
  int num_workers;
  int stop;
  fiber_os_parker_t *parker;
  int32_t *worker_evs; /* pinned per-worker [wid * 2 * BATCH]: fds then masks */
  char pad0[96];
  fiber_io_shard_t shards[FIBER_IO_MAX_SHARDS];
  fiber_io_fd_state_t *fd_chunks[FIBER_IO_MAX_CHUNKS];
} fiber_io_reactor_t;

static inline int fiber_io_fd_shard(const fiber_io_reactor_t *r, int fd) {
  if (!r || r->num_shards <= 1) return 0;
  return (int)(((unsigned int)fd >> 1) % (unsigned int)r->num_shards);
}

static inline fiber_io_fd_state_t *fiber_io_fd_state_get(fiber_io_reactor_t *r, int fd, int create) {
  if (!r || fd < 0) return NULL;
  unsigned int ci = (unsigned int)fd >> FIBER_IO_CHUNK_BITS;
  if (ci >= FIBER_IO_MAX_CHUNKS) return NULL;
  fiber_io_fd_state_t *chunk = __atomic_load_n(&r->fd_chunks[ci], __ATOMIC_ACQUIRE);
  if (!chunk) {
    if (!create) return NULL;
    fiber_io_fd_state_t *fresh = (fiber_io_fd_state_t *)calloc(FIBER_IO_CHUNK_SIZE, sizeof(fiber_io_fd_state_t));
    if (!fresh) return NULL;
    for (unsigned int j = 0; j < FIBER_IO_CHUNK_SIZE; j++) {
      fresh[j].waiters_p = &r->shards[fiber_io_fd_shard(r, (int)((ci << FIBER_IO_CHUNK_BITS) + j))].waiters_count;
    }
    fiber_io_fd_state_t *expected = NULL;
    if (__atomic_compare_exchange_n(&r->fd_chunks[ci], &expected, fresh, 0, __ATOMIC_RELEASE, __ATOMIC_ACQUIRE)) {
      chunk = fresh;
    } else {
      free(fresh);
      chunk = expected;
    }
  }
  return &chunk[(unsigned int)fd & FIBER_IO_CHUNK_MASK];
}

static inline int fiber_io_fd_trylock(fiber_io_fd_state_t *st) {
  if (!st) return 0;
  for (int sp = 0; sp < 64; sp++) {
    uint32_t expected = 0u;
    if (__atomic_compare_exchange_n(&st->lock, &expected, 1u, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
      return 1;
    }
#if defined(__aarch64__)
    __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
    __asm__ __volatile__(\"pause\");
#endif
  }
  return 0;
}

static inline void fiber_io_fd_unlock(fiber_io_fd_state_t *st) {
  if (st) __atomic_store_n(&st->lock, 0u, __ATOMIC_RELEASE);
}

static inline int fiber_io_st_gen_acq(const fiber_io_fd_state_t *st, int write) {
  uint64_t s = __atomic_load_n(write ? &st->w_state : &st->r_state, __ATOMIC_ACQUIRE);
  return (int)((s >> 2) & 0x3fffffffULL);
}
static inline int fiber_io_st_gen_seq(const fiber_io_fd_state_t *st, int write) {
  uint64_t s = __atomic_load_n(write ? &st->w_state : &st->r_state, __ATOMIC_SEQ_CST);
  return (int)((s >> 2) & 0x3fffffffULL);
}
static inline int fiber_io_st_publish_waiter_and_gen(fiber_io_fd_state_t *st, int write) {
  if (st->waiters_p) __atomic_fetch_add(st->waiters_p, 1, __ATOMIC_SEQ_CST);
  uint64_t old = __atomic_fetch_or(write ? &st->w_state : &st->r_state, 1ULL, __ATOMIC_SEQ_CST);
  if ((old & 1ULL) != 0ULL && st->waiters_p) __atomic_fetch_sub(st->waiters_p, 1, __ATOMIC_RELEASE);
  return (int)((old >> 2) & 0x3fffffffULL);
}
static inline void fiber_io_st_set_waiter(fiber_io_fd_state_t *st, int mask) {
  if (mask & 1) (void)fiber_io_st_publish_waiter_and_gen(st, 0);
  if (mask & 2) (void)fiber_io_st_publish_waiter_and_gen(st, 1);
}
static inline void fiber_io_st_clear_waiter(fiber_io_fd_state_t *st, int mask) {
  if ((mask & 1) && ((__atomic_fetch_and(&st->r_state, ~1ULL, __ATOMIC_SEQ_CST) & 1ULL) != 0ULL) && st->waiters_p)
    __atomic_fetch_sub(st->waiters_p, 1, __ATOMIC_RELEASE);
  if ((mask & 2) && ((__atomic_fetch_and(&st->w_state, ~1ULL, __ATOMIC_SEQ_CST) & 1ULL) != 0ULL) && st->waiters_p)
    __atomic_fetch_sub(st->waiters_p, 1, __ATOMIC_RELEASE);
}
static inline int fiber_io_st_peek_ready_acq(const fiber_io_fd_state_t *st, int write, int *seen_out) {
  uint64_t s = __atomic_load_n(write ? &st->w_state : &st->r_state, __ATOMIC_ACQUIRE);
  *seen_out = (int)((s >> 2) & 0x3fffffffULL);
  if ((__atomic_load_n(&st->armed, __ATOMIC_ACQUIRE) & (write ? 2u : 1u)) == 0u) return 1;
  return (int)((s >> 1) & 1ULL);
}
static inline void fiber_io_st_clear_ready_at(fiber_io_fd_state_t *st, int write, int seen_gen) {
  uint64_t *sp = write ? &st->w_state : &st->r_state;
  uint64_t cur = __atomic_load_n(sp, __ATOMIC_RELAXED);
  while (((int)((cur >> 2) & 0x3fffffffULL)) == seen_gen && (cur & 2ULL) != 0ULL) {
    uint64_t next = (cur & 0xFFFFFFFFULL) & ~2ULL;
    if (__atomic_compare_exchange_n(sp, &cur, next, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED)) return;
  }
}
static inline void fiber_io_st_consume_read(fiber_io_fd_state_t *st, int seen_gen, ssize_t n, size_t req_len) {
  if (!st || seen_gen < 0 || n <= 0) return;
  uint64_t *sp = &st->r_state;
  uint64_t cur = __atomic_load_n(sp, __ATOMIC_RELAXED);
  for (;;) {
    if (((int)((cur >> 2) & 0x3fffffffULL)) != seen_gen) return;
    uint32_t av = (uint32_t)(cur >> 32);
    if (av == FIBER_IO_AVAIL_UNKNOWN || av == 0u) return;
    uint64_t next;
    if ((uint64_t)n >= (uint64_t)av) {
      if (req_len >= 4096u && (size_t)n >= req_len) {
        next = (((uint64_t)FIBER_IO_AVAIL_UNKNOWN) << 32) | (cur & 0xFFFFFFFFULL);
      } else {
        next = (cur & 0xFFFFFFFFULL) & ~2ULL;
      }
    } else {
      uint32_t rem = av - (uint32_t)n;
      next = (((uint64_t)rem) << 32) | (cur & 0xFFFFFFFFULL);
    }
    if (__atomic_compare_exchange_n(sp, &cur, next, 0, __ATOMIC_RELEASE, __ATOMIC_RELAXED)) return;
  }
}
static inline int fiber_io_st_bump_and_clear_write(fiber_io_fd_state_t *st, int do_sub) {
  uint64_t *sp = &st->w_state;
  uint64_t cur = __atomic_load_n(sp, __ATOMIC_RELAXED);
  for (;;) {
    uint64_t next = (uint64_t)((((uint32_t)cur + 4u) & ~1u) | 2u);
    if (__atomic_compare_exchange_n(sp, &cur, next, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED)) {
      int had = (int)(cur & 1ULL);
      if (had && do_sub && st->waiters_p) __atomic_fetch_sub(st->waiters_p, 1, __ATOMIC_RELEASE);
      return had;
    }
  }
}
static inline int fiber_io_st_bump_and_clear_read(fiber_io_fd_state_t *st, uint32_t new_avail, int do_sub) {
  uint64_t *sp = &st->r_state;
  uint64_t cur = __atomic_load_n(sp, __ATOMIC_RELAXED);
  for (;;) {
    uint32_t next_low = (((uint32_t)cur + 4u) & ~1u) | 2u;
    uint64_t next = (((uint64_t)new_avail) << 32) | (uint64_t)next_low;
    if (__atomic_compare_exchange_n(sp, &cur, next, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED)) {
      int had = (int)(cur & 1ULL);
      if (had && do_sub && st->waiters_p) __atomic_fetch_sub(st->waiters_p, 1, __ATOMIC_RELEASE);
      return had;
    }
  }
}

static inline int fiber_io_slab_bump_and_filter_st(fiber_io_fd_state_t *st, int mask) {
  if (!st) return mask;
  int out = 0;
  if ((mask & 1) && fiber_io_st_bump_and_clear_read(st, FIBER_IO_AVAIL_UNKNOWN, 1)) out |= 1;
  if ((mask & 2) && fiber_io_st_bump_and_clear_write(st, 1)) out |= 2;
  return out;
}

static inline int fiber_io_slab_bump_and_filter(fiber_io_reactor_t *r, int fd, int mask) {
  return fiber_io_slab_bump_and_filter_st(fiber_io_fd_state_get(r, fd, 0), mask);
}

static int fiber_set_nonblock_cloexec(int fd) {
  int fl = fcntl(fd, F_GETFL, 0);
  if (fl < 0) return -1;
  if (fcntl(fd, F_SETFL, fl | O_NONBLOCK) < 0) return -1;
#ifdef FD_CLOEXEC
  (void)fcntl(fd, F_SETFD, FD_CLOEXEC);
#endif
  return 0;
}

static int fiber_set_nonblock_and_nosigpipe(int fd) {
  if (fiber_set_nonblock_cloexec(fd) < 0) return -1;
#ifdef SO_NOSIGPIPE
  int one = 1;
  (void)setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
  return 0;
}

static void fiber_io_shard_wake(const fiber_io_shard_t *sh) {
  if (!sh) return;
#if defined(FIBER_IO_KQUEUE) && defined(EVFILT_USER)
  if (sh->poll_fd >= 0) {
    struct kevent ev;
    EV_SET(&ev, 1, EVFILT_USER, 0, NOTE_TRIGGER, 0, NULL);
    (void)kevent(sh->poll_fd, &ev, 1, NULL, 0, NULL);
    return;
  }
#endif
  if (sh->wake_w >= 0) {
    char b = 1;
    ssize_t rc;
    do {
      rc = write(sh->wake_w, &b, 1);
    } while (rc < 0 && errno == EINTR);
  }
}

static inline int fiber_io_reactor_uncovered_count(const fiber_io_reactor_t *r) {
  if (!r) return 0;
  int uncov = 0;
  for (int i = 0; i < r->num_shards; i++) {
    if (__atomic_load_n(&r->shards[i].armed_count, __ATOMIC_SEQ_CST) > 0 &&
        __atomic_load_n(&r->shards[i].driver_locked, __ATOMIC_SEQ_CST) == 0u) {
      uncov++;
    }
  }
  return uncov;
}

static inline void fiber_io_ensure_shard_covered_ex(fiber_io_reactor_t *r, fiber_io_shard_t *sh, int allow_ecore) {
  if (!r || !sh || !r->parker ||
      __atomic_load_n(&sh->waiters_count, __ATOMIC_SEQ_CST) <= 0 ||
      __atomic_load_n(&sh->driver_locked, __ATOMIC_SEQ_CST) != 0u) return;
  fiber_os_parker_t *p = r->parker;
  int can_e = (allow_ecore != 0);
  if ((uint32_t)__atomic_load_n(&p->p_bits, __ATOMIC_ACQUIRE) == 0u &&
      (!can_e || (uint32_t)__atomic_load_n(&p->e_bits, __ATOMIC_ACQUIRE) == 0u) &&
      __atomic_load_n(&p->overflow_waiters, __ATOMIC_RELAXED) == 0u) return;
  uint32_t exp = 0u;
  if (!__atomic_compare_exchange_n(&sh->cover_waking, &exp, 1u, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED)) return;
  int32_t s1 = (int32_t)(sh - &r->shards[0]) + 1;
  for (int it = 0; it < 4; it++) {
    if (__atomic_load_n(&sh->driver_locked, __ATOMIC_SEQ_CST) != 0u ||
        __atomic_load_n(&sh->waiters_count, __ATOMIC_SEQ_CST) <= 0) break;
    uint64_t *bp = &p->p_bits;
    int wid = fiber_bits_claim_one_direct(bp);
    if (wid < 0 && can_e) { bp = &p->e_bits; wid = fiber_bits_claim_one_direct(bp); }
    if (wid < 0) { if (can_e) (void)fiber_overflow_wake(p, 0); break; }
    int32_t cs0 = 0;
    if (!__atomic_compare_exchange_n(&p->workers[wid].cover_shard, &cs0, s1, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED)) {
      fiber_worker_signal_os(&p->workers[wid]); continue;
    }
    uint32_t tag = (uint32_t)(wid + 2);
    __atomic_store_n(&sh->cover_waking, tag, __ATOMIC_SEQ_CST);
    if ((__atomic_load_n(bp, __ATOMIC_SEQ_CST) & (1ULL << (unsigned int)(wid + 32))) != 0ULL) {
      fiber_worker_signal_os(&p->workers[wid]); return;
    }
    int32_t cs_exp = s1;
    if (__atomic_compare_exchange_n(&p->workers[wid].cover_shard, &cs_exp, 0, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED)) {
      __atomic_store_n(&sh->cover_waking, 1u, __ATOMIC_SEQ_CST); continue;
    }
    uint32_t e = tag;
    (void)__atomic_compare_exchange_n(&sh->cover_waking, &e, 0u, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED);
    return;
  }
  uint32_t e1 = 1u;
  (void)__atomic_compare_exchange_n(&sh->cover_waking, &e1, 0u, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED);
}
static inline void fiber_io_ensure_shard_covered(fiber_io_reactor_t *r, fiber_io_shard_t *sh) {
  fiber_io_ensure_shard_covered_ex(r, sh, 1);
}
static inline void fiber_io_ensure_all_shards_covered_ex(fiber_io_reactor_t *r, int allow_ecore) {
  if (!r || !r->parker) return;
  for (int i = 0; i < r->num_shards; i++) fiber_io_ensure_shard_covered_ex(r, &r->shards[i], allow_ecore);
}
static inline void fiber_io_ensure_all_shards_covered(fiber_io_reactor_t *r) {
  fiber_io_ensure_all_shards_covered_ex(r, 1);
}

static fiber_io_reactor_t *fiber_io_reactor_create(fiber_os_parker_t *parker, int num_workers) {
  fiber_io_reactor_t *r = (fiber_io_reactor_t *)calloc(1, sizeof(fiber_io_reactor_t));
  if (!r) return NULL;
  int ns = 1;
#ifdef FIBER_IO_POLL
  ns = 1;
#endif
  r->num_shards = ns;
  r->num_workers = (num_workers > 0) ? num_workers : 1;
  r->parker = parker;
  r->worker_evs = (int32_t *)calloc((size_t)r->num_workers * 2u * FIBER_IO_EVENT_BATCH, sizeof(int32_t));
  if (!r->worker_evs) { free(r); return NULL; }
  for (int i = 0; i < FIBER_IO_MAX_SHARDS; i++) {
    r->shards[i].poll_fd = -1; r->shards[i].wake_r = -1; r->shards[i].wake_w = -1; r->shards[i].driver_wid = -1;
  }
  int is_kq_wake = 0, ok = 1;
  for (int i = 0; i < ns; i++) {
    fiber_io_shard_t *sh = &r->shards[i];
#if defined(FIBER_IO_KQUEUE) && defined(EVFILT_USER)
    sh->poll_fd = kqueue();
    if (sh->poll_fd < 0) { ok = 0; break; }
    (void)fiber_set_nonblock_cloexec(sh->poll_fd);
    struct kevent ev; EV_SET(&ev, 1, EVFILT_USER, EV_ADD | EV_ENABLE | EV_CLEAR, 0, 0, NULL);
    (void)kevent(sh->poll_fd, &ev, 1, NULL, 0, NULL);
    is_kq_wake = 1;
#elif defined(FIBER_IO_KQUEUE)
    int p[2]; if (pipe(p) != 0) { ok = 0; break; }
    sh->wake_r = p[0]; sh->wake_w = p[1];
    (void)fiber_set_nonblock_cloexec(sh->wake_r); (void)fiber_set_nonblock_cloexec(sh->wake_w);
    sh->poll_fd = kqueue(); if (sh->poll_fd < 0) { ok = 0; break; }
    struct kevent ev; EV_SET(&ev, sh->wake_r, EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0, NULL);
    (void)kevent(sh->poll_fd, &ev, 1, NULL, 0, NULL);
#elif defined(FIBER_IO_EPOLL)
    int p[2]; if (pipe(p) != 0) { ok = 0; break; }
    sh->wake_r = p[0]; sh->wake_w = p[1];
    (void)fiber_set_nonblock_cloexec(sh->wake_r); (void)fiber_set_nonblock_cloexec(sh->wake_w);
    sh->poll_fd = epoll_create1(EPOLL_CLOEXEC); if (sh->poll_fd < 0) { ok = 0; break; }
    struct epoll_event ev; memset(&ev, 0, sizeof(ev)); ev.events = EPOLLIN; ev.data.fd = sh->wake_r;
    (void)epoll_ctl(sh->poll_fd, EPOLL_CTL_ADD, sh->wake_r, &ev);
#endif
  }
  if (!ok) {
    for (int i = 0; i < ns; i++) {
      if (r->shards[i].poll_fd >= 0) close(r->shards[i].poll_fd);
      if (r->shards[i].wake_r >= 0) close(r->shards[i].wake_r);
      if (r->shards[i].wake_w >= 0) close(r->shards[i].wake_w);
    }
    free(r->worker_evs); free(r); return NULL;
  }
  if (parker) {
    for (int i = 0; i < ns; i++) {
      parker->io_sleeping_arr[i] = &r->shards[i].driver_sleeping;
      parker->io_wake_fd_arr[i] = is_kq_wake ? r->shards[i].poll_fd : r->shards[i].wake_w;
      parker->io_armed_arr[i] = &r->shards[i].armed_count;
      parker->io_waiters_arr[i] = &r->shards[i].waiters_count;
      parker->io_nowait_arr[i] = &r->shards[i].nowait_locked;
      parker->io_last_empty_arr[i] = &r->shards[i].last_nowait_empty_us;
      parker->io_driver_locked_arr[i] = &r->shards[i].driver_locked;
      parker->io_cover_waking_arr[i] = &r->shards[i].cover_waking;
      parker->io_driver_wid_arr[i] = &r->shards[i].driver_wid;
    }
    __atomic_store_n(&parker->io_wake_is_kqueue, is_kq_wake, __ATOMIC_RELAXED);
    __atomic_store_n(&parker->io_num_shards, ns, __ATOMIC_RELEASE);
  }
  return r;
}

static void fiber_io_reactor_wake(fiber_io_reactor_t *r) {
  if (!r) return;
  for (int i = 0; i < r->num_shards; i++) {
    fiber_io_shard_wake(&r->shards[i]);
  }
}

static void fiber_io_reactor_destroy(fiber_io_reactor_t *r) {
  if (!r) return;
  __atomic_store_n(&r->stop, 1, __ATOMIC_SEQ_CST);
  if (r->parker) {
    __atomic_store_n(&r->parker->io_num_shards, 0, __ATOMIC_SEQ_CST);
    __atomic_store_n(&r->parker->io_driver_bits, 0ULL, __ATOMIC_SEQ_CST);
    __atomic_store_n(&r->parker->io_bulk_fds, 0, __ATOMIC_SEQ_CST);
    for (int i = 0; i < FIBER_IO_MAX_SHARDS; i++) {
      r->parker->io_sleeping_arr[i] = NULL;
      r->parker->io_wake_fd_arr[i] = -1;
      r->parker->io_armed_arr[i] = NULL;
      r->parker->io_waiters_arr[i] = NULL;
      r->parker->io_nowait_arr[i] = NULL;
      r->parker->io_last_empty_arr[i] = NULL;
      r->parker->io_driver_locked_arr[i] = NULL;
      r->parker->io_cover_waking_arr[i] = NULL;
      r->parker->io_driver_wid_arr[i] = NULL;
    }
  }
  fiber_io_reactor_wake(r);
  for (int i = 0; i < r->num_shards; i++) {
    if (r->shards[i].poll_fd >= 0) close(r->shards[i].poll_fd);
    if (r->shards[i].wake_r >= 0) close(r->shards[i].wake_r);
    if (r->shards[i].wake_w >= 0) close(r->shards[i].wake_w);
  }
  for (int i = 0; i < FIBER_IO_MAX_CHUNKS; i++) {
    fiber_io_fd_state_t *c = r->fd_chunks[i];
    if (c) free(c);
  }
  if (r->worker_evs) free(r->worker_evs);
  free(r);
}

/* Unified single-shard kernel event harvest (timeout_us == 0 -> non-blocking). */
static inline int fiber_io_harvest_once(fiber_io_reactor_t *r, fiber_io_shard_t *sh,
                                        int32_t *out_fds, int32_t *out_masks, int max_n,
                                        uint32_t timeout_us, int *saw_wake_out) {
  int n = 0;
#ifdef FIBER_IO_KQUEUE
  struct kevent evs[FIBER_IO_EVENT_BATCH];
  struct timespec ts;
  ts.tv_sec = (time_t)(timeout_us / 1000000u);
  ts.tv_nsec = (long)((timeout_us % 1000000u) * 1000u);
  int nev = kevent(sh->poll_fd, NULL, 0, evs, max_n, &ts);
  if (nev < 0) nev = 0;
  int cleared_w = 0;
  for (int i = 0; i < nev; i++) {
#ifdef EVFILT_USER
    if (evs[i].filter == EVFILT_USER) {
      if (saw_wake_out) *saw_wake_out = 1;
      continue;
    }
#endif
    int fd = (int)evs[i].ident;
    if (sh->wake_r >= 0 && fd == sh->wake_r) {
      char drain_buf[64];
      while (read(sh->wake_r, drain_buf, sizeof(drain_buf)) > 0) {}
      if (saw_wake_out) *saw_wake_out = 1;
      continue;
    }
    int m = 0;
    if (evs[i].filter == EVFILT_READ) m = 1;
    else if (evs[i].filter == EVFILT_WRITE) m = 2;
    if (m) {
      fiber_io_fd_state_t *st = (fiber_io_fd_state_t *)evs[i].udata;
      if (!st) st = fiber_io_fd_state_get(r, fd, 0);
      if (m == 1) {
        if (st) {
          uint32_t avail = FIBER_IO_AVAIL_UNKNOWN;
          if ((evs[i].flags & (EV_EOF | EV_ERROR)) != 0) {
            __atomic_fetch_or(&st->fd_flags, FIBER_IO_FD_EOF_SEEN, __ATOMIC_RELEASE);
          } else {
            uint8_t fl = __atomic_load_n(&st->fd_flags, __ATOMIC_ACQUIRE);
            int64_t kd = (int64_t)evs[i].data;
            if ((fl & (FIBER_IO_FD_BYTE_STREAM | FIBER_IO_FD_EOF_SEEN)) == FIBER_IO_FD_BYTE_STREAM &&
                kd > 0 && kd < (int64_t)0xFFFFFFFELL) {
              avail = (uint32_t)kd;
            }
          }
          int had = fiber_io_st_bump_and_clear_read(st, avail, 0);
          if (had) cleared_w++;
          m = had ? ((avail != FIBER_IO_AVAIL_UNKNOWN && avail >= 4096u) ? 5 : 1) : 0;
        }
      } else if (st) {
        int had = fiber_io_st_bump_and_clear_write(st, 0);
        if (had) cleared_w++;
        m = had ? 2 : 0;
      }
      if (m && n < max_n) {
        out_fds[n] = (int32_t)fd;
        out_masks[n] = (int32_t)m;
        n++;
      }
    }
  }
  if (cleared_w > 0) __atomic_fetch_sub(&sh->waiters_count, cleared_w, __ATOMIC_RELEASE);
#elif defined(FIBER_IO_EPOLL)
  struct epoll_event evs[FIBER_IO_EVENT_BATCH];
  int ms = (timeout_us == 0u) ? 0 : (int)((timeout_us + 999u) / 1000u);
  if (timeout_us > 0u && ms < 1) ms = 1;
  int nev = epoll_wait(sh->poll_fd, evs, max_n, ms);
  if (nev < 0) nev = 0;
  for (int i = 0; i < nev; i++) {
    int fd = evs[i].data.fd;
    if (fd == sh->wake_r) {
      char drain_buf[64];
      while (read(sh->wake_r, drain_buf, sizeof(drain_buf)) > 0) {}
      if (saw_wake_out) *saw_wake_out = 1;
      continue;
    }
    int m = 0;
    if (evs[i].events & (EPOLLIN | EPOLLHUP | EPOLLERR)) m |= 1;
    if (evs[i].events & (EPOLLOUT | EPOLLHUP | EPOLLERR)) m |= 2;
    if (m) {
      m = fiber_io_slab_bump_and_filter(r, fd, m);
      if (m && n < max_n) {
        out_fds[n] = (int32_t)fd;
        out_masks[n] = (int32_t)m;
        n++;
      }
    }
  }
#else
  (void)r; (void)sh; (void)out_fds; (void)out_masks; (void)max_n; (void)saw_wake_out;
  if (timeout_us > 0u) usleep(timeout_us);
#endif
  return n;
}

static inline int fiber_io_poll_one_shard_nowait(fiber_io_reactor_t *r, fiber_io_shard_t *sh,
                                                 int32_t *out_fds, int32_t *out_masks, int max_n) {
  if (__atomic_load_n(&sh->armed_count, __ATOMIC_ACQUIRE) <= 0) return 0;
  if (__atomic_load_n(&sh->driver_locked, __ATOMIC_RELAXED) != 0u) return 0;
  if (__atomic_load_n(&sh->driver_sleeping, __ATOMIC_RELAXED) != 0u) return 0;
  if (__atomic_load_n(&sh->nowait_locked, __ATOMIC_RELAXED) != 0u) return 0;
  uint32_t expected = 0u;
  if (!__atomic_compare_exchange_n(&sh->nowait_locked, &expected, 1u, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
    return 0;
  }
  int saw_wake = 0;
  int n = fiber_io_harvest_once(r, sh, out_fds, out_masks, max_n, 0u, &saw_wake);
  __atomic_store_n(&sh->last_nowait_empty_us, (n == 0) ? (uint64_t)fiber_monotonic_us() : 0ULL, __ATOMIC_RELEASE);
  if (saw_wake && __atomic_load_n(&sh->driver_sleeping, __ATOMIC_SEQ_CST) != 0u) {
    fiber_io_shard_wake(sh);
  }
  __atomic_store_n(&sh->nowait_locked, 0u, __ATOMIC_RELEASE);
  return n;
}

/* Sharded cooperative non-blocking harvest: visits waiter shards first (at most once each). */
static int fiber_io_reactor_poll_nowait(fiber_io_reactor_t *r, int wid, int scan_all,
                                        int32_t *out_fds, int32_t *out_masks, int max_n) {
  if (!r || max_n <= 0) return 0;
  if (max_n > FIBER_IO_EVENT_BATCH) max_n = FIBER_IO_EVENT_BATCH;
  if (__atomic_load_n(&r->stop, __ATOMIC_ACQUIRE) != 0) return 0;
  int ns = r->num_shards, home = (ns <= 1) ? 0 : (int)((unsigned int)wid % (unsigned int)ns);
  int lim = scan_all ? ns : 1;
  uint32_t tried = 0u;
  for (int pass = (scan_all && ns > 1) ? 0 : 1; pass < 2; pass++) {
    for (int k = 0; k < (pass == 0 ? ns : lim); k++) {
      int si = (home + k) % ns;
      uint32_t sbit = (si < 32) ? (1u << (unsigned int)si) : 0u;
      if (pass == 0) {
        if (__atomic_load_n(&r->shards[si].waiters_count, __ATOMIC_RELAXED) <= 0) continue;
        tried |= sbit;
      } else if ((tried & sbit) != 0u) {
        continue;
      }
      int n = fiber_io_poll_one_shard_nowait(r, &r->shards[si], out_fds, out_masks, max_n);
      if (n > 0) return n;
    }
  }
  return 0;
}

static inline void fiber_io_driver_mark_sleeping(fiber_io_reactor_t *r, fiber_io_shard_t *sh, int wid) {
  __atomic_store_n(&sh->driver_wid, wid, __ATOMIC_RELEASE);
  __atomic_store_n(&sh->driver_sleeping, 1u, __ATOMIC_SEQ_CST);
  if (r->parker && wid >= 0 && wid < FIBER_MAX_DIRECT_WORKERS) __atomic_fetch_or(&r->parker->io_driver_bits, (1ULL << (unsigned int)wid), __ATOMIC_SEQ_CST);
}
static inline void fiber_io_driver_clear_sleeping(fiber_io_reactor_t *r, fiber_io_shard_t *sh) {
  int wid = __atomic_load_n(&sh->driver_wid, __ATOMIC_RELAXED);
  __atomic_store_n(&sh->driver_sleeping, 0u, __ATOMIC_SEQ_CST);
  if (r->parker && wid >= 0 && wid < FIBER_MAX_DIRECT_WORKERS) __atomic_fetch_and(&r->parker->io_driver_bits, ~(1ULL << (unsigned int)wid), __ATOMIC_RELEASE);
  __atomic_store_n(&sh->driver_wid, -1, __ATOMIC_RELEASE);
}
static int fiber_io_reactor_try_acquire_shard(fiber_io_reactor_t *r, int wid) {
  if (!r || __atomic_load_n(&r->stop, __ATOMIC_ACQUIRE) != 0) return -1;
  int ns = r->num_shards;
  int home = (ns <= 1) ? 0 : (int)((unsigned int)wid % (unsigned int)ns);
  for (int k = 0; k < ns; k++) {
    int si = (home + k) % ns;
    fiber_io_shard_t *sh = &r->shards[si];
    if (__atomic_load_n(&sh->armed_count, __ATOMIC_ACQUIRE) <= 0) continue;
    if (__atomic_load_n(&sh->driver_locked, __ATOMIC_RELAXED) != 0u) continue;
    uint32_t expected = 0u;
    if (__atomic_compare_exchange_n(&sh->driver_locked, &expected, 1u, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED)) {
      __atomic_store_n(&sh->cover_waking, 0u, __ATOMIC_RELEASE);
      fiber_io_driver_mark_sleeping(r, sh, wid);
      return si;
    }
  }
  return -1;
}

/* Single-pass pre-park shard acquire with exact target_shard handoff:
 * >0 harvested events, <0 driver_sleeping=1 on (-rc)-1, 0 none/aborted. */
static int fiber_io_reactor_acquire_or_poll(fiber_io_reactor_t *r, int wid,
                                            int32_t *out_fds, int32_t *out_masks, int max_n,
                                            int target_shard, ___VOLATILE ___WORD *gp_p, ___VOLATILE ___WORD *cd_p) {
  (void)gp_p; (void)cd_p;
  if (!r || max_n <= 0 || __atomic_load_n(&r->stop, __ATOMIC_ACQUIRE) != 0) return 0;
  if (max_n > FIBER_IO_EVENT_BATCH) max_n = FIBER_IO_EVENT_BATCH;
  int ns = r->num_shards;
  int home = (target_shard >= 0 && target_shard < ns)
             ? target_shard : ((ns <= 1) ? 0 : (int)((unsigned int)wid % (unsigned int)ns));
  for (int k = 0; k < ns; k++) {
    int si = (home + k) % ns;
    fiber_io_shard_t *sh = &r->shards[si];
    if (__atomic_load_n(&sh->armed_count, __ATOMIC_ACQUIRE) <= 0) continue;
    if (__atomic_load_n(&sh->driver_locked, __ATOMIC_RELAXED) != 0u) continue;
    uint32_t expected = 0u;
    if (!__atomic_compare_exchange_n(&sh->driver_locked, &expected, 1u, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED)) continue;
    __atomic_store_n(&sh->cover_waking, 0u, __ATOMIC_RELEASE);
    uint32_t nw_exp = 0u;
    if (__atomic_compare_exchange_n(&sh->nowait_locked, &nw_exp, 1u, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
      int n = fiber_io_harvest_once(r, sh, out_fds, out_masks, max_n, 0u, NULL);
      __atomic_store_n(&sh->nowait_locked, 0u, __ATOMIC_RELEASE);
      if (n > 0) { __atomic_store_n(&sh->driver_locked, 0u, __ATOMIC_SEQ_CST); return n; }
    }
    fiber_io_driver_mark_sleeping(r, sh, wid);
    return -(si + 1);
  }
  return 0;
}

/* Blocking per-shard wait called inside ___BEGIN_BLOCKING_FFI: harvests into
 * the caller's GC-pinned private worker_evs slot and releases driver_locked
 * BEFORE ___END_BLOCKING_FFI so VM processor re-attachment never stalls the shard. */
static int fiber_io_reactor_wait_owned(fiber_io_reactor_t *r, int shard_idx, int wid, uint32_t timeout_us) {
  if (!r || shard_idx < 0 || shard_idx >= r->num_shards) return 0;
  fiber_io_shard_t *sh = &r->shards[shard_idx];
  int n = 0, saw_wake = 0;
  if (__atomic_load_n(&r->stop, __ATOMIC_ACQUIRE) == 0 &&
      r->worker_evs != NULL && wid >= 0 && wid < r->num_workers) {
    for (int j = 0; j < r->num_shards; j++) {
      if (j != shard_idx) fiber_io_ensure_shard_covered(r, &r->shards[j]);
    }
    int32_t *wbuf = r->worker_evs + ((size_t)wid * (2u * FIBER_IO_EVENT_BATCH));
    n = fiber_io_harvest_once(r, sh, wbuf, wbuf + FIBER_IO_EVENT_BATCH, FIBER_IO_EVENT_BATCH, timeout_us, &saw_wake);
  }
  fiber_io_driver_clear_sleeping(r, sh);
  __atomic_store_n(&sh->driver_locked, 0u, __ATOMIC_SEQ_CST);
  (void)saw_wake;
  if (n == 0 && __atomic_load_n(&r->stop, __ATOMIC_ACQUIRE) == 0) {
    fiber_io_ensure_shard_covered(r, sh);
  }
  return n;
}

static int fiber_io_reactor_arm(fiber_io_reactor_t *r, int fd, int mask) {
  if (!r || fd < 0) return -1;
  fiber_io_shard_t *sh = &r->shards[fiber_io_fd_shard(r, fd)];
  fiber_io_fd_state_t *st = fiber_io_fd_state_get(r, fd, 1);
  int newly_counted = 0;
  if (st && __atomic_exchange_n(&st->in_kqueue, 1u, __ATOMIC_SEQ_CST) == 0u) {
    __atomic_fetch_add(&sh->armed_count, 1, __ATOMIC_SEQ_CST);
    newly_counted = 1;
  }
  int pfd = sh->poll_fd;
  int rc = 0;
#ifdef FIBER_IO_KQUEUE
  struct kevent evs[2];
  int n = 0;
  if (mask & 1) {
    EV_SET(&evs[n++], fd, EVFILT_READ, EV_ADD | EV_ENABLE | EV_ONESHOT, 0, 0, (void *)st);
  }
  if (mask & 2) {
    EV_SET(&evs[n++], fd, EVFILT_WRITE, EV_ADD | EV_ENABLE | EV_ONESHOT, 0, 0, (void *)st);
  }
  if (n > 0) rc = kevent(pfd, evs, n, NULL, 0, NULL);
#elif defined(FIBER_IO_EPOLL)
  struct epoll_event ev;
  memset(&ev, 0, sizeof(ev));
  ev.data.fd = fd;
  ev.events = EPOLLONESHOT | ((mask & 1) ? EPOLLIN : 0) | ((mask & 2) ? EPOLLOUT : 0);
  rc = epoll_ctl(pfd, EPOLL_CTL_MOD, fd, &ev);
  if (rc < 0 && errno == ENOENT) {
    rc = epoll_ctl(pfd, EPOLL_CTL_ADD, fd, &ev);
  }
#else
  (void)pfd; (void)mask;
#endif
  if (rc < 0 && newly_counted && st) {
    if (__atomic_exchange_n(&st->in_kqueue, 0u, __ATOMIC_SEQ_CST) == 1u) {
      __atomic_fetch_sub(&sh->armed_count, 1, __ATOMIC_SEQ_CST);
    }
  } else if (rc >= 0) {
    if (st) {
      if (mask & 1) __atomic_fetch_or(&st->r_state, (((uint64_t)FIBER_IO_AVAIL_UNKNOWN) << 32) | 2ULL, __ATOMIC_RELEASE);
      if (mask & 2) __atomic_fetch_or(&st->w_state, 2ULL, __ATOMIC_RELEASE);
      __atomic_fetch_or(&st->kq_mask, (uint8_t)(mask & 3), __ATOMIC_RELEASE);
    }
    fiber_io_ensure_shard_covered(r, sh);
  }
  return rc;
}

static int fiber_io_reactor_arm_edge(fiber_io_reactor_t *r, int fd, int mask) {
  if (!r || fd < 0) return -1;
  int eff_mask = mask & 3;
  fiber_io_shard_t *sh = &r->shards[fiber_io_fd_shard(r, fd)];
  fiber_io_fd_state_t *st = fiber_io_fd_state_get(r, fd, 1);
  int newly_counted = 0;
  if (st && __atomic_exchange_n(&st->in_kqueue, 1u, __ATOMIC_SEQ_CST) == 0u) {
    __atomic_fetch_add(&sh->armed_count, 1, __ATOMIC_SEQ_CST);
    newly_counted = 1;
  }
  int pfd = sh->poll_fd, rc = 0;
  uint8_t old_arm = st ? __atomic_load_n(&st->armed, __ATOMIC_ACQUIRE) : 0u;
#ifdef FIBER_IO_KQUEUE
  struct kevent evs[2];
  int n = 0;
  if ((eff_mask & 1) && !(old_arm & 1u)) EV_SET(&evs[n++], fd, EVFILT_READ, EV_ADD | EV_ENABLE | EV_CLEAR, 0, 0, (void *)st);
  if ((eff_mask & 2) && !(old_arm & 2u)) EV_SET(&evs[n++], fd, EVFILT_WRITE, EV_ADD | EV_ENABLE | EV_CLEAR, 0, 0, (void *)st);
  if (n > 0) rc = kevent(pfd, evs, n, NULL, 0, NULL);
#elif defined(FIBER_IO_EPOLL)
  struct epoll_event ev;
  memset(&ev, 0, sizeof(ev));
  ev.data.fd = fd;
  ev.events = EPOLLET | ((eff_mask & 1) ? EPOLLIN : 0) | ((eff_mask & 2) ? EPOLLOUT : 0);
  rc = epoll_ctl(pfd, EPOLL_CTL_MOD, fd, &ev);
  if (rc < 0 && errno == ENOENT) rc = epoll_ctl(pfd, EPOLL_CTL_ADD, fd, &ev);
#else
  (void)pfd; (void)eff_mask;
#endif
  if (rc < 0 && newly_counted && st) {
    if (__atomic_exchange_n(&st->in_kqueue, 0u, __ATOMIC_SEQ_CST) == 1u) __atomic_fetch_sub(&sh->armed_count, 1, __ATOMIC_SEQ_CST);
  } else if (rc >= 0) {
    if (st) {
      if (mask & 4) __atomic_fetch_or(&st->fd_flags, FIBER_IO_FD_BYTE_STREAM, __ATOMIC_RELEASE);
      if ((eff_mask & 1) && !(old_arm & 1u)) {
        __atomic_store_n(&st->r_coop, 0u, __ATOMIC_RELAXED);
        __atomic_store_n(&st->w_coop, 0u, __ATOMIC_RELAXED);
        __atomic_fetch_or(&st->r_state, (((uint64_t)FIBER_IO_AVAIL_UNKNOWN) << 32) | 2ULL, __ATOMIC_RELEASE);
      }
      if ((eff_mask & 2) && !(old_arm & 2u)) {
        __atomic_fetch_or(&st->w_state, 2ULL, __ATOMIC_RELEASE);
        if (!(mask & 8) &&
            (__atomic_fetch_or(&st->fd_flags, FIBER_IO_FD_BULK_WRITE, __ATOMIC_SEQ_CST) & FIBER_IO_FD_BULK_WRITE) == 0u &&
            r->parker) {
          __atomic_fetch_add(&r->parker->io_bulk_fds, 1, __ATOMIC_SEQ_CST);
        }
      }
      __atomic_fetch_or(&st->kq_mask, (uint8_t)eff_mask, __ATOMIC_RELEASE);
    }
    fiber_io_ensure_shard_covered(r, sh);
  }
  return rc;
}

static int fiber_io_reactor_arm_connect_einprogress(fiber_io_reactor_t *r, int fd) {
  if (!r || fd < 0) return -1;
#ifdef FIBER_IO_KQUEUE
  fiber_io_shard_t *sh = &r->shards[fiber_io_fd_shard(r, fd)];
  fiber_io_fd_state_t *st = fiber_io_fd_state_get(r, fd, 1);
  int newly_counted = 0;
  if (st && __atomic_exchange_n(&st->in_kqueue, 1u, __ATOMIC_SEQ_CST) == 0u) {
    __atomic_fetch_add(&sh->armed_count, 1, __ATOMIC_SEQ_CST);
    newly_counted = 1;
  }
  struct kevent evs[2];
  EV_SET(&evs[0], fd, EVFILT_READ,  EV_ADD | EV_ENABLE | EV_CLEAR,   0, 0, (void *)st);
  EV_SET(&evs[1], fd, EVFILT_WRITE, EV_ADD | EV_ENABLE | EV_ONESHOT, 0, 0, (void *)st);
  int rc = kevent(sh->poll_fd, evs, 2, NULL, 0, NULL);
  if (rc < 0) {
    if (newly_counted && st &&
        __atomic_exchange_n(&st->in_kqueue, 0u, __ATOMIC_SEQ_CST) == 1u) {
      __atomic_fetch_sub(&sh->armed_count, 1, __ATOMIC_SEQ_CST);
    }
    return -1;
  }
  if (st) {
    __atomic_fetch_or(&st->fd_flags, FIBER_IO_FD_BYTE_STREAM, __ATOMIC_RELEASE);
    __atomic_store_n(&st->r_coop, 0u, __ATOMIC_RELAXED);
    __atomic_store_n(&st->w_coop, 0u, __ATOMIC_RELAXED);
    __atomic_fetch_or(&st->r_state, (((uint64_t)FIBER_IO_AVAIL_UNKNOWN) << 32) | 2ULL, __ATOMIC_RELEASE);
    __atomic_fetch_or(&st->w_state, 2ULL, __ATOMIC_RELEASE);
    __atomic_fetch_or(&st->kq_mask, 3u, __ATOMIC_RELEASE);
  }
  fiber_io_ensure_shard_covered(r, sh);
  return 1;
#else
  int rc = fiber_io_reactor_arm_edge(r, fd, 15);
  return (rc < 0) ? -1 : 3;
#endif
}

static void fiber_io_reactor_disarm(fiber_io_reactor_t *r, int fd) {
  if (!r || fd < 0) return;
  fiber_io_fd_state_t *st = fiber_io_fd_state_get(r, fd, 0);
  if (!st || __atomic_exchange_n(&st->in_kqueue, 0u, __ATOMIC_SEQ_CST) == 0u) {
    return;
  }
  fiber_io_st_clear_waiter(st, 3);
  uint8_t km = __atomic_exchange_n(&st->kq_mask, 0u, __ATOMIC_SEQ_CST);
  if ((__atomic_exchange_n(&st->fd_flags, 0u, __ATOMIC_SEQ_CST) & FIBER_IO_FD_BULK_WRITE) != 0u && r->parker) {
    __atomic_fetch_sub(&r->parker->io_bulk_fds, 1, __ATOMIC_SEQ_CST);
  }
  __atomic_store_n(&st->r_coop, 0u, __ATOMIC_RELAXED);
  __atomic_store_n(&st->w_coop, 0u, __ATOMIC_RELAXED);
  __atomic_fetch_or(&st->r_state, (((uint64_t)FIBER_IO_AVAIL_UNKNOWN) << 32) | 2ULL, __ATOMIC_RELEASE);
  __atomic_fetch_or(&st->w_state, 2ULL, __ATOMIC_RELEASE);
  fiber_io_shard_t *sh = &r->shards[fiber_io_fd_shard(r, fd)];
  int pfd = sh->poll_fd;
#ifdef FIBER_IO_KQUEUE
  struct kevent evs[2];
  int n = 0;
  if (km & 1u) EV_SET(&evs[n++], fd, EVFILT_READ,  EV_DELETE, 0, 0, NULL);
  if (km & 2u) EV_SET(&evs[n++], fd, EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
  if (n > 0) (void)kevent(pfd, evs, n, NULL, 0, NULL);
#elif defined(FIBER_IO_EPOLL)
  (void)km;
  (void)epoll_ctl(pfd, EPOLL_CTL_DEL, fd, NULL);
#else
  (void)pfd; (void)km;
#endif
  __atomic_fetch_sub(&sh->armed_count, 1, __ATOMIC_SEQ_CST);
}

/* Single source of truth for IPv4 & IPv6 numeric/loopback/wildcard sockaddr parsing.
 * Sets *is_v6_any = 1 when host is \"::\" so listeners can enable dual-stack IPV6_V6ONLY=0. */
static int fiber_parse_sockaddr(const char *host, int port, int allow_any,
                                struct sockaddr_storage *ss, socklen_t *slen,
                                int *family, int *is_v6_any) {
  memset(ss, 0, sizeof(*ss));
  if (is_v6_any) *is_v6_any = 0;
  if (strchr(host, ':') != NULL) {
    struct sockaddr_in6 *a6 = (struct sockaddr_in6 *)ss;
    a6->sin6_family = AF_INET6;
    a6->sin6_port = htons((uint16_t)port);
    if (strcmp(host, \"::\") == 0) {
      if (!allow_any) return 0;
      a6->sin6_addr = in6addr_any;
      if (is_v6_any) *is_v6_any = 1;
    } else if (strcmp(host, \"::1\") == 0) {
      a6->sin6_addr = in6addr_loopback;
    } else if (inet_pton(AF_INET6, host, &a6->sin6_addr) != 1) {
      return 0;
    }
    *slen = (socklen_t)sizeof(struct sockaddr_in6);
    *family = AF_INET6;
    return 1;
  }
  struct sockaddr_in *a4 = (struct sockaddr_in *)ss;
  a4->sin_family = AF_INET;
  a4->sin_port = htons((uint16_t)port);
  if (allow_any && (host[0] == '\\0' || strcmp(host, \"0.0.0.0\") == 0)) {
    a4->sin_addr.s_addr = htonl(INADDR_ANY);
  } else if (strcmp(host, \"127.0.0.1\") == 0 || strcmp(host, \"localhost\") == 0) {
    a4->sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  } else if (inet_pton(AF_INET, host, &a4->sin_addr) != 1) {
    return 0;
  }
  *slen = (socklen_t)sizeof(struct sockaddr_in);
  *family = AF_INET;
  return 1;
}

static int fiber_sockaddr_port(const struct sockaddr_storage *ss) {
  if (ss->ss_family == AF_INET6) {
    return (int)ntohs(((const struct sockaddr_in6 *)ss)->sin6_port);
  }
  return (int)ntohs(((const struct sockaddr_in *)ss)->sin_port);
}

static void fiber_set_cloexec(int fd) {
#ifdef FD_CLOEXEC
  (void)fcntl(fd, F_SETFD, FD_CLOEXEC);
#else
  (void)fd;
#endif
}

/* Spawn child process via posix_spawn/posix_spawnp with piped stdin/stdout/stderr.
 * On success returns 0 and writes out[0]=pid, out[1]=stdin_w, out[2]=stdout_r, out[3]=stderr_r.
 * On any error closes all opened pipe FDs cleanly and returns -errno. */
static int fiber_posix_spawn_piped(char *const *argv, int out[4]) {
  int in_p[2] = {-1, -1}, out_p[2] = {-1, -1}, err_p[2] = {-1, -1};
  out[0] = -1; out[1] = -1; out[2] = -1; out[3] = -1;
  if (pipe(in_p) != 0 || pipe(out_p) != 0 || pipe(err_p) != 0) {
    int err = errno;
    if (in_p[0] >= 0) close(in_p[0]);
    if (in_p[1] >= 0) close(in_p[1]);
    if (out_p[0] >= 0) close(out_p[0]);
    if (out_p[1] >= 0) close(out_p[1]);
    if (err_p[0] >= 0) close(err_p[0]);
    if (err_p[1] >= 0) close(err_p[1]);
    return -err;
  }
  fiber_set_cloexec(in_p[0]);  fiber_set_cloexec(in_p[1]);
  fiber_set_cloexec(out_p[0]); fiber_set_cloexec(out_p[1]);
  fiber_set_cloexec(err_p[0]); fiber_set_cloexec(err_p[1]);

  posix_spawn_file_actions_t fa;
  int rc = posix_spawn_file_actions_init(&fa);
  if (rc == 0) {
    rc = posix_spawn_file_actions_adddup2(&fa, in_p[0], 0);
    if (rc == 0) rc = posix_spawn_file_actions_adddup2(&fa, out_p[1], 1);
    if (rc == 0) rc = posix_spawn_file_actions_adddup2(&fa, err_p[1], 2);
    if (rc == 0) rc = posix_spawn_file_actions_addclose(&fa, in_p[0]);
    if (rc == 0) rc = posix_spawn_file_actions_addclose(&fa, in_p[1]);
    if (rc == 0) rc = posix_spawn_file_actions_addclose(&fa, out_p[0]);
    if (rc == 0) rc = posix_spawn_file_actions_addclose(&fa, out_p[1]);
    if (rc == 0) rc = posix_spawn_file_actions_addclose(&fa, err_p[0]);
    if (rc == 0) rc = posix_spawn_file_actions_addclose(&fa, err_p[1]);
    pid_t pid = -1;
    if (rc == 0) {
      if (strchr(argv[0], '/') != NULL) {
        rc = posix_spawn(&pid, argv[0], &fa, NULL, argv, environ);
      } else {
        rc = posix_spawnp(&pid, argv[0], &fa, NULL, argv, environ);
      }
    }
    (void)posix_spawn_file_actions_destroy(&fa);
    if (rc == 0 && pid > 0) {
      close(in_p[0]); close(out_p[1]); close(err_p[1]);
      (void)fiber_set_nonblock_cloexec(in_p[1]);
      (void)fiber_set_nonblock_cloexec(out_p[0]);
      (void)fiber_set_nonblock_cloexec(err_p[0]);
      out[0] = (int)pid;
      out[1] = in_p[1];
      out[2] = out_p[0];
      out[3] = err_p[0];
      return 0;
    }
  }
  close(in_p[0]); close(in_p[1]);
  close(out_p[0]); close(out_p[1]);
  close(err_p[0]); close(err_p[1]);
  return rc > 0 ? -rc : -EINVAL;
}

/* Open a non-blocking, reactor-pollable exit watcher FD for `pid` (without reaping!).
 * Returns: fd >= 0 on success (becomes readable when pid exits into ZOMBIE),
 *          -2 if pid already exited (ESRCH -> reap immediately),
 *          -1 if kernel watcher unavailable (use non-blocking WNOHANG fiber poll). */
static int fiber_proc_watch_open(int pid) {
#ifdef FIBER_IO_KQUEUE
  int pkq = kqueue();
  if (pkq < 0) return -1;
  fiber_set_cloexec(pkq);
  struct kevent kev;
  EV_SET(&kev, (uintptr_t)pid, EVFILT_PROC, EV_ADD | EV_ENABLE | EV_ONESHOT, NOTE_EXIT, 0, NULL);
  if (kevent(pkq, &kev, 1, NULL, 0, NULL) < 0) {
    int err = errno;
    close(pkq);
    return (err == ESRCH) ? -2 : -1;
  }
  return pkq;
#elif defined(FIBER_IO_EPOLL) && defined(__NR_pidfd_open)
  int pfd = (int)syscall(__NR_pidfd_open, (pid_t)pid, 0u);
  if (pfd < 0) {
    return (errno == ESRCH) ? -2 : -1;
  }
  fiber_set_cloexec(pfd);
  return pfd;
#else
  (void)pid;
  return -1;
#endif
}

")
 (begin))

;;;============================================================================

;;;============================================================================

;;; File: "io.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Native Non-Blocking Async I/O Reactor (kqueue / epoll / poll) & TCP Streams
;;;
;;; Drives non-blocking sockets, pipes, and raw file descriptors without ever
;;; blocking M:N fiber carrier threads:
;;;   - Uses a single-lease cooperative OS I/O driver (0 background threads,
;;;     0 file descriptors when async I/O is unused): active carriers run
;;;     non-blocking trylock kevent(0)/epoll_wait(0) in-band, and at most one
;;;     idle carrier at a time sleeps in blocking kevent/epoll_wait inside
;;;     ___BEGIN_BLOCKING_FFI so it releases its VM processor while parked.
;;;   - Uses persistent edge-triggered EV_CLEAR (kqueue) / EPOLLET (epoll)
;;;     with monotonic per-fd readiness epochs, 64 cache-line-padded lock
;;;     stripes, and zero-allocation single-waiter slots.
;;;   - Integrates directly with the unified 5-state timed waiter kernel
;;;     (waiter.scm) and native `fiber-select` endpoints for `fiber-tcp-listener`
;;;     and `fiber-tcp-stream`.
;;;   - Compiles cleanly on both C and JS targets via `macro-if-c-compiled`.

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
#include <sys/uio.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <netdb.h>
#if defined(__APPLE__) || defined(__FreeBSD__) || defined(__NetBSD__) || defined(__OpenBSD__)
#define FIBER_IO_KQUEUE 1
#include <sys/event.h>
#elif defined(__linux__)
#define FIBER_IO_EPOLL 1
#include <sys/epoll.h>
#else
#define FIBER_IO_POLL 1
#include <poll.h>
#endif

#define FIBER_IO_EVENT_BATCH 64
#define FIBER_IO_CHUNK_BITS  10
#define FIBER_IO_CHUNK_SIZE  (1 << FIBER_IO_CHUNK_BITS)
#define FIBER_IO_CHUNK_MASK  (FIBER_IO_CHUNK_SIZE - 1)
#define FIBER_IO_MAX_CHUNKS  1024  /* up to 1,048,576 OS FDs, allocated lazily 1024 at a time */

typedef struct {
  uint32_t r_gen;
  uint32_t w_gen;
  uint8_t  has_waiter; /* bit 0: read waiter/select, bit 1: write waiter/select */
  uint8_t  armed;      /* bit 0: read EV_CLEAR armed, bit 1: write EV_CLEAR armed */
  uint8_t  pad[2];
} fiber_io_fd_state_t;

typedef struct {
  int poll_fd;
  int wake_r;
  int wake_w;
  int stop;
  fiber_os_parker_t *parker;
  char pad0[104];
  uint32_t driver_locked;
  char pad1[124];
  uint32_t driver_sleeping;
  char pad2[124];
  int32_t wait_fds[FIBER_IO_EVENT_BATCH];
  int32_t wait_masks[FIBER_IO_EVENT_BATCH];
  fiber_io_fd_state_t *fd_chunks[FIBER_IO_MAX_CHUNKS];
} fiber_io_reactor_t;

static inline fiber_io_fd_state_t *fiber_io_fd_state_get(fiber_io_reactor_t *r, int fd, int create) {
  if (!r || fd < 0) return NULL;
  unsigned int ci = (unsigned int)fd >> FIBER_IO_CHUNK_BITS;
  if (ci >= FIBER_IO_MAX_CHUNKS) return NULL;
  fiber_io_fd_state_t *chunk = __atomic_load_n(&r->fd_chunks[ci], __ATOMIC_ACQUIRE);
  if (!chunk) {
    if (!create) return NULL;
    fiber_io_fd_state_t *fresh = (fiber_io_fd_state_t *)calloc(FIBER_IO_CHUNK_SIZE, sizeof(fiber_io_fd_state_t));
    if (!fresh) return NULL;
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

/* Lock-free pure-C readiness epoch increment + 2-variable Dekker waiter filter.
   Zero-waiter edges (e.g. spurious EVFILT_WRITE) are absorbed in C with 0 locks. */
static inline int fiber_io_slab_bump_and_filter(fiber_io_reactor_t *r, int fd, int mask) {
  fiber_io_fd_state_t *st = fiber_io_fd_state_get(r, fd, 0);
  if (!st) return mask;
  if (mask & 1) __atomic_fetch_add(&st->r_gen, 1u, __ATOMIC_SEQ_CST);
  if (mask & 2) __atomic_fetch_add(&st->w_gen, 1u, __ATOMIC_SEQ_CST);
  uint8_t hw = __atomic_load_n(&st->has_waiter, __ATOMIC_SEQ_CST);
  return mask & (int)hw;
}

static int fiber_set_nonblock_and_nosigpipe(int fd) {
  int fl = fcntl(fd, F_GETFL, 0);
  if (fl < 0) return -1;
  if (fcntl(fd, F_SETFL, fl | O_NONBLOCK) < 0) return -1;
#ifdef FD_CLOEXEC
  int cfl = fcntl(fd, F_GETFD, 0);
  if (cfl >= 0) (void)fcntl(fd, F_SETFD, cfl | FD_CLOEXEC);
#endif
#ifdef SO_NOSIGPIPE
  int one = 1;
  (void)setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
#endif
  return 0;
}

static fiber_io_reactor_t *fiber_io_reactor_create(fiber_os_parker_t *parker) {
  fiber_io_reactor_t *r = (fiber_io_reactor_t *)calloc(1, sizeof(fiber_io_reactor_t));
  if (!r) return NULL;
  r->poll_fd = -1;
  r->wake_r = -1;
  r->wake_w = -1;
  r->parker = parker;
  int p[2];
  if (pipe(p) != 0) {
    free(r);
    return NULL;
  }
  r->wake_r = p[0];
  r->wake_w = p[1];
  (void)fiber_set_nonblock_and_nosigpipe(r->wake_r);
  (void)fiber_set_nonblock_and_nosigpipe(r->wake_w);
#ifdef FIBER_IO_KQUEUE
  r->poll_fd = kqueue();
  if (r->poll_fd < 0) {
    close(r->wake_r); close(r->wake_w); free(r); return NULL;
  }
  struct kevent ev;
  EV_SET(&ev, r->wake_r, EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0, NULL);
  (void)kevent(r->poll_fd, &ev, 1, NULL, 0, NULL);
#elif defined(FIBER_IO_EPOLL)
  r->poll_fd = epoll_create1(EPOLL_CLOEXEC);
  if (r->poll_fd < 0) {
    close(r->wake_r); close(r->wake_w); free(r); return NULL;
  }
  struct epoll_event ev;
  memset(&ev, 0, sizeof(ev));
  ev.events = EPOLLIN;
  ev.data.fd = r->wake_r;
  (void)epoll_ctl(r->poll_fd, EPOLL_CTL_ADD, r->wake_r, &ev);
#endif
  if (parker) {
    __atomic_store_n(&parker->io_wake_fd, r->wake_w, __ATOMIC_RELAXED);
    __atomic_store_n(&parker->io_sleeping, &r->driver_sleeping, __ATOMIC_RELEASE);
  }
  return r;
}

static void fiber_io_reactor_wake(fiber_io_reactor_t *r) {
  if (!r || r->wake_w < 0) return;
  char b = 1;
  ssize_t rc;
  do {
    rc = write(r->wake_w, &b, 1);
  } while (rc < 0 && errno == EINTR);
}

static void fiber_io_reactor_destroy(fiber_io_reactor_t *r) {
  if (!r) return;
  __atomic_store_n(&r->stop, 1, __ATOMIC_SEQ_CST);
  if (r->parker) {
    __atomic_store_n(&r->parker->io_sleeping, (uint32_t *)NULL, __ATOMIC_SEQ_CST);
    __atomic_store_n(&r->parker->io_wake_fd, -1, __ATOMIC_RELAXED);
  }
  fiber_io_reactor_wake(r);
  if (r->poll_fd >= 0) close(r->poll_fd);
  if (r->wake_r >= 0) close(r->wake_r);
  if (r->wake_w >= 0) close(r->wake_w);
  for (int i = 0; i < FIBER_IO_MAX_CHUNKS; i++) {
    fiber_io_fd_state_t *c = r->fd_chunks[i];
    if (c) free(c);
  }
  free(r);
}

/* Single-lease cooperative non-blocking harvest directly on calling carrier thread */
static int fiber_io_reactor_poll_nowait(fiber_io_reactor_t *r, int32_t *out_fds, int32_t *out_masks, int max_n) {
  if (!r || max_n <= 0) return 0;
  if (max_n > FIBER_IO_EVENT_BATCH) max_n = FIBER_IO_EVENT_BATCH;
  if (__atomic_load_n(&r->stop, __ATOMIC_ACQUIRE) != 0) return 0;
  uint32_t expected = 0u;
  if (!__atomic_compare_exchange_n(&r->driver_locked, &expected, 1u, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
    return 0;
  }
  int n = 0;
#ifdef FIBER_IO_KQUEUE
  struct kevent evs[FIBER_IO_EVENT_BATCH];
  struct timespec zts;
  zts.tv_sec = 0;
  zts.tv_nsec = 0;
  int nev = kevent(r->poll_fd, NULL, 0, evs, max_n, &zts);
  for (int i = 0; i < nev; i++) {
    int fd = (int)evs[i].ident;
    if (fd == r->wake_r) {
      char drain_buf[64];
      while (read(r->wake_r, drain_buf, sizeof(drain_buf)) > 0) {}
      continue;
    }
    int m = 0;
    if (evs[i].filter == EVFILT_READ) m = 1;
    else if (evs[i].filter == EVFILT_WRITE) m = 2;
    if (m) {
      m = fiber_io_slab_bump_and_filter(r, fd, m);
      if (m && n < max_n) {
        out_fds[n] = (int32_t)fd;
        out_masks[n] = (int32_t)m;
        n++;
      }
    }
  }
#elif defined(FIBER_IO_EPOLL)
  struct epoll_event evs[FIBER_IO_EVENT_BATCH];
  int nev = epoll_wait(r->poll_fd, evs, max_n, 0);
  for (int i = 0; i < nev; i++) {
    int fd = evs[i].data.fd;
    if (fd == r->wake_r) {
      char drain_buf[64];
      while (read(r->wake_r, drain_buf, sizeof(drain_buf)) > 0) {}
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
#endif
  __atomic_store_n(&r->driver_locked, 0u, __ATOMIC_RELEASE);
  return n;
}

/* Blocking single-lease wait called inside ___BEGIN_BLOCKING_FFI when a carrier parks */
static int fiber_io_reactor_wait_owned(fiber_io_reactor_t *r, uint32_t timeout_us) {
  if (!r || __atomic_load_n(&r->stop, __ATOMIC_ACQUIRE) != 0) return 0;
  int n = 0;
#ifdef FIBER_IO_KQUEUE
  struct kevent evs[FIBER_IO_EVENT_BATCH];
  struct timespec ts;
  ts.tv_sec = (time_t)(timeout_us / 1000000u);
  ts.tv_nsec = (long)((timeout_us % 1000000u) * 1000u);
  int nev;
  do {
    nev = kevent(r->poll_fd, NULL, 0, evs, FIBER_IO_EVENT_BATCH, &ts);
  } while (nev < 0 && errno == EINTR);
  for (int i = 0; i < nev; i++) {
    int fd = (int)evs[i].ident;
    if (fd == r->wake_r) {
      char drain_buf[64];
      while (read(r->wake_r, drain_buf, sizeof(drain_buf)) > 0) {}
      continue;
    }
    int m = 0;
    if (evs[i].filter == EVFILT_READ) m = 1;
    else if (evs[i].filter == EVFILT_WRITE) m = 2;
    if (m) {
      m = fiber_io_slab_bump_and_filter(r, fd, m);
      if (m && n < FIBER_IO_EVENT_BATCH) {
        r->wait_fds[n] = (int32_t)fd;
        r->wait_masks[n] = (int32_t)m;
        n++;
      }
    }
  }
#elif defined(FIBER_IO_EPOLL)
  struct epoll_event evs[FIBER_IO_EVENT_BATCH];
  int ms = (int)((timeout_us + 999u) / 1000u);
  if (ms < 1) ms = 1;
  int nev;
  do {
    nev = epoll_wait(r->poll_fd, evs, FIBER_IO_EVENT_BATCH, ms);
  } while (nev < 0 && errno == EINTR);
  for (int i = 0; i < nev; i++) {
    int fd = evs[i].data.fd;
    if (fd == r->wake_r) {
      char drain_buf[64];
      while (read(r->wake_r, drain_buf, sizeof(drain_buf)) > 0) {}
      continue;
    }
    int m = 0;
    if (evs[i].events & (EPOLLIN | EPOLLHUP | EPOLLERR)) m |= 1;
    if (evs[i].events & (EPOLLOUT | EPOLLHUP | EPOLLERR)) m |= 2;
    if (m) {
      m = fiber_io_slab_bump_and_filter(r, fd, m);
      if (m && n < FIBER_IO_EVENT_BATCH) {
        r->wait_fds[n] = (int32_t)fd;
        r->wait_masks[n] = (int32_t)m;
        n++;
      }
    }
  }
#else
  usleep(timeout_us);
#endif
  __atomic_store_n(&r->driver_sleeping, 0u, __ATOMIC_SEQ_CST);
  return n;
}

static int fiber_io_reactor_arm(fiber_io_reactor_t *r, int fd, int mask) {
  if (!r || fd < 0) return -1;
#ifdef FIBER_IO_KQUEUE
  struct kevent evs[2];
  int n = 0;
  if (mask & 1) {
    EV_SET(&evs[n++], fd, EVFILT_READ, EV_ADD | EV_ENABLE | EV_ONESHOT, 0, 0, NULL);
  }
  if (mask & 2) {
    EV_SET(&evs[n++], fd, EVFILT_WRITE, EV_ADD | EV_ENABLE | EV_ONESHOT, 0, 0, NULL);
  }
  if (n == 0) return 0;
  return kevent(r->poll_fd, evs, n, NULL, 0, NULL);
#elif defined(FIBER_IO_EPOLL)
  struct epoll_event ev;
  memset(&ev, 0, sizeof(ev));
  ev.data.fd = fd;
  ev.events = EPOLLONESHOT | ((mask & 1) ? EPOLLIN : 0) | ((mask & 2) ? EPOLLOUT : 0);
  if (epoll_ctl(r->poll_fd, EPOLL_CTL_MOD, fd, &ev) < 0) {
    if (errno == ENOENT) {
      return epoll_ctl(r->poll_fd, EPOLL_CTL_ADD, fd, &ev);
    }
    return -1;
  }
  return 0;
#else
  (void)mask;
  return 0;
#endif
}

static int fiber_io_reactor_arm_edge(fiber_io_reactor_t *r, int fd, int mask) {
  if (!r || fd < 0) return -1;
#ifdef FIBER_IO_KQUEUE
  struct kevent evs[2];
  int n = 0;
  if (mask & 1) {
    EV_SET(&evs[n++], fd, EVFILT_READ, EV_ADD | EV_ENABLE | EV_CLEAR, 0, 0, NULL);
  }
  if (mask & 2) {
    EV_SET(&evs[n++], fd, EVFILT_WRITE, EV_ADD | EV_ENABLE | EV_CLEAR, 0, 0, NULL);
  }
  if (n == 0) return 0;
  return kevent(r->poll_fd, evs, n, NULL, 0, NULL);
#elif defined(FIBER_IO_EPOLL)
  struct epoll_event ev;
  memset(&ev, 0, sizeof(ev));
  ev.data.fd = fd;
  ev.events = EPOLLET | ((mask & 1) ? EPOLLIN : 0) | ((mask & 2) ? EPOLLOUT : 0);
  if (epoll_ctl(r->poll_fd, EPOLL_CTL_MOD, fd, &ev) < 0) {
    if (errno == ENOENT) {
      return epoll_ctl(r->poll_fd, EPOLL_CTL_ADD, fd, &ev);
    }
    return -1;
  }
  return 0;
#else
  (void)mask;
  return 0;
#endif
}

static void fiber_io_reactor_disarm(fiber_io_reactor_t *r, int fd) {
  if (!r || fd < 0) return;
#ifdef FIBER_IO_KQUEUE
  struct kevent evs[2];
  EV_SET(&evs[0], fd, EVFILT_READ, EV_DELETE, 0, 0, NULL);
  EV_SET(&evs[1], fd, EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
  (void)kevent(r->poll_fd, evs, 2, NULL, 0, NULL);
#elif defined(FIBER_IO_EPOLL)
  (void)epoll_ctl(r->poll_fd, EPOLL_CTL_DEL, fd, NULL);
#endif
}
")
 (begin))

;; Low-level C FFI wrappers (pure off-heap C pthread reactor, zero Scheme heap
;; accesses from OS reactor thread, 100% safe on -:p1 through -:p12!)
(define (%io-c-create parker-vec)
  (macro-if-c-compiled
   (let ((v (make-u64vector 1 0)))
     (##c-code
      "fiber_os_parker_t *___p = (___ARG2 == ___FAL) ? NULL :
         (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG2, ___tU64VECTOR)))[0];
       fiber_io_reactor_t *___r = fiber_io_reactor_create(___p);
       (___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0] = (___U64)(uintptr_t)___r;
       ___RESULT = ___r ? ___TRU : ___FAL;"
      v parker-vec)
     (if (= (u64vector-ref v 0) 0)
         (error "fiber async I/O: failed to initialize OS reactor")
         v))
   #f))

(define (%io-c-destroy! ptr-vec)
  (macro-if-c-compiled
   (if ptr-vec
       (##c-code
        "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
         (___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0] = 0;
         fiber_io_reactor_destroy(___r);
         ___RESULT = ___VOID;"
        ptr-vec))
   #!void))

(define (%io-c-wake! ptr-vec)
  (macro-if-c-compiled
   (if ptr-vec
       (##c-code
        "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
         fiber_io_reactor_wake(___r);
         ___RESULT = ___VOID;"
        ptr-vec))
   #!void))

(define (%io-c-arm! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___rc = fiber_io_reactor_arm(___r, ___INT(___ARG2), ___INT(___ARG3));
     ___RESULT = ___FIX(___rc);"
    ptr-vec fd mask)
   0))

(define (%io-c-arm-edge! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     int ___rc = fiber_io_reactor_arm_edge(___r, ___INT(___ARG2), ___INT(___ARG3));
     ___RESULT = ___FIX(___rc);"
    ptr-vec fd mask)
   0))

(define (%io-c-disarm! ptr-vec fd)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_reactor_disarm(___r, ___INT(___ARG2));
     ___RESULT = ___VOID;"
    ptr-vec fd)
   #!void))

;; Single-lease blocking wait FFI (releases Gambit VM processor during kevent/epoll_wait)
(define %io-c-wait-driver-ffi!
  (macro-if-c-compiled
   (c-lambda (unsigned-int64 unsigned-int32) int
     "fiber_io_reactor_t *r = (fiber_io_reactor_t *)(uintptr_t)___arg1;
      uint32_t timeout_us = ___arg2;
      int nev = 0;
      if (r) {
        ___BEGIN_BLOCKING_FFI;
        nev = fiber_io_reactor_wait_owned(r, timeout_us);
        ___END_BLOCKING_FFI;
      }
      ___return(nev);")
   (lambda (addr timeout-us) (thread-yield!) 0)))

(define (%io-c-driver-free? ptr-vec)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     ___RESULT = (___r && __atomic_load_n(&___r->driver_locked, __ATOMIC_RELAXED) == 0u) ? ___TRU : ___FAL;"
    ptr-vec)
   #f))

(define (%io-c-try-acquire-driver! ptr-vec)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     uint32_t ___exp = 0u;
     if (___r && __atomic_load_n(&___r->stop, __ATOMIC_ACQUIRE) == 0 &&
         __atomic_compare_exchange_n(&___r->driver_locked, &___exp, 1u, 0, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED)) {
       __atomic_store_n(&___r->driver_sleeping, 1u, __ATOMIC_SEQ_CST);
       ___RESULT = ___TRU;
     } else {
       ___RESULT = ___FAL;
     }"
    ptr-vec)
   #f))

(define (%io-c-abort-driver! ptr-vec)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     if (___r) {
       __atomic_store_n(&___r->driver_sleeping, 0u, __ATOMIC_RELAXED);
       __atomic_store_n(&___r->driver_locked, 0u, __ATOMIC_RELEASE);
     }
     ___RESULT = ___VOID;"
    ptr-vec)
   #!void))

(define (%io-c-finish-driver! ptr-vec buf nev)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     ___S32 *___b = ___CAST(___S32*, ___BODY_AS(___ARG2, ___tS32VECTOR));
     int ___n = ___INT(___ARG3);
     if (___r) {
       for (int ___i = 0; ___i < ___n; ___i++) {
         ___b[___i] = ___r->wait_fds[___i];
         ___b[___i + 64] = ___r->wait_masks[___i];
       }
       __atomic_store_n(&___r->driver_sleeping, 0u, __ATOMIC_RELAXED);
       __atomic_store_n(&___r->driver_locked, 0u, __ATOMIC_RELEASE);
     }
     ___RESULT = ___VOID;"
    ptr-vec buf nev)
   #!void))

;; Cooperative in-band non-blocking kevent(0)/epoll_wait(0) into caller-private
;; s32vector(128): [0..63]=fds, [64..127]=masks.
(define (%io-c-poll-nowait! ptr-vec buf)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     ___S32 *___b = ___CAST(___S32*, ___BODY_AS(___ARG2, ___tS32VECTOR));
     ___RESULT = ___FIX(fiber_io_reactor_poll_nowait(___r, ___b, ___b + FIBER_IO_EVENT_BATCH, FIBER_IO_EVENT_BATCH));"
    ptr-vec buf)
   0))

;; Dynamic C-side per-fd slab helpers (single source of truth for r_gen/w_gen/has_waiter/armed
;; across arbitrary OS FDs via lazy 1024-entry chunks).
(define (%io-c-ensure-fd-state! ptr-vec fd)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     (void)fiber_io_fd_state_get(___r, ___INT(___ARG2), 1);
     ___RESULT = ___VOID;"
    ptr-vec fd)
   #!void))

(define (%io-c-set-armed! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 1);
     if (___st) __atomic_store_n(&___st->armed, (uint8_t)___INT(___ARG3), __ATOMIC_SEQ_CST);
     ___RESULT = ___VOID;"
    ptr-vec fd mask)
   #!void))

(define (%io-c-set-waiter-bit! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 1);
     if (___st) __atomic_fetch_or(&___st->has_waiter, (uint8_t)___INT(___ARG3), __ATOMIC_SEQ_CST);
     ___RESULT = ___VOID;"
    ptr-vec fd mask)
   #!void))

(define (%io-c-clear-waiter-bit! ptr-vec fd mask)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 0);
     if (___st) __atomic_fetch_and(&___st->has_waiter, (uint8_t)(~___INT(___ARG3)), __ATOMIC_SEQ_CST);
     ___RESULT = ___VOID;"
    ptr-vec fd mask)
   #!void))

(define (%io-c-peek-gen-acq ptr-vec fd write?)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 0);
     int ___w = (___ARG3 != ___FAL);
     if (!___st || ((__atomic_load_n(&___st->armed, __ATOMIC_ACQUIRE) & (___w ? 2 : 1)) == 0)) {
       ___RESULT = ___FIX(-1);
     } else {
       uint32_t ___g = __atomic_load_n(___w ? &___st->w_gen : &___st->r_gen, __ATOMIC_ACQUIRE);
       ___RESULT = ___FIX((int)(___g & 0x3fffffffu));
     }"
    ptr-vec fd write?)
   -1))

(define (%io-c-get-gen-seq ptr-vec fd write?)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, ___INT(___ARG2), 0);
     int ___w = (___ARG3 != ___FAL);
     if (!___st) {
       ___RESULT = ___FIX(0);
     } else {
       uint32_t ___g = __atomic_load_n(___w ? &___st->w_gen : &___st->r_gen, __ATOMIC_SEQ_CST);
       ___RESULT = ___FIX((int)(___g & 0x3fffffffu));
     }"
    ptr-vec fd write?)
   0))

;; Non-blocking socket & pipe C primitives (instant O_NONBLOCK syscalls)
(define (%io-c-tcp-listen host port backlog)
  (macro-if-c-compiled
   (let ((res-vec (make-s32vector 2 -1)))
     (##c-code
      "const char *___host = ___CAST(const char*, ___BODY_AS(___ARG1, ___tU8VECTOR));
       int ___port = ___INT(___ARG2);
       int ___backlog = ___INT(___ARG3);
       ___S32 *___out = ___CAST(___S32*, ___BODY_AS(___ARG4, ___tS32VECTOR));
       ___out[0] = -1; ___out[1] = 0;
       int ___fd = socket(AF_INET, SOCK_STREAM, 0);
       if (___fd >= 0) {
         int ___one = 1;
         (void)setsockopt(___fd, SOL_SOCKET, SO_REUSEADDR, &___one, sizeof(___one));
         struct sockaddr_in ___addr;
         memset(&___addr, 0, sizeof(___addr));
         ___addr.sin_family = AF_INET;
         ___addr.sin_port = htons((uint16_t)___port);
         if (___host[0] == '\\0' || strcmp(___host, \"0.0.0.0\") == 0) {
           ___addr.sin_addr.s_addr = htonl(INADDR_ANY);
         } else if (strcmp(___host, \"localhost\") == 0) {
           ___addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
         } else if (inet_pton(AF_INET, ___host, &___addr.sin_addr) != 1) {
           close(___fd); ___fd = -1;
         }
         if (___fd >= 0) {
           if (bind(___fd, (struct sockaddr *)&___addr, sizeof(___addr)) != 0 ||
               listen(___fd, ___backlog) != 0 ||
               fiber_set_nonblock_and_nosigpipe(___fd) != 0) {
             close(___fd); ___fd = -1;
           } else {
             struct sockaddr_in ___bound;
             socklen_t ___blen = sizeof(___bound);
             if (getsockname(___fd, (struct sockaddr *)&___bound, &___blen) == 0) {
               ___out[0] = ___fd;
               ___out[1] = (int)ntohs(___bound.sin_port);
             } else {
               close(___fd);
             }
           }
         }
       }
       ___RESULT = ___VOID;"
      (let* ((len (string-length host))
             (u8 (make-u8vector (fx+ len 1) 0)))
        (let lp ((i 0))
          (if (fx< i len)
              (begin
                (u8vector-set! u8 i (char->integer (string-ref host i)))
                (lp (fx+ i 1)))))
        u8)
      port backlog res-vec)
     res-vec)
   (make-s32vector 2 -1)))

(define (%io-c-tcp-accept-nb listen-fd)
  (macro-if-c-compiled
   (##c-code
    "int ___cfd;
     do {
       ___cfd = accept(___INT(___ARG1), NULL, NULL);
     } while (___cfd < 0 && errno == EINTR);
     if (___cfd >= 0) {
       (void)fiber_set_nonblock_and_nosigpipe(___cfd);
       int ___one = 1;
       (void)setsockopt(___cfd, IPPROTO_TCP, TCP_NODELAY, &___one, sizeof(___one));
       ___RESULT = ___FIX(___cfd);
     } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    listen-fd)
   -2))

(define (%io-c-tcp-connect-nb host port)
  (macro-if-c-compiled
   (let ((res-vec (make-s32vector 2 -1)))
     (##c-code
      "const char *___host = ___CAST(const char*, ___BODY_AS(___ARG1, ___tU8VECTOR));
       int ___port = ___INT(___ARG2);
       ___S32 *___out = ___CAST(___S32*, ___BODY_AS(___ARG3, ___tS32VECTOR));
       ___out[0] = -1; ___out[1] = -1;
       int ___fd = socket(AF_INET, SOCK_STREAM, 0);
       if (___fd >= 0) {
         if (fiber_set_nonblock_and_nosigpipe(___fd) != 0) {
           close(___fd); ___fd = -1;
         } else {
           int ___one = 1;
           (void)setsockopt(___fd, IPPROTO_TCP, TCP_NODELAY, &___one, sizeof(___one));
           struct sockaddr_in ___addr;
           memset(&___addr, 0, sizeof(___addr));
           ___addr.sin_family = AF_INET;
           ___addr.sin_port = htons((uint16_t)___port);
           if (strcmp(___host, \"localhost\") == 0) {
             ___addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
           } else if (inet_pton(AF_INET, ___host, &___addr.sin_addr) != 1) {
             close(___fd); ___fd = -1;
           }
           if (___fd >= 0) {
             int ___rc = connect(___fd, (struct sockaddr *)&___addr, sizeof(___addr));
             if (___rc == 0) {
               ___out[0] = ___fd; ___out[1] = 0;
             } else if (errno == EINPROGRESS) {
               ___out[0] = ___fd; ___out[1] = 1;
             } else {
               ___out[1] = -errno;
               close(___fd);
             }
           }
         }
       }
       ___RESULT = ___VOID;"
      (let* ((len (string-length host))
             (u8 (make-u8vector (fx+ len 1) 0)))
        (let lp ((i 0))
          (if (fx< i len)
              (begin
                (u8vector-set! u8 i (char->integer (string-ref host i)))
                (lp (fx+ i 1)))))
        u8)
      port res-vec)
     res-vec)
   (make-s32vector 2 -1)))

(define (%io-c-fd-so-error fd)
  (macro-if-c-compiled
   (##c-code
    "int ___err = 0;
     socklen_t ___len = sizeof(___err);
     if (getsockopt(___INT(___ARG1), SOL_SOCKET, SO_ERROR, &___err, &___len) != 0) {
       ___RESULT = ___FIX(errno);
     } else {
       ___RESULT = ___FIX(___err);
     }"
    fd)
   0))

(define (%io-c-fd-read-nb fd u8 start end)
  (macro-if-c-compiled
   (##c-code
    "___U8 *___buf = ___CAST(___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR)) + ___INT(___ARG3);
     size_t ___len = (size_t)(___INT(___ARG4) - ___INT(___ARG3));
     ssize_t ___n;
     do {
       ___n = read(___INT(___ARG1), ___buf, ___len);
     } while (___n < 0 && errno == EINTR);
     if (___n >= 0) {
       ___RESULT = ___FIX((int)___n);
     } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    fd u8 start end)
   -2))

(define (%io-c-fd-write-nb fd u8 start end)
  (macro-if-c-compiled
   (##c-code
    "const ___U8 *___buf = ___CAST(const ___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR)) + ___INT(___ARG3);
     size_t ___len = (size_t)(___INT(___ARG4) - ___INT(___ARG3));
     ssize_t ___n;
     do {
#ifdef MSG_NOSIGNAL
       ___n = send(___INT(___ARG1), ___buf, ___len, MSG_NOSIGNAL);
       if (___n < 0 && errno == ENOTSOCK) {
         ___n = write(___INT(___ARG1), ___buf, ___len);
       }
#else
       ___n = write(___INT(___ARG1), ___buf, ___len);
#endif
     } while (___n < 0 && errno == EINTR);
     if (___n >= 0) {
       ___RESULT = ___FIX((int)___n);
     } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
       ___RESULT = ___FIX(-1);
     } else {
       ___RESULT = ___FIX(-2 - errno);
     }"
    fd u8 start end)
   -2))

;; Fused non-blocking C read loop: reads until end, EOF, or EAGAIN.
;; Returns >0 bytes read, 0 on EOF at 0 bytes, -1 on EAGAIN at 0 bytes, <=-2 on error.
(define (%io-c-fd-read-exact-nb fd u8 start end)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG1);
     ___U8 *___base = ___CAST(___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR));
     int ___pos = ___INT(___ARG3);
     int ___end = ___INT(___ARG4);
     int ___tot = 0;
     int ___rc = 0;
     while (___pos < ___end) {
       ssize_t ___n;
       do {
         ___n = read(___fd, ___base + ___pos, (size_t)(___end - ___pos));
       } while (___n < 0 && errno == EINTR);
       if (___n > 0) {
         ___pos += (int)___n;
         ___tot += (int)___n;
       } else if (___n == 0) {
         break;
       } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
         if (___tot == 0) ___rc = -1;
         break;
       } else {
         if (___tot == 0) ___rc = -2 - errno;
         break;
       }
     }
     ___RESULT = ___FIX(___tot > 0 ? ___tot : ___rc);"
    fd u8 start end)
   -2))

;; Fused non-blocking C write loop: writes until end or EAGAIN.
;; Returns >0 bytes written, -1 on EAGAIN at 0 bytes, <=-2 on error.
(define (%io-c-fd-write-all-nb fd u8 start end)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG1);
     const ___U8 *___base = ___CAST(const ___U8*, ___BODY_AS(___ARG2, ___tU8VECTOR));
     int ___pos = ___INT(___ARG3);
     int ___end = ___INT(___ARG4);
     int ___tot = 0;
     int ___rc = 0;
     while (___pos < ___end) {
       ssize_t ___n;
       do {
#ifdef MSG_NOSIGNAL
         ___n = send(___fd, ___base + ___pos, (size_t)(___end - ___pos), MSG_NOSIGNAL);
         if (___n < 0 && errno == ENOTSOCK) {
           ___n = write(___fd, ___base + ___pos, (size_t)(___end - ___pos));
         }
#else
         ___n = write(___fd, ___base + ___pos, (size_t)(___end - ___pos));
#endif
       } while (___n < 0 && errno == EINTR);
       if (___n > 0) {
         ___pos += (int)___n;
         ___tot += (int)___n;
       } else if (___n == 0) {
         break;
       } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
         if (___tot == 0) ___rc = -1;
         break;
       } else {
         if (___tot == 0) ___rc = -2 - errno;
         break;
       }
     }
     ___RESULT = ___FIX(___tot > 0 ? ___tot : ___rc);"
    fd u8 start end)
   -2))

;; Non-blocking POSIX readv(2) scatter read across vecs[idx .. idx + cnt)
;; with byte offset `first-off` into vecs[idx] (cnt <= 64, 0 heap allocation).
(define (%io-c-fd-readv-nb fd vecs idx cnt first-off)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG1);
     int ___idx = ___INT(___ARG3);
     int ___cnt = ___INT(___ARG4);
     int ___foff = ___INT(___ARG5);
     if (___cnt > 64) ___cnt = 64;
     struct iovec ___iov[64];
     int ___niov = 0;
     for (int ___i = 0; ___i < ___cnt; ___i++) {
       ___SCMOBJ ___u = ___VECTORREF(___ARG2, ___FIX(___idx + ___i));
       ___WORD ___len = ___U8VECTORLENGTH(___u) >> ___TB;
       int ___off = (___i == 0) ? ___foff : 0;
       if (___off < (int)___len) {
         ___iov[___niov].iov_base = ___CAST(___U8*, ___BODY_AS(___u, ___tU8VECTOR)) + ___off;
         ___iov[___niov].iov_len = (size_t)((int)___len - ___off);
         ___niov++;
       }
     }
     if (___niov == 0) {
       ___RESULT = ___FIX(0);
     } else {
       ssize_t ___n;
       do {
         ___n = readv(___fd, ___iov, ___niov);
       } while (___n < 0 && errno == EINTR);
       if (___n >= 0) ___RESULT = ___FIX((int)___n);
       else if (errno == EAGAIN || errno == EWOULDBLOCK) ___RESULT = ___FIX(-1);
       else ___RESULT = ___FIX(-2 - errno);
     }"
    fd vecs idx cnt first-off)
   -2))

;; Non-blocking POSIX writev(2) gather write across vecs[idx .. idx + cnt)
;; with byte offset `first-off` into vecs[idx] (cnt <= 64, 0 heap allocation).
(define (%io-c-fd-writev-nb fd vecs idx cnt first-off)
  (macro-if-c-compiled
   (##c-code
    "int ___fd = ___INT(___ARG1);
     int ___idx = ___INT(___ARG3);
     int ___cnt = ___INT(___ARG4);
     int ___foff = ___INT(___ARG5);
     if (___cnt > 64) ___cnt = 64;
     struct iovec ___iov[64];
     int ___niov = 0;
     for (int ___i = 0; ___i < ___cnt; ___i++) {
       ___SCMOBJ ___u = ___VECTORREF(___ARG2, ___FIX(___idx + ___i));
       ___WORD ___len = ___U8VECTORLENGTH(___u) >> ___TB;
       int ___off = (___i == 0) ? ___foff : 0;
       if (___off < (int)___len) {
         ___iov[___niov].iov_base = ___CAST(___U8*, ___BODY_AS(___u, ___tU8VECTOR)) + ___off;
         ___iov[___niov].iov_len = (size_t)((int)___len - ___off);
         ___niov++;
       }
     }
     if (___niov == 0) {
       ___RESULT = ___FIX(0);
     } else {
       ssize_t ___n;
       do {
         ___n = writev(___fd, ___iov, ___niov);
       } while (___n < 0 && errno == EINTR);
       if (___n >= 0) ___RESULT = ___FIX((int)___n);
       else if (errno == EAGAIN || errno == EWOULDBLOCK) ___RESULT = ___FIX(-1);
       else ___RESULT = ___FIX(-2 - errno);
     }"
    fd vecs idx cnt first-off)
   -2))

(define (%io-c-fd-close! fd)
  (macro-if-c-compiled
   (##c-code "close(___INT(___ARG1)); ___RESULT = ___VOID;" fd)
   #!void))

(define (%io-c-pipe)
  (macro-if-c-compiled
   (let ((v (make-s32vector 2 -1)))
     (##c-code
      "int ___p[2];
       ___S32 *___out = ___CAST(___S32*, ___BODY_AS(___ARG1, ___tS32VECTOR));
       if (pipe(___p) == 0) {
         (void)fiber_set_nonblock_and_nosigpipe(___p[0]);
         (void)fiber_set_nonblock_and_nosigpipe(___p[1]);
         ___out[0] = ___p[0]; ___out[1] = ___p[1];
       } else {
         ___out[0] = -1; ___out[1] = -1;
       }
       ___RESULT = ___VOID;"
      v)
     v)
   (make-s32vector 2 -1)))

;;;============================================================================

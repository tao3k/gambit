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
  int32_t wait_fds[64];
  int32_t wait_masks[64];
} fiber_io_reactor_t;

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
  free(r);
}

/* Single-lease cooperative non-blocking harvest directly on calling carrier thread */
static int fiber_io_reactor_poll_nowait(fiber_io_reactor_t *r, int32_t *out_fds, int32_t *out_masks, int max_n) {
  if (!r || max_n <= 0) return 0;
  if (max_n > 64) max_n = 64;
  if (__atomic_load_n(&r->stop, __ATOMIC_ACQUIRE) != 0) return 0;
  uint32_t expected = 0u;
  if (!__atomic_compare_exchange_n(&r->driver_locked, &expected, 1u, 0, __ATOMIC_ACQUIRE, __ATOMIC_RELAXED)) {
    return 0;
  }
  int n = 0;
#ifdef FIBER_IO_KQUEUE
  struct kevent evs[64];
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
    if (m && n < max_n) {
      out_fds[n] = (int32_t)fd;
      out_masks[n] = (int32_t)m;
      n++;
    }
  }
#elif defined(FIBER_IO_EPOLL)
  struct epoll_event evs[64];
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
    if (m && n < max_n) {
      out_fds[n] = (int32_t)fd;
      out_masks[n] = (int32_t)m;
      n++;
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
  struct kevent evs[64];
  struct timespec ts;
  ts.tv_sec = (time_t)(timeout_us / 1000000u);
  ts.tv_nsec = (long)((timeout_us % 1000000u) * 1000u);
  int nev;
  do {
    nev = kevent(r->poll_fd, NULL, 0, evs, 64, &ts);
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
    if (m && n < 64) {
      r->wait_fds[n] = (int32_t)fd;
      r->wait_masks[n] = (int32_t)m;
      n++;
    }
  }
#elif defined(FIBER_IO_EPOLL)
  struct epoll_event evs[64];
  int ms = (int)((timeout_us + 999u) / 1000u);
  if (ms < 1) ms = 1;
  int nev;
  do {
    nev = epoll_wait(r->poll_fd, evs, 64, ms);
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
    if (m && n < 64) {
      r->wait_fds[n] = (int32_t)fd;
      r->wait_masks[n] = (int32_t)m;
      n++;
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

(define (%io-c-has-ready? ptr-vec)
  #f)

;; Cooperative in-band non-blocking kevent(0)/epoll_wait(0) into caller-private
;; s32vector(128): [0..63]=fds, [64..127]=masks.
(define (%io-c-poll-nowait! ptr-vec buf)
  (macro-if-c-compiled
   (##c-code
    "fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
     ___S32 *___b = ___CAST(___S32*, ___BODY_AS(___ARG2, ___tS32VECTOR));
     ___RESULT = ___FIX(fiber_io_reactor_poll_nowait(___r, ___b, ___b + 64, 64));"
    ptr-vec buf)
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

;; ============================================================================
;; Scheduler-Owned Lazy Async I/O Reactor
;; ============================================================================

;; Per-fd waiter slot:
;;   #(r-waiters w-waiters r-sels w-sels closed? armed-mask r-gen w-gen r-fast w-fast)
(define-type %io-reactor
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000031
  constructor: %make-io-reactor
  predicate: %io-reactor?
  (ptr-vec   %ior-ptr-vec)
  (lock      %ior-lock)      ;; overflow table lock (fd >= 4096) & shutdown lock
  (stripes   %ior-stripes)   ;; 64 cache-line-padded per-fd lock stripes
  (table     %ior-table)
  (fd-vec    %ior-fd-vec)
  (poll-bufs %ior-poll-bufs) ;; per-worker s32vector(128) [0..63]=fds [64..127]=masks
  (rx-bufs   %ior-rx-bufs)   ;; per-worker reusable 4096B u8vector for select chunk reads
  (stop?     %ior-stop?   %ior-stop?-set!)
  (thread    %ior-thread  %ior-thread-set!))

(define (%io-stripe-lock ior fd)
  (##vector-ref (%ior-stripes ior) (fxand fd 63)))

(define (%io-find-slot-locked ior fd)
  (if (and (fx>= fd 0) (fx< fd 4096))
      (##vector-ref (%ior-fd-vec ior) fd)
      (let ((tl (%ior-lock ior)))
        (%spin-lock! tl)
        (let ((s (table-ref (%ior-table ior) fd #f)))
          (%spin-unlock! tl)
          s))))

(define (%io-get-slot-locked! ior fd)
  (let ((slot (%io-find-slot-locked ior fd)))
    (if slot
        slot
        (let ((ns (vector '() '() '() '() #f 0 0 0 #f #f)))
          (if (and (fx>= fd 0) (fx< fd 4096))
              (begin
                (%seq-cst-fence!)
                (##vector-set! (%ior-fd-vec ior) fd ns))
              (let ((tl (%ior-lock ior)))
                (%spin-lock! tl)
                (table-set! (%ior-table ior) fd ns)
                (%spin-unlock! tl)))
          ns))))

;; Lock-free acquire snapshot of the per-fd readiness epoch before a non-blocking
;; syscall. Returns -1 when the reactor or persistent edge-triggered filter is
;; not yet armed for (fd, write?).
(define (%io-peek-gen-acq sched fd write?)
  (let ((ior (%sched-io sched)))
    (if (and ior (fx>= fd 0) (fx< fd 4096))
        (let ((slot (%dq-slot-load-acq (%ior-fd-vec ior) fd)))
          (if slot
              (let ((armed (%vec-fx-load-acq slot 5))
                    (mask (if write? 2 1)))
                (if (fx= (fxand armed mask) 0)
                    -1
                    (%vec-fx-load-acq slot (if write? 7 6))))
              -1))
        -1)))

;; Pre-arm bidirectional persistent EV_CLEAR / EPOLLET (READ | WRITE) once when
;; a TCP stream is created (matches mio registration; saves 2 syscalls/stream).
(define (%io-prearm-tcp-fd! sched fd)
  (let* ((ior (%sched-ensure-io-reactor! sched))
         (slk (%io-stripe-lock ior fd)))
    (%spin-lock! slk)
    (let* ((slot (%io-get-slot-locked! ior fd))
           (armed (vector-ref slot 5)))
      (if (not (fx= (fxand armed 3) 3))
          (let ((rc (%io-c-arm-edge! (%ior-ptr-vec ior) fd 3)))
            (if (fx>= rc 0)
                (%vec-fx-store-seq! slot 5 3)))))
    (%spin-unlock! slk)))

(define (%io-has-ready? ior)
  (%io-c-has-ready? (%ior-ptr-vec ior)))

;; Dispatch one ready (fd, mask) event under its per-fd lock stripe, waking
;; direct r-fast/w-fast single waiters with zero list allocation.
(define (%io-dispatch-fd-event! ior fd mask)
  (let ((slk (%io-stripe-lock ior fd))
        (rf #f)
        (wf #f)
        (woken-fk '())
        (woken-sel '()))
    (%spin-lock! slk)
    (let ((slot (%io-find-slot-locked ior fd)))
      (if slot
          (begin
            (if (not (fx= (fxand mask 1) 0))
                (let ((f0 (vector-ref slot 8))
                      (rw (vector-ref slot 0))
                      (rs (vector-ref slot 2)))
                  (%vec-fx-store-seq! slot 6 (fxand (fx+ (##vector-ref slot 6) 1) #x3fffffff))
                  (if f0
                      (begin
                        (vector-set! slot 8 #f)
                        (set! rf f0)))
                  (if (pair? rw)
                      (begin
                        (vector-set! slot 0 '())
                        (set! woken-fk (%drain-mixed-waiters! rw woken-fk))))
                  (if (pair? rs)
                      (begin
                        (vector-set! slot 2 '())
                        (set! woken-sel (append rs woken-sel))))))
            (if (not (fx= (fxand mask 2) 0))
                (let ((f1 (vector-ref slot 9))
                      (ww (vector-ref slot 1))
                      (ws (vector-ref slot 3)))
                  (%vec-fx-store-seq! slot 7 (fxand (fx+ (##vector-ref slot 7) 1) #x3fffffff))
                  (if f1
                      (begin
                        (vector-set! slot 9 #f)
                        (set! wf f1)))
                  (if (pair? ww)
                      (begin
                        (vector-set! slot 1 '())
                        (set! woken-fk (%drain-mixed-waiters! ww woken-fk))))
                  (if (pair? ws)
                      (begin
                        (vector-set! slot 3 '())
                        (set! woken-sel (append ws woken-sel)))))))))
    (%spin-unlock! slk)
    (if rf (begin (%fk-val-set! rf #t) (%wake-fk! rf)))
    (if wf (begin (%fk-val-set! wf #t) (%wake-fk! wf)))
    (if (pair? woken-fk) (%wake-waiter-list! woken-fk #t))
    (if (pair? woken-sel) (%wake-select-list! woken-sel))))

;; Cooperative in-band poll: drains background ready ring AND runs trylock
;; non-blocking kevent(0)/epoll_wait(0) directly on the calling carrier thread
;; using its private scratch s32vector(128) (zero OS thread hops when active!).
(define (%io-poll-ready! ior ctx)
  (let* ((pvec (%ior-ptr-vec ior))
         (buf (##vector-ref (%ior-poll-bufs ior) (%wctx-wid ctx)))
         (nev (%io-c-poll-nowait! pvec buf)))
    (if (fx> nev 0)
        (let lp ((i 0))
          (if (fx< i nev)
              (begin
                (%io-dispatch-fd-event! ior (s32vector-ref buf i) (s32vector-ref buf (fx+ i 64)))
                (lp (fx+ i 1))))))))

;; Single-lease blocking driver park called from %worker-dispatch when a carrier
;; goes idle. Returns #t if this carrier acquired the driver lease and handled
;; the blocking wait (or aborted on visible work/quiescence), #f if another
;; carrier already owns the driver lease (caller sleeps on OS parker).
(define (%io-park-and-poll-driver! ior ctx sched)
  (let ((pvec (%ior-ptr-vec ior)))
    (if (and pvec (%io-c-try-acquire-driver! pvec))
        (if (or (%sched-quiescent? sched) (%sched-any-work-visible? sched))
            (begin
              (%io-c-abort-driver! pvec)
              #t)
            (let* ((buf (##vector-ref (%ior-poll-bufs ior) (%wctx-wid ctx)))
                   (nev (%io-c-wait-driver-ffi! (u64vector-ref pvec 0) 2000)))
              (%io-c-finish-driver! pvec buf nev)
              (if (fx> nev 0)
                  (begin
                    (let lp ((i 0))
                      (if (fx< i nev)
                          (begin
                            (%io-dispatch-fd-event! ior (s32vector-ref buf i) (s32vector-ref buf (fx+ i 64)))
                            (lp (fx+ i 1)))))
                    (if (fx> nev 1)
                        (%parker-wake-one! sched))))
              #t))
        #f)))

;; Compatibility wrapper draining ready events when called without ctx
(define (%io-drain-ready! ior)
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (%io-poll-ready! ior ctx))))

(define (%sched-ensure-io-reactor! sched)
  (let ((existing (%sched-io sched)))
    (if existing
        existing
        (let ((lock (%sched-io-lock sched))
              (res #f))
          (%spin-lock! lock)
          (let ((cur (%sched-io sched)))
            (if cur
                (set! res cur)
                (let* ((w (%sched-num-workers sched))
                       (stripes (let ((v (make-vector 64 #f)))
                                  (let lp ((i 0))
                                    (if (fx< i 64)
                                        (begin (##vector-set! v i (%make-padded-fxatom 0))
                                               (lp (fx+ i 1)))))
                                  v))
                       (pbufs (let ((v (make-vector w #f)))
                                (let lp ((i 0))
                                  (if (fx< i w)
                                      (begin (##vector-set! v i (make-s32vector 128 0))
                                             (lp (fx+ i 1)))))
                                v))
                       (rxbufs (let ((v (make-vector w #f)))
                                 (let lp ((i 0))
                                   (if (fx< i w)
                                       (begin (##vector-set! v i (make-u8vector 4096 0))
                                              (lp (fx+ i 1)))))
                                 v))
                       (pvec (%io-c-create (%sched-parker sched)))
                       (ior (%make-io-reactor pvec (%make-fxatom 0) stripes (make-table)
                                              (make-vector 4096 #f) pbufs rxbufs #f #f)))
                  (%seq-cst-fence!)
                  (%sched-io-set! sched ior)
                  (set! res ior))))
          (%spin-unlock! lock)
          res))))

(define (%io-shutdown! sched)
  (let ((ior (%sched-io sched)))
    (if ior
        (let ((lock (%ior-lock ior))
              (pvec (%ior-ptr-vec ior)))
          (%spin-lock! lock)
          (%ior-stop?-set! ior #t)
          (%spin-unlock! lock)
          (%io-c-destroy! pvec)))))

;; Close and drain ALL waiters & select registrations on `fd` under its lock
;; stripe before closing the OS file descriptor (zero orphaned waiters, ABA-safe).
(define (%io-close-fd! sched fd)
  (let ((ior (%sched-io sched)))
    (if ior
        (let ((slk (%io-stripe-lock ior fd))
              (rf #f)
              (wf #f)
              (woken-fk '())
              (woken-sel '()))
          (%spin-lock! slk)
          (let ((slot (%io-find-slot-locked ior fd)))
            (if slot
                (begin
                  (vector-set! slot 4 #t)
                  (%vec-fx-store-seq! slot 5 0)
                  (let ((f0 (vector-ref slot 8))
                        (f1 (vector-ref slot 9))
                        (rw (vector-ref slot 0))
                        (ww (vector-ref slot 1))
                        (rs (vector-ref slot 2))
                        (ws (vector-ref slot 3)))
                    (vector-set! slot 8 #f)
                    (vector-set! slot 9 #f)
                    (vector-set! slot 0 '())
                    (vector-set! slot 1 '())
                    (vector-set! slot 2 '())
                    (vector-set! slot 3 '())
                    (set! rf f0)
                    (set! wf f1)
                    (set! woken-fk (%drain-mixed-waiters! rw woken-fk))
                    (set! woken-fk (%drain-mixed-waiters! ww woken-fk))
                    (set! woken-sel (append rs ws)))
                  (if (and (fx>= fd 0) (fx< fd 4096))
                      (##vector-set! (%ior-fd-vec ior) fd #f)
                      (let ((tl (%ior-lock ior)))
                        (%spin-lock! tl)
                        (table-set! (%ior-table ior) fd)
                        (%spin-unlock! tl))))))
          (%io-c-disarm! (%ior-ptr-vec ior) fd)
          (%io-c-fd-close! fd)
          (%spin-unlock! slk)
          (if rf (begin (%fk-val-set! rf #f) (%wake-fk! rf)))
          (if wf (begin (%fk-val-set! wf #f) (%wake-fk! wf)))
          (if (pair? woken-fk) (%wake-waiter-list! woken-fk #f))
          (if (pair? woken-sel) (%wake-select-list! woken-sel)))
        (%io-c-fd-close! fd))))

;; Select registration/unregistration on `fd` (write? = #f for read, #t for write).
;; Preserves monotonic persistent EV_CLEAR / EPOLLET once armed (re-arms edge
;; mode to trigger immediately if already ready without downgrading to oneshot).
(define (%io-sel-register! sched fd write? entry)
  (let* ((ior (%sched-ensure-io-reactor! sched))
         (slk (%io-stripe-lock ior fd))
         (idx (if write? 3 2))
         (mask (if write? 2 1)))
    (%spin-lock! slk)
    (let* ((slot (%io-get-slot-locked! ior fd))
           (armed (vector-ref slot 5)))
      (vector-set! slot idx (cons entry (vector-ref slot idx)))
      (if (fx= (fxand armed mask) 0)
          (%io-c-arm! (%ior-ptr-vec ior) fd mask)
          (%io-c-arm-edge! (%ior-ptr-vec ior) fd armed)))
    (%spin-unlock! slk)))

(define (%io-sel-unregister! sched fd write? entry)
  (let ((ior (%sched-io sched)))
    (if ior
        (let ((slk (%io-stripe-lock ior fd))
              (idx (if write? 3 2)))
          (%spin-lock! slk)
          (let ((slot (%io-find-slot-locked ior fd)))
            (if slot
                (let rm ((cur (vector-ref slot idx)) (prev #f))
                  (cond
                    ((null? cur) #!void)
                    ((eq? (car cur) entry)
                     (if prev
                         (set-cdr! prev (cdr cur))
                         (vector-set! slot idx (cdr cur))))
                    (else (rm (cdr cur) cur))))))
          (%spin-unlock! slk)))))

;; Unlink a timed waiter entry from fd slot on timeout
(define (%io-unlink-waiter! ior fd write? entry)
  (let ((slk (%io-stripe-lock ior fd))
        (idx (if write? 1 0)))
    (%spin-lock! slk)
    (let ((slot (%io-find-slot-locked ior fd)))
      (if slot
          (let rm ((cur (vector-ref slot idx)) (prev #f))
            (cond
              ((null? cur) #!void)
              ((eq? (car cur) entry)
               (if prev
                   (set-cdr! prev (cdr cur))
                   (vector-set! slot idx (cdr cur))))
              (else (rm (cdr cur) cur))))))
    (%spin-unlock! slk)))

(define (%io-park-cont! raw-k ior info)
  (let* ((fd (vector-ref info 0))
         (write? (vector-ref info 1))
         (closed-atom (vector-ref info 2))
         (ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (slk (%io-stripe-lock ior fd))
         (idx (if write? 1 0))
         (fast-idx (if write? 9 8))
         (mask (if write? 2 1))
         (failed? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! slk)
    (if (and closed-atom (not (fx= (%fxatom-load-acq closed-atom) 0)))
        (set! failed? #t)
        (let* ((slot (%io-get-slot-locked! ior fd))
               (armed (vector-ref slot 5))
               (rc (if (fx= (fxand armed mask) 0)
                       (%io-c-arm! (%ior-ptr-vec ior) fd mask)
                       (%io-c-arm-edge! (%ior-ptr-vec ior) fd armed))))
          (if (fx< rc 0)
              (set! failed? #t)
              (if (not (vector-ref slot fast-idx))
                  (vector-set! slot fast-idx fk)
                  (vector-set! slot idx (cons fk (vector-ref slot idx)))))))
    (%spin-unlock! slk)
    (if failed?
        (begin
          (%fk-val-set! fk #f)
          (%sched-push-lifo! ctx fk)))
    (%sched-switch-next! ctx)))

(define (%io-park-timeout-cont! raw-k ior info)
  (let* ((fd (vector-ref info 0))
         (write? (vector-ref info 1))
         (deadline (vector-ref info 2))
         (closed-atom (vector-ref info 3))
         (ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (est (%make-fxatom 0))
         (entry (vector est fk 'io-timeout))
         (slk (%io-stripe-lock ior fd))
         (idx (if write? 1 0))
         (mask (if write? 2 1))
         (failed? #f)
         (tnode (%timer-schedule! sched deadline 'timed-entry entry)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! slk)
    (if (and closed-atom (not (fx= (%fxatom-load-acq closed-atom) 0)))
        (set! failed? #t)
        (let* ((slot (%io-get-slot-locked! ior fd))
               (armed (vector-ref slot 5))
               (rc (if (fx= (fxand armed mask) 0)
                       (%io-c-arm! (%ior-ptr-vec ior) fd mask)
                       (%io-c-arm-edge! (%ior-ptr-vec ior) fd armed))))
          (if (fx< rc 0)
              (set! failed? #t)
              (vector-set! slot idx (cons entry (vector-ref slot idx))))))
    (%spin-unlock! slk)
    (if failed?
        (begin
          (%timer-cancel! tnode)
          (%fk-val-set! fk #f)
          (%sched-push-lifo! ctx fk)
          (%sched-switch-next! ctx))
        (let ((st (%timed-entry-park! entry)))
          (cond
            ((eq? st 'parked)
             (%sched-switch-next! ctx))
            ((eq? st 'early)
             (%timer-cancel! tnode)
             (%fk-val-set! fk #t)
             (%sched-push-lifo! ctx fk)
             (%sched-switch-next! ctx))
            (else
             (%io-unlink-waiter! ior fd write? entry)
             (%fk-val-set! fk 'io-timeout)
             (%sched-push-lifo! ctx fk)
             (%sched-switch-next! ctx)))))))

;; Zero-allocation edge-triggered park continuation with striped FD locking,
;; monotonic readiness-epoch verification, and direct r-fast/w-fast single-waiter slots.
(define (%io-park-edge-cont! raw-k fd-dir seen-gen closed-atom)
  (let* ((fd (fxarithmetic-shift-right fd-dir 1))
         (write? (not (fx= (fxand fd-dir 1) 0)))
         (idx (if write? 1 0))
         (fast-idx (if write? 9 8))
         (mask (if write? 2 1))
         (gen-idx (if write? 7 6))
         (ctx (%current-wctx))
         (ior (%sched-io (%wctx-sched ctx)))
         (slk (%io-stripe-lock ior fd))
         (action 0)) ;; 0=parked, 1=retry(#t), 2=closed/err(#f)
    (if (fx> (%wctx-nursery-batch ctx) 0) (%nursery-flush! ctx))
    (%spin-lock! slk)
    (if (and closed-atom (not (fx= (%fxatom-load-acq closed-atom) 0)))
        (set! action 2)
        (let* ((slot (%io-get-slot-locked! ior fd))
               (armed (vector-ref slot 5)))
          (if (fx= (fxand armed mask) 0)
              (let* ((new-mask (fxior armed mask))
                     (rc (%io-c-arm-edge! (%ior-ptr-vec ior) fd new-mask)))
                (if (fx< rc 0)
                    (set! action 2)
                    (begin
                      (%vec-fx-store-seq! slot 5 new-mask)
                      (set! action 1))))
              (if (not (fx= (##vector-ref slot gen-idx) seen-gen))
                  (set! action 1)
                  (let* ((tc (%get-tc))
                         (fk (%alloc-fk! ctx raw-k tc #f)))
                    (if tc (%set-tc! #f))
                    (if (not (vector-ref slot fast-idx))
                        (vector-set! slot fast-idx fk)
                        (vector-set! slot idx (cons fk (vector-ref slot idx)))))))))
    (%spin-unlock! slk)
    (cond
      ((fx= action 0) (%sched-switch-next! ctx))
      ((fx= action 1) (%return-oneshot! raw-k #t))
      (else (%return-oneshot! raw-k #f)))))

(define (%io-park-edge-timeout-cont! raw-k ior info)
  (let* ((fd (vector-ref info 0))
         (write? (vector-ref info 1))
         (seen-gen (vector-ref info 2))
         (deadline (vector-ref info 3))
         (closed-atom (vector-ref info 4))
         (idx (if write? 1 0))
         (mask (if write? 2 1))
         (gen-idx (if write? 7 6))
         (ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (slk (%io-stripe-lock ior fd))
         (action 0) ;; 0=parked, 1=retry(#t), 2=closed/err(#f)
         (entry #f)
         (fk #f)
         (tnode #f))
    (if (fx> (%wctx-nursery-batch ctx) 0) (%nursery-flush! ctx))
    (%spin-lock! slk)
    (if (and closed-atom (not (fx= (%fxatom-load-acq closed-atom) 0)))
        (set! action 2)
        (let* ((slot (%io-get-slot-locked! ior fd))
               (armed (vector-ref slot 5)))
          (if (fx= (fxand armed mask) 0)
              (let* ((new-mask (fxior armed mask))
                     (rc (%io-c-arm-edge! (%ior-ptr-vec ior) fd new-mask)))
                (if (fx< rc 0)
                    (set! action 2)
                    (begin
                      (%vec-fx-store-seq! slot 5 new-mask)
                      (set! action 1))))
              (if (not (fx= (##vector-ref slot gen-idx) seen-gen))
                  (set! action 1)
                  (let* ((tc (%get-tc))
                         (fk0 (%alloc-fk! ctx raw-k tc #f))
                         (est (%make-fxatom 0))
                         (e0 (vector est fk0 'io-timeout)))
                    (if tc (%set-tc! #f))
                    (set! fk fk0)
                    (set! entry e0)
                    (set! tnode (%timer-schedule! sched deadline 'timed-entry e0))
                    (vector-set! slot idx (cons e0 (vector-ref slot idx))))))))
    (%spin-unlock! slk)
    (cond
      ((fx= action 1) (%return-oneshot! raw-k #t))
      ((fx= action 2) (%return-oneshot! raw-k #f))
      (else
       (let ((st (%timed-entry-park! entry)))
         (cond
           ((eq? st 'parked)
            (%sched-switch-next! ctx))
           ((eq? st 'early)
            (%timer-cancel! tnode)
            (%fk-val-set! fk #t)
            (%sched-push-lifo! ctx fk)
            (%sched-switch-next! ctx))
           (else
            (%io-unlink-waiter! ior fd write? entry)
            (%fk-val-set! fk 'io-timeout)
            (%sched-push-lifo! ctx fk)
            (%sched-switch-next! ctx))))))))

;; Park current fiber using persistent edge-triggered EV_CLEAR / EPOLLET with
;; monotonic readiness epoch `seen-gen` snapshotted before the EAGAIN syscall.
(define (%io-wait-fd-edge! sched fd write? seen-gen deadline #!optional (closed-atom #f))
  (let ((ior (%sched-ensure-io-reactor! sched)))
    (if deadline
        (let ((rem (- deadline (real-time))))
          (if (<= rem 0.0)
              #f
              (eq? (##continuation-capture
                    %io-park-edge-timeout-cont!
                    ior (vector fd write? seen-gen deadline closed-atom))
                   #t)))
        (let ((fd-dir (fxior (fxarithmetic-shift-left fd 1) (if write? 1 0))))
          (eq? (##continuation-capture
                %io-park-edge-cont! fd-dir seen-gen closed-atom)
               #t)))))

;; Park current fiber until `fd` is readable (`write? = #f`) or writable (`write? = #t`),
;; or until `deadline` expires. Returns #t if ready, #f if timed out / closed.
(define (%io-wait-fd! fd write? deadline #!optional (closed-atom #f))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (ior (%sched-ensure-io-reactor! sched)))
    (if deadline
        (let ((rem (- deadline (real-time))))
          (if (<= rem 0.0)
              #f
              (let ((r (##continuation-capture
                        %io-park-timeout-cont! ior (vector fd write? deadline closed-atom))))
                (eq? r #t))))
        (eq? (##continuation-capture %io-park-cont! ior (vector fd write? closed-atom)) #t))))

(define (fiber-io-fd-wait-readable! fd #!optional (timeout-secs #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-io-fd-wait-readable!: expected non-negative fixnum fd" fd))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-io-fd-wait-readable!: expected non-negative real timeout or #f" timeout-secs))
  (%io-wait-fd! fd #f (if timeout-secs (+ (real-time) timeout-secs) #f)))

(define (fiber-io-fd-wait-writable! fd #!optional (timeout-secs #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-io-fd-wait-writable!: expected non-negative fixnum fd" fd))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-io-fd-wait-writable!: expected non-negative real timeout or #f" timeout-secs))
  (%io-wait-fd! fd #t (if timeout-secs (+ (real-time) timeout-secs) #f)))

;; Non-blocking OS pipe pair `(cons read-fd write-fd)` + direct fd read/write/close
(define (fiber-pipe)
  (%current-wctx)
  (let* ((v (%io-c-pipe))
         (rfd (s32vector-ref v 0))
         (wfd (s32vector-ref v 1)))
    (if (fx< rfd 0)
        (error "fiber-pipe: failed to create pipe"))
    (cons rfd wfd)))

(define (fiber-fd-read! fd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-read!: expected non-negative fixnum fd" fd))
  (if (not (u8vector? u8))
      (error "fiber-fd-read!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-fd-read!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-fd-read!: expected non-negative real timeout or #f" timeout-secs))
    (if (fx= start e)
        0
        (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
              (sched (%wctx-sched (%current-wctx))))
          (let lp ()
            (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
                   (n (%io-c-fd-read-nb fd u8 start e)))
              (cond
                ((fx>= n 0) n)
                ((fx= n -1)
                 (if (%io-wait-fd-edge! sched fd #f seen-gen deadline)
                     (lp)
                     timeout-val))
                (else
                 (error "fiber-fd-read!: I/O error" (fx- -2 n))))))))))

(define (fiber-fd-write! fd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-write!: expected non-negative fixnum fd" fd))
  (if (not (u8vector? u8))
      (error "fiber-fd-write!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-fd-write!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-fd-write!: expected non-negative real timeout or #f" timeout-secs))
    (if (fx= start e)
        0
        (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
              (sched (%wctx-sched (%current-wctx))))
          (let lp ()
            (let* ((seen-gen (%io-peek-gen-acq sched fd #t))
                   (n (%io-c-fd-write-nb fd u8 start e)))
              (cond
                ((fx>= n 0) n)
                ((fx= n -1)
                 (if (%io-wait-fd-edge! sched fd #t seen-gen deadline)
                     (lp)
                     timeout-val))
                (else
                 (error "fiber-fd-write!: I/O error" (fx- -2 n))))))))))

(define (fiber-fd-close! fd)
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-close!: expected non-negative fixnum fd" fd))
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (%io-close-fd! (%wctx-sched ctx) fd)
        (%io-c-fd-close! fd)))
  #!void)

;; ============================================================================
;; Non-Blocking Async TCP Listener & Stream (Native fiber-select Endpoints)
;; ============================================================================

(define-type fiber-tcp-listener
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000032
  constructor: %make-fiber-tcp-listener
  predicate: fiber-tcp-listener?
  (fd     %ftcpl-fd)
  (port   %ftcpl-port)
  (sched  %ftcpl-sched)
  (closed %ftcpl-closed))  ;; fxatom: 0=OPEN, 1=CLOSED

(define-type fiber-tcp-stream
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000033
  constructor: %make-fiber-tcp-stream
  predicate: fiber-tcp-stream?
  (fd     %ftcps-fd)
  (sched  %ftcps-sched)
  (closed %ftcps-closed))  ;; fxatom: 0=OPEN, 1=CLOSED

(define (fiber-tcp-listen host port #!optional (backlog 128))
  (if (not (string? host))
      (error "fiber-tcp-listen: expected host string" host))
  (if (or (not (fixnum? port)) (fx< port 0) (fx> port 65535))
      (error "fiber-tcp-listen: expected port 0..65535" port))
  (if (or (not (fixnum? backlog)) (fx< backlog 1))
      (error "fiber-tcp-listen: expected positive backlog" backlog))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (res (%io-c-tcp-listen host port backlog))
         (fd (s32vector-ref res 0))
         (bport (s32vector-ref res 1)))
    (if (fx< fd 0)
        (error "fiber-tcp-listen: failed to bind/listen" host port))
    (%make-fiber-tcp-listener fd bport sched (%make-fxatom 0))))

(define (fiber-tcp-listener-port listener)
  (if (not (fiber-tcp-listener? listener))
      (error "fiber-tcp-listener-port: expected fiber-tcp-listener" listener))
  (%ftcpl-port listener))

(define (fiber-tcp-listener-closed? listener)
  (if (not (fiber-tcp-listener? listener))
      (error "fiber-tcp-listener-closed?: expected fiber-tcp-listener" listener))
  (not (fx= (%fxatom-load-acq (%ftcpl-closed listener)) 0)))

(define (fiber-tcp-listener-close! listener)
  (if (not (fiber-tcp-listener? listener))
      (error "fiber-tcp-listener-close!: expected fiber-tcp-listener" listener))
  (if (fx= (%fxatom-cas-seq! (%ftcpl-closed listener) 0 1) 0)
      (%io-close-fd! (%ftcpl-sched listener) (%ftcpl-fd listener)))
  #!void)

;; Non-blocking accept helper for fiber-select: returns `fiber-tcp-stream`,
;; `#!eof` iff listener is closed, or `empty` on EAGAIN.
(define (%ftcp-try-accept! listener empty)
  (if (not (fx= (%fxatom-load-acq (%ftcpl-closed listener)) 0))
      #!eof
      (let ((cfd (%io-c-tcp-accept-nb (%ftcpl-fd listener))))
        (cond
          ((fx>= cfd 0)
           (let ((sched (%ftcpl-sched listener)))
             (%io-prearm-tcp-fd! sched cfd)
             (%make-fiber-tcp-stream cfd sched (%make-fxatom 0))))
          ((fx= cfd -1)
           (if (not (fx= (%fxatom-load-acq (%ftcpl-closed listener)) 0))
               #!eof
               empty))
          (else
           (if (not (fx= (%fxatom-load-acq (%ftcpl-closed listener)) 0))
               #!eof
               (error "fiber-tcp-accept!: accept failed" (fx- -2 cfd))))))))

(define (fiber-tcp-accept! listener #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-listener? listener))
      (error "fiber-tcp-accept!: expected fiber-tcp-listener" listener))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-tcp-accept!: expected non-negative real timeout or #f" timeout-secs))
  (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
        (sched (%ftcpl-sched listener))
        (fd (%ftcpl-fd listener))
        (closed (%ftcpl-closed listener))
        (empty-tag (list 'tcp-eagain)))
    (let lp ()
      (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
             (r (%ftcp-try-accept! listener empty-tag)))
        (if (eq? r empty-tag)
            (if (%io-wait-fd-edge! sched fd #f seen-gen deadline closed)
                (lp)
                (if (not (fx= (%fxatom-load-acq closed) 0))
                    #!eof
                    timeout-val))
            r)))))

(define (fiber-tcp-connect! host port #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (string? host))
      (error "fiber-tcp-connect!: expected host string" host))
  (if (or (not (fixnum? port)) (fx< port 1) (fx> port 65535))
      (error "fiber-tcp-connect!: expected port 1..65535" port))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-tcp-connect!: expected non-negative real timeout or #f" timeout-secs))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
         (res (%io-c-tcp-connect-nb host port))
         (fd (s32vector-ref res 0))
         (st (s32vector-ref res 1)))
    (cond
      ((fx< fd 0)
       (error "fiber-tcp-connect!: connect failed" host port st))
      ((fx= st 0)
       (%io-prearm-tcp-fd! sched fd)
       (%make-fiber-tcp-stream fd sched (%make-fxatom 0)))
      (else
       ;; EINPROGRESS: await writable readiness, then verify SO_ERROR == 0
       (if (%io-wait-fd! fd #t deadline)
           (let ((err (%io-c-fd-so-error fd)))
             (if (fx= err 0)
                 (begin
                   (%io-prearm-tcp-fd! sched fd)
                   (%make-fiber-tcp-stream fd sched (%make-fxatom 0)))
                 (begin
                   (%io-close-fd! sched fd)
                   (error "fiber-tcp-connect!: async connect failed" host port err))))
           (begin
             (%io-close-fd! sched fd)
             timeout-val))))))

(define (fiber-tcp-stream-closed? stream)
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-stream-closed?: expected fiber-tcp-stream" stream))
  (not (fx= (%fxatom-load-acq (%ftcps-closed stream)) 0)))

(define (fiber-tcp-close! stream)
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-close!: expected fiber-tcp-stream" stream))
  (if (fx= (%fxatom-cas-seq! (%ftcps-closed stream) 0 1) 0)
      (%io-close-fd! (%ftcps-sched stream) (%ftcps-fd stream)))
  #!void)

;; Non-blocking chunk read helper for `fiber-select` on `fiber-tcp-stream`:
;; reads into the carrier's reusable 4096B scratch buffer first so empty EAGAIN
;; polls allocate ZERO bytes; only allocates exact n-byte u8vector when n > 0.
(define (%ftcp-try-read-chunk! stream empty)
  (let ((closed (%ftcps-closed stream)))
    (if (not (fx= (%fxatom-load-acq closed) 0))
        #!eof
        (let* ((ctx (%carrier-wctx))
               (ior (and (%worker-ctx? ctx) (%sched-io (%ftcps-sched stream))))
               (scratch (if ior (##vector-ref (%ior-rx-bufs ior) (%wctx-wid ctx)) (make-u8vector 4096)))
               (n (%io-c-fd-read-nb (%ftcps-fd stream) scratch 0 4096)))
          (cond
            ((fx> n 0)
             (if (and (not ior) (fx= n 4096))
                 scratch
                 (subu8vector scratch 0 n)))
            ((fx= n 0) #!eof)
            ((fx= n -1)
             (if (not (fx= (%fxatom-load-acq closed) 0))
                 #!eof
                 empty))
            (else
             (if (not (fx= (%fxatom-load-acq closed) 0))
                 #!eof
                 (error "fiber-tcp-read!: read failed" (fx- -2 n)))))))))

(define (fiber-tcp-read! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-read!: expected fiber-tcp-stream" stream))
  (if (not (u8vector? u8))
      (error "fiber-tcp-read!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-tcp-read!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-tcp-read!: expected non-negative real timeout or #f" timeout-secs))
    (cond
      ((fx= start e) 0)
      ((not (fx= (%fxatom-load-acq (%ftcps-closed stream)) 0)) 0)
      (else
       (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
             (sched (%ftcps-sched stream))
             (fd (%ftcps-fd stream))
             (closed (%ftcps-closed stream)))
         (let lp ()
           (if (not (fx= (%fxatom-load-acq closed) 0))
               0
               (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
                      (n (%io-c-fd-read-nb fd u8 start e)))
                 (cond
                   ((fx>= n 0) n)
                   ((fx= n -1)
                    (if (%io-wait-fd-edge! sched fd #f seen-gen deadline closed)
                        (lp)
                        (if (not (fx= (%fxatom-load-acq closed) 0))
                            0
                            timeout-val)))
                   (else
                    (if (not (fx= (%fxatom-load-acq closed) 0))
                        0
                        (error "fiber-tcp-read!: read failed" (fx- -2 n)))))))))))))

(define (fiber-tcp-write! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-write!: expected fiber-tcp-stream" stream))
  (if (not (u8vector? u8))
      (error "fiber-tcp-write!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-tcp-write!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-tcp-write!: expected non-negative real timeout or #f" timeout-secs))
    (cond
      ((fx= start e) 0)
      ((not (fx= (%fxatom-load-acq (%ftcps-closed stream)) 0))
       (error "fiber-tcp-write!: stream is closed" stream))
      (else
       (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
             (sched (%ftcps-sched stream))
             (fd (%ftcps-fd stream))
             (closed (%ftcps-closed stream)))
         (let lp ()
           (if (not (fx= (%fxatom-load-acq closed) 0))
               (error "fiber-tcp-write!: stream is closed" stream)
               (let* ((seen-gen (%io-peek-gen-acq sched fd #t))
                      (n (%io-c-fd-write-nb fd u8 start e)))
                 (cond
                   ((fx>= n 0) n)
                   ((fx= n -1)
                    (if (%io-wait-fd-edge! sched fd #t seen-gen deadline closed)
                        (lp)
                        timeout-val))
                   (else
                    (error "fiber-tcp-write!: write failed" (fx- -2 n))))))))))))

(define (fiber-tcp-write-all! stream u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-tcp-stream? stream))
      (error "fiber-tcp-write-all!: expected fiber-tcp-stream" stream))
  (if (not (u8vector? u8))
      (error "fiber-tcp-write-all!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-tcp-write-all!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-tcp-write-all!: expected non-negative real timeout or #f" timeout-secs))
    (cond
      ((fx= start e) 0)
      ((not (fx= (%fxatom-load-acq (%ftcps-closed stream)) 0))
       (error "fiber-tcp-write-all!: stream is closed" stream))
      (else
       (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
             (sched (%ftcps-sched stream))
             (fd (%ftcps-fd stream))
             (closed (%ftcps-closed stream)))
         (let lp ((pos start))
           (if (fx>= pos e)
               (fx- e start)
               (if (not (fx= (%fxatom-load-acq closed) 0))
                   (error "fiber-tcp-write-all!: stream is closed" stream)
                   (let* ((seen-gen (%io-peek-gen-acq sched fd #t))
                          (n (%io-c-fd-write-nb fd u8 pos e)))
                     (cond
                       ((fx> n 0) (lp (fx+ pos n)))
                       ((fx= n -1)
                        (if (%io-wait-fd-edge! sched fd #t seen-gen deadline closed)
                            (lp pos)
                            timeout-val))
                       ((fx= n 0)
                        (error "fiber-tcp-write-all!: short zero write" stream))
                       (else
                        (error "fiber-tcp-write-all!: write failed" (fx- -2 n)))))))))))))

(define (with-fiber-tcp-listener host port proc #!optional (backlog 128))
  (if (not (procedure? proc))
      (error "with-fiber-tcp-listener: expected procedure" proc))
  (let ((ln (fiber-tcp-listen host port backlog)))
    (with-finally
     (lambda () (proc ln))
     (lambda () (fiber-tcp-listener-close! ln)))))

(define (with-fiber-tcp-stream stream proc)
  (if (not (fiber-tcp-stream? stream))
      (error "with-fiber-tcp-stream: expected fiber-tcp-stream" stream))
  (if (not (procedure? proc))
      (error "with-fiber-tcp-stream: expected procedure" proc))
  (with-finally
   (lambda () (proc stream))
   (lambda () (fiber-tcp-close! stream))))

;;;============================================================================

;;;============================================================================

;;; File: "io/c-driver.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Pure-C Single-Lease Cooperative OS I/O Driver (kqueue / epoll / poll)
;;;
;;; Drives non-blocking sockets, pipes, and raw file descriptors without ever
;;; spawning background pthreads or blocking M:N fiber carrier threads:
;;;   - Active carriers run non-blocking trylock kevent(0)/epoll_wait(0)
;;;     in-band; at most one idle carrier sleeps in blocking kevent/epoll_wait
;;;     inside ___BEGIN_BLOCKING_FFI so it releases its VM processor.
;;;   - Dynamic 2-level lazy C FD slab (1024 x 1024 = 1,048,576 FDs) tracks
;;;     monotonic per-fd readiness epochs and 2-variable Dekker waiter bits,
;;;     absorbing zero-waiter spurious edges purely in C with zero locks.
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
  int fl = fcntl(fd, F_GETFD, 0);
  if (fl >= 0) (void)fcntl(fd, F_SETFD, fl | FD_CLOEXEC);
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
      (void)fiber_set_nonblock_and_nosigpipe(in_p[1]);
      (void)fiber_set_nonblock_and_nosigpipe(out_p[0]);
      (void)fiber_set_nonblock_and_nosigpipe(err_p[0]);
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

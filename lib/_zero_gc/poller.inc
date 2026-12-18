/*---------------------------------------------------------------------------*/

/*
 * Off-Heap Zero-GC kqueue/epoll Enclave Event Reactor & Monotonic Clock
 * (`poller.inc`).
 *
 * Provides:
 *   1. `___zero_gc_monotonic_ns`: zero-allocation monotonic nanosecond clock
 *      (rebased to first-call epoch so it remains fixnum-safe for 73+ years on
 *      64-bit targets, and safe inside `(declare (zero-gc))` enclaves).
 *   2. `___zero_gc_fd_socketpair`: POSIX full-duplex Unix-domain socketpair
 *      helper writing `[fd0, fd1]` into a leaf `s64vector`.
 *   3. `___zero_gc_poller_*`: immovable off-heap `___STILL` `u8vector` reactor
 *      backed by `kqueue` (`USE_kqueue`, `EVFILT_USER` wake) or `epoll`
 *      (`USE_epoll`, `eventfd` wake) with:
 *      - 128-byte cache-line-isolated header layout (`256` bytes total).
 *      - Packed single-word atomic custody `(state << 28) | inflight`
 *        enforcing fail-closed close strictly when `state == OPEN && inflight == 0`
 *        (eliminating OS-FD use-after-close ABA and double-close).
 *      - Stack-allocated `ev[64]` batching (`0` heap alloc, `0` malloc/free).
 *      - Enclave-native bounded `wait!` (`0` GC stalls, `~0%` idle CPU) and
 *        two-level `still_refcnt` + `___enter_blocking_ffi` custody for outer
 *        non-enclave blocking calls.
 *
 * Formally verified in `verification/gambit-smp-formal/modern-design/asymmetric-gc-handshake/`:
 *   - `ZeroGcPollerReactorSoundness.lean` (6 unbounded proofs + 4/4 BackwardSearch)
 *   - `zero_gc_poller_reactor.qnt` (ultra-aggressive overlay, 6/6 mutants killed)
 *   - `zero_gc_poller_reactor_pso.c` (cbmc --mm pso, 3-thread, 7/7 mutants killed)
 */

#ifdef USE_POSIX
#include <sys/socket.h>
#include <time.h>
#endif

#ifdef USE_kqueue
#include <sys/types.h>
#include <sys/event.h>
#include <sys/time.h>
#elif defined(USE_epoll)
#include <sys/epoll.h>
#include <sys/eventfd.h>
#endif

#define ___ZERO_GC_POLLER_MAGIC         ___CAST(___U64, 0x5A4743504F4C4C31ULL)
#define ___ZERO_GC_POLLER_CACHE_LINE    128
#define ___ZERO_GC_POLLER_MAX_BATCH     64

#define ___ZERO_GC_POLL_READ            1
#define ___ZERO_GC_POLL_WRITE           2
#define ___ZERO_GC_POLL_ERR             4
#define ___ZERO_GC_POLL_HUP             8

#define ___ZERO_GC_POLLER_STATE_SHIFT   28
#define ___ZERO_GC_POLLER_INFLIGHT_MASK ___CAST(___UWORD, 0x0FFFFFFFu)
#define ___ZERO_GC_POLLER_STATE_OPEN    ___CAST(___UWORD, 0u)
#define ___ZERO_GC_POLLER_STATE_CLOSED  ___CAST(___UWORD, 2u)

#define ___ZERO_GC_POLLER_BACKEND_NONE   0u
#define ___ZERO_GC_POLLER_BACKEND_KQUEUE 1u
#define ___ZERO_GC_POLLER_BACKEND_EPOLL  2u

#define ___ZERO_GC_POLLER_WAKE_IDENT    ___CAST(uintptr_t, 0x5A474357u)
#define ___ZERO_GC_POLLER_WAKE_TAG      ___CAST(___U64, 0x8000000000000000ULL)


typedef struct ___zero_gc_poller_hdr_struct
  {
    union {
      struct {
        ___U64 magic_;
        int os_fd_;
        int wake_fd_;
        ___U32 backend_;
        ___U32 reserved_;
      } f;
      unsigned char pad_[___ZERO_GC_POLLER_CACHE_LINE];
    } line0;

    union {
      struct {
        ___atomic_word_box custody_;
        ___atomic_word_box wake_pending_;
        ___atomic_word_box wake_count_;
        ___atomic_word_box poll_count_;
      } f;
      unsigned char pad_[___ZERO_GC_POLLER_CACHE_LINE];
    } line1;
  } ___zero_gc_poller_hdr_struct;


/*---------------------------------------------------------------------------*/
/* Monotonic Nanosecond Clock (`___zero_gc_monotonic_ns`)                    */
/*---------------------------------------------------------------------------*/

static ___atomic_word_box zero_gc_mono_inited_ = { 0 };
static ___U64 zero_gc_mono_base_ns_ = 0ULL;

static ___U64 zero_gc_raw_monotonic_ns ___P((void), ())
{
#if defined(HAVE_CLOCK_GETTIME) && defined(CLOCK_MONOTONIC)
  struct timespec ts;
  if (clock_gettime (CLOCK_MONOTONIC, &ts) == 0)
    return ___CAST(___U64, ts.tv_sec) * 1000000000ULL +
           ___CAST(___U64, ts.tv_nsec);
  return 0ULL;
#elif defined(USE_WIN32)
  LARGE_INTEGER cnt;
  LARGE_INTEGER freq;
  if (QueryPerformanceCounter (&cnt) && QueryPerformanceFrequency (&freq) &&
      freq.QuadPart > 0)
    {
      ___U64 c = ___CAST(___U64, cnt.QuadPart);
      ___U64 f = ___CAST(___U64, freq.QuadPart);
      return (c / f) * 1000000000ULL + ((c % f) * 1000000000ULL) / f;
    }
  return 0ULL;
#else
  return 0ULL;
#endif
}

___EXP_FUNC(___SCMOBJ,___zero_gc_monotonic_ns)
   ___P((void),
        ())
{
  ___U64 now = zero_gc_raw_monotonic_ns ();
  ___WORD state = ___AW_LOAD_ACQUIRE(&zero_gc_mono_inited_);

  if (state != 2)
    {
      if (state == 0 && ___AW_CAS(&zero_gc_mono_inited_, 0, 1) == 0)
        {
          zero_gc_mono_base_ns_ = now;
          ___AW_STORE_RELEASE(&zero_gc_mono_inited_, 2);
        }
      else
        {
          while (___AW_LOAD_ACQUIRE(&zero_gc_mono_inited_) != 2)
            ___CONC_CPU_RELAX();
        }
    }

  {
    ___U64 base = zero_gc_mono_base_ns_;
    ___U64 delta = (now >= base) ? (now - base) : 0ULL;
    ___UWORD masked = ___CAST(___UWORD, delta) & ___CAST(___UWORD, ___MAX_FIX);
    return ___FIX(___CAST(___WORD, masked));
  }
}


/*---------------------------------------------------------------------------*/
/* POSIX Full-Duplex Unix Socketpair Helper (`___zero_gc_fd_socketpair`)     */
/*---------------------------------------------------------------------------*/

___EXP_FUNC(___SCMOBJ,___zero_gc_fd_socketpair)
   ___P((___SCMOBJ out_s64vec),
        (out_s64vec)
___SCMOBJ out_s64vec;)
{
#ifdef USE_POSIX
  ___SIZE_TS vec_bytes = 0;
  unsigned char *raw =
    zero_gc_ring_leaf_vec_bytes (out_s64vec, ___sS64VECTOR, 1, &vec_bytes);
  ___S64 *out;
  int fds[2];

  if (raw == NULL || vec_bytes < ___CAST(___SIZE_TS, 2 * sizeof (___S64)))
    return ___FAL;

  if (socketpair (AF_UNIX, SOCK_STREAM, 0, fds) != 0)
    return ___FAL;

  out = ___CAST(___S64*, raw);
  out[0] = ___CAST(___S64, fds[0]);
  out[1] = ___CAST(___S64, fds[1]);
  return ___TRU;
#else
  (void)out_s64vec;
  return ___FAL;
#endif
}


/*---------------------------------------------------------------------------*/
/* Poller Validation & Packed Custody Pin Helpers                            */
/*---------------------------------------------------------------------------*/

static ___zero_gc_poller_hdr_struct *zero_gc_poller_hdr
   ___P((___SCMOBJ obj),
        (obj)
___SCMOBJ obj;)
{
  ___WORD head;
  ___SIZE_TS bytes;
  ___zero_gc_poller_hdr_struct *hdr;

  if (!___MEM_ALLOCATED(obj))
    return NULL;

  head = ___BODY_AS(obj, ___tSUBTYPED)[-1];
  if (___HD_SUBTYPE(head) != ___sU8VECTOR)
    return NULL;

  if (___HD_TYP(head) != ___STILL)
    return NULL;

  bytes = ___HD_BYTES(head);
  if (bytes < ___CAST(___SIZE_TS, sizeof (___zero_gc_poller_hdr_struct)))
    return NULL;

  hdr = ___CAST(___zero_gc_poller_hdr_struct*, ___BODY_AS(obj, ___tSUBTYPED));
  if (hdr->line0.f.magic_ != ___ZERO_GC_POLLER_MAGIC)
    return NULL;

  return hdr;
}

#if defined(USE_kqueue) || defined(USE_epoll)
static int zero_gc_poller_try_pin
   ___P((___zero_gc_poller_hdr_struct *hdr),
        (hdr)
___zero_gc_poller_hdr_struct *hdr;)
{
  for (;;)
    {
      ___UWORD cur = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.f.custody_));
      ___UWORD st = cur >> ___ZERO_GC_POLLER_STATE_SHIFT;
      ___UWORD inf = cur & ___ZERO_GC_POLLER_INFLIGHT_MASK;

      if (st != ___ZERO_GC_POLLER_STATE_OPEN ||
          inf >= ___ZERO_GC_POLLER_INFLIGHT_MASK)
        return 0;

      {
        ___UWORD next = (st << ___ZERO_GC_POLLER_STATE_SHIFT) | (inf + 1u);
        if (___AW_CAS(&hdr->line1.f.custody_,
                      ___CAST(___WORD, cur),
                      ___CAST(___WORD, next)) == ___CAST(___WORD, cur))
          return 1;
      }
    }
}

static void zero_gc_poller_unpin
   ___P((___zero_gc_poller_hdr_struct *hdr),
        (hdr)
___zero_gc_poller_hdr_struct *hdr;)
{
  ___AW_FETCH_SUB_ACQ_REL(&hdr->line1.f.custody_, 1);
}
#endif /* USE_kqueue || USE_epoll */


/*---------------------------------------------------------------------------*/
/* Poller Lifecycle: Make / Predicate / Close                                */
/*---------------------------------------------------------------------------*/

___EXP_FUNC(___SCMOBJ,___zero_gc_poller_make)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#if defined(USE_kqueue) || defined(USE_epoll)
  int os_fd = -1;
  int wake_fd = -1;
  ___U32 backend = ___ZERO_GC_POLLER_BACKEND_NONE;
  ___SCMOBJ obj;
  ___zero_gc_poller_hdr_struct *hdr;

  if (___ps->zero_gc_region_active_ != 0 || ___ps->zero_gc_region_depth_ != 0)
    {
      ___zero_gc_region_trap (___ps, ___ZERO_GC_VIOLATION_TRAP);
      return ___FAL;
    }

#ifdef USE_kqueue
  os_fd = kqueue ();
  if (os_fd < 0)
    return ___FAL;
  (void)fcntl (os_fd, F_SETFD, FD_CLOEXEC);
  {
    struct kevent kev;
    EV_SET(&kev,
           ___ZERO_GC_POLLER_WAKE_IDENT,
           EVFILT_USER,
           EV_ADD | EV_CLEAR,
           0,
           0,
           NULL);
    if (kevent (os_fd, &kev, 1, NULL, 0, NULL) < 0)
      {
        close (os_fd);
        return ___FAL;
      }
  }
  backend = ___ZERO_GC_POLLER_BACKEND_KQUEUE;
#elif defined(USE_epoll)
  os_fd = epoll_create1 (EPOLL_CLOEXEC);
  if (os_fd < 0)
    return ___FAL;
  wake_fd = eventfd (0, EFD_NONBLOCK | EFD_CLOEXEC);
  if (wake_fd < 0)
    {
      close (os_fd);
      return ___FAL;
    }
  {
    struct epoll_event ev;
    ev.events = EPOLLIN;
    ev.data.u64 = ___ZERO_GC_POLLER_WAKE_TAG;
    if (epoll_ctl (os_fd, EPOLL_CTL_ADD, wake_fd, &ev) != 0)
      {
        close (wake_fd);
        close (os_fd);
        return ___FAL;
      }
  }
  backend = ___ZERO_GC_POLLER_BACKEND_EPOLL;
#endif

  obj = ___alloc_scmobj (___ps,
                         ___sU8VECTOR,
                         sizeof (___zero_gc_poller_hdr_struct));
  if (___FIXNUMP(obj))
    {
      if (wake_fd >= 0)
        close (wake_fd);
      close (os_fd);
      return ___FAL;
    }

  hdr = ___CAST(___zero_gc_poller_hdr_struct*, ___BODY_AS(obj, ___tSUBTYPED));
  memset (hdr, 0, sizeof (*hdr));
  hdr->line0.f.magic_ = ___ZERO_GC_POLLER_MAGIC;
  hdr->line0.f.os_fd_ = os_fd;
  hdr->line0.f.wake_fd_ = wake_fd;
  hdr->line0.f.backend_ = backend;
  ___AW_STORE_RELEASE(&hdr->line1.f.custody_, 0);
  ___AW_STORE_RELEASE(&hdr->line1.f.wake_pending_, 0);
  ___AW_STORE_RELEASE(&hdr->line1.f.wake_count_, 0);
  ___AW_STORE_RELEASE(&hdr->line1.f.poll_count_, 0);
  ___still_obj_refcount_dec (obj);
  return obj;
#else
  (void)___ps;
  return ___FAL;
#endif
}

___EXP_FUNC(___SCMOBJ,___zero_gc_poller_p)
   ___P((___SCMOBJ obj),
        (obj)
___SCMOBJ obj;)
{
  return ___BOOLEAN(zero_gc_poller_hdr (obj) != NULL);
}

___EXP_FUNC(___SCMOBJ,___zero_gc_poller_close)
   ___P((___SCMOBJ poller),
        (poller)
___SCMOBJ poller;)
{
#if defined(USE_kqueue) || defined(USE_epoll)
  ___zero_gc_poller_hdr_struct *hdr = zero_gc_poller_hdr (poller);
  ___UWORD expected = ___ZERO_GC_POLLER_STATE_OPEN << ___ZERO_GC_POLLER_STATE_SHIFT;
  ___UWORD desired = ___ZERO_GC_POLLER_STATE_CLOSED << ___ZERO_GC_POLLER_STATE_SHIFT;
  int os_fd;
  int wake_fd;

  if (hdr == NULL)
    return ___FAL;

  /* Atomic fail-closed close: succeeds strictly iff OPEN && inflight == 0. */
  if (___AW_CAS(&hdr->line1.f.custody_,
                ___CAST(___WORD, expected),
                ___CAST(___WORD, desired)) != ___CAST(___WORD, expected))
    return ___FAL;

  os_fd = hdr->line0.f.os_fd_;
  wake_fd = hdr->line0.f.wake_fd_;
  hdr->line0.f.os_fd_ = -1;
  hdr->line0.f.wake_fd_ = -1;

  if (wake_fd >= 0)
    {
      while (close (wake_fd) < 0 && errno == EINTR)
        ;
    }
  if (os_fd >= 0)
    {
      while (close (os_fd) < 0 && errno == EINTR)
        ;
    }
  return ___TRU;
#else
  (void)poller;
  return ___FAL;
#endif
}


/*---------------------------------------------------------------------------*/
/* Poller Interest Management: Add / Mod / Del / Wake                        */
/*---------------------------------------------------------------------------*/

#if defined(USE_kqueue) || defined(USE_epoll)
static int zero_gc_poller_parse_fd
   ___P((___SCMOBJ fd_obj,
         int *out_fd),
        (fd_obj,
         out_fd)
___SCMOBJ fd_obj;
int *out_fd;)
{
  ___WORD fd_w;
  if (!___FIXNUMP(fd_obj))
    return 0;
  fd_w = ___INT(fd_obj);
  if (fd_w < 0 || fd_w > 2147483647)
    return 0;
  *out_fd = ___CAST(int, fd_w);
  return 1;
}
#endif /* USE_kqueue || USE_epoll */

___EXP_FUNC(___SCMOBJ,___zero_gc_poller_ctl)
   ___P((___SCMOBJ poller,
         ___SCMOBJ op_obj,
         ___SCMOBJ fd_obj,
         ___SCMOBJ mask_obj,
         ___SCMOBJ tag_obj),
        (poller,
         op_obj,
         fd_obj,
         mask_obj,
         tag_obj)
___SCMOBJ poller;
___SCMOBJ op_obj;
___SCMOBJ fd_obj;
___SCMOBJ mask_obj;
___SCMOBJ tag_obj;)
{
#if defined(USE_kqueue) || defined(USE_epoll)
  ___zero_gc_poller_hdr_struct *hdr = zero_gc_poller_hdr (poller);
  int fd = -1;
  ___WORD op;
  ___WORD mask;
  ___WORD tag;
  int ok = 0;

  if (hdr == NULL ||
      !___FIXNUMP(op_obj) ||
      !zero_gc_poller_parse_fd (fd_obj, &fd) ||
      !___FIXNUMP(mask_obj) ||
      !___FIXNUMP(tag_obj))
    return ___FAL;

  op = ___INT(op_obj);     /* 0 = ADD, 1 = MOD, 2 = DEL */
  mask = ___INT(mask_obj);
  tag = ___INT(tag_obj);

  if (op < 0 || op > 2)
    return ___FAL;
  if (op != 2 && (mask & (___ZERO_GC_POLL_READ | ___ZERO_GC_POLL_WRITE)) == 0)
    return ___FAL;

  if (!zero_gc_poller_try_pin (hdr))
    return ___FAL;

  {
    int os_fd = hdr->line0.f.os_fd_;

#ifdef USE_kqueue
    struct kevent chg[2];
    struct kevent res[2];
    int n = 0;
    int rc;
    void *udata = ___CAST(void*, ___CAST(intptr_t, tag));

    if (op == 0)
      {
        if (mask & ___ZERO_GC_POLL_READ)
          EV_SET(&chg[n++], fd, EVFILT_READ, EV_ADD | EV_ENABLE | EV_RECEIPT, 0, 0, udata);
        if (mask & ___ZERO_GC_POLL_WRITE)
          EV_SET(&chg[n++], fd, EVFILT_WRITE, EV_ADD | EV_ENABLE | EV_RECEIPT, 0, 0, udata);
      }
    else if (op == 1)
      {
        EV_SET(&chg[n++],
               fd,
               EVFILT_READ,
               (mask & ___ZERO_GC_POLL_READ)
                 ? (EV_ADD | EV_ENABLE | EV_RECEIPT)
                 : (EV_DELETE | EV_RECEIPT),
               0,
               0,
               udata);
        EV_SET(&chg[n++],
               fd,
               EVFILT_WRITE,
               (mask & ___ZERO_GC_POLL_WRITE)
                 ? (EV_ADD | EV_ENABLE | EV_RECEIPT)
                 : (EV_DELETE | EV_RECEIPT),
               0,
               0,
               udata);
      }
    else
      {
        EV_SET(&chg[n++], fd, EVFILT_READ, EV_DELETE | EV_RECEIPT, 0, 0, NULL);
        EV_SET(&chg[n++], fd, EVFILT_WRITE, EV_DELETE | EV_RECEIPT, 0, 0, NULL);
      }

    do
      {
        rc = kevent (os_fd, chg, n, res, n, NULL);
      }
    while (rc < 0 && errno == EINTR);

    if (rc == n)
      {
        int i;
        ok = 1;
        for (i = 0; i < n; i++)
          {
            if (res[i].flags & EV_ERROR)
              {
                int err = ___CAST(int, res[i].data);
                int is_del = (chg[i].flags & EV_DELETE) != 0;
                if (err != 0 && !(is_del && err == ENOENT))
                  ok = 0;
              }
          }
      }
#elif defined(USE_epoll)
    struct epoll_event ev;
    int eop;
    ev.events = 0u;
    if (mask & ___ZERO_GC_POLL_READ)
      ev.events |= EPOLLIN;
    if (mask & ___ZERO_GC_POLL_WRITE)
      ev.events |= EPOLLOUT;
    ev.data.u64 = ___CAST(___U64, ___CAST(___S64, tag));

    if (op == 0)
      eop = EPOLL_CTL_ADD;
    else if (op == 1)
      eop = EPOLL_CTL_MOD;
    else
      eop = EPOLL_CTL_DEL;

    if (epoll_ctl (os_fd, eop, fd, (op == 2) ? NULL : &ev) == 0)
      ok = 1;
    else if (op == 2 && errno == ENOENT)
      ok = 1;
#endif
  }

  zero_gc_poller_unpin (hdr);
  return ___BOOLEAN(ok);
#else
  (void)poller; (void)op_obj; (void)fd_obj; (void)mask_obj; (void)tag_obj;
  return ___FAL;
#endif
}

___EXP_FUNC(___SCMOBJ,___zero_gc_poller_wake)
   ___P((___SCMOBJ poller),
        (poller)
___SCMOBJ poller;)
{
#if defined(USE_kqueue) || defined(USE_epoll)
  ___zero_gc_poller_hdr_struct *hdr = zero_gc_poller_hdr (poller);
  int ok = 0;

  if (hdr == NULL)
    return ___FAL;

  if (!zero_gc_poller_try_pin (hdr))
    return ___FAL;

  ___AW_STORE_RELEASE(&hdr->line1.f.wake_pending_, 1);

#ifdef USE_kqueue
  {
    struct kevent kev;
    int rc;
    EV_SET(&kev,
           ___ZERO_GC_POLLER_WAKE_IDENT,
           EVFILT_USER,
           0,
           NOTE_TRIGGER,
           0,
           NULL);
    do
      {
        rc = kevent (hdr->line0.f.os_fd_, &kev, 1, NULL, 0, NULL);
      }
    while (rc < 0 && errno == EINTR);
    ok = (rc == 0);
  }
#elif defined(USE_epoll)
  {
    ___U64 one = 1ULL;
    ssize_t rc;
    do
      {
        rc = write (hdr->line0.f.wake_fd_, &one, sizeof (one));
      }
    while (rc < 0 && errno == EINTR);
    ok = (rc == ___CAST(ssize_t, sizeof (one)) || (rc < 0 && errno == EAGAIN));
  }
#endif

  zero_gc_poller_unpin (hdr);
  return ___BOOLEAN(ok);
#else
  (void)poller;
  return ___FAL;
#endif
}


/*---------------------------------------------------------------------------*/
/* Poller Batch Readiness Polling (`try-poll!` and `wait!`)                  */
/*---------------------------------------------------------------------------*/

___EXP_FUNC(___SCMOBJ,___zero_gc_poller_poll)
   ___P((___processor_state ___ps,
         ___SCMOBJ poller,
         ___SCMOBJ out_s64vec,
         ___SCMOBJ max_events_obj,
         ___SCMOBJ timeout_us_obj),
        (___ps,
         poller,
         out_s64vec,
         max_events_obj,
         timeout_us_obj)
___processor_state ___ps;
___SCMOBJ poller;
___SCMOBJ out_s64vec;
___SCMOBJ max_events_obj;
___SCMOBJ timeout_us_obj;)
{
#if defined(USE_kqueue) || defined(USE_epoll)
  ___zero_gc_poller_hdr_struct *hdr = zero_gc_poller_hdr (poller);
  ___SIZE_TS out_bytes = 0;
  unsigned char *out_raw;
  ___S64 *out_arr;
  ___WORD max_ev_w;
  ___WORD timeout_us;
  int max_ev;
  int outer_block = 0;
  int os_fd;
  int wake_fd;
  int ready_out = 0;
  int poll_err = 0;

  if (hdr == NULL || !___FIXNUMP(max_events_obj) || !___FIXNUMP(timeout_us_obj))
    return ___FIX(-1);

  max_ev_w = ___INT(max_events_obj);
  timeout_us = ___INT(timeout_us_obj);

  if (max_ev_w <= 0 || timeout_us < -1)
    return ___FIX(-1);

  if (max_ev_w > ___ZERO_GC_POLLER_MAX_BATCH)
    max_ev = ___ZERO_GC_POLLER_MAX_BATCH;
  else
    max_ev = ___CAST(int, max_ev_w);

  out_raw = zero_gc_ring_leaf_vec_bytes (out_s64vec, ___sS64VECTOR, 1, &out_bytes);
  if (out_raw == NULL || ___HD_TYP(___BODY_AS(out_s64vec, ___tSUBTYPED)[-1]) != ___STILL)
    return ___FIX(-1);

  if (out_bytes < ___CAST(___SIZE_TS, max_ev) * ___CAST(___SIZE_TS, 2 * sizeof (___S64)))
    return ___FIX(-1);

  out_arr = ___CAST(___S64*, out_raw);

  if (!zero_gc_poller_try_pin (hdr))
    return ___FIX(-1);

  os_fd = hdr->line0.f.os_fd_;
  wake_fd = hdr->line0.f.wake_fd_;
  outer_block =
    (timeout_us != 0 &&
     ___ps->zero_gc_region_active_ == 0 &&
     ___ps->zero_gc_region_depth_ == 0);

  if (outer_block)
    {
      ___still_obj_refcount_inc (poller);
      ___still_obj_refcount_inc (out_s64vec);
      ___enter_blocking_ffi (___ps);
    }

  ___AW_FETCH_ADD_ACQ_REL(&hdr->line1.f.poll_count_, 1);

#ifdef USE_kqueue
  {
    struct kevent evs[___ZERO_GC_POLLER_MAX_BATCH];
    struct timespec ts;
    struct timespec *tsp = NULL;
    ___U64 deadline_ns = 0ULL;
    int n = 0;

    if (timeout_us > 0)
      deadline_ns = zero_gc_raw_monotonic_ns () +
                    ___CAST(___U64, timeout_us) * 1000ULL;

    for (;;)
      {
        if (timeout_us == 0)
          {
            ts.tv_sec = 0;
            ts.tv_nsec = 0;
            tsp = &ts;
          }
        else if (timeout_us > 0)
          {
            ___U64 now = zero_gc_raw_monotonic_ns ();
            if (now >= deadline_ns)
              {
                n = 0;
                break;
              }
            {
              ___U64 rem = deadline_ns - now;
              ts.tv_sec = ___CAST(time_t, rem / 1000000000ULL);
              ts.tv_nsec = ___CAST(long, rem % 1000000000ULL);
              tsp = &ts;
            }
          }
        else
          {
            tsp = NULL;
          }

        n = kevent (os_fd, NULL, 0, evs, max_ev, tsp);
        if (n >= 0)
          break;
        if (errno == EINTR)
          {
            if (timeout_us == 0)
              {
                n = 0;
                break;
              }
            continue;
          }
        poll_err = 1;
        break;
      }

    if (!poll_err && n > 0)
      {
        int i;
        for (i = 0; i < n; i++)
          {
            if (evs[i].filter == EVFILT_USER &&
                evs[i].ident == ___ZERO_GC_POLLER_WAKE_IDENT)
              {
                ___AW_STORE_RELEASE(&hdr->line1.f.wake_pending_, 0);
                ___AW_FETCH_ADD_ACQ_REL(&hdr->line1.f.wake_count_, 1);
                continue;
              }
            {
              int mask = 0;
              if (evs[i].filter == EVFILT_READ)
                mask |= ___ZERO_GC_POLL_READ;
              else if (evs[i].filter == EVFILT_WRITE)
                mask |= ___ZERO_GC_POLL_WRITE;
              if (evs[i].flags & EV_ERROR)
                mask |= ___ZERO_GC_POLL_ERR;
              if (evs[i].flags & EV_EOF)
                mask |= ___ZERO_GC_POLL_HUP;
              out_arr[2 * ready_out] =
                ___CAST(___S64, ___CAST(intptr_t, evs[i].udata));
              out_arr[2 * ready_out + 1] = ___CAST(___S64, mask);
              ready_out++;
            }
          }
      }
  }
#elif defined(USE_epoll)
  {
    struct epoll_event evs[___ZERO_GC_POLLER_MAX_BATCH];
    ___U64 deadline_ns = 0ULL;
    int n = 0;

    if (timeout_us > 0)
      deadline_ns = zero_gc_raw_monotonic_ns () +
                    ___CAST(___U64, timeout_us) * 1000ULL;

    for (;;)
      {
        int timeout_ms;
        if (timeout_us == 0)
          timeout_ms = 0;
        else if (timeout_us < 0)
          timeout_ms = -1;
        else
          {
            ___U64 now = zero_gc_raw_monotonic_ns ();
            if (now >= deadline_ns)
              {
                n = 0;
                break;
              }
            {
              ___U64 rem_ms = (deadline_ns - now + 999999ULL) / 1000000ULL;
              if (rem_ms > 2147483647ULL)
                rem_ms = 2147483647ULL;
              timeout_ms = ___CAST(int, rem_ms);
            }
          }

        n = epoll_wait (os_fd, evs, max_ev, timeout_ms);
        if (n >= 0)
          break;
        if (errno == EINTR)
          {
            if (timeout_us == 0)
              {
                n = 0;
                break;
              }
            continue;
          }
        poll_err = 1;
        break;
      }

    if (!poll_err && n > 0)
      {
        int i;
        for (i = 0; i < n; i++)
          {
            if (evs[i].data.u64 == ___ZERO_GC_POLLER_WAKE_TAG)
              {
                ___U64 dummy = 0ULL;
                ssize_t drc;
                do
                  {
                    drc = read (wake_fd, &dummy, sizeof (dummy));
                  }
                while (drc < 0 && errno == EINTR);
                (void)drc;
                ___AW_STORE_RELEASE(&hdr->line1.f.wake_pending_, 0);
                ___AW_FETCH_ADD_ACQ_REL(&hdr->line1.f.wake_count_, 1);
                continue;
              }
            {
              int mask = 0;
              if (evs[i].events & EPOLLIN)
                mask |= ___ZERO_GC_POLL_READ;
              if (evs[i].events & EPOLLOUT)
                mask |= ___ZERO_GC_POLL_WRITE;
              if (evs[i].events & EPOLLERR)
                mask |= ___ZERO_GC_POLL_ERR;
#ifdef EPOLLRDHUP
              if (evs[i].events & (EPOLLHUP | EPOLLRDHUP))
                mask |= ___ZERO_GC_POLL_HUP;
#else
              if (evs[i].events & EPOLLHUP)
                mask |= ___ZERO_GC_POLL_HUP;
#endif
              out_arr[2 * ready_out] = ___CAST(___S64, evs[i].data.u64);
              out_arr[2 * ready_out + 1] = ___CAST(___S64, mask);
              ready_out++;
            }
          }
      }
  }
#endif
  (void)wake_fd;

  /* Strict reverse unwind: unpin custody BEFORE leaving blocking_ffi & unpinning still. */
  zero_gc_poller_unpin (hdr);

  if (outer_block)
    {
      ___leave_blocking_ffi (___ps);
      ___still_obj_refcount_dec (out_s64vec);
      ___still_obj_refcount_dec (poller);
    }

  return poll_err ? ___FIX(-1) : ___FIX(ready_out);
#else
  (void)___ps; (void)poller; (void)out_s64vec;
  (void)max_events_obj; (void)timeout_us_obj;
  return ___FIX(-1);
#endif
}

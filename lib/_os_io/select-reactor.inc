/*---------------------------------------------------------------------------*/

/*
 * Per-processor persistent evented SMP I/O reactor (kqueue / epoll) and
 * dynamic condvar/descriptor scratch buffers.
 *
 * Eliminates fixed FD_SETSIZE and MAX_CONDVARS stack caps while preserving
 * POSIX select() parity (regular files, /dev/null, EBADF, fork() safety) and
 * monotonic FD-generation custody across descriptor close and reuse.
 */

#ifdef USE_POSIX

#if defined(USE_kqueue) || defined(USE_epoll)
typedef struct ___reactor_fd_slot_struct
  {
    unsigned char reg_mask;     /* 1=RD, 2=WR currently registered in kernel */
    unsigned char want_mask;    /* 1=RD, 2=WR requested in current round */
    unsigned char always_ready; /* 1=regular file / non-pollable fd */
    unsigned char in_reg;       /* 1=fd is currently listed in r->reg_fds[] */
    unsigned int reg_close_gen; /* per-fd close epoch when registered in kernel */
    ___device *want_dev;        /* borrowed device requesting fd in current round */
    ___WORD reg_gen;            /* device generation registered in kernel */
    ___WORD want_gen;           /* device generation requested in current round */
  } ___reactor_fd_slot;
#endif

typedef struct ___select_reactor_struct
  {
    ___atomic_word_box abort_fd; /* kq_fd (EVFILT_USER), wake_fd (epoll), or pipe fd */
#ifdef USE_kqueue
    int kq_fd;
    pid_t owner_pid;
    ___BOOL use_evfilt_user;
    struct kevent *changes;
    int changes_cap;
    struct kevent *events;
    int events_cap;
#elif defined(USE_epoll)
    int ep_fd;
    int wake_fd;
    pid_t owner_pid;
    struct epoll_event *events;
    int events_cap;
#elif defined(USE_poll)
    struct pollfd *pollfds;
    int pollfd_cap;
#endif
#if defined(USE_kqueue) || defined(USE_epoll)
    ___reactor_fd_slot *fd_slots;
    int fd_slots_cap;
    int *reg_fds;
    int reg_count;
    int reg_cap;
    int *want_fds;
    int want_count;
    int want_cap;
    int *dirty_fds;
    int dirty_count;
    int dirty_cap;
    ___BOOL dirty_overflow;
    ___fdbits *read_bits;
    ___fdbits *write_bits;
    int bits_cap; /* in FD bits, multiple of ___FDBITS */
#endif
    /* Dynamic condvar/device scratch buffers (replaces fixed MAX_CONDVARS arrays). */
    int dev_cap;
    ___device **devs;
    ___device **orig_devs;
    ___SCMOBJ *condvars;
    int *devs_next;
  } ___select_reactor;

___HIDDEN int reactor_grow_cap
   ___P((int cur,
         int need),
        (cur,
         need)
int cur;
int need;)
{
  int cap = (cur < 64) ? 64 : cur;
  if (need <= cap)
    return cap;
  if (need > (INT_MAX >> 1))
    return 0;
  while (cap < need)
    {
      if (cap > (INT_MAX >> 1))
        return need;
      cap <<= 1;
    }
  return cap;
}

___HIDDEN ___BOOL reactor_ensure_dev_cap
   ___P((___select_reactor *r,
         int need),
        (r,
         need)
___select_reactor *r;
int need;)
{
  int ncap;
  ___device **n_devs = NULL;
  ___device **n_orig = NULL;
  ___SCMOBJ *n_condvars = NULL;
  int *n_next = NULL;

  if (need <= r->dev_cap)
    return 1;
  ncap = reactor_grow_cap (r->dev_cap, need);
  if (ncap == 0)
    return 0;

  n_devs     = ___CAST(___device**, ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (___device*)));
  n_orig     = ___CAST(___device**, ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (___device*)));
  n_condvars = ___CAST(___SCMOBJ*,  ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (___SCMOBJ)));
  n_next     = ___CAST(int*,        ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (int)));

  if (!n_devs || !n_orig || !n_condvars || !n_next)
    {
      if (n_devs)     ___FREE_MEM (n_devs);
      if (n_orig)     ___FREE_MEM (n_orig);
      if (n_condvars) ___FREE_MEM (n_condvars);
      if (n_next)     ___FREE_MEM (n_next);
      return 0;
    }

  if (r->dev_cap > 0)
    {
      memcpy (n_devs,     r->devs,      (___SIZE_T)r->dev_cap * sizeof (___device*));
      memcpy (n_orig,     r->orig_devs, (___SIZE_T)r->dev_cap * sizeof (___device*));
      memcpy (n_condvars, r->condvars,  (___SIZE_T)r->dev_cap * sizeof (___SCMOBJ));
      memcpy (n_next,     r->devs_next, (___SIZE_T)r->dev_cap * sizeof (int));
      ___FREE_MEM (r->devs);
      ___FREE_MEM (r->orig_devs);
      ___FREE_MEM (r->condvars);
      ___FREE_MEM (r->devs_next);
    }

  r->devs = n_devs;
  r->orig_devs = n_orig;
  r->condvars = n_condvars;
  r->devs_next = n_next;
  r->dev_cap = ncap;
  return 1;
}

#if defined(USE_kqueue) || defined(USE_epoll)

___HIDDEN ___BOOL reactor_ensure_fd
   ___P((___select_reactor *r,
         int fd),
        (r,
         fd)
___select_reactor *r;
int fd;)
{
  int need = fd + 1;

  if (need > r->fd_slots_cap)
    {
      int ncap = reactor_grow_cap (r->fd_slots_cap, need);
      ___reactor_fd_slot *ns;
      if (ncap == 0)
        return 0;
      ns = ___CAST(___reactor_fd_slot*,
                   ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (___reactor_fd_slot)));
      if (ns == NULL)
        return 0;
      if (r->fd_slots_cap > 0)
        {
          memcpy (ns, r->fd_slots,
                  (___SIZE_T)r->fd_slots_cap * sizeof (___reactor_fd_slot));
          ___FREE_MEM (r->fd_slots);
        }
      memset (ns + r->fd_slots_cap, 0,
              (___SIZE_T)(ncap - r->fd_slots_cap) * sizeof (___reactor_fd_slot));
      r->fd_slots = ns;
      r->fd_slots_cap = ncap;
    }

  if (need > r->bits_cap)
    {
      int ncap = reactor_grow_cap (r->bits_cap, need);
      int nbytes;
      int obytes;
      ___fdbits *rb;
      ___fdbits *wb;
      if (ncap == 0)
        return 0;
      ncap = (ncap + ___FDBITS - 1) & ~(___FDBITS - 1);
      nbytes = ncap >> 3;
      obytes = r->bits_cap >> 3;
      rb = ___CAST(___fdbits*, ___ALLOC_MEM ((___SIZE_T)nbytes));
      wb = ___CAST(___fdbits*, ___ALLOC_MEM ((___SIZE_T)nbytes));
      if (!rb || !wb)
        {
          if (rb) ___FREE_MEM (rb);
          if (wb) ___FREE_MEM (wb);
          return 0;
        }
      if (obytes > 0)
        {
          memcpy (rb, r->read_bits, (___SIZE_T)obytes);
          memcpy (wb, r->write_bits, (___SIZE_T)obytes);
          ___FREE_MEM (r->read_bits);
          ___FREE_MEM (r->write_bits);
        }
      memset (___CAST(unsigned char*, rb) + obytes, 0, (___SIZE_T)(nbytes - obytes));
      memset (___CAST(unsigned char*, wb) + obytes, 0, (___SIZE_T)(nbytes - obytes));
      r->read_bits = rb;
      r->write_bits = wb;
      r->bits_cap = ncap;
    }

  return 1;
}

___HIDDEN ___BOOL reactor_ensure_int_vec
   ___P((int **vec,
         int *cap,
         int need),
        (vec,
         cap,
         need)
int **vec;
int *cap;
int need;)
{
  int ncap;
  int *nv;
  if (need <= *cap)
    return 1;
  ncap = reactor_grow_cap (*cap, need);
  if (ncap == 0)
    return 0;
  nv = ___CAST(int*, ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (int)));
  if (nv == NULL)
    return 0;
  if (*cap > 0)
    {
      memcpy (nv, *vec, (___SIZE_T)(*cap) * sizeof (int));
      ___FREE_MEM (*vec);
    }
  *vec = nv;
  *cap = ncap;
  return 1;
}

___HIDDEN void reactor_mark_ready
   ___P((___select_reactor *r,
         int fd,
         int rd,
         int wr),
        (r,
         fd,
         rd,
         wr)
___select_reactor *r;
int fd;
int rd;
int wr;)
{
  if (fd < 0 || fd >= r->bits_cap)
    return;
  if (!___FD_ISSET (fd, r->read_bits) && !___FD_ISSET (fd, r->write_bits))
    {
      if (reactor_ensure_int_vec (&r->dirty_fds, &r->dirty_cap, r->dirty_count + 1))
        r->dirty_fds[r->dirty_count++] = fd;
      else
        r->dirty_overflow = 1;
    }
  if (rd)
    ___FD_SET (fd, r->read_bits);
  if (wr)
    ___FD_SET (fd, r->write_bits);
}

___HIDDEN void reactor_clear_dirty
   ___P((___select_reactor *r),
        (r)
___select_reactor *r;)
{
  int k;
  if (r->dirty_overflow)
    {
      if (r->bits_cap > 0)
        {
          ___FD_ZERO (r->read_bits, r->bits_cap);
          ___FD_ZERO (r->write_bits, r->bits_cap);
        }
      r->dirty_overflow = 0;
      r->dirty_count = 0;
      return;
    }
  for (k = 0; k < r->dirty_count; k++)
    {
      int fd = r->dirty_fds[k];
      if (fd >= 0 && fd < r->bits_cap)
        {
          ___FD_CLR (fd, r->read_bits);
          ___FD_CLR (fd, r->write_bits);
        }
    }
  r->dirty_count = 0;
}

#ifdef USE_kqueue

___HIDDEN ___BOOL reactor_ensure_kevents
   ___P((struct kevent **arr,
         int *cap,
         int need),
        (arr,
         cap,
         need)
struct kevent **arr;
int *cap;
int need;)
{
  int ncap;
  struct kevent *na;
  if (need <= *cap)
    return 1;
  ncap = reactor_grow_cap (*cap, need);
  if (ncap == 0)
    return 0;
  na = ___CAST(struct kevent*, ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (struct kevent)));
  if (na == NULL)
    return 0;
  if (*cap > 0)
    {
      memcpy (na, *arr, (___SIZE_T)(*cap) * sizeof (struct kevent));
      ___FREE_MEM (*arr);
    }
  *arr = na;
  *cap = ncap;
  return 1;
}

___HIDDEN ___SCMOBJ reactor_open_kernel
   ___P((___processor_state ___ps,
         ___select_reactor *r),
        (___ps,
         r)
___processor_state ___ps;
___select_reactor *r;)
{
  int kq;
  int flags;

  (void)___ps;
  kq = kqueue ();
  if (kq < 0)
    return err_code_from_errno ();

  flags = fcntl (kq, F_GETFD, 0);
  if (flags >= 0)
    fcntl (kq, F_SETFD, flags | FD_CLOEXEC);

  r->kq_fd = kq;
  r->owner_pid = getpid ();
  r->use_evfilt_user = 0;

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT
#ifdef EVFILT_USER
  {
    struct kevent ev;
    EV_SET (&ev, 1, EVFILT_USER, EV_ADD | EV_ENABLE | EV_CLEAR, 0, 0, NULL);
    if (kevent (kq, &ev, 1, NULL, 0, NULL) == 0)
      {
        r->use_evfilt_user = 1;
        ___AW_STORE_RELEASE (&r->abort_fd, ___CAST(___WORD, kq));
      }
  }
#endif
  if (!r->use_evfilt_user)
    {
      struct kevent ev;
      if (___ps->os.select_abort.reading_fd < 0)
        {
          ___SCMOBJ e = ___open_half_duplex_pipe (&___ps->os.select_abort, 1);
          if (e != ___FIX(___NO_ERR))
            {
              close (kq);
              r->kq_fd = -1;
              return e;
            }
          if (___set_fd_blocking_mode (___ps->os.select_abort.writing_fd, 0) < 0 ||
              ___set_fd_blocking_mode (___ps->os.select_abort.reading_fd, 0) < 0)
            {
              ___SCMOBJ e2 = err_code_from_errno ();
              ___close_half_duplex_pipe (&___ps->os.select_abort, 2);
              ___ps->os.select_abort.reading_fd = -1;
              ___ps->os.select_abort.writing_fd = -1;
              close (kq);
              r->kq_fd = -1;
              return e2;
            }
        }
      EV_SET (&ev, ___CAST(___UWORD, ___ps->os.select_abort.reading_fd),
              EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0, NULL);
      if (kevent (kq, &ev, 1, NULL, 0, NULL) < 0)
        {
          ___SCMOBJ e2 = err_code_from_errno ();
          close (kq);
          r->kq_fd = -1;
          return e2;
        }
      ___AW_STORE_RELEASE (&r->abort_fd, ___CAST(___WORD, ___ps->os.select_abort.writing_fd));
    }
#endif

  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ reactor_ensure_open
   ___P((___processor_state ___ps,
         ___select_reactor *r),
        (___ps,
         r)
___processor_state ___ps;
___select_reactor *r;)
{
  pid_t cur = getpid ();
  if (r->kq_fd >= 0 && r->owner_pid == cur)
    return ___FIX(___NO_ERR);

  ___AW_STORE_RELEASE (&r->abort_fd, ___CAST(___WORD, -1));
  if (r->kq_fd >= 0 && r->owner_pid == cur)
    close (r->kq_fd);
  r->kq_fd = -1;
  if (r->fd_slots_cap > 0)
    memset (r->fd_slots, 0, (___SIZE_T)r->fd_slots_cap * sizeof (___reactor_fd_slot));
  r->reg_count = 0;
  r->want_count = 0;
  reactor_clear_dirty (r);
  return reactor_open_kernel (___ps, r);
}

#elif defined(USE_epoll)

___HIDDEN ___BOOL reactor_ensure_epoll_events
   ___P((___select_reactor *r,
         int need),
        (r,
         need)
___select_reactor *r;
int need;)
{
  int ncap;
  struct epoll_event *na;
  if (need <= r->events_cap)
    return 1;
  ncap = reactor_grow_cap (r->events_cap, need);
  if (ncap == 0)
    return 0;
  na = ___CAST(struct epoll_event*,
               ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (struct epoll_event)));
  if (na == NULL)
    return 0;
  if (r->events_cap > 0)
    ___FREE_MEM (r->events);
  r->events = na;
  r->events_cap = ncap;
  return 1;
}

___HIDDEN ___SCMOBJ reactor_open_kernel
   ___P((___processor_state ___ps,
         ___select_reactor *r),
        (___ps,
         r)
___processor_state ___ps;
___select_reactor *r;)
{
  int ep;
  int wfd = -1;

  (void)___ps;
  ep = epoll_create1 (EPOLL_CLOEXEC);
  if (ep < 0)
    return err_code_from_errno ();

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT
  wfd = eventfd (0, EFD_NONBLOCK | EFD_CLOEXEC);
  if (wfd < 0)
    {
      ___SCMOBJ e = err_code_from_errno ();
      close (ep);
      return e;
    }
  {
    struct epoll_event ev;
    memset (&ev, 0, sizeof (ev));
    ev.events = EPOLLIN;
    ev.data.fd = wfd;
    if (epoll_ctl (ep, EPOLL_CTL_ADD, wfd, &ev) < 0)
      {
        ___SCMOBJ e = err_code_from_errno ();
        close (wfd);
        close (ep);
        return e;
      }
  }
#endif

  r->ep_fd = ep;
  r->wake_fd = wfd;
  r->owner_pid = getpid ();
  ___AW_STORE_RELEASE (&r->abort_fd, ___CAST(___WORD, wfd));
  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ reactor_ensure_open
   ___P((___processor_state ___ps,
         ___select_reactor *r),
        (___ps,
         r)
___processor_state ___ps;
___select_reactor *r;)
{
  pid_t cur = getpid ();
  if (r->ep_fd >= 0 && r->owner_pid == cur)
    return ___FIX(___NO_ERR);

  ___AW_STORE_RELEASE (&r->abort_fd, ___CAST(___WORD, -1));
  if (r->wake_fd >= 0)
    {
      close (r->wake_fd);
      r->wake_fd = -1;
    }
  if (r->ep_fd >= 0)
    {
      close (r->ep_fd);
      r->ep_fd = -1;
    }
  if (r->fd_slots_cap > 0)
    memset (r->fd_slots, 0, (___SIZE_T)r->fd_slots_cap * sizeof (___reactor_fd_slot));
  r->reg_count = 0;
  r->want_count = 0;
  reactor_clear_dirty (r);
  return reactor_open_kernel (___ps, r);
}

#endif /* USE_kqueue / USE_epoll */
#endif /* defined(USE_kqueue) || defined(USE_epoll) */

___HIDDEN ___select_reactor *reactor_create
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___select_reactor *r =
    ___CAST(___select_reactor*, ___ALLOC_MEM (sizeof (___select_reactor)));
  if (r == NULL)
    return NULL;
  memset (r, 0, sizeof (___select_reactor));
  ___AW_INIT_SET (&r->abort_fd, ___CAST(___WORD, -1));
#ifdef USE_kqueue
  r->kq_fd = -1;
#elif defined(USE_epoll)
  r->ep_fd = -1;
  r->wake_fd = -1;
#endif
  if (!reactor_ensure_dev_cap (r, 64))
    {
      ___FREE_MEM (r);
      return NULL;
    }
#if defined(USE_kqueue) || defined(USE_epoll)
  if (!reactor_ensure_fd (r, 63) ||
      !reactor_ensure_int_vec (&r->reg_fds, &r->reg_cap, 64) ||
      !reactor_ensure_int_vec (&r->want_fds, &r->want_cap, 64) ||
      !reactor_ensure_int_vec (&r->dirty_fds, &r->dirty_cap, 64))
    goto fail;
#ifdef USE_kqueue
  if (!reactor_ensure_kevents (&r->changes, &r->changes_cap, 64) ||
      !reactor_ensure_kevents (&r->events, &r->events_cap, 64))
    goto fail;
#elif defined(USE_epoll)
  if (!reactor_ensure_epoll_events (r, 64))
    goto fail;
#endif
  if (reactor_open_kernel (___ps, r) != ___FIX(___NO_ERR))
    goto fail;
#else
  (void)___ps;
#endif
  return r;

#if defined(USE_kqueue) || defined(USE_epoll)
 fail:
  if (r->fd_slots)   ___FREE_MEM (r->fd_slots);
  if (r->reg_fds)    ___FREE_MEM (r->reg_fds);
  if (r->want_fds)   ___FREE_MEM (r->want_fds);
  if (r->dirty_fds)  ___FREE_MEM (r->dirty_fds);
  if (r->read_bits)  ___FREE_MEM (r->read_bits);
  if (r->write_bits) ___FREE_MEM (r->write_bits);
#ifdef USE_kqueue
  if (r->changes)    ___FREE_MEM (r->changes);
  if (r->events)     ___FREE_MEM (r->events);
#elif defined(USE_epoll)
  if (r->events)     ___FREE_MEM (r->events);
#endif
  if (r->devs)       ___FREE_MEM (r->devs);
  if (r->orig_devs)  ___FREE_MEM (r->orig_devs);
  if (r->condvars)   ___FREE_MEM (r->condvars);
  if (r->devs_next)  ___FREE_MEM (r->devs_next);
  ___FREE_MEM (r);
  return NULL;
#endif
}

___HIDDEN void reactor_destroy
   ___P((___select_reactor *r),
        (r)
___select_reactor *r;)
{
  if (r == NULL)
    return;
  ___AW_STORE_RELEASE (&r->abort_fd, ___CAST(___WORD, -1));
#ifdef USE_kqueue
  if (r->kq_fd >= 0 && r->owner_pid == getpid ())
    close (r->kq_fd);
  if (r->changes)    ___FREE_MEM (r->changes);
  if (r->events)     ___FREE_MEM (r->events);
#elif defined(USE_epoll)
  if (r->wake_fd >= 0) close (r->wake_fd);
  if (r->ep_fd >= 0)   close (r->ep_fd);
  if (r->events)     ___FREE_MEM (r->events);
#elif defined(USE_poll)
  if (r->pollfds)    ___FREE_MEM (r->pollfds);
#endif
#if defined(USE_kqueue) || defined(USE_epoll)
  if (r->fd_slots)   ___FREE_MEM (r->fd_slots);
  if (r->reg_fds)    ___FREE_MEM (r->reg_fds);
  if (r->want_fds)   ___FREE_MEM (r->want_fds);
  if (r->dirty_fds)  ___FREE_MEM (r->dirty_fds);
  if (r->read_bits)  ___FREE_MEM (r->read_bits);
  if (r->write_bits) ___FREE_MEM (r->write_bits);
#endif
  if (r->devs)       ___FREE_MEM (r->devs);
  if (r->orig_devs)  ___FREE_MEM (r->orig_devs);
  if (r->condvars)   ___FREE_MEM (r->condvars);
  if (r->devs_next)  ___FREE_MEM (r->devs_next);
  ___FREE_MEM (r);
}

#endif /* USE_POSIX */

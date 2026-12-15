/*---------------------------------------------------------------------------*/


___io_module ___io_mod =
{
  0,
  0

#ifdef ___IO_MODULE_INIT
  ___IO_MODULE_INIT
#endif
};


/*---------------------------------------------------------------------------*/

#ifdef USE_POSIX

___HIDDEN int ___fdset_realloc
   ___P((___processor_state ___ps,
         int newsize),
        (___ps,
         newsize)
___processor_state ___ps;
int newsize;)
{
  void *readfds = NULL;
  void *writefds = NULL;
  void *exceptfds = NULL;

  if (newsize > 0)
    {
      int newbytes = ___CEILING_DIV(newsize,8);

      readfds  = ___ALLOC_MEM(newbytes);
      if (readfds == NULL)
        goto error;

      writefds = ___ALLOC_MEM(newbytes);
      if (writefds == NULL)
        goto error;

#ifdef USE_exceptfds
      exceptfds = ___ALLOC_MEM(newbytes);
      if (exceptfds == NULL)
        goto error;
#endif
    }

  if (___ps->os.fdset.readfds != NULL)
    ___FREE_MEM(___ps->os.fdset.readfds);

  if (___ps->os.fdset.writefds != NULL)
    ___FREE_MEM(___ps->os.fdset.writefds);

#ifdef USE_exceptfds
  if (___ps->os.fdset.exceptfds != NULL)
    ___FREE_MEM(___ps->os.fdset.exceptfds);
#endif

  ___ps->os.fdset.readfds = readfds;
  ___ps->os.fdset.writefds = writefds;
  ___ps->os.fdset.exceptfds = exceptfds;
  ___ps->os.fdset.size = newsize;

  return 1;

 error:
  if (readfds != NULL)
    ___FREE_MEM(readfds);
  if (writefds != NULL)
    ___FREE_MEM(writefds);
  if (exceptfds != NULL)
    ___FREE_MEM(exceptfds);

  return 0;
}

___HIDDEN int ___fdset_init
   ___P((___processor_state ___ps),
        (ps)
___processor_state ___ps;)
{
  int size = ___VMSTATE_FROM_PSTATE(___ps)->os.fdset.size;

  ___ps->os.fdset.readfds = NULL;
  ___ps->os.fdset.writefds = NULL;
  ___ps->os.fdset.exceptfds = NULL;
  ___ps->os.fdset.size = 0;

  return ___fdset_realloc (___ps, size);
}

___HIDDEN void ___fdset_cleanup
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___fdset_realloc (___ps, 0);
}

#endif

#ifdef USE_FDSET_RESIZING

void ___fdset_resize_pstate
   ___P((___processor_state ___ps,
         int maxfd),
        (___ps,
         maxfd)
___processor_state ___ps;
int maxfd;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int newsize;
  int coord_id = ___sync_coordinator_id(___vms);
  int is_coord = (___PROCESSOR_ID(___ps, ___vms) == coord_id);

  newsize = ___vms->os.fdset.size;
  while (maxfd >= newsize)
    newsize = ___CEILING_DIV(3 * newsize, 2);
  /* align newsize to ___fdbits word boundaries */
  newsize = (newsize + ___FDBITS - 1) & ~(___FDBITS - 1);

  if (is_coord)
    ___vms->os.fdset.overflow = 0;

  BARRIER();

  if (newsize > ___ps->os.fdset.size && !___fdset_realloc (___ps, newsize))
    ___vms->os.fdset.overflow = 1;

  if (is_coord)
    {
      int k;
      for (k = 0; k < ___vms->processor_count; k++)
        if (!___sync_processor_active(___vms, k))
          {
            ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
            if (newsize > pps->os.fdset.size && !___fdset_realloc (pps, newsize))
              ___vms->os.fdset.overflow = 1;
          }
    }

  BARRIER();

  if (!___vms->os.fdset.overflow && is_coord)
    ___vms->os.fdset.size = newsize;

}

#endif


/*---------------------------------------------------------------------------*/

/* Device groups. */

___HIDDEN ___MUTEX device_group_mutex;
___HIDDEN ___BOOL device_group_mutex_ready = 0;

#ifndef ___CONDVAR_BROADCAST
#define ___CONDVAR_BROADCAST(cv) ___CONDVAR_SIGNAL(cv)
#endif

typedef struct ___device_select_entry_struct
  {
    ___processor_state ps;
    ___device **devs;
    int count;
    struct ___device_select_entry_struct *prev;
    struct ___device_select_entry_struct *next;
  } ___device_select_entry;

___HIDDEN ___MUTEX device_select_mutex;
___HIDDEN ___CONDVAR device_select_cond;
___HIDDEN ___BOOL device_select_mutex_ready = 0;
___HIDDEN ___device_select_entry *active_select_list = NULL;
___HIDDEN ___U64 global_device_gen = 0;

___HIDDEN ___U64 next_device_gen ___PVOID
{
  ___U64 g;
  if (device_select_mutex_ready)
    ___MUTEX_LOCK (device_select_mutex);
  g = ++global_device_gen;
  if (device_select_mutex_ready)
    ___MUTEX_UNLOCK (device_select_mutex);
  return g;
}

#ifdef USE_POSIX

/* -------------------------------------------------------------------------
 * Persistent Per-Processor Evented SMP I/O Reactor (kqueue /
 * epoll) + Dynamic Unlimited Condvar/FD Scratch Buffers + O(ready) Bitmap
 * Clearing + Monotonic FD-Generation Custody (zero FD_SETSIZE / MAX_CONDVARS
 * cap, zero 232 KiB C stack frame, fork()-safe).
 * ------------------------------------------------------------------------- */

#if defined(USE_kqueue) || defined(USE_epoll)
typedef struct ___reactor_fd_slot_struct
  {
    unsigned char reg_mask;     /* 1=RD, 2=WR currently registered in kernel */
    unsigned char want_mask;    /* 1=RD, 2=WR requested in current round */
    unsigned char always_ready; /* 1=regular file / EPERM / non-pollable */
    unsigned char in_reg;       /* 1=fd is currently listed in r->reg_fds[] */
    ___U64 reg_gen;             /* device generation registered in kernel */
    ___U64 want_gen;            /* device generation requested in current round */
  } ___reactor_fd_slot;
#endif

typedef struct ___select_reactor_struct
  {
    ___WORD abort_fd; /* atomic: kq_fd (EVFILT_USER), wake_fd (epoll), or pipe writing_fd */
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
    ___fdbits *read_bits;
    ___fdbits *write_bits;
    int bits_cap; /* in FD bits, multiple of ___FDBITS */
#endif
    /* Dynamic unlimited condvar / device buffers (replaces MAX_CONDVARS stack arrays). */
    int dev_cap;
    ___device **devs;
    ___device **orig_devs;
    unsigned char *dev_dirs;
    int *devs_next;
    unsigned char *dev_borrow;
    ___device **saved_devs;
    ___device **ready_devs;
    unsigned char *ready_dirs;
    ___device **hash_devs;
    unsigned char *hash_dirs;
    int hash_cap;
  } ___select_reactor;

___HIDDEN int reactor_grow_cap (int cur, int need)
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

___HIDDEN ___BOOL reactor_ensure_dev_cap (___select_reactor *r, int need)
{
  int ncap;
  ___device **n_devs = NULL;
  ___device **n_orig = NULL;
  unsigned char *n_dirs = NULL;
  int *n_next = NULL;
  unsigned char *n_borrow = NULL;
  ___device **n_saved = NULL;
  ___device **n_rdevs = NULL;
  unsigned char *n_rdirs = NULL;

  if (need <= r->dev_cap)
    return 1;
  ncap = reactor_grow_cap (r->dev_cap, need);
  if (ncap == 0)
    return 0;

  n_devs   = ___CAST(___device**, ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (___device*)));
  n_orig   = ___CAST(___device**, ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (___device*)));
  n_dirs   = ___CAST(unsigned char*, ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (unsigned char)));
  n_next   = ___CAST(int*, ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (int)));
  n_borrow = ___CAST(unsigned char*, ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (unsigned char)));
  n_saved  = ___CAST(___device**, ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (___device*)));
  n_rdevs  = ___CAST(___device**, ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (___device*)));
  n_rdirs  = ___CAST(unsigned char*, ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (unsigned char)));

  if (!n_devs || !n_orig || !n_dirs || !n_next || !n_borrow || !n_saved || !n_rdevs || !n_rdirs)
    {
      if (n_devs) ___FREE_MEM (n_devs);
      if (n_orig) ___FREE_MEM (n_orig);
      if (n_dirs) ___FREE_MEM (n_dirs);
      if (n_next) ___FREE_MEM (n_next);
      if (n_borrow) ___FREE_MEM (n_borrow);
      if (n_saved) ___FREE_MEM (n_saved);
      if (n_rdevs) ___FREE_MEM (n_rdevs);
      if (n_rdirs) ___FREE_MEM (n_rdirs);
      return 0;
    }

  if (r->dev_cap > 0)
    {
      memcpy (n_devs,   r->devs,      (___SIZE_T)r->dev_cap * sizeof (___device*));
      memcpy (n_orig,   r->orig_devs, (___SIZE_T)r->dev_cap * sizeof (___device*));
      memcpy (n_dirs,   r->dev_dirs,  (___SIZE_T)r->dev_cap * sizeof (unsigned char));
      memcpy (n_next,   r->devs_next, (___SIZE_T)r->dev_cap * sizeof (int));
      memcpy (n_borrow, r->dev_borrow,(___SIZE_T)r->dev_cap * sizeof (unsigned char));
      memcpy (n_saved,  r->saved_devs,(___SIZE_T)r->dev_cap * sizeof (___device*));
      memcpy (n_rdevs,  r->ready_devs,(___SIZE_T)r->dev_cap * sizeof (___device*));
      memcpy (n_rdirs,  r->ready_dirs,(___SIZE_T)r->dev_cap * sizeof (unsigned char));
      ___FREE_MEM (r->devs);
      ___FREE_MEM (r->orig_devs);
      ___FREE_MEM (r->dev_dirs);
      ___FREE_MEM (r->devs_next);
      ___FREE_MEM (r->dev_borrow);
      ___FREE_MEM (r->saved_devs);
      ___FREE_MEM (r->ready_devs);
      ___FREE_MEM (r->ready_dirs);
    }

  r->devs = n_devs;
  r->orig_devs = n_orig;
  r->dev_dirs = n_dirs;
  r->devs_next = n_next;
  r->dev_borrow = n_borrow;
  r->saved_devs = n_saved;
  r->ready_devs = n_rdevs;
  r->ready_dirs = n_rdirs;
  r->dev_cap = ncap;
  return 1;
}

___HIDDEN ___BOOL reactor_ensure_hash_cap (___select_reactor *r, int ready_count)
{
  int need = ready_count * 2 + 1;
  int ncap = 32;
  ___device **hd;
  unsigned char *hdir;

  if (need <= r->hash_cap)
    return 1;
  if (need > (INT_MAX >> 1))
    return 0;
  while (ncap < need)
    ncap <<= 1;

  hd = ___CAST(___device**, ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (___device*)));
  hdir = ___CAST(unsigned char*, ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (unsigned char)));
  if (!hd || !hdir)
    {
      if (hd) ___FREE_MEM (hd);
      if (hdir) ___FREE_MEM (hdir);
      return 0;
    }
  if (r->hash_devs) ___FREE_MEM (r->hash_devs);
  if (r->hash_dirs) ___FREE_MEM (r->hash_dirs);
  r->hash_devs = hd;
  r->hash_dirs = hdir;
  r->hash_cap = ncap;
  return 1;
}

#if defined(USE_kqueue) || defined(USE_epoll)

___HIDDEN ___BOOL reactor_ensure_fd (___select_reactor *r, int fd)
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

___HIDDEN ___BOOL reactor_ensure_int_vec (int **vec, int *cap, int need)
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

___HIDDEN void reactor_mark_ready (___select_reactor *r, int fd, int rd, int wr)
{
  if (fd < 0 || fd >= r->bits_cap)
    return;
  if (!___FD_ISSET (fd, r->read_bits) && !___FD_ISSET (fd, r->write_bits))
    {
      if (reactor_ensure_int_vec (&r->dirty_fds, &r->dirty_cap, r->dirty_count + 1))
        r->dirty_fds[r->dirty_count++] = fd;
    }
  if (rd)
    ___FD_SET (fd, r->read_bits);
  if (wr)
    ___FD_SET (fd, r->write_bits);
}

___HIDDEN void reactor_clear_dirty (___select_reactor *r)
{
  int k;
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

___HIDDEN ___BOOL reactor_ensure_kevents (struct kevent **arr, int *cap, int need)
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

___HIDDEN ___SCMOBJ reactor_open_kernel (___processor_state ___ps, ___select_reactor *r)
{
  int kq;
  int flags;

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
        ___WORD_STORE_RELEASE (&r->abort_fd, ___CAST(___WORD, kq));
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
      EV_SET (&ev, ___CAST(uintptr_t, ___ps->os.select_abort.reading_fd),
              EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0, NULL);
      if (kevent (kq, &ev, 1, NULL, 0, NULL) < 0)
        {
          ___SCMOBJ e2 = err_code_from_errno ();
          close (kq);
          r->kq_fd = -1;
          return e2;
        }
      ___WORD_STORE_RELEASE (&r->abort_fd, ___CAST(___WORD, ___ps->os.select_abort.writing_fd));
    }
#endif

  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ reactor_ensure_open (___processor_state ___ps, ___select_reactor *r)
{
  pid_t cur = getpid ();
  if (r->kq_fd >= 0 && r->owner_pid == cur)
    return ___FIX(___NO_ERR);

  ___WORD_STORE_RELEASE (&r->abort_fd, ___CAST(___WORD, -1));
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

___HIDDEN ___BOOL reactor_ensure_epoll_events (___select_reactor *r, int need)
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

___HIDDEN ___SCMOBJ reactor_open_kernel (___processor_state ___ps, ___select_reactor *r)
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
  ___WORD_STORE_RELEASE (&r->abort_fd, ___CAST(___WORD, wfd));
  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ reactor_ensure_open (___processor_state ___ps, ___select_reactor *r)
{
  pid_t cur = getpid ();
  if (r->ep_fd >= 0 && r->owner_pid == cur)
    return ___FIX(___NO_ERR);

  ___WORD_STORE_RELEASE (&r->abort_fd, ___CAST(___WORD, -1));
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

___HIDDEN ___select_reactor *reactor_create (___processor_state ___ps)
{
  ___select_reactor *r =
    ___CAST(___select_reactor*, ___ALLOC_MEM (sizeof (___select_reactor)));
  if (r == NULL)
    return NULL;
  memset (r, 0, sizeof (___select_reactor));
  r->abort_fd = ___CAST(___WORD, -1);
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
    {
      goto fail;
    }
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
  if (r->fd_slots) ___FREE_MEM (r->fd_slots);
  if (r->reg_fds) ___FREE_MEM (r->reg_fds);
  if (r->want_fds) ___FREE_MEM (r->want_fds);
  if (r->dirty_fds) ___FREE_MEM (r->dirty_fds);
  if (r->read_bits) ___FREE_MEM (r->read_bits);
  if (r->write_bits) ___FREE_MEM (r->write_bits);
#ifdef USE_kqueue
  if (r->changes) ___FREE_MEM (r->changes);
  if (r->events) ___FREE_MEM (r->events);
#elif defined(USE_epoll)
  if (r->events) ___FREE_MEM (r->events);
#endif
  if (r->devs) ___FREE_MEM (r->devs);
  if (r->orig_devs) ___FREE_MEM (r->orig_devs);
  if (r->dev_dirs) ___FREE_MEM (r->dev_dirs);
  if (r->devs_next) ___FREE_MEM (r->devs_next);
  if (r->dev_borrow) ___FREE_MEM (r->dev_borrow);
  if (r->saved_devs) ___FREE_MEM (r->saved_devs);
  if (r->ready_devs) ___FREE_MEM (r->ready_devs);
  if (r->ready_dirs) ___FREE_MEM (r->ready_dirs);
  if (r->hash_devs) ___FREE_MEM (r->hash_devs);
  if (r->hash_dirs) ___FREE_MEM (r->hash_dirs);
  ___FREE_MEM (r);
  return NULL;
#endif
}

___HIDDEN void reactor_destroy (___select_reactor *r)
{
  if (r == NULL)
    return;
  ___WORD_STORE_RELEASE (&r->abort_fd, ___CAST(___WORD, -1));
#ifdef USE_kqueue
  if (r->kq_fd >= 0 && r->owner_pid == getpid ())
    close (r->kq_fd);
  if (r->changes) ___FREE_MEM (r->changes);
  if (r->events) ___FREE_MEM (r->events);
#elif defined(USE_epoll)
  if (r->wake_fd >= 0) close (r->wake_fd);
  if (r->ep_fd >= 0) close (r->ep_fd);
  if (r->events) ___FREE_MEM (r->events);
#elif defined(USE_poll)
  if (r->pollfds) ___FREE_MEM (r->pollfds);
#endif
#if defined(USE_kqueue) || defined(USE_epoll)
  if (r->fd_slots) ___FREE_MEM (r->fd_slots);
  if (r->reg_fds) ___FREE_MEM (r->reg_fds);
  if (r->want_fds) ___FREE_MEM (r->want_fds);
  if (r->dirty_fds) ___FREE_MEM (r->dirty_fds);
  if (r->read_bits) ___FREE_MEM (r->read_bits);
  if (r->write_bits) ___FREE_MEM (r->write_bits);
#endif
  if (r->devs) ___FREE_MEM (r->devs);
  if (r->orig_devs) ___FREE_MEM (r->orig_devs);
  if (r->dev_dirs) ___FREE_MEM (r->dev_dirs);
  if (r->devs_next) ___FREE_MEM (r->devs_next);
  if (r->dev_borrow) ___FREE_MEM (r->dev_borrow);
  if (r->saved_devs) ___FREE_MEM (r->saved_devs);
  if (r->ready_devs) ___FREE_MEM (r->ready_devs);
  if (r->ready_dirs) ___FREE_MEM (r->ready_dirs);
  if (r->hash_devs) ___FREE_MEM (r->hash_devs);
  if (r->hash_dirs) ___FREE_MEM (r->hash_dirs);
  ___FREE_MEM (r);
}

#endif /* USE_POSIX */

___HIDDEN void device_add_ref ___P((___device *self),());
___SCMOBJ ___device_release ___P((___device *self),());

#ifdef USE_POSIX
___HIDDEN ___MUTEX process_reap_mutex;
___HIDDEN ___BOOL process_reap_mutex_ready = 0;
___HIDDEN ___MUTEX process_fork_mutex;
___HIDDEN ___BOOL process_fork_mutex_ready = 0;
___HIDDEN ___VOLATILE ___WORD sigchld_pending = 0;

typedef struct ___orphan_pid_node_struct
  {
    pid_t pid;
    struct ___orphan_pid_node_struct *next;
  } ___orphan_pid_node;

___HIDDEN ___orphan_pid_node *orphan_pid_list = NULL;

___HIDDEN void drain_orphan_pids_locked ___PVOID
{
  ___orphan_pid_node **pp = &orphan_pid_list;

  while (*pp != NULL)
    {
      ___orphan_pid_node *node = *pp;
      int status;
      pid_t r = ___waitpid_no_EINTR (node->pid, &status, WNOHANG);

      if ((r == node->pid && (WIFEXITED(status) || WIFSIGNALED(status))) ||
          (r < 0 && errno == ECHILD))
        {
          *pp = node->next;
          ___FREE_MEM(node);
        }
      else
        pp = &node->next;
    }
}
#endif


___SCMOBJ ___device_group_setup
   ___P((___device_group **dgroup),
        (dgroup)
___device_group **dgroup;)
{
  ___SCMOBJ e;
  ___device_group *g;

  g = ___CAST(___device_group*,
              ___ALLOC_MEM(sizeof (___device_group)));

  if (g == NULL)
    return ___FIX(___HEAP_OVERFLOW_ERR);

  g->list = NULL;

  *dgroup = g;

  return ___FIX(___NO_ERR);
}


void ___device_group_cleanup
   ___P((___device_group *dgroup),
        (dgroup)
___device_group *dgroup;)
{
  for (;;)
    {
      ___device *head;

      if (device_group_mutex_ready)
        ___MUTEX_LOCK (device_group_mutex);
      head = dgroup->list;
      if (device_group_mutex_ready)
        ___MUTEX_UNLOCK (device_group_mutex);

      if (head == NULL)
        break;
      if (___device_cleanup (head) != ___FIX(___NO_ERR))
        break;
    }

  ___FREE_MEM(dgroup);
}


void ___device_add_to_group
   ___P((___device_group *dgroup,
         ___device *dev),
        (dgroup,
         dev)
___device_group *dgroup;
___device *dev;)
{
  ___device *head;
  ___U64 gen = next_device_gen ();

  if (device_group_mutex_ready)
    ___MUTEX_LOCK (device_group_mutex);

  dev->close_pending_mask = 0;
  dev->select_active = 0;
  dev->close_in_progress = 0;
  dev->close_waiters = 0;
  dev->dev_gen = gen;

  head = dgroup->list;

  dev->group = dgroup;

  if (head == NULL)
    {
      dev->next = dev;
      dev->prev = dev;
      dgroup->list = dev;
    }
  else
    {
      ___device *tail = head->prev;
      dev->next = head;
      dev->prev = tail;
      tail->next = dev;
      head->prev = dev;
    }

  if (device_group_mutex_ready)
    ___MUTEX_UNLOCK (device_group_mutex);
}

___HIDDEN ___BOOL device_remove_from_group_if_member
   ___P((___device *dev),
        (dev)
___device *dev;)
{
  ___BOOL removed = 0;

  if (device_group_mutex_ready)
    ___MUTEX_LOCK (device_group_mutex);

  if (dev->group != NULL)
    {
      ___device_group *dgroup = dev->group;
      ___device *prev = dev->prev;
      ___device *next = dev->next;

      if (prev == dev)
        dgroup->list = NULL;
      else
        {
          if (dgroup->list == dev)
            dgroup->list = next;
          prev->next = next;
          next->prev = prev;
          dev->next = dev;
          dev->prev = dev;
        }

      dev->group = NULL;
      removed = 1;
    }

  if (device_group_mutex_ready)
    ___MUTEX_UNLOCK (device_group_mutex);

  return removed;
}

void ___device_remove_from_group
   ___P((___device *dev),
        (dev)
___device *dev;)
{
  (void)device_remove_from_group_if_member (dev);
}

___device_group *___global_device_group ___PVOID
{
  return ___io_mod.dgroup;
}



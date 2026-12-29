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
____processor_state ___ps;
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

  newsize = ___vms->os.fdset.size;
  while (maxfd >= newsize)
    newsize = ___CEILING_DIV(3 * newsize, 2);
  /* align newsize to ___fdbits word boundaries */
  newsize = (newsize + ___FDBITS - 1) & ~(___FDBITS - 1);

  if (___PROCESSOR_ID(___ps, ___vms) == 0)
    ___vms->os.fdset.overflow = 0;

  BARRIER();

  if (newsize > ___ps->os.fdset.size && !___fdset_realloc (___ps, newsize))
    ___vms->os.fdset.overflow = 1;

  BARRIER();

  if (!___vms->os.fdset.overflow && ___PROCESSOR_ID(___ps, ___vms) == 0)
    ___vms->os.fdset.size = newsize;

}

#endif


/*---------------------------------------------------------------------------*/

/*
 * Waiting for devices with epoll.
 *
 * With select and poll each wait gives the kernel all the devices again,
 * and the kernel and the runtime system visit each of them, so a wait
 * costs more the more devices there are.  With epoll the kernel keeps
 * the set of file descriptors between waits and a wait costs only what
 * is ready.
 *
 * - The set is level triggered.  A file descriptor stays in it after it
 *   was ready, because the same thread usually waits for it again soon.
 *   One that is ready when nobody waits for it is taken out.
 *
 * - The I/O condition variables of sockets and raw devices are "in the
 *   set": they aren't visited until their file descriptor is ready.
 *   Those of other devices (that are polled at intervals, that have
 *   timeouts, etc) are visited at each wait, as with select, but their
 *   file descriptors are waited for through the set.
 *
 * - The kernel forgets a file descriptor by itself only when all its
 *   duplicates are closed, which a child process may delay, so it is
 *   removed explicitly before it is closed.
 *
 * - A child process created by fork shares the set with its parent, so
 *   it must not change it: it begins with a new one.
 */

#ifdef USE_epoll

#define EPOLL_BIT(for_op) (1 << (for_op))
#define EPOLL_READING EPOLL_BIT(FOR_READING)
#define EPOLL_WRITING EPOLL_BIT(FOR_WRITING)
#define EPOLL_MAX_EVENTS 512

typedef struct epoll_entry_struct
  {
    ___device *devs[2];  /* devices whose condvar is in the set */
    unsigned long long since[2]; /* order in which the condvars were added */
    unsigned long long wait[2]; /* last wait of another device for this fd */
    int next_closed;     /* next fd of the list of closed ones, or -1 */
    unsigned char armed; /* operations the kernel's set has */
    unsigned char closed; /* operations whose device was closed */
  } epoll_entry;

___HIDDEN struct
  {
    int state;            /* ___EPOLL_OFF, etc */
    int fd;               /* the epoll set, or -1 */
    ___BOOL fork_handled; /* was the fork handler installed? */
    ___BOOL no_pwait2;    /* does the kernel lack epoll_pwait2? */
    unsigned long long wait;  /* number of the current wait, from 1 */
    unsigned long long added; /* number of condvars added so far */
    epoll_entry *entries; /* indexed by file descriptor */
    int nb_entries;
    int closed;           /* list of fds with a closed device, or -1 */
    int ready[2*EPOLL_MAX_EVENTS]; /* 2*fd+for_op of each that is ready */
    int nb_ready;
    int next_ready;
    struct epoll_event events[EPOLL_MAX_EVENTS];
  } epoll_mod = { ___EPOLL_OFF, -1 };

___HIDDEN void epoll_device_closed
   ___P((___device *self),
        ());



___HIDDEN epoll_entry *epoll_get_entry
   ___P((int fd),
        (fd)
int fd;)
{
  int i = epoll_mod.nb_entries;

  if (fd < 0)
    return NULL;

  if (fd >= i)
    {
      int n = (i == 0) ? 256 : i;
      epoll_entry *entries;

      while (n <= fd)
        n *= 2;

      entries = ___CAST(epoll_entry*, ___ALLOC_MEM(n * sizeof (epoll_entry)));

      if (entries == NULL)
        return NULL;

      if (i > 0)
        {
          memcpy (entries, epoll_mod.entries, i * sizeof (epoll_entry));
          ___FREE_MEM(epoll_mod.entries);
        }

      memset (entries+i, 0, (n-i) * sizeof (epoll_entry));

      epoll_mod.entries = entries;
      epoll_mod.nb_entries = n;
    }

  return epoll_mod.entries + fd;
}


/*
 * Make the operations "want" those that the kernel's set has for the
 * file descriptor.  Returns 0 or an errno.
 */

___HIDDEN int epoll_arm
   ___P((int fd,
         epoll_entry *entry,
         int want),
        (fd,
         entry,
         want)
int fd;
epoll_entry *entry;
int want;)
{
  struct epoll_event ev;
  int op;

  if (entry->armed == want)
    return 0;

  memset (&ev, 0, sizeof (ev));
  ev.data.fd = fd;

  if (want == 0)
    op = EPOLL_CTL_DEL;
  else
    {
      if (want & EPOLL_READING)
        ev.events |= EPOLLIN;
      if (want & EPOLL_WRITING)
        ev.events |= EPOLLOUT;
      op = (entry->armed == 0) ? EPOLL_CTL_ADD : EPOLL_CTL_MOD;
    }

  entry->armed = want;

  if (epoll_ctl (epoll_mod.fd, op, fd, &ev) < 0)
    {
      /*
       * The set isn't as expected when a file descriptor was closed, and
       * possibly opened again, by other code than the runtime system.
       */

      if (op == EPOLL_CTL_ADD && errno == EEXIST)
        op = EPOLL_CTL_MOD;
      else if (op == EPOLL_CTL_MOD && errno == ENOENT)
        op = EPOLL_CTL_ADD;
      else
        {
          entry->armed = 0;
          return errno;
        }

      if (epoll_ctl (epoll_mod.fd, op, fd, &ev) < 0)
        {
          entry->armed = 0;
          return errno;
        }
    }

  return 0;
}


/* Is it an error that would happen for any file descriptor? */

___HIDDEN ___BOOL epoll_exhausted
   ___P((int err),
        (err)
int err;)
{
  return err == ENOSPC || err == ENOMEM;
}


/* Called when a file descriptor is about to be closed. */

void ___epoll_fd_closing
   ___P((int fd),
        (fd)
int fd;)
{
  if (epoll_mod.state == ___EPOLL_ON &&
      fd >= 0 &&
      fd < epoll_mod.nb_entries)
    epoll_arm (fd, epoll_mod.entries + fd, 0); /* ignore error */
}


/*
 * Called when a device is created for a file descriptor.  If it seems
 * to be in the set it was closed by other code than the runtime system,
 * or it already has another device.
 */

void ___epoll_fd_opened
   ___P((int fd),
        (fd)
int fd;)
{
  if (epoll_mod.state == ___EPOLL_ON &&
      fd >= 0 &&
      fd < epoll_mod.nb_entries)
    {
      epoll_entry *entry = epoll_mod.entries + fd;

      if (entry->armed != 0)
        {
          int want = 0;

          if (entry->devs[FOR_READING] != NULL)
            want |= EPOLL_READING;
          if (entry->devs[FOR_WRITING] != NULL)
            want |= EPOLL_WRITING;

          epoll_arm (fd, entry, 0); /* ignore error */
          epoll_arm (fd, entry, want); /* ignore error */
        }
    }
}


/* Wait for a device that isn't in the set, during this wait only. */

___HIDDEN void epoll_select_fd
   ___P((___device_select_state *state,
         int fd,
         int for_op),
        (state,
         fd,
         for_op)
___device_select_state *state;
int fd;
int for_op;)
{
  epoll_entry *entry = epoll_get_entry (fd);
  int err = ENOMEM;

  if (entry != NULL)
    {
      err = epoll_arm (fd, entry, entry->armed | EPOLL_BIT(for_op));

      if (err == 0)
        {
          entry->wait[for_op] = epoll_mod.wait;
          return;
        }

      if (entry->devs[!for_op] != NULL)
        epoll_arm (fd, entry, EPOLL_BIT(!for_op)); /* ignore error */
    }

  state->timeout = ___time_mod.time_neg_infinity;

  if (err == EPERM)
    {
      /* regular files, etc are always ready */

      if (for_op == FOR_READING)
        ___FD_SET(fd, state->readfds);
      else
        ___FD_SET(fd, state->writefds);
    }
  else if (epoll_exhausted (err))
    epoll_mod.state = ___EPOLL_STOPPING; /* go on without epoll */
  else
    state->epoll_errno = err;
}


/*
 * Wait until a file descriptor is ready or the time interval has
 * elapsed (tv is NULL when it is infinite).  Returns the number of
 * events, or -1.
 */

___HIDDEN int epoll_wait_tv
   ___P((struct timeval *tv),
        (tv)
struct timeval *tv;)
{
  struct timespec ts;

  if (tv == NULL)
    return epoll_wait (epoll_mod.fd, epoll_mod.events, EPOLL_MAX_EVENTS, -1);

  if (tv->tv_sec < 0 || (tv->tv_sec == 0 && tv->tv_usec == 0))
    return epoll_wait (epoll_mod.fd, epoll_mod.events, EPOLL_MAX_EVENTS, 0);

#ifdef SYS_epoll_pwait2

  /*
   * The C library may not have epoll_pwait2, and the kernel has it since
   * Linux 5.11.  Sandboxes that don't know it refuse it with EPERM.
   */

  if (!epoll_mod.no_pwait2)
    {
      struct
        {
          long long tv_sec;
          long long tv_nsec;
        } ts64;
      int n;

      ts64.tv_sec = tv->tv_sec;
      ts64.tv_nsec = tv->tv_usec * 1000;

      n = syscall (SYS_epoll_pwait2,
                   epoll_mod.fd,
                   epoll_mod.events,
                   EPOLL_MAX_EVENTS,
                   &ts64,
                   NULL,
                   0);

      if (n >= 0 || (errno != ENOSYS && errno != EPERM))
        return n;

      epoll_mod.no_pwait2 = 1;
    }

#endif

  /*
   * The timeout of epoll_wait is in milliseconds, so wait for the set
   * itself with ppoll.
   */

  {
    struct pollfd pfd;
    int n;

    pfd.fd = epoll_mod.fd;
    pfd.events = POLLIN;
    pfd.revents = 0;

    ts.tv_sec = tv->tv_sec;
    ts.tv_nsec = tv->tv_usec * 1000;

    n = ppoll (&pfd, 1, &ts, NULL);

    if (n <= 0)
      return n;

    return epoll_wait (epoll_mod.fd, epoll_mod.events, EPOLL_MAX_EVENTS, 0);
  }
}


/* Order the condvars that are ready as they were added to the set. */

___HIDDEN int epoll_compare_ready
   ___P((const void *x,
         const void *y),
        (x,
         y)
const void *x;
const void *y;)
{
  int i = *___CAST(const int*,x);
  int j = *___CAST(const int*,y);
  unsigned long long since_i = epoll_mod.entries[i>>1].since[i&1];
  unsigned long long since_j = epoll_mod.entries[j>>1].since[j&1];

  return (since_i > since_j) - (since_i < since_j);
}


/*
 * The part of device_select that waits.  The file descriptors that are
 * ready are put in state->readfds and state->writefds, and those of the
 * condvars that are in the set also in epoll_mod.ready.
 */

___HIDDEN ___SCMOBJ epoll_select
   ___P((___device_select_state *state,
         struct timeval *tv),
        (state,
         tv)
___device_select_state *state;
struct timeval *tv;)
{
  ___mask_heartbeat_interrupts_state heartbeat_interrupts;
  struct timeval zero;
  int blocking;
  int err = 0;
  int n;
  int x;

  epoll_mod.nb_ready = 0;
  epoll_mod.next_ready = 0;

  if (state->epoll_errno != 0)
    {
      errno = state->epoll_errno;
      return err_code_from_errno ();
    }

  if (epoll_mod.closed >= 0 || epoll_mod.state != ___EPOLL_ON)
    {
      zero.tv_sec = 0;
      zero.tv_usec = 0;
      tv = &zero;
    }

  blocking = (tv == NULL || tv->tv_sec > 0 || tv->tv_usec > 0);

  /* see comments on select in device_select regarding heartbeat interrupts */

  if (blocking)
    ___mask_heartbeat_interrupts_begin (&heartbeat_interrupts);

  n = epoll_wait_tv (tv);

  if (n < 0)
    err = errno;

  if (blocking)
    ___mask_heartbeat_interrupts_end (&heartbeat_interrupts);

  state->timeout_reached = (n == 0);

  for (x = 0; x < n; x++)
    {
      int fd = epoll_mod.events[x].data.fd;
      int events = epoll_mod.events[x].events;
      epoll_entry *entry = epoll_mod.entries + fd;
      int ready = 0;
      int waited = 0;
      int for_op;

      if (events & (EPOLLIN | EPOLLERR | EPOLLHUP))
        ready |= EPOLL_READING;
      if (events & (EPOLLOUT | EPOLLERR | EPOLLHUP))
        ready |= EPOLL_WRITING;

      for (for_op = FOR_READING; for_op <= FOR_WRITING; for_op++)
        if (ready & EPOLL_BIT(for_op))
          {
            if (entry->devs[for_op] != NULL)
              {
                entry->devs[for_op] = NULL;
                epoll_mod.ready[epoll_mod.nb_ready++] = 2*fd + for_op;
                waited |= EPOLL_BIT(for_op);
              }

            if (entry->wait[for_op] == epoll_mod.wait)
              {
                if (for_op == FOR_READING)
                  ___FD_SET(fd, state->readfds);
                else
                  ___FD_SET(fd, state->writefds);
                waited |= EPOLL_BIT(for_op);
              }
          }

      /*
       * Without this the next wait would return at once.  When this wait
       * wasn't a blocking one the threads that were waiting may not have
       * run yet.
       */

      if (blocking && (ready & ~waited) != 0)
        {
          int want = entry->armed & ~(ready & ~waited);

          if ((want == entry->armed && waited == 0) ||
              (epoll_arm (fd, entry, want) != 0 && want == 0))
            {
              /*
               * An event of a file descriptor that isn't in the set: it
               * was closed by other code than the runtime system and a
               * duplicate is still open.  It can't be removed.
               */

              epoll_mod.state = ___EPOLL_STARTING;
            }
        }
    }

  /*
   * The kernel gives them in the order in which they became ready.  Wake
   * up the threads in the order in which they began to wait, as is done
   * without epoll.
   */

  if (epoll_mod.nb_ready > 1)
    qsort (epoll_mod.ready,
           epoll_mod.nb_ready,
           sizeof (epoll_mod.ready[0]),
           epoll_compare_ready);

  if (err != 0)
    {
      errno = err;
      return err_code_from_errno ();
    }

  return ___FIX(___NO_ERR);
}


___HIDDEN void epoll_forked ___PVOID
{
  /* in the child process, which shares the set with its parent */

  if (epoll_mod.fd >= 0)
    {
      close (epoll_mod.fd); /* ignore error */
      epoll_mod.fd = -1;
    }

  if (epoll_mod.state == ___EPOLL_ON)
    epoll_mod.state = ___EPOLL_STARTING;
}


___HIDDEN void epoll_cleanup ___PVOID
{
  if (epoll_mod.fd >= 0)
    {
      close (epoll_mod.fd); /* ignore error */
      epoll_mod.fd = -1;
    }

  if (epoll_mod.entries != NULL)
    {
      ___FREE_MEM(epoll_mod.entries);
      epoll_mod.entries = NULL;
      epoll_mod.nb_entries = 0;
    }

  epoll_mod.closed = -1;
  epoll_mod.nb_ready = 0;
  epoll_mod.next_ready = 0;
  epoll_mod.state = ___EPOLL_OFF;
}

#endif


/*
 * Choose whether to wait for devices with epoll.  It can be called at
 * any time, also before the runtime system is setup.  Returns false when
 * epoll isn't supported.
 */

___BOOL ___epoll_enable
   ___P((___BOOL enable),
        (enable)
___BOOL enable;)
{
#ifdef USE_epoll

  if (enable)
    {
      if (epoll_mod.state == ___EPOLL_OFF)
        epoll_mod.state = ___EPOLL_STARTING;
      else if (epoll_mod.state == ___EPOLL_STOPPING)
        epoll_mod.state = ___EPOLL_STARTING;
    }
  else
    {
      if (epoll_mod.state != ___EPOLL_OFF)
        epoll_mod.state = ___EPOLL_STOPPING;
    }

  return 1;

#else

  return 0;

#endif
}


int ___epoll_state ___PVOID
{
#ifdef USE_epoll

  return epoll_mod.state;

#else

  return ___EPOLL_OFF;

#endif
}


/*
 * Begin with an empty set, or stop, once the thread scheduler has
 * forgotten which condvars were in the set.  Returns the new state.
 */

int ___epoll_restart ___PVOID
{
#ifdef USE_epoll

  int starting = (epoll_mod.state == ___EPOLL_STARTING);

  epoll_cleanup ();

  if (starting)
    {
      int abort_fd = ___PSTATE->os.select_abort.reading_fd;

      if (!epoll_mod.fork_handled)
        {
          if (pthread_atfork (NULL, NULL, epoll_forked) != 0)
            return ___EPOLL_OFF;
          epoll_mod.fork_handled = 1;
        }

      epoll_mod.fd = epoll_create1 (EPOLL_CLOEXEC);

      if (epoll_mod.fd >= 0)
        {
          epoll_entry *entry = epoll_get_entry (abort_fd);

          if (entry != NULL &&
              epoll_arm (abort_fd, entry, EPOLL_READING) == 0)
            epoll_mod.state = ___EPOLL_ON;
          else
            epoll_cleanup ();
        }
    }

  return epoll_mod.state;

#else

  return ___EPOLL_OFF;

#endif
}


/* Get the next 2*fd+for_op that is ready, or -1. */

int ___epoll_next_ready ___PVOID
{
#ifdef USE_epoll

  if (epoll_mod.next_ready < epoll_mod.nb_ready)
    return epoll_mod.ready[epoll_mod.next_ready++];

  if (epoll_mod.closed >= 0)
    {
      int fd = epoll_mod.closed;
      epoll_entry *entry = epoll_mod.entries + fd;
      int for_op = (entry->closed & EPOLL_READING) ? FOR_READING : FOR_WRITING;

      entry->closed &= ~EPOLL_BIT(for_op);

      if (entry->closed == 0)
        epoll_mod.closed = entry->next_closed;

      return 2*fd + for_op;
    }

#endif

  return -1;
}


/*---------------------------------------------------------------------------*/

/* Device groups. */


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
  while (dgroup->list != NULL)
    if (___device_cleanup (dgroup->list) != ___FIX(___NO_ERR))
      break;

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
  ___device *head = dgroup->list;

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
}

void ___device_remove_from_group
   ___P((___device *dev),
        (dev)
___device *dev;)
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
}

___device_group *___global_device_group ___PVOID
{
  return ___io_mod.dgroup;
}



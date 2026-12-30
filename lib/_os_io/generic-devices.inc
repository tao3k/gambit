/*---------------------------------------------------------------------------*/

/* I/O settings. */


int ___io_settings_merge
   ___P((int io_settings,
         int io_settings_to_fill_default),
        (io_settings,
         io_settings_to_fill_default)
int io_settings;
int io_settings_to_fill_default;)
{
  if (___CHAR_ENCODING_ERRORS(io_settings) == 0)
    io_settings |= ___CHAR_ENCODING_ERRORS(io_settings_to_fill_default);

  if (___CHAR_ENCODING(io_settings) == 0)
    io_settings |= ___CHAR_ENCODING(io_settings_to_fill_default);

  if (___EOL_ENCODING(io_settings) == 0)
    io_settings |= ___EOL_ENCODING(io_settings_to_fill_default);

  if (___BUFFERING(io_settings) == 0)
    io_settings |= ___BUFFERING(io_settings_to_fill_default);

  return io_settings;
}


int ___io_settings_finalize
   ___P((int io_settings,
         int io_settings_to_fill_default),
        (io_settings,
         io_settings_to_fill_default)
int io_settings;
int io_settings_to_fill_default;)
{
  io_settings = ___io_settings_merge
                  (io_settings,
                   ___GSTATE->setup_params.io_settings[___IO_SETTINGS_GENERAL]);

  io_settings = ___io_settings_merge
                  (io_settings,
                   io_settings_to_fill_default);

  return io_settings;
}


/*---------------------------------------------------------------------------*/

/* Operations on I/O devices. */

/* Generic device operations. */

void ___device_select_add_relative_timeout
   ___P((___device_select_state *state,
         int i,
         ___F64 seconds),
        (state,
         i,
         seconds)
___device_select_state *state;
int i;
___F64 seconds;)
{
  if (seconds < state->relative_timeout)
    state->relative_timeout = seconds;
}


void ___device_select_add_timeout
   ___P((___device_select_state *state,
         int i,
         ___time timeout),
        (state,
         i,
         timeout)
___device_select_state *state;
int i;
___time timeout;)
{
  if (___time_less (timeout, state->timeout))
    state->timeout = timeout;
}


#ifdef USE_select

void ___device_select_add_fd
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
  if (fd < 0 || fd >= ___PSTATE->os.fdset.size)
    return;

  if (for_op == FOR_READING)
    ___FD_SET(fd, state->readfds);
  else
    ___FD_SET(fd, state->writefds);

  if (fd >= state->highest_fd_plus_1)
    state->highest_fd_plus_1 = fd+1;
}

#endif

#ifdef USE_poll

void ___device_select_add_fd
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
  if (fd < 0)
    return;

  if (state->pollfd_count >= state->pollfd_cap)
    {
      ___select_reactor *r =
        ___CAST(___select_reactor*, ___WORD_LOAD_ACQUIRE (&___PSTATE->os.reactor));
      if (r != NULL)
        {
          int ncap = reactor_grow_cap (r->pollfd_cap, state->pollfd_count + 1);
          if (ncap > 0)
            {
              struct pollfd *np =
                ___CAST(struct pollfd*,
                        ___ALLOC_MEM ((___SIZE_T)ncap * sizeof (struct pollfd)));
              if (np != NULL)
                {
                  if (r->pollfd_cap > 0)
                    {
                      memcpy (np, r->pollfds,
                              (___SIZE_T)r->pollfd_cap * sizeof (struct pollfd));
                      ___FREE_MEM (r->pollfds);
                    }
                  r->pollfds = np;
                  r->pollfd_cap = ncap;
                  state->pollfds = np;
                  state->pollfd_cap = ncap;
                }
            }
        }
      if (state->pollfd_count >= state->pollfd_cap)
        {
          state->add_fd_err = ___FIX(___HEAP_OVERFLOW_ERR);
          return;
        }
    }

  state->pollfds[state->pollfd_count].fd = fd;

  if (for_op == FOR_READING)
    state->pollfds[state->pollfd_count].events = POLLIN;
  else
    state->pollfds[state->pollfd_count].events = POLLOUT;

  ++state->pollfd_count;
}

#endif

#if defined(USE_kqueue) || defined(USE_epoll)

void ___device_select_add_fd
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
  ___select_reactor *r = ___CAST(___select_reactor*, state->reactor);
  ___reactor_fd_slot *slot;
  unsigned char bit;

  if (fd < 0 || r == NULL)
    return;

  if (!reactor_ensure_fd (r, fd))
    {
      state->add_fd_err = ___FIX(___HEAP_OVERFLOW_ERR);
      return;
    }

  state->readfds = r->read_bits;
  state->writefds = r->write_bits;
  state->fd_bits_cap = r->bits_cap;

  slot = &r->fd_slots[fd];
  bit = (for_op == FOR_READING) ? 1 : 2;
  if (slot->want_mask == 0)
    {
      /* Reserve both want_fds and dirty_fds capacity up front so allocation
       * failure propagates cleanly before entering the kernel wait and every
       * readiness bit set during this round can be cleared in O(ready). */
      if (!reactor_ensure_int_vec (&r->want_fds, &r->want_cap, r->want_count + 1) ||
          !reactor_ensure_int_vec (&r->dirty_fds, &r->dirty_cap, r->want_count + 1))
        {
          state->add_fd_err = ___FIX(___HEAP_OVERFLOW_ERR);
          return;
        }
      r->want_fds[r->want_count++] = fd;
      slot->want_gen = state->current_dev_gen;
      slot->want_dev = state->current_dev;
    }
  else if (slot->want_gen != state->current_dev_gen)
    {
      slot->want_gen = state->current_dev_gen;
      slot->want_dev = state->current_dev;
    }
  slot->want_mask |= bit;
}

#endif


#ifdef USE_MsgWaitForMultipleObjects

void ___device_select_add_wait_obj
   ___P((___device_select_state *state,
         int i,
         HANDLE wait_obj),
        (state,
         i,
         wait_obj)
___device_select_state *state;
int i;
HANDLE wait_obj;)
{
  DWORD j = state->nb_wait_objs;

  if (j < MAXIMUM_WAIT_OBJECTS)
    {
      state->wait_objs_buffer[j] = wait_obj;
      state->wait_obj_to_dev_pos[j] = i;
      state->nb_wait_objs = j+1;
    }
}

#endif


___HIDDEN ___SCMOBJ device_select_impl
   ___P((___device **devs,
         int nb_read_devs,
         int nb_write_devs,
         int nb_event_devs,
         ___time timeout,
         ___BOOL allow_park),
        (devs,
         nb_read_devs,
         nb_write_devs,
         nb_event_devs,
         timeout,
         allow_park)
___device **devs;
int nb_read_devs;
int nb_write_devs;
int nb_event_devs;
___time timeout;
___BOOL allow_park;)
{
  ___SCMOBJ e;
  int event_pos = nb_event_devs;
  int write_pos = event_pos + nb_write_devs;
  int read_pos = write_pos + nb_read_devs;
  ___device_select_state state;
  int pass;
  int dev_list;
  int i;
  int prev;
  ___time delta;
  int devs_next_inline[64];
  ___BOOL devs_next_heap = 0;
  ___BOOL park_ffi = 0;
  (void)allow_park;
  (void)park_ffi;
#ifdef USE_POSIX
  ___processor_state ___ps = ___PSTATE;
  ___select_reactor *r =
    ___CAST(___select_reactor*, ___WORD_LOAD_ACQUIRE (&___ps->os.reactor));
#endif

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

  ___BOOL aborted = 0;

#endif

  state.devs = devs;
  state.devs_next = devs_next_inline;
  state.timeout = timeout;
  state.relative_timeout = POS_INFINITY;
  state.timeout_reached = 0;

  if (read_pos > 64)
    {
#ifdef USE_POSIX
      if (r != NULL && reactor_ensure_dev_cap (r, read_pos))
        state.devs_next = r->devs_next;
      else
#endif
        {
          state.devs_next =
            ___CAST(int*, ___ALLOC_MEM ((___SIZE_T)read_pos * sizeof (int)));
          if (state.devs_next == NULL)
            return ___FIX(___HEAP_OVERFLOW_ERR);
          devs_next_heap = 1;
        }
    }

#ifdef USE_select_or_poll

  state.add_fd_err = ___FIX(___NO_ERR);

#ifdef USE_select
  {
    state.highest_fd_plus_1 = 0;
    state.fd_bits_cap = ___ps->os.fdset.size;
    state.readfds = ___CAST(___fdbits*, ___ps->os.fdset.readfds);
    state.writefds = ___CAST(___fdbits*, ___ps->os.fdset.writefds);
    state.exceptfds = ___CAST(___fdbits*, ___ps->os.fdset.exceptfds);
    ___FD_ZERO(state.readfds, ___ps->os.fdset.size);
    ___FD_ZERO(state.writefds, ___ps->os.fdset.size);
    if (state.exceptfds != NULL)
      ___FD_ZERO(state.exceptfds, ___ps->os.fdset.size);
  }
#endif

#ifdef USE_poll
  {
    if (r == NULL)
      {
        e = ___FIX(___HEAP_OVERFLOW_ERR);
        goto select_free_scratch;
      }
    if (r->pollfd_cap < 64)
      {
        struct pollfd *np =
          ___CAST(struct pollfd*, ___ALLOC_MEM (64 * sizeof (struct pollfd)));
        if (np == NULL)
          {
            e = ___FIX(___HEAP_OVERFLOW_ERR);
            goto select_free_scratch;
          }
        r->pollfds = np;
        r->pollfd_cap = 64;
      }
    state.pollfds = r->pollfds;
    state.pollfd_cap = r->pollfd_cap;
    state.pollfd_count = 0;
    state.fd_bits_cap = ___ps->os.fdset.size;
    state.readfds = ___CAST(___fdbits*, ___ps->os.fdset.readfds);
    state.writefds = ___CAST(___fdbits*, ___ps->os.fdset.writefds);
    ___FD_ZERO(state.readfds, ___ps->os.fdset.size);
    ___FD_ZERO(state.writefds, ___ps->os.fdset.size);
  }
#endif

#if defined(USE_kqueue) || defined(USE_epoll)
  {
    if (r == NULL)
      {
        e = ___FIX(___HEAP_OVERFLOW_ERR);
        goto select_free_scratch;
      }
    if ((e = reactor_ensure_open (___ps, r)) != ___FIX(___NO_ERR))
      goto select_free_scratch;
    reactor_clear_dirty (r);
    {
      int wi;
      for (wi = 0; wi < r->want_count; wi++)
        {
          int wfd = r->want_fds[wi];
          if (wfd >= 0 && wfd < r->fd_slots_cap)
            {
              r->fd_slots[wfd].want_mask = 0;
              r->fd_slots[wfd].want_dev = NULL;
            }
        }
      r->want_count = 0;
    }
    state.reactor = r;
    state.current_dev = NULL;
    state.current_dev_gen = 0;
    state.immediate_ready = 0;
    state.fd_bits_cap = r->bits_cap;
    state.readfds = r->read_bits;
    state.writefds = r->write_bits;
  }
#endif

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

#if defined(USE_select) || defined(USE_poll)
  /* monitor self-pipe for available data to read */

  ___device_select_add_fd (&state,
                           ___ps->os.select_abort.reading_fd,
                           FOR_READING);
#endif

#endif

#ifdef USE_POSIX
  if (___AW_LOAD_ACQUIRE (&sigchld_pending))
    device_process_sweep_orphans (___global_device_group ());
#endif

#endif

#ifdef USE_MsgWaitForMultipleObjects

  state.message_queue_mask = 0;
  state.message_queue_dev_pos = -1;

  state.nb_wait_objs = 0;

  state.wait_objs_buffer[state.nb_wait_objs++] = ___time_mod.heartbeat_thread;

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

  state.wait_objs_buffer[state.nb_wait_objs++] = ___PSTATE->os.select_abort;

#endif

#endif

  if (read_pos > 0)
    {
      state.devs_next[read_pos-1] = -1;

      for (i=read_pos-2; i>=0; i--)
        state.devs_next[i] = i+1;

      dev_list = 0;
    }
  else
    dev_list = -1;

  pass = ___SELECT_PASS_1;

  while (dev_list != -1)
    {
      i = dev_list;
      prev = -1;

      while (i != -1)
        {
          ___device *d = devs[i];
          if (d == NULL)
            {
              /*
               * Failed device borrow (device was already released while its
               * condvar remained queued): unlink from setup pass, keep
               * devs[i] == NULL so ___os_condvar_select wakes the waiter,
               * preserve read/write/event index mapping for all live devices,
               * and force a non-blocking poll so we never sleep indefinitely.
               */
              int j = state.devs_next[i];
              if (prev == -1)
                dev_list = j;
              else
                state.devs_next[prev] = j;
#ifdef USE_MsgWaitForMultipleObjects
              state.devs_next[i] = -1;
#endif
              state.timeout = ___time_mod.time_neg_infinity;
              i = j;
              continue;
            }
#if defined(USE_kqueue) || defined(USE_epoll)
          state.current_dev = d;
          state.current_dev_gen = ___AW_LOAD_ACQUIRE (&d->dev_gen);
#endif
          if ((e = ___device_select_virt
                     (d,
                      i>=write_pos ? FOR_READING
                                   : i>=event_pos ? FOR_WRITING
                                                  : FOR_EVENT,
                      i,
                      pass,
                      &state))
              == ___FIX(___NO_ERR))
            {
              prev = i;
              i = state.devs_next[i];
            }
          else
            {
              int j;
              if (e != ___FIX(___SELECT_SETUP_DONE))
                goto select_free_scratch;
              j = state.devs_next[i];
              if (prev == -1)
                dev_list = j;
              else
                state.devs_next[prev] = j;
#ifdef USE_MsgWaitForMultipleObjects
              state.devs_next[i] = -1;
#endif
              i = j;
            }
        }

      pass++;
    }

#ifdef USE_select_or_poll
  if (state.add_fd_err != ___FIX(___NO_ERR))
    {
      e = state.add_fd_err;
      goto select_free_scratch;
    }
#endif

  ___absolute_time_to_relative_time (state.timeout, &delta);

  if (state.relative_timeout < ___time_to_seconds (delta))
    {
      ___time_from_seconds (&delta, state.relative_timeout);
      state.timeout = ___time_mod.time_neg_infinity;
    }
  else
    state.relative_timeout = NEG_INFINITY;

  e = ___FIX(___NO_ERR);

  ___ACTLOG_BEGIN(io_wait,darkgray);

#ifdef USE_select_or_poll

#include "_os_io/device-select-kqueue.inc"

#include "_os_io/device-select-epoll.inc"

#include "_os_io/device-select-posix.inc"
#endif

#ifdef USE_MsgWaitForMultipleObjects

  {
    DWORD delta_msecs;
    int first_iteration = TRUE;

    ___absolute_time_to_nonnegative_msecs (delta, &delta_msecs);

    state.timeout_reached = 0;

    while (state.nb_wait_objs > 0 || state.message_queue_mask != 0)
      {
        DWORD n;

        DWORD wait_err = 0;

        if (allow_park && delta_msecs != 0)
          ___enter_blocking_ffi (___PSTATE);
        n = MsgWaitForMultipleObjects
              (state.nb_wait_objs,
               state.wait_objs_buffer,
               FALSE,
               delta_msecs,
               state.message_queue_mask);
        if (n == WAIT_FAILED)
          wait_err = GetLastError ();
        if (allow_park && delta_msecs != 0)
          ___leave_blocking_ffi (___PSTATE);

        if (n == WAIT_FAILED)
          {
            if (wait_err == ERROR_INVALID_HANDLE)
              {
                /* Another processor concurrently closed a waitable handle;
                 * re-check device stages instead of aborting the scheduler. */
                state.timeout_reached = 1;
                break;
              }
            SetLastError (wait_err);
            e = err_code_from_GetLastError ();
            break;
          }

        if ((n - WAIT_OBJECT_0) <= WAIT_OBJECT_0 + state.nb_wait_objs)
          n -= WAIT_OBJECT_0;
        else if (n >= WAIT_ABANDONED_0 &&
                 n <= WAIT_ABANDONED_0+state.nb_wait_objs-1)
          n -= WAIT_ABANDONED_0;
        else
          {
            /* n == WAIT_TIMEOUT */

            /*
             * The call to MsgWaitForMultipleObjects timed out.  Mark
             * the appropriate device "ready".
             */

            if (first_iteration)
              {
                /* first call to MsgWaitForMultipleObjects */

                state.timeout_reached = 1;
              }

            break;
          }

        if (n == state.nb_wait_objs)
          {
            /*
             * The message queue contains a message that is of interest.
             * Mark the appropriate device "ready".
             */

            i = state.message_queue_dev_pos;
            if (i >= 0)
              state.devs_next[i] = 0;

            /*
             * Don't check if other devices are ready because this might
             * cause an infinite loop.
             */

            break;
          }
        else if (n == 0)
          {
            /*
             * The heartbeat thread has died.  This is normally due to
             * the program being terminated abruptly by the user (for
             * example by using the thread manager or the "shutdown"
             * item in the start menu).  When this happens we must
             * initiate a clean termination of the program.
             */

            e = ___FIX(___UNKNOWN_ERR);

            break;
          }
#ifdef USE_ASYNC_DEVICE_SELECT_ABORT
        else if (n == 1)
          {
            /*
             * The call to ___device_select must be aborted because the
             * select_abort event is set.  This occurs when an interrupt
             * (such as a CTRL-C user interrupt) needs to be serviced
             * promptly by the main program. However, it is important
             * to check if other devices are ready, to ensure
             * that IO events are not ignored.
             */

            ResetEvent (___PSTATE->os.select_abort); /* ignore error */

            aborted = 1;
          }
#endif
        else
          {
            /* Mark the appropriate device "ready". */

            i = state.wait_obj_to_dev_pos[n];
            if (i >= 0)
              state.devs_next[i] = 0;

            /* Prepare to check remaining devices. */

            state.nb_wait_objs--;

            state.wait_objs_buffer[n] =
              state.wait_objs_buffer[state.nb_wait_objs];

            state.wait_obj_to_dev_pos[n] =
              state.wait_obj_to_dev_pos[state.nb_wait_objs];
          }

        first_iteration = FALSE;
        delta_msecs = 0; /* next MsgWaitForMultipleObjects will only poll */
      }
  }

#endif

  ___ACTLOG_END();

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

#if defined(USE_select) || defined(USE_poll)

  if (___PSTATE->os.select_abort.reading_fd >= 0 &&
      ___PSTATE->os.select_abort.reading_fd < state.fd_bits_cap &&
      ___FD_ISSET(___PSTATE->os.select_abort.reading_fd, state.readfds))
    {
      /* self-pipe has available data to read, discard all of it */

      aborted = 1;

      for (;;)
        {
          char buf[256];
          ssize_t n = read (___PSTATE->os.select_abort.reading_fd, buf, sizeof(buf));

          if (n < 0)
            {
              if (errno == EAGAIN)
                break;
              if (errno != EINTR)
                {
                  e = err_code_from_errno ();
                  break;
                }
            }
          else if (___CAST(size_t, n) < sizeof(buf))
            break;
        }
    }

#endif

#endif

#ifdef USE_POSIX
  if (___AW_LOAD_ACQUIRE (&sigchld_pending))
    device_process_sweep_orphans (___global_device_group ());
#endif

  if (e == ___FIX(___NO_ERR))
    {
      for (i=read_pos-1; i>=0; i--)
        {
          ___device *d = devs[i];
          if (d != NULL)
            if ((e = ___device_select_virt
                       (d,
                        i>=write_pos ? FOR_READING
                                     : i>=event_pos ? FOR_WRITING
                                                    : FOR_EVENT,
                        i,
                        ___SELECT_PASS_CHECK,
                        &state))
                != ___FIX(___NO_ERR))
              break;
        }
    }
#ifdef USE_POSIX
  else if (e == ___FIX(___ERRNO_ERR(EINTR)))
    {
      /*
       * A SIGCHLD or heartbeat signal interrupted select()/poll() with EINTR.
       * Do not inspect fd bitmaps (pollfds/fd_sets are undefined on EINTR),
       * but still check FOR_EVENT process devices whose child exited during
       * the sweep above so process-status wakes up immediately.
       */
      for (i=event_pos-1; i>=0; i--)
        {
          ___device *d = devs[i];
          if (d != NULL && ___device_kind (d) == ___PROCESS_DEVICE_KIND)
            ___device_select_virt (d, FOR_EVENT, i, ___SELECT_PASS_CHECK, &state);
        }
    }
#endif

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

  if (aborted && e == ___FIX(___NO_ERR))
    e = ___FIX(___ERRNO_ERR(EINTR));

#endif

 select_free_scratch:
#if defined(USE_kqueue) || defined(USE_epoll)
  if (e != ___FIX(___NO_ERR) && r != NULL && r->want_count > 0)
    {
      int wi;
      for (wi = 0; wi < r->want_count; wi++)
        {
          int wfd = r->want_fds[wi];
          if (wfd >= 0 && wfd < r->fd_slots_cap)
            {
              r->fd_slots[wfd].want_mask = 0;
              r->fd_slots[wfd].want_dev = NULL;
            }
        }
      r->want_count = 0;
    }
#endif
  if (devs_next_heap)
    ___FREE_MEM (state.devs_next);

  return e;
}


___SCMOBJ ___device_select
   ___P((___device **devs,
         int nb_read_devs,
         int nb_write_devs,
         int nb_event_devs,
         ___time timeout),
        (devs,
         nb_read_devs,
         nb_write_devs,
         nb_event_devs,
         timeout)
___device **devs;
int nb_read_devs;
int nb_write_devs;
int nb_event_devs;
___time timeout;)
{
  return device_select_impl (devs,
                             nb_read_devs,
                             nb_write_devs,
                             nb_event_devs,
                             timeout,
                             0);
}


void ___device_select_abort
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifndef ___SINGLE_THREADED_VMS
  if (___ps->vmstate != NULL)
    ___vm_work_notify_all (___ps->vmstate);
#endif

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

#ifdef USE_POSIX
  int saved_errno = errno;

#if defined(USE_kqueue)
  {
    ___select_reactor *r =
      ___CAST(___select_reactor*, ___SIGNAL_SAFE_WORD_LOAD_ACQUIRE (&___ps->os.reactor));
    if (r != NULL)
      {
        int afd = ___CAST(int, ___AW_SIGNAL_LOAD_ACQUIRE (&r->abort_fd));
        if (afd >= 0)
          {
#ifdef EVFILT_USER
            if (r->use_evfilt_user)
              {
                struct kevent ev;
                EV_SET (&ev, 1, EVFILT_USER, 0, NOTE_TRIGGER, 0, NULL);
                (void)kevent (afd, &ev, 1, NULL, 0, NULL);
                errno = saved_errno;
                return;
              }
#endif
            {
              static const char buf[1] = { 0 };
              ssize_t ign = write (afd, buf, 1);
              (void)ign;
            }
          }
      }
  }
#elif defined(USE_epoll)
  {
    ___select_reactor *r =
      ___CAST(___select_reactor*, ___SIGNAL_SAFE_WORD_LOAD_ACQUIRE (&___ps->os.reactor));
    if (r != NULL)
      {
        int wfd = ___CAST(int, ___AW_SIGNAL_LOAD_ACQUIRE (&r->abort_fd));
        if (wfd >= 0)
          {
            ___U64 one = 1;
            ssize_t ign = write (wfd, &one, sizeof (one));
            (void)ign;
          }
      }
  }
#else
  {
    static const char buf[1] = { 0 };
    ssize_t ign = write (___ps->os.select_abort.writing_fd, buf, 1);
    (void)ign;
  }
#endif

  errno = saved_errno;

#endif

#ifdef USE_WIN32

  SetEvent (___ps->os.select_abort); /* ignore error */

#endif

#endif
}


___SCMOBJ ___device_force_output
   ___P((___device *self,
         int level),
        (self,
         level)
___device *self;
int level;)
{
  return ___device_force_output_virt (self, level);
}

___SCMOBJ ___device_close
   ___P((___device *self,
         int direction),
        (self,
         direction)
___device *self;
int direction;)
{
  ___SCMOBJ e;
  ___AW_STORE_RELEASE (&self->dev_gen, next_device_gen ());
  e = ___device_close_virt (self, direction);
  ___AW_STORE_RELEASE (&self->dev_gen, next_device_gen ());
  return e;
}


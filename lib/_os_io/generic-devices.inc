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
#ifdef USE_epoll
  if (state->epoll)
    {
      epoll_select_fd (state, fd, for_op);
      return;
    }
#endif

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
#ifdef USE_epoll
  if (state->epoll)
    {
      epoll_select_fd (state, fd, for_op);
      return;
    }
#endif

  state->pollfds[state->pollfd_count].fd = fd;

  if (for_op == FOR_READING)
    state->pollfds[state->pollfd_count].events = POLLIN;
  else
    state->pollfds[state->pollfd_count].events = POLLOUT;

  ++state->pollfd_count;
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


___HIDDEN ___SCMOBJ device_select
   ___P((___device **devs,
         int nb_read_devs,
         int nb_write_devs,
         int nb_event_devs,
         ___time timeout,
         ___BOOL epoll),
        (devs,
         nb_read_devs,
         nb_write_devs,
         nb_event_devs,
         timeout,
         epoll)
___device **devs;
int nb_read_devs;
int nb_write_devs;
int nb_event_devs;
___time timeout;
___BOOL epoll;)
{
  ___SCMOBJ e;
  int event_pos = nb_event_devs;
  int write_pos = event_pos + nb_write_devs;
  int read_pos = write_pos + nb_read_devs;
  ___device_select_state state;
  int local_next[MAX_CONDVARS];
#ifdef USE_poll
  struct pollfd local_pollfds[MAX_CONDVARS];
#endif
  int pass;
  int dev_list;
  int i;
  int prev;
  ___time delta;

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

  ___BOOL aborted = 0;

#endif

  /* The abort pipe may need one more poll slot than there are devices. */
  state.devs_next = local_next;
#ifdef USE_poll
  state.pollfds = local_pollfds;
#endif
  if (read_pos >= MAX_CONDVARS)
    {
      ___SIZE_T n = read_pos;
      if (read_pos == INT_MAX || n > (___SIZE_T)-1 / sizeof (int))
        return ___FIX(___HEAP_OVERFLOW_ERR);

      state.devs_next = ___CAST(int*, ___ALLOC_MEM(n * sizeof (int)));
      if (state.devs_next == NULL)
        return ___FIX(___HEAP_OVERFLOW_ERR);

#ifdef USE_poll
      if (n+1 > (___SIZE_T)-1 / sizeof (struct pollfd) ||
          (state.pollfds = ___CAST(struct pollfd*,
                                   ___ALLOC_MEM((n+1) * sizeof (struct pollfd)))) == NULL)
        {
          ___FREE_MEM(state.devs_next);
          return ___FIX(___HEAP_OVERFLOW_ERR);
        }
#endif
    }

  state.devs = devs;

  state.timeout = timeout;
  state.relative_timeout = POS_INFINITY;

#ifdef USE_epoll
  state.epoll = epoll;
  state.epoll_errno = 0;
  if (epoll)
    epoll_mod.wait++;
#endif

#ifdef USE_select_or_poll

#ifdef USE_select
  {
    ___processor_state ___ps = ___PSTATE;

    state.highest_fd_plus_1 = 0;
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
    ___processor_state ___ps = ___PSTATE;

    state.pollfd_count = 0;
    state.readfds = ___CAST(___fdbits*, ___ps->os.fdset.readfds);
    state.writefds = ___CAST(___fdbits*, ___ps->os.fdset.writefds);
    ___FD_ZERO(state.readfds, ___ps->os.fdset.size);
    ___FD_ZERO(state.writefds, ___ps->os.fdset.size);
  }
#endif

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

  /* monitor self-pipe for available data to read */

  ___device_select_add_fd (&state,
                           ___PSTATE->os.select_abort.reading_fd,
                           FOR_READING);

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
                goto cleanup;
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

#ifdef USE_epoll

  if (epoll)
    {
      struct timeval delta_tv_struct;
      struct timeval *delta_tv = &delta_tv_struct;

      ___absolute_time_to_nonnegative_timeval_maybe_NULL (delta, &delta_tv);

      e = epoll_select (&state, delta_tv);
    }
  else

#endif

#ifdef USE_select_or_poll

#ifdef USE_select

  /*
   * Heartbeat interrupts must be disabled in case they are based on the
   * real-time timer.  This is needed to bypass issues in two buggy
   * operating systems:
   *
   * - On MacOS X, the virtual-time timer does not fire at the correct
   *   rate (apparently this happens only on machines with more than
   *   one core).
   *
   * - On CYGWIN, the select system call can be interrupted by the
   *   timer and in some cases the error "No child processes" will
   *   be returned by select.
   */

  {
    ___mask_heartbeat_interrupts_state heartbeat_interrupts;
    struct timeval delta_tv_struct;
    struct timeval *delta_tv = &delta_tv_struct;
    int result;

    ___absolute_time_to_nonnegative_timeval_maybe_NULL (delta, &delta_tv);

    if (delta_tv != NULL &&
        state.highest_fd_plus_1 == 0)
      {
        /*
         * ___device_select is only being called for sleeping until a
         * certain timeout or interrupt occurs.  This is a case that
         * can be optimized.
         */

        if (delta_tv->tv_sec < 0 ||
            (delta_tv->tv_sec == 0 &&
             delta_tv->tv_usec == 0))
          {
            /*
             * The timeout has already passed, so we don't need to
             * sleep.  This simple optimization avoids doing a system
             * call to the select or nanosleep functions (which can be
             * expensive on some operating systems).
             */

            result = 0;

            goto select_done;
          }
#ifndef USE_ASYNC_DEVICE_SELECT_ABORT
#ifdef USE_nanosleep
        else
          {
            /*
             * For better timeout resolution, the nanosleep function
             * is used instead of the select function.  On some
             * operating systems (e.g. OpenBSD 4.5) the nanosleep
             * function can be more expensive than a call to select,
             * but the better timeout resolution outweighs the run
             * time cost.
             *
             * This optimization is not used when it is necessary to
             * abort ___device_select asynchronously.
             */

            struct timespec delta_ts_struct;
            delta_ts_struct.tv_sec = delta_tv->tv_sec;
            delta_ts_struct.tv_nsec = delta_tv->tv_usec * 1000;

            ___mask_heartbeat_interrupts_begin (&heartbeat_interrupts);

            result = nanosleep (&delta_ts_struct, NULL);

            if (result < 0)
              e = err_code_from_errno ();

            ___mask_heartbeat_interrupts_end (&heartbeat_interrupts);

            goto select_done;
          }
#endif
#endif
      }

    ___mask_heartbeat_interrupts_begin (&heartbeat_interrupts);

    result =
      select (state.highest_fd_plus_1,
              ___CAST(fd_set*, state.readfds),
              ___CAST(fd_set*, state.writefds),
              ___CAST(fd_set*, state.exceptfds),
              delta_tv);

    if (result < 0)
      e = err_code_from_errno ();

    ___mask_heartbeat_interrupts_end (&heartbeat_interrupts);

  select_done:

    state.timeout_reached = (result == 0);
  }

#endif

#ifdef USE_poll
  {
    ___mask_heartbeat_interrupts_state heartbeat_interrupts;
    struct timeval delta_tv_struct;
    struct timeval *delta_tv = &delta_tv_struct;

#ifdef USE_ppoll
    struct timespec delta_ts_struct;
    struct timespec *delta_ts;
#else
    int delta_msecs;
#endif
    int result;

    ___absolute_time_to_nonnegative_timeval_maybe_NULL (delta, &delta_tv);

    /* pure sleep optimizations */
    if (delta_tv != NULL &&
        state.pollfd_count == 0)
      {
        if (delta_tv->tv_sec < 0 ||
            (delta_tv->tv_sec == 0 &&
             delta_tv->tv_usec == 0))
          {
            result = 0;
            goto poll_done;
          }
#ifndef USE_ASYNC_DEVICE_SELECT_ABORT
#ifdef USE_nanosleep
        else
          {
            struct timespec delta_ts_struct;
            delta_ts_struct.tv_sec = delta_tv->tv_sec;
            delta_ts_struct.tv_nsec = delta_tv->tv_usec * 1000;

            ___mask_heartbeat_interrupts_begin (&heartbeat_interrupts);

            result = nanosleep (&delta_ts_struct, NULL);

            if (result < 0)
              e = err_code_from_errno ();

            ___mask_heartbeat_interrupts_end (&heartbeat_interrupts);

            goto poll_done;
          }
#endif
#endif
      }

    /* setup timeout */
#ifdef USE_ppoll

    if (delta_tv != NULL)
      {
        /* ppoll doesn't like negative times */
        if (delta_tv->tv_sec < 0)
          {
            delta_ts_struct.tv_sec = 0;
            delta_ts_struct.tv_nsec = 0;
          }
        else
          {
            delta_ts_struct.tv_sec = delta_tv->tv_sec;
            delta_ts_struct.tv_nsec = delta_tv->tv_usec * 1000;
          }

        delta_ts = &delta_ts_struct;
      }
    else
      delta_ts = NULL;

#else

    if (delta_tv != NULL)
      {
        if (delta_tv->tv_sec < 0)
          delta_msecs = 0;
        else if (delta_tv->tv_sec < (INT_MAX / 1000))
          delta_msecs = delta_tv->tv_sec * 1000 + delta_tv->tv_usec / 1000;
        else
          delta_msecs = INT_MAX;
      }
    else
      delta_msecs = -1;

#endif

    /* see comments on select above regarding heartbeat interrupts */
    ___mask_heartbeat_interrupts_begin (&heartbeat_interrupts);

#ifdef USE_ppoll
    result = ppoll (state.pollfds, state.pollfd_count, delta_ts, NULL);
#else
    result = poll (state.pollfds, state.pollfd_count, delta_msecs);
#endif

    if (result < 0)
      e = err_code_from_errno ();

    ___mask_heartbeat_interrupts_end (&heartbeat_interrupts);

    /* Set the active bitmaps */
    if (result > 0)
      {
        int errmask = (POLLERR | POLLHUP | POLLNVAL);
        int active = result;
        int x;

        for (x = 0; active > 0; ++x)
          {
            if (state.pollfds[x].revents)
              {
                if (state.pollfds[x].events & POLLIN)
                  {
                    if (state.pollfds[x].revents & (POLLIN | errmask))
                      ___FD_SET(state.pollfds[x].fd, state.readfds);
                  }

                if (state.pollfds[x].events & POLLOUT)
                  {
                    if (state.pollfds[x].revents & (POLLOUT | errmask))
                      ___FD_SET(state.pollfds[x].fd, state.writefds);
                  }

                --active;
              }
          }
      }

  poll_done:

    state.timeout_reached = (result == 0);
  }
#endif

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

        n = MsgWaitForMultipleObjects
              (state.nb_wait_objs,
               state.wait_objs_buffer,
               FALSE,
               delta_msecs,
               state.message_queue_mask);

        if (n == WAIT_FAILED)
          {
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

#ifdef USE_select_or_poll

  if (___FD_ISSET(___PSTATE->os.select_abort.reading_fd, state.readfds))
    {
      /* self-pipe has available data to read, discard all of it */

      aborted = 1;

      for (;;)
        {
          char buf[256];
          int n = read (___PSTATE->os.select_abort.reading_fd, buf, sizeof(buf));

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
          else if (n < sizeof(buf))
            break;
        }
    }

#endif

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

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

  if (aborted && e == ___FIX(___NO_ERR))
    e = ___FIX(___ERRNO_ERR(EINTR));

#endif

 cleanup:
  if (state.devs_next != local_next)
    {
#ifdef USE_poll
      ___FREE_MEM(state.pollfds);
#endif
      ___FREE_MEM(state.devs_next);
    }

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
  return device_select (devs,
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
#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

#ifdef USE_POSIX

  static char buf[] = { 0 };

  int dummy = write (___ps->os.select_abort.writing_fd, buf, 1); /* ignore error */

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
#ifdef USE_epoll

  ___SCMOBJ e = ___device_close_virt (self, direction);

  epoll_device_closed (self);

  return e;

#else

  return ___device_close_virt (self, direction);

#endif
}


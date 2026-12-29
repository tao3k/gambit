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

    {
      park_ffi = (allow_park &&
                  (delta_tv == NULL ||
                   delta_tv->tv_sec > 0 ||
                   delta_tv->tv_usec > 0));
      ___mask_heartbeat_interrupts_begin (&heartbeat_interrupts);

      if (park_ffi)
        ___enter_blocking_ffi (___PSTATE);
      result =
        select (state.highest_fd_plus_1,
                ___CAST(fd_set*, state.readfds),
                ___CAST(fd_set*, state.writefds),
                ___CAST(fd_set*, state.exceptfds),
                delta_tv);

      if (result < 0)
        {
          if (errno == EBADF)
            {
              /*
               * Under SMP another processor may close a descriptor while
               * this processor enters select(). Clear bitmaps and return
               * cleanly so Scheme re-checks waiting device condvars.
               */
              ___FD_ZERO(state.readfds, ___PSTATE->os.fdset.size);
              ___FD_ZERO(state.writefds, ___PSTATE->os.fdset.size);
              if (state.exceptfds != NULL)
                ___FD_ZERO(state.exceptfds, ___PSTATE->os.fdset.size);
              result = 0;
            }
          else
            e = err_code_from_errno ();
        }
      if (park_ffi)
        ___leave_blocking_ffi (___PSTATE);
    }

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
    {
#ifdef USE_ppoll
      park_ffi = (allow_park &&
                  (delta_ts == NULL ||
                   delta_ts->tv_sec > 0 ||
                   delta_ts->tv_nsec > 0));
#else
      park_ffi = (allow_park && delta_msecs != 0);
#endif
      ___mask_heartbeat_interrupts_begin (&heartbeat_interrupts);

      if (park_ffi)
        ___enter_blocking_ffi (___PSTATE);
#ifdef USE_ppoll
      result = ppoll (state.pollfds, state.pollfd_count, delta_ts, NULL);
#else
      result = poll (state.pollfds, state.pollfd_count, delta_msecs);
#endif
      if (result < 0)
        e = err_code_from_errno ();
      if (park_ffi)
        ___leave_blocking_ffi (___PSTATE);

      ___mask_heartbeat_interrupts_end (&heartbeat_interrupts);
    }

    /* Set the active bitmaps */
    if (result > 0)
      {
        int errmask = (POLLERR | POLLHUP | POLLNVAL);
        int active = result;
        int x;

        for (x = 0; x < state.pollfd_count && active > 0; ++x)
          {
            if (state.pollfds[x].revents)
              {
                int fd = state.pollfds[x].fd;

                if (fd >= 0 && fd < ___PSTATE->os.fdset.size)
                  {
                    if (state.pollfds[x].events & POLLIN)
                      {
                        if (state.pollfds[x].revents & (POLLIN | errmask))
                          ___FD_SET(fd, state.readfds);
                      }

                    if (state.pollfds[x].events & POLLOUT)
                      {
                        if (state.pollfds[x].revents & (POLLOUT | errmask))
                          ___FD_SET(fd, state.writefds);
                      }
                  }

                --active;
              }
          }
      }

  poll_done:

    state.timeout_reached = (result == 0);
  }
#endif


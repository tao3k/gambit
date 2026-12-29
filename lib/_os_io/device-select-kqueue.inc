#ifdef USE_kqueue
  {
    ___mask_heartbeat_interrupts_state heartbeat_interrupts;
    struct timeval delta_tv_struct;
    struct timeval *delta_tv = &delta_tv_struct;
    struct timespec delta_ts_struct;
    struct timespec *delta_ts;
    struct timespec zero_ts;
    int result = 0;
    int idx;

    zero_ts.tv_sec = 0;
    zero_ts.tv_nsec = 0;

    ___absolute_time_to_nonnegative_timeval_maybe_NULL (delta, &delta_tv);

    /* 1. Delete idle FDs from persistent kqueue interest set (want_mask == 0).
     *    Mirror epoll's atomic FD-recycle custody: hold ___fd_op_lock(fd) and
     *    only issue EV_DELETE if ___fd_close_gen_load(fd) == slot->reg_close_gen
     *    so a concurrently closed and recycled FD is never touched. */
    idx = 0;
    while (idx < r->reg_count)
      {
        int fd = r->reg_fds[idx];
        ___reactor_fd_slot *slot = &r->fd_slots[fd];
        if (slot->want_mask == 0)
          {
            if (slot->reg_mask != 0)
              {
                unsigned int cur_cg;
                ___fd_op_lock (fd);
                cur_cg = ___fd_close_gen_load (fd);
                if (cur_cg == slot->reg_close_gen)
                  {
                    struct kevent ch;
                    if (slot->reg_mask & 1)
                      {
                        EV_SET (&ch, ___CAST(___UWORD, fd),
                                EVFILT_READ, EV_DELETE, 0, 0, NULL);
                        (void)kevent (r->kq_fd, &ch, 1, NULL, 0, &zero_ts);
                      }
                    if (slot->reg_mask & 2)
                      {
                        EV_SET (&ch, ___CAST(___UWORD, fd),
                                EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
                        (void)kevent (r->kq_fd, &ch, 1, NULL, 0, &zero_ts);
                      }
                    slot->reg_close_gen = 0u;
                  }
                else
                  {
                    /* Either fd was closed (kernel already detached it) or a
                     * high-FD stripe collision occurred. Record cur_cg so any
                     * subsequent orphan event can lazily EV_DELETE safely. */
                    slot->reg_close_gen = cur_cg;
                  }
                ___fd_op_unlock (fd);
              }
            slot->reg_mask = 0;
            slot->reg_gen = 0;
            slot->always_ready = 0;
            slot->in_reg = 0;
            r->reg_fds[idx] = r->reg_fds[--r->reg_count];
          }
        else
          {
            idx++;
          }
      }

    /* 2. Add/update requested FDs; reuse persistent registration O(1) when
     *    reg_mask == want_mask && reg_gen == want_gen != 0. */
    for (idx = 0; idx < r->want_count; idx++)
      {
        int fd = r->want_fds[idx];
        ___reactor_fd_slot *slot = &r->fd_slots[fd];
        unsigned char wm = slot->want_mask;
        unsigned char rm = slot->reg_mask;
        ___WORD wg = slot->want_gen;
        ___BOOL same_gen = (slot->reg_gen != 0 && slot->reg_gen == wg);

        if (same_gen && slot->always_ready)
          {
            reactor_mark_ready (r, fd, (wm & 1) != 0, (wm & 2) != 0);
            state.immediate_ready = 1;
            continue;
          }

        if (same_gen && rm == wm)
          continue;

        {
          ___BOOL stale_closed = 0;
          ___BOOL is_always_ready = 0;
          ___BOOL mark_rd = 0;
          ___BOOL mark_wr = 0;
          unsigned char new_rm = rm;
          unsigned int close_gen = 0u;
          struct kevent ch;

          ___fd_op_lock (fd);
          close_gen = ___fd_close_gen_load (fd);

          if (slot->want_dev != NULL &&
              ___AW_LOAD_ACQUIRE (&slot->want_dev->dev_gen) != wg)
            {
              /* Device closed concurrently; do not touch possibly recycled fd. */
              stale_closed = 1;
            }
          else
            {
              if (!same_gen)
                {
                  struct stat st;
                  slot->always_ready = 0;
                  if (rm != 0)
                    {
                      if (close_gen == slot->reg_close_gen)
                        {
                          if (rm & 1)
                            {
                              EV_SET (&ch, ___CAST(___UWORD, fd),
                                      EVFILT_READ, EV_DELETE, 0, 0, NULL);
                              (void)kevent (r->kq_fd, &ch, 1, NULL, 0, &zero_ts);
                            }
                          if (rm & 2)
                            {
                              EV_SET (&ch, ___CAST(___UWORD, fd),
                                      EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
                              (void)kevent (r->kq_fd, &ch, 1, NULL, 0, &zero_ts);
                            }
                        }
                      rm = 0;
                      new_rm = 0;
                      slot->reg_mask = 0;
                      slot->reg_close_gen = 0u;
                    }

                  if (fstat (fd, &st) == 0 && S_ISREG (st.st_mode))
                    {
                      /* Regular files are always immediately ready under POSIX
                       * select/poll (including at EOF, where BSD kqueue blocks). */
                      is_always_ready = 1;
                    }
                }

              if (!is_always_ready)
                {
                  if (wm & 1)
                    {
                      if (!same_gen || !(rm & 1))
                        {
                          EV_SET (&ch, ___CAST(___UWORD, fd),
                                  EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0, NULL);
                          if (kevent (r->kq_fd, &ch, 1, NULL, 0, &zero_ts) < 0)
                            {
                              if (errno == EINVAL || errno == ENODEV || errno == EPERM)
                                is_always_ready = 1;
                              mark_rd = 1;
                              new_rm &= ___CAST(unsigned char, ~1);
                            }
                          else
                            new_rm |= 1;
                        }
                    }
                  else if (rm & 1)
                    {
                      if (close_gen == slot->reg_close_gen)
                        {
                          EV_SET (&ch, ___CAST(___UWORD, fd),
                                  EVFILT_READ, EV_DELETE, 0, 0, NULL);
                          (void)kevent (r->kq_fd, &ch, 1, NULL, 0, &zero_ts);
                        }
                      new_rm &= ___CAST(unsigned char, ~1);
                    }

                  if (!is_always_ready)
                    {
                      if (wm & 2)
                        {
                          if (!same_gen || !(rm & 2))
                            {
                              EV_SET (&ch, ___CAST(___UWORD, fd),
                                      EVFILT_WRITE, EV_ADD | EV_ENABLE, 0, 0, NULL);
                              if (kevent (r->kq_fd, &ch, 1, NULL, 0, &zero_ts) < 0)
                                {
                                  if (errno == EINVAL || errno == ENODEV || errno == EPERM)
                                    is_always_ready = 1;
                                  mark_wr = 1;
                                  new_rm &= ___CAST(unsigned char, ~2);
                                }
                              else
                                new_rm |= 2;
                            }
                        }
                      else if (rm & 2)
                        {
                          if (close_gen == slot->reg_close_gen)
                            {
                              EV_SET (&ch, ___CAST(___UWORD, fd),
                                      EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
                              (void)kevent (r->kq_fd, &ch, 1, NULL, 0, &zero_ts);
                            }
                          new_rm &= ___CAST(unsigned char, ~2);
                        }
                    }
                }
            }

          ___fd_op_unlock (fd);

          if (stale_closed)
            {
              slot->reg_mask = 0;
              slot->reg_gen = 0;
              slot->reg_close_gen = 0u;
              reactor_mark_ready (r, fd, (wm & 1) != 0, (wm & 2) != 0);
              state.immediate_ready = 1;
              continue;
            }

          if (is_always_ready)
            {
              slot->reg_mask = 0;
              slot->reg_gen = wg;
              slot->reg_close_gen = 0u;
              slot->always_ready = 1;
              reactor_mark_ready (r, fd, (wm & 1) != 0, (wm & 2) != 0);
              state.immediate_ready = 1;
              continue;
            }

          if (mark_rd || mark_wr)
            {
              reactor_mark_ready (r, fd, mark_rd, mark_wr);
              state.immediate_ready = 1;
            }

          if (new_rm != 0 && !slot->in_reg)
            {
              if (reactor_ensure_int_vec (&r->reg_fds, &r->reg_cap, r->reg_count + 1))
                {
                  r->reg_fds[r->reg_count++] = fd;
                  slot->in_reg = 1;
                }
            }
          slot->reg_mask = new_rm;
          slot->reg_gen = (new_rm != 0) ? wg : 0;
          slot->reg_close_gen = (new_rm != 0) ? close_gen : 0u;
        }
      }

    /* Fast path: zero-timeout poll with no FDs. */
    if (r->want_count == 0 && !state.immediate_ready &&
        delta_tv != NULL &&
        (delta_tv->tv_sec < 0 || (delta_tv->tv_sec == 0 && delta_tv->tv_usec == 0)))
      {
        result = 0;
        goto kqueue_done;
      }

    {
      int want_ev = r->want_count + 16;
      if (want_ev > 1024) want_ev = 1024;
      if (want_ev < 64) want_ev = 64;
      reactor_ensure_kevents (&r->events, &r->events_cap, want_ev);
    }

    if (state.immediate_ready)
      {
        delta_ts_struct.tv_sec = 0;
        delta_ts_struct.tv_nsec = 0;
        delta_ts = &delta_ts_struct;
      }
    else if (delta_tv != NULL)
      {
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
      {
        delta_ts = NULL;
      }

    /* 3. Wait or non-blocking poll for ready events. */
    {
      int nret;

      park_ffi = (allow_park &&
                  (delta_ts == NULL ||
                   delta_ts->tv_sec > 0 ||
                   delta_ts->tv_nsec > 0));

      ___mask_heartbeat_interrupts_begin (&heartbeat_interrupts);

      if (park_ffi)
        ___enter_blocking_ffi (___PSTATE);
      nret = kevent (r->kq_fd, NULL, 0, r->events, r->events_cap, delta_ts);
      if (nret < 0)
        e = err_code_from_errno ();
      if (park_ffi)
        ___leave_blocking_ffi (___PSTATE);

      ___mask_heartbeat_interrupts_end (&heartbeat_interrupts);

      if (nret > 0)
        {
          for (idx = 0; idx < nret; idx++)
            {
              struct kevent *ev = &r->events[idx];
#ifdef USE_ASYNC_DEVICE_SELECT_ABORT
#ifdef EVFILT_USER
              if (r->use_evfilt_user && ev->filter == EVFILT_USER)
                {
                  aborted = 1;
                  continue;
                }
#endif
              if (!r->use_evfilt_user &&
                  ev->filter == EVFILT_READ &&
                  ___CAST(int, ev->ident) == ___ps->os.select_abort.reading_fd)
                {
                  aborted = 1;
                  continue;
                }
#endif
              if (ev->filter == EVFILT_READ || ev->filter == EVFILT_WRITE)
                {
                  int rfd = ___CAST(int, ev->ident);
                  if (rfd >= 0 && rfd < r->fd_slots_cap)
                    {
                      unsigned char wm = r->fd_slots[rfd].want_mask;
                      if (wm == 0)
                        {
                          /* Lazy orphan EV_DELETE (e.g. after high-FD stripe
                           * collision skipped Step 1 delete): safe iff close_gen
                           * is unchanged since Step 1. */
                          ___fd_op_lock (rfd);
                          if (___fd_close_gen_load (rfd) == r->fd_slots[rfd].reg_close_gen)
                            {
                              struct kevent dch;
                              EV_SET (&dch, ___CAST(___UWORD, rfd),
                                      ev->filter, EV_DELETE, 0, 0, NULL);
                              (void)kevent (r->kq_fd, &dch, 1, NULL, 0, &zero_ts);
                            }
                          ___fd_op_unlock (rfd);
                        }
                      else
                        {
                          int rd = (ev->filter == EVFILT_READ) && ((wm & 1) != 0);
                          int wr = (ev->filter == EVFILT_WRITE) && ((wm & 2) != 0);
                          if (rd || wr)
                            {
                              reactor_mark_ready (r, rfd, rd, wr);
                              result++;
                            }
                        }
                    }
                }
            }
        }
    }

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT
    if (aborted && !r->use_evfilt_user && ___ps->os.select_abort.reading_fd >= 0)
      {
        for (;;)
          {
            char buf[256];
            ssize_t n = read (___ps->os.select_abort.reading_fd, buf, sizeof (buf));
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
            else if (___CAST(size_t, n) < sizeof (buf))
              break;
          }
      }
#endif

  kqueue_done:
    state.timeout_reached = (result == 0 && !state.immediate_ready && !aborted);
  }
#endif /* USE_kqueue */

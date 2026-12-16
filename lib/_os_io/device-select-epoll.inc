#ifdef USE_epoll
  {
    ___mask_heartbeat_interrupts_state heartbeat_interrupts;
    struct timeval delta_tv_struct;
    struct timeval *delta_tv = &delta_tv_struct;
    int delta_msecs;
    int result = 0;
    int idx;

    ___absolute_time_to_nonnegative_timeval_maybe_NULL (delta, &delta_tv);

    /* 1. Delete idle FDs from persistent epoll set (want_mask == 0). */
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
                /* Only EPOLL_CTL_DEL if fd was never closed since we added it;
                 * otherwise close(fd) already detached it in the kernel and fd
                 * may already be recycled by accept()/socket()/open(). */
                if (cur_cg == slot->reg_close_gen)
                  {
                    (void)epoll_ctl (r->ep_fd, EPOLL_CTL_DEL, fd, NULL);
                    slot->reg_close_gen = 0u;
                  }
                else
                  {
                    /* Record cur_cg so any subsequent orphan event after a
                     * high-FD stripe collision can lazily EPOLL_CTL_DEL safely. */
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

    /* 2. Add/modify requested FDs with FD-generation custody check. */
    for (idx = 0; idx < r->want_count; idx++)
      {
        int fd = r->want_fds[idx];
        ___reactor_fd_slot *slot = &r->fd_slots[fd];
        unsigned char wm = slot->want_mask;
        unsigned char rm = slot->reg_mask;
        ___WORD wg = slot->want_gen;
        ___BOOL same_gen = (slot->reg_gen != 0 && slot->reg_gen == wg);
        struct epoll_event ev;
        int rc;

        if (same_gen && slot->always_ready)
          {
            reactor_mark_ready (r, fd, (wm & 1) != 0, (wm & 2) != 0);
            state.immediate_ready = 1;
            continue;
          }

        if (same_gen && rm == wm)
          continue;

        {
          int saved_errno = 0;
          ___BOOL stale_closed = 0;
          unsigned int close_gen = 0u;
          ___fd_op_lock (fd);

          close_gen = ___fd_close_gen_load (fd);
          if (slot->want_dev != NULL &&
              ___AW_LOAD_ACQUIRE (&slot->want_dev->dev_gen) != wg)
            {
              /* Device closed concurrently; do not touch possibly recycled fd. */
              stale_closed = 1;
              rc = 0;
            }
          else
            {
              if (!same_gen)
                {
                  slot->always_ready = 0;
                  if (rm != 0)
                    {
                      if (close_gen == slot->reg_close_gen)
                        (void)epoll_ctl (r->ep_fd, EPOLL_CTL_DEL, fd, NULL);
                      rm = 0;
                      slot->reg_mask = 0;
                      slot->reg_close_gen = 0u;
                    }
                }

              memset (&ev, 0, sizeof (ev));
              ev.data.fd = fd;
              ev.events = ((wm & 1) ? EPOLLIN : 0) | ((wm & 2) ? EPOLLOUT : 0);

              rc = epoll_ctl (r->ep_fd, (rm == 0) ? EPOLL_CTL_ADD : EPOLL_CTL_MOD, fd, &ev);
              if (rc < 0 && rm != 0 && errno == ENOENT)
                rc = epoll_ctl (r->ep_fd, EPOLL_CTL_ADD, fd, &ev);
              else if (rc < 0 && rm == 0 && errno == EEXIST)
                rc = epoll_ctl (r->ep_fd, EPOLL_CTL_MOD, fd, &ev);

              if (rc < 0)
                saved_errno = errno;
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

          if (rc < 0)
            errno = saved_errno;
          else
            slot->reg_close_gen = close_gen;
        }

        if (rc < 0)
          {
            if (errno == EPERM)
              {
                /* Regular file or /dev/null: always ready under POSIX select/poll. */
                slot->always_ready = 1;
                slot->reg_mask = 0;
                slot->reg_gen = wg;
                reactor_mark_ready (r, fd, (wm & 1) != 0, (wm & 2) != 0);
                state.immediate_ready = 1;
              }
            else if (errno == EBADF)
              {
                slot->reg_mask = 0;
                slot->reg_gen = 0;
                reactor_mark_ready (r, fd, (wm & 1) != 0, (wm & 2) != 0);
                state.immediate_ready = 1;
              }
            else
              {
                e = err_code_from_errno ();
                goto epoll_done;
              }
          }
        else
          {
            if (!slot->in_reg)
              {
                if (reactor_ensure_int_vec (&r->reg_fds, &r->reg_cap, r->reg_count + 1))
                  {
                    r->reg_fds[r->reg_count++] = fd;
                    slot->in_reg = 1;
                  }
              }
            slot->reg_mask = wm;
            slot->reg_gen = wg;
          }
      }

    if (r->want_count == 0 && !state.immediate_ready &&
        delta_tv != NULL &&
        (delta_tv->tv_sec < 0 || (delta_tv->tv_sec == 0 && delta_tv->tv_usec == 0)))
      {
        result = 0;
        goto epoll_done;
      }

    if (state.immediate_ready)
      delta_msecs = 0;
    else if (delta_tv != NULL)
      {
        if (delta_tv->tv_sec < 0)
          delta_msecs = 0;
        else if (delta_tv->tv_sec < (INT_MAX / 1000))
          {
            delta_msecs = ___CAST(int, delta_tv->tv_sec * 1000 + delta_tv->tv_usec / 1000);
            if (delta_msecs == 0 && (delta_tv->tv_sec > 0 || delta_tv->tv_usec > 0))
              delta_msecs = 1;
          }
        else
          delta_msecs = INT_MAX;
      }
    else
      delta_msecs = -1;

    {
      int want_ev = r->want_count + 16;
      if (want_ev > 1024) want_ev = 1024;
      if (want_ev < 64) want_ev = 64;
      reactor_ensure_epoll_events (r, want_ev);
    }

    ___mask_heartbeat_interrupts_begin (&heartbeat_interrupts);

    if (allow_park && delta_msecs != 0)
      ___enter_blocking_ffi (___PSTATE);
    result = epoll_wait (r->ep_fd, r->events, r->events_cap, delta_msecs);
    if (result < 0)
      e = err_code_from_errno ();
    if (allow_park && delta_msecs != 0)
      ___leave_blocking_ffi (___PSTATE);

    ___mask_heartbeat_interrupts_end (&heartbeat_interrupts);

    if (result > 0)
      {
        unsigned int errmask = (EPOLLERR | EPOLLHUP);
        int ready_fds = 0;
        for (idx = 0; idx < result; idx++)
          {
            int rfd = r->events[idx].data.fd;
            unsigned int evs = r->events[idx].events;
#ifdef USE_ASYNC_DEVICE_SELECT_ABORT
            if (rfd == r->wake_fd)
              {
                ___U64 val;
                ssize_t ign = read (r->wake_fd, &val, sizeof (val));
                (void)ign;
                aborted = 1;
                continue;
              }
#endif
            if (rfd >= 0 && rfd < r->fd_slots_cap)
              {
                unsigned char wm = r->fd_slots[rfd].want_mask;
                if (wm == 0)
                  {
                    /* Lazy orphan EPOLL_CTL_DEL (e.g. after high-FD stripe
                     * collision skipped Step 1 delete): safe iff close_gen
                     * is unchanged since Step 1. */
                    ___fd_op_lock (rfd);
                    if (___fd_close_gen_load (rfd) == r->fd_slots[rfd].reg_close_gen)
                      {
                        (void)epoll_ctl (r->ep_fd, EPOLL_CTL_DEL, rfd, NULL);
                        r->fd_slots[rfd].reg_close_gen = 0u;
                      }
                    ___fd_op_unlock (rfd);
                  }
                else
                  {
                    int rd = ((wm & 1) != 0) && ((evs & (EPOLLIN | errmask)) != 0);
                    int wr = ((wm & 2) != 0) && ((evs & (EPOLLOUT | errmask)) != 0);
                    if (rd || wr)
                      {
                        reactor_mark_ready (r, rfd, rd, wr);
                        ready_fds++;
                      }
                  }
              }
          }
        result = ready_fds;
      }

  epoll_done:
    state.timeout_reached = (result == 0 && !state.immediate_ready && !aborted);
  }
#endif /* USE_epoll */

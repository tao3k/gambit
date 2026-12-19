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
        return;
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
    return;

  state->readfds = r->read_bits;
  state->writefds = r->write_bits;
  state->fd_bits_cap = r->bits_cap;

  slot = &r->fd_slots[fd];
  bit = (for_op == FOR_READING) ? 1 : 2;
  if (slot->want_mask == 0)
    {
      if (!reactor_ensure_int_vec (&r->want_fds, &r->want_cap, r->want_count + 1))
        return;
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

      ___mask_heartbeat_interrupts_begin (&heartbeat_interrupts);

      nret = kevent (r->kq_fd, NULL, 0, r->events, r->events_cap, delta_ts);
      if (nret < 0)
        e = err_code_from_errno ();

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

    result = epoll_wait (r->ep_fd, r->events, r->events_cap, delta_msecs);
    if (result < 0)
      e = err_code_from_errno ();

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
            if (GetLastError () == ERROR_INVALID_HANDLE)
              {
                /* Another processor concurrently closed a waitable handle;
                 * re-check device stages instead of aborting the scheduler. */
                state.timeout_reached = 1;
                break;
              }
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
  if (devs_next_heap)
    ___FREE_MEM (state.devs_next);

  return e;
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
      ___CAST(___select_reactor*, ___WORD_LOAD_ACQUIRE (&___ps->os.reactor));
    if (r != NULL)
      {
        int afd = ___CAST(int, ___AW_LOAD_ACQUIRE (&r->abort_fd));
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
      ___CAST(___select_reactor*, ___WORD_LOAD_ACQUIRE (&___ps->os.reactor));
    if (r != NULL)
      {
        int wfd = ___CAST(int, ___AW_LOAD_ACQUIRE (&r->abort_fd));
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


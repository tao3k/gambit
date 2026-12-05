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

  slot = &r->fd_slots[fd];
  bit = (for_op == FOR_READING) ? 1 : 2;
  if (slot->want_mask == 0)
    {
      if (!reactor_ensure_int_vec (&r->want_fds, &r->want_cap, r->want_count + 1))
        return;
      r->want_fds[r->want_count++] = fd;
      slot->want_gen = state->current_dev_gen;
    }
  else if (state->current_dev_gen > slot->want_gen)
    {
      slot->want_gen = state->current_dev_gen;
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
  ___processor_state ___ps = ___PSTATE;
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
  unsigned char dev_borrow_inline[64];
  ___device *saved_inline[64];
  unsigned char *dev_borrow = dev_borrow_inline;
  ___BOOL dev_borrow_heap = 0;
  ___BOOL devs_next_heap = 0;
  ___device_select_entry select_entry;
  ___BOOL used_select_fence = (read_pos > 0 && device_select_mutex_ready);
  ___BOOL any_select_closing = 0;
#ifdef USE_POSIX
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
        {
          state.devs_next = r->devs_next;
          dev_borrow = r->dev_borrow;
        }
      else
#endif
        {
          state.devs_next = ___CAST(int*, ___ALLOC_MEM ((___SIZE_T)read_pos * sizeof (int)));
          dev_borrow = ___CAST(unsigned char*, ___ALLOC_MEM ((___SIZE_T)read_pos * sizeof (unsigned char)));
          if (state.devs_next == NULL || dev_borrow == NULL)
            {
              if (state.devs_next != NULL) ___FREE_MEM (state.devs_next);
              if (dev_borrow != NULL) ___FREE_MEM (dev_borrow);
              return ___FIX(___HEAP_OVERFLOW_ERR);
            }
          devs_next_heap = 1;
          dev_borrow_heap = 1;
        }
    }

#ifdef USE_select_or_poll

#ifdef USE_select
  {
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
    if (r == NULL)
      {
        e = ___FIX(___HEAP_OVERFLOW_ERR);
        goto select_free_scratch;
      }
    if (r->pollfd_cap < 64)
      {
        struct pollfd *np = ___CAST(struct pollfd*, ___ALLOC_MEM (64 * sizeof (struct pollfd)));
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
            r->fd_slots[wfd].want_mask = 0;
        }
      r->want_count = 0;
    }
    state.reactor = r;
    state.current_dev_gen = 0;
    state.immediate_ready = 0;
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

#endif

#ifdef USE_MsgWaitForMultipleObjects

  state.message_queue_mask = 0;
  state.message_queue_dev_pos = -1;

  state.nb_wait_objs = 0;

  state.wait_objs_buffer[state.nb_wait_objs++] = ___time_mod.heartbeat_thread;

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

  state.wait_objs_buffer[state.nb_wait_objs++] = ___ps->os.select_abort;

#endif

#endif

  if (used_select_fence)
    {
      ___MUTEX_LOCK (device_select_mutex);
      select_entry.ps = ___ps;
      select_entry.devs = devs;
      select_entry.count = read_pos;
      select_entry.prev = NULL;
      select_entry.next = active_select_list;
      if (active_select_list != NULL)
        active_select_list->prev = &select_entry;
      active_select_list = &select_entry;

      for (i = 0; i < read_pos; i++)
        {
          ___device *d = devs[i];
          /* FOR_EVENT (0 <= i < event_pos) polls process exit status via
           * waitpid(WNOHANG) and never touches read_fd/write_fd; do not treat
           * half-closed stdin/stdout as a closing event (avoids 0s busy-spin),
           * while still fencing active close_in_progress > 0 below. */
          int dir = (i >= write_pos
                     ? ___DIRECTION_RD
                     : (i >= event_pos
                        ? ___DIRECTION_WR
                        : 0));
          if (d == NULL)
            {
              dev_borrow[i] = 0;
            }
          else if ((d->close_pending_mask & dir) != 0 ||
                   ((dir & ___DIRECTION_RD) != 0 && d->read_stage != ___STAGE_OPEN) ||
                   ((dir & ___DIRECTION_WR) != 0 && d->write_stage != ___STAGE_OPEN))
            {
              dev_borrow[i] = 2;
              any_select_closing = 1;
            }
          else if (d->close_in_progress > 0)
            {
              dev_borrow[i] = 4;
              any_select_closing = 1;
            }
          else
            {
              dev_borrow[i] = 1;
              d->select_active++;
              device_add_ref (d);
            }
        }
      ___MUTEX_UNLOCK (device_select_mutex);

      if (any_select_closing)
        state.timeout = ___time_mod.time_neg_infinity;
    }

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
          if (used_select_fence && dev_borrow[i] != 1)
            {
              int j = state.devs_next[i];
              if (prev == -1)
                dev_list = j;
              else
                state.devs_next[prev] = j;
#ifdef USE_MsgWaitForMultipleObjects
              state.devs_next[i] = -1;
#endif
              i = j;
              continue;
            }
#if defined(USE_kqueue) || defined(USE_epoll)
          state.current_dev_gen = (d != NULL) ? d->dev_gen : 0;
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
                goto select_unborrow_cleanup;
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
    int nchanges = 0;
    int result = 0;
    int idx;
    ___BOOL should_park = 0;

    ___absolute_time_to_nonnegative_timeval_maybe_NULL (delta, &delta_tv);

    /* 1. Sync persistent kqueue interest set: delete idle FDs (want_mask == 0). */
    idx = 0;
    while (idx < r->reg_count)
      {
        int fd = r->reg_fds[idx];
        ___reactor_fd_slot *slot = &r->fd_slots[fd];
        if (slot->want_mask == 0)
          {
            if (slot->reg_mask & 1)
              {
                if (reactor_ensure_kevents (&r->changes, &r->changes_cap, nchanges + 1))
                  EV_SET (&r->changes[nchanges++], ___CAST(uintptr_t, fd),
                          EVFILT_READ, EV_DELETE, 0, 0, NULL);
              }
            if (slot->reg_mask & 2)
              {
                if (reactor_ensure_kevents (&r->changes, &r->changes_cap, nchanges + 1))
                  EV_SET (&r->changes[nchanges++], ___CAST(uintptr_t, fd),
                          EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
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
     *    reg_mask == want_mask && reg_gen == want_gen > 0. */
    for (idx = 0; idx < r->want_count; idx++)
      {
        int fd = r->want_fds[idx];
        ___reactor_fd_slot *slot = &r->fd_slots[fd];
        unsigned char wm = slot->want_mask;
        unsigned char rm = slot->reg_mask;
        ___U64 wg = slot->want_gen;
        ___BOOL same_gen = (slot->reg_gen != 0 && slot->reg_gen == wg);

        if (same_gen && slot->always_ready)
          {
            reactor_mark_ready (r, fd, (wm & 1) != 0, (wm & 2) != 0);
            state.immediate_ready = 1;
            continue;
          }

        if (!same_gen)
          {
            struct stat st;
            slot->always_ready = 0;
            if (fstat (fd, &st) == 0 && S_ISREG (st.st_mode))
              {
                /* Regular files are always immediately ready under POSIX select/poll
                 * (including at EOF, where BSD kqueue EVFILT_READ would block). */
                if (rm & 1)
                  {
                    if (reactor_ensure_kevents (&r->changes, &r->changes_cap, nchanges + 1))
                      EV_SET (&r->changes[nchanges++], ___CAST(uintptr_t, fd),
                              EVFILT_READ, EV_DELETE, 0, 0, NULL);
                  }
                if (rm & 2)
                  {
                    if (reactor_ensure_kevents (&r->changes, &r->changes_cap, nchanges + 1))
                      EV_SET (&r->changes[nchanges++], ___CAST(uintptr_t, fd),
                              EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
                  }
                slot->reg_mask = 0;
                slot->reg_gen = wg;
                slot->always_ready = 1;
                reactor_mark_ready (r, fd, (wm & 1) != 0, (wm & 2) != 0);
                state.immediate_ready = 1;
                continue;
              }
          }

        if (same_gen && rm == wm)
          continue; /* O(1) persistent hit: zero kernel syscalls! */

        if (wm & 1)
          {
            if (!same_gen || !(rm & 1))
              {
                if (reactor_ensure_kevents (&r->changes, &r->changes_cap, nchanges + 1))
                  EV_SET (&r->changes[nchanges++], ___CAST(uintptr_t, fd),
                          EVFILT_READ, EV_ADD | EV_ENABLE, 0, 0, ___CAST(void*, (___WORD)1));
              }
          }
        else if (rm & 1)
          {
            if (reactor_ensure_kevents (&r->changes, &r->changes_cap, nchanges + 1))
              EV_SET (&r->changes[nchanges++], ___CAST(uintptr_t, fd),
                      EVFILT_READ, EV_DELETE, 0, 0, NULL);
          }

        if (wm & 2)
          {
            if (!same_gen || !(rm & 2))
              {
                if (reactor_ensure_kevents (&r->changes, &r->changes_cap, nchanges + 1))
                  EV_SET (&r->changes[nchanges++], ___CAST(uintptr_t, fd),
                          EVFILT_WRITE, EV_ADD | EV_ENABLE, 0, 0, ___CAST(void*, (___WORD)1));
              }
          }
        else if (rm & 2)
          {
            if (reactor_ensure_kevents (&r->changes, &r->changes_cap, nchanges + 1))
              EV_SET (&r->changes[nchanges++], ___CAST(uintptr_t, fd),
                      EVFILT_WRITE, EV_DELETE, 0, 0, NULL);
          }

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

    /* Fast path: non-blocking timeout with no FDs and no pending changelist. */
    if (nchanges == 0 && r->want_count == 0 && !state.immediate_ready &&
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

    /* 3. If there are changelist updates, flush non-blocking first so benign
     *    EV_DELETE ENOENT/EBADF errors never cut a real blocking sleep short. */
    if (nchanges > 0)
      {
        struct timespec zero_ts;
        int nret;
        zero_ts.tv_sec = 0;
        zero_ts.tv_nsec = 0;
        nret = kevent (r->kq_fd, r->changes, nchanges, r->events, r->events_cap, &zero_ts);
        if (nret < 0)
          {
            if (errno != EINTR)
              e = err_code_from_errno ();
            result = nret;
            goto kqueue_done;
          }
        for (idx = 0; idx < nret; idx++)
          {
            struct kevent *ev = &r->events[idx];
            if (ev->flags & EV_ERROR)
              {
                if (ev->udata != NULL)
                  {
                    /* EV_ADD failed (e.g. /dev/null EINVAL/ENODEV/EPERM or EBADF):
                     * clear registration and mark immediately ready (POSIX select parity). */
                    int efd = ___CAST(int, ev->ident);
                    if (efd >= 0 && efd < r->fd_slots_cap)
                      {
                        unsigned char bit = (ev->filter == EVFILT_READ) ? 1 : 2;
                        r->fd_slots[efd].reg_mask &= ~bit;
                        if (ev->data == EINVAL || ev->data == ENODEV || ev->data == EPERM)
                          r->fd_slots[efd].always_ready = 1;
                        reactor_mark_ready (r, efd, ev->filter == EVFILT_READ, ev->filter == EVFILT_WRITE);
                        state.immediate_ready = 1;
                      }
                  }
              }
#ifdef USE_ASYNC_DEVICE_SELECT_ABORT
#ifdef EVFILT_USER
            else if (r->use_evfilt_user && ev->filter == EVFILT_USER)
              {
                aborted = 1;
                state.immediate_ready = 1;
              }
#endif
            else if (!r->use_evfilt_user &&
                     ev->filter == EVFILT_READ &&
                     ___CAST(int, ev->ident) == ___ps->os.select_abort.reading_fd)
              {
                aborted = 1;
                state.immediate_ready = 1;
              }
#endif
            else
              {
                int rfd = ___CAST(int, ev->ident);
                reactor_mark_ready (r, rfd, ev->filter == EVFILT_READ, ev->filter == EVFILT_WRITE);
                result++;
                state.immediate_ready = 1;
              }
          }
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

    /* 4. Wait for ready events, parking cleanly via Tier 3.3 blocking-FFI
     *    when blocking so idle/IO-waiting cores never stall STW GC! */
    should_park = (allow_park &&
                   ___ps->primlock_depth == 0 &&
                   !state.immediate_ready &&
                   (delta_ts == NULL || delta_ts->tv_sec > 0 || delta_ts->tv_nsec > 0));

    if (!state.immediate_ready || result == 0)
      {
        int nret;
        if (should_park)
          ___enter_blocking_ffi (___ps);

        ___mask_heartbeat_interrupts_begin (&heartbeat_interrupts);

        nret = kevent (r->kq_fd, NULL, 0, r->events, r->events_cap, delta_ts);
        if (nret < 0)
          e = err_code_from_errno ();

        ___mask_heartbeat_interrupts_end (&heartbeat_interrupts);

        if (should_park)
          ___leave_blocking_ffi (___ps);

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
                    reactor_mark_ready (r, rfd, ev->filter == EVFILT_READ, ev->filter == EVFILT_WRITE);
                    result++;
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
    ___BOOL should_park = 0;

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
              (void)epoll_ctl (r->ep_fd, EPOLL_CTL_DEL, fd, NULL);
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
        ___U64 wg = slot->want_gen;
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
          continue; /* O(1) persistent hit: zero epoll_ctl syscalls! */

        if (!same_gen)
          {
            slot->always_ready = 0;
            if (rm != 0)
              {
                (void)epoll_ctl (r->ep_fd, EPOLL_CTL_DEL, fd, NULL);
                rm = 0;
                slot->reg_mask = 0;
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

    should_park = (allow_park &&
                   ___ps->primlock_depth == 0 &&
                   !state.immediate_ready &&
                   delta_msecs != 0);

    if (should_park)
      ___enter_blocking_ffi (___ps);

    ___mask_heartbeat_interrupts_begin (&heartbeat_interrupts);

    result = epoll_wait (r->ep_fd, r->events, r->events_cap, delta_msecs);
    if (result < 0)
      e = err_code_from_errno ();

    ___mask_heartbeat_interrupts_end (&heartbeat_interrupts);

    if (should_park)
      ___leave_blocking_ffi (___ps);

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
                int rd = ((wm & 1) != 0) && ((evs & (EPOLLIN | errmask)) != 0);
                int wr = ((wm & 2) != 0) && ((evs & (EPOLLOUT | errmask)) != 0);
                if (rd || wr)
                  {
                    reactor_mark_ready (r, rfd, rd, wr);
                    ready_fds++;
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
    ___BOOL should_park = 0;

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
            result = 0;

            goto select_done;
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

            goto select_done;
          }
#endif
#endif
      }

    should_park = (allow_park &&
                   ___ps->primlock_depth == 0 &&
                   (delta_tv == NULL || delta_tv->tv_sec > 0 || delta_tv->tv_usec > 0));

    if (should_park)
      ___enter_blocking_ffi (___ps);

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

    if (should_park)
      ___leave_blocking_ffi (___ps);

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
    ___BOOL should_park = 0;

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

    should_park = (allow_park &&
                   ___ps->primlock_depth == 0 &&
                   (delta_ts == NULL || delta_ts->tv_sec > 0 || delta_ts->tv_nsec > 0));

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

    should_park = (allow_park &&
                   ___ps->primlock_depth == 0 &&
                   delta_msecs != 0);

#endif

    if (should_park)
      ___enter_blocking_ffi (___ps);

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

    if (should_park)
      ___leave_blocking_ffi (___ps);

    /* Set the active bitmaps */
    if (result > 0)
      {
        int errmask = (POLLERR | POLLHUP | POLLNVAL);
        int active = result;
        int fdset_size = ___ps->os.fdset.size;
        int x;

        for (x = 0; x < state.pollfd_count && active > 0; ++x)
          {
            if (state.pollfds[x].revents)
              {
                int fd = state.pollfds[x].fd;
                if (fd >= 0 && fd < fdset_size)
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

  if (___FD_ISSET(___ps->os.select_abort.reading_fd, state.readfds))
    {
      /* self-pipe has available data to read, discard all of it */

      aborted = 1;

      for (;;)
        {
          char buf[256];
          int n = read (___ps->os.select_abort.reading_fd, buf, sizeof(buf));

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

  {
    ___device **saved_devs = NULL;
    ___BOOL saved_devs_heap = 0;
    ___BOOL check_active = (e == ___FIX(___NO_ERR));

    if (used_select_fence)
      {
        if (read_pos <= 64)
          saved_devs = saved_inline;
#ifdef USE_POSIX
        else if (r != NULL && r->dev_cap >= read_pos)
          saved_devs = r->saved_devs;
#endif
        else
          {
            saved_devs = ___CAST(___device**, ___ALLOC_MEM((___SIZE_T)read_pos * sizeof(___device*)));
            saved_devs_heap = (saved_devs != NULL);
          }
        if (saved_devs == NULL)
          {
            e = ___FIX(___HEAP_OVERFLOW_ERR);
            goto select_unborrow_cleanup;
          }

        ___MUTEX_LOCK (device_select_mutex);
        if (select_entry.prev != NULL)
          select_entry.prev->next = select_entry.next;
        else
          active_select_list = select_entry.next;
        if (select_entry.next != NULL)
          select_entry.next->prev = select_entry.prev;

        /* Snapshot close_pending_mask / close_in_progress BEFORE running
         * ___SELECT_PASS_CHECK while KEEPING d->select_active > 0 so no
         * concurrent ___device_close can mutate fd/stages/TLS/process state
         * during ___SELECT_PASS_CHECK. */
        for (i = 0; i < read_pos; i++)
          {
            saved_devs[i] = devs[i];
            if (dev_borrow[i] == 1)
              {
                ___device *d = devs[i];
                int dir = (i >= write_pos
                           ? ___DIRECTION_RD
                           : (i >= event_pos
                              ? ___DIRECTION_WR
                              : 0));
                if ((d->close_pending_mask & dir) != 0 || d->close_in_progress > 0)
                  dev_borrow[i] = 3;
              }
          }
        ___MUTEX_UNLOCK (device_select_mutex);
      }

    for (i = read_pos - 1; i >= 0; i--)
      {
        ___device *d = devs[i];
        if (used_select_fence && (dev_borrow[i] == 2 || dev_borrow[i] == 3))
          {
            devs[i] = NULL;
          }
        else if (check_active && d != NULL && (!used_select_fence || dev_borrow[i] == 1))
          {
            ___SCMOBJ ce = ___device_select_virt
                             (d,
                              i>=write_pos ? FOR_READING
                                           : i>=event_pos ? FOR_WRITING
                                                          : FOR_EVENT,
                              i,
                              ___SELECT_PASS_CHECK,
                              &state);
            if (ce != ___FIX(___NO_ERR))
              {
                e = ce;
                check_active = 0;
              }
          }
      }

    if (used_select_fence)
      {
        ___BOOL need_broadcast = 0;

        ___MUTEX_LOCK (device_select_mutex);
        for (i = 0; i < read_pos; i++)
          {
            if (dev_borrow[i] == 1 || dev_borrow[i] == 3)
              {
                ___device *d = (saved_devs != NULL) ? saved_devs[i] : devs[i];
                if (d != NULL && --d->select_active == 0 && d->close_waiters > 0)
                  need_broadcast = 1;
              }
          }
        if (need_broadcast)
          ___CONDVAR_BROADCAST (device_select_cond);
        ___MUTEX_UNLOCK (device_select_mutex);

        for (i = read_pos - 1; i >= 0; i--)
          {
            if (dev_borrow[i] == 1 || dev_borrow[i] == 3)
              {
                ___device *d = (saved_devs != NULL) ? saved_devs[i] : devs[i];
                if (d != NULL)
                  ___device_release (d);
              }
          }

        if (saved_devs_heap)
          ___FREE_MEM (saved_devs);
      }
  }

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

  if (aborted && e == ___FIX(___NO_ERR))
    e = ___FIX(___ERRNO_ERR(EINTR));

#endif

 select_free_scratch:
  if (devs_next_heap)
    ___FREE_MEM (state.devs_next);
  if (dev_borrow_heap)
    ___FREE_MEM (dev_borrow);
  return e;

select_unborrow_cleanup:
  if (used_select_fence)
    {
      ___BOOL need_broadcast = 0;

      ___MUTEX_LOCK (device_select_mutex);
      if (select_entry.prev != NULL)
        select_entry.prev->next = select_entry.next;
      else
        active_select_list = select_entry.next;
      if (select_entry.next != NULL)
        select_entry.next->prev = select_entry.prev;

      for (i = 0; i < read_pos; i++)
        {
          if (dev_borrow[i] == 1)
            {
              ___device *d = devs[i];
              if (--d->select_active == 0 && d->close_waiters > 0)
                need_broadcast = 1;
            }
        }
      if (need_broadcast)
        ___CONDVAR_BROADCAST (device_select_cond);
      ___MUTEX_UNLOCK (device_select_mutex);

      for (i = 0; i < read_pos; i++)
        {
          if (dev_borrow[i] == 1)
            ___device_release (devs[i]);
        }
    }

  goto select_free_scratch;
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
  return device_select_impl (devs, nb_read_devs, nb_write_devs, nb_event_devs, timeout, 0);
}


void ___device_select_abort
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

#ifdef USE_POSIX
  int saved_errno = errno;

#if defined(USE_kqueue)
  {
    ___select_reactor *r =
      ___CAST(___select_reactor*, ___WORD_LOAD_ACQUIRE (&___ps->os.reactor));
    if (r != NULL)
      {
        int afd = ___CAST(int, ___WORD_LOAD_ACQUIRE (&r->abort_fd));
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
        int wfd = ___CAST(int, ___WORD_LOAD_ACQUIRE (&r->abort_fd));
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
    static char buf[] = { 0 };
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
  int newly_masked = 0;

  if (device_select_mutex_ready)
    {
      /* Park across device_select_mutex/condvar wait so a closing thread waiting
       * for a parked ___device_select reader never stalls a STW GC barrier while
       * the reader is blocked in ___leave_blocking_ffi waiting for that GC. */
      ___processor_state ___ps = ___PSTATE;
      int parked_close = (___ps != NULL && ___ps->primlock_depth == 0);
      if (parked_close)
        ___enter_blocking_ffi (___ps);
      ___MUTEX_LOCK (device_select_mutex);
      self->close_waiters++;
      while (self->close_in_progress > 0)
        ___CONDVAR_WAIT (device_select_cond, device_select_mutex);
      self->close_in_progress = 1;
      newly_masked = direction & ~self->close_pending_mask;
      self->close_pending_mask |= direction;
      while (self->select_active > 0)
        {
          ___device_select_entry *ent;
          for (ent = active_select_list; ent != NULL; ent = ent->next)
            {
              int k;
              for (k = 0; k < ent->count; k++)
                {
                  if (ent->devs[k] == self)
                    {
                      ___device_select_abort (ent->ps);
                      break;
                    }
                }
            }
          ___CONDVAR_WAIT (device_select_cond, device_select_mutex);
        }
      self->close_waiters--;
      ___MUTEX_UNLOCK (device_select_mutex);
      if (parked_close)
        ___leave_blocking_ffi (___ps);
    }

  e = ___device_close_virt (self, direction);

  if (device_select_mutex_ready)
    {
      ___MUTEX_LOCK (device_select_mutex);
      if (e == ___ERR_CODE_EAGAIN)
        self->close_pending_mask &= ~newly_masked;
      else
        self->dev_gen = ++global_device_gen; /* invalidate persistent kqueue/epoll slots */
      self->close_in_progress = 0;
      if (self->close_waiters > 0)
        ___CONDVAR_BROADCAST (device_select_cond);
      ___MUTEX_UNLOCK (device_select_mutex);
    }

  return e;
}

___HIDDEN void device_transfer_close_responsibility
   ___P((___device *self),
        (self)
___device *self;)
{
  /*
   * Transfer responsibility for closing device to the runtime system.
   */

  self->close_direction = self->direction;
}

___HIDDEN void device_add_ref
   ___P((___device *self),
        (self)
___device *self;)
{
#ifdef USE_PUMPS
  InterlockedIncrement (&self->refcount);
#elif defined(__GNUC__) || defined(__clang__)
  __atomic_fetch_add (&self->refcount, 1, __ATOMIC_RELAXED);
#else
  self->refcount++;
#endif
}

___SCMOBJ ___device_release
   ___P((___device *self),
        (self)
___device *self;)
{
  ___SCMOBJ e = ___FIX(___NO_ERR);

  if (
#ifdef USE_PUMPS
      InterlockedDecrement (&self->refcount) == 0
#elif defined(__GNUC__) || defined(__clang__)
      __atomic_sub_fetch (&self->refcount, 1, __ATOMIC_ACQ_REL) == 0
#else
      --self->refcount == 0
#endif
      )
    {
      e = ___device_release_virt (self);
      ___FREE_MEM(self);
    }

  return e;
}

___SCMOBJ ___device_cleanup
   ___P((___device *self),
        (self)
___device *self;)
{
  ___SCMOBJ e;
  ___device *devs[1];

  if (!device_remove_from_group_if_member (self))
    return ___FIX(___UNKNOWN_ERR);

  for (;;)
    {
      e = ___device_close (self, ___DIRECTION_RD);
      if (e == ___FIX(___NO_ERR))
        break;
      if (e != ___ERR_CODE_EAGAIN)
        return e;

      devs[0] = self;
      e = ___device_select (devs, 1, 0, 0, ___time_mod.time_pos_infinity);
      if (e != ___FIX(___NO_ERR))
        return e;
    }

  for (;;)
    {
      e = ___device_close (self, ___DIRECTION_WR);
      if (e == ___FIX(___NO_ERR))
        break;
      if (e != ___ERR_CODE_EAGAIN)
        return e;

      devs[0] = self;
      e = ___device_select (devs, 0, 1, 0, ___time_mod.time_pos_infinity);
      if (e != ___FIX(___NO_ERR))
        return e;
    }

  return ___device_release (self);
}


/*
 * Procedure called by the Scheme runtime when a device is no longer
 * reachable.
 */

___SCMOBJ ___device_cleanup_from_ptr
   ___P((void *ptr),
        (ptr)
void *ptr;)
{
  return ___device_cleanup (___CAST(___device*,ptr));
}



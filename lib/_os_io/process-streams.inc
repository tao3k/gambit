/*---------------------------------------------------------------------------*/

/* Process stream device */

#ifdef USE_WIN32

/* Exit code of a process ended by a signal, as reported by Unix shells. */

#define WIN32_SIGNAL_EXIT_CODE(signo) ___CAST(DWORD,128 + (signo))

#endif

typedef struct ___device_process_struct
  {
    ___device_pipe base;

#ifdef USE_POSIX
    pid_t pid;  /* pid of the process */
#endif

#ifdef USE_WIN32
    PROCESS_INFORMATION pi;  /* process information */
    int signo;  /* the signal that ended the process, or 0 */
#endif

#ifndef ___SINGLE_THREADED_VMS
    ___MUTEX_DECL(status_lock) /* serializes status polling, cleanup, and kill */
#endif

    int status;          /* process status */
    ___BOOL got_status;  /* was the status retrieved? */
    ___BOOL cleanuped;   /* has process been cleaned-up? */
    int event_check_interval_nsecs;  /* interval between event checks */
  } ___device_process;

#ifndef ___SINGLE_THREADED_VMS
#define device_process_status_lock(dev)   ___MUTEX_LOCK((dev)->status_lock)
#define device_process_status_unlock(dev) ___MUTEX_UNLOCK((dev)->status_lock)
#else
#define device_process_status_lock(dev)   do {} while (0)
#define device_process_status_unlock(dev) do {} while (0)
#endif

typedef struct ___device_process_vtbl_struct
  {
    ___device_stream_vtbl base;
  } ___device_process_vtbl;

___HIDDEN int ___device_process_kind
   ___P((___device *self),
        (self)
___device *self;)
{
  return ___PROCESS_DEVICE_KIND;
}

___SCMOBJ ___device_process_cleanup
   ___P((___device_process *dev),
        (dev)
___device_process *dev;)
{
  if (!dev->cleanuped)
    {
      dev->cleanuped = 1;

#ifdef USE_POSIX
#endif

#ifdef USE_WIN32

      CloseHandle (dev->pi.hProcess); /* ignore error */
      CloseHandle (dev->pi.hThread); /* ignore error */

#endif
    }

  return ___FIX(___NO_ERR);
}


___SCMOBJ ___device_process_status_set
   ___P((___device_process *dev,
         int status),
        (dev,
         status)
___device_process *dev;
int status;)
{
  ___SCMOBJ e = ___FIX(___NO_ERR);

  if (!dev->got_status)
    {
      dev->status = status;
#ifndef ___SINGLE_THREADED_VMS
      ___SHARED_MEMORY_BARRIER ();
#endif
      dev->got_status = 1;
      e = ___device_process_cleanup (dev); /* ignore error */
    }

  return e;
}


___HIDDEN ___SCMOBJ device_process_status_poll_no_sweep
   ___P((___device_process *dev),
        (dev)
___device_process *dev;)
{
  ___SCMOBJ e = ___FIX(___NO_ERR);

  device_process_status_lock (dev);

  if (!dev->got_status)
    {
#ifdef USE_POSIX

      if (dev->pid > 0)
        {
          int status;
          pid_t pid = ___waitpid_no_EINTR (dev->pid, &status, WNOHANG);

          if (pid == dev->pid &&
              (WIFEXITED(status) || WIFSIGNALED(status)))
            ___device_process_status_set (dev, status); /* ignore error */
        }

#endif

#ifdef USE_WIN32

      DWORD status;

      if (!GetExitCodeProcess (dev->pi.hProcess, &status))
        e = err_code_from_GetLastError ();
      else if (status != STILL_ACTIVE)
        ___device_process_status_set /* ignore error */
          (dev,
           (dev->signo != 0 && status == WIN32_SIGNAL_EXIT_CODE(dev->signo))
           ? dev->signo
           : status << 8);

#endif
    }

  device_process_status_unlock (dev);

  return e;
}


___SCMOBJ ___device_process_status_poll
   ___P((___device_process *dev),
        (dev)
___device_process *dev;)
{
#ifdef USE_POSIX
  if (___AW_LOAD_ACQUIRE (&sigchld_pending))
    device_process_sweep_orphans (___global_device_group ());
#endif

  return device_process_status_poll_no_sweep (dev);
}

#ifdef USE_POSIX
___HIDDEN void device_process_poll_and_release
   ___P((___device *dev),
        (dev)
___device *dev;)
{
  ___device_process *p = ___CAST(___device_process*, dev);
  device_process_status_poll_no_sweep (p); /* ignore error */
  ___device_release (dev); /* ignore error */
}
#endif

___HIDDEN ___SCMOBJ ___device_process_close_raw_virt
   ___P((___device_stream *self,
         int direction),
        (self,
         direction)
___device_stream *self;
int direction;)
{
  ___device_process *d = ___CAST(___device_process*,self);
  ___SCMOBJ e = ___device_pipe_close_raw_virt (self, direction);

  if (e == ___FIX(___NO_ERR))
    {
      if (DEVICE_STAGE_LOAD (&d->base.base.base.read_stage) == ___STAGE_CLOSED &&
          DEVICE_STAGE_LOAD (&d->base.base.base.write_stage) == ___STAGE_CLOSED)
        ___device_process_status_poll (d); /* ignore error */
    }

  return e;
}

___HIDDEN ___SCMOBJ ___device_process_select_raw_virt
   ___P((___device_stream *self,
         int for_op,
         int i,
         int pass,
         ___device_select_state *state),
        (self,
         for_op,
         i,
         pass,
         state)
___device_stream *self;
int for_op;
int i;
int pass;
___device_select_state *state;)
{
  ___device_process *d = ___CAST(___device_process*,self);

  if (for_op != FOR_EVENT)
    return ___device_pipe_select_raw_virt (self, for_op, i, pass, state);

  if (pass == ___SELECT_PASS_1)
    {
      int got;
      int interval = 0;

      ___device_process_status_poll (d); /* ignore error */

      device_process_status_lock (d);
      got = d->got_status;
      if (!got)
        {
          interval = d->event_check_interval_nsecs * 6 / 5;
          if (interval < 1000000)
            interval = 1000000; /* min interval = 0.001 secs */
          else if (interval > 200000000)
            interval = 200000000; /* max interval = 0.2 sec */
          d->event_check_interval_nsecs = interval;
        }
      device_process_status_unlock (d);

      if (got)
        {
          state->devs[i] = NULL;
          state->timeout = ___time_mod.time_neg_infinity;
        }
      else
        ___device_select_add_relative_timeout (state, i, interval * 1e-9);
      return ___FIX(___SELECT_SETUP_DONE);
    }

  /* pass == ___SELECT_PASS_CHECK */

#ifdef USE_WIN32
  /*
   * Win32 has no SIGCHLD handler to set d->got_status asynchronously.
   * Mark the process event condvar ready after the backoff interval so
   * Scheme calls ___os_device_process_status -> ___device_process_status_poll.
   */
  state->devs[i] = NULL;
#else
  {
    int got;
    ___device_process_status_poll (d); /* ignore error */
    device_process_status_lock (d);
    got = d->got_status;
    device_process_status_unlock (d);
    if (got)
      state->devs[i] = NULL;
  }
#endif

  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_process_release_raw_virt
   ___P((___device_stream *self),
        (self)
___device_stream *self;)
{
  ___device_process *d = ___CAST(___device_process*,self);
  ___SCMOBJ e1 = ___device_pipe_release_raw_virt (self);
  ___SCMOBJ e2;

#ifdef USE_POSIX
  if (!d->got_status && d->pid > 0)
    {
      int status;
      pid_t r = ___waitpid_no_EINTR (d->pid, &status, WNOHANG);
      if (r == 0)
        device_process_add_orphan (___global_device_group (), d->pid);
    }
#endif

  e2 = ___device_process_cleanup (d);
#ifndef ___SINGLE_THREADED_VMS
  ___MUTEX_DESTROY(d->status_lock);
#endif
  if (e1 == ___FIX(___NO_ERR))
    e1 = e2;
  return e1;
}

___HIDDEN ___SCMOBJ ___device_process_force_output_raw_virt
   ___P((___device_stream *self,
         int level),
        (self,
         level)
___device_stream *self;
int level;)
{
  return ___device_pipe_force_output_raw_virt (self, level);
}

___HIDDEN ___SCMOBJ ___device_process_seek_raw_virt
   ___P((___device_stream *self,
         ___stream_index *pos,
         int whence),
        (self,
         pos,
         whence)
___device_stream *self;
___stream_index *pos;
int whence;)
{
  return ___device_pipe_seek_raw_virt (self, pos, whence);
}

___HIDDEN ___SCMOBJ ___device_process_read_raw_virt
   ___P((___device_stream *self,
         ___U8 *buf,
         ___stream_index len,
         ___stream_index *len_done),
        (self,
         buf,
         len,
         len_done)
___device_stream *self;
___U8 *buf;
___stream_index len;
___stream_index *len_done;)
{
  return ___device_pipe_read_raw_virt (self, buf, len, len_done);
}

___HIDDEN ___SCMOBJ ___device_process_write_raw_virt
   ___P((___device_stream *self,
         ___U8 *buf,
         ___stream_index len,
         ___stream_index *len_done),
        (self,
         buf,
         len,
         len_done)
___device_stream *self;
___U8 *buf;
___stream_index len;
___stream_index *len_done;)
{
  return ___device_pipe_write_raw_virt (self, buf, len, len_done);
}

___HIDDEN ___SCMOBJ ___device_process_width_virt
   ___P((___device_stream *self),
        (self)
___device_stream *self;)
{
  return ___FIX(80);
}

___HIDDEN ___SCMOBJ ___device_process_default_options_virt
   ___P((___device_stream *self),
        (self)
___device_stream *self;)
{
  return ___device_pipe_default_options_virt (self);
}


___HIDDEN ___SCMOBJ ___device_process_options_set_virt
   ___P((___device_stream *self,
         ___SCMOBJ options),
        (self,
         options)
___device_stream *self;
___SCMOBJ options;)
{
  return ___device_pipe_options_set_virt (self, options);
}


___HIDDEN ___device_process_vtbl ___device_process_table =
{
  {
    {
      ___device_process_kind,
      ___device_stream_select_virt,
      ___device_stream_release_virt,
      ___device_stream_force_output_virt,
      ___device_stream_close_virt
    },
    ___device_process_select_raw_virt,
    ___device_process_release_raw_virt,
    ___device_process_force_output_raw_virt,
    ___device_process_close_raw_virt,
    ___device_process_seek_raw_virt,
    ___device_process_read_raw_virt,
    ___device_process_write_raw_virt,
    ___device_process_width_virt,
    ___device_process_default_options_virt,
    ___device_process_options_set_virt
  }
};

#ifdef USE_POSIX

___SCMOBJ ___device_process_setup_from_pid
   ___P((___device_process **dev,
         ___device_group *dgroup,
         pid_t pid,
         int fd_stdin,
         int fd_stdout,
         int direction),
        (dev,
         dgroup,
         pid,
         fd_stdin,
         fd_stdout,
         direction)
___device_process **dev;
___device_group *dgroup;
pid_t pid;
int fd_stdin;
int fd_stdout;
int direction;)
{
  ___device_process *d;

#ifdef USE_FDSET_RESIZING

  if (!___fdset_resize (fd_stdin, fd_stdout))
    return ___FIX(___HEAP_OVERFLOW_ERR);

#endif

  d = ___CAST(___device_process*,
              ___ALLOC_MEM(sizeof (___device_process)));

  if (d == NULL)
    return ___FIX(___HEAP_OVERFLOW_ERR);

  /*
   * Setup file descriptors to perform nonblocking I/O.
   */

  if ((fd_stdout >= 0 &&
       (direction & ___DIRECTION_RD) &&
       (___set_fd_blocking_mode (fd_stdout, 0) < 0)) ||
      (fd_stdin >= 0 &&
       (direction & ___DIRECTION_WR) &&
       (___set_fd_blocking_mode (fd_stdin, 0) < 0)))
    {
      ___SCMOBJ e = err_code_from_errno ();
      ___FREE_MEM(d);
      return e;
    }

  d->base.base.base.vtbl = &___device_process_table;
  d->base.fd_rd = fd_stdout;
  d->base.fd_wr = fd_stdin;
  d->base.poll_interval_nsecs = 0; /* writing end already opened */
  d->pid = pid;
#ifndef ___SINGLE_THREADED_VMS
  ___MUTEX_INIT(d->status_lock);
#endif
  d->status = -1;
  d->got_status = 0;
  d->cleanuped = 0;
  d->event_check_interval_nsecs = 0;

  *dev = d;

  {
    ___SCMOBJ e = ___device_stream_setup
                    (&d->base.base,
                     dgroup,
                     direction,
                     0, /* no specific io_settings */
                     0);
    /*
     * Unified post-registration reap invariant: if pid > 0 already exited and
     * another core consumed the sole sigchld_pending sweep before d entered
     * dgroup, poll WNOHANG immediately so no caller can leak a zombie.
     */
    if (e == ___FIX(___NO_ERR) && pid > 0)
      device_process_status_poll_no_sweep (d);
    return e;
  }
}

#endif

#ifdef USE_WIN32

___SCMOBJ ___device_process_setup_from_process
   ___P((___device_process **dev,
         ___device_group *dgroup,
         PROCESS_INFORMATION pi,
         HANDLE hstdin,
         HANDLE hstdout,
         int direction),
        (dev,
         dgroup,
         pi,
         hstdin,
         hstdout,
         direction)
___device_process **dev;
___device_group *dgroup;
PROCESS_INFORMATION pi;
HANDLE hstdin;
HANDLE hstdout;
int direction;)
{
  ___device_process *d;

  d = ___CAST(___device_process*,
              ___ALLOC_MEM(sizeof (___device_process)));

  if (d == NULL)
    return ___FIX(___HEAP_OVERFLOW_ERR);

  d->base.base.base.vtbl = &___device_process_table;
  d->base.h_rd = hstdout;
  d->base.h_wr = hstdin;
  d->base.poll_interval_nsecs = 0; /* writing end already opened */
  d->pi = pi;
  d->signo = 0;
#ifndef ___SINGLE_THREADED_VMS
  ___MUTEX_INIT(d->status_lock);
#endif
  d->status = -1;
  d->got_status = 0;
  d->cleanuped = 0;
  d->event_check_interval_nsecs = 0;

  *dev = d;

  return ___device_stream_setup
           (&d->base.base,
            dgroup,
            direction,
            0, /* no specific io_settings */
            0);
}

#endif



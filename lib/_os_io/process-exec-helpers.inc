/* The child callback must exec or _exit using only async-signal-safe calls.
   The caller owns the returned foreign object's still reference. */
___SCMOBJ ___os_device_process_fork
   ___P((void (*child) (void *), void *context),
        (child, context)
void (*child) (void *);
void *context;)
{
#ifdef USE_POSIX
  ___device_process *d;
  ___SCMOBJ dev, e;
  sigset_t all, previous;
  pid_t pid;
  int error;

  e = ___device_process_setup_from_pid (&d, ___global_device_group (),
                                        -1, -1, -1, 0);
  if (e != ___FIX(___NO_ERR)) return ___FIX(-ENOMEM);
  e = ___NONNULLPOINTER_to_SCMOBJ (___PSTATE, d, ___FAL,
                                   ___device_cleanup_from_ptr, &dev, ___RETURN_POS);
  if (e != ___FIX(___NO_ERR))
    {
      ___device_cleanup ((___device*)d);
      return ___FIX(-ENOMEM);
    }

  sigfillset (&all);
  ___thread_sigmask (SIG_SETMASK, &all, &previous);

  pid = fork ();
  if (pid == 0)
    {
      ___fd_op_locks_reset_after_fork ();
      child (context);
      _exit (127);
    }
  error = errno;
  if (pid > 0)
    {
      device_process_status_lock (d);
      d->pid = pid;
      device_process_status_unlock (d);
    }
  ___thread_sigmask (SIG_SETMASK, &previous, NULL);
  if (pid > 0)
    {
      /* Reap immediately if child exited while d->pid was 0 during a cross-core SIGCHLD sweep. */
      device_process_status_poll_no_sweep (d);
      return dev;
    }

  ___release_foreign (dev);
  ___release_scmobj (dev);
  return ___FIX(-error);
#else
  return ___FIX(___UNIMPL_ERR);
#endif
}

/* Returns 0 or a negated errno. A process that has ended isn't an error.
   Windows has no signals. There, 0 checks the process, and SIGKILL (9) and
   SIGTERM (15) both end it at once, but not the processes it has started. */
___SCMOBJ ___os_device_process_signal
   ___P((___SCMOBJ dev, int signo),
        (dev, signo)
___SCMOBJ dev;
int signo;)
{
#ifdef USE_POSIX
  ___device_process *d =
    ___CAST(___device_process*, device_borrow_from_foreign (dev));
  int error = 0;

  if (d == NULL)
    return ___FIX(-ESRCH);

  device_process_status_lock (d);
  if (!d->got_status && d->pid > 0)
    {
      int status;
      pid_t r = ___waitpid_no_EINTR (d->pid, &status, WNOHANG);
      if (r == d->pid && (WIFEXITED(status) || WIFSIGNALED(status)))
        ___device_process_status_set (d, status); /* ignore error */
      else if (kill (d->pid, signo) < 0 && errno != ESRCH)
        error = errno;
    }
  device_process_status_unlock (d);

  ___device_release (___CAST(___device*, d));
  return ___FIX(-error);
#else
#ifdef USE_WIN32
  ___device_process *d =
    ___CAST(___device_process*, device_borrow_from_foreign (dev));
  int error = 0;

  if (d == NULL)
    return ___FIX(-ESRCH);

  device_process_status_lock (d);
  if (!d->got_status &&
      WaitForSingleObject (d->pi.hProcess, 0) != WAIT_OBJECT_0 &&
      signo != 0)
    {
      if (signo != 9 && signo != 15)
        error = EINVAL;
      else if (d->signo == 0)
        {
          if (TerminateProcess (d->pi.hProcess, WIN32_SIGNAL_EXIT_CODE(signo)))
            d->signo = signo;
          else if (GetLastError () != ERROR_ACCESS_DENIED)
            error = EPERM;
        }
    }
  device_process_status_unlock (d);

  ___device_release (___CAST(___device*, d));
  return ___FIX(-error);
#else
  return ___FIX(___UNIMPL_ERR);
#endif
#endif
}

___SCMOBJ ___os_device_process_pid
   ___P((___SCMOBJ dev),
        (dev)
___SCMOBJ dev;)
{
  ___device_process *d =
    ___CAST(___device_process*, device_borrow_from_foreign (dev));
  ___SCMOBJ res = ___FIX(0);

  if (d == NULL)
    return ___FIX(0);

#ifdef USE_POSIX
  res = ___FIX(d->pid);
#elif defined(USE_WIN32)
  res = ___FIX(d->pi.dwProcessId);
#endif

  ___device_release (___CAST(___device*, d));
  return res;
}


___SCMOBJ ___os_device_process_status
   ___P((___SCMOBJ dev),
        (dev)
___SCMOBJ dev;)
{
  ___device_process *d =
    ___CAST(___device_process*, device_borrow_from_foreign (dev));
  ___SCMOBJ e;
  int got;
  int st;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  if ((e = ___device_process_status_poll (d)) != ___FIX(___NO_ERR))
    {
      ___device_release (___CAST(___device*, d));
      return e;
    }

  device_process_status_lock (d);
  got = d->got_status;
  st = d->status;
  device_process_status_unlock (d);

  ___device_release (___CAST(___device*, d));

  if (!got)
    return ___FAL;

  return ___FIX(st);
}


/*---------------------------------------------------------------------------*/

#define ___STREAM_OPEN_PATH_SUPPORTED

#ifdef ___STREAM_OPEN_PATH_SUPPORTED

___SCMOBJ ___device_stream_setup_from_path
   ___P((___device_stream **dev,
         ___device_group *dgroup,
         ___STRING_TYPE(___STREAM_OPEN_PATH_CE_SELECT) path,
         int flags,
         int mode),
        (dev,
         dgroup,
         path,
         flags,
         mode)
___device_stream **dev;
___device_group *dgroup;
___STRING_TYPE(___STREAM_OPEN_PATH_CE_SELECT) path;
int flags;
int mode;)
{
  ___SCMOBJ e;

#ifndef USE_POSIX
#ifndef USE_WIN32

  char *mod;
  int direction;
  ___FILE *stream;

  device_translate_flags (flags,
                          &mod,
                          &direction);

#ifdef ___DEBUG_LOG
  ___printf ("path=\"%s\" mode=%s\n", path, mod);
#endif

  if ((stream = ___fopen (path, mod)) == 0)
    return fnf_or_err_code_from_errno ();

  if ((e = ___device_stream_setup_from_stream
             (dev,
              dgroup,
              stream,
              ___NONE_KIND,
              direction,
              ___GSTATE->setup_params.io_settings[___IO_SETTINGS_FILE]))
      != ___FIX(___NO_ERR))
    ___fclose (stream); /* ignore error */

#endif
#endif

#ifdef USE_POSIX

  int fl;
  int direction;
  int fd;

  device_translate_flags (flags,
                          &fl,
                          &direction);

#ifdef ___DEBUG_LOG
  ___printf ("path=\"%s\" fl=%d\n", path, fl);
#endif

  if ((fd = open_long_path (path,
                            fl,
#ifdef O_BINARY
                            O_BINARY|
#endif
                            mode))
      < 0)
    return fnf_or_err_code_from_errno ();

  if ((e = ___device_stream_setup_from_fd
             (dev,
              dgroup,
              fd,
              ___NONE_KIND,
              direction,
              ___GSTATE->setup_params.io_settings[___IO_SETTINGS_FILE]))
      != ___FIX(___NO_ERR))
    ___close_no_EINTR (fd); /* ignore error */

#endif

#ifdef USE_WIN32

  DWORD access_mode;
  DWORD share_mode;
  DWORD creation_mode;
  DWORD attributes;
  int direction;
  HANDLE h;

  device_translate_flags (flags,
                          &access_mode,
                          &share_mode,
                          &creation_mode,
                          &attributes,
                          &direction);

  h = CreateFile (path,
                  access_mode,
                  share_mode,
                  NULL,
                  creation_mode,
                  attributes,
                  NULL);

  if (h == INVALID_HANDLE_VALUE)
    return fnf_or_err_code_from_GetLastError ();

  if ((e = ___device_stream_setup_from_handle
             (dev,
              dgroup,
              h,
              flags,
              ___NONE_KIND,
              direction,
              ___GSTATE->setup_params.io_settings[___IO_SETTINGS_FILE]))
      != ___FIX(___NO_ERR))
    CloseHandle (h); /* ignore error */

#endif

  if (e == ___FIX(___NO_ERR))
    device_transfer_close_responsibility (___CAST(___device*,*dev));

  return e;
}

#endif



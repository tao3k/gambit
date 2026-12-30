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

  sigfillset (&all);
  ___thread_sigmask (SIG_SETMASK, &all, &previous);

  e = ___device_process_setup_from_pid (&d, ___global_device_group (),
                                        -1, -1, -1, 0);
  if (e != ___FIX(___NO_ERR)) goto allocation_failed;
  e = ___NONNULLPOINTER_to_SCMOBJ (___PSTATE, d, ___FAL,
                                   ___device_cleanup_from_ptr, &dev, ___RETURN_POS);
  if (e != ___FIX(___NO_ERR))
    {
      ___device_cleanup ((___device*)d);
      goto allocation_failed;
    }

  pid = fork ();
  if (pid == 0)
    {
      child (context);
      _exit (127);
    }
  error = errno;
  if (pid > 0) d->pid = pid;
  ___thread_sigmask (SIG_SETMASK, &previous, NULL);
  if (pid > 0) return dev;

  ___release_foreign (dev);
  ___release_scmobj (dev);
  return ___FIX(-error);

 allocation_failed:
  ___thread_sigmask (SIG_SETMASK, &previous, NULL);
  return ___FIX(-ENOMEM);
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
  ___device_process *d = (___device_process*)___FOREIGN_PTR_FIELD(dev);
  int error = 0;
  sigset_t previous;
  ___thread_sigmask1 (SIG_BLOCK, SIGCHLD, &previous);
  if (!d->got_status && kill (d->pid, signo) < 0 && errno != ESRCH)
    error = errno;
  ___thread_sigmask (SIG_SETMASK, &previous, NULL);
  return ___FIX(-error);
#else
#ifdef USE_WIN32
  ___device_process *d =
    ___CAST(___device_process*,___FOREIGN_PTR_FIELD(dev));

  if (d->got_status ||
      WaitForSingleObject (d->pi.hProcess, 0) == WAIT_OBJECT_0 ||
      signo == 0)
    return ___FIX(0);

  if (signo != 9 && signo != 15)
    return ___FIX(-EINVAL);

  if (d->signo == 0) /* otherwise it is ending already */
    {
      if (TerminateProcess (d->pi.hProcess, WIN32_SIGNAL_EXIT_CODE(signo)))
        d->signo = signo;
      else if (GetLastError () != ERROR_ACCESS_DENIED) /* it is ending */
        return ___FIX(-EPERM);
    }

  return ___FIX(0);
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
    ___CAST(___device_process*,___FOREIGN_PTR_FIELD(dev));

#ifndef USE_POSIX
#ifndef USE_WIN32

  return ___FIX(0);

#endif
#endif

#ifdef USE_POSIX

  return ___FIX(d->pid);

#endif

#ifdef USE_WIN32

  return ___FIX(d->pi.dwProcessId);

#endif
}


___SCMOBJ ___os_device_process_status
   ___P((___SCMOBJ dev),
        (dev)
___SCMOBJ dev;)
{
  ___device_process *d =
    ___CAST(___device_process*,___FOREIGN_PTR_FIELD(dev));
  ___SCMOBJ e;

  if ((e = ___device_process_status_poll (d)) != ___FIX(___NO_ERR))
    return e;

  if (!d->got_status)
    return ___FAL;

  return ___FIX(d->status);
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



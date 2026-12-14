/*---------------------------------------------------------------------------*/

/* Child process interrupts. */

#ifdef USE_SIGNALS

___HIDDEN void sigchld_signal_handler
   ___P((int sig),
        (sig)
int sig;)
{
#ifdef USE_POSIX
  int save_errno = errno;
#ifdef USE_signal
  ___set_signal_handler (SIGCHLD, sigchld_signal_handler);
#endif

  /*
   * A SIGCHLD signal indicates that at least one child has changed
   * status.  There may be more than one because signals are not
   * queued.  For example during a period when the SIGCHLD signal is
   * blocked several child processes can terminate and only one call
   * to the SIGCHLD handler will occur when the SIGCHLD signal is
   * unblocked.  For this reason we must call waitpid in a loop, until
   * the last call indicates that no other child process is available.
   */

  for (;;)
    {
      int status;
      ___device *head;
      pid_t pid = ___waitpid_no_EINTR (-1, &status, WNOHANG);

      if (pid <= 0 ||
          !(WIFEXITED(status) || WIFSIGNALED(status)))
        break;

      /*
       * Find the process device structure for the process which
       * terminated, and save the exit status with the process device.
       */

      head = ___global_device_group ()->list;

      if (head != NULL)
        {
          ___device *d = head->prev;

          do
            {
              if (___device_kind (d) == ___PROCESS_DEVICE_KIND)
                {
                  ___device_process *dev = ___CAST(___device_process*,d);

                  if (dev->pid == pid)
                    {
                      ___device_process_status_set (dev, status); /* ignore error */
                      break;
                    }
                }
              d = d->prev;
            } while  (d != head);
        }
    }
  errno = save_errno;
#endif
}

#endif


___SCMOBJ ___setup_child_interrupt_handling ___PVOID
{
#ifdef USE_SIGNALS

  ___set_signal_handler (SIGPIPE, SIG_IGN);
  ___set_signal_handler (SIGCHLD, sigchld_signal_handler);

  ___thread_sigmask1 (SIG_UNBLOCK, SIGCHLD, NULL);

#endif

  return ___FIX(___NO_ERR);
}


void ___cleanup_child_interrupt_handling ___PVOID
{
#ifdef USE_SIGNALS

  ___set_signal_handler (SIGPIPE, SIG_DFL);
  ___set_signal_handler (SIGCHLD, SIG_DFL);

  ___thread_sigmask1 (SIG_UNBLOCK, SIGCHLD, NULL);

#endif
}


___EXP_FUNC(void,___mask_child_interrupts_begin)
   ___P((___mask_child_interrupts_state *state),
        (state)
___mask_child_interrupts_state *state;)
{
#ifdef USE_SIGNALS

  ___thread_sigmask1 (SIG_BLOCK, SIGCHLD, state->sigset+2);

#endif
}


___EXP_FUNC(void,___mask_child_interrupts_end)
   ___P((___mask_child_interrupts_state *state),
        (state)
___mask_child_interrupts_state *state;)
{
#ifdef USE_SIGNALS

  ___thread_sigmask (SIG_SETMASK, state->sigset+2, NULL);

#endif
}


/*---------------------------------------------------------------------------*/

#ifdef ___PROCESS_PATH_AND_ARGS_ENCODING_LATIN1
#define ___PROCESS_PATH_AND_ARGS_ENCODING(latin1,utf8,ucs2,ucs4,wchar,native) latin1
#else
#ifdef ___PROCESS_PATH_AND_ARGS_ENCODING_UTF8
#define ___PROCESS_PATH_AND_ARGS_ENCODING(latin1,utf8,ucs2,ucs4,wchar,native) utf8
#else
#ifdef ___PROCESS_PATH_AND_ARGS_ENCODING_UCS2
#define ___PROCESS_PATH_AND_ARGS_ENCODING(latin1,utf8,ucs2,ucs4,wchar,native) ucs2
#else
#ifdef ___PROCESS_PATH_AND_ARGS_ENCODING_UCS4
#define ___PROCESS_PATH_AND_ARGS_ENCODING(latin1,utf8,ucs2,ucs4,wchar,native) ucs4
#else
#ifdef ___PROCESS_PATH_AND_ARGS_ENCODING_WCHAR
#define ___PROCESS_PATH_AND_ARGS_ENCODING(latin1,utf8,ucs2,ucs4,wchar,native) wchar
#else
#ifdef ___PROCESS_PATH_AND_ARGS_ENCODING_NATIVE
#define ___PROCESS_PATH_AND_ARGS_ENCODING(latin1,utf8,ucs2,ucs4,wchar,native) native
#endif
#endif
#endif
#endif
#endif
#endif

#ifdef USE_execvp
#define ___PROCESS_PATH_AND_ARGS_CE_SELECT(latin1,utf8,ucs2,ucs4,wchar,native) utf8
#ifndef USE_openpty
#ifndef USE_ptsname
#undef ___PROCESS_PATH_AND_ARGS_CE_SELECT
#endif
#endif
#endif

#ifdef USE_CreateProcess
#ifdef _UNICODE
#define ___PROCESS_PATH_AND_ARGS_CE_SELECT(latin1,utf8,ucs2,ucs4,wchar,native) ucs2
#else
#define ___PROCESS_PATH_AND_ARGS_CE_SELECT(latin1,utf8,ucs2,ucs4,wchar,native) native
#endif
#endif

#ifdef ___PROCESS_PATH_AND_ARGS_CE_SELECT

#ifdef ___PROCESS_PATH_AND_ARGS_ENCODING
#undef ___PROCESS_PATH_AND_ARGS_CE_SELECT
#define ___PROCESS_PATH_AND_ARGS_CE_SELECT(latin1,utf8,ucs2,ucs4,wchar,native) \
___PROCESS_PATH_AND_ARGS_ENCODING(latin1,utf8,ucs2,ucs4,wchar,native)
#endif

#ifdef USE_execvp

___HIDDEN int open_pseudo_terminal_master
   ___P((int *master_fd_ptr,
         int *slave_fd_ptr),
        (master_fd_ptr,
         slave_fd_ptr)
int *master_fd_ptr;
int *slave_fd_ptr;)
{
#ifdef USE_openpty

  return openpty (master_fd_ptr, slave_fd_ptr, NULL, NULL, NULL);

#else
#ifdef USE_getpt

  *slave_fd_ptr = -1;
  return *master_fd_ptr = getpt ();

#else

  *slave_fd_ptr = -1;
  return *master_fd_ptr = open_long_path ("/dev/ptmx", O_RDWR | O_NOCTTY, 0);

#endif
#endif
}


#if 0
#ifndef USE_openpty
/***************************/
#define __USE_XOPEN
#define __USE_GNU
#include <stdlib.h>
#include <stropts.h>
extern char *ptsname (int __fd);
#endif
#endif

___HIDDEN int setup_terminal_slave
   ___P((int slave_fd),
        (slave_fd)
int slave_fd;)
{
  struct termios tios;

  if (tcgetattr (slave_fd, &tios) >= 0)
    {
      tios.c_lflag &= ~(ECHO | ECHOCTL | ICANON | IEXTEN | ISIG);
      tios.c_iflag &= ~(BRKINT | INLCR | ICRNL | INPCK | ISTRIP | IXON | IXOFF);
      tios.c_cflag &= ~(CSIZE | PARENB | CLOCAL);
      tios.c_cflag |= (CS8 | HUPCL);
#ifndef OCRNL
#define OCRNL 0
#endif
      tios.c_oflag &= ~(OPOST | ONLCR | OCRNL);

      if (tcsetattr (slave_fd, TCSANOW, &tios) >= 0)
        return 0;
    }

  return -1;
}


___HIDDEN int open_pseudo_terminal_slave
   ___P((int master_fd,
         int *slave_fd),
        (master_fd,
         slave_fd)
int master_fd;
int *slave_fd;)
{
#ifndef USE_openpty
#ifndef USE_ptsname

  errno = xxx;/********************/
  return -1;

#endif
#endif

#ifdef USE_openpty

  return 0;

#endif

#ifdef USE_ptsname

  int fd;
  char *name;

  if (grantpt (master_fd) >= 0 &&
      unlockpt (master_fd) >= 0 &&
      (name = ptsname (master_fd)) != NULL &&
      (fd = open_long_path (name, O_RDWR, 0)) >= 0)
    {
      int tmp;

      if (
#ifndef HAVE_isastream
          1
#else
          !isastream (fd)
#ifdef I_PUSH
          || (ioctl (fd, I_PUSH, "ptem") >= 0 &&
              ioctl (fd, I_PUSH, "ldterm") >= 0)
#endif
#endif
         )
        {
          *slave_fd = fd;
          return 0;
        }

      tmp = errno;
      ___close_no_EINTR (fd); /* ignore error */
      errno = tmp;
    }

  return -1;

#endif
}


___HIDDEN ___SCMOBJ open_full_duplex_pipe1
   ___P((___full_duplex_pipe *fdp,
         ___BOOL use_pty,
         ___BOOL avoid_std),
        (fdp,
         use_pty,
         avoid_std)
___full_duplex_pipe *fdp;
___BOOL use_pty;
___BOOL avoid_std;)
{
  ___SCMOBJ e = ___FIX(___NO_ERR);

  fdp->input.reading_fd = -1;
  fdp->input.writing_fd = -1;
  fdp->output.reading_fd = -1;
  fdp->output.writing_fd = -1;

  if (use_pty)
    {
      int master_fd;
      int slave_fd;
      if (open_pseudo_terminal_master (&master_fd, &slave_fd) < 0)
        {
          e = err_code_from_errno ();
        }
      else
        {
          int master_fd_dup;
          if ((master_fd_dup = ___dup_no_EINTR (master_fd)) < 0)
            {
              e = err_code_from_errno ();
              if (master_fd >= 0)
                ___close_no_EINTR (master_fd); /* ignore error */
              if (slave_fd >= 0)
                ___close_no_EINTR (slave_fd); /* ignore error */
            }
          else if (avoid_std)
            {
              int fds[3];
              fds[0] = master_fd;
              fds[1] = master_fd_dup;
              fds[2] = slave_fd;
              if (___move_fds_to_non_std (fds, 3, 1) < 0)
                e = err_code_from_errno ();
              else
                {
                  fdp->input.writing_fd = fds[0];
                  fdp->output.reading_fd = fds[1];
                  fdp->input.reading_fd = fds[2];
                }
            }
        }
    }
  else
    {
      if ((e = ___open_half_duplex_pipe (&fdp->input, avoid_std)) == ___FIX(___NO_ERR))
        {
          if ((e = ___open_half_duplex_pipe (&fdp->output, avoid_std)) != ___FIX(___NO_ERR)) {
            ___close_half_duplex_pipe (&fdp->input, 2);
          }
        }
    }

  return e;
}


___HIDDEN int open_full_duplex_pipe2
   ___P((___full_duplex_pipe *fdp,
         ___BOOL use_pty,
         ___BOOL avoid_std),
        (fdp,
         use_pty,
         avoid_std)
___full_duplex_pipe *fdp;
___BOOL use_pty;
___BOOL avoid_std;)
{
  if (use_pty)
    {
      if (setsid () >= 0 &&
#ifdef TIOCSCTTY
          ioctl (fdp->input.reading_fd, TIOCSCTTY, 0) >= 0 &&
#endif
          open_pseudo_terminal_slave (fdp->input.writing_fd,
                                      &fdp->input.reading_fd) >= 0)
        {
          int save_errno;
          if (setup_terminal_slave (fdp->input.reading_fd) >= 0 &&
              (fdp->output.writing_fd = ___dup_no_EINTR (fdp->input.reading_fd)) >= 0)
            {
              if (avoid_std)
                {
                  if (___move_fds_to_non_std (&fdp->output.writing_fd, 1, 1) == 0)
                    return 0;
                }
            }
          save_errno = errno;
          ___close_no_EINTR (fdp->input.reading_fd); /* ignore error */
          errno = save_errno;
        }
    }
  else
    return 0;

  return -1;
}

#endif


#ifdef USE_CreateProcess

#define ___ESCAPE_PROCESS_ARGS

int arg_encoding
   ___P((___STRING_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT) arg,
         int *len_increase,
         ___BOOL *need_quotes),
        (arg,
         len_increase,
         need_quotes)
___STRING_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT) arg;
int *len_increase;
___BOOL *need_quotes;)
{
  int len = 0;

  while (arg[len] != ___UNICODE_NUL)
    len++;

#ifdef ___ESCAPE_PROCESS_ARGS

  {
    int j = len;
    int increase = 0;
    ___BOOL quotes = FALSE;
    ___BOOL double_backslash = TRUE;

    while (--j >= 0)
      {
        ___CHAR_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT) c = arg[j];
        if (c == ___UNICODE_DOUBLEQUOTE ||
            (double_backslash && c == ___UNICODE_BACKSLASH))
          {
            double_backslash = TRUE;
            increase++; /* space for backslash */
          }
        else
          {
            double_backslash = FALSE;
            if (c == ___UNICODE_SPACE)
              quotes = TRUE;
          }
      }

    if (increase > 0)
      quotes = TRUE;

    if (quotes)
      increase += 2; /* space for quotes */

    *len_increase = increase;
    *need_quotes = quotes;
  }

#else

  *len_increase = 0;
  *need_quotes = FALSE;

#endif

  return len;
}

___STRING_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT) argv_to_ccmd
   ___P((___STRING_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT) *argv),
        (argv)
___STRING_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT) *argv;)
{
  ___STRING_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT) ccmd;
  int ccmd_len = 0;
  int i = 0;
  int len_increase;
  ___BOOL need_quotes;
  ___STRING_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT) arg;

  while ((arg = argv[i]) != NULL)
    {
      ccmd_len += arg_encoding (arg, &len_increase, &need_quotes);
      ccmd_len += len_increase + 1;
      i++;
    }

  ccmd = ___CAST(___STRING_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT),
                 ___ALLOC_MEM(ccmd_len * sizeof (*ccmd)));

  if (ccmd != NULL)
    {
      ccmd[--ccmd_len] = ___UNICODE_NUL;

      while (--i >= 0)
        {
          int j;

          arg = argv[i];

          j = arg_encoding (arg, &len_increase, &need_quotes);

#ifdef ___ESCAPE_PROCESS_ARGS

          {
            ___BOOL double_backslash = TRUE;

            if (need_quotes)
              ccmd[--ccmd_len] = ___UNICODE_DOUBLEQUOTE;

            while (--j >= 0)
              {
                ___CHAR_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT) c = arg[j];
                ccmd[--ccmd_len] = c;
                if (c == ___UNICODE_DOUBLEQUOTE ||
                    (double_backslash && c == ___UNICODE_BACKSLASH))
                  {
                    ccmd[--ccmd_len] = ___UNICODE_BACKSLASH;
                    double_backslash = TRUE;
                  }
                else
                  double_backslash = FALSE;
              }

            if (need_quotes)
              ccmd[--ccmd_len] = ___UNICODE_DOUBLEQUOTE;
          }

#else

          while (--j >= 0)
            {
              ___CHAR_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT) c = arg[j];
              ccmd[--ccmd_len] = c;
            }

#endif

          if (i > 0)
            ccmd[--ccmd_len] = ___UNICODE_SPACE;
        }
    }

  return ccmd;
}

___STRING_TYPE(___ENVIRON_CE_SELECT) env_to_cenv
   ___P((___STRING_TYPE(___ENVIRON_CE_SELECT) *env),
        (env)
___STRING_TYPE(___ENVIRON_CE_SELECT) *env;)
{
  ___STRING_TYPE(___ENVIRON_CE_SELECT) cenv;
  int cenv_len = 0;
  int i = 0;
  ___STRING_TYPE(___ENVIRON_CE_SELECT) varval;

  while ((varval = env[i++]) != NULL)
    {
      int j = 0;
      while (varval[j++] != ___UNICODE_NUL)
        ;
      cenv_len += j;
    }

  cenv_len++;

  cenv = ___CAST(___STRING_TYPE(___ENVIRON_CE_SELECT),
                 ___ALLOC_MEM(cenv_len * sizeof (*cenv)));

  if (cenv != NULL)
    {
      ___STRING_TYPE(___ENVIRON_CE_SELECT) p = cenv;
      i = 0;

      while ((varval = env[i++]) != NULL)
        {
          int j = 0;
          while ((*p++ = varval[j++]) != ___UNICODE_NUL)
            ;
        }

      *p++ = ___UNICODE_NUL;
    }

  return cenv;
}

#endif


___SCMOBJ ___device_stream_setup_from_process
   ___P((___device_stream **dev,
         ___device_group *dgroup,
         ___STRING_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT) *argv,
         ___STRING_TYPE(___ENVIRON_CE_SELECT) *env,
         ___STRING_TYPE(___SET_CURRENT_DIRECTORY_PATH_CE_SELECT) dir,
         int options),
        (dev,
         dgroup,
         argv,
         env,
         dir,
         options)
___device_stream **dev;
___device_group *dgroup;
___STRING_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT) *argv;
___STRING_TYPE(___ENVIRON_CE_SELECT) *env;
___STRING_TYPE(___SET_CURRENT_DIRECTORY_PATH_CE_SELECT) dir;
int options;)
{
#define STDIN_REDIR  1
#define STDOUT_REDIR 2
#define STDERR_REDIR 4
#define PSEUDO_TERM  8
#define SHOW_CONSOLE 16

#ifdef USE_execvp

  ___SCMOBJ e = ___FIX(___NO_ERR);
  int direction;
  ___device_process *d;
  pid_t pid = 0;
  ___half_duplex_pipe hdp_errno;
  ___full_duplex_pipe fdp; /* for I/O redirection */
  int has_redir = options & (STDIN_REDIR | STDOUT_REDIR | STDERR_REDIR);
  int execvp_errno;
  int n;

  /*
   * Block SIGCHLD so that if the process is created the
   * sigchld_signal_handler will find it in the device group.
   */

  ___mask_all_interrupts_state all_interrupts;

  ___mask_all_interrupts_begin (&all_interrupts);

  fdp.input.writing_fd = -1;
  fdp.output.reading_fd = -1;

  if ((e = ___open_half_duplex_pipe (&hdp_errno, 0)) == ___FIX(___NO_ERR))
    {
      if (!has_redir ||
          (e = open_full_duplex_pipe1 (&fdp, options & PSEUDO_TERM, 0)) == ___FIX(___NO_ERR))
        {
          if ((pid = fork ()) < 0)
            {
              e = err_code_from_errno ();
              if (has_redir)
                {
                  ___close_half_duplex_pipe (&fdp.input, 2);
                  ___close_half_duplex_pipe (&fdp.output, 2);
                }
            }
        }

      if (e != ___FIX(___NO_ERR))
        ___close_half_duplex_pipe (&hdp_errno, 2);
    }

  if (e == ___FIX(___NO_ERR))
    {
      if (pid == 0)
        {
          /* child process */

          ___cleanup_all_interrupt_handling ();

          ___thread_affinity_reset (___PSTATE);

          if (has_redir)
            {
              if (open_full_duplex_pipe2 (&fdp, options & PSEUDO_TERM, 0) < 0)
                goto return_errno;
              else
                {
                  int fds[6];
                  int err;

                  fds[0] = fdp.input.reading_fd;
                  fds[1] = fdp.input.writing_fd;
                  fds[2] = fdp.output.reading_fd;
                  fds[3] = fdp.output.writing_fd;
                  fds[4] = hdp_errno.reading_fd;
                  fds[5] = hdp_errno.writing_fd;
                  err = ___move_fds_to_non_std (fds, 6, 0);
                  fdp.input.reading_fd = fds[0];
                  fdp.input.writing_fd = fds[1];
                  fdp.output.reading_fd = fds[2];
                  fdp.output.writing_fd = fds[3];
                  hdp_errno.reading_fd = fds[4];
                  hdp_errno.writing_fd = fds[5];
                  if (err) goto return_errno;
                }

              if (((options & STDIN_REDIR) &&
                   ___dup2_no_EINTR (fdp.input.reading_fd, STDIN_FILENO) < 0) ||
                  ((options & STDOUT_REDIR) &&
                   ___dup2_no_EINTR (fdp.output.writing_fd, STDOUT_FILENO) < 0) ||
                  ((options & (STDERR_REDIR | PSEUDO_TERM)) &&
                   ___dup2_no_EINTR (fdp.output.writing_fd, STDERR_FILENO) < 0))
                goto return_errno;
            }

#ifdef USE_fcntl
#ifdef FD_CLOEXEC

          if (fcntl (hdp_errno.writing_fd, F_SETFD, FD_CLOEXEC) < 0)
            goto return_errno;

#endif
#endif

          ___close_half_duplex_pipe (&fdp.input, 1);
          ___close_half_duplex_pipe (&fdp.output, 0);
          ___close_half_duplex_pipe (&hdp_errno, 0);

          {
            /* Close all file descriptors that aren't used. */

            int fd = hdp_errno.writing_fd;

            if (fd < STDERR_FILENO) fd = STDERR_FILENO;
            if (fd < STDOUT_FILENO) fd = STDOUT_FILENO;
            if (fd < STDIN_FILENO) fd = STDIN_FILENO;

            ___closefrom (fd+1);

            while (fd > 0)
              {
                fd--;
                if (fd != STDIN_FILENO &&
                    fd != STDOUT_FILENO &&
                    fd != STDERR_FILENO &&
                    fd != hdp_errno.writing_fd)
                  ___close_no_EINTR (fd); /* ignore error */
              }

          }

          if (dir == NULL || chdir_long_path (dir) == 0)
            {
#ifdef USE_environ
              if (env != NULL)
                environ = env;
#endif
              execvp (argv[0], argv);
              /* the exec failed, errno will be returned to parent */
            }
          else
            errno = 0; /* special code indicating chdir failed */

        return_errno:

          /* return the errno to the parent process */

          execvp_errno = errno;

          if (write (hdp_errno.writing_fd, &execvp_errno, sizeof (execvp_errno)) < 0)
            execvp_errno = 0; /* dummy op to avoid compiler warning */

          ___close_half_duplex_pipe (&fdp.input, 0);
          ___close_half_duplex_pipe (&fdp.output, 1);
          ___close_half_duplex_pipe (&hdp_errno, 1);

          _exit (1);
        }

      /* parent process */

      if (has_redir)
        {
          ___close_half_duplex_pipe (&fdp.input, 0);
          ___close_half_duplex_pipe (&fdp.output, 1);
        }

      ___close_half_duplex_pipe (&hdp_errno, 1);

      /*
       * The following call to read has been known to fail with EINTR,
       * in particular on OpenBSD 4.5.  This is probably because the
       * child process that is started terminates before the parent
       * process doing the read has time to wakeup.  So the parent
       * process receives a SIGCHLD signal which interrupts the read.
       */

      n = ___read_no_EINTR (hdp_errno.reading_fd,
                            &execvp_errno,
                            sizeof (execvp_errno));

      if (n < 0)
        e = err_code_from_errno ();
      else if (n == sizeof (execvp_errno))
        {
          if (execvp_errno == 0) /* chdir failed? */
            e = ___FIX(1); /* indicate current directory couldn't be set */
          else
            {
              errno = execvp_errno;
              e = err_code_from_errno ();
            }
        }
      else if (n != 0)
        e = ___FIX(___UNKNOWN_ERR);
      else
        {
          direction = ___DIRECTION_RD|___DIRECTION_WR;

          e = ___device_process_setup_from_pid
                (&d,
                 dgroup,
                 pid,
                 fdp.input.writing_fd,
                 fdp.output.reading_fd,
                 direction);

          *dev = ___CAST(___device_stream*,d);

          if (e == ___FIX(___NO_ERR))
            device_transfer_close_responsibility (___CAST(___device*,d));
        }

      if (e != ___FIX(___NO_ERR))
        if (has_redir)
          {
            ___close_half_duplex_pipe (&fdp.input, 1);
            ___close_half_duplex_pipe (&fdp.output, 0);
          }

      ___close_half_duplex_pipe (&hdp_errno, 0);
    }

  ___mask_all_interrupts_end (&all_interrupts);

  return e;

#endif

#ifdef USE_CreateProcess

  ___SCMOBJ e;
  int direction;
  ___device_process *d;

  ___STRING_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT) ccmd;
  ___STRING_TYPE(___ENVIRON_CE_SELECT) cenv = NULL;

  HANDLE hstdin_rd = NULL;
  HANDLE hstdin_wr = NULL;
  HANDLE hstdout_rd = NULL;
  HANDLE hstdout_wr = NULL;

  SECURITY_ATTRIBUTES sa;
  PROCESS_INFORMATION pi;
  STARTUPINFO si;

  sa.nLength = sizeof (SECURITY_ATTRIBUTES);
  sa.bInheritHandle = TRUE;
  sa.lpSecurityDescriptor = NULL;

  if ((ccmd = argv_to_ccmd (argv)) == NULL ||
      (env != NULL && (cenv = env_to_cenv (env)) == NULL))
    e = ___FIX(___HEAP_OVERFLOW_ERR);
  else
    {
      ZeroMemory (&pi, sizeof (pi));

      ZeroMemory (&si, sizeof (si));
      si.cb = sizeof (si);

      si.hStdInput  = GetStdHandle (STD_INPUT_HANDLE);
      si.hStdOutput = GetStdHandle (STD_OUTPUT_HANDLE);
      si.hStdError  = GetStdHandle (STD_ERROR_HANDLE);

      if (options & STDIN_REDIR)
        {
          if (!CreatePipe (&hstdin_rd, &hstdin_wr, &sa, 0))
            e = err_code_from_GetLastError ();
          else
            {
              SetHandleInformation (hstdin_wr, HANDLE_FLAG_INHERIT, 0);
              si.hStdInput = hstdin_rd;
            }
        }

      if (options & (STDOUT_REDIR | STDERR_REDIR))
        {
          if (!CreatePipe (&hstdout_rd, &hstdout_wr, &sa, 0))
            e = err_code_from_GetLastError ();
          else
            {
              SetHandleInformation (hstdout_rd, HANDLE_FLAG_INHERIT, 0);
              if (options & STDOUT_REDIR)
                si.hStdOutput = hstdout_wr;
              if (options & STDERR_REDIR)
                si.hStdError = hstdout_wr;
            }
        }

      si.dwFlags |= STARTF_USESTDHANDLES;

#if 0
      if (hstdin_wr != NULL)
        {
          HANDLE h_wr;
          if (DuplicateHandle (GetCurrentProcess (),
                               hstdin_wr,
                               GetCurrentProcess (),
                               &h_wr,
                               0,
                               FALSE,
                               DUPLICATE_SAME_ACCESS))
            {
              CloseHandle (hstdin_wr);
              hstdin_wr = h_wr;
            }
        }

      if (hstdout_rd != NULL)
        {
          HANDLE h_rd;
          if (DuplicateHandle (GetCurrentProcess (),
                               hstdout_rd,
                               GetCurrentProcess (),
                               &h_rd,
                               0,
                               FALSE,
                               DUPLICATE_SAME_ACCESS))
            {
              CloseHandle (hstdout_rd);
              hstdout_rd = h_rd;
            }
        }
#endif

      if (si.hStdError == INVALID_HANDLE_VALUE)
        e = err_code_from_GetLastError ();
      else
        {
          if (!CreateProcess
                 (NULL, /* module name                              */
                  ccmd, /* command line                             */
                  NULL, /* process handle not inheritable           */
                  NULL, /* thread handle not inheritable            */
                  TRUE, /* set handle inheritance to TRUE           */
                  (___PROCESS_PATH_AND_ARGS_CE_SELECT(0,0,CREATE_UNICODE_ENVIRONMENT,0,0,0) |
                   ((options & SHOW_CONSOLE) ? 0 : CREATE_NO_WINDOW)), /* creation flags */
                  cenv, /* child's environment                      */
                  dir,  /* child's starting directory               */
                  &si,  /* pointer to STARTUPINFO structure         */
                  &pi)) /* pointer to PROCESS_INFORMATION structure */
            {
              if (GetLastError () == ERROR_DIRECTORY)
                e = ___FIX(1); /* indicate setting starting directory failed */
              else
                e = err_code_from_GetLastError ();
            }
          else
            {
              direction = ___DIRECTION_RD|___DIRECTION_WR;

              e = ___device_process_setup_from_process
                    (&d,
                     dgroup,
                     pi,
                     hstdin_wr,
                     hstdout_rd,
                     direction);

              *dev = ___CAST(___device_stream*,d);

              if (e == ___FIX(___NO_ERR))
                device_transfer_close_responsibility (___CAST(___device*,d));
            }
        }
    }

  if (hstdout_rd != NULL)
    CloseHandle (hstdout_wr); /* ignore error */

  if (hstdin_rd != NULL)
    CloseHandle (hstdin_rd); /* ignore error */

  if (e != ___FIX(___NO_ERR))
    {
      if (hstdout_rd != NULL)
        CloseHandle (hstdout_rd); /* ignore error */

      if (hstdin_rd != NULL)
        CloseHandle (hstdin_wr); /* ignore error */
    }

  if (cenv != NULL)
    ___FREE_MEM(cenv);

  if (ccmd != NULL)
    ___FREE_MEM(ccmd);

  return e;

#endif
}

#endif



/*---------------------------------------------------------------------------*/

#ifndef USE_POSIX
#ifndef USE_WIN32

___SCMOBJ ___device_stream_setup_from_stream
   ___P((___device_stream **dev,
         ___device_group *dgroup,
         ___FILE *stream,
         int kind,
         int direction,
         int io_settings),
        (dev,
         dgroup,
         ___FILE *stream,
         kind,
         direction,
         io_settings)
___device_stream **dev;
___device_group *dgroup;
___FILE *stream;
int kind;
int direction;
int io_settings;)
{
  ___SCMOBJ e;
  ___device_file *d;

  if ((e = ___device_file_setup_from_stream
             (&d,
              dgroup,
              stream,
              direction,
              io_settings))
      == ___FIX(___NO_ERR))
    *dev = ___CAST(___device_stream*,d);

  return e;
}


___HIDDEN void device_translate_flags
   ___P((int flags,
         char **mode,
         int *direction),
        (flags,
         mode,
         direction)
int flags;
char **mode;
int *direction;)
{
  switch ((flags >> 4) & 3)
    {
    default:
    case 1:
      *mode = "rb";
      *direction = ___DIRECTION_RD;
      break;
    case 2:
      *mode = "wb";
      *direction = ___DIRECTION_WR;
      break;
    case 3:
      *mode = "w+b";
      *direction = ___DIRECTION_RD|___DIRECTION_WR;
      break;
    }
}

#endif
#endif

#ifdef USE_POSIX

___HIDDEN int ___device_stream_kind_from_fd
   ___P((int fd),
        (fd)
int fd;)
{
  /*
   * Determine what kind of device is attached to the file descriptor
   * (tty, socket, pipe, or regular file).
   */

  if (isatty (fd))
    return ___TTY_DEVICE_KIND;

#ifdef USE_stat

  {
    ___struct_stat s;

    if (___fstat (fd, &s) < 0)
      return ___NONE_KIND;

    if (S_ISREG(s.st_mode) ||
        S_ISCHR(s.st_mode) ||
        S_ISBLK(s.st_mode))
      return ___FILE_DEVICE_KIND;

    if (S_ISFIFO(s.st_mode))
      return ___PIPE_DEVICE_KIND;

#ifdef USE_NETWORKING
    if (S_ISSOCK(s.st_mode))
      return ___TCP_CLIENT_DEVICE_KIND;
#endif
  }

  return ___NONE_KIND;

#else

  return ___FILE_DEVICE_KIND;

#endif
}


___HIDDEN int ___device_stream_direction_from_fd
   ___P((int fd),
        (fd)
int fd;)
{
  int direction = ___DIRECTION_RD|___DIRECTION_WR;
  char buf[1];

  /*
   * A "read" and "write" of 0 bytes is attempted to tell which
   * directions the file descriptor supports.
   */

  if (read (fd, buf, 0) < 0)
    direction &= ~___DIRECTION_RD;

  if (write (fd, buf, 0) < 0)
    direction &= ~___DIRECTION_WR;

  /*
   * It is likely that on some systems a zero length "read" and
   * "write" will return an error, regardless of the possible
   * operations.  In this case assume that both operations are
   * possible.
   */

  if (direction == 0)
    direction = ___DIRECTION_RD|___DIRECTION_WR;

  return direction;
}


___SCMOBJ ___device_stream_setup_from_fd
   ___P((___device_stream **dev,
         ___device_group *dgroup,
         int fd,
         int kind,
         int direction,
         int io_settings),
        (dev,
         dgroup,
         fd,
         kind,
         direction,
         io_settings)
___device_stream **dev;
___device_group *dgroup;
int fd;
int kind;
int direction;
int io_settings;)
{
  ___SCMOBJ e = ___FIX(___UNKNOWN_ERR);

  if (kind == ___NONE_KIND)
    kind = ___device_stream_kind_from_fd (fd);

  if (direction == 0)
    direction = ___device_stream_direction_from_fd (fd);

#ifdef ___DEBUG_LOG
  ___printf ("fd=%d kind=%d direction=%d\n", fd, kind, direction);
#endif

  if (kind == ___TTY_DEVICE_KIND)
    {
      /*
       * No need to setup the file descriptor to perform nonblocking
       * I/O because that is done by os_tty.c in a way that restores
       * the blocking mode to its original mode when the process
       * exits.  Restoring the original mode avoids some issues when
       * running under a shell in emacs (which gives a "Process
       * shell finished" error when the program terminates).
       */

      ___device_tty *d;

      if ((e = ___device_tty_setup_from_fd
                 (&d,
                  dgroup,
                  fd,
                  direction))
          == ___FIX(___NO_ERR))
        *dev = ___CAST(___device_stream*,d);
    }
  else
    {
      switch (kind)
        {

#ifdef USE_NETWORKING

        case ___TCP_CLIENT_DEVICE_KIND:
          {
            ___device_tcp_client *d;
            struct sockaddr addr;

            if ((e = ___device_tcp_client_setup_from_socket
                       (&d,
                        dgroup,
                        fd,
                        &addr,
                        0,
                        0,
                        direction,
                        io_settings))
                == ___FIX(___NO_ERR))
              *dev = ___CAST(___device_stream*,d);

            break;
          }

#endif

        case ___FILE_DEVICE_KIND:
          {
            ___device_file *d;

#ifdef USE_NONBLOCKING_FILE_IO

            /*
             * Setup file descriptor to perform nonblocking I/O.
             */

            if (___set_fd_blocking_mode (fd, 0) != 0) /* set nonblocking mode */
              return err_code_from_errno ();

#endif

            if ((e = ___device_file_setup_from_fd
                       (&d,
                        dgroup,
                        fd,
                        direction,
                        io_settings))
                == ___FIX(___NO_ERR))
              *dev = ___CAST(___device_stream*,d);

            break;
          }

        case ___PIPE_DEVICE_KIND:
          {
            ___device_pipe *d;

#ifdef USE_NONBLOCKING_FILE_IO

            /*
             * Setup file descriptor to perform nonblocking I/O.
             */

            if (___set_fd_blocking_mode (fd, 0) != 0) /* set nonblocking mode */
              return err_code_from_errno ();

#endif

            if ((e = ___device_pipe_setup_from_fd
                       (&d,
                        dgroup,
                        fd,
                        fd,
                        direction,
                        io_settings))
                == ___FIX(___NO_ERR))
              *dev = ___CAST(___device_stream*,d);

            break;
          }

        default:
          {
            e = ___FIX(___UNKNOWN_ERR);
            break;
          }
        }
    }

  return e;
}


___HIDDEN void device_translate_flags
   ___P((int flags,
         int *fl,
         int *direction),
        (flags,
         fl,
         direction)
int flags;
int *fl;
int *direction;)
{
  int f;

  switch ((flags >> 4) & 3)
    {
    default:
    case 1:
      f = O_RDONLY;
      *direction = ___DIRECTION_RD;
      break;
    case 2:
      f = O_WRONLY;
      *direction = ___DIRECTION_WR;
      break;
    case 3:
      f = O_RDWR;
      *direction = ___DIRECTION_RD|___DIRECTION_WR;
      break;
    }

  if (flags & (1 << 3))
    f |= O_APPEND;

  switch ((flags >> 1) & 3)
    {
    default:
    case 0: break;
    case 1: f |= O_CREAT; break;
    case 2: f |= O_CREAT|O_EXCL; break;
    }

  if (flags & 1)
    f |= O_TRUNC;

  /*
   * The O_NONBLOCK flag is not needed here because the file
   * descriptor will be set to nonblocking mode later on.  But we do
   * it anyway so there is no moment in time when it is in blocking
   * mode.
   */

  f |= O_NONBLOCK;

  *fl = f;
}

#endif


#ifdef USE_WIN32

___HIDDEN int ___device_stream_kind_from_handle
   ___P((HANDLE h),
        (h)
HANDLE h;)
{
  DWORD n;
  CONSOLE_CURSOR_INFO cinfo;
  DCB dcb;
  BY_HANDLE_FILE_INFORMATION finfo;

#ifdef ___DEBUG_LOG
  ___printf ("GetFileType -> %d\n", ___CAST(int,GetFileType (h)));
#endif

  if (GetNumberOfConsoleInputEvents (h, &n) ||
      GetConsoleCursorInfo (h, &cinfo))
    return ___TTY_DEVICE_KIND;

  if (GetCommState (h, &dcb))
    return ___SERIAL_DEVICE_KIND;

  if (GetFileType (h) == FILE_TYPE_PIPE)
    return ___PIPE_DEVICE_KIND;

  if (GetFileType (h) == FILE_TYPE_CHAR ||
      GetFileType (h) == FILE_TYPE_DISK ||
      GetFileInformationByHandle (h, &finfo))
    return ___FILE_DEVICE_KIND;

  return ___NONE_KIND;
}


___HIDDEN int ___device_stream_direction_from_handle
   ___P((HANDLE h),
        (h)
HANDLE h;)
{
  DWORD n;
  int direction = ___DIRECTION_RD|___DIRECTION_WR;

  /*
   * A "ReadFile" and "WriteFile" of 0 bytes is attempted to tell which
   * directions the file handle supports.
   */

  if (!ReadFile (h, NULL, 0, &n, NULL))
    direction &= ~___DIRECTION_RD;

  if (!WriteFile (h, NULL, 0, &n, NULL))
    direction &= ~___DIRECTION_WR;

  /*
   * It is likely that on some systems a zero length "ReadFile" and
   * "WriteFile" will return an error, regardless of the possible
   * operations.  In this case assume that both operations are
   * possible.
   */

  if (direction == 0)
    direction = ___DIRECTION_RD|___DIRECTION_WR;

  return direction;
}


___SCMOBJ ___device_stream_setup_from_handle
   ___P((___device_stream **dev,
         ___device_group *dgroup,
         HANDLE h,
         int flags,
         int kind,
         int direction,
         int io_settings),
        (dev,
         dgroup,
         h,
         flags,
         kind,
         direction,
         io_settings)
___device_stream **dev;
___device_group *dgroup;
HANDLE h;
int flags;
int kind;
int direction;
int io_settings)
{
  ___SCMOBJ e = ___FIX(___UNKNOWN_ERR);

  if (kind == ___NONE_KIND)
    kind = ___device_stream_kind_from_handle (h);

  if (direction == 0)
    direction = ___device_stream_direction_from_handle (h);

#ifdef ___DEBUG_LOG
  ___printf ("kind=%d direction=%d\n", kind, direction);
#endif

  switch (kind)
    {
    case ___TTY_DEVICE_KIND:
      {
        ___device_tty *d;
        if ((e = ___device_tty_setup_from_console
                   (&d,
                    dgroup,
                    direction))
            == ___FIX(___NO_ERR))
          {
            d->stage = TTY_STAGE_OPENED_FRESH;
            *dev = ___CAST(___device_stream*,d);
          }
        break;
      }

    case ___SERIAL_DEVICE_KIND:
      {
        ___device_serial *d;
        if ((e = ___device_serial_setup_from_handle
                   (&d,
                    dgroup,
                    h,
                    direction,
                    io_settings))
            == ___FIX(___NO_ERR))
          *dev = ___CAST(___device_stream*,d);
        break;
      }

    case ___FILE_DEVICE_KIND:
      {
        ___device_file *d;
        if ((e = ___device_file_setup_from_handle
                   (&d,
                    dgroup,
                    h,
                    flags,
                    direction,
                    io_settings,
                    0))
            == ___FIX(___NO_ERR))
          *dev = ___CAST(___device_stream*,d);
        break;
      }

    case ___PIPE_DEVICE_KIND:
      {
        ___device_pipe *d;
        if ((e = ___device_pipe_setup_from_handle
                   (&d,
                    dgroup,
                    h,
                    h,
                    direction,
                    io_settings,
                    0))
            == ___FIX(___NO_ERR))
          *dev = ___CAST(___device_stream*,d);
        break;
      }

    default:
      {
        e = ___FIX(___UNKNOWN_ERR);
        break;
      }
    }

  if (e == ___FIX(___NO_ERR))
    device_transfer_close_responsibility (___CAST(___device*,*dev));

  return e;
}


___HIDDEN void device_translate_flags
   ___P((int flags,
         DWORD *access_mode,
         DWORD *share_mode,
         DWORD *creation_mode,
         DWORD *attributes,
         int *direction),
        (flags,
         access_mode,
         share_mode,
         creation_mode,
         attributes,
         direction)
int flags;
DWORD *access_mode;
DWORD *share_mode;
DWORD *creation_mode;
DWORD *attributes;
int *direction;)
{
  DWORD am;
  DWORD cm;

  switch ((flags >> 4) & 3)
    {
    default:
    case 1:
      am = GENERIC_READ;
      *direction = ___DIRECTION_RD;
      break;
    case 2:
      am = GENERIC_WRITE;
      *direction = ___DIRECTION_WR;
      break;
    case 3:
      am = GENERIC_READ|GENERIC_WRITE;
      *direction = ___DIRECTION_RD|___DIRECTION_WR;
      break;
    }

  switch ((flags >> 1) & 3)
    {
    default:
    case 0:
      if (flags & 1)
        cm = TRUNCATE_EXISTING;
      else
        cm = OPEN_EXISTING;
      break;

    case 1:
      if (flags & 1)
        cm = CREATE_ALWAYS;
      else
        cm = OPEN_ALWAYS;
      break;

    case 2:
      cm = CREATE_NEW;
      break;
    }

  *access_mode = am;
  *share_mode = FILE_SHARE_READ|FILE_SHARE_WRITE|FILE_SHARE_DELETE;
  *creation_mode = cm;
  *attributes = FILE_ATTRIBUTE_NORMAL;
}

#endif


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
   * Keep the SIGCHLD handler strictly async-signal-safe: only record the
   * notification (and interrupt select/poll with EINTR).  Reaping is performed
   * per-PID in ___device_process_status_poll under process_reap_mutex.
   */

  ___WORD_STORE_RELEASE (&sigchld_pending, 1);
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


#ifdef USE_execvp

static void close_process_child_descriptors (int errno_fd)
{
  int fd = errno_fd;
  if (fd < STDERR_FILENO) fd = STDERR_FILENO;
  if (fd < STDOUT_FILENO) fd = STDOUT_FILENO;
  if (fd < STDIN_FILENO) fd = STDIN_FILENO;
  ___closefrom (fd+1);
  while (fd > 0)
    {
      fd--;
      if (fd != STDIN_FILENO && fd != STDOUT_FILENO &&
          fd != STDERR_FILENO && fd != errno_fd)
        ___close_no_EINTR (fd); /* ignore error */
    }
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
#if defined(__APPLE__) && defined(__MACH__) && defined(POSIX_SPAWN_CLOEXEC_DEFAULT)
  /*
   * On Darwin, calling fork() from a multithreaded SMP process triggers
   * libSystem_atfork_child -> _notify_fork_child -> _os_once_gate_corruption_abort
   * (SIGKILL) whenever another processor is initializing a libSystem os_once_t
   * (e.g. concurrent TCP/DNS/notify calls).  Spawn non-PTY children directly via
   * posix_spawn/posix_spawnp with POSIX_SPAWN_CLOEXEC_DEFAULT | SETSIGHANDLERS,
   * bypassing fork() completely.
   */
  if (!(options & PSEUDO_TERM) &&
      (dir == NULL || strlen (dir) < PATH_MAX))
    {
      if (dir != NULL)
        {
          struct stat dir_st;
          if (stat (dir, &dir_st) != 0 || !S_ISDIR (dir_st.st_mode))
            return ___FIX(1); /* indicate current directory couldn't be set */
        }

      ___mask_all_interrupts_state all_interrupts;
      ___mask_all_interrupts_begin (&all_interrupts);

      fdp.input.reading_fd = -1;
      fdp.input.writing_fd = -1;
      fdp.output.reading_fd = -1;
      fdp.output.writing_fd = -1;

      if (!has_redir ||
          (e = open_full_duplex_pipe1 (&fdp, 0, 1)) == ___FIX(___NO_ERR))
        {
          posix_spawnattr_t direct_attr;
          posix_spawn_file_actions_t direct_actions;
          int attr_init = 0;
          int actions_init = 0;
          int status = 0;

          if ((status = posix_spawnattr_init (&direct_attr)) == 0)
            attr_init = 1;
          if (status == 0 && (status = posix_spawn_file_actions_init (&direct_actions)) == 0)
            actions_init = 1;

          if (status == 0)
            {
              sigset_t sigmask;
              sigset_t sigdef;
              sigemptyset (&sigmask);
              sigemptyset (&sigdef);
              sigaddset (&sigdef, SIGINT);
              sigaddset (&sigdef, SIGTERM);
              sigaddset (&sigdef, SIGPIPE);
              sigaddset (&sigdef, SIGCHLD);
#ifdef SIGWINCH
              sigaddset (&sigdef, SIGWINCH);
#endif
#ifdef SIGCONT
              sigaddset (&sigdef, SIGCONT);
#endif
#ifdef SIGTTOU
              sigaddset (&sigdef, SIGTTOU);
#endif
#ifdef SIGTTIN
              sigaddset (&sigdef, SIGTTIN);
#endif
#ifdef SIGALRM
              sigaddset (&sigdef, SIGALRM);
#endif
#ifdef SIGVTALRM
              sigaddset (&sigdef, SIGVTALRM);
#endif
#ifdef SIGPROF
              sigaddset (&sigdef, SIGPROF);
#endif
              status = posix_spawnattr_setflags
                (&direct_attr,
                 POSIX_SPAWN_CLOEXEC_DEFAULT |
                 POSIX_SPAWN_SETSIGMASK |
                 POSIX_SPAWN_SETSIGDEF);
              if (status == 0)
                status = posix_spawnattr_setsigmask (&direct_attr, &sigmask);
              if (status == 0)
                status = posix_spawnattr_setsigdefault (&direct_attr, &sigdef);
            }

          if (status == 0)
            {
              if (options & STDIN_REDIR)
                status = posix_spawn_file_actions_adddup2
                  (&direct_actions, fdp.input.reading_fd, STDIN_FILENO);
              else
                {
                  int fl = fcntl (STDIN_FILENO, F_GETFD);
                  if (fl >= 0 && !(fl & FD_CLOEXEC))
                    status = posix_spawn_file_actions_adddup2
                      (&direct_actions, STDIN_FILENO, STDIN_FILENO);
                }
            }

          if (status == 0)
            {
              if (options & STDOUT_REDIR)
                status = posix_spawn_file_actions_adddup2
                  (&direct_actions, fdp.output.writing_fd, STDOUT_FILENO);
              else
                {
                  int fl = fcntl (STDOUT_FILENO, F_GETFD);
                  if (fl >= 0 && !(fl & FD_CLOEXEC))
                    status = posix_spawn_file_actions_adddup2
                      (&direct_actions, STDOUT_FILENO, STDOUT_FILENO);
                }
            }

          if (status == 0)
            {
              if (options & STDERR_REDIR)
                status = posix_spawn_file_actions_adddup2
                  (&direct_actions, fdp.output.writing_fd, STDERR_FILENO);
              else
                {
                  int fl = fcntl (STDERR_FILENO, F_GETFD);
                  if (fl >= 0 && !(fl & FD_CLOEXEC))
                    status = posix_spawn_file_actions_adddup2
                      (&direct_actions, STDERR_FILENO, STDERR_FILENO);
                }
            }

          if (status == 0 && dir != NULL)
            {
#if defined(__MAC_OS_X_VERSION_MIN_REQUIRED) && __MAC_OS_X_VERSION_MIN_REQUIRED >= 260000
              status = posix_spawn_file_actions_addchdir (&direct_actions, dir);
#else
              status = posix_spawn_file_actions_addchdir_np (&direct_actions, dir);
#endif
            }

          if (status == 0)
            {
              char **spawn_env = env;
#ifdef USE_environ
              if (spawn_env == NULL)
                spawn_env = environ;
#endif
              if (strchr (argv[0], '/') != NULL)
                status = posix_spawn (&pid, argv[0], &direct_actions,
                                      &direct_attr, argv, spawn_env);
              else if (env == NULL)
                status = posix_spawnp (&pid, argv[0], &direct_actions,
                                       &direct_attr, argv, spawn_env);
              else
                {
                  /*
                   * posix_spawnp() searches the parent process's PATH, not
                   * spawn_env's PATH.  When a custom child environment is
                   * supplied for a bare executable name, resolve along the
                   * child's PATH= (or default "/usr/bin:/bin") matching POSIX
                   * execvp semantics while staying 100% fork()-free.
                   */
                  const char *child_path = NULL;
                  char **ep;
                  size_t prog_len = strlen (argv[0]);
                  size_t dir_len = (dir != NULL) ? strlen (dir) : 0;
                  int saved_eacces = 0;

                  for (ep = spawn_env; ep != NULL && *ep != NULL; ep++)
                    {
                      if (strncmp (*ep, "PATH=", 5) == 0)
                        {
                          child_path = *ep + 5;
                          break;
                        }
                    }
                  if (child_path == NULL)
                    child_path = "/usr/bin:/bin";

                  status = ENOENT;
                  if (prog_len > 0)
                    {
                      const char *p = child_path;
                      for (;;)
                        {
                          const char *colon = strchr (p, ':');
                          size_t seg_len = (colon != NULL) ? (size_t)(colon - p) : strlen (p);
                          char cand[PATH_MAX];
                          size_t pos = 0;
                          int too_long = 0;

                          if (seg_len == 0)
                            {
                              if (dir != NULL && dir_len > 0)
                                {
                                  if (dir_len >= sizeof (cand))
                                    too_long = 1;
                                  else
                                    {
                                      memcpy (cand, dir, dir_len);
                                      pos = dir_len;
                                    }
                                }
                              else
                                {
                                  cand[0] = '.';
                                  pos = 1;
                                }
                            }
                          else if (p[0] != '/' && dir != NULL && dir_len > 0)
                            {
                              if (dir_len + 1 + seg_len >= sizeof (cand))
                                too_long = 1;
                              else
                                {
                                  memcpy (cand, dir, dir_len);
                                  pos = dir_len;
                                  if (cand[pos - 1] != '/')
                                    cand[pos++] = '/';
                                  memcpy (cand + pos, p, seg_len);
                                  pos += seg_len;
                                }
                            }
                          else
                            {
                              if (seg_len >= sizeof (cand))
                                too_long = 1;
                              else
                                {
                                  memcpy (cand, p, seg_len);
                                  pos = seg_len;
                                }
                            }

                          if (!too_long)
                            {
                              if (pos > 0 && cand[pos - 1] != '/')
                                {
                                  if (pos + 1 >= sizeof (cand))
                                    too_long = 1;
                                  else
                                    cand[pos++] = '/';
                                }
                              if (!too_long && pos + prog_len + 1 <= sizeof (cand))
                                {
                                  memcpy (cand + pos, argv[0], prog_len + 1);
                                  status = posix_spawn (&pid, cand, &direct_actions,
                                                        &direct_attr, argv, spawn_env);
                                  if (status == 0)
                                    break;
                                  if (status == EACCES)
                                    saved_eacces = EACCES;
                                  else if (status != ENOENT && status != ENOTDIR && status != EISDIR)
                                    break;
                                }
                              else
                                {
                                  status = ENAMETOOLONG;
                                }
                            }
                          else
                            {
                              status = ENAMETOOLONG;
                            }

                          if (colon == NULL)
                            {
                              if (saved_eacces != 0)
                                status = saved_eacces;
                              break;
                            }
                          p = colon + 1;
                        }
                    }
                }
            }

          if (actions_init)
            posix_spawn_file_actions_destroy (&direct_actions);
          if (attr_init)
            posix_spawnattr_destroy (&direct_attr);

          if (status != 0)
            {
              if (has_redir)
                {
                  ___close_half_duplex_pipe (&fdp.input, 2);
                  ___close_half_duplex_pipe (&fdp.output, 2);
                }
              errno = status;
              e = err_code_from_errno ();
            }
          else
            {
              if (has_redir)
                {
                  ___close_half_duplex_pipe (&fdp.input, 0);
                  ___close_half_duplex_pipe (&fdp.output, 1);
                }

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
              else
                {
                  if (has_redir)
                    {
                      ___close_half_duplex_pipe (&fdp.input, 1);
                      ___close_half_duplex_pipe (&fdp.output, 0);
                    }
                  if (pid > 0)
                    {
                      int fail_status;
                      ___waitpid_no_EINTR (pid, &fail_status, 0);
                    }
                }
            }
        }

      ___mask_all_interrupts_end (&all_interrupts);

      return e;
    }
#endif

#if defined(POSIX_SPAWN_SETEXEC) && defined(POSIX_SPAWN_CLOEXEC_DEFAULT)
  posix_spawnattr_t spawn_attributes;
  posix_spawn_file_actions_t spawn_actions;
  int spawn_ready = 0;

  /* Prepare before fork: the child must not allocate a file-action list.
   * SETEXEC preserves the existing forked PID, interrupt cleanup, affinity,
   * error pipe and parent publication protocol.  Explicit paths with the
   * existing child cwd/environment handling remain unchanged. */
  if (!(options & PSEUDO_TERM) && strchr (argv[0], '/') != NULL &&
      posix_spawnattr_init (&spawn_attributes) == 0)
    {
      if (posix_spawn_file_actions_init (&spawn_actions) == 0)
        {
          int status = posix_spawnattr_setflags
            (&spawn_attributes,
             POSIX_SPAWN_SETEXEC | POSIX_SPAWN_CLOEXEC_DEFAULT);
          int fd;
          for (fd=STDIN_FILENO; status==0 && fd<=STDERR_FILENO; fd++)
            status = posix_spawn_file_actions_adddup2 (&spawn_actions, fd, fd);
          spawn_ready = status == 0;
          if (!spawn_ready)
            posix_spawn_file_actions_destroy (&spawn_actions);
        }
      if (!spawn_ready)
        posix_spawnattr_destroy (&spawn_attributes);
    }
#endif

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
          if (process_fork_mutex_ready)
            ___MUTEX_LOCK (process_fork_mutex);
          pid = fork ();
          if (pid != 0 && process_fork_mutex_ready)
            ___MUTEX_UNLOCK (process_fork_mutex);
          if (pid < 0)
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
          int defer_close = 0;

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

#if defined(POSIX_SPAWN_SETEXEC) && defined(POSIX_SPAWN_CLOEXEC_DEFAULT)
          if (spawn_ready)
            {
              int fd;
              /* This is the single-threaded child, after fd relocation and
               * redirection. Closed or close-on-exec standard descriptors use
               * the original path, preserving their exact semantics. */
              for (fd=STDIN_FILENO; fd<=STDERR_FILENO; fd++)
                {
                  int flags = fcntl (fd, F_GETFD);
                  if (flags < 0 || (flags & FD_CLOEXEC)) break;
                }
              defer_close = fd > STDERR_FILENO;
            }
#endif

          if (!defer_close)
            close_process_child_descriptors (hdp_errno.writing_fd);

          if (dir == NULL || chdir_long_path (dir) == 0)
            {
#ifdef USE_environ
              if (env != NULL)
                environ = env;
#endif
#if defined(POSIX_SPAWN_SETEXEC) && defined(POSIX_SPAWN_CLOEXEC_DEFAULT)
              if (defer_close)
                {
                  /* Successful SETEXEC never returns and keeps this PID.
                   * Failed self-dup actions/exec retain the original error path. */
                  posix_spawn (NULL, argv[0], &spawn_actions,
                               &spawn_attributes, argv, environ);
                  close_process_child_descriptors (hdp_errno.writing_fd);
                }
#endif
              execvp (argv[0], argv);
              /* the exec failed, errno will be returned to parent */
            }
          else
            {
              if (defer_close)
                close_process_child_descriptors (hdp_errno.writing_fd);
              errno = 0; /* special code indicating chdir failed */
            }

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
        {
          if (has_redir)
            {
              ___close_half_duplex_pipe (&fdp.input, 1);
              ___close_half_duplex_pipe (&fdp.output, 0);
            }
          if (pid > 0)
            {
              int fail_status;
              ___waitpid_no_EINTR (pid, &fail_status, 0);
            }
        }

      ___close_half_duplex_pipe (&hdp_errno, 0);
    }

  ___mask_all_interrupts_end (&all_interrupts);

#if defined(POSIX_SPAWN_SETEXEC) && defined(POSIX_SPAWN_CLOEXEC_DEFAULT)
  if (spawn_ready)
    {
      posix_spawn_file_actions_destroy (&spawn_actions);
      posix_spawnattr_destroy (&spawn_attributes);
    }
#endif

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
  ___BOOL got;
  int st;

  if ((e = ___device_process_status_poll (d)) != ___FIX(___NO_ERR))
    return e;

#ifdef USE_POSIX
  if (process_reap_mutex_ready)
    ___MUTEX_LOCK (process_reap_mutex);
  got = d->got_status;
  st = d->status;
  if (process_reap_mutex_ready)
    ___MUTEX_UNLOCK (process_reap_mutex);
#else
  got = d->got_status;
  st = d->status;
#endif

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



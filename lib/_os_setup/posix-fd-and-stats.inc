/*---------------------------------------------------------------------------*/

/* Miscellaneous POSIX utility functions. */

#ifdef USE_POSIX


/*
 * Some system calls can be interrupted by a signal and fail with
 * errno == EINTR.  The following functions are wrappers for system
 * calls which may be interrupted.  They simply ignore the EINTR and
 * retry the operation.
 *
 * TODO: add wrappers for all the system calls which can fail
 * with EINTR.
 */

pid_t ___waitpid_no_EINTR
   ___P((pid_t pid,
         int *stat_loc,
         int options),
        (pid,
         stat_loc,
         options)
pid_t pid;
int *stat_loc;
int options;)
{
  pid_t result;

  for (;;)
    {
      result = waitpid (pid, stat_loc, options);
      if (result >= 0 || errno != EINTR)
        break;
    }

#ifdef ___DEBUG_LOG
  ___printf ("___waitpid_no_EINTR(%d, %p, %d) => %d\n", pid, stat_loc, options, result);
#endif

  return result;
}


___SSIZE_T ___read_no_EINTR
   ___P((int fd,
         void *buf,
         ___SIZE_T len),
        (fd,
         buf,
         len)
int fd;
void *buf;
___SIZE_T len;)
{
  char *p = ___CAST(char*,buf);
  ___SSIZE_T result = 0;
  int n;

  while (result < len)
    {
      n = read (fd, p+result, len-result);
      if (n > 0)
        result += n;
      else if (n == 0)
        break;
      else if (errno != EINTR)
        {
          result = n; /* this forgets that some bytes were transferred */
          break;
        }
    }

#ifdef ___DEBUG_LOG
  ___printf ("___read_no_EINTR(%d, %p, %d) => %d\n", fd, buf, len, result);
#endif

  return result;
}


#ifdef USE_open

int ___open_no_EINTR
   ___P((char *path,
         int flags,
         mode_t mode),
        (path,
         flags,
         mode)
char *path;
int flags;
mode_t mode;)
{
  int result;

  for (;;)
    {
      result = open (path, flags, mode);
      if (result >= 0 || errno != EINTR)
        break;
    }

#ifdef ___DEBUG_LOG
  ___printf ("___open_no_EINTR(\"%s\", %d, %d) => %d\n", path, flags, mode, result);
#endif

  return result;
}

#endif


#ifdef USE_openat

int ___openat_no_EINTR
   ___P((int fd,
         char *path,
         int flags,
         mode_t mode),
        (fd,
         path,
         flags,
         mode)
int fd;
char *path;
int flags;
mode_t mode;)
{
  int result;

  for (;;)
    {
      result = openat (fd, path, flags, mode);
      if (result >= 0 || errno != EINTR)
        break;
    }

#ifdef ___DEBUG_LOG
  ___printf ("___openat_no_EINTR(%d, \"%s\", %d, %d) => %d\n", fd, path, flags, mode, result);
#endif

  return result;
}

#endif


int ___close_no_EINTR
   ___P((int fd),
        (fd)
int fd;)
{
  int result;

  for (;;)
    {
      result = close (fd);
      if (result >= 0 || errno != EINTR)
        break;
    }

#ifdef ___DEBUG_LOG
  ___printf ("___close_no_EINTR(%d) => %d\n", fd, result);
#endif

  return result;
}


int ___closefrom
   ___P((int start_fd),
        (start_fd)
int start_fd;)
{
#ifdef ___DEBUG_LOG
  ___printf ("___closefrom(%d)\n", start_fd);
#endif

#if defined(USE_closefrom)

  closefrom (start_fd);
  return 0;

#elif defined(USE_SYS_close_range)

  return syscall (SYS_close_range, start_fd, ~0U, 0);

#elif defined(USE_fcntl) && defined(F_CLOSEM)

  return fcntl (start_fd, F_CLOSEM, start_fd);

#else

  int max_fds;
  int fd;

#if defined(USE_sysconf)

  max_fds = sysconf (_SC_OPEN_MAX);

#elif defined(USE_getrlimit) && defined(RLIMIT_NOFILE)

  {
    struct rlimit rl;
    getrlimit (RLIMIT_NOFILE, &rl);
    max_fds = rl.rlim_cur;
  }

#elif defined(OPEN_MAX)

  max_fds = OPEN_MAX;

#else

  max_fds = 1024;

#endif

  for (fd=start_fd; fd<max_fds; fd++)
    {
      ___close_no_EINTR (fd);
    }

  return 0;

#endif
}


int ___dup_no_EINTR
   ___P((int fd),
        (fd)
int fd;)
{
  int result;

  for (;;)
    {
      result = dup (fd);
      if (result >= 0 || errno != EINTR)
        break;
    }

#ifdef ___DEBUG_LOG
  ___printf ("___dup_no_EINTR(%d) => %d\n", fd, result);
#endif

  return result;
}


int ___dup2_no_EINTR
   ___P((int fd,
         int fd2),
        (fd,
         fd2)
int fd;
int fd2;)
{
  int result;

  for (;;)
    {
      result = dup2 (fd, fd2);
      if (result >= 0 || errno != EINTR)
        break;
    }

#ifdef ___DEBUG_LOG
  ___printf ("___dup2_no_EINTR(%d, %d) => %d\n", fd, fd2, result);
#endif

  return result;
}


int ___move_fds_to_non_std
   ___P((int *fds,
         int nb_fds,
         ___BOOL close_on_error),
        (fds,
         nb_fds,
         close_on_error)
int *fds;
int nb_fds;
___BOOL close_on_error;)
{
  int fds_to_close[3];
  int to_close = 0;
  int save_errno = 0;
  int i;

  for (i=0; i<nb_fds; i++)
    {
      int initial_fd = fds[i];
      int fd = initial_fd;

      while (fd == STDIN_FILENO || fd == STDOUT_FILENO || fd == STDERR_FILENO)
        {
          int save_fd = fd;
          if (save_fd != initial_fd) fds_to_close[to_close++] = save_fd;
          fd = ___dup_no_EINTR (save_fd);
          if (fd < 0)
            {
              save_errno = errno;
              if (close_on_error) {
                ___close_no_EINTR (initial_fd); /* ignore error */
                for (i=0; i<nb_fds; i++)
                  ___close_no_EINTR (fds[i]); /* ignore error */
              }
              goto done;
            }
          fds[i] = fd;
        }

      if (fd != initial_fd) fds_to_close[to_close++] = initial_fd;
    }

 done:;

  while (to_close-- > 0) {
    ___close_no_EINTR (fds_to_close[to_close]); /* ignore error */
  }

  if (save_errno == 0)
    return 0;
  else
    {
      errno = save_errno;
      return -1;
    }
}


int ___set_fd_blocking_mode
   ___P((int fd,
         ___BOOL blocking),
        (fd,
         blocking)
int fd;
___BOOL blocking;)
{
  int fl;

#ifdef USE_fcntl

  if ((fl = fcntl (fd, F_GETFL, 0)) >= 0)
    fl = fcntl (fd,
                F_SETFL,
                blocking ? (fl & ~O_NONBLOCK) : (fl | O_NONBLOCK));

#else

  fl = 0;

#endif

#ifdef ___DEBUG_LOG
  ___printf ("___set_fd_blocking_mode(%d, %d) => %d\n", fd, blocking, fl);
#endif

  return fl;
}


#define USE_pipe


___SCMOBJ ___open_half_duplex_pipe
   ___P((___half_duplex_pipe *hdp,
         ___BOOL avoid_std),
        (hdp,
         avoid_std)
___half_duplex_pipe *hdp;
___BOOL avoid_std;)
{
  ___SCMOBJ e = ___FIX(___NO_ERR);
  int fds[2];

#ifdef USE_pipe
  if (pipe (fds) < 0)
    return err_code_from_errno ();
#endif

#ifdef USE_socketpair
  if (socketpair (AF_UNIX, SOCK_STREAM, 0, fds) < 0)
    return err_code_from_errno ();
#endif

  if (avoid_std) {
    if (___move_fds_to_non_std (fds, 2, 1) < 0)
      e = err_code_from_errno ();
  }

  if (e == ___FIX(___NO_ERR))
    {
      hdp->reading_fd = fds[0];
      hdp->writing_fd = fds[1];
    }
  else
    {
      ___close_half_duplex_pipe(hdp, 2);
    }

#ifdef ___DEBUG_LOG
  ___printf ("___open_half_duplex_pipe(fds) => fds[0]=%d fds[1]=%d\n", fds[0], fds[1]);
#endif

  return e;
}


void ___close_half_duplex_pipe
   ___P((___half_duplex_pipe *hdp,
         int end),
        (hdp,
         end)
___half_duplex_pipe *hdp;
int end;)
{
  if (end != 1 && hdp->reading_fd >= 0)
    {
      ___close_no_EINTR (hdp->reading_fd); /* ignore error */
      hdp->reading_fd = -1;
    }

  if (end != 0 && hdp->writing_fd >= 0)
    {
      ___close_no_EINTR (hdp->writing_fd); /* ignore error */
      hdp->writing_fd = -1;
    }
}


#endif


#ifdef USE_opendir

DIR *___opendir_no_EINTR
   ___P((char *path),
        (path)
char *path;)
{
  DIR *result;

  for (;;)
    {
      result = opendir (path);
      if (result != NULL || errno != EINTR)
        break;
    }

  return result;
}

#endif


/*---------------------------------------------------------------------------*/


void ___cleanup_all_interrupt_handling ___PVOID
{
  ___cleanup_user_interrupt_handling ();
  ___cleanup_heartbeat_interrupt_handling ();
  ___cleanup_child_interrupt_handling ();
}


___EXP_FUNC(void,___mask_all_interrupts_begin)
   ___P((___mask_all_interrupts_state *state),
        (state)
___mask_all_interrupts_state *state;)
{
  ___mask_user_interrupts_begin (state);
  ___mask_heartbeat_interrupts_begin (state);
  ___mask_child_interrupts_begin (state);
}


___EXP_FUNC(void,___mask_all_interrupts_end)
   ___P((___mask_all_interrupts_state *state),
        (state)
___mask_all_interrupts_state *state;)
{
  ___mask_child_interrupts_end (state);
  ___mask_heartbeat_interrupts_end (state);
  ___mask_user_interrupts_end (state);
}


/*---------------------------------------------------------------------------*/

/* Virtual memory statistics. */

void ___vm_stats
   ___P((___SIZE_TS *minflt,
         ___SIZE_TS *majflt),
        (minflt,
         majflt)
___SIZE_TS *minflt;
___SIZE_TS *majflt;)
{
#ifndef USE_getrusage

  *minflt = 0; /* can't get statistics... result is 0 */
  *majflt = 0;

#endif

#ifdef USE_getrusage

  struct rusage ru;

  if (getrusage (RUSAGE_SELF, &ru) == 0)
    {
      *minflt = ru.ru_minflt;
      *majflt = ru.ru_majflt;
    }
  else
    {
      *minflt = 0; /* can't get statistics... result is 0 */
      *majflt = 0;
    }

#endif
}


/*---------------------------------------------------------------------------*/

/* Formatting of source code position. */

char *___format_filepos
   ___P((char *path,
         ___SSIZE_T filepos,
         ___BOOL pinpoint),
        (path,
         filepos,
         pinpoint)
char *path;
___SSIZE_T filepos;
___BOOL pinpoint;)
{
#ifdef USE_MACOS

#ifdef USE_mac_gui

  if (pinpoint)
    mac_gui_highlight (path, filepos);

#endif

#endif

  return 0; /* Use default format for displaying location */
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Miscellaneous networking utilities. */


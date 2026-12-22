/*---------------------------------------------------------------------------*/

#define NBELEMS(table)(sizeof (table) / sizeof (table[0]))

/*
 * Dedicated per-database leaf mutexes serializing non-reentrant libc
 * database lookup functions (gethostbyname/gethostbyaddr, getservbyname,
 * getprotobyname, getpwuid/getpwnam, getgrgid/getgrnam) whose return values
 * point into process-global static buffers.  Each family has its own mutex
 * so slow DNS resolution cannot block user/group/service/protocol lookups.
 */
___HIDDEN struct
  {
    int unused;
    ___MUTEX_DECL(host_info_mut)
    ___MUTEX_DECL(service_info_mut)
    ___MUTEX_DECL(protocol_info_mut)
    ___MUTEX_DECL(user_info_mut)
    ___MUTEX_DECL(group_info_mut)
  } os_db_locks =
  {
    0
  };

___HIDDEN void setup_os_db_locks ___PVOID
{
  ___MUTEX_INIT(os_db_locks.host_info_mut);
  ___MUTEX_INIT(os_db_locks.service_info_mut);
  ___MUTEX_INIT(os_db_locks.protocol_info_mut);
  ___MUTEX_INIT(os_db_locks.user_info_mut);
  ___MUTEX_INIT(os_db_locks.group_info_mut);
}

___HIDDEN void cleanup_os_db_locks ___PVOID
{
  ___MUTEX_DESTROY(os_db_locks.group_info_mut);
  ___MUTEX_DESTROY(os_db_locks.user_info_mut);
  ___MUTEX_DESTROY(os_db_locks.protocol_info_mut);
  ___MUTEX_DESTROY(os_db_locks.service_info_mut);
  ___MUTEX_DESTROY(os_db_locks.host_info_mut);
}

#if defined(USE_gethostbyname) || defined(USE_getservbyname) || defined(USE_getprotobyname) || defined(USE_getpwnam) || defined(USE_getgrnam)

___HIDDEN char *___os_load_unaligned_cptr
   ___P((char **arr,
         int idx),
        (arr,
         idx)
char **arr;
int idx;)
{
  char *ptr = 0;

  if (arr != 0)
    memcpy (&ptr,
            ___CAST(const char*,arr) + ___CAST(___SIZE_T,idx) * sizeof (char*),
            sizeof (char*));

  return ptr;
}

/*
 * C-heap snapshot helpers so os_db_locks.*_mut are ALWAYS released before
 * any GC-capable Scheme allocation (*_to_SCMOBJ / ___make_pair / ___alloc_scmobj).
 * Holding a C mutex across ___alloc_scmobj can trigger STW GC (on_all_processors)
 * and cause an SMP ABBA deadlock with another processor waiting on the mutex.
 */
___HIDDEN ___SCMOBJ os_db_strdup
   ___P((const char *src,
         char **dst),
        (src,
         dst)
const char *src;
char **dst;)
{
  ___SIZE_T len;
  char *copy;

  *dst = 0;

  if (src == 0)
    return ___FIX(___NO_ERR);

  len = strlen (src) + 1;
  copy = ___CAST(char*, ___ALLOC_MEM(len));
  if (copy == 0)
    return ___FIX(___CTOS_HEAP_OVERFLOW_ERR+___RETURN_POS);

  memcpy (copy, src, len);
  *dst = copy;
  return ___FIX(___NO_ERR);
}

___HIDDEN void os_db_free_strlist
   ___P((char **list),
        (list)
char **list;)
{
  int i;

  if (list == 0)
    return;

  for (i = 0; list[i] != 0; i++)
    ___FREE_MEM(list[i]);

  ___FREE_MEM(list);
}

___HIDDEN ___SCMOBJ os_db_dup_strlist
   ___P((char **src,
         char ***dst),
        (src,
         dst)
char **src;
char ***dst;)
{
  int count = 0;
  int i;
  char **arr;

  *dst = 0;

  if (src == 0)
    return ___FIX(___NO_ERR);

  while (___os_load_unaligned_cptr (src, count) != 0)
    count++;

  arr = ___CAST(char**, ___ALLOC_MEM((___CAST(___SIZE_T, count) + 1) * sizeof (char*)));
  if (arr == 0)
    return ___FIX(___CTOS_HEAP_OVERFLOW_ERR+___RETURN_POS);

  for (i = 0; i <= count; i++)
    arr[i] = 0;

  for (i = 0; i < count; i++)
    {
      ___SCMOBJ err = os_db_strdup (___os_load_unaligned_cptr (src, i), &arr[i]);
      if (err != ___FIX(___NO_ERR))
        {
          os_db_free_strlist (arr);
          return err;
        }
    }

  *dst = arr;
  return ___FIX(___NO_ERR);
}

#endif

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

  while (___CAST(___SIZE_T, result) < len)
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


#if !defined(___SINGLE_THREADED_VMS) && defined(___CONC_HAVE_U32_ATOMICS)
#define ___FD_OP_LOCK_STRIPES 64u
#define ___FD_CLOSE_GEN_DIRECT 16384u
static ___CONC_VOLATILE uint32_t ___fd_op_locks[___FD_OP_LOCK_STRIPES];
static ___CONC_VOLATILE uint32_t ___fd_close_gen_table[___FD_CLOSE_GEN_DIRECT];
static ___CONC_VOLATILE uint32_t ___fd_close_gen_hi[___FD_OP_LOCK_STRIPES];

static ___CONC_VOLATILE uint32_t *fd_close_gen_slot (int fd)
{
  unsigned int ufd = ___CAST(unsigned int, fd);
  if (ufd < ___FD_CLOSE_GEN_DIRECT)
    return &___fd_close_gen_table[ufd];
  return &___fd_close_gen_hi[ufd & (___FD_OP_LOCK_STRIPES - 1u)];
}
#endif


unsigned int ___fd_close_gen_load
   ___P((int fd),
        (fd)
int fd;)
{
#if !defined(___SINGLE_THREADED_VMS) && defined(___CONC_HAVE_U32_ATOMICS)
  if (fd >= 0)
    return ___CAST(unsigned int, ___CONC_U32_LOAD_ACQUIRE (fd_close_gen_slot (fd)));
  return 0u;
#else
  (void)fd;
  return 0u;
#endif
}


void ___fd_op_lock
   ___P((int fd),
        (fd)
int fd;)
{
#if !defined(___SINGLE_THREADED_VMS) && defined(___CONC_HAVE_U32_ATOMICS)
  if (fd >= 0)
    ___conc_futex_mutex_lock (
      &___fd_op_locks[___CAST(unsigned int, fd) & (___FD_OP_LOCK_STRIPES - 1u)]);
#else
  (void)fd;
#endif
}


void ___fd_op_unlock
   ___P((int fd),
        (fd)
int fd;)
{
#if !defined(___SINGLE_THREADED_VMS) && defined(___CONC_HAVE_U32_ATOMICS)
  if (fd >= 0)
    ___conc_futex_mutex_unlock (
      &___fd_op_locks[___CAST(unsigned int, fd) & (___FD_OP_LOCK_STRIPES - 1u)]);
#else
  (void)fd;
#endif
}


void ___fd_op_locks_reset_after_fork ___PVOID
{
#if !defined(___SINGLE_THREADED_VMS) && defined(___CONC_HAVE_U32_ATOMICS)
  unsigned int i;
  for (i = 0u; i < ___FD_OP_LOCK_STRIPES; i++)
    ___CONC_U32_STORE_RELAXED (&___fd_op_locks[i], 0u);
#endif
}


int ___close_no_EINTR
   ___P((int fd),
        (fd)
int fd;)
{
  int result;
  int saved_errno = 0;

  ___fd_op_lock (fd);

  for (;;)
    {
      result = close (fd);
      if (result >= 0 || errno != EINTR)
        break;
    }

  if (result < 0)
    saved_errno = errno;

#if !defined(___SINGLE_THREADED_VMS) && defined(___CONC_HAVE_U32_ATOMICS)
  if (fd >= 0)
    {
      ___CONC_VOLATILE uint32_t *g = fd_close_gen_slot (fd);
      ___CONC_U32_STORE_RELEASE (g, ___CONC_U32_LOAD_RELAXED (g) + 1u);
    }
#endif

  ___fd_op_unlock (fd);

  if (result < 0)
    errno = saved_errno;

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
  int saved_errno = 0;
  int lock_target = (fd != fd2 && fd2 >= 0);

  /* dup2(fd, fd2) implicitly closes fd2 when fd != fd2; serialize with
   * ___fd_op_lock(fd2) and advance fd2's close-generation so no reactor
   * holds a stale registration across implicit FD reuse. */
  if (lock_target)
    ___fd_op_lock (fd2);

  for (;;)
    {
      result = dup2 (fd, fd2);
      if (result >= 0 || errno != EINTR)
        break;
    }

  if (result < 0)
    saved_errno = errno;

#if !defined(___SINGLE_THREADED_VMS) && defined(___CONC_HAVE_U32_ATOMICS)
  if (lock_target && result >= 0)
    {
      ___CONC_VOLATILE uint32_t *g = fd_close_gen_slot (fd2);
      ___CONC_U32_STORE_RELEASE (g, ___CONC_U32_LOAD_RELAXED (g) + 1u);
    }
#endif

  if (lock_target)
    ___fd_op_unlock (fd2);

  if (result < 0)
    errno = saved_errno;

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



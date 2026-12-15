/*---------------------------------------------------------------------------*/

/* Filesystem operations supporting long paths. */


#ifdef USE_getcwd

char *getcwd_long_path
   ___P((char *buf,
         ___SIZE_T size),
        (buf,
         size)
char *buf;
___SIZE_T size;)
{
  int e;

  if (getcwd (buf, size) != 0)
    return buf;

  while (errno == ERANGE)
    {
      ___SIZE_T old_size = size;
      e = errno;
      size = size << 1;
      if ((size >> 1) != old_size ||
          (buf = ___CAST(char*, ___ALLOC_MEM(size))) == 0)
        {
          errno = e;
          return 0;
        }
      if (getcwd (buf, size) != 0)
        return buf;
      e = errno;
      ___FREE_MEM(buf);
      errno = e;
    }

  return 0;
}

#endif


#ifdef USE_chdir

int chdir_long_path
   ___P((char *path),
        (path)
char *path;)
{
  char *start = path;
  char *probe = start;
  char *last_sep = NULL;
  char c;

  if (*probe == '/') probe++;

  for (;;)
    {
      if (last_sep != NULL && probe - start > ___PATH_MAX_LENGTH)
        {
          int result;
          *last_sep = '\0';
          result = chdir (start);
          *last_sep = '/';
          if (result != 0)
            return result;
          start = last_sep+1;
          last_sep = NULL;
        }
      if ((c = *probe) == '\0')
        break;
      else if (c == '/')
        last_sep = probe;
      probe++;
    }

  return chdir (start);
}

#endif


#ifdef USE_openat

void at_close_dir
   ___P((int dir),
        (dir)
int dir;)
{
  if (dir != AT_FDCWD)
    {
      int save = errno;
      ___close_no_EINTR (dir); /* ignore error */
      errno = save;
    }
}

char *at_long_path
   ___P((int *dir_ret,
         char *path),
        (dir_ret,
         path)
int *dir_ret;
char *path;)
{
  int dir = AT_FDCWD;
  char *start = path;
  char *probe = start;
  char *last_sep = NULL;
  char c;

  if (*probe == '/') probe++;

  for (;;)
    {
      if (last_sep != NULL && probe - start > ___PATH_MAX_LENGTH)
        {
          int new_dir;
          *last_sep = '\0';
          new_dir = ___openat_no_EINTR (dir, start, O_DIRECTORY, 0);
          at_close_dir (dir);
          *last_sep = '/';
          if (new_dir < 0)
            return NULL;
          dir = new_dir;
          start = last_sep+1;
          last_sep = NULL;
        }
      if ((c = *probe) == '\0')
        break;
      else if (c == '/')
        last_sep = probe;
      probe++;
    }

  *dir_ret = dir;

  return start;
}

#endif


#ifdef USE_open

int open_long_path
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
#ifdef USE_openat

  int fd = -1;
  int dir;
  char *path2;

  if ((path2 = at_long_path (&dir, path)) != NULL)
    {
      fd = ___openat_no_EINTR (dir, path2, flags, mode);
      at_close_dir (dir);
    }

  return fd;

#else

  return ___open_no_EINTR (path, flags, mode);

#endif
}

#endif


#ifdef USE_mkfifo

int mkfifo_long_path
   ___P((char *path,
         mode_t mode),
        (path,
         mode)
char *path;
mode_t mode;)
{
#ifdef USE_mkfifoat

  int result = -1;
  int dir;
  char *path2;

  if ((path2 = at_long_path (&dir, path)) != NULL)
    {
      result = mkfifoat (dir, path2, mode);
      at_close_dir (dir);
    }

  return result;

#else

  return mkfifo (path, mode);

#endif
}

#endif


#ifdef USE_mkdir

int mkdir_long_path
   ___P((char *path,
         mode_t mode),
        (path,
         mode)
char *path;
mode_t mode;)
{
#ifdef USE_mkdirat

  int result = -1;
  int dir;
  char *path2;

  if ((path2 = at_long_path (&dir, path)) != NULL)
    {
      result = mkdirat (dir, path2, mode);
      at_close_dir (dir);
    }

  return result;

#else

  return mkdir (path, mode);

#endif
}

#endif


#ifdef USE_unlink

int unlink_long_path
   ___P((char *path),
        (path)
char *path;)
{
#ifdef USE_unlinkat

  int result = -1;
  int dir;
  char *path2;

  if ((path2 = at_long_path (&dir, path)) != NULL)
    {
      result = unlinkat (dir, path2, 0);
      at_close_dir (dir);
    }

  return result;

#else

  return unlink (path);

#endif
}

#endif


#ifdef USE_link

int link_long_path
   ___P((char *oldpath,
         char *newpath),
        (oldpath,
         newpath)
char *oldpath;
char *newpath;)
{
#ifdef USE_linkat

  int result = -1;
  int olddir;
  int newdir;
  char *oldpath2;
  char *newpath2;

  if ((oldpath2 = at_long_path (&olddir, oldpath)) != NULL)
    {
      if ((newpath2 = at_long_path (&newdir, newpath)) != NULL)
        {
          result = linkat (olddir, oldpath2, newdir, newpath2, 0);
          at_close_dir (newdir);
        }
      at_close_dir (olddir);
    }

  return result;

#else

  return link (oldpath, newpath);

#endif
}

#endif


#ifdef USE_symlink

int symlink_long_path
   ___P((char *target,
         char *path),
        (target,
         path)
char *target;
char *path;)
{
#ifdef USE_symlinkat

  int result = -1;
  int dir;
  char *path2;

  if ((path2 = at_long_path (&dir, path)) != NULL)
    {
      result = symlinkat (target, dir, path2);
      at_close_dir (dir);
    }

  return result;

#else

  return symlink (target, path);

#endif
}

#endif


#ifdef USE_readlink

___SSIZE_T readlink_long_path
   ___P((char *path,
         char *buf,
         ___SIZE_T bufsize),
        (path,
         buf,
         bufsize)
char *path;
char *buf;
___SIZE_T bufsize;)
{
#ifdef USE_readlinkat

  ___SSIZE_T result = -1;
  int dir;
  char *path2;

  if ((path2 = at_long_path (&dir, path)) != NULL)
    {
      result = readlinkat (dir, path2, buf, bufsize);
      at_close_dir (dir);
    }

  return result;

#else

  return readlink (path, buf, bufsize);

#endif
}

#endif


#ifdef USE_rename

int rename_long_path
   ___P((char *oldpath,
         char *newpath,
         ___BOOL replace),
        (oldpath,
         newpath,
         replace)
char *oldpath;
char *newpath;
___BOOL replace;)
{
  int result = -1;

#ifdef USE_stat

  if (!replace)
    {
      /*
       * When replace is false, it is an error if the destination is
       * an existing file.  This situation can be detected by
       * renameat2 and renameatx_np but only on some filesystems
       * (which we can't know ahead of time), so we do an explicit
       * check with stat to see if the destination is an existing file
       * (which is either a double check if the filesystem supports
       * detecting this, or the only check if the filesystem doesn't
       * support detecting this, in which case it is not atomic).
       */

      ___struct_stat statbuf;

      if (stat_long_path (newpath, &statbuf, 0) == 0) /* file exists? */
        {
          errno = EEXIST; /* fake the error */
          return result;
        }
      else if (errno != ENOENT)
        {
          return result;
        }
    }

#endif

#ifdef USE_renameat

  {
    int olddir;
    int newdir;
    char *oldpath2;
    char *newpath2;

    if ((oldpath2 = at_long_path (&olddir, oldpath)) != NULL)
      {
        if ((newpath2 = at_long_path (&newdir, newpath)) != NULL)
          {
#ifdef USE_renameatx_np
            unsigned int flags = 0;
            if (!replace) flags |= RENAME_EXCL;
            result = renameatx_np (olddir, oldpath2, newdir, newpath2, flags);
#else
#ifdef USE_renameat2
            unsigned int flags = 0;
            if (!replace) flags |= RENAME_NOREPLACE;
#ifdef USE_renameat2_syscall
            /*
             * glibc does not have a wrapper for renameat2 so use a syscall
             * to call it... see: https://stackoverflow.com/questions/41655386/no-renameat2-system-call-function-on-ubuntu-16-04
             */
            result = syscall (SYS_renameat2, olddir, oldpath2, newdir, newpath2, flags);
#else
            result = renameat2 (olddir, oldpath2, newdir, newpath2, flags);
#endif
#else
#ifdef USE_link
#ifdef USE_unlink
            if (!replace)
              {
#ifdef USE_linkat
                result = linkat (olddir, oldpath2, newdir, newpath2, 0);
#else
                result = link (oldpath, newpath);
#endif
                if (result == 0)
                  {
#ifdef USE_unlinkat
                    result = unlinkat (olddir, oldpath2, 0);
#else
                    result = unlink (oldpath);
#endif
                  }
              }
            else
#endif
#endif
              {
                /* renameat's API does not support a NOREPLACE flag */
                result = renameat (olddir, oldpath2, newdir, newpath2);
              }
#endif
#endif
            at_close_dir (newdir);
          }
        at_close_dir (olddir);
      }
  }

#else

#ifdef USE_link
#ifdef USE_unlink
  if (!replace)
    {
      result = link (oldpath, newpath);
      if (result == 0)
        result = unlink (oldpath);
    }
  else
#endif
#endif
    {
      /* rename's API does not support a NOREPLACE flag */
      result = rename (oldpath, newpath);
    }

#endif

  return result;
}

#endif


#ifdef USE_opendir

DIR *opendir_long_path
   ___P((char *path),
        (path)
char *path;)
{
#ifdef USE_fdopendir

  DIR *result = NULL;
  int dir;
  char *path2;

  if ((path2 = at_long_path (&dir, path)) != NULL)
    {
      int fd = ___openat_no_EINTR (dir, path2, O_DIRECTORY, 0);
      if (fd >= 0)
        result = fdopendir (fd);
      at_close_dir (dir);
    }

  return result;

#else

  return ___opendir_no_EINTR (path);

#endif
}

#endif


#ifdef USE_stat

int stat_long_path
   ___P((char *path,
         ___struct_stat *statbuf,
         ___BOOL follow),
        (path,
         statbuf,
         follow)
char *path;
___struct_stat *statbuf;
___BOOL follow;)
{
#ifdef USE_fstatat

  int result = -1;
  int dir;
  char *path2;

  if ((path2 = at_long_path (&dir, path)) != NULL)
    {
      result = fstatat (dir, path2, statbuf, follow ? 0 : AT_SYMLINK_NOFOLLOW);
      at_close_dir (dir);
    }

  return result;

#else

  if (follow)
    return ___stat (path, statbuf);
  else
    return ___lstat (path, statbuf);

#endif
}

#endif



/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Access to protocol information. */

#define ___PROTOCOL_INFO_NAME    1
#define ___PROTOCOL_INFO_ALIASES 2
#define ___PROTOCOL_INFO_NUMBER  3

___SCMOBJ ___os_protocol_info
   ___P((___SCMOBJ pi,
         ___SCMOBJ protocol),
        (pi,
         protocol)
___SCMOBJ pi;
___SCMOBJ protocol;)
{
#ifndef USE_getprotobyname

  return ___FIX(___UNIMPL_ERR);

#endif

#ifdef USE_getprotobyname

  ___processor_state ___ps = ___PSTATE;
  ___SCMOBJ result = ___FIX(___NO_ERR);
  ___SCMOBJ lst;
  ___SCMOBJ x;
  int i;
  struct protoent *pe;
  char *cprotocol;
  char *snap_name = 0;
  char **snap_aliases = 0;
  int snap_proto = 0;

  ___ps->saved[0] = pi;

  /*
   * Convert the Scheme string to a C "char*" string.  If an invalid
   * character is seen then return an error.
   */

  if (!___FIXNUMP(protocol))
    if ((result = ___SCMOBJ_to_NONNULLCHARSTRING (___PSA(___ps)
                                                  protocol,
                                                  &cprotocol,
                                                  1))
        != ___FIX(___NO_ERR))
      goto done;

#ifdef USE_POSIX

  errno = 0; /* in case the h_errno ends up being NETDB_SUCCESS
              * incorrectly which will be treated as NETDB_INTERNAL
              * (see err_code_from_h_errno)
              */

#endif

  ___MUTEX_LOCK(os_db_locks.protocol_info_mut);

  if (___FIXNUMP(protocol))
    pe = getprotobynumber (___INT(protocol));
  else
    pe = getprotobyname (cprotocol);

  if (pe == 0)
    {
#ifdef USE_POSIX

      result = err_code_from_h_errno ();

#endif

#ifdef USE_WIN32

      result = err_code_from_WSAGetLastError ();

#endif
    }
  else
    {
      snap_proto = pe->p_proto;
      result = os_db_strdup (pe->p_name, &snap_name);
      if (result == ___FIX(___NO_ERR))
        result = os_db_dup_strlist (pe->p_aliases, &snap_aliases);
    }

  ___MUTEX_UNLOCK(os_db_locks.protocol_info_mut);

  if (!___FIXNUMP(protocol))
    ___release_string (cprotocol);

  if (result != ___FIX(___NO_ERR))
    goto done;

  /* convert p_name to string */

  if ((result = ___CHARSTRING_to_SCMOBJ (___ps,
                                         snap_name,
                                         &x,
                                         ___RETURN_POS))
      != ___FIX(___NO_ERR))
    goto done;

  ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___PROTOCOL_INFO_NAME, ___release_scmobj (x));

  /* convert p_aliases to strings */

  i = 0;
  if (snap_aliases != 0)
    while (snap_aliases[i] != 0)
      i++;

  lst = ___NUL;
  while (i-- > 0)
    {
      if ((result = ___CHARSTRING_to_SCMOBJ (___ps,
                                             snap_aliases[i],
                                             &x,
                                             ___RETURN_POS))
          != ___FIX(___NO_ERR))
        {
          ___release_scmobj (lst);
          goto done;
        }

      result = ___make_pair (___ps, x, lst);

      ___release_scmobj (x);
      ___release_scmobj (lst);

      if (___FIXNUMP(result))
        {
          result = ___FIX(___CTOS_HEAP_OVERFLOW_ERR+___RETURN_POS);
          goto done;
        }

      lst = result;
    }

  ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___PROTOCOL_INFO_ALIASES, ___release_scmobj (lst));

  /* convert p_proto to integer */

  ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___PROTOCOL_INFO_NUMBER, ___FIX(snap_proto));

  result = ___ps->saved[0];

 done:
  os_db_free_strlist (snap_aliases);
  if (snap_name != 0)
    ___FREE_MEM(snap_name);

  ___ps->saved[0] = ___VOID; /* prevent space leak */

  return result;

#endif
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Access to network information. */

___SCMOBJ ___os_network_info
   ___P((___SCMOBJ ni,
         ___SCMOBJ network),
        (ni,
         network)
___SCMOBJ ni;
___SCMOBJ network;)
{
#ifndef USE_getnetbyname

  return ___FIX(___UNIMPL_ERR);

#else

  return ___FIX(___UNIMPL_ERR);

#endif
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Change file times. */

___SCMOBJ ___os_file_times_set
   ___P((___SCMOBJ path,
         ___SCMOBJ access_time,
         ___SCMOBJ modification_time),
        (path,
         access_time,
         modification_time)
___SCMOBJ path;
___SCMOBJ access_time;
___SCMOBJ modification_time;)
{
  ___SCMOBJ e;
  void *cpath;
  ___time atime;
  ___time mtime;

  ___time_from_seconds (&atime, ___F64UNBOX(access_time));
  ___time_from_seconds (&mtime, ___F64UNBOX(modification_time));

#ifndef USE_utimes
#ifndef USE_SetFileTime

  e = ___FIX(___UNIMPL_ERR);

#endif
#endif

#ifdef USE_utimes

  if ((e = ___SCMOBJ_to_NONNULLSTRING
             (___PSA(___PSTATE)
              path,
              &cpath,
              1,
              ___CE(___TIMES_PATH_CE_SELECT),
              0))
      == ___FIX(___NO_ERR))
    {
      struct timeval tv[2];

      ___absolute_time_to_timeval (atime, &tv[0]);
      ___absolute_time_to_timeval (mtime, &tv[1]);

      if (utimes (___CAST(___STRING_TYPE(___TIMES_PATH_CE_SELECT),cpath), tv)
          < 0)
        {
          e = fnf_or_err_code_from_errno ();
          ___release_string (cpath);
          return e;
        }

      ___release_string (cpath);
    }

#endif

#ifdef USE_SetFileTime

  if ((e = ___SCMOBJ_to_NONNULLSTRING
             (___PSA(___PSTATE)
              path,
              &cpath,
              1,
              ___CE(___TIMES_PATH_CE_SELECT),
              0))
      == ___FIX(___NO_ERR))
    {
      HANDLE h;
      FILETIME ft[2];

      ___time_to_FILETIME (atime, &ft[0]);
      ___time_to_FILETIME (mtime, &ft[1]);

      h = CreateFile (___CAST(___STRING_TYPE(___TIMES_PATH_CE_SELECT),cpath),
                      FILE_WRITE_ATTRIBUTES,
                      0,
                      NULL,
                      OPEN_EXISTING,
                      0,
                      NULL);

      if (h == INVALID_HANDLE_VALUE)
        {
          e = fnf_or_err_code_from_GetLastError ();
          ___release_string (cpath);
          return e;
        }

      if (!SetFileTime (h, NULL, &ft[0], &ft[1]))
        {
          e = err_code_from_GetLastError ();
          CloseHandle (h); /* ignore error */
          ___release_string (cpath);
          return e;
        }

      CloseHandle (h); /* ignore error */
      ___release_string (cpath);

    }

#endif

  return e;
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Access to file information. */

#define ___FILE_INFO_TYPE                   1
#define ___FILE_INFO_DEVICE                 2
#define ___FILE_INFO_INODE                  3
#define ___FILE_INFO_MODE                   4
#define ___FILE_INFO_NUMBER_OF_LINKS        5
#define ___FILE_INFO_OWNER                  6
#define ___FILE_INFO_GROUP                  7
#define ___FILE_INFO_SIZE                   8
#define ___FILE_INFO_LAST_ACCESS_TIME       9
#define ___FILE_INFO_LAST_MODIFICATION_TIME 10
#define ___FILE_INFO_LAST_CHANGE_TIME       11
#define ___FILE_INFO_ATTRIBUTES             12
#define ___FILE_INFO_CREATION_TIME          13

___SCMOBJ ___os_file_info
   ___P((___SCMOBJ fi,
         ___SCMOBJ path,
         ___SCMOBJ chase),
        (fi,
         path,
         chase)
___SCMOBJ fi;
___SCMOBJ path;
___SCMOBJ chase;)
{
  ___processor_state ___ps = ___PSTATE;
  ___SCMOBJ result;
  void *cpath;

  ___ps->saved[0] = fi;

#ifndef USE_stat
#ifndef USE_GetFileAttributesEx

  if ((result = ___SCMOBJ_to_NONNULLSTRING (___PSA(___ps)
                                            path,
                                            &cpath,
                                            1,
                                            ___CE(___INFO_PATH_CE_SELECT),
                                            0))
      == ___FIX(___NO_ERR))
    {
      ___FILE *check_exist = ___fopen (cpath, "r");

      if (check_exist == 0)
        {
          result = fnf_or_err_code_from_errno ();
          ___release_string (cpath);
          goto done;
        }

      ___fclose (check_exist);

      ___release_string (cpath);

      result = ___ps->saved[0];
    }

#endif
#endif

#ifdef USE_stat

  if ((result = ___SCMOBJ_to_NONNULLSTRING
                  (___PSA(___ps)
                   path,
                   &cpath,
                   1,
                   ___CE(___INFO_PATH_CE_SELECT),
                   0))
      == ___FIX(___NO_ERR))
    {
      ___struct_stat s;
      ___SCMOBJ x;

      if (stat_long_path (___CAST(___STRING_TYPE(___INFO_PATH_CE_SELECT),cpath),
                          &s,
                          chase != ___FAL) < 0)
        {
          result = fnf_or_err_code_from_errno ();
          ___release_string (cpath);
          goto done;
        }

      ___release_string (cpath);

      if (S_ISREG(s.st_mode))
        x = ___FIX(1);
      else if (S_ISDIR(s.st_mode))
        x = ___FIX(2);
      else if (S_ISCHR(s.st_mode))
        x = ___FIX(3);
      else if (S_ISBLK(s.st_mode))
        x = ___FIX(4);
      else if (S_ISFIFO(s.st_mode))
        x = ___FIX(5);
      else if (S_ISLNK(s.st_mode))
        x = ___FIX(6);
      else if (S_ISSOCK(s.st_mode))
        x = ___FIX(7);
      else
        x = ___FIX(0);

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_TYPE, x);

      if ((result = ___ULONGLONG_to_SCMOBJ (___ps,
                                            ___CAST(___ULONGLONG,s.st_dev),
                                            &x,
                                            ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_DEVICE, ___release_scmobj (x));

      if ((result = ___LONGLONG_to_SCMOBJ (___ps,
                                           ___CAST(___LONGLONG,s.st_ino),
                                           &x,
                                           ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_INODE, ___release_scmobj (x));

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_MODE,
        ___FIX(s.st_mode & (S_ISUID|S_ISGID|S_ISVTX|S_IRWXU|S_IRWXG|S_IRWXO)));

      if ((result = ___ULONGLONG_to_SCMOBJ (___ps,
                                            ___CAST(___ULONGLONG,s.st_nlink),
                                            &x,
                                            ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_NUMBER_OF_LINKS, ___release_scmobj (x));

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_OWNER, ___FIX(s.st_uid));

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_GROUP, ___FIX(s.st_gid));

      if ((result = ___LONGLONG_to_SCMOBJ (___ps,
                                           ___CAST(___LONGLONG,s.st_size),
                                           &x,
                                           ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_SIZE, ___release_scmobj (x));

      if ((result = ___F64_to_SCMOBJ (___ps,
                                      ___CAST(___F64,s.st_atime),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_LAST_ACCESS_TIME, ___release_scmobj (x));

      if ((result = ___F64_to_SCMOBJ (___ps,
                                      ___CAST(___F64,s.st_mtime),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_LAST_MODIFICATION_TIME, ___release_scmobj (x));

      if ((result = ___F64_to_SCMOBJ (___ps,
                                      ___CAST(___F64,s.st_ctime),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_LAST_CHANGE_TIME, ___release_scmobj (x));

#ifndef FILE_ATTRIBUTE_READ_ONLY
#define FILE_ATTRIBUTE_READ_ONLY 1
#endif

#ifndef FILE_ATTRIBUTE_DIRECTORY
#define FILE_ATTRIBUTE_DIRECTORY 16
#endif

#ifndef FILE_ATTRIBUTE_NORMAL
#define FILE_ATTRIBUTE_NORMAL 128
#endif

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_ATTRIBUTES,
        ___FIX(S_ISDIR(s.st_mode)
               ? FILE_ATTRIBUTE_DIRECTORY
               : FILE_ATTRIBUTE_NORMAL));

      if ((result = ___F64_to_SCMOBJ (___ps,
                                      ___CAST(___F64,NEG_INFINITY),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_CREATION_TIME, ___release_scmobj (x));

      result = ___ps->saved[0];
    }

#endif

#ifdef USE_GetFileAttributesEx

  if ((result = ___SCMOBJ_to_NONNULLSTRING (___PSA(___ps)
                                            path,
                                            &cpath,
                                            1,
                                            ___CE(___INFO_PATH_CE_SELECT),
                                            0))
      == ___FIX(___NO_ERR))
    {
      WIN32_FILE_ATTRIBUTE_DATA fad;
      ___SCMOBJ x;
      ___time atime;
      ___time wtime;
      ___time ctime;

      if (!GetFileAttributesEx
             (___CAST(___STRING_TYPE(___INFO_PATH_CE_SELECT),cpath),
              GetFileExInfoStandard,
              &fad))
        {
          result = err_code_from_GetLastError ();
          ___release_string (cpath);
          goto done;
        }

      ___release_string (cpath);

      if (fad.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)
        x = ___FIX(2);
      else
        x = ___FIX(1);

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_TYPE, x);

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_DEVICE, ___FIX(0));

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_INODE, ___FIX(0));

      if (fad.dwFileAttributes & FILE_ATTRIBUTE_READONLY)
        x = ___FIX(0333);
      else
        x = ___FIX(0777);

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_MODE, x);

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_NUMBER_OF_LINKS, ___FIX(1));

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_OWNER, ___FIX(0));

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_GROUP, ___FIX(0));

      if ((result = ___U64_to_SCMOBJ (___ps,
                                      ___U64_from_UM32_UM32(fad.nFileSizeHigh,fad.nFileSizeLow),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_SIZE, ___release_scmobj (x));

      ___time_from_FILETIME (&atime, fad.ftLastAccessTime);

      if ((result = ___F64_to_SCMOBJ (___ps,
                                      ___time_to_seconds (atime),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_LAST_ACCESS_TIME, ___release_scmobj (x));

      ___time_from_FILETIME (&wtime, fad.ftLastWriteTime);

      if ((result = ___F64_to_SCMOBJ (___ps,
                                      ___time_to_seconds (wtime),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_LAST_MODIFICATION_TIME, x);

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_LAST_CHANGE_TIME, ___release_scmobj (x));

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_ATTRIBUTES, ___FIX(fad.dwFileAttributes));

      ___time_from_FILETIME (&ctime, fad.ftCreationTime);

      if ((result = ___F64_to_SCMOBJ (___ps,
                                      ___time_to_seconds (ctime),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___FILE_INFO_CREATION_TIME, ___release_scmobj (x));

      result = ___ps->saved[0];
    }

#endif

 done:
  ___ps->saved[0] = ___VOID; /* prevent space leak */

  return result;
}



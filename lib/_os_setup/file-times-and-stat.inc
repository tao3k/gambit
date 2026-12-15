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

  ___ps->context->saved[0] = fi;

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

      result = ___ps->context->saved[0];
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

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_TYPE) = x;

      if ((result = ___ULONGLONG_to_SCMOBJ (___ps,
                                            ___CAST(___ULONGLONG,s.st_dev),
                                            &x,
                                            ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_DEVICE) =
        ___release_scmobj (x);

      if ((result = ___LONGLONG_to_SCMOBJ (___ps,
                                           ___CAST(___LONGLONG,s.st_ino),
                                           &x,
                                           ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_INODE) =
        ___release_scmobj (x);

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_MODE) =
        ___FIX(s.st_mode & (S_ISUID|S_ISGID|S_ISVTX|S_IRWXU|S_IRWXG|S_IRWXO));

      if ((result = ___ULONGLONG_to_SCMOBJ (___ps,
                                            ___CAST(___ULONGLONG,s.st_nlink),
                                            &x,
                                            ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_NUMBER_OF_LINKS) =
        ___release_scmobj (x);

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_OWNER) =
        ___FIX(s.st_uid);

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_GROUP) =
        ___FIX(s.st_gid);

      if ((result = ___LONGLONG_to_SCMOBJ (___ps,
                                           ___CAST(___LONGLONG,s.st_size),
                                           &x,
                                           ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_SIZE) =
        ___release_scmobj (x);

      if ((result = ___F64_to_SCMOBJ (___ps,
                                      ___CAST(___F64,s.st_atime),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_LAST_ACCESS_TIME) =
        ___release_scmobj (x);

      if ((result = ___F64_to_SCMOBJ (___ps,
                                      ___CAST(___F64,s.st_mtime),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_LAST_MODIFICATION_TIME) =
        ___release_scmobj (x);

      if ((result = ___F64_to_SCMOBJ (___ps,
                                      ___CAST(___F64,s.st_ctime),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_LAST_CHANGE_TIME) =
        ___release_scmobj (x);

#ifndef FILE_ATTRIBUTE_READ_ONLY
#define FILE_ATTRIBUTE_READ_ONLY 1
#endif

#ifndef FILE_ATTRIBUTE_DIRECTORY
#define FILE_ATTRIBUTE_DIRECTORY 16
#endif

#ifndef FILE_ATTRIBUTE_NORMAL
#define FILE_ATTRIBUTE_NORMAL 128
#endif

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_ATTRIBUTES) =
        ___FIX(S_ISDIR(s.st_mode)
               ? FILE_ATTRIBUTE_DIRECTORY
               : FILE_ATTRIBUTE_NORMAL);

      if ((result = ___F64_to_SCMOBJ (___ps,
                                      ___CAST(___F64,NEG_INFINITY),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_CREATION_TIME) =
        ___release_scmobj (x);

      ___GC_WRITE_BARRIER_RANGE(___ps, ___ps->context->saved[0],
        ___BODY_AS(___ps->context->saved[0], ___tSTRUCTURE),
        ___HD_FIELDS(___SUBTYPED_HEADER(___ps->context->saved[0])));
      result = ___ps->context->saved[0];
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

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_TYPE) = x;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_DEVICE) = ___FIX(0);

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_INODE) = ___FIX(0);

      if (fad.dwFileAttributes & FILE_ATTRIBUTE_READONLY)
        x = ___FIX(0333);
      else
        x = ___FIX(0777);

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_MODE) = x;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_NUMBER_OF_LINKS) =
        ___FIX(1);

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_OWNER) = ___FIX(0);

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_GROUP) = ___FIX(0);

      if ((result = ___U64_to_SCMOBJ (___ps,
                                      ___U64_from_UM32_UM32(fad.nFileSizeHigh,fad.nFileSizeLow),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_SIZE) =
        ___release_scmobj (x);

      ___time_from_FILETIME (&atime, fad.ftLastAccessTime);

      if ((result = ___F64_to_SCMOBJ (___ps,
                                      ___time_to_seconds (atime),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_LAST_ACCESS_TIME) =
        ___release_scmobj (x);

      ___time_from_FILETIME (&wtime, fad.ftLastWriteTime);

      if ((result = ___F64_to_SCMOBJ (___ps,
                                      ___time_to_seconds (wtime),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_LAST_MODIFICATION_TIME) = x;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_LAST_CHANGE_TIME) =
        ___release_scmobj (x);

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_ATTRIBUTES) =
        ___FIX(fad.dwFileAttributes);

      ___time_from_FILETIME (&ctime, fad.ftCreationTime);

      if ((result = ___F64_to_SCMOBJ (___ps,
                                      ___time_to_seconds (ctime),
                                      &x,
                                      ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___FIELD(STRUCTURE,___ps->context->saved[0],___FILE_INFO_CREATION_TIME) =
        ___release_scmobj (x);

      ___GC_WRITE_BARRIER_RANGE(___ps, ___ps->context->saved[0],
        ___BODY_AS(___ps->context->saved[0], ___tSTRUCTURE),
        ___HD_FIELDS(___SUBTYPED_HEADER(___ps->context->saved[0])));
      result = ___ps->context->saved[0];
    }

#endif

 done:
  ___ps->context->saved[0] = ___VOID; /* prevent space leak */

  return result;
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Access to user information. */

#define ___USER_INFO_NAME  1
#define ___USER_INFO_UID   2
#define ___USER_INFO_GID   3
#define ___USER_INFO_HOME  4
#define ___USER_INFO_SHELL 5

___SCMOBJ ___os_user_info
   ___P((___SCMOBJ ui,
         ___SCMOBJ user),
        (ui,
         user)
___SCMOBJ ui;
___SCMOBJ user;)
{

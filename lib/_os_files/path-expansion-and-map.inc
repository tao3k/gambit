/*---------------------------------------------------------------------------*/

/* Filesystem path expansion. */


___SCMOBJ ___os_path_tempdir ___PVOID
{
  ___SCMOBJ e;
  ___SCMOBJ result;
  ___UCS_2STRING cstr;

#ifdef USE_WIN32

#define TEMPDIR_ENV_VAR { 'T', 'E', 'M', 'P', '\0' }
#define TEMPDIR_DEFAULT { 'C', ':', '\\', 'T', 'E', 'M', 'P', '\0' }

#else

#define TEMPDIR_ENV_VAR { 'T', 'M', 'P', 'D', 'I', 'R', '\0' }
#define TEMPDIR_DEFAULT { '/', 't', 'm', 'p', '\0' }

#endif

  static ___UCS_2 cvar[] = TEMPDIR_ENV_VAR;
  static ___UCS_2 tempdir_default[] = TEMPDIR_DEFAULT;

  if ((e = ___getenv_UCS_2 (cvar, &cstr)) != ___FIX(___NO_ERR))
    result = e;
  else
    {
      if (cstr == 0) cstr = tempdir_default;

      CANONICALIZE_PATH(___UCS_2STRING, cstr);

      if ((e = ___UCS_2STRING_to_SCMOBJ
                  (___PSTATE,
                   cstr,
                   &result,
                   ___RETURN_POS))
          != ___FIX(___NO_ERR))
        result = e;
      else
        ___release_scmobj (result);

      if (cstr != tempdir_default)
        ___FREE_MEM(cstr);
    }

  return result;
}


___SCMOBJ ___os_path_homedir ___PVOID
{
  ___SCMOBJ e;
  ___SCMOBJ result;
  ___UCS_2STRING cstr1;

  static ___UCS_2 cvar1[] =
  { 'H', 'O', 'M', 'E', '\0' };

  if ((e = ___getenv_UCS_2 (cvar1, &cstr1)) != ___FIX(___NO_ERR))
    result = e;
  else
    {
      if (cstr1 != 0)
        {
          CANONICALIZE_PATH(___UCS_2STRING, cstr1);

          if ((e = ___UCS_2STRING_to_SCMOBJ
                     (___PSTATE,
                      cstr1,
                      &result,
                      ___RETURN_POS))
              != ___FIX(___NO_ERR))
            result = e;
          else
            ___release_scmobj (result);

          ___FREE_MEM(cstr1);
        }
      else
        {
#ifdef USE_WIN32

          ___CHAR_TYPE(___PATH_CE_SELECT) homedir[___PATH_MAX_LENGTH+1];
          int len = ___PATH_MAX_LENGTH+1;
          int n;

          static ___CHAR_TYPE(___ENVIRON_CE_SELECT) cvar2[] =
          { 'H', 'O', 'M', 'E', 'D', 'R', 'I', 'V', 'E', '\0' };

          static ___CHAR_TYPE(___ENVIRON_CE_SELECT) cvar3[] =
          { 'H', 'O', 'M', 'E', 'P', 'A', 'T', 'H', '\0' };

          n = GetEnvironmentVariable (cvar2, homedir, len);

          if (n > 0 && n < len)
            {
              len -= n;

              n = GetEnvironmentVariable (cvar3, homedir+n, len);

              if (n > 0 && n < len)
                {
                  CANONICALIZE_PATH(___STRING_TYPE(___PATH_CE_SELECT), homedir);

                  if ((e = ___NONNULLSTRING_to_SCMOBJ
                             (___PSTATE,
                              homedir,
                              &result,
                              ___RETURN_POS,
                              ___CE(___PATH_CE_SELECT)))
                      != ___FIX(___NO_ERR))
                    result = e;
                  else
                    ___release_scmobj (result);
                }
              else
                result = ___FAL;
            }
          else
            result = ___FAL;

#else

          result = ___FAL;

#endif
        }
    }

  return result;
}


___SCMOBJ ___os_path_gambitdir ___PVOID
{
  ___SCMOBJ e;
  ___SCMOBJ result;

#ifdef USE_WIN32
#ifndef ___GAMBITDIR
#ifdef USE_GetModuleFileName
  if (___GSTATE->setup_params.gambitdir == 0)
    {
      ___CHAR_TYPE(___PATH_CE_SELECT) temp[___PATH_MAX_LENGTH+1];
      DWORD n;

      n = GetModuleFileName (NULL, temp, ___PATH_MAX_LENGTH+1);
      if (n > 0)
        {
          int cch;
          ___UCS_2STRING gambitdir = 0;
          /* remove filename */
          *(_tcsrchr (temp, '\\')) = 0;
          /* remove bin subdirectory, if present */
          cch = _tcslen (temp);
          if (cch > 7) /* e.g. C:\x\bin */
            {
              if (0 == _tcsicmp (temp+cch-4, _T("\\bin")))
                {
                  cch -= 4;
                  *(temp+cch) = '\0';
                }
            }

          gambitdir = ___CAST(___UCS_2STRING,
                              ___alloc_rc (___PSA(___PSTATE)
                                           (cch+1) * sizeof (___UCS_2)));

          if (gambitdir == 0)
            {
              e = ___FIX(___HEAP_OVERFLOW_ERR);
              return e;
            }
          else
            {
#ifdef _UNICODE
              _tcscpy (___CAST(wchar_t*,gambitdir), temp);
#else
              mbstowcs (___CAST(wchar_t*,gambitdir), temp, cch);
              gambitdir[cch] = '\0';
#endif
              CANONICALIZE_PATH(___UCS_2STRING, gambitdir);
              ___GSTATE->setup_params.gambitdir = gambitdir;
            }
      }
  }
#endif
#endif
#endif

  if (___GSTATE->setup_params.gambitdir != 0)
    {
      if ((e = ___NONNULLUCS_2STRING_to_SCMOBJ
                 (___PSTATE,
                  ___GSTATE->setup_params.gambitdir,
                  &result,
                  ___RETURN_POS))
          != ___FIX(___NO_ERR))
        result = e;
      else
        ___release_scmobj (result);
    }
  else
    {

#ifndef ___GAMBITDIR

#define STRINGIFY1(x) #x
#define STRINGIFY2(x) STRINGIFY1(x)

#ifdef USE_POSIX
#define ___GAMBITDIR "/usr/local/Gambit/" STRINGIFY2(___VERSION)
#endif

#ifdef USE_WIN32
/* Will only be used if GetModuleFileName path fails */
#define ___GAMBITDIR "C:\\Program Files\\Gambit\\" STRINGIFY2(___VERSION)
#endif

#ifdef USE_CLASSIC_MACOS
#define ___GAMBITDIR ":Gambit:" STRINGIFY2(___VERSION)
#endif

#endif

      static char gambitdir[] = ___GAMBITDIR;

      CANONICALIZE_PATH(char*, gambitdir);

      if ((e = ___NONNULLCHARSTRING_to_SCMOBJ
                 (___PSTATE,
                  gambitdir,
                  &result,
                  ___RETURN_POS))
          != ___FIX(___NO_ERR))
        result = e;
      else
        ___release_scmobj (result);
    }

  return result;
}


#ifndef ___GAMBITDIR_MAP_CE_SELECT
#define ___GAMBITDIR_MAP_CE_SELECT(latin1,utf8,ucs2,ucs4,wchar,native) ucs2
#endif

#ifndef ___CONFIG_GAMBITDIR_MAP_CE_SELECT
#define ___CONFIG_GAMBITDIR_MAP_CE_SELECT(latin1,utf8,ucs2,ucs4,wchar,native) native
#endif


/*
 * TODO: the current implementation of the lookup duplicates the
 * lookup logic because the configuration map and the map from the
 * runtime options are not represented with the same string type.  The
 * proper approach would be to represent OS environment variables
 * using UTF-8 strings, but this would require substantial changes.
 */


___HIDDEN ___STRING_TYPE(___GAMBITDIR_MAP_CE_SELECT) gambitdir_map_lookup
   ___P((___STRING_TYPE(___GAMBITDIR_MAP_CE_SELECT) d),
        (d)
___STRING_TYPE(___GAMBITDIR_MAP_CE_SELECT) d;)
{
  ___STRING_TYPE(___GAMBITDIR_MAP_CE_SELECT) dir;
  ___STRING_TYPE(___GAMBITDIR_MAP_CE_SELECT) *p = ___GSTATE->setup_params.gambitdir_map;

  if (p == 0)
    return 0;

  while ((dir = *p++) != 0)
    {
      int i = 0;
      for (;;)
        {
          ___UCS_2 c = d[i];
          if (c == '\0')
            {
              if (dir[i] == '=')
                return dir+i+1;
              else
                break;
            }
          else if ((dir[i] == '=') || (dir[i] != c))
            {
              break;
            }
          i++;
        }
    }

  return 0;
}


___HIDDEN ___STRING_TYPE(___CONFIG_GAMBITDIR_MAP_CE_SELECT) config_gambitdir_map[] =
{
#ifdef ___GAMBITDIR_BIN
  "bin=" ___GAMBITDIR_BIN,
#endif
#ifdef ___GAMBITDIR_DOC
  "doc=" ___GAMBITDIR_DOC,
#endif
#ifdef ___GAMBITDIR_INCLUDE
  "include=" ___GAMBITDIR_INCLUDE,
#endif
#ifdef ___GAMBITDIR_INFO
  "info=" ___GAMBITDIR_INFO,
#endif
#ifdef ___GAMBITDIR_LIB
  "lib=" ___GAMBITDIR_LIB,
#endif
#ifdef ___GAMBITDIR_USERLIB
  "userlib=" ___GAMBITDIR_USERLIB,
#endif
#ifdef ___GAMBITDIR_INSTLIB
  "instlib=" ___GAMBITDIR_INSTLIB,
#endif
#ifdef ___GAMBITDIR_SHARE
  "share=" ___GAMBITDIR_SHARE,
#endif
  0
};


___HIDDEN ___STRING_TYPE(___CONFIG_GAMBITDIR_MAP_CE_SELECT) config_gambitdir_map_lookup
   ___P((___STRING_TYPE(___GAMBITDIR_MAP_CE_SELECT) d),
        (d)
___STRING_TYPE(___GAMBITDIR_MAP_CE_SELECT) d;)
{
  ___STRING_TYPE(___CONFIG_GAMBITDIR_MAP_CE_SELECT) dir;
  ___STRING_TYPE(___CONFIG_GAMBITDIR_MAP_CE_SELECT) *p = config_gambitdir_map;

  while ((dir = *p++) != 0)
    {
      int i = 0;
      for (;;)
        {
          ___UCS_2 c = d[i];
          if (c == '\0')
            {
              if (dir[i] == '=')
                return dir+i+1;
              else
                break;
            }
          else if ((dir[i] == '=') || (dir[i] != c))
            {
              break;
            }
          i++;
        }
    }

  return 0;
}


___SCMOBJ ___os_path_gambitdir_map_lookup
   ___P((___SCMOBJ dir),
        (dir)
___SCMOBJ dir;)
{
  ___SCMOBJ e;
  ___SCMOBJ result;
  void *cdir;

  if ((e = ___SCMOBJ_to_STRING
             (___PSA(___PSTATE)
              dir,
              &cdir,
              1,
              ___CE(___GAMBITDIR_MAP_CE_SELECT),
              0))
      != ___FIX(___NO_ERR))
    result = e;
  else
    {
      ___STRING_TYPE(___GAMBITDIR_MAP_CE_SELECT) d =
        ___CAST(___STRING_TYPE(___GAMBITDIR_MAP_CE_SELECT),cdir);

      ___STRING_TYPE(___GAMBITDIR_MAP_CE_SELECT) dir1;
      ___STRING_TYPE(___CONFIG_GAMBITDIR_MAP_CE_SELECT) dir2;

      if ((dir1 = gambitdir_map_lookup (d)) != 0)
        {
          CANONICALIZE_PATH(___STRING_TYPE(___GAMBITDIR_MAP_CE_SELECT), dir1);

          if ((e = ___STRING_to_SCMOBJ
                     (___PSTATE,
                      dir1,
                      &result,
                      ___RETURN_POS,
                      ___CE(___GAMBITDIR_MAP_CE_SELECT)))
              != ___FIX(___NO_ERR))
            result = e;
          else
            ___release_scmobj (result);
        }
      else if ((dir2 = config_gambitdir_map_lookup (d)) != 0)
        {
          CANONICALIZE_PATH(___STRING_TYPE(___CONFIG_GAMBITDIR_MAP_CE_SELECT), dir2);

          if ((e = ___STRING_to_SCMOBJ
                     (___PSTATE,
                      dir2,
                      &result,
                      ___RETURN_POS,
                      ___CE(___CONFIG_GAMBITDIR_MAP_CE_SELECT)))
              != ___FIX(___NO_ERR))
            result = e;
          else
            ___release_scmobj (result);
        }
      else
        result = ___FAL;

      ___release_string (cdir);
    }

  return result;
}


___SCMOBJ ___os_path_normalize_directory
   ___P((___SCMOBJ path),
        (path)
___SCMOBJ path;)
{
  ___SCMOBJ e;
  ___SCMOBJ result;
  void *cpath;

  if ((e = ___SCMOBJ_to_STRING
             (___PSA(___PSTATE)
              path,
              &cpath,
              1,
              ___CE(___PATH_CE_SELECT),
              0))
      != ___FIX(___NO_ERR))
    result = e;
  else
    {
      ___STRING_TYPE(___PATH_CE_SELECT) p =
        ___CAST(___STRING_TYPE(___PATH_CE_SELECT),cpath);
      ___STRING_TYPE(___PATH_CE_SELECT) dir = 0;

#ifndef USE_chdir
#ifndef USE_WIN32

      ___CHAR_TYPE(___PATH_CE_SELECT) normalized_dir[___PATH_MAX_LENGTH+1+1];
      ___FILE *exist_check;

      dir = normalized_dir;

      if (p == 0)
        p = ".";

      while (*p != '\0')
        *dir++ = *p++;

      if (dir == normalized_dir || dir[-1] != '/')
        *dir++ = '/';

      *dir++ = '\0';

      dir = normalized_dir;

      while (dir[0] == '.' && dir[1] == '/' && dir[2] != '\0')
        dir += 2;

      exist_check = ___fopen (dir, "r");

      if (exist_check == 0)
        result = fnf_or_err_code_from_errno ();
      else
        {
          ___fclose (exist_check);

          CANONICALIZE_PATH(___STRING_TYPE(___PATH_CE_SELECT), dir);

          if ((e = ___NONNULLSTRING_to_SCMOBJ
                     (___PSTATE,
                      dir,
                      &result,
                      ___RETURN_POS,
                      ___CE(___PATH_CE_SELECT)))
              != ___FIX(___NO_ERR))
            result = e;
          else
            ___release_scmobj (result);
        }

#endif
#endif

#ifdef USE_chdir

      ___CHAR_TYPE(___PATH_CE_SELECT) old_dir[___PATH_MAX_LENGTH+1+1];
      ___STRING_TYPE(___PATH_CE_SELECT) odir = 0;
      ___CHAR_TYPE(___PATH_CE_SELECT) normalized_dir[___PATH_MAX_LENGTH+1+1];
      ___STRING_TYPE(___PATH_CE_SELECT) ndir = 0;

      ___MUTEX_LOCK(___files_mod.cwd_mut);

      if ((odir = getcwd_long_path (old_dir, ___PATH_MAX_LENGTH)) == 0)
        e = err_code_from_errno ();
      else
        {
          if (p == 0)
            dir = odir;
          else
            {
              if (chdir_long_path (p) < 0)
                e = err_code_from_errno ();
              else
                {
                  if ((ndir = getcwd_long_path (normalized_dir, ___PATH_MAX_LENGTH)) == 0)
                    e = err_code_from_errno ();
                  else
                    {
                      e = ___FIX(___NO_ERR);
                      dir = ndir;
                    }
                  if (chdir_long_path (odir) < 0 && e == ___FIX(___NO_ERR))
                    e = err_code_from_errno ();
                }
            }
        }

      ___MUTEX_UNLOCK(___files_mod.cwd_mut);

      if (e != ___FIX(___NO_ERR))
        result = e;
      else
        {
          p = dir;

          while (*p != '\0')
            p++;

          if (p == dir || p[-1] != '/')
            {
              *p++ = '/';
              *p++ = '\0';
            }

          CANONICALIZE_PATH(___STRING_TYPE(___PATH_CE_SELECT), dir);

          if ((e = ___NONNULLSTRING_to_SCMOBJ
                     (___PSTATE,
                      dir,
                      &result,
                      ___RETURN_POS,
                      ___CE(___PATH_CE_SELECT)))
              != ___FIX(___NO_ERR))
            result = e;
          else
            ___release_scmobj (result);
        }

      if (odir != 0 && odir != old_dir)
        ___FREE_MEM(odir);

      if (ndir != 0 && ndir != normalized_dir)
        ___FREE_MEM(ndir);

#endif

#ifdef USE_WIN32

      ___CHAR_TYPE(___PATH_CE_SELECT) old_dir[___PATH_MAX_LENGTH+1+1];
      ___CHAR_TYPE(___PATH_CE_SELECT) normalized_dir[___PATH_MAX_LENGTH+1+1];
      DWORD n;

      dir = normalized_dir;

      n = GetCurrentDirectory (___PATH_MAX_LENGTH+1,
                               old_dir);

      if (n < 1 || n > ___PATH_MAX_LENGTH)
        e = err_code_from_GetLastError ();
      else
        {
          if (p == 0)
            dir = old_dir;
          else
            {
              if (!SetCurrentDirectory (p))
                e = err_code_from_GetLastError ();
              else
                {
                  n = GetCurrentDirectory (___PATH_MAX_LENGTH+1,
                                           normalized_dir);

                  if (n < 1 || n > ___PATH_MAX_LENGTH)
                    e = err_code_from_GetLastError ();

                  SetCurrentDirectory (old_dir); /* ignore error */
                }
            }
        }

      if (e != ___FIX(___NO_ERR))
        result = e;
      else
        {
          p = dir;

          while (*p != '\0')
            p++;

          if (p == dir || (p[-1] != '\\' && p[-1] != '/'))
            {
              *p++ = '\\';
              *p++ = '\0';
            }

          CANONICALIZE_PATH(___STRING_TYPE(___PATH_CE_SELECT), dir);

          if ((e = ___NONNULLSTRING_to_SCMOBJ
                     (___PSTATE,
                      dir,
                      &result,
                      ___RETURN_POS,
                      ___CE(___PATH_CE_SELECT)))
              != ___FIX(___NO_ERR))
            result = e;
          else
            ___release_scmobj (result);
        }

#endif

      ___release_string (cpath);
    }

  return result;
}


/*---------------------------------------------------------------------------*/


___SCMOBJ ___os_executable_path ___PVOID
{
  ___SCMOBJ e;
  ___SCMOBJ result = ___FIX(___UNIMPL_ERR);

  ___CHAR_TYPE(___PATH_CE_SELECT) path_buf[___PATH_MAX_LENGTH+1];
  ___STRING_TYPE(___PATH_CE_SELECT) path = NULL;

#ifdef USE_GetModuleFileName

  DWORD n;

  path = path_buf;

  n = GetModuleFileName (NULL, path, ___PATH_MAX_LENGTH+1);

  if (n >= 0 && n < ___PATH_MAX_LENGTH+1) goto convert_path;

  return fnf_or_err_code_from_GetLastError ();

#else

#ifdef USE__NSGetExecutablePath

  uint32_t bufsize = sizeof (path_buf);

  path = path_buf;

  if (_NSGetExecutablePath (path, &bufsize) < 0)
    {
      path = ___CAST(char*,malloc (bufsize));
      if (path == NULL)
        result = ___FIX(___CTOS_HEAP_OVERFLOW_ERR+___RETURN_POS);
      else if (_NSGetExecutablePath (path, &bufsize) < 0)
        {
          result = err_code_from_errno ();
          free (path);
          path = NULL;
        }
    }

#else

#if defined (USE_sysctl) && defined (CTL_KERN) && defined (KERN_PROC) && defined (KERN_PROC_PATHNAME)

  {
    // Each row has the format: nb_args, arg1, ..., argn
    int mibs[] = {
#if defined(KERN_PROC_ARGS)
      4, CTL_KERN, KERN_PROC_ARGS, -1, KERN_PROC_PATHNAME,
#endif
      4, CTL_KERN, KERN_PROC, KERN_PROC_PATHNAME, -1,
      0
    };
    int *mibs_probe = mibs;
    size_t cb = sizeof (path_buf);

    path = path_buf;
    while (*mibs_probe != 0)
      {
        if (sysctl (mibs_probe+1, *mibs_probe, path, &cb, NULL, 0) != -1) goto convert_path;
        mibs_probe += *mibs_probe + 1;
      }

#if !(defined (USE_readlink) && defined (USE_getpid))
    return err_code_from_errno ();
#endif
  }

#endif

#if defined (USE_readlink) && defined (USE_getpid) && !defined (__OpenBSD__)

  {
    pid_t pid = getpid ();

    static char *procfs_paths_to_try[] =
      {
       "/proc/%d/exe",
       "/proc/%d/file",
       "/proc/%d/path/a.out",
       NULL
      };

    char **probe = procfs_paths_to_try;

    while (*probe != NULL)
      {
        ___SSIZE_T size;
        char p[100];

        snprintf(p, sizeof (p), *probe++, pid);

        size = readlink_long_path (p, path_buf, sizeof (path_buf));

        if (size >= 0)
          {
            path_buf[size] = '\0';
            path = path_buf;
            goto convert_path;
          }
      }

    return err_code_from_errno ();
  }

#else

  return ___FIX(___UNIMPL_ERR);

#endif

#endif

#endif

 convert_path:

  if (path != NULL)
    {
      if ((e = ___NONNULLSTRING_to_SCMOBJ
                 (___PSTATE,
                  path,
                  &result,
                  ___RETURN_POS,
                  ___CE(___PATH_CE_SELECT)))
          != ___FIX(___NO_ERR))
        result = e;
      else
        ___release_scmobj (result);
      if (path != path_buf)
        free (path);
    }

  return result;
}



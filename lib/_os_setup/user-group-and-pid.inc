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
#ifdef USE_WIN32

#ifndef USE_NetUserGetInfo

  return ___FIX(___UNIMPL_ERR);

#else

  ___processor_state ___ps = ___PSTATE;
  ___SCMOBJ result = ___FIX(___NO_ERR);
  ___SCMOBJ x;
  LPUSER_INFO_3 pui = NULL;
  DWORD nerr = NERR_Success;
  WCHAR *empty = L"";
  WCHAR *chome = empty;
  WCHAR *cshell = empty;

  ___ps->saved[0] = ui;

#define ___USER_CE_SELECT(latin1,utf8,ucs2,ucs4,wchar,native) ucs2

  if (___FIXNUMP(user))
    {
      /*
       * Windows has no stable UNIX uid lookup in NetUser API.
       */
      result = ___FIX(___UNIMPL_ERR);
      goto done;
    }
  else
    {
      ___UCS_2STRING cuser = 0;
      if ((result = ___SCMOBJ_to_NONNULLUCS_2STRING (___PSA(___ps)
                                                     user,
                                                     &cuser,
                                                     1))
          != ___FIX(___NO_ERR))
        goto done;

      if ((nerr = NetUserGetInfo (NULL,
                                  ___CAST(WCHAR*, cuser),
                                  3,
                                  ___CAST(LPBYTE*, &pui)))
          || pui == NULL)
        {
          result = err_code_from_GetLastError ();
          ___release_string (cuser);
          goto done;
        }

      ___release_string (cuser);

      if ((result = ___NONNULLUCS_2STRING_to_SCMOBJ (___ps,
                                                     ___CAST(___UCS_2STRING,pui->usri3_name),
                                                     &x,
                                                     ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___USER_INFO_NAME, ___release_scmobj (x));

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___USER_INFO_UID, ___FIX(0));

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___USER_INFO_GID, ___FIX(0));

      if (pui->usri3_profile && pui->usri3_profile[0] != 0)
        chome = pui->usri3_profile;
      else if (pui->usri3_home_dir && pui->usri3_home_dir[0] != 0)
        chome = pui->usri3_home_dir;

      if ((result = ___NONNULLUCS_2STRING_to_SCMOBJ (___ps,
                                                     ___CAST(___UCS_2STRING,chome),
                                                     &x,
                                                     ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___USER_INFO_HOME, ___release_scmobj (x));

      cshell = L"cmd.exe";

      if ((result = ___NONNULLUCS_2STRING_to_SCMOBJ (___ps,
                                                     ___CAST(___UCS_2STRING,cshell),
                                                     &x,
                                                     ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___USER_INFO_SHELL, ___release_scmobj (x));

      result = ___ps->saved[0];
    }

 done:
  ___ps->saved[0] = ___VOID; /* prevent space leak */

  if (pui != NULL)
    NetApiBufferFree (pui);

  return result;

#endif

#else

#ifndef USE_getpwnam

  return ___FIX(___UNIMPL_ERR);

#else

  ___processor_state ___ps = ___PSTATE;
  ___SCMOBJ result;
  void *cuser = 0;
  struct passwd *p;
  char *snap_name = 0;
  char *snap_dir = 0;
  char *snap_shell = 0;
  uid_t snap_uid = 0;
  gid_t snap_gid = 0;

  ___ps->saved[0] = ui;

#define ___USER_CE_SELECT(latin1,utf8,ucs2,ucs4,wchar,native) native

  if (___FIXNUMP(user) ||
      (result = ___SCMOBJ_to_NONNULLSTRING (___PSA(___ps)
                                            user,
                                            &cuser,
                                            1,
                                            ___CE(___USER_CE_SELECT),
                   0))
      == ___FIX(___NO_ERR))
    {
      ___SCMOBJ x;

      ___MUTEX_LOCK(os_db_locks.user_info_mut);

      if (___FIXNUMP(user))
        p = getpwuid (___INT(user));
      else
        p = getpwnam (___CAST(___STRING_TYPE(___USER_CE_SELECT),cuser));

      if (p == 0)
        result = err_code_from_errno ();
      else
        {
          snap_uid = p->pw_uid;
          snap_gid = p->pw_gid;
          result = os_db_strdup (p->pw_name, &snap_name);
          if (result == ___FIX(___NO_ERR))
            result = os_db_strdup (p->pw_dir, &snap_dir);
          if (result == ___FIX(___NO_ERR))
            result = os_db_strdup (p->pw_shell, &snap_shell);
        }

      ___MUTEX_UNLOCK(os_db_locks.user_info_mut);

      if (!___FIXNUMP(user))
        ___release_string (cuser);

      if (result != ___FIX(___NO_ERR))
        goto done;

      if ((result = ___NONNULLCHARSTRING_to_SCMOBJ (___ps,
                                                    snap_name,
                                                    &x,
                                                    ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___USER_INFO_NAME, ___release_scmobj (x));

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___USER_INFO_UID, ___FIX(snap_uid));

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___USER_INFO_GID, ___FIX(snap_gid));

      if ((result = ___NONNULLCHARSTRING_to_SCMOBJ (___ps,
                                                    snap_dir,
                                                    &x,
                                                    ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___USER_INFO_HOME, ___release_scmobj (x));

      if ((result = ___NONNULLCHARSTRING_to_SCMOBJ (___ps,
                                                    snap_shell,
                                                    &x,
                                                    ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___USER_INFO_SHELL, ___release_scmobj (x));

      result = ___ps->saved[0];
    }

 done:
  if (snap_shell != 0)
    ___FREE_MEM(snap_shell);
  if (snap_dir != 0)
    ___FREE_MEM(snap_dir);
  if (snap_name != 0)
    ___FREE_MEM(snap_name);

  ___ps->saved[0] = ___VOID; /* prevent space leak */

  return result;

#endif

#endif
}


___SCMOBJ ___os_user_name ___PVOID
{
  ___SCMOBJ e;
  ___SCMOBJ result;

#ifdef USE_getpwnam

  struct passwd *p;
  char *snap_name = 0;

#define ___USER_NAME_CE_SELECT(latin1,utf8,ucs2,ucs4,wchar,native) utf8

  ___MUTEX_LOCK(os_db_locks.user_info_mut);

  if ((p = getpwuid (geteuid ())) == 0)
    e = err_code_from_errno ();
  else
    e = os_db_strdup (p->pw_name, &snap_name);

  ___MUTEX_UNLOCK(os_db_locks.user_info_mut);

  if (e != ___FIX(___NO_ERR))
    result = e;
  else
    {
      if ((e = ___NONNULLSTRING_to_SCMOBJ
                 (___PSTATE,
                  snap_name,
                  &result,
                  ___RETURN_POS,
                  ___CE(___USER_NAME_CE_SELECT)))
          != ___FIX(___NO_ERR))
        result = e;
      else
        ___release_scmobj (result);
    }

  if (snap_name != 0)
    ___FREE_MEM(snap_name);

#else

  ___UCS_2STRING cstr;

#ifdef USE_WIN32

  static ___UCS_2 cvar[] =
  { 'U', 'S', 'E', 'R', 'N', 'A', 'M', 'E', '\0' };

#else

  static ___UCS_2 cvar[] =
  { 'U', 'S', 'E', 'R', '\0' };

#endif

  if ((e = ___getenv_UCS_2 (cvar, &cstr)) != ___FIX(___NO_ERR))
    result = e;
  else
    {
      if ((e = ___UCS_2STRING_to_SCMOBJ (___PSTATE,
                                         cstr,
                                         &result,
                                         ___RETURN_POS))
          != ___FIX(___NO_ERR))
        result = e;
      else
        ___release_scmobj (result);

      if (cstr != 0)
        ___FREE_MEM(cstr);
    }

#endif

  return result;
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Access to group information. */

#define ___GROUP_INFO_NAME    1
#define ___GROUP_INFO_GID     2
#define ___GROUP_INFO_MEMBERS 3

___SCMOBJ ___os_group_info
   ___P((___SCMOBJ gi,
         ___SCMOBJ group),
        (gi,
         group)
___SCMOBJ gi;
___SCMOBJ group;)
{
#ifdef USE_WIN32

#ifndef USE_NetLocalGroupGetInfo

  return ___FIX(___UNIMPL_ERR);

#else

  ___processor_state ___ps = ___PSTATE;
  ___SCMOBJ result = ___FIX(___NO_ERR);
  ___SCMOBJ x;
  LPGROUP_INFO_1 pgi = NULL;
  DWORD nerr = NERR_Success;
  DWORD entriesread = 0;
  DWORD totalentries = 0;
  DWORD_PTR resumeh = 0;
  LOCALGROUP_MEMBERS_INFO_3 *members = NULL;
  ___SCMOBJ lst = ___NUL;
  DWORD i;

  ___ps->saved[0] = gi;

#define ___GROUP_CE_SELECT(latin1,utf8,ucs2,ucs4,wchar,native) ucs2

  if (___FIXNUMP(group))
    {
      /*
       * Windows has no stable UNIX gid lookup in NetLocalGroup API.
       */
      result = ___FIX(___UNIMPL_ERR);
      goto done;
    }
  else
    {
      ___UCS_2STRING cgroup = 0;
      if ((result = ___SCMOBJ_to_NONNULLUCS_2STRING (___PSA(___ps)
                                                     group,
                                                     &cgroup,
                                                     1))
          != ___FIX(___NO_ERR))
        goto done;

      if ((nerr = NetLocalGroupGetInfo (NULL,
                                        ___CAST(WCHAR*, cgroup),
                                        1,
                                        ___CAST(LPBYTE*, &pgi)))
          || pgi == NULL)
        {
          result = err_code_from_GetLastError ();
          ___release_string (cgroup);
          goto done;
        }

      ___release_string (cgroup);

      if ((result = ___NONNULLUCS_2STRING_to_SCMOBJ (___ps,
                                                     ___CAST(___UCS_2STRING,pgi->grpi1_name),
                                                     &x,
                                                     ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___GROUP_INFO_NAME, ___release_scmobj (x));

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___GROUP_INFO_GID, ___FIX(0));

      do
        {
          nerr = NetLocalGroupGetMembers (NULL,
                                          cgroup,
                                          3,
                                          ___CAST(LPBYTE*,&members),
                                          MAX_PREFERRED_LENGTH,
                                          &entriesread,
                                          &totalentries,
                                          &resumeh);

          if (nerr != NERR_Success && nerr != ERROR_MORE_DATA)
            {
              result = err_code_from_GetLastError ();
              goto done;
            }

          if (members != NULL)
            {
              for (i = entriesread; i > 0; i--)
                {
                  LOCALGROUP_MEMBERS_INFO_3 *m = &members[i-1];

                  if ((result = ___UCS_2STRING_to_SCMOBJ (___ps,
                                                          ___CAST(___UCS_2STRING,m->lgrmi3_domainandname),
                                                          &x,
                                                          ___RETURN_POS))
                      != ___FIX(___NO_ERR))
                    {
                      ___release_scmobj (lst);
                      NetApiBufferFree (members);
                      goto done;
                    }

                  result = ___make_pair (___ps, x, lst);

                  ___release_scmobj (x);
                  ___release_scmobj (lst);

                  if (___FIXNUMP(result))
                    {
                      result = ___FIX(___CTOS_HEAP_OVERFLOW_ERR+___RETURN_POS);
                      NetApiBufferFree (members);
                      goto done;
                    }

                  lst = result;
                }

              NetApiBufferFree (members);
            }

        } while (nerr == ERROR_MORE_DATA);

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___GROUP_INFO_MEMBERS, ___release_scmobj (lst));
    }

  result = ___ps->saved[0];

 done:
  ___ps->saved[0] = ___VOID; /* prevent space leak */

  if (pgi != NULL)
    NetApiBufferFree (pgi);

  return result;

#endif

#else

#ifndef USE_getgrnam

  return ___FIX(___UNIMPL_ERR);

#else

  ___processor_state ___ps = ___PSTATE;
  ___SCMOBJ result = ___FIX(___NO_ERR);
  ___SCMOBJ x;
  void *cgroup = 0;
  struct group *g;
  char *snap_name = 0;
  char **snap_mem = 0;
  gid_t snap_gid = 0;

  ___ps->saved[0] = gi;

#define ___GROUP_CE_SELECT(latin1,utf8,ucs2,ucs4,wchar,native) native

  if (___FIXNUMP(group) ||
      (result = ___SCMOBJ_to_NONNULLSTRING (___PSA(___ps)
                                            group,
                                            &cgroup,
                                            1,
                                            ___CE(___GROUP_CE_SELECT),
                                            0))
      == ___FIX(___NO_ERR))
    {
      ___MUTEX_LOCK(os_db_locks.group_info_mut);

      if (___FIXNUMP(group))
        g = getgrgid (___INT(group));
      else
        g = getgrnam (___CAST(___STRING_TYPE(___GROUP_CE_SELECT),cgroup));

      if (g == 0)
        result = err_code_from_errno ();
      else
        {
          snap_gid = g->gr_gid;
          result = os_db_strdup (g->gr_name, &snap_name);
          if (result == ___FIX(___NO_ERR))
            result = os_db_dup_strlist (g->gr_mem, &snap_mem);
        }

      ___MUTEX_UNLOCK(os_db_locks.group_info_mut);

      if (!___FIXNUMP(group))
        ___release_string (cgroup);

      if (result != ___FIX(___NO_ERR))
        goto done;

      if ((result = ___NONNULLCHARSTRING_to_SCMOBJ (___ps,
                                                    snap_name,
                                                    &x,
                                                    ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], 1, ___release_scmobj (x));

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], 2, ___FIX(snap_gid));

      if ((result = ___NONNULLCHARSTRINGLIST_to_SCMOBJ
                      (___ps,
                       snap_mem,
                       &x,
                       ___RETURN_POS))
          != ___FIX(___NO_ERR))
        goto done;

      ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], 3, ___release_scmobj (x));

      result = ___ps->saved[0];
    }

 done:
  os_db_free_strlist (snap_mem);
  if (snap_name != 0)
    ___FREE_MEM(snap_name);

  ___ps->saved[0] = ___VOID; /* prevent space leak */

  return result;

#endif

#endif
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Access to process information. */

___SCMOBJ ___os_getpid ___PVOID
{
#ifndef USE_getpid
#ifndef USE_GetCurrentProcessId

  return ___FIX(0);

#endif
#endif

#ifdef USE_getpid

  return ___FIX(getpid());

#endif

#ifdef USE_GetCurrentProcessId

  return ___FIX(GetCurrentProcessId());

#endif
}


___SCMOBJ ___os_getppid ___PVOID
{
#ifndef USE_getppid

  return ___FIX(0);

#endif

#ifdef USE_getppid

  return ___FIX(getppid());

#endif
}



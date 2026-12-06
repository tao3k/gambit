#ifndef USE_gethostbyname

  return ___FIX(___UNIMPL_ERR);

#endif

#ifdef USE_gethostbyname

  ___processor_state ___ps = ___PSTATE;
  ___SCMOBJ result = ___FIX(___NO_ERR);
  ___SCMOBJ x;
  ___SCMOBJ lst;
  int i;
  struct hostent *he = 0;
  char *chost = 0;

  ___SCMOBJ ___temp; /* needed by the ___U8VECTORP and ___U16VECTORP macros */

  ___ps->context->saved[0] = hi;

  errno = 0; /* in case the h_errno ends up being NETDB_SUCCESS
              * incorrectly which will be treated as NETDB_INTERNAL
              * (see err_code_from_h_errno)
              */

#ifdef USE_gethostbyaddr

  if (___U8VECTORP(host))
    {
      struct in_addr ia;

      if ((result = ___SCMOBJ_to_in_addr (host, &ia, 1)) != ___FIX(___NO_ERR))
        goto done;

      he = gethostbyaddr (___CAST(char*,&ia), 4, AF_INET);
    }
#ifdef USE_IPV6
  else if (___U16VECTORP(host))
    {
      struct in6_addr ia;

      if ((result = ___SCMOBJ_to_in6_addr (host, &ia, 1)) != ___FIX(___NO_ERR))
        goto done;

      he = gethostbyaddr (___CAST(char*,&ia), 16, AF_INET6);
    }
#endif
  else

#endif

    {
      /*
       * Convert the Scheme string to a C "char*" string.  If an
       * invalid character is seen then return an error.
       */

      if ((result = ___SCMOBJ_to_NONNULLCHARSTRING (___PSA(___ps)
                                                    host,
                                                    &chost, 1))
          != ___FIX(___NO_ERR))
        goto done;

#ifdef USE_inet_pton

      {
        struct in_addr ia;

        if (inet_pton (AF_INET, chost, &ia) == 1)
          he = gethostbyaddr (___CAST(char*,&ia), 4, AF_INET);
      }

#ifdef USE_IPV6

      if (he == 0)
        {
          struct in6_addr ia;

          if (inet_pton (AF_INET6, chost, &ia) == 1)
            he = gethostbyaddr (___CAST(char*,&ia), 16, AF_INET6);
        }

#endif

      if (he == 0)

#endif

        {
          he = gethostbyname (chost);
        }
    }

  if (he == 0)
    {
#ifdef USE_POSIX
      result = err_code_from_h_errno ();
#endif

#ifdef USE_WIN32
      result = err_code_from_WSAGetLastError ();
#endif
    }

  ___release_string (chost);

  if (result != ___FIX(___NO_ERR))
    goto done;

  /* convert h_name to string */

  if ((result = ___CHARSTRING_to_SCMOBJ (___ps,
                                         ___CAST(char*,he->h_name),
                                         &x,
                                         ___RETURN_POS))
      != ___FIX(___NO_ERR))
    goto done;

  ___FIELD(STRUCTURE,___ps->context->saved[0],___HOST_INFO_NAME) =
    ___release_scmobj (x);

  /* convert h_aliases to strings */

  i = 0;
  while (___os_load_unaligned_cptr (he->h_aliases, i) != 0)
    i++;

  lst = ___NUL;
  while (i-- > 0)
    {
      if ((result = ___CHARSTRING_to_SCMOBJ (___ps,
                                             ___os_load_unaligned_cptr (he->h_aliases, i),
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

  ___FIELD(STRUCTURE,___ps->context->saved[0],___HOST_INFO_ALIASES) =
    ___release_scmobj (lst);

  /* convert h_addr_list to u8/u16vectors */

  i = 0;
  while (___os_load_unaligned_cptr (he->h_addr_list, i) != 0)
    i++;

  lst = ___NUL;
  while (i-- > 0)
    {
      char *raw_addr = ___os_load_unaligned_cptr (he->h_addr_list, i);
      switch (he->h_addrtype)
        {
        case AF_INET:
          {
            struct in_addr ia_aligned;
            memcpy (&ia_aligned, raw_addr, sizeof (ia_aligned));
            x = ___in_addr_to_SCMOBJ
                  (&ia_aligned,
                   ___RETURN_POS);
            break;
          }

#ifdef USE_IPV6
        case AF_INET6:
          {
            struct in6_addr ia6_aligned;
            memcpy (&ia6_aligned, raw_addr, sizeof (ia6_aligned));
            x = ___in6_addr_to_SCMOBJ
                  (&ia6_aligned,
                   ___RETURN_POS);
            break;
          }

#endif

        default:
          continue; /* ignore unknown address families */
        }

      if (___FIXNUMP(x))
        {
          ___release_scmobj (lst);
          result = x;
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

  ___FIELD(STRUCTURE,___ps->context->saved[0],___HOST_INFO_ADDRESSES) =
    ___release_scmobj (lst);

  /* guarantee that at least one address is returned */

  if (lst == ___NUL)
    result = ___FIX(___H_ERRNO_ERR(NO_ADDRESS));
  else
    result = ___ps->context->saved[0];

 done:
  ___ps->context->saved[0] = ___VOID; /* prevent space leak */

  return result;

#endif
}


___SCMOBJ ___os_host_name ___PVOID
{
#ifndef USE_gethostname

  return ___FIX(___UNIMPL_ERR);

#endif

#ifdef USE_gethostname

#define HOSTNAME_MAX_LEN 1024

  ___SCMOBJ e;
  ___SCMOBJ result;
  char name[HOSTNAME_MAX_LEN];

  if (gethostname (name, HOSTNAME_MAX_LEN) < 0)
    return err_code_from_errno ();

  if ((e = ___NONNULLCHARSTRING_to_SCMOBJ (___PSTATE,
                                           name,
                                           &result,
                                           ___RETURN_POS))
      != ___FIX(___NO_ERR))
    return e;

  return ___release_scmobj (result);

#endif
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Access to service information. */

#define ___SERVICE_INFO_NAME        1
#define ___SERVICE_INFO_ALIASES     2
#define ___SERVICE_INFO_PORT_NUMBER 3
#define ___SERVICE_INFO_PROTOCOL    4

___SCMOBJ ___os_service_info
   ___P((___SCMOBJ si,
         ___SCMOBJ service,
         ___SCMOBJ protocol),
        (si,
         service,
         protocol)
___SCMOBJ si;
___SCMOBJ service;
___SCMOBJ protocol;)
{
#ifndef USE_getservbyname

  return ___FIX(___UNIMPL_ERR);

#endif

#ifdef USE_getservbyname

  ___processor_state ___ps = ___PSTATE;
  ___SCMOBJ result = ___FIX(___NO_ERR);
  ___SCMOBJ x;
  ___SCMOBJ lst;
  int i;
  struct servent *se;
  char *cservice;
  char *cprotocol;

  ___SCMOBJ ___temp; /* needed by the ___U8VECTORP and ___U16VECTORP macros */

  ___ps->context->saved[0] = si;

  /*
   * Convert the Scheme string to a C "char*" string.  If an invalid
   * character is seen then return an error.
   */

  if (!___FIXNUMP(service))
    if ((result = ___SCMOBJ_to_NONNULLCHARSTRING (___PSA(___ps)
                                                  service,
                                                  &cservice,
                                                  1))
        != ___FIX(___NO_ERR))
      goto done;

  if ((result = ___SCMOBJ_to_CHARSTRING (___PSA(___ps)
                                         protocol,
                                         &cprotocol,
                                         2))
      != ___FIX(___NO_ERR))
    {
      if (!___FIXNUMP(service))
        ___release_string (cservice);
      goto done;
    }

#ifdef USE_POSIX

  errno = 0; /* in case the h_errno ends up being NETDB_SUCCESS
              * incorrectly which will be treated as NETDB_INTERNAL
              * (see err_code_from_h_errno)
              */

#endif

  if (___FIXNUMP(service))
    se = getservbyport (htons (___INT(service)), cprotocol);
  else
    se = getservbyname (cservice, cprotocol);

  if (se == 0)
    {
#ifdef USE_POSIX

      result = err_code_from_h_errno ();

#endif

#ifdef USE_WIN32

      result = err_code_from_WSAGetLastError ();

#endif
    }

  if (cprotocol != 0)
    ___release_string (cprotocol);

  if (!___FIXNUMP(service))
    ___release_string (cservice);

  if (result != ___FIX(___NO_ERR))
    goto done;

  /* convert s_name to string */

  if ((result = ___CHARSTRING_to_SCMOBJ (___ps,
                                         se->s_name,
                                         &x,
                                         ___RETURN_POS))
      != ___FIX(___NO_ERR))
    goto done;

  ___FIELD(STRUCTURE,___ps->context->saved[0],___SERVICE_INFO_NAME) =
    ___release_scmobj (x);

  /* convert s_aliases to strings */

  i = 0;
  while (___os_load_unaligned_cptr (se->s_aliases, i) != 0)
    i++;

  lst = ___NUL;
  while (i-- > 0)
    {
      if ((result = ___CHARSTRING_to_SCMOBJ (___ps,
                                             ___os_load_unaligned_cptr (se->s_aliases, i),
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

  ___FIELD(STRUCTURE,___ps->context->saved[0],___SERVICE_INFO_ALIASES) =
    ___release_scmobj (lst);

  /* convert s_port to integer */

  ___FIELD(STRUCTURE,___ps->context->saved[0],___SERVICE_INFO_PORT_NUMBER) =
    ___FIX(ntohs (se->s_port));

  /* convert s_name to string */

  if ((result = ___CHARSTRING_to_SCMOBJ (___ps,
                                         se->s_proto,
                                         &x,
                                         ___RETURN_POS))
      != ___FIX(___NO_ERR))
    goto done;

  ___FIELD(STRUCTURE,___ps->context->saved[0],___SERVICE_INFO_PROTOCOL) =
    ___release_scmobj (x);

  result = ___ps->context->saved[0];

 done:
  ___ps->context->saved[0] = ___VOID; /* prevent space leak */

  return result;

#endif
}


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

  ___ps->context->saved[0] = pi;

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

  if (!___FIXNUMP(protocol))
    ___release_string (cprotocol);

  if (result != ___FIX(___NO_ERR))
    goto done;

  /* convert p_name to string */

  if ((result = ___CHARSTRING_to_SCMOBJ (___ps,
                                         pe->p_name,
                                         &x,
                                         ___RETURN_POS))
      != ___FIX(___NO_ERR))
    goto done;

  ___FIELD(STRUCTURE,___ps->context->saved[0],___PROTOCOL_INFO_NAME) =
    ___release_scmobj (x);

  /* convert p_aliases to strings */

  i = 0;
  while (___os_load_unaligned_cptr (pe->p_aliases, i) != 0)
    i++;

  lst = ___NUL;
  while (i-- > 0)
    {
      if ((result = ___CHARSTRING_to_SCMOBJ (___ps,
                                             ___os_load_unaligned_cptr (pe->p_aliases, i),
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

  ___FIELD(STRUCTURE,___ps->context->saved[0],___PROTOCOL_INFO_ALIASES) =
    ___release_scmobj (lst);

  /* convert p_proto to integer */

  ___FIELD(STRUCTURE,___ps->context->saved[0],___PROTOCOL_INFO_NUMBER) =
    ___FIX(pe->p_proto);

  result = ___ps->context->saved[0];

 done:
  ___ps->context->saved[0] = ___VOID; /* prevent space leak */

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


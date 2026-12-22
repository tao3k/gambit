/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Access to host information. */

#ifdef USE_getaddrinfo

___HIDDEN int ai_flags_decode
   ___P((int flags),
        (flags)
int flags;)
{
  int ai_flags = 0;

#ifdef AI_PASSIVE
  if (flags & 1)
    ai_flags |= AI_PASSIVE;
#endif

#ifdef AI_CANONNAME
  if (flags & 2)
    ai_flags |= AI_CANONNAME;
#endif

#ifdef AI_NUMERICHOST
  if (flags & 4)
    ai_flags |= AI_NUMERICHOST;
#endif

#ifdef AI_NUMERICSERV
  if (flags & 8)
    ai_flags |= AI_NUMERICSERV;
#endif

#ifdef AI_ALL
  if (flags & 16)
    ai_flags |= AI_ALL;
#endif

#ifdef AI_ADDRCONFIG
  if (flags & 32)
    ai_flags |= AI_ADDRCONFIG;
#endif

#ifdef AI_V4MAPPED
  if (flags & 64)
    ai_flags |= AI_V4MAPPED;
#endif

  return ai_flags;
}

#endif


#define ___ADDRESS_INFO_SIZE 5
#define ___ADDRESS_INFO_FAMILY      1
#define ___ADDRESS_INFO_SOCKET_TYPE 2
#define ___ADDRESS_INFO_PROTOCOL    3
#define ___ADDRESS_INFO_SOCKET_INFO 4

#define ___ADDRESS_INFO_FAMILY_FIELD(ai) \
___FIELD(STRUCTURE,ai,___ADDRESS_INFO_FAMILY)

#define ___ADDRESS_INFO_SOCKET_TYPE_FIELD(ai) \
___FIELD(STRUCTURE,ai,___ADDRESS_INFO_SOCKET_TYPE)

#define ___ADDRESS_INFO_PROTOCOL_FIELD(ai) \
___FIELD(STRUCTURE,ai,___ADDRESS_INFO_PROTOCOL)

#define ___ADDRESS_INFO_SOCKET_INFO_FIELD(ai) \
___FIELD(STRUCTURE,ai,___ADDRESS_INFO_SOCKET_INFO)


___SCMOBJ ___os_address_infos
   ___P((___SCMOBJ host,
         ___SCMOBJ serv,
         ___SCMOBJ flags,
         ___SCMOBJ family,
         ___SCMOBJ socktype,
         ___SCMOBJ protocol),
        (host,
         serv,
         flags,
         family,
         socktype,
         protocol)
___SCMOBJ host;
___SCMOBJ serv;
___SCMOBJ flags;
___SCMOBJ family;
___SCMOBJ socktype;
___SCMOBJ protocol;)
{
#ifndef USE_getaddrinfo

  return ___FIX(___UNIMPL_ERR);

#endif

#ifdef USE_getaddrinfo

  ___SCMOBJ e;
  ___SCMOBJ info;
  ___SCMOBJ lst;
  ___SCMOBJ tail;
  ___SCMOBJ x;
  ___SCMOBJ p;
  int i;
  char *chost = 0;
  char *cserv = 0;

  struct addrinfo hints, *res, *res0;
  int code;

  if ((e = ___SCMOBJ_to_CHARSTRING (___PSA(___PSTATE) host, &chost, 1))
      != ___FIX(___NO_ERR))
    return e;

  if ((e = ___SCMOBJ_to_CHARSTRING (___PSA(___PSTATE) serv, &cserv, 2))
      != ___FIX(___NO_ERR))
    {
      ___release_string (chost);
      return e;
    }

  memset (&hints, 0, sizeof (hints));

  hints.ai_flags    = ai_flags_decode (___INT(flags));
  hints.ai_family   = network_family_decode (___INT(family));
  hints.ai_socktype = network_socktype_decode (___INT(socktype));
  hints.ai_protocol = network_protocol_decode (___INT(protocol));

  code = getaddrinfo (chost, cserv, &hints, &res0);

  if (code != 0)
    {
      e = err_code_from_gai_code (code);
      ___release_string (chost);
      ___release_string (cserv);
      return e;
    }

  lst = ___NUL;
  tail = ___FAL;

  for (res = res0; res != NULL; res = res->ai_next)
    {
      x = ___sockaddr_to_SCMOBJ (res->ai_addr,
                                 res->ai_addrlen,
                                 ___RETURN_POS);

      if (___FIXNUMP(x))
        {
          ___release_scmobj (lst);
          freeaddrinfo (res0);
          return x;
        }

      if (x != ___FAL)
        {
          ___processor_state ___ps = ___PSTATE;

          info = ___alloc_scmobj (___ps, ___sSTRUCTURE, ___ADDRESS_INFO_SIZE<<___LWS);

          if (___FIXNUMP(info))
            {
              ___release_scmobj (x);
              ___release_scmobj (lst);
              freeaddrinfo (res0);
              return ___FIX(___CTOS_HEAP_OVERFLOW_ERR+___RETURN_POS);
            }

          ___FIELD(STRUCTURE, info, 0) = ___FAL;
          ___ADDRESS_INFO_FAMILY_FIELD(info) =
            network_family_encode (res->ai_family);
          ___ADDRESS_INFO_SOCKET_TYPE_FIELD(info) =
            network_socktype_encode (res->ai_socktype);
          ___ADDRESS_INFO_PROTOCOL_FIELD(info) =
            network_protocol_encode (res->ai_protocol);
          ___ADDRESS_INFO_SOCKET_INFO_FIELD(info) = x;

          ___release_scmobj (x);

          p = ___make_pair (___ps, info, ___NUL);

          ___release_scmobj (info);

          if (___FIXNUMP(p))
            {
              ___release_scmobj (lst);
              freeaddrinfo (res0);
              return ___FIX(___CTOS_HEAP_OVERFLOW_ERR+___RETURN_POS);
            }

          if (lst == ___NUL)
            lst = p;
          else
            ___SETCDR(tail,p);

          tail = p;
        }
    }

  freeaddrinfo (res0);

  ___release_string (chost);
  ___release_string (cserv);

  return ___release_scmobj (lst);

#endif
}


#define ___HOST_INFO_NAME      1
#define ___HOST_INFO_ALIASES   2
#define ___HOST_INFO_ADDRESSES 3

___SCMOBJ ___os_host_info
   ___P((___SCMOBJ hi,
         ___SCMOBJ host),
        (hi,
         host)
___SCMOBJ hi;
___SCMOBJ host;)
{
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
  char *snap_name = 0;
  char **snap_aliases = 0;
  unsigned char *snap_addrs = 0;
  int snap_addrtype = 0;
  int snap_addrlen = 0;
  int snap_naddrs = 0;

  ___SCMOBJ ___temp; /* needed by the ___U8VECTORP and ___U16VECTORP macros */

  ___ps->saved[0] = hi;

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

      ___MUTEX_LOCK(os_db_locks.host_info_mut);
      he = gethostbyaddr (___CAST(char*,&ia), 4, AF_INET);
    }
#ifdef USE_IPV6
  else if (___U16VECTORP(host))
    {
      struct in6_addr ia;

      if ((result = ___SCMOBJ_to_in6_addr (host, &ia, 1)) != ___FIX(___NO_ERR))
        goto done;

      ___MUTEX_LOCK(os_db_locks.host_info_mut);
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

      ___MUTEX_LOCK(os_db_locks.host_info_mut);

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
  else
    {
      result = os_db_strdup (___CAST(char*, he->h_name), &snap_name);
      if (result == ___FIX(___NO_ERR))
        result = os_db_dup_strlist (he->h_aliases, &snap_aliases);
      if (result == ___FIX(___NO_ERR))
        {
          snap_addrtype = he->h_addrtype;
          if (snap_addrtype == AF_INET)
            snap_addrlen = ___CAST(int, sizeof (struct in_addr));
#ifdef USE_IPV6
          else if (snap_addrtype == AF_INET6)
            snap_addrlen = ___CAST(int, sizeof (struct in6_addr));
#endif
          else
            snap_addrlen = 0;

          if (snap_addrlen > 0 && he->h_addr_list != 0)
            {
              while (___os_load_unaligned_cptr (he->h_addr_list, snap_naddrs) != 0)
                snap_naddrs++;
              if (snap_naddrs > 0)
                {
                  snap_addrs = ___CAST(unsigned char*,
                                       ___ALLOC_MEM(___CAST(___SIZE_T, snap_naddrs) *
                                                    ___CAST(___SIZE_T, snap_addrlen)));
                  if (snap_addrs == 0)
                    result = ___FIX(___CTOS_HEAP_OVERFLOW_ERR+___RETURN_POS);
                  else
                    {
                      for (i = 0; i < snap_naddrs; i++)
                        memcpy (snap_addrs + ___CAST(___SIZE_T, i) * ___CAST(___SIZE_T, snap_addrlen),
                                ___os_load_unaligned_cptr (he->h_addr_list, i),
                                ___CAST(___SIZE_T, snap_addrlen));
                    }
                }
            }
        }
    }

  ___MUTEX_UNLOCK(os_db_locks.host_info_mut);

  if (chost != 0)
    ___release_string (chost);

  if (result != ___FIX(___NO_ERR))
    goto done;

  /* convert h_name to string */

  if ((result = ___CHARSTRING_to_SCMOBJ (___ps,
                                         snap_name,
                                         &x,
                                         ___RETURN_POS))
      != ___FIX(___NO_ERR))
    goto done;

  ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___HOST_INFO_NAME, ___release_scmobj (x));

  /* convert h_aliases to strings */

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

  ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___HOST_INFO_ALIASES, ___release_scmobj (lst));

  /* convert h_addr_list to u8/u16vectors */

  i = snap_naddrs;
  lst = ___NUL;
  while (i-- > 0)
    {
      unsigned char *addr_ptr =
        snap_addrs + ___CAST(___SIZE_T, i) * ___CAST(___SIZE_T, snap_addrlen);

      switch (snap_addrtype)
        {
        case AF_INET:
          {
            struct in_addr addr4;
            memcpy (&addr4, addr_ptr, sizeof (addr4));
            x = ___in_addr_to_SCMOBJ (&addr4, ___RETURN_POS);
            break;
          }

#ifdef USE_IPV6
        case AF_INET6:
          {
            struct in6_addr addr6;
            memcpy (&addr6, addr_ptr, sizeof (addr6));
            x = ___in6_addr_to_SCMOBJ (&addr6, ___RETURN_POS);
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

  ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___HOST_INFO_ADDRESSES, ___release_scmobj (lst));

  /* guarantee that at least one address is returned */

  if (lst == ___NUL)
    result = ___FIX(___H_ERRNO_ERR(NO_ADDRESS));
  else
    result = ___ps->saved[0];

 done:
  if (snap_addrs != 0)
    ___FREE_MEM(snap_addrs);
  os_db_free_strlist (snap_aliases);
  if (snap_name != 0)
    ___FREE_MEM(snap_name);

  ___ps->saved[0] = ___VOID; /* prevent space leak */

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
  char *snap_name = 0;
  char **snap_aliases = 0;
  char *snap_proto = 0;
  int snap_port = 0;

  ___SCMOBJ ___temp; /* needed by the ___U8VECTORP and ___U16VECTORP macros */

  ___ps->saved[0] = si;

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

  ___MUTEX_LOCK(os_db_locks.service_info_mut);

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
  else
    {
      snap_port = ntohs (se->s_port);
      result = os_db_strdup (se->s_name, &snap_name);
      if (result == ___FIX(___NO_ERR))
        result = os_db_dup_strlist (se->s_aliases, &snap_aliases);
      if (result == ___FIX(___NO_ERR))
        result = os_db_strdup (se->s_proto, &snap_proto);
    }

  ___MUTEX_UNLOCK(os_db_locks.service_info_mut);

  if (cprotocol != 0)
    ___release_string (cprotocol);

  if (!___FIXNUMP(service))
    ___release_string (cservice);

  if (result != ___FIX(___NO_ERR))
    goto done;

  /* convert s_name to string */

  if ((result = ___CHARSTRING_to_SCMOBJ (___ps,
                                         snap_name,
                                         &x,
                                         ___RETURN_POS))
      != ___FIX(___NO_ERR))
    goto done;

  ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___SERVICE_INFO_NAME, ___release_scmobj (x));

  /* convert s_aliases to strings */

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

  ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___SERVICE_INFO_ALIASES, ___release_scmobj (lst));

  /* convert s_port to integer */

  ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___SERVICE_INFO_PORT_NUMBER, ___FIX(snap_port));

  /* convert s_proto to string */

  if ((result = ___CHARSTRING_to_SCMOBJ (___ps,
                                         snap_proto,
                                         &x,
                                         ___RETURN_POS))
      != ___FIX(___NO_ERR))
    goto done;

  ___OS_SET_STRUCT_FIELD(___ps, ___ps->saved[0], ___SERVICE_INFO_PROTOCOL, ___release_scmobj (x));

  result = ___ps->saved[0];

 done:
  if (snap_proto != 0)
    ___FREE_MEM(snap_proto);
  os_db_free_strlist (snap_aliases);
  if (snap_name != 0)
    ___FREE_MEM(snap_name);

  ___ps->saved[0] = ___VOID; /* prevent space leak */

  return result;

#endif
}



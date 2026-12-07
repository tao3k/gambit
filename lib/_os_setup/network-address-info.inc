#ifdef USE_NETWORKING


___HIDDEN int network_family_decode
   ___P((int family),
        (family)
int family;)
{
  switch (family)
    {
#ifdef PF_INET
    case -1:
      return PF_INET;
#endif

#ifdef PF_INET6
    case -2:
      return PF_INET6;
#endif
    }

  return 0;
}


___HIDDEN ___SCMOBJ network_family_encode
   ___P((int family),
        (family)
int family;)
{
  switch (family)
    {
#ifdef PF_INET
    case PF_INET:
      return ___FIX(-1);
#endif

#ifdef PF_INET6
    case PF_INET6:
      return ___FIX(-2);
#endif
    }

  return ___FIX(family);
}


___HIDDEN int network_socktype_decode
   ___P((int socktype),
        (socktype)
int socktype;)
{
  switch (socktype)
    {
#ifdef SOCK_STREAM
    case -1:
      return SOCK_STREAM;
#endif

#ifdef SOCK_DGRAM
    case -2:
      return SOCK_DGRAM;
#endif

#ifdef SOCK_RAW
    case -3:
      return SOCK_RAW;
#endif
    }

  return 0;
}


___HIDDEN ___SCMOBJ network_socktype_encode
   ___P((int socktype),
        (socktype)
int socktype;)
{
  switch (socktype)
    {
#ifdef SOCK_STREAM
    case SOCK_STREAM:
      return ___FIX(-1);
#endif

#ifdef SOCK_DGRAM
    case SOCK_DGRAM:
      return ___FIX(-2);
#endif

#ifdef SOCK_RAW
    case SOCK_RAW:
      return ___FIX(-3);
#endif
    }

  return ___FIX(socktype);
}


___HIDDEN int network_protocol_decode
   ___P((int protocol),
        (protocol)
int protocol;)
{
  switch (protocol)
    {
#ifdef IPPROTO_UDP
    case -1:
      return IPPROTO_UDP;
#endif

#ifdef IPPROTO_TCP
    case -2:
      return IPPROTO_TCP;
#endif
    }

  return 0;
}


___HIDDEN ___SCMOBJ network_protocol_encode
   ___P((int protocol),
        (protocol)
int protocol;)
{
  switch (protocol)
    {
#ifdef IPPROTO_UDP
    case IPPROTO_UDP:
      return ___FIX(-1);
#endif

#ifdef IPPROTO_TCP
    case IPPROTO_TCP:
      return ___FIX(-2);
#endif
    }

  return ___FIX(protocol);
}


___SCMOBJ ___SCMOBJ_to_in_addr
   ___P((___SCMOBJ addr,
         struct in_addr *ia,
         int arg_num),
        (addr,
         ia,
         arg_num)
___SCMOBJ addr;
struct in_addr *ia;
int arg_num;)
{
  if (addr == ___FAL)
    ia->s_addr = htonl (INADDR_ANY); /* wildcard address */
  else
    {
      ___SCMOBJ ___temp; /* needed by the ___U8VECTORP macro */
      if ((!___U8VECTORP(addr)) || ___U8VECTORLENGTH(addr) != ___FIX(4))
        return ___FIX(___STOC_STRUCT_ERR+arg_num);
      ia->s_addr = htonl ((___INT(___U8VECTORREF(addr,___FIX(0)))<<24) +
                          (___INT(___U8VECTORREF(addr,___FIX(1)))<<16) +
                          (___INT(___U8VECTORREF(addr,___FIX(2)))<<8) +
                          ___INT(___U8VECTORREF(addr,___FIX(3))));
    }

  return ___FIX(___NO_ERR);
}


___SCMOBJ ___in_addr_to_SCMOBJ
   ___P((struct in_addr *ia,
         int arg_num),
        (ia,
         arg_num)
struct in_addr *ia;
int arg_num;)
{
  ___U32 a;
  ___SCMOBJ result;

  a = ntohl (ia->s_addr);

  if (a == INADDR_ANY)
    result = ___FAL; /* wildcard address */
  else
    {
      result = ___alloc_scmobj (___PSTATE, ___sU8VECTOR, 4);

      if (___FIXNUMP(result))
        return ___FIX(___CTOS_HEAP_OVERFLOW_ERR+arg_num);

      ___U8VECTORSET(result,___FIX(0),___FIX((a>>24) & 0xff))
      ___U8VECTORSET(result,___FIX(1),___FIX((a>>16) & 0xff))
      ___U8VECTORSET(result,___FIX(2),___FIX((a>>8)  & 0xff))
      ___U8VECTORSET(result,___FIX(3),___FIX(a       & 0xff))
    }

  return result;
}


___BOOL ___in_addr_equal
   ___P((struct in_addr *ia1,
         struct in_addr *ia2),
        (ia1,
         ia2)
struct in_addr *ia1;
struct in_addr *ia2;)
{
  return ntohl (ia1->s_addr) == ntohl (ia2->s_addr);
}


#ifdef USE_IPV6

___SCMOBJ ___SCMOBJ_to_in6_addr
   ___P((___SCMOBJ addr,
         struct in6_addr *ia,
         int arg_num),
        (addr,
         ia,
         arg_num)
___SCMOBJ addr;
struct in6_addr *ia;
int arg_num;)
{
  int i;

  if (addr == ___FAL)
    {
      /* wildcard address */

      for (i=0; i<8; i++)
        {
          ia->s6_addr[i<<1] = 0;
          ia->s6_addr[(i<<1)+1] = 0;
        }
    }
  else
    {
      ___SCMOBJ ___temp; /* needed by the ___U16VECTORP macro */
      if ((!___U16VECTORP(addr)) || ___U16VECTORLENGTH(addr) != ___FIX(8))
        return ___FIX(___STOC_STRUCT_ERR+arg_num);
      for (i=0; i<8; i++)
        {
          ___U16 x = ___INT(___U16VECTORREF(addr,___FIX(i)));
          ia->s6_addr[i<<1] = (x>>8) & 0xff;
          ia->s6_addr[(i<<1)+1] = x & 0xff;
        }
    }

  return ___FIX(___NO_ERR);
}


___SCMOBJ ___in6_addr_to_SCMOBJ
   ___P((struct in6_addr *ia,
         int arg_num),
        (ia,
         arg_num)
struct in6_addr *ia;
int arg_num;)
{
  int i;
  ___SCMOBJ result;

  for (i=0; i<16; i++)
    if (ia->s6_addr[i] != 0)
      break;

  if (i == 16)
    result = ___FAL; /* wildcard address */
  else
    {
      result = ___alloc_scmobj (___PSTATE, ___sU16VECTOR, 8<<1);

      if (___FIXNUMP(result))
        return ___FIX(___CTOS_HEAP_OVERFLOW_ERR+arg_num);

      for (i=0; i<8; i++)
        ___U16VECTORSET
          (result,
           ___FIX(i),
           ___FIX((___CAST(___U16,ia->s6_addr[i<<1])<<8) +
                  ia->s6_addr[(i<<1)+1]))
    }

  return result;
}


___BOOL ___in6_addr_equal
   ___P((struct in6_addr *ia1,
         struct in6_addr *ia2),
        (ia1,
         ia2)
struct in6_addr *ia1;
struct in6_addr *ia2;)
{
  int i;

  for (i=0; i<16; i++)
    if (ia1->s6_addr[i] != ia2->s6_addr[i])
      return 0;

  return 1;
}


#endif


___SCMOBJ ___SCMOBJ_to_sockaddr
   ___P((___SCMOBJ addr,
         ___SCMOBJ port_num,
         struct sockaddr *sa,
         SOCKET_LEN_TYPE *salen,
         int arg_num),
        (addr,
         port_num,
         sa,
         salen,
         arg_num)
___SCMOBJ addr;
___SCMOBJ port_num;
struct sockaddr *sa;
SOCKET_LEN_TYPE *salen;
int arg_num;)
{
  ___SCMOBJ result;
  ___SCMOBJ ___temp; /* needed by the ___U8VECTORP and ___U16VECTORP macros */
  int port = 0;

  if (port_num != ___FAL)
    port = ___INT(port_num);

  if (addr == ___FAL || ___U8VECTORP(addr))
    {
      struct sockaddr_in *sa_in = ___CAST(struct sockaddr_in*,sa);
      *salen = sizeof (*sa_in);
      memset (sa_in, 0, sizeof (*sa_in));
      sa->sa_family = AF_INET;
      sa_in->sin_port = htons (port);
      result = ___SCMOBJ_to_in_addr (addr, &sa_in->sin_addr, arg_num);
    }
#ifdef USE_IPV6
  else if (___U16VECTORP(addr))
    {
      struct sockaddr_in6 *sa_in6 = ___CAST(struct sockaddr_in6*,sa);
      *salen = sizeof (*sa_in6);
      memset (sa_in6, 0, sizeof (*sa_in6));
      sa->sa_family = AF_INET6;
      sa_in6->sin6_port = htons (port);
      result = ___SCMOBJ_to_in6_addr (addr, &sa_in6->sin6_addr, arg_num);
    }
#endif
  else
    result = ___FIX(___STOC_STRUCT_ERR+arg_num);

  return result;
}


#define ___SOCKET_INFO_SIZE 4
#define ___SOCKET_INFO_FAMILY      1
#define ___SOCKET_INFO_PORT_NUMBER 2
#define ___SOCKET_INFO_ADDRESS     3

#define ___SOCKET_INFO_FAMILY_FIELD(si) \
___FIELD(STRUCTURE,si,___SOCKET_INFO_FAMILY)

#define ___SOCKET_INFO_PORT_NUMBER_FIELD(si) \
___FIELD(STRUCTURE,si,___SOCKET_INFO_PORT_NUMBER)

#define ___SOCKET_INFO_ADDRESS_FIELD(si) \
___FIELD(STRUCTURE,si,___SOCKET_INFO_ADDRESS)


___SCMOBJ ___sockaddr_to_SCMOBJ
   ___P((struct sockaddr *sa,
         SOCKET_LEN_TYPE salen,
         int arg_num),
        (sa,
         salen,
         arg_num)
struct sockaddr *sa;
SOCKET_LEN_TYPE salen;
int arg_num;)
{
  ___SCMOBJ result;

  result = ___alloc_scmobj (___PSTATE, ___sSTRUCTURE, ___SOCKET_INFO_SIZE<<___LWS);

  if (___FIXNUMP(result))
    return ___FIX(___CTOS_HEAP_OVERFLOW_ERR+arg_num);

  /* guard against dangling references (including structure type slot 0) */
  ___FIELD(STRUCTURE,result,0) = ___FAL;
  ___SOCKET_INFO_FAMILY_FIELD(result) = ___FAL;
  ___SOCKET_INFO_PORT_NUMBER_FIELD(result) = ___FAL;
  ___SOCKET_INFO_ADDRESS_FIELD(result) = ___FAL;

  if (salen == sizeof (struct sockaddr_in))
    {
      struct sockaddr_in *sa_in = ___CAST(struct sockaddr_in*,sa);
      ___SCMOBJ addr = ___in_addr_to_SCMOBJ (&sa_in->sin_addr, arg_num);

      if (___FIXNUMP(addr))
        {
          ___release_scmobj (result);
          return addr;
        }

      ___SOCKET_INFO_FAMILY_FIELD(result) =
        network_family_encode (sa_in->sin_family);
      ___SOCKET_INFO_PORT_NUMBER_FIELD(result) =
        ___FIX(ntohs (sa_in->sin_port));
      ___SOCKET_INFO_ADDRESS_FIELD(result) = addr;
      ___release_scmobj (addr);
    }
#ifdef USE_IPV6
  else if (salen == sizeof (struct sockaddr_in6))
    {
      struct sockaddr_in6 *sa_in6 = ___CAST(struct sockaddr_in6*,sa);
      ___SCMOBJ addr = ___in6_addr_to_SCMOBJ (&sa_in6->sin6_addr, arg_num);

      if (___FIXNUMP(addr))
        {
          ___release_scmobj (result);
          return addr;
        }

      ___SOCKET_INFO_FAMILY_FIELD(result) =
        network_family_encode (sa_in6->sin6_family);
      ___SOCKET_INFO_PORT_NUMBER_FIELD(result) =
        ___FIX(ntohs (sa_in6->sin6_port));
      ___SOCKET_INFO_ADDRESS_FIELD(result) = addr;
      ___release_scmobj (addr);
    }
#endif
  else
    {
      ___release_scmobj (result);
      result = ___FIX(___CTOS_STRUCT_ERR+arg_num);
    }

  return result;
}


___BOOL sockaddr_equal
   ___P((struct sockaddr *sa1,
         SOCKET_LEN_TYPE salen1,
         struct sockaddr *sa2,
         SOCKET_LEN_TYPE salen2),
        (sa1,
         salen1,
         sa2,
         salen2)
struct sockaddr *sa1;
SOCKET_LEN_TYPE salen1;
struct sockaddr *sa2;
SOCKET_LEN_TYPE salen2;)
{
  if (salen1 == salen2)
    {
      if (salen1 == sizeof (struct sockaddr_in))
        {
          struct sockaddr_in *sa1_in = ___CAST(struct sockaddr_in*,sa1);
          struct sockaddr_in *sa2_in = ___CAST(struct sockaddr_in*,sa2);

          return (sa1_in->sin_family == sa2_in->sin_family) &&
                 (ntohs (sa1_in->sin_port) == ntohs (sa2_in->sin_port)) &&
                 ___in_addr_equal (&sa1_in->sin_addr, &sa2_in->sin_addr);
        }
#ifdef USE_IPV6
      else if (salen1 == sizeof (struct sockaddr_in6))
        {
          struct sockaddr_in6 *sa1_in6 = ___CAST(struct sockaddr_in6*,sa1);
          struct sockaddr_in6 *sa2_in6 = ___CAST(struct sockaddr_in6*,sa2);

          return (sa1_in6->sin6_family == sa2_in6->sin6_family) &&
                 (ntohs (sa1_in6->sin6_port) == ntohs (sa2_in6->sin6_port)) &&
                 ___in6_addr_equal (&sa1_in6->sin6_addr, &sa2_in6->sin6_addr);
        }
#endif
    }

  return 0;
}


#endif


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
          info = ___alloc_scmobj (___PSTATE, ___sSTRUCTURE, ___ADDRESS_INFO_SIZE<<___LWS);

          if (___FIXNUMP(info))
            {
              ___release_scmobj (x);
              ___release_scmobj (lst);
              freeaddrinfo (res0);
              return ___FIX(___CTOS_HEAP_OVERFLOW_ERR+___RETURN_POS);
            }

          /* guard against dangling references before type setup in Scheme */
          ___FIELD(STRUCTURE,info,0) = ___FAL;
          ___ADDRESS_INFO_FAMILY_FIELD(info) =
            network_family_encode (res->ai_family);
          ___ADDRESS_INFO_SOCKET_TYPE_FIELD(info) =
            network_socktype_encode (res->ai_socktype);
          ___ADDRESS_INFO_PROTOCOL_FIELD(info) =
            network_protocol_encode (res->ai_protocol);
          ___ADDRESS_INFO_SOCKET_INFO_FIELD(info) = x;

          ___release_scmobj (x);

          p = ___make_pair (___PSTATE, info, ___NUL);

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
            {
              ___processor_state ___ps = ___PSTATE;
              ___SETCDR(tail,p);
            }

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

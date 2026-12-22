/*---------------------------------------------------------------------------*/


void ___cleanup_all_interrupt_handling ___PVOID
{
  ___cleanup_user_interrupt_handling ();
  ___cleanup_heartbeat_interrupt_handling ();
  ___cleanup_child_interrupt_handling ();
}


void ___reset_all_interrupt_handling_after_fork ___PVOID
{
#ifdef USE_POSIX
  ___fd_op_locks_reset_after_fork ();
#endif
  ___cleanup_user_interrupt_handling ();
  ___reset_heartbeat_interrupt_handling_after_fork ();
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

  /* guard against dangling references */
  ___FIELD(STRUCTURE, result, 0) = ___FAL;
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



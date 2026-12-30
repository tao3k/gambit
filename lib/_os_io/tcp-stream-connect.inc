#ifdef USE_NETWORKING


___HIDDEN ___SCMOBJ create_socket
   ___P((SOCKET_TYPE *sock,
         struct sockaddr *local_addr,
         SOCKET_LEN_TYPE local_addrlen,
         int options),
        (sock,
         local_addr,
         local_addrlen,
         options)
SOCKET_TYPE *sock;
struct sockaddr *local_addr;
SOCKET_LEN_TYPE local_addrlen;
int options;)
{
  int keepalive_flag = ___SOCK_KEEPALIVE_FLAG(options);
  int no_coalesce_flag = ___SOCK_NO_COALESCE_FLAG(options);
  int reuse_address_flag = ___SOCK_REUSE_ADDRESS_FLAG(options);
  int udp_flag = ___SOCK_UDP_FLAG(options);
  SOCKET_TYPE s;

  if (SOCKET_CALL_ERROR2(s = socket (local_addr->sa_family,
                                     udp_flag ? SOCK_DGRAM : SOCK_STREAM,
                                     0)))
    return ERR_CODE_FROM_SOCKET_CALL;

#ifndef TCP_NODELAY
#define TCP_NODELAY 1
#endif

  if ((keepalive_flag != 0 &&
       setsockopt (s, /* keep connection alive or not */
                   SOL_SOCKET,
                   SO_KEEPALIVE,
                   ___CAST(char*,&keepalive_flag),
                   sizeof (keepalive_flag)) != 0) ||
      (reuse_address_flag != 0 &&
       setsockopt (s, /* allow reusing the same address */
                   SOL_SOCKET,
                   SO_REUSEADDR,
                   ___CAST(char*,&reuse_address_flag),
                   sizeof (reuse_address_flag)) != 0) ||
      (no_coalesce_flag != 0 &&
       setsockopt (s, /* enable or disable packet coalescing algorithm */
                   IPPROTO_TCP,
                   TCP_NODELAY,
                   ___CAST(char*,&no_coalesce_flag),
                   sizeof (no_coalesce_flag)) != 0) ||
      (bind (s, local_addr, local_addrlen) != 0))
    {
      ___SCMOBJ e = ERR_CODE_FROM_SOCKET_CALL;
      CLOSE_SOCKET(s); /* ignore error */
      return e;
    }

  *sock = s;

  return ___FIX(___NO_ERR);
}


___HIDDEN int set_socket_blocking_mode
   ___P((SOCKET_TYPE s,
         ___BOOL blocking),
        (s,
         blocking)
SOCKET_TYPE s;
___BOOL blocking;)
{
#ifndef USE_ioctl
#undef FIONBIO
#endif

#ifdef FIONBIO

#ifdef USE_WIN32
  unsigned long param = !blocking;
#else
  int param = !blocking;
#endif

  return SOCKET_CALL_ERROR(IOCTL_SOCKET(s, FIONBIO, &param));

#else

  return ___set_fd_blocking_mode (s, blocking);

#endif
}


___SCMOBJ ___device_tcp_client_setup_from_socket
   ___P((___device_tcp_client **dev,
         ___device_group *dgroup,
         SOCKET_TYPE s,
         struct sockaddr *addr,
         SOCKET_LEN_TYPE addrlen,
         int try_connect_again,
         int direction,
         int io_settings),
        (dev,
         dgroup,
         s,
         addr,
         addrlen,
         try_connect_again,
         direction,
         io_settings)
___device_tcp_client **dev;
___device_group *dgroup;
SOCKET_TYPE s;
struct sockaddr *addr;
SOCKET_LEN_TYPE addrlen;
int try_connect_again;
int direction;
int io_settings)
{
  ___SCMOBJ e;
  ___device_tcp_client *d;

#ifdef USE_FDSET_RESIZING

  if (!___fdset_resize (s, s))
    return ___FIX(___HEAP_OVERFLOW_ERR);

#endif

  d = ___CAST(___device_tcp_client*,
              ___ALLOC_MEM(sizeof (___device_tcp_client)));

  if (d == NULL)
    return ___FIX(___HEAP_OVERFLOW_ERR);

  /*
   * Setup socket to perform nonblocking I/O.
   */

  if (set_socket_blocking_mode (s, 0) != 0) /* set nonblocking mode */
    {
      e = ERR_CODE_FROM_SOCKET_CALL;
      ___FREE_MEM(d);
      return e;
    }

  d->base.base.vtbl = &___device_tcp_client_table;
  d->s = s;
  d->addr = *addr;
  d->addrlen = addrlen;
  d->try_connect_again = try_connect_again;
  d->connect_done = 0;

#ifdef USE_OPENSSL

  d->tls = NULL;
  d->want_op[FOR_READING] = FOR_READING;
  d->want_op[FOR_WRITING] = FOR_WRITING;

#if OPENSSL_VERSION_NUMBER < 0x009080cfL

  /* Fix for vulnerability http://www.cvedetails.com/cve/CVE-2009-3555/ */
  d->renegotiations = 0;

#endif
#endif

#ifdef USE_POSIX

  d->try_connect_interval_nsecs = 1000000; /* 0.001 secs */

#endif

#ifdef USE_WIN32

  d->io_event =
    CreateEvent (NULL,  /* can't inherit */
                 TRUE,  /* manual reset */
                 FALSE, /* not signaled */
                 NULL); /* no name */

  if (d->io_event == NULL)
    {
      e = err_code_from_GetLastError ();
      ___FREE_MEM(d);
      return e;
    }

#endif

  *dev = d;

  return ___device_stream_setup
           (&d->base,
            dgroup,
            direction,
            io_settings,
            0);
}

___SCMOBJ ___device_tcp_client_setup_from_sockaddr
   ___P((___device_tcp_client **dev,
         ___device_group *dgroup,
         struct sockaddr *addr,
         SOCKET_LEN_TYPE addrlen,
         struct sockaddr *local_addr,
         SOCKET_LEN_TYPE local_addrlen,
         int options,
         int direction,
         ___tls_context *tls_context,
         char *server_name),
        (dev,
         dgroup,
         addr,
         addrlen,
         local_addr,
         local_addrlen,
         options,
         direction,
         tls_context,
         server_name)
___device_tcp_client **dev;
___device_group *dgroup;
struct sockaddr *addr;
SOCKET_LEN_TYPE addrlen;
struct sockaddr *local_addr;
SOCKET_LEN_TYPE local_addrlen;
int options;
int direction;
___tls_context *tls_context;
char *server_name)
{
  ___SCMOBJ e;
  SOCKET_TYPE s = 0;
  ___device_tcp_client *d;

#ifndef USE_OPENSSL

  if (tls_context != NULL)
    return ___FIX(___UNIMPL_ERR);

#endif

  if ((e = create_socket (&s, local_addr, local_addrlen, options))
      != ___FIX(___NO_ERR))
    return e;

  if ((e = ___device_tcp_client_setup_from_socket
             (&d,
              dgroup,
              s,
              addr,
              addrlen,
              1,
              direction,
              0)) /* no specific io_settings */
      != ___FIX(___NO_ERR))
    {
      CLOSE_SOCKET(s); /* ignore error */
      return e;
    }

  device_transfer_close_responsibility (___CAST(___device*,d));

  *dev = d;

#ifdef USE_OPENSSL

  if (tls_context != NULL)
    {
      d->tls = SSL_new (tls_context->tls_ctx);
      SSL_set_fd (d->tls, d->s);

#ifdef SSL_CTRL_SET_TLSEXT_HOSTNAME
      if (server_name != NULL)
        {
          SSL_set_tlsext_host_name (d->tls, server_name);
        }
#endif
    }

#endif

  if (try_connect (d) != 0)
    {
      e = ERR_CODE_FROM_SOCKET_CALL;
      ___device_cleanup (&d->base.base); /* ignore error */
      return e;
    }

  return ___FIX(___NO_ERR);
}

#endif



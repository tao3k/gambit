/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Opening a path. */

___SCMOBJ ___os_device_stream_open_path
   ___P((___SCMOBJ path,
         ___SCMOBJ flags,
         ___SCMOBJ mode),
        (path,
         flags,
         mode)
___SCMOBJ path;
___SCMOBJ flags;
___SCMOBJ mode;)
{
#ifndef ___STREAM_OPEN_PATH_SUPPORTED

  return ___FIX(___UNIMPL_ERR);

#else

  ___SCMOBJ e;
  ___SCMOBJ result;
  ___device_stream *dev;
  void *cpath;

  if ((e = ___SCMOBJ_to_NONNULLSTRING
             (___PSA(___PSTATE)
              path,
              &cpath,
              1,
              ___CE(___STREAM_OPEN_PATH_CE_SELECT),
              0))
      != ___FIX(___NO_ERR))
    result = e;
  else
    {
      ___STRING_TYPE(___STREAM_OPEN_PATH_CE_SELECT) p =
        ___CAST(___STRING_TYPE(___STREAM_OPEN_PATH_CE_SELECT),cpath);

      if ((e = ___device_stream_setup_from_path
                 (&dev,
                  ___global_device_group (),
                  p,
                  ___INT(flags),
                  ___INT(mode)))
          != ___FIX(___NO_ERR))
        result = e;
      else
        {
          if ((e = ___NONNULLPOINTER_to_SCMOBJ
                     (___PSTATE,
                      dev,
                      ___FAL,
                      ___device_cleanup_from_ptr,
                      &result,
                      ___RETURN_POS))
              != ___FIX(___NO_ERR))
            {
              ___device_cleanup (___CAST(___device*,dev)); /* ignore error */
              result = e;
            }
        }

      ___release_string (cpath);
    }

  return ___release_scmobj (result);

#endif
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Opening a process. */

___SCMOBJ ___os_device_stream_open_process
   ___P((___SCMOBJ path_and_args,
         ___SCMOBJ environment,
         ___SCMOBJ directory,
         ___SCMOBJ options),
        (path_and_args,
         environment,
         directory,
         options)
___SCMOBJ path_and_args;
___SCMOBJ environment;
___SCMOBJ directory;
___SCMOBJ options;)
{
#ifndef ___PROCESS_PATH_AND_ARGS_CE_SELECT

  return ___FIX(___UNIMPL_ERR);

#else

  ___SCMOBJ e;
  ___device_stream *dev;
  ___SCMOBJ result;
  void *argv = NULL;
  void *env = NULL;
  void *dir = NULL;

  if ((e = ___SCMOBJ_to_NONNULLSTRINGLIST
             (___PSA(___PSTATE)
              path_and_args,
              &argv,
              1,
              ___CE(___PROCESS_PATH_AND_ARGS_CE_SELECT)))
      != ___FIX(___NO_ERR) ||
      (environment != ___FAL &&
       (e = ___SCMOBJ_to_NONNULLSTRINGLIST
              (___PSA(___PSTATE)
               environment,
               &env,
               2,
               ___CE(___ENVIRON_CE_SELECT)))
       != ___FIX(___NO_ERR)) ||
      (directory != ___FAL &&
       (e = ___SCMOBJ_to_NONNULLSTRING
              (___PSA(___PSTATE)
               directory,
               &dir,
               3,
               ___CE(___SET_CURRENT_DIRECTORY_PATH_CE_SELECT),
               0))
       != ___FIX(___NO_ERR)) ||
      (e = ___device_stream_setup_from_process
             (&dev,
              ___global_device_group (),
              ___CAST(___STRING_TYPE(___PROCESS_PATH_AND_ARGS_CE_SELECT)*,argv),
              ___CAST(___STRING_TYPE(___ENVIRON_CE_SELECT)*,env),
              ___CAST(___STRING_TYPE(___SET_CURRENT_DIRECTORY_PATH_CE_SELECT),dir),
              ___INT(options)))
      != ___FIX(___NO_ERR))
    result = e;
  else
    {
      if ((e = ___NONNULLPOINTER_to_SCMOBJ
                 (___PSTATE,
                  dev,
                  ___FAL,
                  ___device_cleanup_from_ptr,
                  &result,
                  ___RETURN_POS))
          == ___FIX(___NO_ERR))
        ___release_scmobj (result);
    }

  if (argv != NULL)
    ___release_string_list (argv);

  if (env != NULL)
    ___release_string_list (env);

  if (dir != NULL)
    ___release_string (dir);

  return result;

#endif
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Opening a TCP client. */

___SCMOBJ ___os_device_tcp_client_open
   ___P((___SCMOBJ local_addr,
         ___SCMOBJ local_port_num,
         ___SCMOBJ addr,
         ___SCMOBJ port_num,
         ___SCMOBJ options,
         ___SCMOBJ tls_context,
         ___SCMOBJ server_name),
        (local_addr,
         local_port_num,
         addr,
         port_num,
         options,
         tls_context,
         server_name)
___SCMOBJ local_addr;
___SCMOBJ local_port_num;
___SCMOBJ addr;
___SCMOBJ port_num;
___SCMOBJ options;
___SCMOBJ tls_context;
___SCMOBJ server_name;)
{
#ifndef USE_NETWORKING

  return ___FIX(___UNIMPL_ERR);

#else

  ___SCMOBJ e;
  ___device_tcp_client *dev;
  ___SCMOBJ result;
  struct sockaddr local_sa;
  SOCKET_LEN_TYPE local_salen;
  struct sockaddr sa;
  SOCKET_LEN_TYPE salen;
  ___tls_context *tls_context_p;
  char *server_name_p;

  if ((e = ___SCMOBJ_to_sockaddr (local_addr,
                                  local_port_num,
                                  &local_sa,
                                  &local_salen,
                                  1))
      != ___FIX(___NO_ERR) ||
      (e = ___SCMOBJ_to_sockaddr (addr,
                                  port_num,
                                  &sa,
                                  &salen,
                                  2))
      != ___FIX(___NO_ERR))
    return e;

#ifdef USE_OPENSSL

  if (tls_context == ___FAL)
    {
      tls_context_p = NULL;
      server_name_p = NULL;
    }
  else
    {
      if ((e = ___SCMOBJ_to_NONNULLPOINTER
           (___PSA(___PSTATE) tls_context,
            ___CAST(void**,&tls_context_p),
            ___FAL,
            7))
          != ___FIX(___NO_ERR))
        return e;

#ifdef SSL_CTRL_SET_TLSEXT_HOSTNAME
      if (___FALSEP (server_name))
        server_name_p = NULL;
      else if ((e = ___SCMOBJ_to_CHARSTRING
                (___PSA(___PSTATE) server_name,
                 &server_name_p,
                 8))
               != ___FIX(___NO_ERR))
        return e;
#else
      server_name_p = NULL;
#endif

    }

#else

  if (tls_context != ___FAL)
    return ___FIX(___UNIMPL_ERR);

  tls_context_p = NULL;
  server_name_p = NULL;

#endif

  e = ___device_tcp_client_setup_from_sockaddr
        (&dev,
         ___global_device_group (),
         &sa,
         salen,
         &local_sa,
         local_salen,
         ___INT(options),
         ___DIRECTION_RD|___DIRECTION_WR,
         tls_context_p,
         server_name_p);

  if (server_name_p != NULL)
    ___release_string (server_name_p);

  if (e != ___FIX(___NO_ERR))
    return e;

  if ((e = ___NONNULLPOINTER_to_SCMOBJ
             (___PSTATE,
              dev,
              ___FAL,
              ___device_cleanup_from_ptr,
              &result,
              ___RETURN_POS))
      != ___FIX(___NO_ERR))
    {
      ___device_cleanup (___CAST(___device*,dev)); /* ignore error */
      return e;
    }

  return ___release_scmobj (result);

#endif
}


___SCMOBJ ___os_device_tcp_client_socket_info
   ___P((___SCMOBJ dev,
         ___SCMOBJ peer),
        (dev,
         peer)
___SCMOBJ dev;
___SCMOBJ peer;)
{
#ifndef USE_NETWORKING

  return ___FIX(___UNIMPL_ERR);

#else

  ___device_tcp_client *d =
    ___CAST(___device_tcp_client*,___FOREIGN_PTR_FIELD(dev));
  struct sockaddr sa;
  SOCKET_LEN_TYPE salen;

  if (d->base.base.read_stage != ___STAGE_OPEN &&
      d->base.base.write_stage != ___STAGE_OPEN)
    return ___FIX(___CLOSED_DEVICE_ERR);

  if (d->try_connect_again != 0)
    {
      if (try_connect (d) == 0)
        {
          if (d->try_connect_again != 0)
            return ___ERR_CODE_EAGAIN;
        }
      else
        return ERR_CODE_FROM_SOCKET_CALL;
    }

  salen = sizeof (sa);

  if (((peer == ___FAL)
       ? getsockname (d->s, &sa, &salen)
       : getpeername (d->s, &sa, &salen)) < 0)
    {
      ___SCMOBJ e = ERR_CODE_FROM_SOCKET_CALL;
      if (NOT_CONNECTED(e) && !d->connect_done)
        e = ___ERR_CODE_EAGAIN;
      return e;
    }

  return ___release_scmobj (___sockaddr_to_SCMOBJ (&sa, salen, ___RETURN_POS));

#endif
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Opening and reading a TCP server. */

___SCMOBJ ___os_device_tcp_server_open
   ___P((___SCMOBJ local_addr,
         ___SCMOBJ local_port_num,
         ___SCMOBJ backlog,
         ___SCMOBJ options,
         ___SCMOBJ tls_context),
        (local_addr,
         local_port_num,
         backlog,
         options,
         tls_context)
___SCMOBJ local_addr;
___SCMOBJ local_port_num;
___SCMOBJ backlog;
___SCMOBJ options;
___SCMOBJ tls_context;)
{
#ifndef USE_NETWORKING

  return ___FIX(___UNIMPL_ERR);

#else

  ___SCMOBJ e;
  ___device_tcp_server *dev = 0;
  ___SCMOBJ result;
  struct sockaddr local_sa;
  SOCKET_LEN_TYPE local_salen;
  ___tls_context *tls_context_p;

  if ((e = ___SCMOBJ_to_sockaddr (local_addr,
                                  local_port_num,
                                  &local_sa,
                                  &local_salen,
                                  1))
      != ___FIX(___NO_ERR))
    return e;

#ifdef USE_OPENSSL

  if (tls_context == ___FAL)
    tls_context_p = NULL;
  else
    {
      if ((e = ___SCMOBJ_to_NONNULLPOINTER
           (___PSA(___PSTATE) tls_context,
            ___CAST(void**,&tls_context_p),
            ___FAL,
            7))
          != ___FIX(___NO_ERR))
        return e;

      if ((tls_context_p->options & ___TLS_OPTION_SERVER_MODE) == 0)
        return ___FIX(___TLS_SERVER_CONTEXT_EXPECTED_ERR);
    }

#else

  if (tls_context != ___FAL)
    return ___FIX(___UNIMPL_ERR);

  tls_context_p = NULL;

#endif

  e = ___device_tcp_server_setup
        (&dev,
         ___global_device_group (),
         &local_sa,
         local_salen,
         ___INT(backlog),
         ___INT(options),
         tls_context_p);

  if (e != ___FIX(___NO_ERR))
    return e;

  e = ___NONNULLPOINTER_to_SCMOBJ
        (___PSTATE,
         dev,
         ___FAL,
         ___device_cleanup_from_ptr,
         &result,
         ___RETURN_POS);

  if (e != ___FIX(___NO_ERR))
    {
      ___device_cleanup (___CAST(___device*,dev)); /* ignore error */
      return e;
    }

  return ___release_scmobj (result);

#endif
}


___SCMOBJ ___os_device_tcp_server_read
   ___P((___SCMOBJ dev_condvar),
        (dev_condvar)
___SCMOBJ dev_condvar;)
{
#ifndef USE_NETWORKING

  return ___FIX(___UNIMPL_ERR);

#else

  ___SCMOBJ dev = ___CONDVAR_NAME_FIELD(dev_condvar);
  ___device_tcp_server *d =
    ___CAST(___device_tcp_server*,___FOREIGN_PTR_FIELD(dev));
  ___SCMOBJ e;
  ___device_tcp_client *client = 0;
  ___SCMOBJ result;

  if ((e = ___device_tcp_server_read (d, ___global_device_group (), &client))
      != ___FIX(___NO_ERR))
    return e;

  e = ___NONNULLPOINTER_to_SCMOBJ
        (___PSTATE,
         client,
         ___FAL,
         ___device_cleanup_from_ptr,
         &result,
         ___RETURN_POS);

  if (e != ___FIX(___NO_ERR))
    {
      ___device_cleanup (___CAST(___device*,d)); /* ignore error */
      return e;
    }

  return ___release_scmobj (result);

#endif
}


___SCMOBJ ___os_device_tcp_server_socket_info
   ___P((___SCMOBJ dev),
        (dev)
___SCMOBJ dev;)
{
#ifndef USE_NETWORKING

  return ___FIX(___UNIMPL_ERR);

#else

  ___device_tcp_server *d =
    ___CAST(___device_tcp_server*,___FOREIGN_PTR_FIELD(dev));
  struct sockaddr sa;
  SOCKET_LEN_TYPE salen = sizeof (sa);

  if (d->base.read_stage != ___STAGE_OPEN &&
      d->base.write_stage != ___STAGE_OPEN)
    return ___FIX(___CLOSED_DEVICE_ERR);

  if (getsockname (d->s, &sa, &salen) < 0)
    return ERR_CODE_FROM_SOCKET_CALL;

  return ___release_scmobj (___sockaddr_to_SCMOBJ (&sa, salen, ___RETURN_POS));

#endif
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Opening a UDP socket. */

___SCMOBJ ___os_device_udp_open
   ___P((___SCMOBJ local_addr,
         ___SCMOBJ local_port_num,
         ___SCMOBJ options),
        (local_addr,
         local_port_num,
         options)
___SCMOBJ local_addr;
___SCMOBJ local_port_num;
___SCMOBJ options;)
{
#ifndef USE_NETWORKING

  return ___FIX(___UNIMPL_ERR);

#else

  ___SCMOBJ e;
  ___device_udp *dev;
  ___SCMOBJ result;
  struct sockaddr local_sa;
  SOCKET_LEN_TYPE local_salen;

  if ((e = ___SCMOBJ_to_sockaddr (local_addr,
                                  local_port_num,
                                  &local_sa,
                                  &local_salen,
                                  1))
      != ___FIX(___NO_ERR))
    return e;

  if ((e = ___device_udp_setup_from_sockaddr
             (&dev,
              ___global_device_group (),
              &local_sa,
              local_salen,
              ___INT(options),
              ___DIRECTION_RD|___DIRECTION_WR))
      != ___FIX(___NO_ERR))
    return e;

  if ((e = ___NONNULLPOINTER_to_SCMOBJ
             (___PSTATE,
              dev,
              ___FAL,
              ___device_cleanup_from_ptr,
              &result,
              ___RETURN_POS))
      != ___FIX(___NO_ERR))
    {
      ___device_cleanup (___CAST(___device*,dev)); /* ignore error */
      return e;
    }

  return ___release_scmobj (result);

#endif
}


___SCMOBJ ___os_device_udp_read_subu8vector
   ___P((___SCMOBJ dev_condvar,
         ___SCMOBJ buffer,
         ___SCMOBJ lo,
         ___SCMOBJ hi),
        (dev_condvar,
         buffer,
         lo,
         hi)
___SCMOBJ dev_condvar;
___SCMOBJ buffer;
___SCMOBJ lo;
___SCMOBJ hi;)
{
#ifndef USE_NETWORKING

  return ___FIX(___UNIMPL_ERR);

#else

#define MAX_DATAGRAM_LENGTH 65536

  ___SCMOBJ dev = ___CONDVAR_NAME_FIELD(dev_condvar);
  ___device_udp *d =
    ___CAST(___device_udp*,___FOREIGN_PTR_FIELD(dev));
  ___SCMOBJ e;
  ___SSIZE_T n = 0;
  ___SCMOBJ result;

  if (buffer == ___FAL)
    {
      ___U8 buf[MAX_DATAGRAM_LENGTH];

      if ((e = ___device_udp_read_raw
                  (d,
                   buf,
                   MAX_DATAGRAM_LENGTH,
                   &n))
          != ___FIX(___NO_ERR))
        return e;

      result = ___alloc_scmobj (___PSTATE, ___sU8VECTOR, n);

      if (___FIXNUMP(result))
        return ___FIX(___CTOS_HEAP_OVERFLOW_ERR+___RETURN_POS);

      memmove (___BODY_AS(result,___tU8VECTOR),
               buf,
               n);

      ___release_scmobj (result);
    }
  else
    {
      if ((e = ___device_udp_read_raw
                  (d,
                   ___CAST(___U8*,___BODY_AS(buffer,___tU8VECTOR)) + ___INT(lo),
                   ___INT(hi)-___INT(lo),
                   &n))
          != ___FIX(___NO_ERR))
        return e;

      result = ___FIX(n);
    }

  return result;

#endif
}


___SCMOBJ ___os_device_udp_write_subu8vector
   ___P((___SCMOBJ dev_condvar,
         ___SCMOBJ buffer,
         ___SCMOBJ lo,
         ___SCMOBJ hi),
        (dev_condvar,
         buffer,
         lo,
         hi)
___SCMOBJ dev_condvar;
___SCMOBJ buffer;
___SCMOBJ lo;
___SCMOBJ hi;)
{
#ifndef USE_NETWORKING

  return ___FIX(___UNIMPL_ERR);

#else

  ___SCMOBJ dev = ___CONDVAR_NAME_FIELD(dev_condvar);
  ___device_udp *d =
    ___CAST(___device_udp*,___FOREIGN_PTR_FIELD(dev));
  ___SCMOBJ e;
  ___SSIZE_T n = 0;
  ___U8 *buf = ___CAST(___U8*,___BODY_AS(buffer,___tU8VECTOR));
  ___SSIZE_T len;

  if (lo == ___FAL)
    len = ___INT(___U8VECTORLENGTH(buffer));
  else
    {
      buf += ___INT(lo);
      len = ___INT(hi)-___INT(lo);
    }

  if ((e = ___device_udp_write_raw (d, buf, len, &n))
      != ___FIX(___NO_ERR))
    return e;

  if (n != len)
    return ___FIX(___UNKNOWN_ERR);

  return ___VOID;

#endif
}


___SCMOBJ ___os_device_udp_socket_info
   ___P((___SCMOBJ dev,
         ___SCMOBJ source),
        (dev,
         source)
___SCMOBJ dev;
___SCMOBJ source;)
{
#ifndef USE_NETWORKING

  return ___FIX(___UNIMPL_ERR);

#else

  ___device_udp *d =
    ___CAST(___device_udp*,___FOREIGN_PTR_FIELD(dev));

  if (d->base.read_stage != ___STAGE_OPEN &&
      d->base.write_stage != ___STAGE_OPEN)
    return ___FIX(___CLOSED_DEVICE_ERR);

  if (source == ___FAL)
    {
      struct sockaddr sa;
      SOCKET_LEN_TYPE salen = sizeof (sa);

      if (getsockname (d->s, &sa, &salen) < 0)
        return ERR_CODE_FROM_SOCKET_CALL;

      return ___release_scmobj (___sockaddr_to_SCMOBJ (&sa,
                                                       salen,
                                                       ___RETURN_POS));
    }
  else
    {
      if (d->source_salen == 0) /* no message received yet? */
        return ___FAL;

      if (d->source_same_as_previous) /* last source address same as previously read? */
        return ___TRU;

      d->source_same_as_previous = 1;

      return ___release_scmobj (___sockaddr_to_SCMOBJ (&d->source_sa,
                                                       d->source_salen,
                                                       ___RETURN_POS));
    }

#endif
}


___SCMOBJ ___os_device_udp_destination_set
   ___P((___SCMOBJ dev_condvar,
         ___SCMOBJ addr,
         ___SCMOBJ port_num),
        (dev_condvar,
         addr,
         port_num)
___SCMOBJ dev_condvar;
___SCMOBJ addr;
___SCMOBJ port_num;)
{
#ifndef USE_NETWORKING

  return ___FIX(___UNIMPL_ERR);

#else

  ___SCMOBJ e;
  ___SCMOBJ dev = ___CONDVAR_NAME_FIELD(dev_condvar);
  ___device_udp *d =
    ___CAST(___device_udp*,___FOREIGN_PTR_FIELD(dev));

  if (d->base.read_stage != ___STAGE_OPEN &&
      d->base.write_stage != ___STAGE_OPEN)
    return ___FIX(___CLOSED_DEVICE_ERR);

  if ((e = ___SCMOBJ_to_sockaddr (addr,
                                  port_num,
                                  &d->dest_sa,
                                  &d->dest_salen,
                                  1)) /* argument 1 of udp-destination-set! */
      != ___FIX(___NO_ERR))
    return e;

  return ___FIX(___NO_ERR);

#endif
}


___SCMOBJ ___os_device_udp_socket_receive_buffer_size
   ___P((___SCMOBJ dev),
        (dev)
___SCMOBJ dev;)
{
#ifndef USE_NETWORKING

  return ___FIX(___UNIMPL_ERR);

#else

  ___device_udp *d =
    ___CAST(___device_udp*,___FOREIGN_PTR_FIELD(dev));

  int optVal;
  SOCKET_LEN_TYPE optLen = sizeof(optVal);

  optLen = sizeof(optVal);
  getsockopt(d->s, SOL_SOCKET, SO_RCVBUF, (char*) &optVal, &optLen);

  return ___FIX(optVal);

#endif
}


___SCMOBJ ___os_device_udp_socket_send_buffer_size
   ___P((___SCMOBJ dev),
        (dev)
___SCMOBJ dev;)
{
#ifndef USE_NETWORKING

  return ___FIX(___UNIMPL_ERR);

#else

  ___device_udp *d =
    ___CAST(___device_udp*,___FOREIGN_PTR_FIELD(dev));

  int optVal;
  SOCKET_LEN_TYPE optLen = sizeof(optVal);

  optLen = sizeof(optVal);
  getsockopt(d->s, SOL_SOCKET, SO_SNDBUF, (char*) &optVal, &optLen);

  return ___FIX(optVal);

#endif
}



/*---------------------------------------------------------------------------*/

#ifdef USE_NETWORKING

/* TCP client stream device */

typedef struct ___device_tcp_client_struct
  {
    ___device_stream base;
    SOCKET_TYPE s;
    struct sockaddr addr;
    SOCKET_LEN_TYPE addrlen;
    int try_connect_again;
    int connect_done;

#ifdef USE_POSIX

    int try_connect_interval_nsecs;

#endif

#ifdef USE_WIN32

    long io_events;   /* used by ___device_tcp_client_select_raw_virt */
    HANDLE io_event;  /* used by ___device_tcp_client_select_raw_virt */

#endif

#ifdef USE_OPENSSL

    SSL *tls;

    /* Handle WANT_WRITE/WANT_READ error codes by OpenSSL: want_op[for_op] */
    int want_op[2];

#if OPENSSL_VERSION_NUMBER < 0x009080cfL

    /* Fix for vulnerability http://www.cvedetails.com/cve/CVE-2009-3555/ */
    int renegotiations = 0;

#endif
#endif
  } ___device_tcp_client;

typedef struct ___device_tcp_client_vtbl_struct
  {
    ___device_stream_vtbl base;
  } ___device_tcp_client_vtbl;


___HIDDEN int try_connect
   ___P((___device_tcp_client *dev),
        (dev)
___device_tcp_client *dev;)
{
  if (!SOCKET_CALL_ERROR(connect (dev->s,
                                  &dev->addr,
                                  dev->addrlen)) ||
      CONNECT_IN_PROGRESS || /* establishing connection in background */
      dev->try_connect_again == 2) /* last connect attempt? */
    {
      dev->try_connect_again = 0; /* we're done waiting */

#ifdef USE_OPENSSL

      if (dev->tls != NULL)
        SSL_connect (dev->tls);

#endif

      return 0;
    }

  if (CONNECT_WOULD_BLOCK) /* connect can't be performed now */
    return 0;

  return -1;
}

___HIDDEN int ___device_tcp_client_kind
   ___P((___device *self),
        (self)
___device *self;)
{
  return ___TCP_CLIENT_DEVICE_KIND;
}


___HIDDEN ___SCMOBJ ___device_tcp_client_close_raw_virt
   ___P((___device_stream *self,
         int direction),
        (self,
         direction)
___device_stream *self;
int direction;)
{
  ___device_tcp_client *d = ___CAST(___device_tcp_client*,self);
  int is_not_closed = 0;

#ifdef USE_OPENSSL

  int err;

#endif

  if (d->base.base.read_stage != ___STAGE_CLOSED)
    is_not_closed |= ___DIRECTION_RD;

  if (d->base.base.write_stage != ___STAGE_CLOSED)
    is_not_closed |= ___DIRECTION_WR;

  if (is_not_closed == 0)
    return ___FIX(___NO_ERR);

#ifdef USE_OPENSSL

  if (d->tls != NULL)
    {
      if (SSL_is_init_finished(d->tls))
        {
          /*
           * Make for_op in select have the natural meaning (read for
           * read, write for write). Note that this is not strictly
           * necessary, since we are resetting to this state after
           * each ___device_select_add_fd call on TLS-enabled sockets.
           */
          d->want_op[FOR_READING] = FOR_READING;
          d->want_op[FOR_WRITING] = FOR_WRITING;

          clear_tls_error_queue();
          err = SSL_shutdown (d->tls);

          if (err == 1)
            {
            }
          else if (err > 0)
            return ___ERR_CODE_EAGAIN;
          else if (err < 0)
            {
              switch (SSL_get_error(d->tls,err))
                {
                case SSL_ERROR_WANT_READ:
                case SSL_ERROR_WANT_WRITE:
                  return ___ERR_CODE_EAGAIN;
                default:
                  /* Discard any other error in TLS shutdown: once the shutdown
                     notification has been sent, TLS allows the other part to
                     avoid responding, so we can assume the connection is closed */
                  break;
                }
            }
        }

      SSL_free (d->tls);
      d->tls = NULL;
    }

#endif

  if ((is_not_closed & ~direction) == 0)
    {
      /* Close socket when both sides are closed. */

      d->base.base.read_stage = ___STAGE_CLOSED; /* avoid multiple closes */
      d->base.base.write_stage = ___STAGE_CLOSED;

#ifdef USE_WIN32

      if (d->io_event != NULL)
        CloseHandle (d->io_event); /* ignore error */

#endif

      if ((d->base.base.close_direction & (___DIRECTION_RD|___DIRECTION_WR))
          == (___DIRECTION_RD|___DIRECTION_WR))
        {
          if (CLOSE_SOCKET(d->s) != 0)
            return ERR_CODE_FROM_SOCKET_CALL;
        }
    }
  else if (is_not_closed & direction & ___DIRECTION_RD)
    {
      /* Shutdown receiving side. */

      if ((d->base.base.close_direction & ___DIRECTION_RD)
          == ___DIRECTION_RD)
        {
          if (shutdown (d->s, SHUTDOWN_RD) != 0)
            {
              ___SCMOBJ e = ERR_CODE_FROM_SOCKET_CALL;
              if (!NOT_CONNECTED(e))
                return e;
            }
        }

      d->base.base.read_stage = ___STAGE_CLOSED;
    }
  else if (is_not_closed & direction & ___DIRECTION_WR)
    {
      /* Shutdown sending side. */

      if ((d->base.base.close_direction & ___DIRECTION_WR)
          == ___DIRECTION_WR)
        {
          if (shutdown (d->s, SHUTDOWN_WR) != 0)
            {
              ___SCMOBJ e = ERR_CODE_FROM_SOCKET_CALL;
              if (!NOT_CONNECTED(e))
                return e;
            }
        }

      d->base.base.write_stage = ___STAGE_CLOSED;
    }

  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_tcp_client_select_raw_virt
   ___P((___device_stream *self,
         int for_op,
         int i,
         int pass,
         ___device_select_state *state),
        (self,
         for_op,
         i,
         pass,
         state)
___device_stream *self;
int for_op;
int i;
int pass;
___device_select_state *state;)
{
  ___device_tcp_client *d = ___CAST(___device_tcp_client*,self);
  int stage = (for_op == FOR_READING
               ? d->base.base.read_stage
               : d->base.base.write_stage);

  if (pass == ___SELECT_PASS_1)
    {
      if (stage != ___STAGE_OPEN)
        {
          state->timeout = ___time_mod.time_neg_infinity;
          return ___FIX(___SELECT_SETUP_DONE);
        }
      else
        {
#ifdef USE_POSIX

          if (d->try_connect_again != 0)
            {
              int interval = d->try_connect_interval_nsecs * 6 / 5;
              if (interval > 200000000) /* max interval = 0.2 sec */
                interval = 200000000;
              d->try_connect_interval_nsecs = interval;
              ___device_select_add_relative_timeout (state, i, interval * 1e-9);
            }
          else
            {
#ifdef USE_OPENSSL
              if (d->tls != NULL)
                {
                  /* If the connection uses TLS, choose the direction of add_fd
                     according to previous WANT_WRITE/WANT_READ. This will, in
                     some cases (during TLS handshake), invert the naturally
                     expected operation (a write requiring a select for read,
                     and viceversa). */
                  ___device_select_add_fd (state, d->s, d->want_op[for_op]);
                  /* Once the select is done, return the for_op to
                     its regular meaning (read for read, write for write) */
                  d->want_op[for_op] = for_op;
                }
              else
                ___device_select_add_fd (state, d->s, for_op);
#else
              ___device_select_add_fd (state, d->s, for_op);
#endif
            }

          return ___FIX(___SELECT_SETUP_DONE);

#endif

#ifdef USE_WIN32

          d->io_events = 0;

          return ___FIX(___NO_ERR);

#endif
        }
    }

#ifdef USE_WIN32

  else if (pass == ___SELECT_PASS_2)
    {
      if (d->try_connect_again != 0)
        d->io_events = (FD_CONNECT | FD_CLOSE);

#ifdef USE_OPENSSL

      else if (d->tls != NULL)
        {
          /* If the connection uses TLS, choose the direction of add_fd
             according to previous WANT_WRITE/WANT_READ. This will, in
             some cases (during TLS handshake), invert the naturally
             expected operation (a write requiring a select for read,
             and viceversa). */
          if (d->want_op[for_op] == FOR_READING)
            d->io_events |= (FD_READ | FD_CLOSE);
          else
            d->io_events |= (FD_WRITE | FD_CLOSE);
          /* Once the select is done, return for_op to
             its regular meaning (read for read, write for write) */
          d->want_op[for_op] = for_op;
        }

#endif

      else if (for_op == FOR_READING)
        d->io_events |= (FD_READ | FD_CLOSE);
      else
        d->io_events |= (FD_WRITE | FD_CLOSE);

      return ___FIX(___NO_ERR);
    }
  else if (pass == ___SELECT_PASS_3)
    {
      HANDLE wait_obj = d->io_event;

      ResetEvent (wait_obj); /* ignore error */

      WSAEventSelect (d->s, wait_obj, d->io_events);

      ___device_select_add_wait_obj (state, i, wait_obj);

      return ___FIX(___SELECT_SETUP_DONE);
    }

#endif

  /* pass == ___SELECT_PASS_CHECK */

  if (stage != ___STAGE_OPEN)
    state->devs[i] = NULL;
  else
    {
#ifdef USE_POSIX

      if (d->try_connect_again != 0 ||
          (for_op == FOR_READING
           ? ___FD_ISSET(d->s, state->readfds)
           : ___FD_ISSET(d->s, state->writefds)))
        {
          d->connect_done = 1;
          state->devs[i] = NULL;
        }

#endif

#ifdef USE_WIN32

      if (state->devs_next[i] != -1)
        {
          state->devs[i] = NULL;
          if (d->try_connect_again != 0)
            {
              d->connect_done = 1;
              d->try_connect_again = 2;
            }
        }

#endif
    }

  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_tcp_client_release_raw_virt
   ___P((___device_stream *self),
        (self)
___device_stream *self;)
{
  ___device_tcp_client *d = ___CAST(___device_tcp_client*,self);

#ifdef USE_OPENSSL
  if (d->tls != NULL)
    SSL_free (d->tls);

#endif
  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_tcp_client_force_output_raw_virt
   ___P((___device_stream *self,
         int level),
        (self,
         level)
___device_stream *self;
int level;)
{
  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_tcp_client_seek_raw_virt
   ___P((___device_stream *self,
         ___stream_index *pos,
         int whence),
        (self,
         pos,
         whence)
___device_stream *self;
___stream_index *pos;
int whence;)
{
  return ___FIX(___INVALID_OP_ERR);
}

___HIDDEN ___SCMOBJ ___device_tcp_client_read_raw_virt
   ___P((___device_stream *self,
         ___U8 *buf,
         ___stream_index len,
         ___stream_index *len_done),
        (self,
         buf,
         len,
         len_done)
___device_stream *self;
___U8 *buf;
___stream_index len;
___stream_index *len_done;)
{
  ___device_tcp_client *d = ___CAST(___device_tcp_client*,self);
  int n;

  if (d->base.base.read_stage != ___STAGE_OPEN)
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

#ifdef USE_OPENSSL

#if OPENSSL_VERSION_NUMBER < 0x009080cfL

  /* Fix for vulnerability http://www.cvedetails.com/cve/CVE-2009-3555/ */
  if (d->renegotiations > 0)
    return ___FIX(___TLS_ALERT_ERR);

#endif

  /* The current thread's error queue must be empty before the TLS I/O
     operation is attempted, or SSL_get_error() will not work reliably. */
  clear_tls_error_queue();
  if (d->tls)
    {
      n = SSL_read (d->tls, ___CAST(char*,buf), len);

      if (n > 0)
        *len_done = n;
      else if (n == 0)
        {
          /* Check if the other part initiated a shutdown and we didn't reply */
          int shut = SSL_get_shutdown (d->tls);
          if ((shut & SSL_RECEIVED_SHUTDOWN) && !(shut & SSL_SENT_SHUTDOWN))
            {
              clear_tls_error_queue();
              SSL_shutdown (d->tls);
            }

          int err = SSL_get_error(d->tls,n);
          switch (err)
            {
            /* The SSL connection is closed: nothing to do */
            case SSL_ERROR_ZERO_RETURN:
              *len_done = 0;
              return ___FIX(___NO_ERR);
              /* Internal/protocol error */
            case SSL_ERROR_SYSCALL:
            case SSL_ERROR_SSL:
            default:
              return ___FIX(___TLS_ERR(err));
            }
        }
      else
        {
          int err = SSL_get_error(d->tls,n);
          switch (err)
            {
            case SSL_ERROR_WANT_READ:
              /* want read, FOR_READING */
              d->want_op[FOR_READING] = FOR_READING;
              return ___ERR_CODE_EAGAIN;
            case SSL_ERROR_WANT_WRITE:
              /* want write, FOR_READING */
              d->want_op[FOR_READING] = FOR_WRITING;
              return ___ERR_CODE_EAGAIN;
            /* These errors require straight repetition */
            case SSL_ERROR_WANT_ACCEPT:
            case SSL_ERROR_WANT_CONNECT:
            case SSL_ERROR_WANT_X509_LOOKUP:
              return ___ERR_CODE_EAGAIN;
            /* Internal/protocol error */
            case SSL_ERROR_SYSCALL:
            case SSL_ERROR_SSL:
            default:
              return ___FIX(___TLS_ERR(err));
            }
        }
    }
  else
    {
      if (SOCKET_CALL_ERROR(n = recv (d->s, ___CAST(char*,buf), len, 0)))
        {
          ___SCMOBJ e = ERR_CODE_FROM_SOCKET_CALL;
          if (NOT_CONNECTED(e) && !d->connect_done)
            e = ___ERR_CODE_EAGAIN;
          return e;
        }
      *len_done = n;
    }

#else

  if (SOCKET_CALL_ERROR(n = recv (d->s, ___CAST(char*,buf), len, 0)))
    {
      ___SCMOBJ e = ERR_CODE_FROM_SOCKET_CALL;
      if (NOT_CONNECTED(e) && !d->connect_done)
        e = ___ERR_CODE_EAGAIN;
      return e;
    }

  *len_done = n;

#endif

  return ___FIX(___NO_ERR);
}


___HIDDEN ___SCMOBJ ___device_tcp_client_write_raw_virt
   ___P((___device_stream *self,
         ___U8 *buf,
         ___stream_index len,
         ___stream_index *len_done),
        (self,
         buf,
         len,
         len_done)
___device_stream *self;
___U8 *buf;
___stream_index len;
___stream_index *len_done;)
{
  ___device_tcp_client *d = ___CAST(___device_tcp_client*,self);
  int n;

  if (d->base.base.write_stage != ___STAGE_OPEN)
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

#ifdef USE_OPENSSL

#if OPENSSL_VERSION_NUMBER < 0x009080cfL

  /* Fix for vulnerability http://www.cvedetails.com/cve/CVE-2009-3555/ */
  if (d->renegotiations > 0)
    return ___FIX(___TLS_ALERT_ERR);

#endif

  /* The current thread's error queue must be empty before the TLS I/O
     operation is attempted, or SSL_get_error() will not work reliably. */
  clear_tls_error_queue();

  if (d->tls)
    {
      n = SSL_write (d->tls, ___CAST(char*,buf), len);

      if (n > 0)
        *len_done = n;
      else if (n == 0)
        {
          /* Check if the other part initiated a shutdown and we didn't reply */
          int shut = SSL_get_shutdown (d->tls);
          if ((shut & SSL_RECEIVED_SHUTDOWN) && !(shut & SSL_SENT_SHUTDOWN))
            {
              clear_tls_error_queue();
              SSL_shutdown (d->tls);
            }

          /* Then look into what actually happened */
          int err = SSL_get_error(d->tls,n);
          switch (err)
            {
            /* The SSL connection is closed: nothing to do */
            case SSL_ERROR_ZERO_RETURN:
              return ___FIX(___NO_ERR);
            /* Internal/protocol error */
            case SSL_ERROR_SYSCALL:
            case SSL_ERROR_SSL:
            default:
              return ___FIX(___TLS_ERR(err));
            }
        }
      else
        {
          int err = SSL_get_error(d->tls,n);
          switch (err)
            {
            case SSL_ERROR_WANT_READ:
              /* want read, FOR_WRITING */
              d->want_op[FOR_WRITING] = FOR_READING;
              return ___ERR_CODE_EAGAIN;
            case SSL_ERROR_WANT_WRITE:
              /* want write, FOR_WRITING */
              d->want_op[FOR_WRITING] = FOR_WRITING;
              return ___ERR_CODE_EAGAIN;
            /* These errors require straight repetition */
            case SSL_ERROR_WANT_ACCEPT:
            case SSL_ERROR_WANT_CONNECT:
            case SSL_ERROR_WANT_X509_LOOKUP:
              return ___ERR_CODE_EAGAIN;
            /* Internal/protocol error */
            case SSL_ERROR_SYSCALL:
            case SSL_ERROR_SSL:
            default:
              return ___FIX(___TLS_ERR(err));
            }
        }
    }
  else
    {
      if (SOCKET_CALL_ERROR(n = send (d->s, ___CAST(char*,buf), len, 0)))
        {
          ___SCMOBJ e = ERR_CODE_FROM_SOCKET_CALL;
          if (NOT_CONNECTED(e) && !d->connect_done)
            e = ___ERR_CODE_EAGAIN;
          return e;
        }
      *len_done = n;
    }

#else

  if (SOCKET_CALL_ERROR(n = send (d->s, ___CAST(char*,buf), len, 0)))
    {
      ___SCMOBJ e = ERR_CODE_FROM_SOCKET_CALL;
      if (NOT_CONNECTED(e) && !d->connect_done)
        e = ___ERR_CODE_EAGAIN;
      return e;
    }

  *len_done = n;

#endif

  return ___FIX(___NO_ERR);
}


___HIDDEN ___SCMOBJ ___device_tcp_client_width_virt
   ___P((___device_stream *self),
        (self)
___device_stream *self;)
{
  return ___FIX(80);
}


___HIDDEN ___SCMOBJ ___device_tcp_client_default_options_virt
   ___P((___device_stream *self),
        (self)
___device_stream *self;)
{
  int settings = ___io_settings_finalize
                   (self->io_settings,
                    ___IO_SETTINGS_DEFAULT);
  int char_encoding_errors = ___CHAR_ENCODING_ERRORS(settings);
  int char_encoding = ___CHAR_ENCODING(settings);
  int eol_encoding = ___EOL_ENCODING(settings);
  int buffering = ___BUFFERING(settings);

  return ___FIX(___STREAM_OPTIONS(char_encoding_errors,
                                  char_encoding,
                                  eol_encoding,
                                  buffering,
                                  char_encoding_errors,
                                  char_encoding,
                                  eol_encoding,
                                  buffering));
}


___HIDDEN ___SCMOBJ ___device_tcp_client_options_set_virt
   ___P((___device_stream *self,
         ___SCMOBJ options),
        (self,
         options)
___device_stream *self;
___SCMOBJ options;)
{
  return ___FIX(___NO_ERR);
}


___HIDDEN ___device_tcp_client_vtbl ___device_tcp_client_table =
{
  {
    {
      ___device_tcp_client_kind,
      ___device_stream_select_virt,
      ___device_stream_release_virt,
      ___device_stream_force_output_virt,
      ___device_stream_close_virt
    },
    ___device_tcp_client_select_raw_virt,
    ___device_tcp_client_release_raw_virt,
    ___device_tcp_client_force_output_raw_virt,
    ___device_tcp_client_close_raw_virt,
    ___device_tcp_client_seek_raw_virt,
    ___device_tcp_client_read_raw_virt,
    ___device_tcp_client_write_raw_virt,
    ___device_tcp_client_width_virt,
    ___device_tcp_client_default_options_virt,
    ___device_tcp_client_options_set_virt
  }
};


#define ___SOCK_KEEPALIVE_FLAG(options) (((options) & 1) != 0)
#define ___SOCK_NO_COALESCE_FLAG(options) (((options) & 2) != 0)
#define ___SOCK_REUSE_ADDRESS_FLAG(options) (((options) & 2048) != 0)
#define ___SOCK_UDP_FLAG(options) (((options) & ___SOCK_UDP) != 0)
#define ___SOCK_UDP 4096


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


/*---------------------------------------------------------------------------*/

#ifdef USE_NETWORKING

/* TCP server device. */

typedef struct ___device_tcp_server_struct
  {
    ___device base;
    SOCKET_TYPE s;

#ifdef USE_WIN32

    HANDLE io_event;  /* used by ___device_tcp_server_select_raw_virt */

#endif

#ifdef USE_OPENSSL

    ___tls_context *tls_context_p;

#endif
  } ___device_tcp_server;

typedef struct ___device_tcp_server_vtbl_struct
  {
    ___device_vtbl base;
  } ___device_tcp_server_vtbl;

___HIDDEN int ___device_tcp_server_kind
   ___P((___device *self),
        (self)
___device *self;)
{
  return ___TCP_SERVER_DEVICE_KIND;
}

___HIDDEN ___SCMOBJ ___device_tcp_server_close_virt
   ___P((___device *self,
         int direction),
        (self,
         direction)
___device *self;
int direction;)
{
  ___device_tcp_server *d = ___CAST(___device_tcp_server*,self);

  if (d->base.read_stage == ___STAGE_CLOSED)
    return ___FIX(___NO_ERR);

  if (direction & ___DIRECTION_RD)
    {
      d->base.read_stage = ___STAGE_CLOSED; /* avoid multiple closes */

#ifdef USE_WIN32

      if (d->io_event != NULL)
        CloseHandle (d->io_event); /* ignore error */

#endif

      if ((d->base.close_direction & ___DIRECTION_RD)
          == ___DIRECTION_RD)
        {
          if (CLOSE_SOCKET(d->s) != 0)
            return ERR_CODE_FROM_SOCKET_CALL;
        }
    }

  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_tcp_server_select_virt
   ___P((___device *self,
         int for_op,
         int i,
         int pass,
         ___device_select_state *state),
        (self,
         for_op,
         i,
         pass,
         state)
___device *self;
int for_op;
int i;
int pass;
___device_select_state *state;)
{
  ___device_tcp_server *d = ___CAST(___device_tcp_server*,self);
  int stage = (for_op == FOR_READING
               ? d->base.read_stage
               : d->base.write_stage);

  if (pass == ___SELECT_PASS_1)
    {
      if (stage != ___STAGE_OPEN)
        state->timeout = ___time_mod.time_neg_infinity;
      else
        {
#ifdef USE_POSIX
          ___device_select_add_fd (state, d->s, for_op);
#endif

#ifdef USE_WIN32

          HANDLE wait_obj = d->io_event;

          ResetEvent (wait_obj); /* ignore error */

          WSAEventSelect (d->s, wait_obj, FD_ACCEPT);

          ___device_select_add_wait_obj (state, i, wait_obj);

#endif
        }

      return ___FIX(___SELECT_SETUP_DONE);
    }

  /* pass == ___SELECT_PASS_CHECK */

  if (stage != ___STAGE_OPEN)
    state->devs[i] = NULL;
  else
    {
#ifdef USE_POSIX

      if (___FD_ISSET(d->s, state->readfds))
        state->devs[i] = NULL;

#endif

#ifdef USE_WIN32

      if (state->devs_next[i] != -1)
        state->devs[i] = NULL;

#endif
    }

  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_tcp_server_release_virt
   ___P((___device *self),
        (self)
___device *self;)
{
  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_tcp_server_force_output_virt
   ___P((___device *self,
         int level),
        (self,
         level)
___device *self;
int level;)
{
  return ___FIX(___NO_ERR);
}

___HIDDEN ___device_tcp_server_vtbl ___device_tcp_server_table =
{
  {
    ___device_tcp_server_kind,
    ___device_tcp_server_select_virt,
    ___device_tcp_server_release_virt,
    ___device_tcp_server_force_output_virt,
    ___device_tcp_server_close_virt
  }
};

___SCMOBJ ___device_tcp_server_setup
   ___P((___device_tcp_server **dev,
         ___device_group *dgroup,
         struct sockaddr *local_addr,
         SOCKET_LEN_TYPE local_addrlen,
         int backlog,
         int options,
         ___tls_context *tls_context),
        (dev,
         dgroup,
         local_addr,
         local_addrlen,
         backlog,
         options,
         tls_context)
___device_tcp_server **dev;
___device_group *dgroup;
struct sockaddr *local_addr;
SOCKET_LEN_TYPE local_addrlen;
int backlog;
int options;
___tls_context *tls_context;)
{
  ___SCMOBJ e;
  SOCKET_TYPE s;
  ___device_tcp_server *d;

  if ((e = create_socket (&s, local_addr, local_addrlen, options))
      != ___FIX(___NO_ERR))
    return e;

  if (set_socket_blocking_mode (s, 0) != 0 || /* set nonblocking mode */
      listen (s, backlog) != 0)
    {
      e = ERR_CODE_FROM_SOCKET_CALL;
      CLOSE_SOCKET(s); /* ignore error */
      return e;
    }

#ifdef USE_FDSET_RESIZING

  if (!___fdset_resize (s, s))
    {
      CLOSE_SOCKET(s);
      return ___FIX(___HEAP_OVERFLOW_ERR);
    }

#endif

  d = ___CAST(___device_tcp_server*,
              ___ALLOC_MEM(sizeof (___device_tcp_server)));

  if (d == NULL)
    {
      CLOSE_SOCKET(s); /* ignore error */
      return ___FIX(___HEAP_OVERFLOW_ERR);
    }

  d->base.vtbl = &___device_tcp_server_table;
  d->base.refcount = 1;
  d->base.direction = ___DIRECTION_RD;
  d->base.close_direction = 0; /* prevent closing on errors */
  d->base.read_stage = ___STAGE_OPEN;
  d->base.write_stage = ___STAGE_CLOSED;

#ifdef USE_WIN32

  d->io_event =
    CreateEvent (NULL,  /* can't inherit */
                 TRUE,  /* manual reset */
                 FALSE, /* not signaled */
                 NULL); /* no name */

  if (d->io_event == NULL)
    {
      ___SCMOBJ e = err_code_from_GetLastError ();
      CLOSE_SOCKET(s); /* ignore error */
      ___FREE_MEM(d);
      return e;
    }

#endif

  d->s = s;

  device_transfer_close_responsibility (___CAST(___device*,d));

#ifdef USE_OPENSSL

  d->tls_context_p = tls_context;

#endif

  *dev = d;

  ___device_add_to_group (dgroup, &d->base);

  return ___FIX(___NO_ERR);
}


___SCMOBJ ___device_tcp_server_read
   ___P((___device_tcp_server *dev,
         ___device_group *dgroup,
         ___device_tcp_client **client),
        (dev,
         dgroup,
         client)
___device_tcp_server *dev;
___device_group *dgroup;
___device_tcp_client **client;)
{
  ___SCMOBJ e;
  struct sockaddr_in addr;
  SOCKET_LEN_TYPE addrlen;
  SOCKET_TYPE s;

  if (dev->base.read_stage != ___STAGE_OPEN)
    return ___FIX(___CLOSED_DEVICE_ERR);

  addrlen = sizeof (addr);

  if (SOCKET_CALL_ERROR2(s = accept (dev->s,
                                     ___CAST(struct sockaddr*,&addr),
                                     &addrlen)))
    return ERR_CODE_FROM_SOCKET_CALL;

  if ((e = ___device_tcp_client_setup_from_socket
             (client,
              dgroup,
              s,
              ___CAST(struct sockaddr*,&addr),
              addrlen,
              0,
              ___DIRECTION_RD|___DIRECTION_WR,
              0)) /* no specific io_settings */
      != ___FIX(___NO_ERR))
    {
      CLOSE_SOCKET(s); /* ignore error */
      return e;
    }

#ifdef USE_OPENSSL

  if (dev->tls_context_p != NULL)
    {
      /* TLS Connection Initialization */
      (*client)->tls  = SSL_new (dev->tls_context_p->tls_ctx);
      SSL_set_fd ((*client)->tls, (*client)->s);
      /* Non-blocking. We don't need to loop over its status, since OpenSSL
         handles the handshake automatically in SSL_read/write */
      SSL_accept ((*client)->tls);
    }

#endif

  device_transfer_close_responsibility (___CAST(___device*,*client));

  return ___FIX(___NO_ERR);
}

#endif


/*---------------------------------------------------------------------------*/

#ifdef USE_NETWORKING

/* UDP device. */

typedef struct ___device_udp_struct
  {
    ___device base;
    SOCKET_TYPE s;

    struct sockaddr dest_sa;
    SOCKET_LEN_TYPE dest_salen; /* 0 when no destination yet set */

    struct sockaddr source_sa;
    SOCKET_LEN_TYPE source_salen; /* 0 when no message yet received */
    ___BOOL source_same_as_previous; /* true when source_sa contains latest address read by ___os_device_udp_socket_info */

#ifdef USE_WIN32

    long io_events;   /* used by ___device_udp_select_raw_virt */
    HANDLE io_event;  /* used by ___device_udp_select_raw_virt */

#endif
  } ___device_udp;

typedef struct ___device_udp_vtbl_struct
  {
    ___device_vtbl base;
  } ___device_udp_vtbl;


___HIDDEN int ___device_udp_kind
   ___P((___device *self),
        (self)
___device *self;)
{
  return ___UDP_DEVICE_KIND;
}

___HIDDEN ___SCMOBJ ___device_udp_close_virt
   ___P((___device *self,
         int direction),
        (self,
         direction)
        ___device *self;
        int direction;)
{
  ___device_udp *d = ___CAST(___device_udp*,self);
  int is_not_closed = 0;

  if (d->base.read_stage != ___STAGE_CLOSED)
    is_not_closed |= ___DIRECTION_RD;

  if (d->base.write_stage != ___STAGE_CLOSED)
    is_not_closed |= ___DIRECTION_WR;

  if (is_not_closed == 0)
    return ___FIX(___NO_ERR);

  if ((is_not_closed & ~direction) == 0)
    {
      /* Close socket when both sides are closed. */

      d->base.read_stage = ___STAGE_CLOSED; /* avoid multiple closes */
      d->base.write_stage = ___STAGE_CLOSED;

#ifdef USE_WIN32

      if (d->io_event != NULL)
        CloseHandle (d->io_event); /* ignore error */

#endif

      if ((d->base.close_direction & (___DIRECTION_RD|___DIRECTION_WR))
          == (___DIRECTION_RD|___DIRECTION_WR))
        {
          if (CLOSE_SOCKET(d->s) != 0)
            return ERR_CODE_FROM_SOCKET_CALL;
        }
    }
  else if (is_not_closed & direction & ___DIRECTION_RD)
    d->base.read_stage = ___STAGE_CLOSED;
  else if (is_not_closed & direction & ___DIRECTION_WR)
    d->base.write_stage = ___STAGE_CLOSED;

  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_udp_select_raw_virt
   ___P((___device *self,
         int for_op,
         int i,
         int pass,
         ___device_select_state *state),
        (self,
         for_op,
         i,
         pass,
         state)
___device *self;
int for_op;
int i;
int pass;
___device_select_state *state;)
{
  ___device_udp *d = ___CAST(___device_udp*,self);
  int stage = (for_op == FOR_READING
               ? d->base.read_stage
               : d->base.write_stage);

  if (pass == ___SELECT_PASS_1)
    {
      if (stage != ___STAGE_OPEN)
        {
          state->timeout = ___time_mod.time_neg_infinity;
          return ___FIX(___SELECT_SETUP_DONE);
        }
      else
        {
#ifdef USE_POSIX

          ___device_select_add_fd (state, d->s, for_op);

          return ___FIX(___SELECT_SETUP_DONE);

#endif

#ifdef USE_WIN32

          d->io_events = 0;

          return ___FIX(___NO_ERR);

#endif
        }
    }

#ifdef USE_WIN32

  else if (pass == ___SELECT_PASS_2)
    {
      if (for_op == FOR_READING)
        d->io_events |= (FD_READ | FD_CLOSE);
      else
        d->io_events |= (FD_WRITE | FD_CLOSE);

      return ___FIX(___NO_ERR);
    }
  else if (pass == ___SELECT_PASS_3)
    {
      HANDLE wait_obj = d->io_event;

      ResetEvent (wait_obj); /* ignore error */

      WSAEventSelect (d->s, wait_obj, d->io_events);

      ___device_select_add_wait_obj (state, i, wait_obj);

      return ___FIX(___SELECT_SETUP_DONE);
    }

#endif

  /* pass == ___SELECT_PASS_CHECK */

  if (stage != ___STAGE_OPEN)
    state->devs[i] = NULL;
  else
    {
#ifdef USE_POSIX

      if (for_op == FOR_READING
          ? ___FD_ISSET(d->s, state->readfds)
          : ___FD_ISSET(d->s, state->writefds))
        state->devs[i] = NULL;

#endif

#ifdef USE_WIN32

      if (state->devs_next[i] != -1)
        state->devs[i] = NULL;

#endif
    }

  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_udp_release_virt
   ___P((___device *self),
        (self)
___device *self;)
{
  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_udp_force_output_virt
   ___P((___device *self,
         int level),
        (self,
         level)
___device *self;
int level;)
{
  return ___FIX(___NO_ERR);
}

___HIDDEN ___device_udp_vtbl ___device_udp_table =
{
  {
    ___device_udp_kind,
    ___device_udp_select_raw_virt,
    ___device_udp_release_virt,
    ___device_udp_force_output_virt,
    ___device_udp_close_virt
  }
};

___SCMOBJ ___device_udp_setup_from_socket
   ___P((___device_udp **dev,
         ___device_group *dgroup,
         SOCKET_TYPE s,
         struct sockaddr *local_addr,
         SOCKET_LEN_TYPE local_addrlen,
         int direction),
        (dev,
         dgroup,
         s,
         local_addr,
         local_addrlen,
         direction)
___device_udp **dev;
___device_group *dgroup;
SOCKET_TYPE s;
struct sockaddr *local_addr;
SOCKET_LEN_TYPE local_addrlen;
int direction;)
{
  ___SCMOBJ e;
  ___device_udp *d;

#ifdef USE_FDSET_RESIZING

  if (!___fdset_resize (s, s))
    return ___FIX(___HEAP_OVERFLOW_ERR);

#endif

  d = ___CAST(___device_udp*,
              ___ALLOC_MEM(sizeof (___device_udp)));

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

  d->base.vtbl = &___device_udp_table;
  d->base.refcount = 1;
  d->base.direction = direction;
  d->base.close_direction = 0; /* prevent closing on errors */

  if (direction & ___DIRECTION_RD)
    d->base.read_stage = ___STAGE_OPEN;
  else
    d->base.read_stage = ___STAGE_CLOSED;

  if (direction & ___DIRECTION_WR)
    d->base.write_stage = ___STAGE_OPEN;
  else
    d->base.write_stage = ___STAGE_CLOSED;

  d->s = s;
  d->dest_salen = 0; /* no destination yet set */
  d->source_salen = 0; /* no message yet received */
  d->source_same_as_previous = 0;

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

  device_transfer_close_responsibility (___CAST(___device*,d));

  *dev = d;

  ___device_add_to_group (dgroup, &d->base);

  return ___FIX(___NO_ERR);
}

___SCMOBJ ___device_udp_setup_from_sockaddr
   ___P((___device_udp **dev,
         ___device_group *dgroup,
         struct sockaddr *local_addr,
         SOCKET_LEN_TYPE local_addrlen,
         int options,
         int direction),
        (dev,
         dgroup,
         local_addr,
         local_addrlen,
         options,
         direction)
___device_tcp_client **dev;
___device_group *dgroup;
struct sockaddr *local_addr;
SOCKET_LEN_TYPE local_addrlen;
int options;
int direction;)
{
  ___SCMOBJ e;
  SOCKET_TYPE s = 0;
  ___device_udp *d;

  if ((e = create_socket (&s, local_addr, local_addrlen, ___SOCK_UDP))
      != ___FIX(___NO_ERR))
    return e;

  if ((e = ___device_udp_setup_from_socket
             (&d,
              dgroup,
              s,
              local_addr,
              local_addrlen,
              direction))
      != ___FIX(___NO_ERR))
    {
      CLOSE_SOCKET(s); /* ignore error */
      return e;
    }

  device_transfer_close_responsibility (___CAST(___device*,d));

  *dev = d;

  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_udp_read_raw
   ___P((___device_udp *self,
         ___U8 *buf,
         ___SSIZE_T len,
         ___SSIZE_T *len_done),
        (self,
         buf,
         len,
         len_done)
___device_udp *self;
___U8 *buf;
___SSIZE_T len;
___SSIZE_T *len_done;)
{
#ifndef USE_NETWORKING

  return ___FIX(___UNIMPL_ERR);

#else

  ___SSIZE_T n;
  struct sockaddr sa;
  SOCKET_LEN_TYPE salen = sizeof (sa);

  if (self->base.read_stage != ___STAGE_OPEN)
    return ___FIX(___CLOSED_DEVICE_ERR);

  n = recvfrom (self->s, buf, len, 0, &sa, &salen);

  if (n < 0)
    return ERR_CODE_FROM_SOCKET_CALL;

  if (!self->source_same_as_previous ||
      !sockaddr_equal (&sa, salen, &self->source_sa, self->source_salen))
    {
      self->source_sa = sa;
      self->source_salen = salen;
      self->source_same_as_previous = 0;
    }

  *len_done = n;

  return ___FIX(___NO_ERR);

#endif
}


___HIDDEN ___SCMOBJ ___device_udp_write_raw
   ___P((___device_udp *self,
         ___U8 *buf,
         ___SSIZE_T len,
         ___SSIZE_T *len_done),
        (self,
         buf,
         len,
         len_done)
___device_udp *self;
___U8 *buf;
___SSIZE_T len;
___SSIZE_T *len_done;)
{
#ifndef USE_NETWORKING

  return ___FIX(___UNIMPL_ERR);

#else

  ___SSIZE_T n;

  if (self->base.write_stage != ___STAGE_OPEN)
    return ___FIX(___CLOSED_DEVICE_ERR);

  n = sendto (self->s, buf, len, 0, &self->dest_sa, self->dest_salen);

  /*
   * Note that some operating systems limit the size of datagrams sent.
   * For example, by default MacOS doesn't allow sending datagrams longer
   * than 9216 bytes and this can be changed with:
   *
   * sudo sysctl -w net.inet.udp.maxdgram=65535
   */

  if (n < 0)
    return ERR_CODE_FROM_SOCKET_CALL;

  *len_done = n;

  return ___FIX(___NO_ERR);

#endif
}


#endif



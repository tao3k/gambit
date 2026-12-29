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

  if (direction & ___DIRECTION_RD)
    {
#ifndef ___SINGLE_THREADED_VMS
      if (___AW_CAS (&d->base.read_stage,
                     ___STAGE_OPEN,
                     ___STAGE_CLOSED) != ___STAGE_OPEN)
        return ___FIX(___NO_ERR);
#else
      if (DEVICE_STAGE_LOAD (&d->base.read_stage) == ___STAGE_CLOSED)
        return ___FIX(___NO_ERR);
      DEVICE_STAGE_STORE (&d->base.read_stage, ___STAGE_CLOSED); /* avoid multiple closes */
#endif

#ifdef USE_WIN32

#ifndef ___SINGLE_THREADED_VMS
      ___SHARED_MEMORY_BARRIER ();
#endif
      if (d->io_event != NULL)
        SetEvent (d->io_event); /* wake select waiters; CloseHandle in release */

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
  int stage = ___CAST(int,
                      (for_op == FOR_READING
                       ? DEVICE_STAGE_LOAD (&d->base.read_stage)
                       : DEVICE_STAGE_LOAD (&d->base.write_stage)));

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
          int wsa_err;

          ResetEvent (wait_obj); /* ignore error */

          wsa_err = WSAEventSelect (d->s, wait_obj, FD_ACCEPT);

#ifndef ___SINGLE_THREADED_VMS
          ___SHARED_MEMORY_BARRIER ();
#endif
          if (wsa_err != 0 || DEVICE_STAGE_LOAD (&d->base.read_stage) != ___STAGE_OPEN)
            state->timeout = ___time_mod.time_neg_infinity;
          else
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

      if (___SELECT_FD_ISSET(state, d->s, state->readfds))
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
#ifdef USE_WIN32
  ___device_tcp_server *d = ___CAST(___device_tcp_server*,self);
  if (d->io_event != NULL)
    {
      CloseHandle (d->io_event); /* ignore error */
      d->io_event = NULL;
    }
#endif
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
  DEVICE_STAGE_STORE (&d->base.read_stage, ___STAGE_OPEN);
  DEVICE_STAGE_STORE (&d->base.write_stage, ___STAGE_CLOSED);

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

  if (DEVICE_STAGE_LOAD (&dev->base.read_stage) != ___STAGE_OPEN)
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

  if (DEVICE_STAGE_LOAD (&d->base.read_stage) != ___STAGE_CLOSED)
    is_not_closed |= ___DIRECTION_RD;

  if (DEVICE_STAGE_LOAD (&d->base.write_stage) != ___STAGE_CLOSED)
    is_not_closed |= ___DIRECTION_WR;

  if (is_not_closed == 0)
    return ___FIX(___NO_ERR);

  if ((is_not_closed & ~direction) == 0)
    {
      /* Close socket when both sides are closed. */

      DEVICE_STAGE_STORE (&d->base.read_stage, ___STAGE_CLOSED); /* avoid multiple closes */
      DEVICE_STAGE_STORE (&d->base.write_stage, ___STAGE_CLOSED);

#ifdef USE_WIN32

#ifndef ___SINGLE_THREADED_VMS
      ___SHARED_MEMORY_BARRIER ();
#endif
      if (d->io_event != NULL)
        SetEvent (d->io_event); /* wake select waiters; CloseHandle in release */

#endif

      if ((d->base.close_direction & (___DIRECTION_RD|___DIRECTION_WR))
          == (___DIRECTION_RD|___DIRECTION_WR))
        {
          if (CLOSE_SOCKET(d->s) != 0)
            return ERR_CODE_FROM_SOCKET_CALL;
        }
    }
  else if (is_not_closed & direction & ___DIRECTION_RD)
    DEVICE_STAGE_STORE (&d->base.read_stage, ___STAGE_CLOSED);
  else if (is_not_closed & direction & ___DIRECTION_WR)
    DEVICE_STAGE_STORE (&d->base.write_stage, ___STAGE_CLOSED);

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
               ? DEVICE_STAGE_LOAD (&d->base.read_stage)
               : DEVICE_STAGE_LOAD (&d->base.write_stage));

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
      int wsa_err;

      ResetEvent (wait_obj); /* ignore error */

      wsa_err = WSAEventSelect (d->s, wait_obj, d->io_events);

#ifndef ___SINGLE_THREADED_VMS
      ___SHARED_MEMORY_BARRIER ();
#endif
      if (wsa_err != 0 ||
          (for_op == FOR_READING
           ? DEVICE_STAGE_LOAD (&d->base.read_stage)
           : DEVICE_STAGE_LOAD (&d->base.write_stage)) != ___STAGE_OPEN)
        state->timeout = ___time_mod.time_neg_infinity;
      else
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
          ? ___SELECT_FD_ISSET(state, d->s, state->readfds)
          : ___SELECT_FD_ISSET(state, d->s, state->writefds))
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
#ifdef USE_WIN32
  ___device_udp *d = ___CAST(___device_udp*,self);
  if (d->io_event != NULL)
    {
      CloseHandle (d->io_event); /* ignore error */
      d->io_event = NULL;
    }
#endif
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
    DEVICE_STAGE_STORE (&d->base.read_stage, ___STAGE_OPEN);
  else
    DEVICE_STAGE_STORE (&d->base.read_stage, ___STAGE_CLOSED);

  if (direction & ___DIRECTION_WR)
    DEVICE_STAGE_STORE (&d->base.write_stage, ___STAGE_OPEN);
  else
    DEVICE_STAGE_STORE (&d->base.write_stage, ___STAGE_CLOSED);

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

  if (DEVICE_STAGE_LOAD (&self->base.read_stage) != ___STAGE_OPEN)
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

  if (DEVICE_STAGE_LOAD (&self->base.write_stage) != ___STAGE_OPEN)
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



/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Waiting for I/O to become possible on a set of devices. */

___SCMOBJ ___os_condvar_select
   ___P((___SCMOBJ devices,
         ___SCMOBJ timeout),
        (devices,
         timeout)
___SCMOBJ devices;
___SCMOBJ timeout;)
{
  ___processor_state ___ps = ___PSTATE;
  ___SCMOBJ e;
  ___time to;

  if (timeout == ___FAL)
    to = ___time_mod.time_neg_infinity;
  else if (timeout == ___TRU)
    to = ___time_mod.time_pos_infinity;
  else
    ___time_from_seconds (&to, ___F64VECTORREF(timeout,___FIX(0)));

  if (___FALSEP(devices))
    {
      e = device_select_impl (NULL, 0, 0, 0, to, 1);
    }
  else
    {
#ifdef USE_POSIX
      ___select_reactor *r =
        ___CAST(___select_reactor*, ___WORD_LOAD_ACQUIRE (&___ps->os.reactor));
      ___SCMOBJ condvar;
      int event_pos = 0;
      int write_pos = 0;
      int read_pos = 0;
      int i;
      int ready_count = 0;
      ___BOOL allow_park =
        (___MEM_ALLOCATED (devices) &&
         ___HD_TYP (___SUBTYPED_HEADER (devices)) == ___PERM);

      if (r == NULL)
        return ___FIX(___HEAP_OVERFLOW_ERR);

      condvar = ___BTQ_DEQ_NEXT_FIELD(devices);

      while (condvar != devices)
        {
          ___SCMOBJ owner = ___BTQ_OWNER_FIELD(condvar);
          ___device *dev =
            ___CAST(___device*,
                    ___FOREIGN_PTR_FIELD(___CONDVAR_NAME_FIELD(condvar)));
          int dir = ___CAST(int, ___INT(owner) >> 1);

          if (!reactor_ensure_dev_cap (r, read_pos + 1))
            {
              ___BTQ_OWNER_FIELD(condvar) = owner | ___FIX(1);
              to = ___time_mod.time_neg_infinity;
              condvar = ___BTQ_DEQ_NEXT_FIELD(condvar);
              continue;
            }

          ___BTQ_OWNER_FIELD(condvar) = owner & ~___FIX(1);
          switch (dir)
            {
            case FOR_READING:
              r->devs[read_pos] = dev;
              r->dev_dirs[read_pos] = FOR_READING;
              read_pos++;
              break;
            case FOR_WRITING:
              r->devs[read_pos] = r->devs[write_pos];
              r->dev_dirs[read_pos] = r->dev_dirs[write_pos];
              r->devs[write_pos] = dev;
              r->dev_dirs[write_pos] = FOR_WRITING;
              read_pos++;
              write_pos++;
              break;
            case FOR_EVENT:
              r->devs[read_pos] = r->devs[write_pos];
              r->dev_dirs[read_pos] = r->dev_dirs[write_pos];
              r->devs[write_pos] = r->devs[event_pos];
              r->dev_dirs[write_pos] = r->dev_dirs[event_pos];
              r->devs[event_pos] = dev;
              r->dev_dirs[event_pos] = FOR_EVENT;
              read_pos++;
              write_pos++;
              event_pos++;
              break;
            }
          condvar = ___BTQ_DEQ_NEXT_FIELD(condvar);
        }

      if (read_pos > 0)
        {
          memcpy (r->orig_devs, r->devs, (___SIZE_T)read_pos * sizeof (___device*));
          /* Borrow a refcount on every snapshotted device BEFORE releasing
           * devices' lock so concurrent close + GC finalization cannot free a
           * ___device before device_select_impl acquires device_select_mutex. */
          for (i = 0; i < read_pos; i++)
            {
              if (r->orig_devs[i] != NULL)
                device_add_ref (r->orig_devs[i]);
            }
        }

      /* Hold ZERO moving ___SCMOBJ pointers across device_select_impl so
       * Tier 3.3 blocking-FFI parking is 100% GC-moving safe. */
      ___PRIMITIVEUNLOCK(devices,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

      e = device_select_impl (r->devs,
                              read_pos - write_pos,
                              write_pos - event_pos,
                              event_pos,
                              to,
                              allow_park);

      for (i = 0; i < read_pos; i++)
        {
          if (r->devs[i] == NULL && r->orig_devs[i] != NULL)
            {
              r->ready_devs[ready_count] = r->orig_devs[i];
              r->ready_dirs[ready_count] = r->dev_dirs[i];
              ready_count++;
            }
        }

      for (i = 0; i < read_pos; i++)
        {
          if (r->orig_devs[i] != NULL)
            ___device_release (r->orig_devs[i]);
        }

      ___PRIMITIVELOCK(devices,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

      if (ready_count > 0)
        {
          ___BOOL use_hash = 0;
          int mask = 0;

          if (ready_count > 8 && reactor_ensure_hash_cap (r, ready_count))
            {
              int h;
              mask = r->hash_cap - 1;
              memset (r->hash_devs, 0, (___SIZE_T)r->hash_cap * sizeof (___device*));
              for (i = 0; i < ready_count; i++)
                {
                  ___UWORD k = (___CAST(___UWORD, r->ready_devs[i]) >> 4) ^
                               (___CAST(___UWORD, r->ready_dirs[i]) * 2654435761u);
                  h = ___CAST(int, k) & mask;
                  while (r->hash_devs[h] != NULL &&
                         !(r->hash_devs[h] == r->ready_devs[i] &&
                           r->hash_dirs[h] == r->ready_dirs[i]))
                    h = (h + 1) & mask;
                  r->hash_devs[h] = r->ready_devs[i];
                  r->hash_dirs[h] = r->ready_dirs[i];
                }
              use_hash = 1;
            }

          condvar = ___BTQ_DEQ_NEXT_FIELD(devices);
          while (condvar != devices)
            {
              ___SCMOBJ owner = ___BTQ_OWNER_FIELD(condvar);
              ___device *dev =
                ___CAST(___device*,
                        ___FOREIGN_PTR_FIELD(___CONDVAR_NAME_FIELD(condvar)));
              unsigned char dir = ___CAST(unsigned char, ___INT(owner) >> 1);
              ___BOOL hit = 0;

              if (use_hash)
                {
                  ___UWORD k = (___CAST(___UWORD, dev) >> 4) ^
                               (___CAST(___UWORD, dir) * 2654435761u);
                  int h = ___CAST(int, k) & mask;
                  while (r->hash_devs[h] != NULL)
                    {
                      if (r->hash_devs[h] == dev && r->hash_dirs[h] == dir)
                        {
                          hit = 1;
                          break;
                        }
                      h = (h + 1) & mask;
                    }
                }
              else
                {
                  for (i = 0; i < ready_count; i++)
                    {
                      if (r->ready_devs[i] == dev && r->ready_dirs[i] == dir)
                        {
                          hit = 1;
                          break;
                        }
                    }
                }

              if (hit)
                ___BTQ_OWNER_FIELD(condvar) = owner | ___FIX(1);

              condvar = ___BTQ_DEQ_NEXT_FIELD(condvar);
            }
        }
#else
      ___device *devs[MAX_CONDVARS];
      ___device *orig_devs[MAX_CONDVARS];
      ___SCMOBJ condvars[MAX_CONDVARS];
      ___SCMOBJ condvar;
      int event_pos = 0;
      int write_pos = 0;
      int read_pos = 0;
      int i;

      condvar = ___BTQ_DEQ_NEXT_FIELD(devices);

      while (condvar != devices)
        {
          ___SCMOBJ owner = ___BTQ_OWNER_FIELD(condvar);
          if (read_pos < MAX_CONDVARS-1)
            {
              ___BTQ_OWNER_FIELD(condvar) = owner & ~___FIX(1);
              switch (___INT(owner)>>1)
                {
                case FOR_READING:
                  condvars[read_pos++] = condvar;
                  break;
                case FOR_WRITING:
                  condvars[read_pos++] = condvars[write_pos];
                  condvars[write_pos++] = condvar;
                  break;
                case FOR_EVENT:
                  condvars[read_pos++] = condvars[write_pos];
                  condvars[write_pos++] = condvars[event_pos];
                  condvars[event_pos++] = condvar;
                  break;
                }
            }
          else
            {
              ___BTQ_OWNER_FIELD(condvar) = owner | ___FIX(1);
              to = ___time_mod.time_neg_infinity;
            }
          condvar = ___BTQ_DEQ_NEXT_FIELD(condvar);
        }

      for (i=0; i<read_pos; i++)
        {
          devs[i] = ___CAST(___device*,
                            ___FOREIGN_PTR_FIELD(___CONDVAR_NAME_FIELD(condvars[i])));
          orig_devs[i] = devs[i];
          if (orig_devs[i] != NULL)
            device_add_ref (orig_devs[i]);
        }

      ___PRIMITIVEUNLOCK(devices,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

      e = device_select_impl (devs,
                              read_pos - write_pos,
                              write_pos - event_pos,
                              event_pos,
                              to,
                              0);

      for (i=0; i<read_pos; i++)
        {
          if (orig_devs[i] != NULL)
            ___device_release (orig_devs[i]);
        }

      ___PRIMITIVELOCK(devices,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

      for (i=0; i<read_pos; i++)
        {
          if (devs[i] == NULL)
            {
              condvar = condvars[i];
              ___BTQ_OWNER_FIELD(condvar) |= ___FIX(1);
            }
        }
#endif
    }

  return e;
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/*
 * Decoding and encoding of a buffer of Scheme characters to a buffer
 * of bytes.
 */

#define ___C ___CS_SELECT(___U8,___U16,___U32)

___SCMOBJ ___os_port_decode_chars
   ___P((___SCMOBJ port,
         ___SCMOBJ want,
         ___SCMOBJ eof),
        (port,
         want,
         eof)
___SCMOBJ port;
___SCMOBJ want;
___SCMOBJ eof;)
{
  ___SCMOBJ e = ___FIX(___NO_ERR);
  ___SCMOBJ cbuf = ___PORT_CHAR_RBUF_FIELD(port);
  int chi = ___INT(___PORT_CHAR_RHI_FIELD(port));
  int cend = ___INT(___STRINGLENGTH(cbuf));
  ___SCMOBJ bbuf = ___PORT_BYTE_RBUF_FIELD(port);
  int blo = ___INT(___PORT_BYTE_RLO_FIELD(port));
  int bhi = ___INT(___PORT_BYTE_RHI_FIELD(port));
  int options = ___INT(___PORT_ROPTIONS_FIELD(port));
  ___C *cbuf_ptr = ___CAST(___C*,___BODY_AS(cbuf,___tSTRING));
  ___U8 *bbuf_ptr = ___CAST(___U8*,___BODY_AS(bbuf,___tU8VECTOR));
  int cbuf_avail;
  int bbuf_avail;
  int code;

  if (want != ___FAL)
    {
      int w = ___INT(want);
      if (chi+w < cend)
        cend = chi+w;
    }

  cbuf_avail = cend - chi;
  bbuf_avail = bhi - blo;

  code = chars_from_bytes (cbuf_ptr + chi,
                           &cbuf_avail,
                           bbuf_ptr + blo,
                           &bbuf_avail,
                           &options);

  /*
   * either the character buffer is full (cbuf_avail == 0) or no more
   * characters can be extracted from the byte buffer either because
   * the remaining bytes are not long enough to form a character or
   * don't form a valid character.
   */

  if (cbuf_avail == cend - chi)
    {
      if (code == ___INCOMPLETE_CHAR && eof != ___FAL)
        {
          bbuf_avail = 0; /* skip bytes up to end-of-file */
          code = ___ILLEGAL_CHAR;
        }

      if (code == ___ILLEGAL_CHAR)
        {
          if (___CHAR_ENCODING_ERRORS(options) != ___CHAR_ENCODING_ERRORS_OFF)
            e = err_code_from_char_encoding (___CHAR_ENCODING(options), 1, 0, 0);
          else
            {
#if ___UNICODE_REPLACEMENT <= ___MAX_CHR
              if (___CHAR_ENCODING_SUPPORTS_BMP(___CHAR_ENCODING(options)))
                cbuf_ptr[chi] = ___UNICODE_REPLACEMENT;
              else
#endif
                cbuf_ptr[chi] = ___UNICODE_QUESTION;

              cbuf_avail--;
            }
        }
    }

  ___WORD_STORE_RELAXED(&___PORT_CHAR_RHI_FIELD(port), ___FIX(cend - cbuf_avail));
  ___WORD_STORE_RELAXED(&___PORT_BYTE_RLO_FIELD(port), ___FIX(bhi - bbuf_avail));
  ___WORD_STORE_RELAXED(&___PORT_ROPTIONS_FIELD(port), ___FIX(options));

  return e;
}


___SCMOBJ ___os_port_encode_chars
   ___P((___SCMOBJ port),
        (port)
___SCMOBJ port;)
{
  ___SCMOBJ e = ___FIX(___NO_ERR);
  ___SCMOBJ cbuf = ___PORT_CHAR_WBUF_FIELD(port);
  int clo = ___INT(___PORT_CHAR_WLO_FIELD(port));
  int chi = ___INT(___PORT_CHAR_WHI_FIELD(port));
  ___SCMOBJ bbuf;
  int bhi;
  int bend;
  int options;
  ___C *cbuf_ptr;
  ___U8 *bbuf_ptr;
  int cbuf_avail = chi - clo;
  int bbuf_avail;
  int code;

  if (cbuf_avail <= 0)
    return e;

  bbuf = ___PORT_BYTE_WBUF_FIELD(port);
  bhi = ___INT(___PORT_BYTE_WHI_FIELD(port));
  bend = ___INT(___U8VECTORLENGTH(bbuf));
  options = ___INT(___PORT_WOPTIONS_FIELD(port));
  cbuf_ptr = ___CAST(___C*,___BODY_AS(cbuf,___tSTRING));
  bbuf_ptr = ___CAST(___U8*,___BODY_AS(bbuf,___tU8VECTOR));
  bbuf_avail = bend - bhi;

  code = chars_to_bytes (cbuf_ptr + clo,
                         &cbuf_avail,
                         bbuf_ptr + bhi,
                         &bbuf_avail,
                         &options);

  /*
   * either the character buffer is empty (cbuf_avail == 0) or there
   * is not enough space left in the byte buffer for encoding the next
   * character, or the next character is illegal for the given
   * encoding.
   */

  if (cbuf_avail == chi - clo)
    if (code == ___ILLEGAL_CHAR)
      {
        if (___CHAR_ENCODING_ERRORS(options) != ___CHAR_ENCODING_ERRORS_OFF)
          {
            cbuf_avail--; /* skip illegal char */
            e = err_code_from_char_encoding (___CHAR_ENCODING(options), 0, 0, 0);
          }
        else
          {
            ___C replacement_cbuf[1];
            int replacement_cbuf_avail = 1;

#if ___UNICODE_REPLACEMENT <= ___MAX_CHR
            if (___CHAR_ENCODING_SUPPORTS_BMP(___CHAR_ENCODING(options)))
              replacement_cbuf[0] = ___UNICODE_REPLACEMENT;
            else
#endif
              replacement_cbuf[0] = ___UNICODE_QUESTION;

            code = chars_to_bytes (replacement_cbuf,
                                   &replacement_cbuf_avail,
                                   bbuf_ptr + bend - bbuf_avail,
                                   &bbuf_avail,
                                   &options);

            /*
             * skip over the illegal character if the replacement
             * character was encoded
             */

            cbuf_avail = cbuf_avail - 1 + replacement_cbuf_avail;
          }
      }

  ___WORD_STORE_RELAXED(&___PORT_CHAR_WLO_FIELD(port), ___FIX(chi - cbuf_avail));
  ___WORD_STORE_RELAXED(&___PORT_BYTE_WHI_FIELD(port), ___FIX(bend - bbuf_avail));
  ___WORD_STORE_RELAXED(&___PORT_WOPTIONS_FIELD(port), ___FIX(options));

  return e;
}


/*---------------------------------------------------------------------------*/

/* I/O module initialization/finalization. */


___SCMOBJ ___setup_io_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SCMOBJ e = ___FIX(___NO_ERR);

#ifdef USE_POSIX
  ___ps->os.select_abort.reading_fd = -1;
  ___ps->os.select_abort.writing_fd = -1;
  ___WORD_STORE_RELEASE (&___ps->os.reactor, 0);

  if (!___fdset_init (___ps))
    return ___FIX(___HEAP_OVERFLOW_ERR);

#if defined(USE_kqueue) || defined(USE_epoll)
  {
    ___select_reactor *r = reactor_create (___ps);
    if (r == NULL)
      {
        ___fdset_cleanup (___ps);
        return ___FIX(___HEAP_OVERFLOW_ERR);
      }
    ___WORD_STORE_RELEASE (&___ps->os.reactor, ___CAST(___WORD, r));
  }
#else
  {
    ___select_reactor *r = reactor_create (___ps);
    if (r == NULL)
      {
        ___fdset_cleanup (___ps);
        return ___FIX(___HEAP_OVERFLOW_ERR);
      }
    ___WORD_STORE_RELEASE (&___ps->os.reactor, ___CAST(___WORD, r));
  }

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT
  if ((e = ___open_half_duplex_pipe (&___ps->os.select_abort, 1)) == ___FIX(___NO_ERR))
    {
      if (___set_fd_blocking_mode (___ps->os.select_abort.writing_fd, 0) < 0 ||
          ___set_fd_blocking_mode (___ps->os.select_abort.reading_fd, 0) < 0)
        {
          e = err_code_from_errno ();
          ___close_half_duplex_pipe (&___ps->os.select_abort, 2);
          ___ps->os.select_abort.reading_fd = -1;
          ___ps->os.select_abort.writing_fd = -1;
        }
    }
#endif
#endif

  if (e != ___FIX(___NO_ERR))
    {
      ___select_reactor *r =
        ___CAST(___select_reactor*, ___WORD_LOAD_ACQUIRE (&___ps->os.reactor));
      ___WORD_STORE_RELEASE (&___ps->os.reactor, 0);
      reactor_destroy (r);
      ___fdset_cleanup (___ps);
    }

#endif

#ifdef USE_WIN32
#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

  ___ps->os.select_abort =
    CreateEvent (NULL,  /* can't inherit */
                 TRUE,  /* manual reset */
                 FALSE, /* not signaled */
                 NULL); /* no name */

  if (___ps->os.select_abort == NULL)
    e = err_code_from_GetLastError ();

#endif
#endif

  return e;
}


void ___cleanup_io_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifdef USE_POSIX
  {
    ___select_reactor *r =
      ___CAST(___select_reactor*, ___WORD_LOAD_ACQUIRE (&___ps->os.reactor));
    ___WORD_STORE_RELEASE (&___ps->os.reactor, 0);
    reactor_destroy (r);
  }

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT
  if (___ps->os.select_abort.reading_fd >= 0 || ___ps->os.select_abort.writing_fd >= 0)
    {
      ___close_half_duplex_pipe (&___ps->os.select_abort, 2);
      ___ps->os.select_abort.reading_fd = -1;
      ___ps->os.select_abort.writing_fd = -1;
    }
#endif

  ___fdset_cleanup (___ps);

#endif

#ifdef USE_WIN32
#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

  CloseHandle (___ps->os.select_abort); /* ignore error */

#endif
#endif
}


___SCMOBJ ___setup_io_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#ifdef USE_POSIX
  {
    int size = 8 * sizeof (fd_set);
    if (size < MAX_CONDVARS)
      size = MAX_CONDVARS;

    ___vms->os.fdset.size = size;
    ___vms->os.fdset.overflow = 0;
  }
#endif

  return ___FIX(___NO_ERR);
}


void ___cleanup_io_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
}


___HIDDEN ___SCMOBJ io_module_setup ___PVOID
{
  ___SCMOBJ e;

  ___MUTEX_INIT (device_group_mutex);
  device_group_mutex_ready = 1;
  ___MUTEX_INIT (device_select_mutex);
  ___CONDVAR_INIT (device_select_cond);
  active_select_list = NULL;
  device_select_mutex_ready = 1;
#ifdef USE_POSIX
  ___MUTEX_INIT (process_reap_mutex);
  process_reap_mutex_ready = 1;
  ___MUTEX_INIT (process_fork_mutex);
  process_fork_mutex_ready = 1;
  sigchld_pending = 0;
  orphan_pid_list = NULL;
#endif

  if ((e = ___device_group_setup (&___io_mod.dgroup)) == ___FIX(___NO_ERR))
    {
      ___setup_child_interrupt_handling (); /* ignore error */

#ifdef USE_WIN32

#define WINSOCK_MAJOR 1
#define WINSOCK_MINOR 1

      {
        WSADATA winsock_data;

        if (!WSAStartup (MAKEWORD(WINSOCK_MAJOR, WINSOCK_MINOR), &winsock_data))
          {
            if (LOBYTE(winsock_data.wVersion) == WINSOCK_MINOR &&
                HIBYTE(winsock_data.wVersion) == WINSOCK_MAJOR)
              return ___FIX(___NO_ERR);
            WSACleanup (); /* ignore error */
          }

        e = ___FIX(___UNKNOWN_ERR);

        ___device_group_cleanup (___io_mod.dgroup);
      }

#endif
    }

  return e;
}


___HIDDEN void io_module_cleanup ___PVOID
{
  ___cleanup_child_interrupt_handling ();

#ifdef USE_WIN32

  WSACleanup (); /* ignore error */

#endif

  ___device_group_cleanup (___io_mod.dgroup);

#ifdef USE_POSIX
  if (process_reap_mutex_ready)
    {
      ___MUTEX_LOCK (process_reap_mutex);
      drain_orphan_pids_locked ();
      while (orphan_pid_list != NULL)
        {
          ___orphan_pid_node *node = orphan_pid_list;
          orphan_pid_list = node->next;
          ___FREE_MEM(node);
        }
      ___MUTEX_UNLOCK (process_reap_mutex);
      ___MUTEX_DESTROY (process_reap_mutex);
      process_reap_mutex_ready = 0;
    }
  if (process_fork_mutex_ready)
    {
      ___MUTEX_DESTROY (process_fork_mutex);
      process_fork_mutex_ready = 0;
    }
#endif
  if (device_select_mutex_ready)
    {
      ___CONDVAR_DESTROY (device_select_cond);
      ___MUTEX_DESTROY (device_select_mutex);
      active_select_list = NULL;
      device_select_mutex_ready = 0;
    }
  if (device_group_mutex_ready)
    {
      ___MUTEX_DESTROY (device_group_mutex);
      device_group_mutex_ready = 0;
    }
}



___SCMOBJ ___setup_io_module ___PVOID
{
  if (!___io_mod.setup)
    {
#ifdef USE_WIN32

      ___io_mod.always_signaled =
        CreateEvent (NULL,  /* can't inherit */
                     TRUE,  /* manual reset */
                     TRUE,  /* signaled */
                     NULL); /* no name */

      if (___io_mod.always_signaled == NULL)
        return err_code_from_GetLastError ();

#endif

      io_module_setup ();/*****************************/
      ___io_mod.setup = 1;
      return ___FIX(___NO_ERR);
    }

  return ___FIX(___UNKNOWN_ERR);
}


void ___cleanup_io_module ___PVOID
{
  if (___io_mod.setup)
    {
      io_module_cleanup ();/*****************************/

#ifdef USE_WIN32
      CloseHandle (___io_mod.always_signaled); /* ignore error */
#endif

#ifdef USE_OPENSSL
      ERR_free_strings();
      EVP_cleanup();
      CRYPTO_cleanup_all_ex_data();
#endif

      ___io_mod.setup = 0;
    }
}


/*---------------------------------------------------------------------------*/

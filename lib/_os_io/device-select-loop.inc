/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Opening and reading a directory. */

___SCMOBJ ___os_device_directory_open_path
   ___P((___SCMOBJ path,
         ___SCMOBJ ignore_hidden),
        (path,
         ignore_hidden)
___SCMOBJ path;
___SCMOBJ ignore_hidden;)
{
#ifndef ___DIR_OPEN_PATH_SUPPORTED

  return ___FIX(___UNIMPL_ERR);

#else

  ___SCMOBJ e;
  ___SCMOBJ result = ___FAL;
  ___device_directory *dev;
  void *cpath;

  if ((e = ___SCMOBJ_to_NONNULLSTRING
             (___PSA(___PSTATE)
              path,
              &cpath,
              1,
              ___CE(___DIR_OPEN_PATH_CE_SELECT),
              0))
      != ___FIX(___NO_ERR))
    result = e;
  else
    {
      ___STRING_TYPE(___DIR_OPEN_PATH_CE_SELECT) p =
        ___CAST(___STRING_TYPE(___DIR_OPEN_PATH_CE_SELECT),cpath);

      if ((e = ___device_directory_setup
                 (&dev,
                  ___global_device_group (),
                  p,
                  ___INT(ignore_hidden)))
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


___SCMOBJ ___os_device_directory_read
   ___P((___SCMOBJ dev_condvar),
        (dev_condvar)
___SCMOBJ dev_condvar;)
{
#ifndef ___DIR_OPEN_PATH_SUPPORTED

  return ___FIX(___UNIMPL_ERR);

#else

  ___SCMOBJ dev = ___CONDVAR_NAME_FIELD(dev_condvar);
  ___device_directory *d =
    ___CAST(___device_directory*, device_borrow_from_foreign (dev));
  ___SCMOBJ e;
  ___STRING_TYPE(___DIR_OPEN_PATH_CE_SELECT) name;
  ___SCMOBJ result;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  if ((e = ___device_directory_read (d, &name)) != ___FIX(___NO_ERR))
    {
      ___device_release (___CAST(___device*, d));
      return e;
    }

  if (name == NULL)
    {
      ___device_release (___CAST(___device*, d));
      return ___EOF;
    }

  e = ___STRING_to_SCMOBJ (___PSTATE, name, &result, ___RETURN_POS, ___CE(___DIR_OPEN_PATH_CE_SELECT));
  ___device_release (___CAST(___device*, d));

  if (e != ___FIX(___NO_ERR))
    return e;

  return ___release_scmobj (result);

#endif
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Opening an event-queue. */

___SCMOBJ ___os_device_event_queue_open
   ___P((___SCMOBJ selector),
        (selector)
___SCMOBJ selector;)
{
  ___SCMOBJ e;
  ___SCMOBJ result = ___FAL;
  ___device_event_queue *dev;

  if ((e = ___device_event_queue_setup
             (&dev,
              ___global_device_group (),
              selector))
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

  return ___release_scmobj (result);
}


___SCMOBJ ___os_device_event_queue_read
   ___P((___SCMOBJ dev_condvar),
        (dev_condvar)
___SCMOBJ dev_condvar;)
{
  ___SCMOBJ dev = ___CONDVAR_NAME_FIELD(dev_condvar);
  ___device_event_queue *d =
    ___CAST(___device_event_queue*, device_borrow_from_foreign (dev));
  ___SCMOBJ e;
  ___SCMOBJ result = ___FAL;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  e = ___device_event_queue_read (d, &result);
  ___device_release (___CAST(___device*, d));

  if (e != ___FIX(___NO_ERR))
    return e;

  return ___release_scmobj (result);
}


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
      ___processor_state ___ps = ___PSTATE;
      void *devices_root = NULL;
      ___BOOL allow_park = 1;

      if (___MEM_ALLOCATED (devices) &&
          ___HD_TYP (___SUBTYPED_HEADER (devices)) != ___PERM)
        {
          devices_root = ___alloc_rc (___PSA(___ps) 0);
          if (devices_root != NULL)
            ___set_data_rc (devices_root, devices);
          else
            allow_park = 0;
        }
#ifdef USE_POSIX
      {
      ___select_reactor *r =
        ___CAST(___select_reactor*, ___WORD_LOAD_ACQUIRE (&___ps->os.reactor));
      ___SCMOBJ condvar;
      int event_pos = 0;
      int write_pos = 0;
      int read_pos = 0;
      int i;

      if (r == NULL)
        {
          if (devices_root != NULL)
            ___release_rc (devices_root);
          return ___FIX(___HEAP_OVERFLOW_ERR);
        }

      condvar = ___BTQ_DEQ_NEXT_FIELD(devices);

      while (condvar != devices)
        {
#ifndef ___SINGLE_THREADED_VMS
          ___VOLATILE ___WORD *owner_ptr =
            ___CAST(___VOLATILE ___WORD*, &___BTQ_OWNER_FIELD(condvar));
          ___SCMOBJ owner = ___WORD_LOAD_ACQUIRE(owner_ptr);
#else
          ___SCMOBJ owner = ___BTQ_OWNER_FIELD(condvar);
#endif
          if (reactor_ensure_dev_cap (r, read_pos + 1))
            {
              ___device *dev =
                device_borrow_from_foreign (___CONDVAR_NAME_FIELD(condvar));
              if (dev == NULL)
                to = ___time_mod.time_neg_infinity;
#ifndef ___SINGLE_THREADED_VMS
              ___WORD_STORE_RELEASE(owner_ptr, owner & ~___FIX(1));
#else
              ___BTQ_OWNER_FIELD(condvar) = owner & ~___FIX(1);
#endif
              switch (___INT(owner)>>1)
                {
                case FOR_READING:
                  r->devs[read_pos] = dev;
                  r->orig_devs[read_pos] = dev;
                  read_pos++;
                  break;
                case FOR_WRITING:
                  r->devs[read_pos] = r->devs[write_pos];
                  r->orig_devs[read_pos] = r->orig_devs[write_pos];
                  r->devs[write_pos] = dev;
                  r->orig_devs[write_pos] = dev;
                  read_pos++;
                  write_pos++;
                  break;
                case FOR_EVENT:
                  r->devs[read_pos] = r->devs[write_pos];
                  r->orig_devs[read_pos] = r->orig_devs[write_pos];
                  r->devs[write_pos] = r->devs[event_pos];
                  r->orig_devs[write_pos] = r->orig_devs[event_pos];
                  r->devs[event_pos] = dev;
                  r->orig_devs[event_pos] = dev;
                  read_pos++;
                  write_pos++;
                  event_pos++;
                  break;
                }
            }
          else
            {
#ifndef ___SINGLE_THREADED_VMS
              ___WORD_STORE_RELEASE(owner_ptr, owner | ___FIX(1));
#else
              ___BTQ_OWNER_FIELD(condvar) = owner | ___FIX(1);
#endif
              to = ___time_mod.time_neg_infinity;
            }
          condvar = ___BTQ_DEQ_NEXT_FIELD(condvar);
        }

      /* Hold ZERO unrooted moving ___SCMOBJ pointers across device_select_impl
       * so blocking-FFI cooperative parking is 100% GC-moving safe. */
      ___PRIMITIVEUNLOCK(devices,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

      e = device_select_impl (r->devs,
                              read_pos - write_pos,
                              write_pos - event_pos,
                              event_pos,
                              to,
                              allow_park);

      if (devices_root != NULL)
        {
          devices = ___data_rc (devices_root);
          ___release_rc (devices_root);
        }

      ___PRIMITIVELOCK(devices,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

      if (read_pos > 0)
        {
          condvar = ___BTQ_DEQ_NEXT_FIELD(devices);
          while (condvar != devices)
            {
#ifndef ___SINGLE_THREADED_VMS
              ___VOLATILE ___WORD *owner_ptr =
                ___CAST(___VOLATILE ___WORD*, &___BTQ_OWNER_FIELD(condvar));
              ___SCMOBJ owner = ___WORD_LOAD_ACQUIRE(owner_ptr);
#else
              ___SCMOBJ owner = ___BTQ_OWNER_FIELD(condvar);
#endif
              int dir = ___CAST(int, ___INT(owner) >> 1);
              int lo = 0;
              int hi = 0;
              ___BOOL ready = 0;
              ___device *cdev =
                device_borrow_from_foreign (___CONDVAR_NAME_FIELD(condvar));

              if (cdev == NULL)
                {
                  ready = 1;
                }
              else
                {
                  if (dir == FOR_EVENT)
                    { lo = 0; hi = event_pos; }
                  else if (dir == FOR_WRITING)
                    { lo = event_pos; hi = write_pos; }
                  else if (dir == FOR_READING)
                    { lo = write_pos; hi = read_pos; }

                  for (i = lo; i < hi; i++)
                    {
                      if (r->devs[i] == NULL && r->orig_devs[i] == cdev)
                        {
                          ready = 1;
                          break;
                        }
                    }
                  ___device_release (cdev);
                }

              if (ready)
                {
#ifndef ___SINGLE_THREADED_VMS
                  ___WORD_STORE_RELEASE(owner_ptr, owner | ___FIX(1));
#else
                  ___BTQ_OWNER_FIELD(condvar) = owner | ___FIX(1);
#endif
                }
              condvar = ___BTQ_DEQ_NEXT_FIELD(condvar);
            }

          for (i = 0; i < read_pos; i++)
            {
              if (r->orig_devs[i] != NULL)
                ___device_release (r->orig_devs[i]);
            }
        }
      }
#else
      {
      ___device *devs[MAX_CONDVARS];
      ___device *orig_devs[MAX_CONDVARS];
      ___SCMOBJ condvar;
      int event_pos = 0;
      int write_pos = 0;
      int read_pos = 0;
      int i;

      condvar = ___BTQ_DEQ_NEXT_FIELD(devices);

      while (condvar != devices)
        {
#ifndef ___SINGLE_THREADED_VMS
          ___VOLATILE ___WORD *owner_ptr =
            ___CAST(___VOLATILE ___WORD*, &___BTQ_OWNER_FIELD(condvar));
          ___SCMOBJ owner = ___WORD_LOAD_ACQUIRE(owner_ptr);
#else
          ___SCMOBJ owner = ___BTQ_OWNER_FIELD(condvar);
#endif
          if (read_pos < MAX_CONDVARS-1)
            {
              ___device *dev =
                device_borrow_from_foreign (___CONDVAR_NAME_FIELD(condvar));
              if (dev == NULL)
                to = ___time_mod.time_neg_infinity;
#ifndef ___SINGLE_THREADED_VMS
              ___WORD_STORE_RELEASE(owner_ptr, owner & ~___FIX(1));
#else
              ___BTQ_OWNER_FIELD(condvar) = owner & ~___FIX(1);
#endif
              switch (___INT(owner)>>1)
                {
                case FOR_READING:
                  devs[read_pos] = dev;
                  orig_devs[read_pos] = dev;
                  read_pos++;
                  break;
                case FOR_WRITING:
                  devs[read_pos] = devs[write_pos];
                  orig_devs[read_pos] = orig_devs[write_pos];
                  devs[write_pos] = dev;
                  orig_devs[write_pos] = dev;
                  read_pos++;
                  write_pos++;
                  break;
                case FOR_EVENT:
                  devs[read_pos] = devs[write_pos];
                  orig_devs[read_pos] = orig_devs[write_pos];
                  devs[write_pos] = devs[event_pos];
                  orig_devs[write_pos] = orig_devs[event_pos];
                  devs[event_pos] = dev;
                  orig_devs[event_pos] = dev;
                  read_pos++;
                  write_pos++;
                  event_pos++;
                  break;
                }
            }
          else
            {
#ifndef ___SINGLE_THREADED_VMS
              ___WORD_STORE_RELEASE(owner_ptr, owner | ___FIX(1));
#else
              ___BTQ_OWNER_FIELD(condvar) = owner | ___FIX(1);
#endif
              to = ___time_mod.time_neg_infinity;
            }
          condvar = ___BTQ_DEQ_NEXT_FIELD(condvar);
        }

      ___PRIMITIVEUNLOCK(devices,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

      e = device_select_impl (devs,
                              read_pos - write_pos,
                              write_pos - event_pos,
                              event_pos,
                              to,
                              allow_park);

      if (devices_root != NULL)
        {
          devices = ___data_rc (devices_root);
          ___release_rc (devices_root);
        }

      ___PRIMITIVELOCK(devices,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

      if (read_pos > 0)
        {
          condvar = ___BTQ_DEQ_NEXT_FIELD(devices);
          while (condvar != devices)
            {
#ifndef ___SINGLE_THREADED_VMS
              ___VOLATILE ___WORD *owner_ptr =
                ___CAST(___VOLATILE ___WORD*, &___BTQ_OWNER_FIELD(condvar));
              ___SCMOBJ owner = ___WORD_LOAD_ACQUIRE(owner_ptr);
#else
              ___SCMOBJ owner = ___BTQ_OWNER_FIELD(condvar);
#endif
              int dir = ___CAST(int, ___INT(owner) >> 1);
              int lo = 0;
              int hi = 0;
              ___BOOL ready = 0;
              ___device *cdev =
                device_borrow_from_foreign (___CONDVAR_NAME_FIELD(condvar));

              if (cdev == NULL)
                {
                  ready = 1;
                }
              else
                {
                  if (dir == FOR_EVENT)
                    { lo = 0; hi = event_pos; }
                  else if (dir == FOR_WRITING)
                    { lo = event_pos; hi = write_pos; }
                  else if (dir == FOR_READING)
                    { lo = write_pos; hi = read_pos; }

                  for (i = lo; i < hi; i++)
                    {
                      if (devs[i] == NULL && orig_devs[i] == cdev)
                        {
                          ready = 1;
                          break;
                        }
                    }
                  ___device_release (cdev);
                }

              if (ready)
                {
#ifndef ___SINGLE_THREADED_VMS
                  ___WORD_STORE_RELEASE(owner_ptr, owner | ___FIX(1));
#else
                  ___BTQ_OWNER_FIELD(condvar) = owner | ___FIX(1);
#endif
                }
              condvar = ___BTQ_DEQ_NEXT_FIELD(condvar);
            }

          for (i = 0; i < read_pos; i++)
            {
              if (orig_devs[i] != NULL)
                ___device_release (orig_devs[i]);
            }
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

  ___WORD_STORE_RELAXED(
    ___CAST(___VOLATILE ___WORD*, &___PORT_CHAR_RHI_FIELD(port)),
    ___FIX(cend - cbuf_avail));
  ___WORD_STORE_RELAXED(
    ___CAST(___VOLATILE ___WORD*, &___PORT_BYTE_RLO_FIELD(port)),
    ___FIX(bhi - bbuf_avail));
  ___WORD_STORE_RELAXED(
    ___CAST(___VOLATILE ___WORD*, &___PORT_ROPTIONS_FIELD(port)),
    ___FIX(options));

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
  ___SCMOBJ bbuf = ___PORT_BYTE_WBUF_FIELD(port);
  int bhi = ___INT(___PORT_BYTE_WHI_FIELD(port));
  int bend = ___INT(___U8VECTORLENGTH(bbuf));
  int options = ___INT(___PORT_WOPTIONS_FIELD(port));
  ___C *cbuf_ptr = ___CAST(___C*,___BODY_AS(cbuf,___tSTRING));
  ___U8 *bbuf_ptr = ___CAST(___U8*,___BODY_AS(bbuf,___tU8VECTOR));
  int cbuf_avail;
  int bbuf_avail;
  int code;

  cbuf_avail = chi - clo;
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

  ___WORD_STORE_RELAXED(
    ___CAST(___VOLATILE ___WORD*, &___PORT_CHAR_WLO_FIELD(port)),
    ___FIX(chi - cbuf_avail));
  ___WORD_STORE_RELAXED(
    ___CAST(___VOLATILE ___WORD*, &___PORT_BYTE_WHI_FIELD(port)),
    ___FIX(bend - bbuf_avail));
  ___WORD_STORE_RELAXED(
    ___CAST(___VOLATILE ___WORD*, &___PORT_WOPTIONS_FIELD(port)),
    ___FIX(options));

  return e;
}



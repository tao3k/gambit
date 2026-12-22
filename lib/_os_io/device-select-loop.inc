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
  ___SCMOBJ result;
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
    ___CAST(___device_directory*,___FOREIGN_PTR_FIELD(dev));
  ___SCMOBJ e;
  ___STRING_TYPE(___DIR_OPEN_PATH_CE_SELECT) name;
  ___SCMOBJ result;

  if ((e = ___device_directory_read (d, &name)) != ___FIX(___NO_ERR))
    return e;

  if (name == NULL)
    return ___EOF;

  if ((e = ___STRING_to_SCMOBJ (___PSTATE, name, &result, ___RETURN_POS, ___CE(___DIR_OPEN_PATH_CE_SELECT) ))
      != ___FIX(___NO_ERR))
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
  ___SCMOBJ result;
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
    ___CAST(___device_event_queue*,___FOREIGN_PTR_FIELD(dev));
  ___SCMOBJ e;
  ___SCMOBJ result;

  if ((e = ___device_event_queue_read (d, &result)) != ___FIX(___NO_ERR))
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
      e = ___device_select (NULL, 0, 0, 0, to);
    }
  else
    {
      ___device *local_devs[MAX_CONDVARS];
      ___SCMOBJ local_condvars[MAX_CONDVARS];
      ___device **devs = local_devs;
      ___SCMOBJ *condvars = local_condvars;
      int capacity = MAX_CONDVARS;
      ___SCMOBJ condvar;
      int event_pos = 0;
      int write_pos = 0;
      int read_pos = 0;
      int i;

      e = ___FIX(___HEAP_OVERFLOW_ERR);

      condvar = ___BTQ_DEQ_NEXT_FIELD(devices);

      while (condvar != devices)
        {
          ___SCMOBJ owner = ___BTQ_OWNER_FIELD(condvar);

          /* A full scratch array does not make the remaining devices
             ready. Grow only on overflow, without a second deque walk. */
          if (read_pos == capacity)
            {
              ___SCMOBJ *larger;
              if (capacity > INT_MAX / 2 ||
                  (___SIZE_T)capacity > (___SIZE_T)-1 / (2 * sizeof (___SCMOBJ)))
                goto cleanup;
              capacity *= 2;
              larger = ___CAST(___SCMOBJ*, ___ALLOC_MEM(capacity * sizeof (___SCMOBJ)));
              if (larger == NULL)
                goto cleanup;
              memcpy (larger, condvars, read_pos * sizeof (___SCMOBJ));
              if (condvars != local_condvars)
                ___FREE_MEM(condvars);
              condvars = larger;
            }

          ___BTQ_OWNER_FIELD(condvar) = owner & ~___FIX(1);
          switch (___INT(owner)>>1)
            {
            case FOR_READING:
              condvars[read_pos++] = condvar;
              break;
            case FOR_WRITING:
              if (read_pos != write_pos)
                condvars[read_pos] = condvars[write_pos];
              read_pos++;
              condvars[write_pos++] = condvar;
              break;
            case FOR_EVENT:
              if (read_pos != write_pos)
                condvars[read_pos] = condvars[write_pos];
              read_pos++;
              if (write_pos != event_pos)
                condvars[write_pos] = condvars[event_pos];
              write_pos++;
              condvars[event_pos++] = condvar;
              break;
            }
          condvar = ___BTQ_DEQ_NEXT_FIELD(condvar);
        }

      if (read_pos > MAX_CONDVARS)
        {
          if ((___SIZE_T)read_pos > (___SIZE_T)-1 / sizeof (___device*))
            goto cleanup;
          devs = ___CAST(___device**, ___ALLOC_MEM(read_pos * sizeof (___device*)));
          if (devs == NULL)
            goto cleanup;
        }

      for (i=0; i<read_pos; i++)
        {
          devs[i] = ___CAST(___device*,
                            ___FOREIGN_PTR_FIELD(___CONDVAR_NAME_FIELD(condvars[i])));
        }

      ___PRIMITIVEUNLOCK(devices,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

      e = ___device_select (devs,
                            read_pos - write_pos,
                            write_pos - event_pos,
                            event_pos,
                            to);

      ___PRIMITIVELOCK(devices,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

      for (i=0; i<read_pos; i++)
        {
          if (devs[i] == NULL)
            {
              condvar = condvars[i];
              ___BTQ_OWNER_FIELD(condvar) |= ___FIX(1);
            }
        }

    cleanup:
      if (devs != NULL && devs != local_devs)
        ___FREE_MEM(devs);
      if (condvars != local_condvars)
        ___FREE_MEM(condvars);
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

  ___PORT_CHAR_RHI_FIELD(port) = ___FIX(cend - cbuf_avail);
  ___PORT_BYTE_RLO_FIELD(port) = ___FIX(bhi - bbuf_avail);
  ___PORT_ROPTIONS_FIELD(port) = ___FIX(options);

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

  ___PORT_CHAR_WLO_FIELD(port) = ___FIX(chi - cbuf_avail);
  ___PORT_BYTE_WHI_FIELD(port) = ___FIX(bend - bbuf_avail);
  ___PORT_WOPTIONS_FIELD(port) = ___FIX(options);

  return e;
}



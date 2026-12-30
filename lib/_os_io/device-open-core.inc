/*---------------------------------------------------------------------------*/

/* Device operations. */

___SCMOBJ ___os_device_kind
   ___P((___SCMOBJ dev),
        (dev)
___SCMOBJ dev;)
{
  ___device *d = device_borrow_from_foreign (dev);
  ___SCMOBJ res;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  res = ___FIX(___device_kind (d));
  ___device_release (d);
  return res;
}


___SCMOBJ ___os_device_force_output
   ___P((___SCMOBJ dev_condvar,
         ___SCMOBJ level),
        (dev_condvar,
         level)
___SCMOBJ dev_condvar;
___SCMOBJ level;)
{
  ___SCMOBJ dev = ___CONDVAR_NAME_FIELD(dev_condvar);
  ___device *d = device_borrow_from_foreign (dev);
  ___SCMOBJ res;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  res = ___device_force_output (d, ___INT(level));
  ___device_release (d);
  return res;
}


___SCMOBJ ___os_device_close
   ___P((___SCMOBJ dev,
         ___SCMOBJ direction),
        (dev,
         direction)
___SCMOBJ dev;
___SCMOBJ direction;)
{
  ___device *d = device_borrow_from_foreign (dev);
  ___SCMOBJ res;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  res = ___device_close (d, ___INT(direction));
  ___device_release (d);
  return res;
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Stream device operations. */

___SCMOBJ ___os_device_stream_seek
   ___P((___SCMOBJ dev_condvar,
         ___SCMOBJ pos,
         ___SCMOBJ whence),
        (dev_condvar,
         pos,
         whence)
___SCMOBJ dev_condvar;
___SCMOBJ pos;
___SCMOBJ whence;)
{
  ___SCMOBJ dev = ___CONDVAR_NAME_FIELD(dev_condvar);
  ___device_stream *d =
    ___CAST(___device_stream*, device_borrow_from_foreign (dev));
  ___SSIZE_T p;
  ___SCMOBJ e;
  ___SCMOBJ result;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  if ((e = ___SCMOBJ_to_SSIZE_T (___PSA(___PSTATE) pos, &p, 2)) == ___FIX(___NO_ERR))
    e = ___device_stream_seek (d, &p, ___INT(whence));

  ___device_release (___CAST(___device*, d));

  if (e != ___FIX(___NO_ERR) ||
      (e = ___SSIZE_T_to_SCMOBJ (___PSTATE, p, &result, ___RETURN_POS)) != ___FIX(___NO_ERR))
    result = e;
  /* TODO: check if ___release_scmobj (...); needed to avoid memory leak */

  return result;
}


___SCMOBJ ___os_device_stream_read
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
  ___SCMOBJ dev = ___CONDVAR_NAME_FIELD(dev_condvar);
  ___device_stream *d =
    ___CAST(___device_stream*, device_borrow_from_foreign (dev));
  ___stream_index len_done;
  ___SCMOBJ e;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  e = ___device_stream_read
        (d,
         ___CAST(___U8*,___BODY_AS(buffer,___tU8VECTOR)) + ___INT(lo),
         ___INT(hi) - ___INT(lo),
         &len_done);

  ___device_release (___CAST(___device*, d));

  if (e == ___FIX(___NO_ERR))
    return ___FIX(len_done);

  return e;
}


___SCMOBJ ___os_device_stream_write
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
  ___SCMOBJ dev = ___CONDVAR_NAME_FIELD(dev_condvar);
  ___device_stream *d =
    ___CAST(___device_stream*, device_borrow_from_foreign (dev));
  ___stream_index len_done;
  ___SCMOBJ e;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  e = ___device_stream_write
        (d,
         ___CAST(___U8*,___BODY_AS(buffer,___tU8VECTOR)) + ___INT(lo),
         ___INT(hi) - ___INT(lo),
         &len_done);

  ___device_release (___CAST(___device*, d));

  if (e == ___FIX(___NO_ERR))
    return ___FIX(len_done);

  return e;
}


___SCMOBJ ___os_device_stream_width
   ___P((___SCMOBJ dev_condvar),
        (dev_condvar)
___SCMOBJ dev_condvar;)
{
  ___SCMOBJ dev = ___CONDVAR_NAME_FIELD(dev_condvar);
  ___device_stream *d =
    ___CAST(___device_stream*, device_borrow_from_foreign (dev));
  ___SCMOBJ res;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  res = ___device_stream_width (d);
  ___device_release (___CAST(___device*, d));
  return res;
}


___SCMOBJ ___os_device_stream_default_options
   ___P((___SCMOBJ dev),
        (dev)
___SCMOBJ dev;)
{
  ___device_stream *d =
    ___CAST(___device_stream*, device_borrow_from_foreign (dev));
  ___SCMOBJ res;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  res = ___device_stream_default_options (d);
  ___device_release (___CAST(___device*, d));
  return res;
}


___SCMOBJ ___os_device_stream_options_set
   ___P((___SCMOBJ dev,
         ___SCMOBJ options),
        (dev,
         options)
___SCMOBJ dev;
___SCMOBJ options;)
{
  ___device_stream *d =
    ___CAST(___device_stream*, device_borrow_from_foreign (dev));
  ___SCMOBJ res;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  res = ___device_stream_options_set (d, options);
  ___device_release (___CAST(___device*, d));
  return res;
}


/*   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   -   */

/* Raw device file descriptors */

typedef struct ___device_raw_struct
  {
    ___device base;

#ifdef USE_POSIX
    int fd;
#endif

#ifdef USE_WIN32
    HANDLE h;
#endif

  } ___device_raw;

typedef struct ___device_raw_vtbl_struct
  {
    ___device_vtbl base;
  } ___device_raw_vtbl;


___HIDDEN int ___device_raw_kind
   ___P((___device *self),
        (self)
___device *self;)
{
  return ___RAW_DEVICE_KIND;
}

___HIDDEN ___SCMOBJ ___device_raw_close_virt
   ___P((___device *self,
         int direction),
        (self,
         direction)
        ___device *self;
        int direction;)
{
  ___device_raw *d = ___CAST(___device_raw*,self);
  int is_not_closed = 0;

  if (DEVICE_STAGE_LOAD (&d->base.read_stage) != ___STAGE_CLOSED)
    is_not_closed |= ___DIRECTION_RD;

  if (DEVICE_STAGE_LOAD (&d->base.write_stage) != ___STAGE_CLOSED)
    is_not_closed |= ___DIRECTION_WR;

  if (is_not_closed == 0)
    return ___FIX(___NO_ERR);

  if ((is_not_closed & ~direction) == 0)
    {
      DEVICE_STAGE_STORE (&d->base.read_stage, ___STAGE_CLOSED); /* avoid multiple closes */
      DEVICE_STAGE_STORE (&d->base.write_stage, ___STAGE_CLOSED);

#ifdef USE_POSIX
      if ((d->base.close_direction & d->base.direction) != 0 &&
          ___close_no_EINTR (d->fd) < 0)
        return err_code_from_errno ();
#endif

#ifdef USE_WIN32
      if ((d->base.close_direction & d->base.direction) != 0 &&
          !CloseHandle (d->h))
        return err_code_from_GetLastError ();
#endif

    }
  else if (is_not_closed & direction & ___DIRECTION_RD)
    DEVICE_STAGE_STORE (&d->base.read_stage, ___STAGE_CLOSED);
  else if (is_not_closed & direction & ___DIRECTION_WR)
    DEVICE_STAGE_STORE (&d->base.write_stage, ___STAGE_CLOSED);

  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_raw_select_raw_virt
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
  ___device_raw *d = ___CAST(___device_raw*,self);
  int stage = (for_op == FOR_READING
               ? DEVICE_STAGE_LOAD (&d->base.read_stage)
               : DEVICE_STAGE_LOAD (&d->base.write_stage));

  if (pass == ___SELECT_PASS_1)
    {
      if (stage != ___STAGE_OPEN)
        state->timeout = ___time_mod.time_neg_infinity;
      else
        {
#ifndef USE_POSIX
#ifndef USE_WIN32

        state->timeout = ___time_mod.time_neg_infinity;

#endif
#endif

#ifdef USE_POSIX
          ___device_select_add_fd (state, d->fd, for_op);
#endif
        }
      return ___FIX(___SELECT_SETUP_DONE);
    }

  /* pass == ___SELECT_PASS_CHECK */

  if (stage != ___STAGE_OPEN)
    state->devs[i] = NULL;
  else
    {
#ifndef USE_POSIX
#ifndef USE_WIN32

      state->devs[i] = NULL;

#endif
#endif

#ifdef USE_POSIX

      if (for_op == FOR_READING
           ? ___SELECT_FD_ISSET(state, d->fd, state->readfds)
           : ___SELECT_FD_ISSET(state, d->fd, state->writefds))
        state->devs[i] = NULL;

#endif

#ifdef USE_WIN32

      if (state->devs_next[i] != -1)
        state->devs[i] = NULL;

#endif
    }

  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_raw_release_virt
   ___P((___device *self),
        (self)
___device *self;)
{
  return ___FIX(___NO_ERR);
}

___HIDDEN ___SCMOBJ ___device_raw_force_output_virt
   ___P((___device *self,
         int level),
        (self,
         level)
___device *self;
int level;)
{
  return ___FIX(___NO_ERR);
}

___HIDDEN ___device_raw_vtbl ___device_raw_table =
{
  {
    ___device_raw_kind,
    ___device_raw_select_raw_virt,
    ___device_raw_release_virt,
    ___device_raw_force_output_virt,
    ___device_raw_close_virt
  }
};

#ifdef USE_POSIX

___SCMOBJ ___device_raw_setup_from_fd
   ___P((___device_raw **dev,
         ___device_group *dgroup,
         int fd,
         int direction),
        (dev,
         dgroup,
         fd,
         direction)
___device_raw **dev;
___device_group *dgroup;
int fd;
int direction;)
{
  ___device_raw *d;

#ifdef USE_FDSET_RESIZING

  if (!___fdset_resize (fd, fd))
    return ___FIX(___HEAP_OVERFLOW_ERR);

#endif

  d = ___CAST(___device_raw*,
              ___ALLOC_MEM(sizeof (___device_raw)));

  if (d == NULL)
    return ___FIX(___HEAP_OVERFLOW_ERR);


  d->base.vtbl = &___device_raw_table;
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

  d->fd = fd;

  device_transfer_close_responsibility (___CAST(___device*,d));

  *dev = d;

  ___device_add_to_group (dgroup, &d->base);

  return ___FIX(___NO_ERR);
}
#endif

___SCMOBJ ___os_device_raw_open_from_fd
   ___P((___SCMOBJ fd,
         ___SCMOBJ flags),
        (fd,
         flags)
___SCMOBJ fd;
___SCMOBJ flags;)
{

#ifdef USE_POSIX
  ___SCMOBJ e;
  ___device_raw *dev;
  ___SCMOBJ result;

  int ifd;
  int fl;
  int direction;

  device_translate_flags (___INT(flags),
                          &fl,
                          &direction);

  ifd = ___INT(fd);

  if ((e = ___device_raw_setup_from_fd
             (&dev,
              ___global_device_group (),
              ifd,
              direction))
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

#else

  return ___FIX(___UNIMPL_ERR);

#endif
}

___SCMOBJ ___os_device_release_fd
   ___P((___SCMOBJ dev),
        (dev)
___SCMOBJ dev;)
{
  ___device *d = device_borrow_from_foreign (dev);
  ___SCMOBJ res;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  if (___device_kind (d) == ___RAW_DEVICE_KIND)
    {
      d->close_direction = 0;
      DEVICE_STAGE_STORE (&d->read_stage, ___STAGE_CLOSED);
      DEVICE_STAGE_STORE (&d->write_stage, ___STAGE_CLOSED);
      res = ___FIX(___NO_ERR);
    }
  else
    res = ___FIX(___UNIMPL_ERR);

  ___device_release (d);
  return res;
}

/* Opening a predefined device (stdin, stdout, stderr, console, etc). */

___SCMOBJ ___os_device_stream_open_predefined
   ___P((___SCMOBJ index,
         ___SCMOBJ flags),
        (index,
         flags)
___SCMOBJ index;
___SCMOBJ flags;)
{
  /*
   * The parameter "index" identifies the stream which is to be
   * associated with the returned device.  The stream must be
   * currently open.  The responsibility for closing the stream is not
   * transferred to the runtime system because the client may have to
   * do I/O on the stream after the runtime system terminates (for
   * example output on stdout).
   */

  ___SCMOBJ e;
  ___device_stream *dev;
  ___SCMOBJ result;

#ifndef USE_POSIX
#ifndef USE_WIN32

  char *mode;
  int direction;
  int io_settings = 0; /* no specific io_settings */
  ___FILE *stream;

  device_translate_flags (___INT(flags),
                          &mode,
                          &direction);

  switch (___INT(index))
    {
    case -4:
      {
        ___device_tty *d;

        if ((e = ___device_tty_setup_console
                   (&d,
                    ___global_device_group (),
                    direction))
            != ___FIX(___NO_ERR))
          return e;

        dev = ___CAST(___device_stream*,d);

        break;
      }

    default:
      {
        int stdio_settings =
          ___GSTATE->setup_params.io_settings[___IO_SETTINGS_STDIO];

        switch (___INT(index))
          {
          case -1:
            stream = ___stdin;
            io_settings =
              ___GSTATE->setup_params.io_settings[___IO_SETTINGS_STDIN];
            io_settings = ___io_settings_merge (io_settings, stdio_settings);
            break;
          case -2:
            stream = ___stdout;
            io_settings =
              ___GSTATE->setup_params.io_settings[___IO_SETTINGS_STDOUT];
            io_settings = ___io_settings_merge (io_settings, stdio_settings);
            break;
          case -3:
            stream = ___stderr;
            io_settings =
              ___GSTATE->setup_params.io_settings[___IO_SETTINGS_STDERR];
            io_settings = ___io_settings_merge (io_settings, stdio_settings);
            break;
          default:
            if (___INT(index) >= 0 && ___INT(index) <= 2)
              {
                io_settings =
                  ___GSTATE->setup_params.io_settings[___IO_SETTINGS_STDIN+___INT(index)];
                io_settings = ___io_settings_merge (io_settings, stdio_settings);
              }
            stream = fdopen (___INT(index), mode);
            break;
          }

        if ((e = ___device_stream_setup_from_stream
                   (&dev,
                    ___global_device_group (),
                    stream,
                    ___NONE_KIND,
                    direction,
                    io_settings))
            != ___FIX(___NO_ERR))
          return e;

        break;
      }
    }

#endif
#endif

#ifdef USE_POSIX

  int fl;
  int direction;
  int io_settings = 0; /* no specific io_settings */
  int fd;

  device_translate_flags (___INT(flags),
                          &fl,
                          &direction);

  switch (___INT(index))
    {
    case -4:
      {
        ___device_tty *d;

        if ((e = ___device_tty_setup_console
                   (&d,
                    ___global_device_group (),
                    direction))
            != ___FIX(___NO_ERR))
          return e;

        dev = ___CAST(___device_stream*,d);

        break;
      }

    default:
      {
        int stdio_settings =
          ___GSTATE->setup_params.io_settings[___IO_SETTINGS_STDIO];

        switch (___INT(index))
          {
          case -1:
            fd = STDIN_FILENO;
            io_settings =
              ___GSTATE->setup_params.io_settings[___IO_SETTINGS_STDIN];
            io_settings = ___io_settings_merge (io_settings, stdio_settings);
            break;
          case -2:
            fd = STDOUT_FILENO;
            io_settings =
              ___GSTATE->setup_params.io_settings[___IO_SETTINGS_STDOUT];
            io_settings = ___io_settings_merge (io_settings, stdio_settings);
            break;
          case -3:
            fd = STDERR_FILENO;
            io_settings =
              ___GSTATE->setup_params.io_settings[___IO_SETTINGS_STDERR];
            io_settings = ___io_settings_merge (io_settings, stdio_settings);
            break;
          default:
            fd = ___INT(index);
            if (fd >= 0 && fd <= 2)
              {
                io_settings =
                  ___GSTATE->setup_params.io_settings[___IO_SETTINGS_STDIN+fd];
                io_settings = ___io_settings_merge (io_settings, stdio_settings);
              }
            break;
          }

        if ((e = ___device_stream_setup_from_fd
                   (&dev,
                    ___global_device_group (),
                    fd,
                    ___NONE_KIND,
                    direction,
                    io_settings))
            != ___FIX(___NO_ERR))
          return e;

        break;
      }
    }

#endif

#ifdef USE_WIN32

  DWORD access_mode;
  DWORD share_mode;
  DWORD creation_mode;
  DWORD attributes;
  int direction;
  int io_settings = 0; /* no specific io_settings */
  HANDLE h;

  device_translate_flags (___INT(flags),
                          &access_mode,
                          &share_mode,
                          &creation_mode,
                          &attributes,
                          &direction);

  switch (___INT(index))
    {
    case -4:
    open_console:
      {
        ___device_tty *d;

        if ((e = ___device_tty_setup_console
                   (&d,
                    ___global_device_group (),
                    direction))
            != ___FIX(___NO_ERR))
          return e;

        dev = ___CAST(___device_stream*,d);

        break;
      }

    default:
      {
        int stdio_settings =
          ___GSTATE->setup_params.io_settings[___IO_SETTINGS_STDIO];

        switch (___INT(index))
          {
          default:
          case -1:
            h = GetStdHandle (STD_INPUT_HANDLE);
            io_settings =
              ___GSTATE->setup_params.io_settings[___IO_SETTINGS_STDIN];
            io_settings = ___io_settings_merge (io_settings, stdio_settings);
            break;
          case -2:
            h = GetStdHandle (STD_OUTPUT_HANDLE);
            io_settings =
              ___GSTATE->setup_params.io_settings[___IO_SETTINGS_STDOUT];
            io_settings = ___io_settings_merge (io_settings, stdio_settings);
            break;
          case -3:
            h = GetStdHandle (STD_ERROR_HANDLE);
            io_settings =
              ___GSTATE->setup_params.io_settings[___IO_SETTINGS_STDERR];
            io_settings = ___io_settings_merge (io_settings, stdio_settings);
            break;
          }

        if (h == INVALID_HANDLE_VALUE)
          return err_code_from_GetLastError ();

        if (GetFileType (h) == FILE_TYPE_UNKNOWN)
          goto open_console;

        if ((e = ___device_stream_setup_from_handle
                   (&dev,
                    ___global_device_group (),
                    h,
                    0,
                    ___NONE_KIND,
                    direction,
                    io_settings))
            != ___FIX(___NO_ERR))
          return e;

        break;
      }
    }

#endif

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
}



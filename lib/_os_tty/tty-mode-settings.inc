/*---------------------------------------------------------------------------*/

/* TTY mode setting */


___HIDDEN ___SCMOBJ ___device_tty_mode_get
   ___P((___device_tty *self),
        (self)
___device_tty *self;)
{
  ___device_tty *d = self;

#ifdef USE_POSIX

  int fd = d->fd;

  if (fd < 0)
    return ___FIX(___NO_ERR);

#else

#if defined(USE_tcgetsetattr) || defined(USE_fcntl)

  int fd = 0; /* fileno(___stdin) */

#endif

#endif

#ifdef USE_tcgetsetattr

#ifdef ___DEBUG_TTY

  ___printf ("tcgetattr  fd = %d\n", fd);

#endif

  if (tcgetattr (fd, &d->initial_termios) < 0)
    return err_code_from_errno ();

#ifdef ___DEBUG_TTY

  ___printf ("___device_tty_mode_get  fd = %d\n", fd);
  ___printf ("  d->initial_termios.c_iflag = 0x%08x\n", d->initial_termios.c_iflag);
  ___printf ("  d->initial_termios.c_oflag = 0x%08x\n", d->initial_termios.c_oflag);
  ___printf ("  d->initial_termios.c_lflag = 0x%08x\n", d->initial_termios.c_lflag);

#endif

#endif

#ifdef USE_fcntl

  if ((d->initial_flags = fcntl (fd, F_GETFL, 0)) < 0)
    return err_code_from_errno ();

  d->initial_flags &= ~O_NONBLOCK; // force returning to blocking mode

#endif

#ifdef USE_WIN32

  if (!GetConsoleMode (d->hin, &d->hin_initial_mode) ||
      !GetConsoleMode (d->hout, &d->hout_initial_mode) ||
      !GetConsoleScreenBufferInfo (d->hout, &d->hout_initial_info))
    return err_code_from_GetLastError ();

#endif

  return ___FIX(___NO_ERR);
}


___HIDDEN ___SCMOBJ ___device_tty_mode_save
   ___P((___device_tty *self),
        (self)
___device_tty *self;)
{
  ___device_tty *d = self;
  ___SCMOBJ e;

  ___MUTEX_LOCK(___tty_mod.mode_save_stack_mut);

  if ((e = ___device_tty_mode_get (d)) == ___FIX(___NO_ERR))
    {
      d->mode_save_stack_next = ___tty_mod.mode_save_stack;
      ___tty_mod.mode_save_stack = d;

      d->stage = TTY_STAGE_MODE_NOT_SET;
    }

  ___MUTEX_UNLOCK(___tty_mod.mode_save_stack_mut);

  return e;
}


___HIDDEN ___SCMOBJ ___device_tty_mode_update
   ___P((___device_tty *self,
         ___BOOL undo),
        (self,
         undo)
___device_tty *self;
___BOOL undo;)
{
  ___device_tty *d = self;
  ___SCMOBJ e = ___FIX(___NO_ERR);

#ifdef USE_POSIX

  int fd = d->fd;

  if (fd < 0)
    return ___FIX(___NO_ERR);

#else

#if defined(USE_tcgetsetattr) || defined(USE_fcntl)

  int fd = 0; /* fileno(___stdin) */

#endif

#endif

#ifdef USE_tcgetsetattr

  {
    struct termios new_termios = d->initial_termios;

#ifdef ___DEBUG_TTY

    ___printf ("tcsetattr  fd = %d\n", fd);
    ___printf ("  d->lineeditor_mode = %d\n", d->lineeditor_mode);
    ___printf ("  d->input_allow_special = %d\n", d->input_allow_special);
    ___printf ("  d->input_echo = %d\n", d->input_echo);
    ___printf ("  d->input_raw = %d\n", d->input_raw);
    ___printf ("  d->output_raw = %d\n", d->output_raw);
    ___printf ("  new_termios.c_iflag = 0x%08x\n", new_termios.c_iflag);
    ___printf ("  new_termios.c_oflag = 0x%08x\n", new_termios.c_oflag);
    ___printf ("  new_termios.c_lflag = 0x%08x\n", new_termios.c_lflag);

#endif

    if (!undo)
      {
        if (d->input_allow_special)
          {
            new_termios.c_iflag |= (IXON);
            new_termios.c_lflag |= (IEXTEN | ISIG);
          }
        else
          {
            new_termios.c_iflag &= ~(IXON);
            new_termios.c_lflag &= ~(IEXTEN | ISIG);
          }

        if (d->input_raw
#ifdef USE_LINEEDITOR
            || d->lineeditor_mode != LINEEDITOR_MODE_DISABLE
#endif
            )
          {
            new_termios.c_iflag &= ~(IMAXBEL
                                     | ISTRIP
                                     | ICRNL
                                     | INLCR
                                     | IGNCR
                                     | IXON
                                     | IXOFF
#ifdef IUCLC
                                     | IUCLC
#endif
                                     );
            new_termios.c_lflag &= ~(ICANON | ECHO | ECHOCTL);

#ifndef _POSIX_VDISABLE
#define _POSIX_VDISABLE 0xff
#endif

#if 0
            new_termios.c_cc[VEOF]     = _POSIX_VDISABLE;
            new_termios.c_cc[VEOL]     = _POSIX_VDISABLE;
            new_termios.c_cc[VEOL2]    = _POSIX_VDISABLE;
            new_termios.c_cc[VERASE]   = _POSIX_VDISABLE;
            new_termios.c_cc[VWERASE]  = _POSIX_VDISABLE;
            new_termios.c_cc[VKILL]    = _POSIX_VDISABLE;
            new_termios.c_cc[VREPRINT] = _POSIX_VDISABLE;
            new_termios.c_cc[VINTR]    = _POSIX_VDISABLE;
            new_termios.c_cc[VQUIT]    = _POSIX_VDISABLE;
            new_termios.c_cc[VSUSP]    = _POSIX_VDISABLE;
#endif
#ifdef VDSUSP
            new_termios.c_cc[VDSUSP]   = _POSIX_VDISABLE;
#endif
#if 0
            new_termios.c_cc[VSTART]   = _POSIX_VDISABLE;
            new_termios.c_cc[VSTOP]    = _POSIX_VDISABLE;
#endif
#ifdef VLNEXT
            new_termios.c_cc[VLNEXT]   = _POSIX_VDISABLE;
#endif
#if 0
            new_termios.c_cc[VDISCARD] = _POSIX_VDISABLE;
            new_termios.c_cc[VMIN]     = _POSIX_VDISABLE;
            new_termios.c_cc[VTIME]    = _POSIX_VDISABLE;
            new_termios.c_cc[VSTATUS]  = _POSIX_VDISABLE;
#endif

#ifdef USE_POSIX
            new_termios.c_cc[VMIN]     = 1; /* wait for first char then */
            new_termios.c_cc[VTIME]    = 0; /* return it if no other avail */
#else
            new_termios.c_cc[VMIN]     = 0; /* wait up to 1/10 of a second */
            new_termios.c_cc[VTIME]    = 1; /* for a character */
#endif
          }
        else
          {
            new_termios.c_iflag |= (ICRNL);
            new_termios.c_lflag |= (ICANON | ECHO | ECHOCTL);
          }

        if (!d->input_echo)
          new_termios.c_lflag &= ~(ECHO | ECHOCTL);

        if (d->output_raw)
          new_termios.c_oflag &= ~(OPOST | ONLCR);
        else
          new_termios.c_oflag |= (OPOST);

        new_termios.c_iflag |= (IGNBRK | IGNPAR);

        new_termios.c_cflag &= ~(CSIZE | PARENB);

        new_termios.c_cflag |= (CS8 | CLOCAL | CREAD);

        if (d->speed != 0)
          {
            int speed_code = -1;

            switch (d->speed)
              {
#ifdef B50
              case 50: speed_code = B50; break;
#endif
#ifdef B75
              case 75: speed_code = B75; break;
#endif
#ifdef B110
              case 110: speed_code = B110; break;
#endif
#ifdef B134
              case 134: speed_code = B134; break;
#endif
#ifdef B150
              case 150: speed_code = B150; break;
#endif
#ifdef B200
              case 200: speed_code = B200; break;
#endif
#ifdef B300
              case 300: speed_code = B300; break;
#endif
#ifdef B600
              case 600: speed_code = B600; break;
#endif
#ifdef B1200
              case 1200: speed_code = B1200; break;
#endif
#ifdef B1800
              case 1800: speed_code = B1800; break;
#endif
#ifdef B2400
              case 2400: speed_code = B2400; break;
#endif
#ifdef B4800
              case 4800: speed_code = B4800; break;
#endif
#ifdef B9600
              case 9600: speed_code = B9600; break;
#endif
#ifdef B19200
              case 19200: speed_code = B19200; break;
#endif
#ifdef B38400
              case 38400: speed_code = B38400; break;
#endif
#ifdef B57600
              case 57600: speed_code = B57600; break;
#endif
#ifdef B115200
              case 115200: speed_code = B115200; break;
#endif
#ifdef B230400
              case 230400: speed_code = B230400; break;
#endif
#ifdef B460800
              case 460800: speed_code = B460800; break;
#endif
#ifdef B500000
              case 500000: speed_code = B500000; break;
#endif
#ifdef B576000
              case 576000: speed_code = B576000; break;
#endif
#ifdef B921600
              case 921600: speed_code = B921600; break;
#endif
#ifdef B1000000
              case 1000000: speed_code = B1000000; break;
#endif
#ifdef B1152000
              case 1152000: speed_code = B1152000; break;
#endif
#ifdef B1500000
              case 1500000: speed_code = B1500000; break;
#endif
#ifdef B2000000
              case 2000000: speed_code = B2000000; break;
#endif
#ifdef B2500000
              case 2500000: speed_code = B2500000; break;
#endif
#ifdef B3000000
              case 3000000: speed_code = B3000000; break;
#endif
#ifdef B3500000
              case 3500000: speed_code = B3500000; break;
#endif
#ifdef B4000000
              case 4000000: speed_code = B4000000; break;
#endif
              }

            if (speed_code != -1)
              {
                cfsetispeed (&new_termios, speed_code);
                cfsetospeed (&new_termios, speed_code);
              }
          }
      }

#ifdef ___DEBUG_TTY

    ___printf ("  new_termios.c_iflag = 0x%08x\n", new_termios.c_iflag);
    ___printf ("  new_termios.c_oflag = 0x%08x\n", new_termios.c_oflag);
    ___printf ("  new_termios.c_lflag = 0x%08x\n", new_termios.c_lflag);

#endif

    if (tcsetattr (fd, TCSANOW, &new_termios) < 0)
      e = err_code_from_errno ();
  }

#endif

#ifdef USE_fcntl
  {
    int new_flags = d->initial_flags;

    if (!undo)
      {
        new_flags |= O_NONBLOCK;  // make nonblocking
      }

    if (fcntl (fd, F_SETFL, new_flags) < 0)
      e = err_code_from_errno ();
  }

#endif

#ifdef USE_WIN32

  {
    DWORD hin_mode = d->hin_initial_mode;
    DWORD hout_mode = d->hout_initial_mode;

    if (!undo)
      {
        if (d->input_allow_special)
          hin_mode |= (ENABLE_PROCESSED_INPUT);
        else
          hin_mode &= ~(ENABLE_PROCESSED_INPUT);

#ifndef USE_LINEEDITOR
        if (!d->input_raw)
          hin_mode |= (ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT);
        else
#endif
          hin_mode &= ~(ENABLE_LINE_INPUT | ENABLE_ECHO_INPUT);

#if 0
#ifndef USE_LINEEDITOR
        if (!d->output_raw)
          hout_mode |= (ENABLE_PROCESSED_OUTPUT);
        else
#endif
          hout_mode &= ~(ENABLE_PROCESSED_OUTPUT);
#endif

        hout_mode |= (ENABLE_WRAP_AT_EOL_OUTPUT | ENABLE_PROCESSED_OUTPUT);

        hin_mode |= (ENABLE_WINDOW_INPUT | ENABLE_MOUSE_INPUT);
      }

    if (!SetConsoleMode (d->hin, hin_mode) ||
        !SetConsoleMode (d->hout, hout_mode))
      e = err_code_from_GetLastError ();
  }

#endif

  return e;
}


/* Caller must hold ___tty_mod.mode_save_stack_mut. */
___HIDDEN ___SCMOBJ ___device_tty_mode_restore_locked
   ___P((___device_tty *self,
         ___BOOL remove),
        (self,
         remove)
___device_tty *self;
___BOOL remove;)
{
  ___device_tty *d = self;
  ___SCMOBJ e = ___FIX(___NO_ERR);
  ___device_tty *curr = ___tty_mod.mode_save_stack;
  ___device_tty *prev = NULL;
  ___device_tty *next;

  while (curr != NULL && curr != d)
    {
      if ((e = ___device_tty_mode_update (curr, 1)) != ___FIX(___NO_ERR))
        break;
      if (d == NULL)
        curr->stage = TTY_STAGE_MODE_NOT_SAVED;
      next = curr->mode_save_stack_next;
      curr->mode_save_stack_next = prev;
      prev = curr;
      curr = next;
    }

  if (e == ___FIX(___NO_ERR) &&
      d == NULL &&
      remove)
    {
      ___tty_mod.mode_save_stack = NULL; /* save stack has been emptied */
    }
  else
    {
      if (e == ___FIX(___NO_ERR) &&
          curr != NULL &&
          (e = ___device_tty_mode_update (curr, remove)) == ___FIX(___NO_ERR))
        {
          curr->stage = TTY_STAGE_MODE_NOT_SAVED;
          if (remove)
            curr = curr->mode_save_stack_next; /* remove d from mode save stack */
        }

      while (prev != NULL)
        {
          ___SCMOBJ e2;
          next = curr;
          curr = prev;
          prev = prev->mode_save_stack_next;
          curr->mode_save_stack_next = next;
          if ((e2 = ___device_tty_mode_get (curr)) != ___FIX(___NO_ERR) ||
              (e2 = ___device_tty_mode_update (curr, 0)) != ___FIX(___NO_ERR))
            {
              if (e == ___FIX(___NO_ERR))
                e = e2;
            }
        }
    }

  ___tty_mod.mode_save_stack = curr;

  return e;
}


___HIDDEN ___SCMOBJ ___device_tty_mode_restore
   ___P((___device_tty *self,
         ___BOOL remove),
        (self,
         remove)
___device_tty *self;
___BOOL remove;)
{
  ___SCMOBJ e;

  ___MUTEX_LOCK(___tty_mod.mode_save_stack_mut);
  e = ___device_tty_mode_restore_locked (self, remove);
  ___MUTEX_UNLOCK(___tty_mod.mode_save_stack_mut);

  return e;
}


___HIDDEN void ___device_tty_flush_sigcont ___PVOID
{
  if (___WORD_LOAD_ACQUIRE (&___tty_mod.sigcont_epoch) !=
      ___WORD_LOAD_ACQUIRE (&___tty_mod.last_sigcont_epoch))
    {
      ___MUTEX_LOCK(___tty_mod.mode_save_stack_mut);
      {
        ___WORD target_epoch = ___WORD_LOAD_ACQUIRE (&___tty_mod.sigcont_epoch);
        if (target_epoch != ___tty_mod.last_sigcont_epoch)
          {
            ___WORD_STORE_RELEASE (&___tty_mod.last_sigcont_epoch, target_epoch);
            ___device_tty_mode_restore_locked (NULL, 0);
          }
      }
      ___MUTEX_UNLOCK(___tty_mod.mode_save_stack_mut);
    }
}


___HIDDEN ___SCMOBJ ___device_tty_mode_set
   ___P((___device_tty *self,
         ___BOOL input_allow_special,
         ___BOOL input_echo,
         ___BOOL input_raw,
         ___BOOL output_raw,
         int speed),
        (self,
         input_allow_special,
         input_echo,
         input_raw,
         output_raw,
         speed)
___device_tty *self;
___BOOL input_allow_special;
___BOOL input_echo;
___BOOL input_raw;
___BOOL output_raw;
int speed;)
{
  ___device_tty *d = self;
  ___SCMOBJ e;

  ___MUTEX_LOCK(___tty_mod.mode_save_stack_mut);
  d->input_allow_special = input_allow_special;
  d->input_echo = input_echo;
  d->input_raw = input_raw;
  d->output_raw = output_raw;
  d->speed = speed;
  e = ___device_tty_mode_restore_locked (d, 1);
  ___MUTEX_UNLOCK(___tty_mod.mode_save_stack_mut);

  return e;
}


___HIDDEN ___SCMOBJ ___device_tty_update_size
   ___P((___device_tty *self),
        (self)
___device_tty *self;)
{
  ___device_tty *d = self;
  ___WORD winch_epoch = ___WORD_LOAD_ACQUIRE (&___tty_mod.sigwinch_epoch);

  if (d->size_needs_update || winch_epoch != d->last_sigwinch_epoch)
    {
      int prev_line_start_col = d->current.line_start % d->terminal_nb_cols;
      int prev_line_start_row = d->current.line_start / d->terminal_nb_cols;

#ifdef USE_POSIX

#ifdef USE_ioctl
#ifdef TIOCGWINSZ

      struct winsize size;

      if (d->fd < 0)
        {
          d->terminal_nb_cols = TERMINAL_NB_COLS_UNLIMITED;
          d->terminal_nb_rows = 24;
        }
      else
        {
          if (ioctl (d->fd, TIOCGWINSZ, &size) < 0)
            return err_code_from_errno ();

          if (size.ws_col > 0)
            d->terminal_nb_cols = size.ws_col;

          if (size.ws_row > 0)
            d->terminal_nb_rows = size.ws_row;
        }

#endif
#endif

#endif

#ifdef USE_WIN32

      CONSOLE_SCREEN_BUFFER_INFO info;

      if (!GetConsoleScreenBufferInfo (self->hout, &info))
        return err_code_from_GetLastError ();

      d->terminal_nb_cols = info.dwSize.X;
      d->terminal_nb_rows = info.dwSize.Y;

#endif

      d->terminal_size =
        d->terminal_nb_rows * d->terminal_nb_cols;

      d->terminal_cursor =
        d->terminal_row * d->terminal_nb_cols + d->terminal_col;

      d->current.line_start =
        prev_line_start_row * d->terminal_nb_cols + prev_line_start_col;

      d->terminal_delayed_wrap = 0;

      d->last_sigwinch_epoch = winch_epoch;
      d->size_needs_update = 0;
    }

  return ___FIX(___NO_ERR);
}



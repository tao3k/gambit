___HIDDEN ___BOOL tty_is_dumb ___PVOID
{
  static ___UCS_2 term_env_name[] = { 'T', 'E', 'R', 'M', '\0' };
  static ___UCS_2 dumb_str[] = { 'd', 'u', 'm', 'b', '\0' };
  return ___env_var_equal_UCS_2 (term_env_name, dumb_str);
}


___HIDDEN ___BOOL lineeditor_should_echo ___PVOID
{
  static ___UCS_2 emacs_env_name[] = { 'I', 'N', 'S', 'I', 'D', 'E', '_', 'E', 'M', 'A', 'C', 'S', '\0' };
  static ___UCS_2 common_begstr[] = { ',', '\0' };
  static ___UCS_2 comint_endstr[] = { ',', 'c', 'o', 'm', 'i', 'n', 't', '\0' };
  static ___UCS_2 eshell_endstr[] = { ',', 'e', 's', 'h', 'e', 'l', 'l', '\0' };
  static ___UCS_2 comint_midstr[] = { ',', 'c', 'o', 'm', 'i', 'n', 't', ',', '\0' };
  static ___UCS_2 eshell_midstr[] = { ',', 'e', 's', 'h', 'e', 'l', 'l', ',', '\0' };
  ___UCS_2STRING emacs_env_value;

  if ((___env_var_defined_UCS_2 (emacs_env_name)) &&
      (___getenv_UCS_2 (emacs_env_name, &emacs_env_value) == ___FIX(___NO_ERR)))
    {
      while (*emacs_env_value != '\0')
        {
          if (((___strcmp_UCS_2 (common_begstr, emacs_env_value)) == 1) &&
              ((___strcmp_UCS_2 (comint_endstr, emacs_env_value)) == 0 ||
               (___strcmp_UCS_2 (eshell_endstr, emacs_env_value)) == 0 ||
               (___strcmp_UCS_2 (comint_midstr, emacs_env_value)) == 1 ||
               (___strcmp_UCS_2 (eshell_midstr, emacs_env_value)) == 1))
            return 0;
          else
            emacs_env_value++;
        }
    }

  return 1;
}


#ifdef USE_WIN32

#if 0
#ifdef USE_GetConsoleWindow

___BEGIN_C_LINKAGE
HWND WINAPI GetConsoleWindow (void);
___END_C_LINKAGE

#endif
#endif

___HIDDEN BOOL WINAPI console_event_handler
   ___P((DWORD dwCtrlType),
        ());

#endif


/* forward declaration */

___HIDDEN ___SCMOBJ lineeditor_redraw
   ___P((___device_tty *self),
        ());


___HIDDEN ___SCMOBJ ___device_tty_force_open
   ___P((___device_tty *self),
        (self)
___device_tty *self;)
{
  ___device_tty *d = self;

  switch (d->stage)
    {
    case TTY_STAGE_NOT_OPENED:
    case TTY_STAGE_OPENED_FRESH:
      {
#ifdef USE_POSIX

        int fd;

#ifndef HAVE_ctermid
        char* term_name = "/dev/tty";
#else
        char term_name[L_ctermid];
        ctermid (term_name); /* get controlling terminal's name */
#endif

        if ((fd = open_long_path (term_name,
#ifdef LINEEDITOR_WITH_NONBLOCKING_IO
                                  O_NONBLOCK |
#endif
#ifdef O_BINARY
                                  O_BINARY |
#endif
                                  O_RDWR,
                                  0))
            < 0)
          {
#ifdef ENXIO
            if (errno == ENXIO)
              {
                /*
                 * There is no controlling terminal, so console output
                 * has to be redirected.  This is done by calling
                 * ___write_console_fallback which will send the output
                 * to stderr, a log file, etc.
                 */

                static char msg[] =
                  "*** No controlling terminal (try using the -:d- runtime option)\n";

                ___write_console_fallback (msg, sizeof(msg)-1);

                fd = -1; /* redirect subsequent console output */
              }
            else
#endif
            return fnf_or_err_code_from_errno ();
          }

        d->fd = fd;

#endif

#ifdef USE_WIN32

        DWORD m;
        HANDLE in;
        HANDLE out;
        HANDLE sin = GetStdHandle (STD_INPUT_HANDLE); /* ignore error */
        HANDLE sout = GetStdHandle (STD_OUTPUT_HANDLE); /* ignore error */
        HANDLE serr = GetStdHandle (STD_ERROR_HANDLE); /* ignore error */


        if (d->stage == TTY_STAGE_NOT_OPENED) {

#ifdef USE_GetConsoleWindow

          HWND cons_wind = GetConsoleWindow ();
          if (cons_wind == NULL || !IsWindowVisible (cons_wind))
            FreeConsole ();

#endif

          if (AllocConsole ())
            {
              /* restore initial standard handles */

              SetConsoleCtrlHandler (console_event_handler, TRUE); /* ignore error */
              SetStdHandle (STD_INPUT_HANDLE, sin); /* ignore error */
              SetStdHandle (STD_OUTPUT_HANDLE, sout); /* ignore error */
              SetStdHandle (STD_ERROR_HANDLE, serr); /* ignore error */
            }

        }

        in = CreateFile
               (_T("CONIN$"),
                GENERIC_READ | GENERIC_WRITE,
                FILE_SHARE_READ | FILE_SHARE_WRITE,
                NULL,
                OPEN_EXISTING,
                0,
                NULL);

        if (in == INVALID_HANDLE_VALUE)
          return fnf_or_err_code_from_GetLastError ();

        out = CreateFile
                (_T("CONOUT$"),
                 GENERIC_READ | GENERIC_WRITE,
                 FILE_SHARE_READ | FILE_SHARE_WRITE,
                 NULL,
                 OPEN_EXISTING,
                 0,
                 NULL);

        if (out == INVALID_HANDLE_VALUE)
          {
            ___SCMOBJ e = fnf_or_err_code_from_GetLastError ();
            CloseHandle (in); /* ignore error */
            return e;
          }

        d->hin = in;
        d->hout = out;

#endif

        d->stage = TTY_STAGE_MODE_NOT_SAVED;

        /* fall through */
      }

    case TTY_STAGE_MODE_NOT_SAVED:
      {
        ___SCMOBJ e;

        if ((e = ___device_tty_mode_save (d)) != ___FIX(___NO_ERR))
          return e;

        /* fall through */
      }

    case TTY_STAGE_MODE_NOT_SET:
      {
        ___SCMOBJ e;

        if ((e = ___device_tty_mode_restore (d, 0))
            != ___FIX(___NO_ERR))
          return e;

        d->stage = TTY_STAGE_INIT_DONE;
      }
    }

  ___device_tty_flush_sigcont ();

  if (d->size_needs_update ||
      ___WORD_LOAD_ACQUIRE (&___tty_mod.sigwinch_epoch) != d->last_sigwinch_epoch)
    {
      ___SCMOBJ e;
      int prev_nb_cols = d->terminal_nb_cols;

      if ((e = ___device_tty_update_size (d)) != ___FIX(___NO_ERR))
        return e;

      if (d->editing_line && prev_nb_cols != d->terminal_nb_cols)
        if ((e = lineeditor_redraw (d)) != ___FIX(___NO_ERR))
          return e;
    }

  return ___FIX(___NO_ERR);
}


#ifdef USE_WIN32

___HIDDEN void show_cursor
   ___P((___device_tty *self),
        (self)
___device_tty *self;)
{
  ___device_tty *d = self;
  CONSOLE_SCREEN_BUFFER_INFO info;

  if (GetConsoleScreenBufferInfo (d->hout, &info))
    SetConsoleCursorPosition
      (d->hout,
       info.dwCursorPosition); /* ignore error */
}

#endif


___HIDDEN ___SCMOBJ ___device_tty_write
   ___P((___device_tty *self,
         ___U8 *buf,
         ___stream_index len,
         ___stream_index *len_done),
        (self,
         buf,
         len,
         len_done)
___device_tty *self;
___U8 *buf;
___stream_index len;
___stream_index *len_done;)
{
  ___device_tty *d = self;

#ifndef USE_POSIX
#ifndef USE_WIN32

  {
    int n;

    if ((n = ___fwrite (buf, 1, len, ___stdout)) != len)
      {
        ___clearerr (___stdout);
        return ___FIX(___UNKNOWN_ERR);
      }

    ___fflush (___stdout);

    *len_done = n;
  }

#endif
#endif

#ifdef USE_POSIX

  {
    int n;

    if (d->fd < 0)
      n = ___write_console_fallback (buf, len);
    else if ((n = write (d->fd, buf, len)) < 0)
      return err_code_from_errno ();

    *len_done = n;
  }

#endif

#ifdef USE_WIN32

  {
    DWORD n;
    int len_in_chars = TTY_CHAR_SELECT(len,len>>1); /* convert bytes to chars */

    if (len_in_chars < 1)
      return ___FIX(___UNKNOWN_ERR);

    if (!TTY_CHAR_SELECT(WriteConsoleA (d->hout, buf, len_in_chars, &n, NULL),
                         WriteConsoleW (d->hout, buf, len_in_chars, &n, NULL)))
      return err_code_from_GetLastError ();

    show_cursor (d);

    *len_done = TTY_CHAR_SELECT(n,n<<1); /* convert chars to bytes */
  }

#endif

  return ___FIX(___NO_ERR);
}


___HIDDEN ___SCMOBJ ___device_tty_write_raw_no_lineeditor
   ___P((___device_tty *self,
         ___U8 *buf,
         ___stream_index len,
         ___stream_index *len_done),
        (self,
         buf,
         len,
         len_done)
___device_tty *self;
___U8 *buf;
___stream_index len;
___stream_index *len_done;)
{
  ___device_tty *d = self;

  if (DEVICE_STAGE_LOAD (&d->base.base.write_stage) != ___STAGE_OPEN)
    return ___FIX(___CLOSED_DEVICE_ERR);

  return ___device_tty_write (d, buf, len, len_done);
}


___HIDDEN ___SCMOBJ ___device_tty_read_raw_no_lineeditor
   ___P((___device_tty *self,
         ___U8 *buf,
         ___stream_index len,
         ___stream_index *len_done),
        (self,
         buf,
         len,
         len_done)
___device_tty *self;
___U8 *buf;
___stream_index len;
___stream_index *len_done;)
{
  ___device_tty *d = self;

  if (DEVICE_STAGE_LOAD (&d->base.base.read_stage) != ___STAGE_OPEN)
    return ___FIX(___CLOSED_DEVICE_ERR);

#ifndef USE_POSIX
#ifndef USE_WIN32

  {
    int n;

#ifdef ___DEBUG_TTY
    ___printf ("read len=%d\n", len);
#endif

    if ((n = ___fread (buf, 1, len, ___stdin)) == 0)
      {
        /*
         * The TTY is set with a VMIN=0 and VTIME=1 so it will
         * return n=0 when no key has been pressed, so don't
         * treat this as an end of file.
         */
        ___clearerr (___stdin);
        return ___ERR_CODE_EAGAIN;
      }

#ifdef ___DEBUG_TTY
    ___printf ("read n=%d\n", n);
#endif

    *len_done = n;
  }

#endif
#endif

#ifdef USE_POSIX

  {
    int n;

#ifdef ___DEBUG_TTY
    ___printf ("read len=%d\n", len);
#endif

    if (d->fd < 0)
      n = 0;
    else if ((n = read (d->fd, buf, len)) < 0)
      return err_code_from_errno ();

#ifdef ___DEBUG_TTY
    ___printf ("read n=%d\n", n);
#endif

    *len_done = n;
  }

#endif

#ifdef USE_WIN32

  {
    char *seq;
    int len_in_chars = TTY_CHAR_SELECT(len,len>>1); /* convert bytes to chars */

    if (len_in_chars < 1)
      return ___FIX(___UNKNOWN_ERR);

  next_chars:

    seq = d->key_seq;

    if (seq != NULL)
      {
        TTY_CHAR *tty_char_buf = ___CAST(TTY_CHAR*,buf);
        int i = 0;

        while (i < len_in_chars && *seq != '\0')
          {
            *tty_char_buf++ = *seq++;
            i++;
          }

        if (*seq == '\0')
          d->key_seq = NULL;
        else
          d->key_seq = seq;

        if (i > 0)
          {
            *len_done = TTY_CHAR_SELECT(i,i<<1); /* convert chars to bytes */
            return ___FIX(___NO_ERR);
          }
      }

    next_event:

      if (d->ir.EventType != KEY_EVENT ||
          d->ir.Event.KeyEvent.wRepeatCount <= 0)
        {
          DWORD avail;

          if (!GetNumberOfConsoleInputEvents (d->hin, &avail))
            return err_code_from_GetLastError ();

          if (avail <= 0)
            return ___ERR_CODE_EAGAIN;

          if (!TTY_CHAR_SELECT(ReadConsoleInputA (d->hin, &d->ir, 1, &avail),
                               ReadConsoleInputW (d->hin, &d->ir, 1, &avail)))
            return err_code_from_GetLastError ();

          if (avail <= 0)
            return ___ERR_CODE_EAGAIN;
        }

      switch (d->ir.EventType)
        {
        case KEY_EVENT:
          {
            DWORD ctrl_keys;
            ___BOOL ctrl;
            ___BOOL alt;
            ___BOOL shift;
            char *seq;
            TTY_CHAR c;

            if (!(d->ir.Event.KeyEvent.bKeyDown &&
                  d->ir.Event.KeyEvent.wRepeatCount > 0))
              {
                d->ir.EventType = MOUSE_EVENT; /* anything but KEY_EVENT */
                goto next_event;
              }

            ctrl_keys = d->ir.Event.KeyEvent.dwControlKeyState;
            ctrl = ctrl_keys & (LEFT_CTRL_PRESSED | RIGHT_CTRL_PRESSED);
            alt = ctrl_keys & (LEFT_ALT_PRESSED | RIGHT_ALT_PRESSED);
            shift = ctrl_keys & SHIFT_PRESSED;

            c = TTY_CHAR_SELECT(d->ir.Event.KeyEvent.uChar.AsciiChar,
                                d->ir.Event.KeyEvent.uChar.UnicodeChar);

            seq = NULL;

            if (!ctrl && alt && !shift && c>='a' && c<='z')
              {
                d->alt_seq[0] = ___UNICODE_ESCAPE;
                d->alt_seq[1] = c;
                d->alt_seq[2] = '\0';
                seq = d->alt_seq;
              }
            else if (!ctrl && !alt && !shift && c == 0)
              switch (d->ir.Event.KeyEvent.wVirtualKeyCode)
                {
                case VK_BACK:   seq = "\010";     break;
                case VK_UP:     seq = "\033[A";   break;
                case VK_DOWN:   seq = "\033[B";   break;
                case VK_RIGHT:  seq = "\033[C";   break;
                case VK_LEFT:   seq = "\033[D";   break;
                case VK_HOME:   seq = "\033[H";   break;
                case VK_INSERT: seq = "\033[2~";  break;
                case VK_DELETE: seq = "\177";     break;
                case VK_END:    seq = "\033[F";   break;
                case VK_PRIOR:  seq = "\033[5~";  break;
                case VK_NEXT:   seq = "\033[6~";  break;
                case VK_F1:     seq = "\033OP";   break;
                case VK_F2:     seq = "\033OQ";   break;
                case VK_F3:     seq = "\033OR";   break;
                case VK_F4:     seq = "\033OS";   break;
                case VK_F5:     seq = "\033[15~"; break;
                case VK_F6:     seq = "\033[17~"; break;
                case VK_F7:     seq = "\033[18~"; break;
                case VK_F8:     seq = "\033[19~"; break;
                case VK_F9:     seq = "\033[20~"; break;
                case VK_F10:    seq = "\033[21~"; break;
                case VK_F11:    seq = "\033[23~"; break;
                case VK_F12:    seq = "\033[24~"; break;
                }

            if (seq == NULL)
              {
                if (c == 0)
                  {
                    d->ir.EventType = MOUSE_EVENT; /* anything but KEY_EVENT */
                    goto next_event;
                  }

                if (ctrl && c == ' ') /* ctrl-space => NUL character */
                  c = '\0';

                TTY_CHAR_SELECT(
                                buf[0] = c & 0xff;
                                *len_done = 1;
                                ,
                                buf[0] = c & 0xff;
                                buf[1] = c >> 8;
                                *len_done = 2;
                                )

                d->ir.Event.KeyEvent.wRepeatCount--;

                return ___FIX(___NO_ERR);
              }
            else
              {
                d->key_seq = seq;
                d->ir.Event.KeyEvent.wRepeatCount--;
                goto next_chars;
              }

            break;
          }

        case MOUSE_EVENT:
          {
#if 0
            /*************************/
            COORD c = d->ir.Event.MouseEvent.dwMousePosition;
            CONSOLE_SCREEN_BUFFER_INFO info;
            COORD pos;

            printf ("m.X=%d m.Y=%d\n",c.X,c.Y);
            if (GetConsoleScreenBufferInfo (d->hout, &info))
              {
                printf ("  dwSize.X=%d dwSize.Y=%d\n",info.dwSize.X,info.dwSize.Y);
                printf ("  dwCursorPosition.X=%d dwCursorPosition.Y=%d\n",info.dwCursorPosition.X,info.dwCursorPosition.Y);
                printf ("  dwMaximumWindowSize.X=%d dwMaximumWindowSize.Y=%d\n",info.dwMaximumWindowSize.X,info.dwMaximumWindowSize.Y);
                printf ("  srWindow.Left=%d srWindow.Top=%d\n",info.srWindow.Left,info.srWindow.Top);
                printf ("  srWindow.Right=%d srWindow.Bottom=%d\n",info.srWindow.Right,info.srWindow.Bottom);
                fflush(stdout);
              }

            ___WORD e;

            if (i > 0)
              goto done; /* in case paste returns an error */

            state->input_rlo++;

            if (d->ir.Event.MouseEvent.dwEventFlags == 0 &&
                (d->ir.Event.MouseEvent.dwButtonState ==
                 (FROM_LEFT_1ST_BUTTON_PRESSED | RIGHTMOST_BUTTON_PRESSED) ||
                 d->ir.Event.MouseEvent.dwButtonState ==
                 FROM_LEFT_2ND_BUTTON_PRESSED))
              if ((e = lineeditor_paste_from_clipboard (state->les))
                  != ___FIX(___NO_ERR))
                return e;

            goto done; /* pasted text is available to be read */
#endif
            goto next_event;
          }

        case WINDOW_BUFFER_SIZE_EVENT:
          {
            d->size_needs_update = 1;
#if 0
            COORD c = d->ir.Event.WindowBufferSizeEvent.dwSize;
            printf ("c.X=%d c.Y=%d\n", c.X, c.Y);fflush(stdout);/********************/
#endif
            goto next_event;
          }

        default:
          goto next_event;
        }
    }

#endif

  return ___FIX(___NO_ERR);
}



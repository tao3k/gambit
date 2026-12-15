/*---------------------------------------------------------------------------*/

/* Tty device operations. */


___SCMOBJ ___os_device_tty_type_set
   ___P((___SCMOBJ dev,
         ___SCMOBJ term_type,
         ___SCMOBJ emacs_bindings),
        (dev,
         term_type,
         emacs_bindings)
___SCMOBJ dev;
___SCMOBJ term_type;
___SCMOBJ emacs_bindings;)
{
  return ___FIX(___UNIMPL_ERR);
}


___SCMOBJ ___os_device_tty_text_attributes_set
   ___P((___SCMOBJ dev,
         ___SCMOBJ input,
         ___SCMOBJ output),
        (dev,
         input,
         output)
___SCMOBJ dev;
___SCMOBJ input;
___SCMOBJ output;)
{
  ___device_tty *d =
    ___CAST(___device_tty*,___device_borrow_from_foreign (dev));

  if (d == NULL)
    return ___VOID;

  {
    int input_attrs = ___INT(input);
    int output_attrs = ___INT(output);

    if (input_attrs >= 0) d->input_attrs = input_attrs;
    if (output_attrs >= 0) d->output_attrs = output_attrs;
  }

  ___device_release (___CAST(___device*,d));
  return ___VOID;
}


___SCMOBJ ___os_device_tty_capability
   ___P((___SCMOBJ dev,
         ___SCMOBJ capability),
        (dev,
         capability)
___SCMOBJ dev;
___SCMOBJ capability;)
{
  ___device_tty *d =
    ___CAST(___device_tty*,___device_borrow_from_foreign (dev));
  ___SCMOBJ result = ___FAL;
  ___SCMOBJ x;
  int cap = ___INT(capability);

  if (d == NULL)
    return ___FAL;

  if (cap >= 0 &&
      cap <= LINEEDITOR_CAP_LAST &&
      (result = ___CHARSTRING_to_SCMOBJ (___PSTATE,
                                         d->capability[cap],
                                         &x,
                                         ___RETURN_POS))
      == ___FIX(___NO_ERR))
    result = ___release_scmobj (x);

  ___device_release (___CAST(___device*,d));
  return result;
}


___SCMOBJ ___os_device_tty_history
   ___P((___SCMOBJ dev),
        (dev)
___SCMOBJ dev;)
{
  ___device_tty *d =
    ___CAST(___device_tty*,___device_borrow_from_foreign (dev));
  ___SCMOBJ e;
  ___SCMOBJ result;
  extensible_string hist;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  if ((e = extensible_string_setup (&hist, 0))
      != ___FIX(___NO_ERR))
    result = e;
  else
    {
      ___C nul = ___UNICODE_NUL;
      ___C lf = ___UNICODE_LINEFEED;
      lineeditor_history *probe = d->hist_last->next;

      while (probe != d->hist_last)
        {
          if ((e = extensible_string_insert_at_end
                     (&hist,
                      probe->actual.length,
                      probe->actual.buffer))
              != ___FIX(___NO_ERR) ||
              (e = extensible_string_insert_at_end
                     (&hist,
                      1,
                      &lf))
              != ___FIX(___NO_ERR))
            break;

          probe = probe->next;
        }

      if (e != ___FIX(___NO_ERR) ||
          (e = extensible_string_insert_at_end
                 (&hist,
                  1,
                  &nul))
          != ___FIX(___NO_ERR) ||
          (e = ___NONNULLSTRING_to_SCMOBJ
                 (___PSTATE,
                  hist.buffer,
                  &result,
                  ___RETURN_POS,
                  ___CE(___C_CE_SELECT)))
          != ___FIX(___NO_ERR))
        result = e;

      extensible_string_cleanup (&hist);
    }

  ___device_release (___CAST(___device*,d));
  return result;
}


___SCMOBJ ___os_device_tty_history_set
   ___P((___SCMOBJ dev,
         ___SCMOBJ history),
        (dev,
         history)
___SCMOBJ dev;
___SCMOBJ history;)
{
  ___device_tty *d =
    ___CAST(___device_tty*,___device_borrow_from_foreign (dev));
  ___SCMOBJ e;
  void *hist;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  if ((e = ___SCMOBJ_to_NONNULLSTRING
             (___PSA(___PSTATE)
              history,
              &hist,
              1,
              ___CE(___C_CE_SELECT),
              0))
      == ___FIX(___NO_ERR))
    {
      ___C *h = ___CAST(___C*,hist);

      lineeditor_history_trim_to (d, 0);

      while (*h != ___UNICODE_NUL)
        {
          ___C *start = h;

          while (*h != ___UNICODE_NUL && *h != ___UNICODE_LINEFEED)
            h++;

          if (h != start)
            if ((e = lineeditor_history_add_line_before_last
                       (d,
                        h-start,
                        start))
                != ___FIX(___NO_ERR))
              break;

          if (*h == ___UNICODE_LINEFEED)
            h++;
        }

      lineeditor_history_trim (d);

      ___release_string (hist);
    }

  ___device_release (___CAST(___device*,d));
  return e;
}


___SCMOBJ ___os_device_tty_history_max_length_set
   ___P((___SCMOBJ dev,
         ___SCMOBJ max_length),
        (dev,
         max_length)
___SCMOBJ dev;
___SCMOBJ max_length;)
{
  ___device_tty *d =
    ___CAST(___device_tty*,___device_borrow_from_foreign (dev));

  if (d == NULL)
    return ___VOID;

  lineeditor_set_history_max_length (d, ___INT(max_length));

  ___device_release (___CAST(___device*,d));
  return ___VOID;
}


___SCMOBJ ___os_device_tty_paren_balance_duration_set
   ___P((___SCMOBJ dev,
         ___SCMOBJ duration),
        (dev,
         duration)
___SCMOBJ dev;
___SCMOBJ duration;)
{
  ___device_tty *d =
    ___CAST(___device_tty*,___device_borrow_from_foreign (dev));
  int duration_nsecs;

  if (d == NULL)
    return ___VOID;

  duration_nsecs = ___CAST(int,___F64UNBOX(duration) * 1e9);

  if (duration_nsecs < 0)
    duration_nsecs = 0;

  d->paren_balance_duration_nsecs = duration_nsecs;

  ___device_release (___CAST(___device*,d));
  return ___VOID;
}


___SCMOBJ ___os_device_tty_mode_set
   ___P((___SCMOBJ dev,
         ___SCMOBJ input_allow_special,
         ___SCMOBJ input_echo,
         ___SCMOBJ input_raw,
         ___SCMOBJ output_raw,
         ___SCMOBJ speed),
        (dev,
         input_allow_special,
         input_echo,
         input_raw,
         output_raw,
         speed)
___SCMOBJ dev;
___SCMOBJ input_allow_special;
___SCMOBJ input_echo;
___SCMOBJ input_raw;
___SCMOBJ output_raw;
___SCMOBJ speed;)
{
  ___device_tty *d =
    ___CAST(___device_tty*,___device_borrow_from_foreign (dev));
  ___SCMOBJ e;

  if (d == NULL)
    return ___FIX(___CLOSED_DEVICE_ERR);

  if ((e = ___device_tty_force_open (d)) == ___FIX(___NO_ERR))
    e = ___device_tty_mode_set
          (d,
           !___FALSEP(input_allow_special),
           !___FALSEP(input_echo),
           !___FALSEP(input_raw),
           !___FALSEP(output_raw),
           ___INT(speed));

  ___device_release (___CAST(___device*,d));
  return e;
}


___SCMOBJ ___os_device_tty_mode_reset ___PVOID
{
  return ___device_tty_mode_restore (NULL, 1);
}


#ifdef USE_SIGNALS


void tty_signal_handler (int sig)
{
#ifdef USE_signal
  ___set_signal_handler (sig, tty_signal_handler);
#endif

  switch (sig)
    {
    case SIGINT:
      ___tty_mod.user_interrupt_handler ();
      break;

    case SIGTERM:
      ___tty_mod.terminate_interrupt_handler ();
      break;

    case SIGWINCH:
      /* Async-signal-safe monotonic epoch bump; TTY devices observe it outside signal context. */
      ___SIGNAL_SAFE_WORD_INC (&___tty_mod.sigwinch_epoch);
      break;

    case SIGCONT:
      /* Async-signal-safe monotonic epoch bump; mode restore drains under mode_save_stack_mut. */
      ___SIGNAL_SAFE_WORD_INC (&___tty_mod.sigcont_epoch);
      break;
    }
}


#endif


#ifdef USE_WIN32


___HIDDEN BOOL WINAPI console_event_handler
   ___P((DWORD dwCtrlType),
        (dwCtrlType)
DWORD dwCtrlType;)
{
  switch (dwCtrlType)
    {
    case CTRL_CLOSE_EVENT:
    case CTRL_LOGOFF_EVENT:
    case CTRL_SHUTDOWN_EVENT:
      ___tty_mod.terminate_interrupt_handler ();
      break;
    case CTRL_C_EVENT:
    case CTRL_BREAK_EVENT:
      ___tty_mod.user_interrupt_handler ();
      break;
    }

  return TRUE;
}


#endif


___SCMOBJ ___setup_user_interrupt_handling ___PVOID
{
#ifdef USE_SIGNALS

  ___set_signal_handler (SIGINT, tty_signal_handler);
  ___set_signal_handler (SIGTERM, tty_signal_handler);
  ___set_signal_handler (SIGWINCH, tty_signal_handler);
  ___set_signal_handler (SIGCONT, tty_signal_handler);
  ___set_signal_handler (SIGTTOU, SIG_IGN);
  ___set_signal_handler (SIGTTIN, SIG_IGN);

  {
    ___sigset_type sigs;

    sigemptyset (&sigs);
    sigaddset (&sigs, SIGINT);
    sigaddset (&sigs, SIGTERM);
    sigaddset (&sigs, SIGWINCH);
    sigaddset (&sigs, SIGCONT);

    ___thread_sigmask (SIG_UNBLOCK, &sigs, NULL);
  }

#endif

#ifdef USE_WIN32

  SetConsoleCtrlHandler (console_event_handler, TRUE); /* ignore error */

#endif

  return ___FIX(___NO_ERR);
}


void ___cleanup_user_interrupt_handling ___PVOID
{
#ifdef USE_SIGNALS

  ___set_signal_handler (SIGINT, SIG_DFL);
  ___set_signal_handler (SIGTERM, SIG_DFL);
  ___set_signal_handler (SIGWINCH, SIG_DFL);
  ___set_signal_handler (SIGCONT, SIG_DFL);
  ___set_signal_handler (SIGTTOU, SIG_DFL);
  ___set_signal_handler (SIGTTIN, SIG_DFL);

  {
    ___sigset_type sigs;

    sigemptyset (&sigs);
    sigaddset (&sigs, SIGINT);
    sigaddset (&sigs, SIGTERM);
    sigaddset (&sigs, SIGWINCH);
    sigaddset (&sigs, SIGCONT);

    ___thread_sigmask (SIG_UNBLOCK, &sigs, NULL);
  }

#endif

#ifdef USE_WIN32

  SetConsoleCtrlHandler (console_event_handler, FALSE); /* ignore error */

#endif
}


___EXP_FUNC(void,___mask_user_interrupts_begin)
   ___P((___mask_user_interrupts_state *state),
        (state)
___mask_user_interrupts_state *state;)
{
#ifdef USE_SIGNALS

  ___sigset_type sigs;

  sigemptyset (&sigs);
  sigaddset (&sigs, SIGINT);
  sigaddset (&sigs, SIGTERM);
  sigaddset (&sigs, SIGWINCH);
  sigaddset (&sigs, SIGCONT);

  ___thread_sigmask (SIG_BLOCK, &sigs, state->sigset+1);

#endif
}


___EXP_FUNC(void,___mask_user_interrupts_end)
   ___P((___mask_user_interrupts_state *state),
        (state)
___mask_user_interrupts_state *state;)
{
#ifdef USE_SIGNALS

  ___thread_sigmask (SIG_SETMASK, state->sigset+1, NULL);

#endif
}


___SCMOBJ ___setup_tty_module
   ___P((void (*user_interrupt_handler) ___PVOID,
         void (*terminate_interrupt_handler) ___PVOID),
        (user_interrupt_handler,
         terminate_interrupt_handler)
void (*user_interrupt_handler) ___PVOID;
void (*terminate_interrupt_handler) ___PVOID;)
{
  if (___tty_mod.refcount == 0)
    {
      ___SCMOBJ e;

      ___MUTEX_INIT(___tty_mod.mode_save_stack_mut);

      ___tty_mod.mode_save_stack = NULL;
      ___tty_mod.sigwinch_epoch = 0;
      ___tty_mod.sigcont_epoch = 0;
      ___tty_mod.last_sigcont_epoch = 0;

      ___tty_mod.user_interrupt_handler = user_interrupt_handler;

      ___tty_mod.terminate_interrupt_handler = terminate_interrupt_handler;

      if ((e = ___setup_user_interrupt_handling ()) != ___FIX(___NO_ERR))
        {
          ___MUTEX_DESTROY(___tty_mod.mode_save_stack_mut);
          return e;
        }
    }

  ___tty_mod.refcount++;

  return ___FIX(___NO_ERR);
}


void ___cleanup_tty_module ___PVOID
{
  /********************* on Win32 this should be an InterlockedDecrement */
  if (--___tty_mod.refcount == 0)
    {
      ___cleanup_user_interrupt_handling ();
      ___MUTEX_DESTROY(___tty_mod.mode_save_stack_mut);
    }
}

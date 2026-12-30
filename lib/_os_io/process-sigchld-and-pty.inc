/*---------------------------------------------------------------------------*/

/* Child process interrupts. */

#ifdef USE_SIGNALS

___HIDDEN void sigchld_signal_handler
   ___P((int sig),
        (sig)
int sig;)
{
#ifdef USE_POSIX
  int save_errno = errno;
#ifdef USE_signal
  ___set_signal_handler (SIGCHLD, sigchld_signal_handler);
#endif

  /*
   * Async-signal-safe notification only: never call waitpid(-1) or acquire
   * locks/atomics inside SIGCHLD. Reaping runs per-PID in ordinary execution
   * context (___device_process_status_poll and orphan sweep), so concurrent
   * fork() registration across processors cannot lose child exit statuses
   * and emulated-atomic builds cannot deadlock in signal context.
   */
  ___AW_SIGNAL_STORE_RELEASE (&sigchld_pending, 1);
  errno = save_errno;
#endif
}

#endif


___SCMOBJ ___setup_child_interrupt_handling ___PVOID
{
#ifdef USE_SIGNALS

  ___set_signal_handler (SIGPIPE, SIG_IGN);
  ___set_signal_handler (SIGCHLD, sigchld_signal_handler);

  ___thread_sigmask1 (SIG_UNBLOCK, SIGCHLD, NULL);

#endif

  return ___FIX(___NO_ERR);
}


void ___cleanup_child_interrupt_handling ___PVOID
{
#ifdef USE_SIGNALS

  ___set_signal_handler (SIGPIPE, SIG_DFL);
  ___set_signal_handler (SIGCHLD, SIG_DFL);

  ___thread_sigmask1 (SIG_UNBLOCK, SIGCHLD, NULL);

#endif
}


___EXP_FUNC(void,___mask_child_interrupts_begin)
   ___P((___mask_child_interrupts_state *state),
        (state)
___mask_child_interrupts_state *state;)
{
#ifdef USE_SIGNALS

  ___thread_sigmask1 (SIG_BLOCK, SIGCHLD, state->sigset+2);

#endif
}


___EXP_FUNC(void,___mask_child_interrupts_end)
   ___P((___mask_child_interrupts_state *state),
        (state)
___mask_child_interrupts_state *state;)
{
#ifdef USE_SIGNALS

  ___thread_sigmask (SIG_SETMASK, state->sigset+2, NULL);

#endif
}

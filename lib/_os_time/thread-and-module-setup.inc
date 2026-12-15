#ifdef USE_CreateThread


/*
 * The HEARTBEAT_PRIORITY should be high so that heartbeats will occur
 * as close as possible to the correct time.
 */

#define HEARTBEAT_PRIORITY THREAD_PRIORITY_HIGHEST


___HIDDEN DWORD WINAPI heartbeat_thread_proc
   ___P((LPVOID param),
        (param)
LPVOID param;)
{
  DWORD interval = ___CAST(DWORD, ___WORD_LOAD_ACQUIRE(&___time_mod.heartbeat_interval));

  for (;;)
    {
      DWORD n = WaitForSingleObject (___time_mod.heartbeat_update, interval);

      interval = ___CAST(DWORD, ___WORD_LOAD_ACQUIRE(&___time_mod.heartbeat_interval));

      if (interval == 0)
        return 0;

      switch (n)
        {
        case WAIT_ABANDONED:
        case WAIT_OBJECT_0:
          break;

        case WAIT_TIMEOUT:
          if (___WORD_LOAD_ACQUIRE(&___time_mod.heartbeat_mask_count) == 0)
            ___time_mod.heartbeat_interrupt_handler ();
          break;

        default: /* WAIT_FAILED */
          return 0;
        }
    }

  return 0;
}


___F64 ___get_heartbeat_interval ___PVOID
{
  ___F64 result;
  ___MUTEX_LOCK(___time_mod.heartbeat_mut);
  result = ___time_mod.current_heartbeat_interval;
  ___MUTEX_UNLOCK(___time_mod.heartbeat_mut);
  return result;
}


void ___set_heartbeat_interval
   ___P((___F64 seconds),
        (seconds)
___F64 seconds;)
{
  /*
   * By default Windows will use a 64 Hz timer to implement thread
   * scheduling and this limits the resolution of the heartbeat.  For
   * higher resolution heartbeats, USE_HIGH_RES_TIMING must be defined
   * so that timeBeginPeriod(1) is called in the setup_time_management
   * function above.
   */

  ___MUTEX_LOCK(___time_mod.heartbeat_mut);

  if (seconds < 0.0) /* turn heartbeat off */
    {
      ___WORD_STORE_RELEASE(&___time_mod.heartbeat_interval, ___CAST(___WORD, INFINITE));
      SetEvent (___time_mod.heartbeat_update); /* ignore error */
      ___time_mod.current_heartbeat_interval = 0.0;
    }
  else
    {
      ___F64 msecs = seconds * 1000.0;
      DWORD m;

      if (msecs >= 4294967294.0) /* upper bound is 49.6 days! */
        m = 4294967294UL; /* note that INFINITE = 4294967295 */
      else
        {
          m = ___CAST(DWORD,msecs);
          if (m == 0) /* use smallest interval */
            m = 1;
        }

      ___WORD_STORE_RELEASE(&___time_mod.heartbeat_interval, ___CAST(___WORD, m));
      SetEvent (___time_mod.heartbeat_update); /* ignore error */
      ___time_mod.current_heartbeat_interval = m / 1000.0;
    }

  ___MUTEX_UNLOCK(___time_mod.heartbeat_mut);
}


___EXP_FUNC(void,___mask_heartbeat_interrupts_begin)
   ___P((___mask_heartbeat_interrupts_state *state),
        (state)
___mask_heartbeat_interrupts_state *state;)
{
  *___CAST(int*,state) = 1;
  ___FETCH_AND_ADD_WORD(&___time_mod.heartbeat_mask_count, 1);
}


___EXP_FUNC(void,___mask_heartbeat_interrupts_end)
   ___P((___mask_heartbeat_interrupts_state *state),
        (state)
___mask_heartbeat_interrupts_state *state;)
{
  if (*___CAST(int*,state))
    {
      *___CAST(int*,state) = 0;
      ___FETCH_AND_ADD_WORD(&___time_mod.heartbeat_mask_count, -1);
    }
}


___SCMOBJ ___setup_heartbeat_interrupt_handling ___PVOID
{
  ___SCMOBJ e;
  DWORD thread_id;
  HANDLE thread;
  HANDLE update;

  ___WORD_STORE_RELEASE(&___time_mod.heartbeat_mask_count, 0);
  ___WORD_STORE_RELEASE(&___time_mod.heartbeat_interval, ___CAST(___WORD, INFINITE));

  if ((update = CreateEvent (NULL,  /* can't inherit */
                             FALSE, /* auto reset */
                             FALSE, /* not signaled */
                             NULL)) /* no name */
      == NULL)
    e = err_code_from_GetLastError ();
  else
    {
      ___time_mod.heartbeat_update = update;

      if ((thread = CreateThread (NULL,  /* no security attributes        */
                                  65536, /* committed stack size          */
                                  heartbeat_thread_proc,
                                  0,     /* argument to thread function   */
                                  0,     /* use default creation flags    */
                                  &thread_id))
          == NULL)
        e = err_code_from_GetLastError ();
      else
        {
          ___time_mod.heartbeat_thread = thread;

          if (!SetThreadPriority (thread, HEARTBEAT_PRIORITY))
            e = err_code_from_GetLastError ();
          else
            return ___FIX(___NO_ERR);

          ___WORD_STORE_RELEASE(&___time_mod.heartbeat_interval, 0);
          SetEvent (update); /* ignore error */
          WaitForSingleObject (thread, INFINITE); /* ignore error */
          CloseHandle (thread); /* ignore error */
        }

      CloseHandle (update); /* ignore error */
    }

  return e;
}


void ___cleanup_heartbeat_interrupt_handling ___PVOID
{
  if (___time_mod.heartbeat_thread != NULL)
    {
      ___FETCH_AND_ADD_WORD(&___time_mod.heartbeat_mask_count, 1);
      ___WORD_STORE_RELEASE(&___time_mod.heartbeat_interval, 0);
      SetEvent (___time_mod.heartbeat_update); /* ignore error */
      WaitForSingleObject (___time_mod.heartbeat_thread, INFINITE); /* ignore error */
      CloseHandle (___time_mod.heartbeat_thread); /* ignore error */
      CloseHandle (___time_mod.heartbeat_update); /* ignore error */
      ___time_mod.heartbeat_update = NULL;
      ___time_mod.heartbeat_thread = NULL;
    }
}


#endif


void ___reset_heartbeat_interrupt_handling_after_fork ___PVOID
{
  /* Async-signal-safe / fork-safe child reset: never acquire heartbeat_mut
     between fork() and exec() because another SMP thread may have held it. */
#ifdef USE_setitimer
  {
    struct itimerval tv;
    tv.it_interval.tv_sec  = 0;
    tv.it_interval.tv_usec = 0;
    tv.it_value.tv_sec     = 0;
    tv.it_value.tv_usec    = 0;
    setitimer (HEARTBEAT_ITIMER, &tv, 0);
    ___time_mod.current_heartbeat_interval = 0.0;
  }
#ifdef USE_SIGNALS
  ___set_signal_handler (HEARTBEAT_SIG, SIG_IGN);
  ___thread_sigmask1 (SIG_UNBLOCK, HEARTBEAT_SIG, NULL);
#endif
#elif defined(USE_SIGNALS)
  ___set_signal_handler (HEARTBEAT_SIG, SIG_IGN);
  ___thread_sigmask1 (SIG_UNBLOCK, HEARTBEAT_SIG, NULL);
#endif
}


/*---------------------------------------------------------------------------*/

/* Time module initialization/finalization. */


___SCMOBJ ___setup_time_module
   ___P((void (*heartbeat_interrupt_handler) ___PVOID),
        (heartbeat_interrupt_handler)
void (*heartbeat_interrupt_handler) ___PVOID;)
{
  ___SCMOBJ e;
  if (!___time_mod.setup)
    {
      ___MUTEX_INIT(___time_mod.heartbeat_mut);
      ___time_mod.heartbeat_interrupt_handler = heartbeat_interrupt_handler;
      setup_time_management ();
      setup_process_times ();
      if ((e = ___setup_heartbeat_interrupt_handling ()) != ___FIX(___NO_ERR))
        {
          ___MUTEX_DESTROY(___time_mod.heartbeat_mut);
          return e;
        }
      ___time_mod.setup = 1;
      return ___FIX(___NO_ERR);
    }

  return ___FIX(___UNKNOWN_ERR);
}


void ___cleanup_time_module ___PVOID
{
  if (___time_mod.setup)
    {
      ___cleanup_heartbeat_interrupt_handling ();
      cleanup_process_times ();
      cleanup_time_management ();
      ___MUTEX_DESTROY(___time_mod.heartbeat_mut);
      ___time_mod.setup = 0;
    }
}


/*---------------------------------------------------------------------------*/

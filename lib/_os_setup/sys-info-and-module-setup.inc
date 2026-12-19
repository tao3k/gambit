/*---------------------------------------------------------------------------*/

/* System type information. */


#ifndef ___SYS_TYPE_CPU
#define ___SYS_TYPE_CPU "unknown"
#endif

#ifndef ___SYS_TYPE_VENDOR
#define ___SYS_TYPE_VENDOR "unknown"
#endif

#ifndef ___SYS_TYPE_OS
#define ___SYS_TYPE_OS "unknown"
#endif

#ifndef ___CONFIGURE_COMMAND
#define ___CONFIGURE_COMMAND "unknown"
#endif


___HIDDEN char *os_sys_type[] =
{ ___SYS_TYPE_CPU, ___SYS_TYPE_VENDOR, ___SYS_TYPE_OS, NULL };


___HIDDEN char *os_sys_type_string =
___SYS_TYPE_CPU "-" ___SYS_TYPE_VENDOR "-" ___SYS_TYPE_OS;


___HIDDEN char *configure_command_string = ___CONFIGURE_COMMAND;


char **___os_system_type ___PVOID
{
  return os_sys_type;
}


char *___os_system_type_string ___PVOID
{
  return os_sys_type_string;
}


char *___os_configure_command_string ___PVOID
{
  return configure_command_string;
}


/*---------------------------------------------------------------------------*/

/* C compilation environment information. */


#ifndef ___OBJ_EXTENSION
#define ___OBJ_EXTENSION ".obj"
#endif

#ifndef ___EXE_EXTENSION
#define ___EXE_EXTENSION ".exe"
#endif

#ifndef ___BAT_EXTENSION
#define ___BAT_EXTENSION ".bat"
#endif


___HIDDEN char *os_obj_extension_string = ___OBJ_EXTENSION;

___HIDDEN char *os_exe_extension_string = ___EXE_EXTENSION;

___HIDDEN char *os_bat_extension_string = ___BAT_EXTENSION;


char *___os_obj_extension_string ___PVOID
{
  return os_obj_extension_string;
}


char *___os_exe_extension_string ___PVOID
{
  return os_exe_extension_string;
}


char *___os_bat_extension_string ___PVOID
{
  return os_bat_extension_string;
}


/*---------------------------------------------------------------------------*/


___HIDDEN void heartbeat_intr ___PVOID
{
  /**** belongs elsewhere */
  ___raise_interrupt_from_signal (___INTR_HEARTBEAT);
}


___HIDDEN void user_intr ___PVOID
{
  /**** belongs elsewhere */
  /* send interrupt only to processor 0 of vm 0 */
  ___virtual_machine_state ___vms = &___GSTATE->vmstate0;
  ___raise_interrupt_from_signal_pstate (___PSTATE_FROM_PROCESSOR_ID(0,___vms), ___INTR_USER);
}


___HIDDEN void terminate_intr ___PVOID
{
  /**** belongs elsewhere */
  ___raise_interrupt_from_signal (___INTR_TERMINATE);
}


#ifdef USE_POSIX


#ifdef ___DEBUG_CTRL_FLOW_HISTORY
#define USE_CRASH_SIGNAL_HANDLER
#else
#ifdef USE_backtrace_symbols_fd
#ifdef ___DEBUG_C_BACKTRACE
#define USE_CRASH_SIGNAL_HANDLER
#endif
#endif
#endif

#ifdef USE_CRASH_SIGNAL_HANDLER

#ifdef ___DEBUG_CTRL_FLOW_HISTORY

___HIDDEN void log_ctrl_flow_history ___PVOID
{
  ___print_ctrl_flow_history ();
}

#endif

___HIDDEN void crash_signal_handler
   ___P((int sig),
        (sig)
int sig;)
{
  static char *msgs[] = { "Process crashed with ", "unknown signal", NULL };

#ifdef ___DEBUG_C_BACKTRACE
#ifdef USE_backtrace_symbols_fd

  {
    void *ret_adrs[100];
    ___SIZE_T n = backtrace (ret_adrs, sizeof (ret_adrs) / sizeof (void*));

    backtrace_symbols_fd (ret_adrs, n, STDERR_FILENO);
  }

#endif
#endif

#ifdef ___DEBUG_CTRL_FLOW_HISTORY

  log_ctrl_flow_history ();

#endif

  switch (sig)
    {
    case SIGTERM:
      msgs[1] = "SIGTERM";
      break;

    case SIGBUS:
      msgs[1] = "SIGBUS";
      break;

    case SIGSEGV:
      msgs[1] = "SIGSEGV";
      break;

    case SIGILL:
      msgs[1] = "SIGILL";
      break;
    }

  ___fatal_error (msgs);
}

#endif

#endif


___SCMOBJ ___setup_os_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  return ___setup_io_pstate (___ps);
}


void ___cleanup_os_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___cleanup_io_pstate (___ps);
}


___SCMOBJ ___setup_os_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  return ___setup_io_vmstate (___vms);
}


void ___cleanup_os_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___cleanup_io_vmstate (___vms);
}


___SCMOBJ ___setup_os ___PVOID
{
  ___SCMOBJ e;

  /*
   * To perform correct cleanup when the program terminates an
   * "atexit (___cleanup)" is performed in "setup_io" in certain
   * environments.  There must not be any possibility of program
   * termination through "exit (...)" between the "atexit (...)"
   * and the entry of "___setup_mem".  This guarantees that
   * "___cleanup" does not access dangling pointers.
   */

  if ((e = ___setup_base_module ()) == ___FIX(___NO_ERR)) {
    if ((e = ___setup_thread_module ()) == ___FIX(___NO_ERR)) {
      setup_os_db_locks ();
      if ((e = ___setup_time_module (heartbeat_intr)) == ___FIX(___NO_ERR)) {
        if ((e = ___setup_shell_module ()) == ___FIX(___NO_ERR)) {
          if ((e = ___setup_files_module ()) == ___FIX(___NO_ERR)) {
            if ((e = ___setup_dyn_module ()) == ___FIX(___NO_ERR)) {
              if ((e = ___setup_tty_module (user_intr, terminate_intr)) == ___FIX(___NO_ERR)) {
                if ((e = ___setup_io_module ()) == ___FIX(___NO_ERR)) {
#ifdef USE_SIGNALS
#ifdef USE_CRASH_SIGNAL_HANDLER
                  ___set_signal_handler (SIGTERM, crash_signal_handler);
                  ___set_signal_handler (SIGBUS,  crash_signal_handler);
                  ___set_signal_handler (SIGSEGV, crash_signal_handler);
                  ___set_signal_handler (SIGILL,  crash_signal_handler);
                  ___set_signal_handler (SIGABRT, crash_signal_handler);
#endif
#endif
                  return ___FIX(___NO_ERR);
                }
                ___cleanup_tty_module ();
              }
              ___cleanup_dyn_module ();
            }
            ___cleanup_files_module ();
          }
          ___cleanup_shell_module ();
        }
        ___cleanup_time_module ();
      }
      cleanup_os_db_locks ();
      ___cleanup_thread_module ();
    }
    ___cleanup_base_module ();
  }

  return e;
}


void ___cleanup_os ___PVOID
{
  ___cleanup_io_module ();
  ___cleanup_tty_module ();
  ___cleanup_dyn_module ();
  ___cleanup_files_module ();
  ___cleanup_shell_module ();
  ___cleanup_time_module ();
  cleanup_os_db_locks ();
  ___cleanup_thread_module ();
  ___cleanup_base_module ();
}


/*---------------------------------------------------------------------------*/

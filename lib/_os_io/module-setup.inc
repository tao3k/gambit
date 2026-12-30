/*---------------------------------------------------------------------------*/

/* I/O module initialization/finalization. */


___SCMOBJ ___setup_io_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SCMOBJ e = ___FIX(___NO_ERR);

#ifdef USE_POSIX

  if (!___fdset_init (___ps))
    return ___FIX(___HEAP_OVERFLOW_ERR);

#endif

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

#ifdef USE_POSIX

  if ((e = ___open_half_duplex_pipe (&___ps->os.select_abort, 1)) == ___FIX(___NO_ERR))
    {
      if (___set_fd_blocking_mode (___ps->os.select_abort.writing_fd, 0) < 0 ||
          ___set_fd_blocking_mode (___ps->os.select_abort.reading_fd, 0) < 0)
        e = err_code_from_errno ();
    }

#endif

#ifdef USE_WIN32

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
#ifdef USE_epoll
  epoll_cleanup ();
#endif

#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

#ifdef USE_POSIX

  ___close_half_duplex_pipe (&___ps->os.select_abort, 2);

#endif

#ifdef USE_WIN32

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

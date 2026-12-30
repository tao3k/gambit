/*---------------------------------------------------------------------------*/

/* I/O module initialization/finalization. */


___SCMOBJ ___setup_io_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SCMOBJ e = ___FIX(___NO_ERR);

#ifdef USE_POSIX
  ___ps->os.select_abort.reading_fd = -1;
  ___ps->os.select_abort.writing_fd = -1;
  ___WORD_STORE_RELEASE (&___ps->os.reactor, 0);

  if (!___fdset_init (___ps))
    return ___FIX(___HEAP_OVERFLOW_ERR);

  {
    ___select_reactor *r = reactor_create (___ps);
    if (r == NULL)
      {
        ___fdset_cleanup (___ps);
        return ___FIX(___HEAP_OVERFLOW_ERR);
      }
    ___WORD_STORE_RELEASE (&___ps->os.reactor, ___CAST(___WORD, r));
  }

#if defined(USE_ASYNC_DEVICE_SELECT_ABORT) && !defined(USE_kqueue) && !defined(USE_epoll)

  if ((e = ___open_half_duplex_pipe (&___ps->os.select_abort, 1)) == ___FIX(___NO_ERR))
    {
      if (___set_fd_blocking_mode (___ps->os.select_abort.writing_fd, 0) < 0 ||
          ___set_fd_blocking_mode (___ps->os.select_abort.reading_fd, 0) < 0)
        {
          e = err_code_from_errno ();
          ___close_half_duplex_pipe (&___ps->os.select_abort, 2);
          ___ps->os.select_abort.reading_fd = -1;
          ___ps->os.select_abort.writing_fd = -1;
        }
#ifdef USE_select_or_poll
      else if (___ps->os.select_abort.reading_fd >= ___ps->os.fdset.size)
        {
#ifdef USE_FDSET_RESIZING
          int newsize = (___ps->os.select_abort.reading_fd + ___FDBITS) & ~(___FDBITS - 1);
          if (!___fdset_realloc (___ps, newsize))
            {
              e = ___FIX(___HEAP_OVERFLOW_ERR);
              ___close_half_duplex_pipe (&___ps->os.select_abort, 2);
              ___ps->os.select_abort.reading_fd = -1;
              ___ps->os.select_abort.writing_fd = -1;
            }
#else
          e = ___FIX(___UNKNOWN_ERR);
          ___close_half_duplex_pipe (&___ps->os.select_abort, 2);
          ___ps->os.select_abort.reading_fd = -1;
          ___ps->os.select_abort.writing_fd = -1;
#endif
        }
#endif
    }

  if (e != ___FIX(___NO_ERR))
    {
      ___select_reactor *r =
        ___CAST(___select_reactor*, ___WORD_LOAD_ACQUIRE (&___ps->os.reactor));
      ___WORD_STORE_RELEASE (&___ps->os.reactor, 0);
      reactor_destroy (r);
      ___fdset_cleanup (___ps);
    }

#endif

#endif

#ifdef USE_WIN32
#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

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
#ifdef USE_POSIX
  {
    ___select_reactor *r =
      ___CAST(___select_reactor*, ___WORD_LOAD_ACQUIRE (&___ps->os.reactor));
    ___WORD_STORE_RELEASE (&___ps->os.reactor, 0);
    reactor_destroy (r);
  }
#ifdef USE_ASYNC_DEVICE_SELECT_ABORT
  if (___ps->os.select_abort.reading_fd >= 0 ||
      ___ps->os.select_abort.writing_fd >= 0)
    {
      ___close_half_duplex_pipe (&___ps->os.select_abort, 2);
      ___ps->os.select_abort.reading_fd = -1;
      ___ps->os.select_abort.writing_fd = -1;
    }
#endif
  ___fdset_cleanup (___ps);
#endif

#ifdef USE_WIN32
#ifdef USE_ASYNC_DEVICE_SELECT_ABORT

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

void ___epoll_fd_opened ___P((int fd), (fd) int fd;) { (void)fd; }
void ___epoll_fd_closing ___P((int fd), (fd) int fd;) { (void)fd; }
___BOOL ___epoll_enable ___P((___BOOL enable), (enable) ___BOOL enable;) { (void)enable; return 0; }
int ___epoll_state ___PVOID { return ___EPOLL_OFF; }
int ___epoll_restart ___PVOID { return ___EPOLL_OFF; }
___SCMOBJ ___os_condvar_epoll_add ___P((___SCMOBJ condvar, int room), (condvar, room) ___SCMOBJ condvar; int room;)
{ (void)condvar; (void)room; return ___FIX(-1); }
___SCMOBJ ___os_condvar_epoll_remove ___P((___SCMOBJ condvar), (condvar) ___SCMOBJ condvar;)
{ (void)condvar; return ___FIX(-1); }
int ___epoll_next_ready ___PVOID { return -1; }

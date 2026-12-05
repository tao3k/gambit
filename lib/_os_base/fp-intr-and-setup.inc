/*---------------------------------------------------------------------------*/

/* Floating point environment setup. */


___HIDDEN void setup_fp ___PVOID
{
#ifdef USE_get_fpc_csr

  /* Enable denormalized numbers. */

  union fpc_csr csr;

  csr.fc_word = get_fpc_csr ();
  csr.fc_struct.flush = 0;
  set_fpc_csr (csr.fc_word);

#endif

#ifdef USE_control87

#ifdef __LCC__

#define FP_EXC_MASK _MCW_EM
#define FP_EXC_CW \
(_EM_INVALID+_EM_ZERODIVIDE+_EM_OVERFLOW+_EM_UNDERFLOW+_EM_INEXACT+_EM_DENORMAL)

  _control87 (FP_EXC_CW, FP_EXC_MASK);

#else

#define FP_EXC_MASK MCW_EM
#define FP_EXC_CW \
(EM_INVALID+EM_ZERODIVIDE+EM_OVERFLOW+EM_UNDERFLOW+EM_INEXACT+EM_DENORMAL)

  _control87 (FP_EXC_CW, FP_EXC_MASK);

#endif

#endif

#ifdef USE__FPU_SETCW

#define FPU_CW \
(_FPU_MASK_IM+_FPU_MASK_ZM+_FPU_MASK_OM+_FPU_MASK_UM+_FPU_MASK_PM+ \
_FPU_MASK_DM+_FPU_DOUBLE+_FPU_RC_NEAREST)

  fpu_control_t cw = FPU_CW;
  _FPU_SETCW (cw);

#endif
}


___HIDDEN void cleanup_fp ___PVOID
{
}


/*---------------------------------------------------------------------------*/

/* Interrupt handling. */


#ifdef USE_SIGNALS


void ___set_signal_handler
   ___P((int sig,
         void (*handler) ___P((int sig),())),
        (sig,
         handler)
int sig;
void (*handler) ___P((int sig),());)
{
#ifdef USE_sigaction
  struct sigaction act;
  act.sa_handler = handler;
  act.sa_flags = 0;
#ifdef SA_INTERRUPT
  act.sa_flags |= SA_INTERRUPT;
#endif
  sigemptyset (&act.sa_mask);
  sigaction (sig, &act, 0);
#endif

#ifdef USE_signal
  signal (sig, handler);
#endif
}


#endif


/*---------------------------------------------------------------------------*/

/* Basic OS services module initialization/finalization. */


#ifdef USE_CLASSIC_MACOS


#define test_bit(n,i) ((n)&(1<<(i)))


___HIDDEN TrapType get_trap_type
   ___P((short trap_num),
        (trap_num)
short trap_num;)
{
  /* OS traps start with A0, Tool traps with A8 or AA. */

  if (trap_num & 0x0800)
    return ToolTrap;
  else
    return OSTrap;
}


___HIDDEN short nb_toolbox_traps ___PVOID
{
  /* InitGraf (trap $A86E) is always implemented. */

  if (NGetTrapAddress (0xA86E, ToolTrap) == NGetTrapAddress (0xAA6E, ToolTrap))
    return (0x200);
  else
    return (0x400);
}


___HIDDEN ___BOOL trap_exists
  ___P((short trap_num),
       (trap_num)
short trap_num;)
{
  TrapType typ = get_trap_type (trap_num);
  if ((typ == ToolTrap) && ((trap_num &= 0x07FF) >= nb_toolbox_traps ()))
    return 0;
  return (NGetTrapAddress (_Unimplemented, ToolTrap) !=
          NGetTrapAddress (trap_num, typ));
}


#endif


___SCMOBJ ___setup_base_module ___PVOID
{
  if (___base_mod.refcount++ == 0)
    {
#ifdef ___BASE_MODULE_INIT_CODE
      ___BASE_MODULE_INIT_CODE;
#endif

#ifdef USE_CLASSIC_MACOS

      {
        long response;

        ___base_mod.has_GetUTCDateTime = trap_exists (_UTCDateTime);
        ___base_mod.has_GetDateTime = trap_exists (_GetDateTime);
        ___base_mod.has_ReadLocation = trap_exists (_ReadLocation);
        ___base_mod.has_Delay = trap_exists (_Delay);
        ___base_mod.has_IdleUpdate = trap_exists (_IdleUpdate);
        ___base_mod.has_WaitNextEvent = trap_exists (_WaitNextEvent);
        ___base_mod.has_OSDispatch = trap_exists (_OSDispatch);

        ___base_mod.has_FindFolder =
          (Gestalt (gestaltFindFolderAttr, &response) == noErr &&
           test_bit (response, gestaltFindFolderPresent));

        ___base_mod.has_AliasMgr =
          (Gestalt (gestaltAliasMgrAttr, &response) == noErr &&
           test_bit (response, gestaltAliasMgrPresent));

        ___base_mod.has_AppleEvents =
          (Gestalt (gestaltAppleEventsAttr, &response) == noErr &&
           test_bit (response, gestaltAppleEventsPresent));
      }

#endif

      if (___setup_shell_module () == ___FIX(___NO_ERR))
        {
#ifdef ___DEBUG_ALLOC_MEM

          ___base_mod.alloc_mem_calls = 0;
          ___base_mod.free_mem_calls = 0;

#endif

#ifdef ___DEBUG_LOG

          ___base_mod.debug = ___fopen ("gambit.log", "w");

          if (___base_mod.debug == NULL)
            ___base_mod.debug = ___stderr;

          ___printf ("*** START OF DEBUGGING TRACES\n");

#endif

          setup_fp ();

          return ___FIX(___NO_ERR);
        }
      else
        return ___FIX(___UNKNOWN_ERR);
    }

  return ___FIX(___NO_ERR);
}


void ___cleanup_base_module ___PVOID
{
  if (--___base_mod.refcount == 0)
    {
      cleanup_fp ();

      ___cleanup_shell_module ();

#ifdef ___DEBUG_LOG

#ifdef ___DEBUG_ALLOC_MEM

      if (___base_mod.alloc_mem_calls != ___base_mod.free_mem_calls)
        {
          ___printf ("*** MEMORY LEAK: alloc_mem_calls = %ld  free_mem_calls = %ld\n",
                     ___base_mod.alloc_mem_calls,
                     ___base_mod.free_mem_calls);
        }

#endif

      if (___base_mod.debug != ___stderr)
        ___fclose (___base_mod.debug);

#endif
    }
}


/*---------------------------------------------------------------------------*/

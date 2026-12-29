___EXP_FUNC(___SCMOBJ,___setup)
   ___P((___setup_params_struct *setup_params),
        (setup_params)
___setup_params_struct *setup_params;)
{
  ___SCMOBJ err;
  ___virtual_machine_state ___vms = &___GSTATE->vmstate0;
  ___processor_state ___ps = ___PSTATE_FROM_PROCESSOR_ID(0,___vms);
  ___SCMOBJ module_descrs;
  ___SCMOBJ supply_modules;
  ___mod_or_lnk mol;

  /*
   * Check for valid setup_params structure.
   */

  if (setup_params == 0 ||
      setup_params->version != ___VERSION)
    return ___FIX(___UNKNOWN_ERR);

  /*
   * Remember setup parameters.
   */

  ___GSTATE->setup_params = *setup_params;

  /*
   * Disallow cleanup, in case setup fails.
   */

  ___GSTATE->setup_state = 2;

  /*
   * Set virtual machine to clean state.
   */

  ___vms->processor_count = 0;
  ___vms->lifecycle = NULL;

#ifndef ___SINGLE_VM

  ___vms->prev = ___vms;
  ___vms->next = ___vms;

#endif

#ifndef ___SINGLE_THREADED_VMS
  {
    int i;
    for (i = 0; i < ___FOREIGN_PTR_LOCK_STRIPES; i++)
      ___MUTEX_INIT(___GSTATE->foreign_ptr_mut[i]);
  }
#endif

#ifdef ___DEBUG

  /*
   * Check that the endianness is correct.
   */

  ___U16 endianness_test = 0x0102;

  if (*___CAST(___U8*,&endianness_test) !=
#ifdef ___LITTLE_ENDIAN
      0x02
#else
      0x01
#endif
      )
    {
      static char *msgs[] = { "Endianness is incorrectly set!", NULL };
      ___fatal_error (msgs);
    }

#endif

  /*
   * Setup interrupt system of processor 0 of vm 0.
   */

  {
    ___virtual_machine_state ___vms = &___GSTATE->vmstate0;
    setup_interrupts_pstate (___PSTATE_FROM_PROCESSOR_ID(0,___vms));
  }

  /*
   * Setup support for dynamic linking.
   */

  setup_dynamic_linking ();

  /*
   * Setup the operating system and memory management modules.
   */

  if ((err = setup_os_and_mem ()) != ___FIX(___NO_ERR))
    return err;

  /*
   * Allow cleanup.
   */

  ___GSTATE->setup_state = 1;

  /*
   * Setup program's linker structure.
   */

  mol = linker_to_mod_or_lnk (___GSTATE->setup_params.linker);

  /*
   * Initialize symbol table, keyword table, global variables
   * and primitives.
   */

  init_symkey_glo1 (mol);
  if ((err = init_symkey_glo2 (mol)) != ___FIX(___NO_ERR))
    return err;

  do
    {

      /*
       * Setup each module.
       */

      err = setup_modules (___ps, mol, 0);

      if (___FIXNUMP(err))
        break;

      ___GSTATE->program_descr = err;

      /*
       * Setup kernel handlers.
       */

      setup_kernel_handlers ();

      /*
       * Create list of command line arguments (for ##command-line).
       */

      if ((err = setup_command_line_arguments ())
          != ___FIX(___NO_ERR))
        break;

      /*
       * Setup the main virtual machine.
       */

      if ((err = ___setup_vmstate (___vms))
          != ___FIX(___NO_ERR))
        break;

#ifndef ___SINGLE_THREADED_VMS

      /*
       * Associate the current OS thread with the processor state
       * it is running.
       */

      if ((err = ___thread_init_from_self (&___ps->os_thread))
          != ___FIX(___NO_ERR))
        break;

#endif

      /*
       * Setup current OS thread so that it can find the processor state
       * it is running.
       */

      ___thread_set_pstate (___ps);

      /*
       * By convention, the main module is the last one in the module
       * descriptors.
       */

      module_descrs = ___VECTORELEM(___GSTATE->program_descr, 0);

      supply_modules = ___VECTORELEM(___VECTORELEM(module_descrs,
                                                   ___INT(___VECTORLENGTH(module_descrs))-1),
                                     ___MODULE_DESCR_SUPPLY_MODS);

      ___vms->main_module_ref = ___VECTORELEM(supply_modules,
                                              ___INT(___VECTORLENGTH(supply_modules))-1);

      /*
       * Start virtual machine execution by loading _kernel module.
       */

      err = ___run (___PSP
                    ___VECTORELEM(
                      ___VECTORELEM(___VECTORELEM(___GSTATE->program_descr, 0), 0),
                      ___MODULE_DESCR_THUNK));
    } while (0);

  /*
   * Cleanup if there are any errors.
   */

  if (err != ___FIX(___NO_ERR))
    ___cleanup ();

  return err;
}


/*---------------------------------------------------------------------------*/

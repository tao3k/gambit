/*---------------------------------------------------------------------------*/

/*
 * Setup program and execute it.
 */


___HIDDEN void cleanup_os_and_mem_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___cleanup_zero_gc_enclave (___ps);
  ___cleanup_mem_pstate (___ps);
  ___cleanup_os_pstate (___ps);
}


___HIDDEN ___SCMOBJ setup_os_and_mem_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SCMOBJ err;

  if ((err = ___setup_os_pstate (___ps)) == ___FIX(___NO_ERR))
    {
      if ((err = ___setup_mem_pstate (___ps)) != ___FIX(___NO_ERR))
        ___cleanup_os_pstate (___ps);
    }

  return err;
}


___HIDDEN void cleanup_os_and_mem_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___cleanup_mem_vmstate (___vms);
  ___cleanup_os_vmstate (___vms);
}


___HIDDEN ___SCMOBJ setup_os_and_mem_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___SCMOBJ err;

  if ((err = ___setup_os_vmstate (___vms)) == ___FIX(___NO_ERR))
    {
      if ((err = ___setup_mem_vmstate (___vms)) != ___FIX(___NO_ERR))
        ___cleanup_os_vmstate (___vms);
    }

  return err;
}


___HIDDEN void cleanup_os_and_mem ___PVOID
{
  ___cleanup_mem ();
  ___cleanup_os ();
}


___HIDDEN ___SCMOBJ setup_os_and_mem ___PVOID
{
  ___SCMOBJ err;

  if ((err = ___setup_os ()) == ___FIX(___NO_ERR))
    {
      if ((err = ___setup_mem ()) != ___FIX(___NO_ERR))
        ___cleanup_os ();
    }

  return err;
}


#ifndef ___SINGLE_THREADED_VMS

___HIDDEN void setup_sync_op_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___STATIC_ASSERT(sizeof(___ps->sync_futex_seq) == sizeof(uint32_t),
                   "sync_futex_u32_size");

  ___ps->sync_futex_seq = 0;
  ___ps->sync_futex_waiters = 0;

  SYNC_INIT_MSG(___ps->sync_id0);
  SYNC_INIT_MSG(___ps->sync_id1);
  SYNC_INIT_MSG(___ps->sync_id2);

  ___MUTEX_INIT(___ps->sync_mut);
  ___CONDVAR_INIT(___ps->sync_cv);
}


___HIDDEN void cleanup_sync_op_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  /*
   * Synchronize with any parent still executing ___CONDVAR_SIGNAL inside
   * SYNC_SEND_MSG on this processor's sync_cv before destroying sync_cv
   * and sync_mut.
   */
  ___MUTEX_LOCK(___ps->sync_mut);
  ___MUTEX_UNLOCK(___ps->sync_mut);
  ___CONDVAR_DESTROY(___ps->sync_cv);
  ___MUTEX_DESTROY(___ps->sync_mut);
}

#endif


___EXP_FUNC(void,___cleanup_pstate)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifndef ___SINGLE_THREADED_VMS
  cleanup_sync_op_pstate (___ps);
#endif
  cleanup_interrupts_pstate (___ps);
  cleanup_os_and_mem_pstate (___ps);
}


___EXP_FUNC(___SCMOBJ,___setup_pstate)
   ___P((___processor_state ___ps,
         ___virtual_machine_state ___vms),
        (___ps,
         ___vms)
___processor_state ___ps;
___virtual_machine_state ___vms;)
{
  ___SCMOBJ err;
  int i;

  /*
   * Processors need to know in which VM they are.
   */

#ifndef ___SINGLE_THREADED_VMS
  ___ps->vmstate = ___vms;
#endif
  ___AW_INIT_SET (&___ps->runq_bit_active_, 0);
  ___AW_INIT_SET (&___ps->idle_parked_, 0);
  ___AW_INIT_SET (&___ps->unnotified_local_work_, 0);

  /*
   * Setup interrupt system of this processor.
   */

  if (!(___vms == &___GSTATE->vmstate0 && ___PROCESSOR_ID(___ps, ___vms) == 0))
    setup_interrupts_pstate (___ps);  /* processor 0 of vm 0 has early init */

  /*
   * Setup processor's OS specific structures and memory management.
   */

  if ((err = setup_os_and_mem_pstate (___ps)) != ___FIX(___NO_ERR))
    {
      if (!(___vms == &___GSTATE->vmstate0 && ___PROCESSOR_ID(___ps, ___vms) == 0))
        cleanup_interrupts_pstate (___ps);
      return err;
    }

  ___ACTLOG_PS(run,green);

  /*
   * Setup Scheme processor object of this processor.
   */

  setup_processor_scmobj_pstate (___ps);

  /*
   * Setup registers.
   */

  for (i=0; i<___CAST(int, sizeof(___ps->r)/sizeof(*___ps->r)); i++)
    ___ps->r[i] = ___VOID;

  for (i=0; i<___CAST(int, sizeof(___ps->saved)/sizeof(*___ps->saved)); i++)
    ___ps->saved[i] = ___VOID;

  for (i=0; i<___CAST(int, sizeof(___ps->type_cache)/sizeof(*___ps->type_cache)); i++)
    ___ps->type_cache[i] = ___VOID;

  /*
   * Copy handlers from global state to processor state.
   */

  ___ps->handler_sfun_conv_error = ___GSTATE->handler_sfun_conv_error;
  ___ps->handler_cfun_conv_error = ___GSTATE->handler_cfun_conv_error;
  ___ps->handler_stack_limit     = ___GSTATE->handler_stack_limit;
  ___ps->handler_heap_limit      = ___GSTATE->handler_heap_limit;
  ___ps->handler_not_proc        = ___GSTATE->handler_not_proc;
  ___ps->handler_not_proc_glo    = ___GSTATE->handler_not_proc_glo;
  ___ps->handler_wrong_nargs     = ___GSTATE->handler_wrong_nargs;
  ___ps->handler_get_rest        = ___GSTATE->handler_get_rest;
  ___ps->handler_get_key         = ___GSTATE->handler_get_key;
  ___ps->handler_get_key_rest    = ___GSTATE->handler_get_key_rest;
  ___ps->handler_force           = ___GSTATE->handler_force;
  ___ps->handler_return_to_c     = ___GSTATE->handler_return_to_c;
  ___ps->handler_break           = ___GSTATE->handler_break;
  ___ps->internal_return         = ___GSTATE->internal_return;
  ___ps->dynamic_env_bind_return = ___GSTATE->dynamic_env_bind_return;

  /*
   * Setup exception handling.
   */

#ifdef ___USE_SETJMP

  ___ps->catcher = 0;

#endif

  ___ps->ffi_park_depth = 0;
  ___ps->zero_gc_region_depth_ = 0;
  ___ps->zero_gc_region_active_ = 0;
#ifndef ___SINGLE_THREADED_VMS
  ___ps->zero_gc_home_proc_id_ = ___CAST(___UWORD, ___PROCESSOR_ID(___ps, ___vms));
#else
  ___ps->zero_gc_home_proc_id_ = 0u;
#endif
  ___AW_INIT_SET(&___ps->zero_gc_blocking_wait_, 0);
  ___ps->zero_gc_violation_ = ___ZERO_GC_VIOLATION_NONE;
  ___ps->zero_gc_arena_base_ = NULL;
  ___ps->zero_gc_arena_end_ = NULL;
  ___ps->zero_gc_stack_base_ = NULL;
  ___ps->zero_gc_stack_end_ = NULL;
  ___ps->zero_gc_enclave_ = NULL;
  ___ps->zero_gc_entries_ = 0;
  ___ps->zero_gc_violations_ = 0;
  ___ps->zero_gc_scratch_peak_words_ = 0;

  /*
   * Setup synchronous operation system.
   */

#ifndef ___SINGLE_THREADED_VMS

  setup_sync_op_pstate (___ps);

#endif

  return ___FIX(___NO_ERR);
}


___HIDDEN void cleanup_vmstate_stages
   ___P((___virtual_machine_state ___vms,
         int cleanup_pstate0),
        (___vms,
         cleanup_pstate0)
___virtual_machine_state ___vms;
int cleanup_pstate0;)
{
  ___vm_lifecycle *life = ___CAST(___vm_lifecycle*, ___vms->lifecycle);

  if (life == NULL)
    {
      cleanup_os_and_mem_vmstate (___vms);
      ___cleanup_actlog_vmstate (___vms);
      return;
    }

  if (cleanup_pstate0 && (life->setup_stages & ___VM_SETUP_PROCESSOR))
    {
      ___cleanup_pstate (___PSTATE_FROM_PROCESSOR_ID(0, ___vms));
      life->setup_stages &= ~___VM_SETUP_PROCESSOR;
    }

  if (!(life->setup_stages & ___VM_SETUP_PROCESSOR))
    vm_int_store_rel (&___vms->processor_count, 0);

  if (life->setup_stages & ___VM_SETUP_OS_MEM)
    {
      cleanup_os_and_mem_vmstate (___vms);
      life->setup_stages &= ~___VM_SETUP_OS_MEM;
    }

  if (life->setup_stages & ___VM_SETUP_ACTLOG)
    {
      ___cleanup_actlog_vmstate (___vms);
      life->setup_stages &= ~___VM_SETUP_ACTLOG;
    }

  vm_word_store_rel (&life->phase, ___VM_PHASE_DRAINED);
  vm_lifecycle_destroy (___vms);
}


___HIDDEN void abort_vm_setup
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  cleanup_vmstate_stages (___vms, 1);
  vm_int_store_rel (&___vms->processor_count, 0);
}


___EXP_FUNC(void,___cleanup_vmstate)
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___vm_lifecycle *life;
  ___BOOL need_unlink = 0;

  if (___vms == NULL)
    return;

  life = ___CAST(___vm_lifecycle*, ___vms->lifecycle);
  if (life != NULL)
    {
      vm_word_store_rel (&life->phase, ___VM_PHASE_CLOSING);
      (void)vm_members_close (___vms);
      need_unlink = (life->setup_stages & ___VM_SETUP_PUBLISHED) != 0 &&
                    ___vms != &___GSTATE->vmstate0;
    }

  if (need_unlink && vm_registry_writer_acquire_from_open ())
    {
      vm_registry_remove (___vms);
      life->setup_stages &= ~___VM_SETUP_PUBLISHED;
      vm_registry_writer_open ();
    }

  cleanup_vmstate_stages (___vms, ___vms != &___GSTATE->vmstate0);
}


___EXP_FUNC(___SCMOBJ,___setup_vmstate)
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___SCMOBJ err;
  ___vm_lifecycle *life;
  ___BOOL is_root;

  if (___vms == NULL)
    return ___FIX(___UNKNOWN_ERR);

  is_root = (___vms == &___GSTATE->vmstate0);

  if (is_root)
    {
      if (!vm_registry_writer_acquire_from_closed ())
        return ___FIX(___UNKNOWN_ERR);
    }
  else
    {
#ifdef ___SINGLE_VM
      return ___FIX(___UNKNOWN_ERR);
#else
      if (!vm_registry_writer_acquire_from_open ())
        return ___FIX(___UNKNOWN_ERR);
      if (vm_registry_contains (___vms))
        {
          vm_registry_writer_open ();
          return ___FIX(___UNKNOWN_ERR);
        }
#endif
    }

  life = vm_lifecycle_create (___vms);
  if (life == NULL)
    {
      if (is_root)
        vm_registry_writer_close ();
      else
        vm_registry_writer_open ();
      return ___FIX(___HEAP_OVERFLOW_ERR);
    }

  /*
   * Virtual machine starts off with a single processor.
   */

  vm_int_store_rel (&___vms->processor_count, 1);
  ___vms->mem.target_processor_count_ = 1;
  {
    int bidx;
    for (bidx = 0; bidx < ___RUNQ_BITMAP_WORDS; bidx++)
      ___AW_INIT_SET (&___vms->runq_nonempty_bits_[bidx], 0);
  }
  ___AU32_INIT_SET (&___vms->work_parker_word_, 0);
  ___AW_INIT_SET (&___vms->work_parker_fallback_epoch_, 0);
  ___AW_INIT_SET (&___vms->untimed_idle_count_, 0);
  ___AW_INIT_SET (&___vms->solo_lease_owner_, -1);
  ___AW_INIT_SET (&___vms->solo_lease_revoke_req_, 0);
  ___AU32_INIT_SET (&___vms->solo_lease_seq_, 0);
  ___AW_INIT_SET (&___vms->gc_intr_pending_, 0);

  /*
   * Setup ticket lock debugging.
   */

#ifdef ___DEBUG_TICKETLOCK

  ___vms->ticketlock_history_index = 0;

#endif

  /*
   * Setup Scheme VM object.
   */

  setup_vm_scmobj_vmstate (___vms);

  /*
   * Setup virtual machine's activity log.
   */

  if ((err = ___setup_actlog_vmstate (___vms)) != ___FIX(___NO_ERR))
    goto fail;
  life->setup_stages |= ___VM_SETUP_ACTLOG;

  /*
   * Setup virtual machine's OS specific structures and memory management.
   */

  if ((err = setup_os_and_mem_vmstate (___vms)) != ___FIX(___NO_ERR))
    goto fail;
  life->setup_stages |= ___VM_SETUP_OS_MEM;

  /*
   * Setup the main processor of the virtual machine.
   */

  if ((err = ___setup_pstate (___PSTATE_FROM_PROCESSOR_ID(0,___vms), ___vms))
      != ___FIX(___NO_ERR))
    goto fail;
  life->setup_stages |= ___VM_SETUP_PROCESSOR;

  /*
   * Publish VM into the global lock-free registry only after every stage
   * has succeeded.
   */

  vm_word_store_rel (&life->phase, ___VM_PHASE_LIVE);
  vm_registry_publish (___vms);
  life->setup_stages |= ___VM_SETUP_PUBLISHED;
  vm_registry_writer_open ();

  return ___FIX(___NO_ERR);

fail:
  abort_vm_setup (___vms);
  if (is_root)
    vm_registry_writer_close ();
  else
    vm_registry_writer_open ();
  return err;
}


___EXP_FUNC(void,___cleanup) ___PVOID
{
  ___processor_state ___ps = ___PSTATE;
  ___virtual_machine_state ___vms = &___GSTATE->vmstate0;

  /*
   * Only do cleanup once after successful setup.
   */

  if (___GSTATE->setup_state != 1)
    return;

  ___GSTATE->setup_state = 2;

  ___cleanup_all_interrupt_handling ();

  if (vm_int_load_acq (&___vms->processor_count) == 0)
    {
      if (vm_registry_writer_acquire_from_open ())
        vm_registry_writer_close ();
      return;
    }

#ifndef ___SINGLE_THREADED_VMS

  /*
   * Shutdown processors of this VM except for processor 0.
   */

  ___current_vm_resize (___PSP ___FAL, 1);

#endif

  if (vm_registry_writer_acquire_from_open ())
    {
#ifndef ___SINGLE_VM
      while (___vms->prev != NULL && ___vms->prev != ___vms)
        {
          ___virtual_machine_state extra = ___vms->prev;
          ___vm_lifecycle *extra_life = ___CAST(___vm_lifecycle*, extra->lifecycle);
          vm_registry_remove (extra);
          if (extra_life != NULL)
            {
              extra_life->setup_stages &= ~___VM_SETUP_PUBLISHED;
              vm_word_store_rel (&extra_life->phase, ___VM_PHASE_CLOSING);
              (void)vm_members_close (extra);
            }
          cleanup_vmstate_stages (extra, 1);
        }
#endif

      if (___vms->lifecycle != NULL)
        {
          ___vm_lifecycle *root_life = ___CAST(___vm_lifecycle*, ___vms->lifecycle);
          root_life->setup_stages &= ~___VM_SETUP_PUBLISHED;
          vm_word_store_rel (&root_life->phase, ___VM_PHASE_CLOSING);
          (void)vm_members_close (___vms);
          ___cleanup_pstate (___ps);
          root_life->setup_stages &= ~___VM_SETUP_PROCESSOR;
        }
      else
        {
          ___cleanup_pstate (___ps);
        }

      cleanup_vmstate_stages (___vms, 0);
      vm_registry_writer_close ();
    }
  else
    {
      ___cleanup_pstate (___ps);
      cleanup_vmstate_stages (___vms, 0);
    }

  cleanup_os_and_mem ();

#ifndef ___SINGLE_THREADED_VMS
  {
    int i;
    for (i = 0; i < ___FOREIGN_PTR_LOCK_STRIPES; i++)
      ___MUTEX_DESTROY(___GSTATE->foreign_ptr_mut[i]);
  }
#endif
}


___EXP_FUNC(void,___cleanup_and_exit_process)
   ___P((int status),
        (status)
int status;)
{
  ___cleanup ();
  ___exit_process (status);
}


___EXP_FUNC(void,___setup_params_reset)
   ___P((___setup_params_struct *setup_params),
        (setup_params)
___setup_params_struct *setup_params;)
{
  int index;
  setup_params->version             = 0;
#if ___GENERATIONAL_GC
  setup_params->nursery_kib         = 8 * 1024;
#endif
  setup_params->argv                = setup_params->reset_argv;
  setup_params->min_heap            = 0;
  setup_params->max_heap            = 0;
  setup_params->live_percent        = 0;
#ifdef ___SINGLE_THREADED_VMS
  setup_params->parallelism_level   = 1;
#else
  setup_params->parallelism_level   = 0;
#endif
  setup_params->adjust_heap_hook    = 0;
  setup_params->display_error       = 0;
  setup_params->fatal_error         = 0;
  setup_params->standard_level      = 0;
  setup_params->debug_settings      = 0;
  for (index=0; index<=___IO_SETTINGS_LAST; index++)
    setup_params->io_settings[index] = 0;
  setup_params->gambitdir           = 0;
  setup_params->gambitdir_map       = 0;
  setup_params->module_search_order = 0;
  setup_params->module_whitelist    = 0;
  setup_params->repl_client_addr    = 0;
  setup_params->repl_server_addr    = 0;
  setup_params->linker              = 0;
  setup_params->reset_argv0[0]      = '\0'; /* empty string */
  setup_params->reset_argv[0]       = setup_params->reset_argv0;
  setup_params->reset_argv[1]       = 0;
}


___EXP_FUNC(___SIZE_T,___get_min_heap) ___PVOID
{
  return ___GSTATE->setup_params.min_heap;
}


___EXP_FUNC(void,___set_min_heap)
   ___P((___SIZE_T bytes),
        (bytes)
___SIZE_T bytes;)
{
  ___GSTATE->setup_params.min_heap = bytes;
#if ___GENERATIONAL_GC
  ___GSTATE->mem.min_heap_explicit = (bytes != 0);
#endif
}


___EXP_FUNC(___SIZE_T,___get_max_heap) ___PVOID
{
  return ___GSTATE->setup_params.max_heap;
}


___EXP_FUNC(void,___set_max_heap)
   ___P((___SIZE_T bytes),
        (bytes)
___SIZE_T bytes;)
{
  ___GSTATE->setup_params.max_heap = bytes;
}


___EXP_FUNC(int,___get_live_percent) ___PVOID
{
  return ___GSTATE->setup_params.live_percent;
}


___EXP_FUNC(void,___set_live_percent)
   ___P((int percent),
        (percent)
int percent;)
{
  ___GSTATE->setup_params.live_percent = percent;
#if ___GENERATIONAL_GC
  ___GSTATE->mem.live_percent_explicit = (percent > 0 && percent <= 100);
#endif
}


___EXP_FUNC(int,___get_parallelism_level) ___PVOID
{
  return ___GSTATE->setup_params.parallelism_level;
}


___EXP_FUNC(void,___set_parallelism_level)
   ___P((int level),
        (level)
int level;)
{
  ___GSTATE->setup_params.parallelism_level = level;
}


___EXP_FUNC(int,___get_standard_level) ___PVOID
{
  return ___GSTATE->setup_params.standard_level;
}


___EXP_FUNC(void,___set_standard_level)
   ___P((int level),
        (level)
int level;)
{
  ___GSTATE->setup_params.standard_level = level;
}


___EXP_FUNC(int,___get_debug_settings) ___PVOID
{
#if defined(__ATOMIC_RELAXED)
  return __atomic_load_n (&___GSTATE->setup_params.debug_settings,
                          __ATOMIC_RELAXED);
#else
  return ___GSTATE->setup_params.debug_settings;
#endif
}


___EXP_FUNC(int,___set_debug_settings)
   ___P((int mask,
         int new_settings),
        (mask,
         new_settings)
int mask;
int new_settings;)
{
#if defined(__ATOMIC_RELAXED)
  int old_settings =
    __atomic_load_n (&___GSTATE->setup_params.debug_settings,
                     __ATOMIC_RELAXED);
  for (;;)
    {
      int updated = (old_settings & ~mask) | (new_settings & mask);
      if (updated == old_settings)
        return old_settings;
      if (__atomic_compare_exchange_n
            (&___GSTATE->setup_params.debug_settings,
             &old_settings,
             updated,
             0,
             __ATOMIC_ACQ_REL,
             __ATOMIC_RELAXED))
        return old_settings;
    }
#elif defined(___USE_WIN32_sync)
  for (;;)
    {
      long old_settings = ___GSTATE->setup_params.debug_settings;
      long updated = (old_settings & ~mask) | (new_settings & mask);
      if (updated == old_settings)
        return ___CAST(int,old_settings);
      if (InterlockedCompareExchange
            (___CAST(volatile LONG*,&___GSTATE->setup_params.debug_settings),
             updated,
             old_settings) == old_settings)
        return ___CAST(int,old_settings);
    }
#else
  int old_settings = ___GSTATE->setup_params.debug_settings;

  ___GSTATE->setup_params.debug_settings =
    (old_settings & ~mask) | (new_settings & mask);

  return old_settings;
#endif
}


___EXP_FUNC(int,___get_io_settings)
   ___P((int index),
        (index)
int index;)
{
  return ___GSTATE->setup_params.io_settings[index];
}


___EXP_FUNC(void,___set_io_settings)
   ___P((int index,
         int settings),
        (index,
         settings)
int index;
int settings;)
{
  ___GSTATE->setup_params.io_settings[index] = settings;
}


___EXP_FUNC(___UCS_2STRING,___get_gambitdir) ___PVOID
{
#ifndef ___SINGLE_THREADED_VMS
  return ___CAST(___UCS_2STRING,
                 ___WORD_LOAD_ACQUIRE(
                   ___CAST(___VOLATILE ___WORD*,
                           &___GSTATE->setup_params.gambitdir)));
#else
  return ___GSTATE->setup_params.gambitdir;
#endif
}


___EXP_FUNC(void,___set_gambitdir)
   ___P((___UCS_2STRING gambitdir),
        (gambitdir)
___UCS_2STRING gambitdir;)
{
  ___addref_string (gambitdir);
#if 0
  /* can't release old setting because it is initially not an RC object */
  ___release_string (___GSTATE->setup_params.gambitdir);
#endif
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_STORE_RELEASE(
    ___CAST(___VOLATILE ___WORD*, &___GSTATE->setup_params.gambitdir),
    ___CAST(___WORD, gambitdir));
#else
  ___GSTATE->setup_params.gambitdir = gambitdir;
#endif
}


___EXP_FUNC(___UCS_2STRING*,___get_gambitdir_map) ___PVOID
{
#ifndef ___SINGLE_THREADED_VMS
  return ___CAST(___UCS_2STRING*,
                 ___WORD_LOAD_ACQUIRE(
                   ___CAST(___VOLATILE ___WORD*,
                           &___GSTATE->setup_params.gambitdir_map)));
#else
  return ___GSTATE->setup_params.gambitdir_map;
#endif
}


___EXP_FUNC(void,___set_gambitdir_map)
   ___P((___UCS_2STRING *gambitdir_map),
        (gambitdir_map)
___UCS_2STRING *gambitdir_map;)
{
  ___addref_string_list (gambitdir_map);
#if 0
  /* can't release old setting because it is initially not an RC object */
  ___release_string_list (___GSTATE->setup_params.gambitdir_map);
#endif
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_STORE_RELEASE(
    ___CAST(___VOLATILE ___WORD*, &___GSTATE->setup_params.gambitdir_map),
    ___CAST(___WORD, gambitdir_map));
#else
  ___GSTATE->setup_params.gambitdir_map = gambitdir_map;
#endif
}


___EXP_FUNC(___UCS_2STRING*,___get_module_search_order) ___PVOID
{
#ifndef ___SINGLE_THREADED_VMS
  return ___CAST(___UCS_2STRING*,
                 ___WORD_LOAD_ACQUIRE(
                   ___CAST(___VOLATILE ___WORD*,
                           &___GSTATE->setup_params.module_search_order)));
#else
  return ___GSTATE->setup_params.module_search_order;
#endif
}


___EXP_FUNC(void,___set_module_search_order)
   ___P((___UCS_2STRING *module_search_order),
        (module_search_order)
___UCS_2STRING *module_search_order;)
{
  ___addref_string_list (module_search_order);
#if 0
  /* can't release old setting because it is initially not an RC object */
  ___release_string_list (___GSTATE->setup_params.module_search_order);
#endif
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_STORE_RELEASE(
    ___CAST(___VOLATILE ___WORD*, &___GSTATE->setup_params.module_search_order),
    ___CAST(___WORD, module_search_order));
#else
  ___GSTATE->setup_params.module_search_order = module_search_order;
#endif
}


___EXP_FUNC(___UCS_2STRING*,___get_module_whitelist) ___PVOID
{
#ifndef ___SINGLE_THREADED_VMS
  return ___CAST(___UCS_2STRING*,
                 ___WORD_LOAD_ACQUIRE(
                   ___CAST(___VOLATILE ___WORD*,
                           &___GSTATE->setup_params.module_whitelist)));
#else
  return ___GSTATE->setup_params.module_whitelist;
#endif
}



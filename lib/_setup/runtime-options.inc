/*---------------------------------------------------------------------------*/

/*
 * Setup program and execute it.
 */


___HIDDEN void cleanup_os_and_mem_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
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
        {
#ifndef ___SINGLE_VM

#endif
          ___cleanup_mem_vmstate(___vms);
#ifndef ___SINGLE_VM

#endif
          ___cleanup_os_vmstate (___vms);
        }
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

___HIDDEN ___SCMOBJ setup_sync_op_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___virtual_machine_state vm=___VMSTATE_FROM_PSTATE(___ps);
  unsigned char *owned=&vm->lifecycle->sync_constructed[___PROCESSOR_ID(___ps,vm)];
  /* Exclusive setup after the old-set rendezvous and receiver join. Remote
   * senders may still signal the retained pair, so never initialize it again.
   * The old reverse-tree rendezvous excludes old payload writers here. */
  if(!(*owned & 1)) {
#ifdef ___USE_POSIX_THREAD_SYSTEM
    if(!___MUTEX_INIT(___ps->sync_mut))return ___FIX(___UNKNOWN_ERR);
#else
    ___MUTEX_INIT(___ps->sync_mut);
#endif
    *owned |= 1;
  }
  if(!(*owned & 2)) {
#ifdef ___USE_POSIX_THREAD_SYSTEM
    if(!___CONDVAR_INIT(___ps->sync_cv))return ___FIX(___UNKNOWN_ERR);
#else
    ___CONDVAR_INIT(___ps->sync_cv);
#endif
    *owned |= 2;
  }
  SYNC_INIT_MSG(___ps->sync_id0);
  SYNC_INIT_MSG(___ps->sync_id1);
  SYNC_INIT_MSG(___ps->sync_id2);
  ___WORD_STORE_RELEASE(&___ps->sync_waiters, 0);
  ___ps->sync_futex_seq = 0;
  ___ps->sync_futex_waiters = 0;

  return ___FIX(___NO_ERR);
}

/* Only an unpublished constructor or the closed, joined VM may destroy
 * retained synchronization resources. Never called by processor cleanup. */
static ___BOOL cleanup_sync_op_vmstate(___virtual_machine_state vm)
{
  int i;___vm_lifecycle *life=vm->lifecycle;
  if (!life || !life->sync_constructed) return 1;
  for(i=0;i<life->slot_capacity;i++) {
    ___processor_state ps=___PSTATE_FROM_PROCESSOR_ID(i,vm);
    unsigned char *owned=&life->sync_constructed[i];
    if(*owned & 2) {
#ifdef ___USE_POSIX_THREAD_SYSTEM
      if(!___CONDVAR_DESTROY(ps->sync_cv))return 0;
#else
      ___CONDVAR_DESTROY(ps->sync_cv);
#endif
      *owned &= ~2;
    }
    if(*owned & 1) {
#ifdef ___USE_POSIX_THREAD_SYSTEM
      if(!___MUTEX_DESTROY(ps->sync_mut))return 0;
#else
      ___MUTEX_DESTROY(ps->sync_mut);
#endif
      *owned &= ~1;
    }
  }
  return 1;
}

#endif


___EXP_FUNC(___BOOL,___cleanup_pstate)
 ___P((___processor_state ps),(ps)
 ___processor_state ps;)
{return ___lifecycle_cleanup_pstate(ps);}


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

  /* Bind stable VM execution storage before any setup helper can use roots.
   * Existing setup/cleanup and synchronous carrier lifetime are unchanged. */
  if (___ps->mem.rc_domain_ != 0)
    return ___FIX(___UNKNOWN_ERR); /* Never overwrite an attached RC source. */

  ___ps->context = ___EXECUTION_CONTEXT_FROM_PROCESSOR_ID(___PROCESSOR_ID(___ps, ___vms), ___vms);
  memset(&___ps->context->binding_view,0,sizeof(___ps->context->binding_view));

  /*
   * Processors need to know in which VM they are.
   */

#ifndef ___SINGLE_THREADED_VMS
  ___ps->vmstate = ___vms;
#endif

  /*
   * Setup interrupt system of this processor.
   */

  if (!(___vms == &___GSTATE->vmstate0 && ___PROCESSOR_ID(___ps, ___vms) == 0))
    setup_interrupts_pstate (___ps);  /* processor 0 of vm 0 has early init */

#ifndef ___SINGLE_THREADED_VMS
  /* The constructor owns failure unwind. Its caller must not guess which
   * native stage completed or clean an uninitialized interrupt record. */
  err=setup_sync_op_pstate(___ps);
  if(err!=___FIX(___NO_ERR)) {
    cleanup_interrupts_pstate(___ps);return err;
  }
#endif

  /*
   * Setup processor's OS specific structures and memory management.
   */

  if ((err = setup_os_and_mem_pstate (___ps)) != ___FIX(___NO_ERR)) {
    cleanup_interrupts_pstate(___ps);return err;
  }

  ___ACTLOG_PS(run,green);

  /*
   * Setup Scheme processor object of this processor.
   */

  setup_processor_scmobj_pstate (___ps);

  /*
   * Setup registers.
   */

  for (i=0; i<sizeof(___ps->context->r)/sizeof(*___ps->context->r); i++)
    ___ps->context->r[i] = ___VOID;

  for (i=0; i<sizeof(___ps->context->saved)/sizeof(*___ps->context->saved); i++)
    ___ps->context->saved[i] = ___VOID;

  for (i=0; i<sizeof(___ps->context->type_cache)/sizeof(*___ps->context->type_cache); i++)
    ___ps->context->type_cache[i] = ___VOID;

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
  ___ps->primlock_depth          = 0;
  ___ps->ffi_park_depth          = 0;
  ___ps->group_demand_active     = 0;
  ___ps->stack_fast_floor_b      = 0;
  ___ps->stack_fast_limit_b      = 0;
  ___ps->heap_fast_lo_b          = 0;
  ___ps->heap_fast_bytes         = 0;

  /*
   * Setup exception handling.
   */

#ifdef ___USE_SETJMP

  ___ps->catcher = 0;

#endif

  return ___FIX(___NO_ERR);
}


static ___SCMOBJ setup_vmstate_owned
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___SCMOBJ err;
  ___vm_lifecycle *life;
#ifndef ___SINGLE_THREADED_VMS
  if (!___vms->aligned_pstate &&
      !vm_alloc_processor_storage(___vms, vm_compute_processor_capacity()))
    return ___FIX(___HEAP_OVERFLOW_ERR);
  if (___PSTATE_FROM_PROCESSOR_ID(0,___vms)->mem.rc_domain_ != 0)
    return ___FIX(___UNKNOWN_ERR);
#endif
  life=vm_lifecycle_create(___vms);
  if (!life) return ___FIX(___HEAP_OVERFLOW_ERR);
  /* Exclusive setup, before any processor/thread can borrow these records. */

  /*
   * Virtual machine starts off with a single processor.
   */

  {
    int hw_cpus = ___cpu_count (-1);
    if (hw_cpus < 2) hw_cpus = 2;
    ___vms->mem.host_cpu_count_ = hw_cpus;
  }
  ___vms->processor_count = 1;
  ___vms->mem.target_processor_count_ = 1;
  ___WORD_STORE_RELEASE(
    &___vms->mem.yield_os_hint_threshold_,
    ___CAST(___WORD, ___conc_pack_dual_thr(256u, 256u)));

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
    return err;

  /*
   * Setup virtual machine's OS specific structures and memory management.
   */

  life->setup_stages|=___VM_SETUP_ACTLOG;
  if ((err=setup_os_and_mem_vmstate(___vms)) != ___FIX(___NO_ERR))
    { ___cleanup_actlog_vmstate(___vms); life->setup_stages=0; return err; }

  {
    int hw_cpus = ___cpu_count (-1);
    if (hw_cpus < 2) hw_cpus = 2;
    ___vms->mem.host_cpu_count_ = hw_cpus;
  }

  /*
   * Setup the main processor before publishing an executable VM. A failed
   * processor setup cannot leave the VM root-storage block or list attached.
   */
  life->setup_stages|=___VM_SETUP_MEMORY;
  err=___setup_pstate(___PSTATE_FROM_PROCESSOR_ID(0,___vms),___vms);
  if (err==___FIX(___NO_ERR)) life->setup_stages|=___VM_SETUP_PROCESSOR;
  return err;
}


#include "_setup/vm-lifecycle.inc"


___EXP_FUNC(void,___cleanup_and_exit_process)
   ___P((int status),
        (status)
int status;)
{
#ifdef __APPLE__
  ___retain_dyn_modules_until_process_exit ();
#endif
  cleanup_runtime(1);
  ___exit_process (status);
}



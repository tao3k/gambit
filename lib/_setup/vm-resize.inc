

#ifndef ___SINGLE_THREADED_VMS
/* Coordinator fields are private to the stopped old set. Gate phase and child
 * handoff are protected by a native mutex; no Scheme callback runs under it. */
static ___vm_lifecycle *resize_state(___virtual_machine_state vm)
{return vm->lifecycle;}

static void resize_phase(___vm_lifecycle *r, enum ___resize_phase phase)
{
  ___MUTEX_LOCK(r->gate);
  r->resize_phase=phase;
  ___CONDVAR_BROADCAST(r->changed);
  ___MUTEX_UNLOCK(r->gate);
}

static void release_startup_root(___resize_slot *slot)
{
  if (slot->root != 0)
    {
      ___return_rc_root(slot->root);
      ___release_rc(slot->root);
      slot->root=0; slot->cell=0;
    }
}

static ___SCMOBJ rollback_resize(___processor_state ps,___vm_lifecycle *r)
{
  int i;___virtual_machine_state vm=___VMSTATE_FROM_PSTATE(ps);
  ___MUTEX_LOCK(r->gate);r->resize_phase=___RESIZE_ABORT;
  for(i=r->first;i<r->target;i++)r->launches[i].entry=___LAUNCH_ABORT;
  ___CONDVAR_BROADCAST(r->changed);___MUTEX_UNLOCK(r->gate);
  /* No descriptor received RUN. Native creation/join may be uncertain, but
   * their only remaining writable storage is the descriptor, not PSTATE. */
  for(i=r->first;i<r->target;i++) {
    ___resize_launch *launch=&r->launches[i];
    if(r->slots[i].phase==___RESIZE_CREATED) {
      if(___thread_join(&launch->thread)==___FIX(___NO_ERR)) {
        launch->joined=1;launch->native_live=0;
      }else ___WORD_STORE_RELEASE(&launch->uncertain,1);
    }
    release_startup_root(&r->slots[i]);
    if(r->slots[i].phase>=___RESIZE_INITIALIZED &&
       !___lifecycle_cleanup_pstate(___PSTATE_FROM_PROCESSOR_ID(i,vm))) {
      resize_phase(r,___RESIZE_RETAINED);return ___FIX(___UNKNOWN_ERR);
    }
  }
  ___refund_resize(ps,r);resize_phase(r,___RESIZE_IDLE);return r->result;
}

#endif

/* Root-owned decisions travel in each participant's existing sync message.
 * A later phase may change the coordinator ledger, never an earlier local
 * decision. Equal NOOPs retain processor0's payload in barrier_sync_op. */
#ifndef ___SINGLE_THREADED_VMS
static ___SCMOBJ resize_decision(___processor_state ___ps,___SCMOBJ decision,int cut)
{
  ___sync_op_struct message = {0,{0,0}};
  message.op=OP_NOOP;message.arg[0]=decision;message.arg[1]=cut;
  barrier_sync_op(___PSP &message);
  return message.arg[0];
}
static ___SCMOBJ resize_capacity_vote(___virtual_machine_state vm,int additional)
{
  int resume=___resume_msections(vm);
  if(additional<0 || resume==INT_MAX || additional>(INT_MAX-resume)/2)
    return ___FIX(___HEAP_OVERFLOW_ERR);
  return ___FIX(vm->mem.the_msections_->nb_sections-vm->mem.nb_msections_assigned_
               <2*additional+resume);
}
enum resize_cut { RESIZE_BEGIN, RESIZE_CAPACITY_NEEDED, RESIZE_CAPACITY_RESULT,
  RESIZE_PREPARED, RESIZE_RETIREABLE, RESIZE_READERS_CLOSED,
  RESIZE_ROOTS_CLOSED, RESIZE_JOIN_CUSTODY };
#endif

___SCMOBJ ___vm_resize_pstate(___processor_state ___ps,
                             const ___SCMOBJ *thunk_root,
                             ___WORD target_processor_count,
                             int managed_startup)
{
  ___SCMOBJ err=___FIX(___NO_ERR);
#ifndef ___SINGLE_THREADED_VMS
  ___virtual_machine_state vm=___VMSTATE_FROM_PSTATE(___ps);
  int id=___PROCESSOR_ID(___ps,vm),initial=vm->processor_count,i;
  ___vm_lifecycle *r=vm->lifecycle;
  ___sync_op_struct sop = {0,{0,0}};
  if(id==0 && r) {
    r->result=___FIX(___NO_ERR);r->refusal=0;
    if(r->resize_phase==___RESIZE_RETAINED ||
       (target_processor_count!=initial && r->membership_epoch==___MAX_FIX))
      r->result=___FIX(___UNKNOWN_ERR);
    else {
      r->first=initial;r->target=target_processor_count;
      vm->mem.target_processor_count_=target_processor_count;
      if(target_processor_count>initial)resize_phase(r,___RESIZE_PREPARING);
    }
  }
  err=resize_decision(___ps,id==0?(r?r->result:___FIX(___HEAP_OVERFLOW_ERR)):___FIX(___NO_ERR),RESIZE_BEGIN);
  if(err!=___FIX(___NO_ERR))return err;
  if(target_processor_count>initial) {
    /* Capacity need is a decision too: GC may change the global counters
     * before a slower participant otherwise evaluates this branch. */
    err=resize_decision(___ps,id==0?resize_capacity_vote(vm,target_processor_count-initial):
      ___FIX(0),RESIZE_CAPACITY_NEEDED);
    if(err!=___FIX(0) && err!=___FIX(1)) {
      if(id==0){vm->mem.target_processor_count_=initial;resize_phase(r,___RESIZE_IDLE);}
      return err;
    }
    if(err==___FIX(1)) {
      ___BOOL overflow=___garbage_collect_pstate(___ps,0);
      err=resize_decision(___ps,overflow?___FIX(___HEAP_OVERFLOW_ERR):___FIX(___NO_ERR),
                          RESIZE_CAPACITY_RESULT);
      if(err!=___FIX(___NO_ERR)) {
        if(id==0){vm->mem.target_processor_count_=initial;resize_phase(r,___RESIZE_IDLE);}
        return err;
      }
    }
    if(id==0) {
      r->result=___FIX(___NO_ERR);
      if(r->generation==___MAX_FIX)r->result=___FIX(___UNKNOWN_ERR);
      for(i=initial;i<target_processor_count;i++)
        if(r->launches[i].uncertain || r->cleanup[i].uncertain)
          r->result=___FIX(___UNKNOWN_ERR);
      if(r->result==___FIX(___NO_ERR)) {
        ++r->generation;r->result=___reserve_resize(___ps,r);
        if(r->result==___FIX(___NO_ERR)) {
          for(i=initial;i<target_processor_count;i++) {
            ___resize_slot *slot=&r->slots[i];
            ___processor_state ps=___PSTATE_FROM_PROCESSOR_ID(i,vm);
            slot->root=___alloc_rc(___PSP 0);
            if(!slot->root){r->result=___FIX(___HEAP_OVERFLOW_ERR);break;}
            ___set_data_rc(slot->root,*thunk_root);
            slot->cell=___borrow_rc_root(___ps,slot->root);
            if(!slot->cell) {
              ___release_rc(slot->root);slot->root=0;
              r->result=___FIX(___UNKNOWN_ERR);break;
            }
            ___WORD_STORE_RELEASE(&r->entries[i],0);
            r->result=___setup_pstate(ps,vm);
            if(r->result!=___FIX(___NO_ERR))break;
            slot->phase=___RESIZE_INITIALIZED;
          }
          if(r->result==___FIX(___NO_ERR))for(i=initial;i<target_processor_count;i++) {
            ___resize_launch *launch=&r->launches[i];
            memset(launch,0,sizeof(*launch));
            launch->vm=vm;launch->id=i;launch->generation=r->generation;
            launch->managed_startup=managed_startup;
            launch->startup_phase=___STARTUP_PENDING;
            launch->entry=___LAUNCH_PARKED;launch->native_live=1;
            launch->thread.start_fn=start_processor_execution;
            launch->thread.data_ptr=launch;launch->thread.data_scmobj=___FAL;
            r->result=___thread_create(&launch->thread);
            if(r->result!=___FIX(___NO_ERR)) {
              if(r->result==___FIX(___UNKNOWN_ERR))launch->uncertain=1;
              else launch->native_live=0;
              break;
            }
            r->slots[i].phase=___RESIZE_CREATED;
          }
          if(r->result==___FIX(___NO_ERR) && !___lifecycle_members_close(vm))
            r->result=___FIX(___UNKNOWN_ERR);
          if(r->result!=___FIX(___NO_ERR))rollback_resize(___ps,r);
        }
      }
      if(r->result!=___FIX(___NO_ERR)) {
        vm->mem.target_processor_count_=initial;
        if(r->resize_phase!=___RESIZE_RETAINED)resize_phase(r,___RESIZE_IDLE);
      }
    }
    err=resize_decision(___ps,id==0?r->result:___FIX(___NO_ERR),RESIZE_PREPARED);
    if(err!=___FIX(___NO_ERR))return err;
    sop.op=id==0?OP_SET_PROCESSOR_COUNT:OP_NOOP;sop.arg[0]=target_processor_count;sop.arg[1]=0;
    barrier_sync_op(___PSP &sop);
    return ___FIX(___NO_ERR);
  }
  if(target_processor_count<initial) {
    if(id==0) {
      enum ___handoff_status disposition=___HANDOFF_READY;
      for(i=target_processor_count;i<initial;i++) {
        ___resize_launch *launch=&r->launches[i];
        enum ___handoff_status current=(___WORD_LOAD_ACQUIRE(&r->requests[i]) ||
          (launch->managed_startup && launch->startup_phase==___STARTUP_PENDING))
          ?___HANDOFF_BUSY:___lifecycle_can_handoff(___PSTATE_FROM_PROCESSOR_ID(i,vm));
        if(current>disposition)disposition=current;
      }
      if(disposition!=___HANDOFF_READY) {
        r->refusal=disposition==___HANDOFF_GC;
        r->result=___FIX(___UNKNOWN_ERR);
      }
    }
    err=resize_decision(___ps,id==0?r->result:___FIX(___NO_ERR),RESIZE_RETIREABLE);
    if(err!=___FIX(___NO_ERR)) {
      if(id==0)vm->mem.target_processor_count_=initial;
      return err;
    }
    if(id==0 && !___lifecycle_members_close(vm))r->result=___FIX(___UNKNOWN_ERR);
    err=resize_decision(___ps,id==0?r->result:___FIX(___NO_ERR),RESIZE_READERS_CLOSED);
    if(err!=___FIX(___NO_ERR)) {
      if(id==0)vm->mem.target_processor_count_=initial;
      return err;
    }
    if(id==0) {
      for(i=target_processor_count;i<initial;i++)
        if(r->cleanup[i].uncertain || !___rc_prepare_cleanup(___PSTATE_FROM_PROCESSOR_ID(i,vm))) {
          while(i>target_processor_count)___rc_cancel_cleanup(___PSTATE_FROM_PROCESSOR_ID(--i,vm));
          r->result=___FIX(___UNKNOWN_ERR);break;
        }
      if(r->result!=___FIX(___NO_ERR)) {
        vm->mem.target_processor_count_=initial;___lifecycle_members_open(vm);
      }
    }
    err=resize_decision(___ps,id==0?r->result:___FIX(___NO_ERR),RESIZE_ROOTS_CLOSED);
    if(err!=___FIX(___NO_ERR))return err;
    if(id==0) {
      for(i=target_processor_count;i<initial;i++) {
        ___WORD old=___WORD_LOAD_ACQUIRE(&r->entries[i]);
        while(___lifecycle_cas(&r->entries[i],old,old|1)!=old)
          old=___WORD_LOAD_ACQUIRE(&r->entries[i]);
        ___lifecycle_handoff(___PSTATE_FROM_PROCESSOR_ID(i,vm),___PSTATE_FROM_PROCESSOR_ID(0,vm));
      }
    }
    sop.op=id==0?OP_SET_PROCESSOR_COUNT:OP_NOOP;sop.arg[0]=target_processor_count;sop.arg[1]=0;
    barrier_sync_op(___PSP &sop);
    if(id>=target_processor_count) {
      if(!___lifecycle_cleanup_pstate(___ps)) {
        r->cleanup[id].uncertain=1;resize_phase(r,___RESIZE_RETAINED);
      }
      ___WORD_STORE_RELEASE(&r->launches[id].data_closed,1);
      ___thread_exit();
    }
    if(id==0) {
      for(i=initial-1;i>=target_processor_count;i--) {
        if(___thread_join(&r->launches[i].thread)!=___FIX(___NO_ERR)) {
          ___WORD_STORE_RELEASE(&r->launches[i].uncertain,1);err=___FIX(___UNKNOWN_ERR);
          if(!___WORD_LOAD_ACQUIRE(&r->launches[i].data_closed))resize_phase(r,___RESIZE_RETAINED);
        }else {r->launches[i].joined=1;r->launches[i].native_live=0;}
        if(r->cleanup[i].uncertain){err=___FIX(___UNKNOWN_ERR);resize_phase(r,___RESIZE_RETAINED);}
      }
      if(err==___FIX(___NO_ERR))for(i=target_processor_count;i<initial;i++)release_startup_root(&r->slots[i]);
      r->result=err;
    }
    /* The surviving requester may be nonzero. Join custody is delivered to
     * every remaining member, never inferred from processor0's local return. */
    err=resize_decision(___ps,id==0?r->result:___FIX(___NO_ERR),RESIZE_JOIN_CUSTODY);
  }
#endif
  return err;
}


void execute_sync_op
   ___P((___PSD
         ___sync_op_struct *sop_ptr),
        (___PSV
         sop_ptr)
___PSDKR
___sync_op_struct *sop_ptr;)
{
  ___PSGET

  switch (sop_ptr->op)
    {
    case OP_VM_RESIZE:
      {
        ___WORD target=sop_ptr->arg[1];
        int managed=target<0;
        sop_ptr->arg[0]=___vm_resize_pstate(
          ___ps,___CAST(const ___SCMOBJ*,sop_ptr->arg[0]),
          managed ? -target : target,managed);
#ifndef ___SINGLE_THREADED_VMS
        {
          ___vm_lifecycle *r=___VMSTATE_FROM_PSTATE(___ps)->lifecycle;
          /* This participant is still in the collective. No successor
           * resize can publish before it records the membership ticket. */
          sop_ptr->arg[1]=sop_ptr->arg[0]==___FIX(___NO_ERR)
            ? r->membership_epoch : (r && r->refusal ? -1 : 0);
        }
#else
        sop_ptr->arg[1]=0;
#endif
      }
      break;

    case OP_GARBAGE_COLLECT:
      sop_ptr->arg[0] = ___garbage_collect_pstate (___ps, sop_ptr->arg[0]);
      break;

#ifdef USE_FDSET_RESIZING
    case OP_FDSET_RESIZE:
      ___fdset_resize_pstate (___ps, sop_ptr->arg[0]);
      break;
#endif

    case OP_ACTLOG_START:
      ___actlog_start_pstate (___ps);
      break;

    case OP_ACTLOG_STOP:
      ___actlog_stop_pstate (___ps);
      break;
    }
}


void execute_sync_op_loop
   ___P((___PSD
         ___sync_op_struct *sop_ptr,
         ___BOOL first_iter),
        (___PSV
         sop_ptr,
         first_iter)
___PSDKR
___sync_op_struct *sop_ptr;
___BOOL first_iter;)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int id = ___PROCESSOR_ID(___ps,___vms); /* id of this processor */
  ___SCMOBJ ___err = ___FIX(___NO_ERR);

  for (;;)
    {
      ___sync_op_struct sop = *sop_ptr;
      int winner_id = barrier_sync_op_ex (___PSP &sop, first_iter != 0);

      if (first_iter)
        {
          /*
           * Reset ___INTR_SYNC_OP interrupt flag synchronously so that
           * no interrupt is ignored (this would cause the barrier
           * synchronization to get out of sync).
           */

          ___WORD_STORE_RELEASE(&___ps->intr_flag[___INTR_SYNC_OP], ___FIX(0));
        }

      if (sop.op == OP_NOOP)
        {
          /*
           * Stop looping when all operations performed, but
           * must loop at least twice to reset ___INTR_SYNC_OP flag.
           */

          if (!first_iter)
            break;
        }
      else
        {
          if (sop.op == OP_PROCESSOR_0_THROW_ERROR)
            {
              if (___err == ___FIX(___NO_ERR))
                ___err = sop.arg[0];
            }
          else
            execute_sync_op (___PSP &sop);

          if (sop.op == sop_ptr->op &&
              (winner_id == id || COMBINING_OP(sop.op)))
            {
              *sop_ptr = sop; /* return result */
              sop_ptr->op = OP_NOOP; /* mark operation as executed */
            }
        }

      first_iter = 0;
    }

#ifndef ___SINGLE_THREADED_VMS
  sync_op_leave(___vms);
#endif
  ___lifecycle_drain(___ps);
  if (id == 0 && ___err != ___FIX(___NO_ERR))
    ___throw_error (___PSP ___err);
}


void service_sync_op
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___sync_op_struct sop = {0,{0,0}};

#ifndef ___SINGLE_THREADED_VMS
  {
    ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
    ___vm_lifecycle *life = ___vms->lifecycle;
    int id = ___PROCESSOR_ID(___ps, ___vms);
    if (life && id >= 0 && id < life->slot_capacity)
      {
        SYNC_PART_LOCK(life);
        while (life->sync_op_state != SYNC_OP_RUNNING || !life->sync_active[id])
          SYNC_PART_WAIT(life);
        SYNC_PART_UNLOCK(life);
      }
  }
#endif

  sop.op = OP_NOOP;
  ___ACTLOG_BEGIN(service_sync_op,_);
  execute_sync_op_loop (___PSP &sop, 1);
  ___ACTLOG_END();
}


___EXP_FUNC(void,___enter_blocking_ffi)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___virtual_machine_state ___vms;
  ___vm_lifecycle *life;
  int id;
  if (!___ps || ___ps != ___PSTATE) return;
  /* Never park while holding a raw Scheme primlock spinlock. */
  if (___ps->primlock_depth > 0) return;
  if (___ps->ffi_park_depth > 0)
    {
      ___ps->ffi_park_depth++;
      return;
    }
  ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  life = ___vms->lifecycle;
  id = ___PROCESSOR_ID(___ps, ___vms);
  if (!life || id < 0 || id >= ___vms->processor_count) return;

  /* Lock-free idle-path fast path: parks without acquiring global SYNC_PART_LOCK
   * whenever no sync_op or resize park-block is active (sync_ffi_gate_u32 bit 0 == 0). */
  if (sync_ffi_gate_try_enter(life))
    {
      SYNC_PARKED_STORE(life, id, 1);
      SYNC_PARKED_COUNT_INC(life);
      ___ps->ffi_park_depth = 1;
      sync_ffi_gate_leave(life);
      return;
    }

  for (;;)
    {
      SYNC_PART_LOCK(life);
      if (life->sync_op_state == SYNC_OP_RUNNING && life->sync_active[id])
        {
          /* An active sync_op already snapshotted this processor: service it first. */
          SYNC_PART_UNLOCK(life);
          service_sync_op(___PSPNC);
          continue;
        }
      if (life->sync_op_state != SYNC_OP_IDLE || life->sync_block_new_parks > 0)
        {
          SYNC_PART_WAIT(life);
          SYNC_PART_UNLOCK(life);
          continue;
        }
      SYNC_PARKED_STORE(life, id, 1);
      SYNC_PARKED_COUNT_INC(life);
      ___ps->ffi_park_depth = 1;
      SYNC_PART_UNLOCK(life);
      return;
    }
#else
  if (___ps) ___ps->ffi_park_depth++;
#endif
}


void ___leave_blocking_ffi_nodrain(___processor_state ___ps)
{
#ifndef ___SINGLE_THREADED_VMS
  ___virtual_machine_state ___vms;
  ___vm_lifecycle *life;
  int id;
  uint32_t wake_prev = 0u;
  if (!___ps || ___ps != ___PSTATE) return;
  if (___ps->ffi_park_depth <= 0) return;
  if (___ps->ffi_park_depth > 1)
    {
      ___ps->ffi_park_depth--;
      return;
    }
  ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  life = ___vms->lifecycle;
  id = ___PROCESSOR_ID(___ps, ___vms);
  if (!life || id < 0 || id >= life->slot_capacity)
    {
      ___ps->ffi_park_depth = 0;
      return;
    }

  /* Lock-free idle-path fast path: unparks and adopts active Concurrent SATB
   * phase without acquiring global SYNC_PART_LOCK when sync_ffi_gate_u32 bit 0 == 0. */
  if (sync_ffi_gate_try_enter(life))
    {
      if (SYNC_PARKED_LOAD(life, id))
        {
          SYNC_PARKED_STORE(life, id, 0);
          SYNC_PARKED_COUNT_DEC(life);
        }
      ___ps->ffi_park_depth = 0;
      ___ps->mem.satb_active_ =
        (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_MARKING) ? 1 : 0;
      sync_ffi_gate_leave(life);
      return;
    }

  {
    unsigned int spins = 0;
    while (__atomic_load_n(&life->sync_op_state_u32, __ATOMIC_ACQUIRE) != SYNC_OP_IDLE &&
           spins < 1024u)
      {
        ___CPU_RELAX();
        spins++;
      }
  }
  /* Post-spin lock-free retry: if the brief sync operation completed while
   * spinning, re-enter the idle FFI gate directly without SYNC_PART_LOCK. */
  if (sync_ffi_gate_try_enter(life))
    {
      if (SYNC_PARKED_LOAD(life, id))
        {
          SYNC_PARKED_STORE(life, id, 0);
          SYNC_PARKED_COUNT_DEC(life);
        }
      ___ps->ffi_park_depth = 0;
      ___ps->mem.satb_active_ =
        (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_MARKING) ? 1 : 0;
      sync_ffi_gate_leave(life);
      return;
    }
  SYNC_PART_LOCK(life);
  while (life->sync_op_state != SYNC_OP_IDLE)
    SYNC_PART_WAIT(life);
  if (SYNC_PARKED_LOAD(life, id))
    {
      SYNC_PARKED_STORE(life, id, 0);
      SYNC_PARKED_COUNT_DEC(life);
    }
  ___ps->ffi_park_depth = 0;
  /* Adopt active Concurrent SATB Major GC phase before returning to Scheme. */
  ___ps->mem.satb_active_ =
    (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_MARKING) ? 1 : 0;
  if (life->sync_block_new_parks > 0)
    wake_prev = SYNC_PART_BUMP(life);
  SYNC_PART_UNLOCK(life);
  SYNC_PART_WAKE(life, wake_prev);
#else
  if (___ps && ___ps->ffi_park_depth > 0) ___ps->ffi_park_depth--;
#endif
}


___EXP_FUNC(void,___leave_blocking_ffi)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifndef ___SINGLE_THREADED_VMS
  int was_parked = (___ps && ___ps == ___PSTATE && ___ps->ffi_park_depth > 0);
  ___leave_blocking_ffi_nodrain(___ps);
  if (was_parked && ___ps->ffi_park_depth == 0 &&
      ___VMSTATE_FROM_PSTATE(___ps)->lifecycle != NULL)
    ___lifecycle_drain(___ps);
#else
  ___leave_blocking_ffi_nodrain(___ps);
#endif
}


#ifndef ___SINGLE_THREADED_VMS
#define ___GC_PRIMLOCK_WAIT_BUCKETS 64u
typedef struct ___gc_primlock_bucket_struct
{
  uint32_t sleepers;
  char pad[124];
} ___gc_primlock_bucket;

static ___gc_primlock_bucket gc_primlock_sleepers[___GC_PRIMLOCK_WAIT_BUCKETS];

static inline unsigned int gc_primlock_bucket_idx(const volatile ___WORD *current)
{
  uintptr_t p = ___CAST(uintptr_t, current);
  return (unsigned int)(((p >> 3) ^ (p >> 9) ^ (p >> 15)) &
                        (___GC_PRIMLOCK_WAIT_BUCKETS - 1u));
}

static inline void gc_futex_wait_word(volatile ___WORD *addr, ___WORD expected)
{
#if defined(___GC_HAVE_DARWIN_FUTEX)
  (void)os_sync_wait_on_address(
    ___CAST(void*, ___CAST(uintptr_t, addr)),
    ___CAST(uint64_t, ___CAST(___UWORD, expected)),
    sizeof(___WORD),
    OS_SYNC_WAIT_ON_ADDRESS_NONE);
#elif defined(___GC_HAVE_LINUX_FUTEX)
#if defined(__BYTE_ORDER__) && (__BYTE_ORDER__ == __ORDER_BIG_ENDIAN__) && (___WS == 8)
  uint32_t *low32 = ___CAST(uint32_t*, ___CAST(uintptr_t, addr)) + 1;
#else
  uint32_t *low32 = ___CAST(uint32_t*, ___CAST(uintptr_t, addr));
#endif
  uint32_t exp32 = ___CAST(uint32_t, ___CAST(___UWORD, expected));
  (void)syscall(SYS_futex, ___CAST(void*, low32),
                FUTEX_WAIT_PRIVATE, exp32, 0, 0, 0);
#else
  (void)addr;
  (void)expected;
  ___THREAD_YIELD();
#endif
}

static inline void gc_futex_wake_all_word(volatile ___WORD *addr)
{
#if defined(___GC_HAVE_DARWIN_FUTEX)
  (void)os_sync_wake_by_address_all(
    ___CAST(void*, ___CAST(uintptr_t, addr)),
    sizeof(___WORD),
    OS_SYNC_WAKE_BY_ADDRESS_NONE);
#elif defined(___GC_HAVE_LINUX_FUTEX)
#if defined(__BYTE_ORDER__) && (__BYTE_ORDER__ == __ORDER_BIG_ENDIAN__) && (___WS == 8)
  uint32_t *low32 = ___CAST(uint32_t*, ___CAST(uintptr_t, addr)) + 1;
#else
  uint32_t *low32 = ___CAST(uint32_t*, ___CAST(uintptr_t, addr));
#endif
  (void)syscall(SYS_futex, ___CAST(void*, low32),
                FUTEX_WAKE_PRIVATE, INT_MAX, 0, 0, 0);
#else
  (void)addr;
#endif
}
#endif


___EXP_FUNC(void,___gc_primlock_wait_slow)
   ___P((volatile ___WORD *current,
         ___WORD ticket),
        (current,
         ticket)
volatile ___WORD *current;
___WORD ticket;)
{
#if !defined(___SINGLE_THREADED_VMS) && \
    defined(__ATOMIC_SEQ_CST) && defined(__ATOMIC_RELAXED)
  unsigned int bidx = gc_primlock_bucket_idx(current);
  volatile uint32_t *sleepers = &gc_primlock_sleepers[bidx].sleepers;
  ___WORD cur;
  __atomic_add_fetch(sleepers, 1u, __ATOMIC_SEQ_CST);
  while ((cur = __atomic_load_n(current, __ATOMIC_SEQ_CST)) != ticket)
    {
      gc_futex_wait_word(current, cur);
    }
  __atomic_sub_fetch(sleepers, 1u, __ATOMIC_RELAXED);
#else
  (void)current;
  (void)ticket;
  ___THREAD_YIELD();
#endif
}


___EXP_FUNC(void,___gc_primlock_wake_all)
   ___P((volatile ___WORD *current),
        (current)
volatile ___WORD *current;)
{
#if !defined(___SINGLE_THREADED_VMS) && \
    defined(__ATOMIC_SEQ_CST)
  unsigned int bidx = gc_primlock_bucket_idx(current);
  if (__atomic_load_n(&gc_primlock_sleepers[bidx].sleepers, __ATOMIC_SEQ_CST) > 0u)
    gc_futex_wake_all_word(current);
#else
  (void)current;
#endif
}


___EXP_FUNC(void,___gc_yield_os_hint) ___PVOID
{
#ifndef ___SINGLE_THREADED_VMS
  ___THREAD_YIELD();
#else
  ___CPU_RELAX();
#endif
}


void ___enter_blocking_ffi_depth
   ___P((___processor_state ___ps,
         int depth),
        (___ps,
         depth)
___processor_state ___ps;
int depth;)
{
  if (!___ps || depth <= 0) return;
  ___enter_blocking_ffi(___ps);
  if (___ps->ffi_park_depth > 0)
    ___ps->ffi_park_depth = depth;
}


int ___leave_blocking_ffi_all
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  int saved;
  if (!___ps || ___ps->ffi_park_depth <= 0) return 0;
  saved = ___ps->ffi_park_depth;
  ___ps->ffi_park_depth = 1;
  ___leave_blocking_ffi(___ps);
  return saved;
}


void on_all_processors
   ___P((___PSD
         ___sync_op_struct *sop_ptr),
        (___PSV
         sop_ptr)
___PSDKR
___sync_op_struct *sop_ptr;)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___vm_lifecycle *life=___vms->lifecycle;
  int requester=___PROCESSOR_ID(___ps,___vms);
  ___SCMOBJ ___err = ___FIX(___NO_ERR);
  int saved_park = 0;
  ___WORD pending;

  /* Defensively unpark if a parked blocking-FFI thread invokes a sync op. */
  if (___ps->ffi_park_depth > 0)
    saved_park = ___leave_blocking_ffi_all(___ps);

  pending=___WORD_LOAD_ACQUIRE(&life->requests[requester]);
  while(___lifecycle_cas(&life->requests[requester],pending,pending+1)!=pending)
    pending=___WORD_LOAD_ACQUIRE(&life->requests[requester]);

  ___ACTLOG_BEGIN(on_all,_);

#ifndef ___SINGLE_THREADED_VMS
  {
    int requires_full = (sop_ptr->op == OP_VM_RESIZE ||
                         sop_ptr->op == OP_PROCESSOR_0_THROW_ERROR ||
                         sop_ptr->op == OP_FDSET_RESIZE ||
                         (sop_ptr->op == OP_GARBAGE_COLLECT &&
                          ___PSTATE_FROM_PROCESSOR_ID(0, ___vms)->mem.rc_domain_ != 0 &&
                          ___ROOT_UNION(___vms) != 0 &&
                          ___WORD_LOAD_ACQUIRE(&___COLLECTION(___vms).requested_workers) > 0));
    int blocking_parks = 0;
    int initiator = 0;
    int target_n = 0;

    for (;;)
      {
        uint32_t wake_prev = 0u;
        SYNC_PART_LOCK(life);
        if (life->sync_op_state == SYNC_OP_RUNNING)
          {
            if (life->sync_active[requester])
              {
                if (!requires_full ||
                    ___WORD_LOAD_ACQUIRE(&life->sync_use_active_barrier) == 0)
                  {
                    if (blocking_parks)
                      {
                        life->sync_block_new_parks--;
                        blocking_parks = 0;
                        wake_prev = SYNC_PART_BUMP(life);
                      }
                    SYNC_PART_UNLOCK(life);
                    SYNC_PART_WAKE(life, wake_prev);
                    break;
                  }
                /* A partial-roster GC round is running while we need a full roster:
                 * service the partial round cleanly first so parked threads can unpark. */
                SYNC_PART_UNLOCK(life);
                {
                  ___sync_op_struct noop = {0,{0,0}};
                  noop.op = OP_NOOP;
                  ___BEGIN_TRY
                    execute_sync_op_loop(___PSP &noop, 1);
                  ___END_TRY
                  if (___err != ___FIX(___NO_ERR))
                    {
                      if (blocking_parks)
                        {
                          uint32_t err_wake;
                          SYNC_PART_LOCK(life);
                          life->sync_block_new_parks--;
                          if (life->sync_op_state == SYNC_OP_IDLE &&
                              life->sync_block_new_parks == 0)
                            sync_ffi_gate_unlock(life);
                          err_wake = SYNC_PART_BUMP(life);
                          SYNC_PART_UNLOCK(life);
                          SYNC_PART_WAKE(life, err_wake);
                        }
                      goto done_on_all;
                    }
                }
                continue;
              }
            SYNC_PART_WAIT(life);
            SYNC_PART_UNLOCK(life);
            continue;
          }
        if (life->sync_op_state == SYNC_OP_DRAINING)
          {
            SYNC_PART_WAIT(life);
            SYNC_PART_UNLOCK(life);
            continue;
          }
        /* SYNC_OP_IDLE: close & drain lock-free blocking-FFI fast gate before
         * reading sync_parked_count / sync_parked[]. */
        sync_ffi_gate_lock_and_drain(life);
        {
          int parked_n = SYNC_PARKED_COUNT_LOAD(life);
          if (requires_full && parked_n > 0)
            {
              int k;
              if (!blocking_parks)
                {
                  life->sync_block_new_parks++;
                  blocking_parks = 1;
                }
              /* Wake any reactors parked in blocking kqueue/epoll/poll/select
               * so requires_full (OP_VM_RESIZE / OP_FDSET_RESIZE) never deadlocks. */
              for (k = 0; k < ___vms->processor_count; k++)
                {
                  if (SYNC_PARKED_LOAD(life, k))
                    ___device_select_abort (___PSTATE_FROM_PROCESSOR_ID(k, ___vms));
                }
              SYNC_PART_WAIT(life);
              SYNC_PART_UNLOCK(life);
              continue;
            }
          if (blocking_parks)
            {
              life->sync_block_new_parks--;
              blocking_parks = 0;
            }
          {
            int i, active_n = 0, coord = -1;
            target_n = ___vms->processor_count;
            for (i = 0; i < life->slot_capacity; i++)
              {
                life->sync_active[i] = 0;
                life->sync_targets[i] = 0;
              }
            for (i = 0; i < target_n; i++)
              {
                if (!SYNC_PARKED_LOAD(life, i) &&
                    (i == 0 || barrier_child_answers(___vms, i)))
                  {
                    life->sync_active[i] = 1;
                    if (i != requester)
                      life->sync_targets[i] = 1;
                    if (coord < 0) coord = i;
                    active_n++;
                  }
              }
            if (coord < 0)
              {
                life->sync_active[requester] = 1;
                coord = requester;
                active_n = 1;
              }
            life->sync_active_count = active_n;
            life->sync_active_remaining = active_n;
            life->sync_coord_id = coord;
            life->sync_bar_arrived = 0;
            life->sync_op_state = SYNC_OP_RUNNING;
            __atomic_store_n(&life->sync_op_state_u32, SYNC_OP_RUNNING, __ATOMIC_RELEASE);
            ___WORD_STORE_RELEASE(&life->sync_use_active_barrier,
                                  (parked_n > 0) ? 1 : 0);
            initiator = 1;
            wake_prev = SYNC_PART_BUMP(life);
          }
        }
        SYNC_PART_UNLOCK(life);
        SYNC_PART_WAKE(life, wake_prev);
        break;
      }

    if (initiator)
      raise_sync_op_interrupt_targets(___vms, life->sync_targets, target_n);
  }
#else
  ___raise_interrupt_vmstate (___vms, ___INTR_SYNC_OP);
#endif

  ___BEGIN_TRY
    execute_sync_op_loop (___PSP sop_ptr, 1);
  ___END_TRY

#ifndef ___SINGLE_THREADED_VMS
 done_on_all:
#endif
  pending=___WORD_LOAD_ACQUIRE(&life->requests[requester]);
  while(___lifecycle_cas(&life->requests[requester],pending,pending-1)!=pending)
    pending=___WORD_LOAD_ACQUIRE(&life->requests[requester]);
  ___ACTLOG_END();
  if (saved_park > 0 && ___err == ___FIX(___NO_ERR))
    ___enter_blocking_ffi_depth(___ps, saved_park);
  if(___err!=___FIX(___NO_ERR))___throw_error(___PSP ___err);
}


static ___SCMOBJ current_vm_resize_request(___PSD ___SCMOBJ thunk,
                                          int target_processor_count,
                                          int managed)
{
  ___PSGET
  ___sync_op_struct sop = {0,{0,0}};
  ___SCMOBJ ___err;
  void *root;
  const ___SCMOBJ *cell;
  ___WORD target;
  if (target_processor_count<1) return ___FIX(___UNKNOWN_ERR);
#ifdef ___SINGLE_THREADED_VMS
  if (managed && target_processor_count!=1) return ___FIX(___UNKNOWN_ERR);
#endif
  {
    int max_cap = ___VM_PROCESSOR_CAPACITY(___VMSTATE_FROM_PSTATE(___ps));
    if (target_processor_count > max_cap) target_processor_count = max_cap;
  }
  target=managed ? -target_processor_count : target_processor_count;
  root=___alloc_rc(___PSP 0);
  if (root==0) return ___FIX(___HEAP_OVERFLOW_ERR);
  ___set_data_rc(root,thunk);
  cell=___borrow_rc_root(___ps,root);
  if (cell==0) { ___release_rc(root); return ___FIX(___UNKNOWN_ERR); }
  sop.op=OP_VM_RESIZE; sop.arg[0]=___CAST(___WORD,cell); sop.arg[1]=target;
  ___BEGIN_TRY
  on_all_processors(___PSP &sop);
  if(sop.arg[1]==-1) {
    /* Exactly one retry follows a complete GC and owner-effect return. An
     * actually live affine resource still refuses without membership change. */
    ___WORD_STORE_RELEASE(&___VMSTATE_FROM_PSTATE(___ps)->mem.force_major_gc_, 1);
    ___garbage_collect(___PSP 0);
    sop.op=OP_VM_RESIZE;sop.arg[0]=___CAST(___WORD,cell);sop.arg[1]=target;
    on_all_processors(___PSP &sop);
  }
  ___END_TRY
  ___return_rc_root(root); ___release_rc(root);
  if (___err!=___FIX(___NO_ERR)) {
#ifdef ___USE_SETJMP
    if (___ps->catcher != NULL)
      ___throw_error(___PSP ___err);
    return ___err;
#else
    ___throw_error(___PSP ___err);
#endif
  }
  return managed && sop.arg[0]==___FIX(___NO_ERR) ? ___FIX(sop.arg[1]) : sop.arg[0];
}

___EXP_FUNC(___SCMOBJ,___current_vm_resize)
   ___P((___PSD ___SCMOBJ thunk, int target_processor_count),
        (___PSV thunk,target_processor_count)
___PSDKR
___SCMOBJ thunk;
int target_processor_count;)
{
  ___PSGET
  return current_vm_resize_request(___PSP thunk,target_processor_count,0);
}

___SCMOBJ ___current_vm_resize_ticket(___PSD ___SCMOBJ thunk, int target)
{
  ___PSGET
  return current_vm_resize_request(___PSP thunk,target,1);
}

/* This is a nonblocking read. The Scheme waiter holds no native lease and
 * can service ordinary sync interrupts while yielding. */
___SCMOBJ ___startup_ready_status(___PSD ___SCMOBJ ticket)
{
  ___PSGET
#ifndef ___SINGLE_THREADED_VMS
  ___virtual_machine_state vm=___VMSTATE_FROM_PSTATE(___ps);
  ___vm_lifecycle *r=vm->lifecycle;
  ___SCMOBJ result=___FIX(___NO_ERR);
  int i;
  if (!r || !___FIXNUMP(ticket)) return ___FIX(___UNKNOWN_ERR);
  ___MUTEX_LOCK(r->gate);
  if (___INT(ticket)!=r->membership_epoch || r->resize_phase==___RESIZE_RETAINED)
    result=___FIX(___UNKNOWN_ERR);
  else
    for (i=1;i<vm->processor_count;i++) {
      ___resize_launch *launch=&r->launches[i];
      if (launch->vm!=vm || launch->id!=i || launch->entry!=___LAUNCH_RUN ||
          !___WORD_LOAD_ACQUIRE(&launch->native_live) ||
          ___WORD_LOAD_ACQUIRE(&launch->uncertain) ||
          ___WORD_LOAD_ACQUIRE(&launch->data_closed) ||
          launch->startup_phase==___STARTUP_RETURNED ||
          (launch->startup_phase==___STARTUP_PENDING && !launch->managed_startup)) {
        result=___FIX(___UNKNOWN_ERR);
        break;
      }
      if (launch->startup_phase==___STARTUP_PENDING) result=___FAL;
    }
  ___MUTEX_UNLOCK(r->gate);
  return result;
#else
  return ticket==___FIX(0) ? ___FIX(___NO_ERR) : ___FIX(___UNKNOWN_ERR);
#endif
}

___SCMOBJ ___startup_ready(___PSDNC)
{
  ___PSGET
#ifndef ___SINGLE_THREADED_VMS
  ___virtual_machine_state vm=___VMSTATE_FROM_PSTATE(___ps);
  ___vm_lifecycle *r=vm->lifecycle;
  int id=___PROCESSOR_ID(___ps,vm);
  ___activation_record *activation;
  ___resize_launch *launch;
  ___SCMOBJ result=___FAL;
  if (!r || id<=0 || id>=r->slot_capacity) return ___FAL;
  activation=r->activations[id];
  if (!activation || activation->owner!=___ps ||
      activation->kind!=___ACTIVATION_STARTUP || !___activation_marker_live(activation))
    return ___FAL;
  ___MUTEX_LOCK(r->gate);
  launch=&r->launches[id];
  if (id<vm->processor_count && launch->vm==vm && launch->id==id &&
      launch->generation==activation->startup_generation &&
      launch->entry==___LAUNCH_RUN && launch->startup_phase==___STARTUP_PENDING &&
      ___WORD_LOAD_ACQUIRE(&launch->native_live) &&
      !___WORD_LOAD_ACQUIRE(&launch->uncertain) &&
      !___WORD_LOAD_ACQUIRE(&launch->data_closed)) {
    launch->startup_phase=___STARTUP_READY;
    result=___TRU;
  }
  ___MUTEX_UNLOCK(r->gate);
  return result;
#else
  return ___FAL;
#endif
}


___EXP_FUNC(___BOOL,___garbage_collect)
   ___P((___PSD
         ___SIZE_TS requested_words_still),
        (___PSV
         requested_words_still)
___PSDKR
___SIZE_TS requested_words_still;)
{
  ___PSGET
  ___sync_op_struct sop = {0,{0,0}};

  if (___ps == 0 || ___ps != ___PSTATE)
    return 1;
  {
    ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
    int id = ___PROCESSOR_ID(___ps, vm);
    if (!vm->lifecycle || id < 0 || id >= vm->processor_count ||
        vm->lifecycle->cleanup[id].draining ||
        vm->lifecycle->cleanup[id].uncertain)
      return 1;
  }

  sop.op = OP_GARBAGE_COLLECT;
  sop.arg[0] = requested_words_still;

  on_all_processors (___PSP &sop);

  return sop.arg[0] != 0;
}


#ifdef USE_FDSET_RESIZING

___EXP_FUNC(___BOOL, ___fdset_resize)
   ___P((int fd1,
         int fd2),
        (fd1,
         fd2)
int fd1;
int fd2;)
{
#if defined(USE_kqueue) || defined(USE_epoll)
  /* Per-processor kqueue/epoll reactors size private FD bitmaps locally
   * without stop-the-world OP_FDSET_RESIZE pauses or FD_SETSIZE limits. */
  (void)fd1;
  (void)fd2;
  return 1;
#else
  ___processor_state ___ps = ___PSTATE;
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___sync_op_struct sop = {0,{0,0}};

  int newsize;
  int maxfd = (fd2 > fd1) ? fd2 : fd1;

  if (maxfd < ___vms->os.fdset.size)
    return 1;

  sop.op = OP_FDSET_RESIZE;
  sop.arg[0] = maxfd;

  on_all_processors (___PSP &sop);

  return !___vms->os.fdset.overflow;
#endif
}

#endif

___EXP_FUNC(void,___actlog_start)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifdef ___ACTIVITY_LOG

  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___sync_op_struct sop = {0,{0,0}};

  sop.op = OP_ACTLOG_START;

  on_all_processors (___PSP &sop);

  ___vms->actlog.auto_dump = 0;

#endif
}


___EXP_FUNC(void,___actlog_stop)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifdef ___ACTIVITY_LOG

  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___sync_op_struct sop = {0,{0,0}};

  sop.op = OP_ACTLOG_STOP;

  on_all_processors (___PSP &sop);

  ___vms->actlog.auto_dump = 0;

#endif
}



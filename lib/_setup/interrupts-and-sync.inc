/*---------------------------------------------------------------------------*/

/*
 * Synchronous operations: binary-tree barrier + sense-reversing active-subset
 * barrier (when one or more processors are parked in blocking FFI).
 */

#define WASTE_TIME() ___CPU_RELAX()

#define COMBINING_OP(op) ((op)&3)
#define COMBINING_AND 1
#define COMBINING_ADD 2
#define COMBINING_MAX 3
#define OP_MAKE(priority,combining) (((priority)<<2)+(combining))

#define OP_PROCESSOR_0_THROW_ERROR OP_MAKE( 0,0)
#define OP_SET_PROCESSOR_COUNT     OP_MAKE( 1,0)
#define OP_VM_RESIZE               OP_MAKE( 2,0)
#define OP_GARBAGE_COLLECT         OP_MAKE( 3,COMBINING_ADD)
#define OP_FDSET_RESIZE            OP_MAKE(10,COMBINING_MAX)
#define OP_ACTLOG_START            OP_MAKE(61,0)
#define OP_ACTLOG_STOP             OP_MAKE(62,0)
#define OP_NOOP                    OP_MAKE(63,0)

#define SYNC_WAITING (___CAST(___WORD,-1))

#define SYNC_INIT_MSG(var) \
___WORD_STORE_RELEASE(&(var), SYNC_WAITING)

#define SYNC_GET_MSG_SPIN_TIMEOUT 2000

#ifdef ___SYNC_USE_FUTEX

/*
 * Lock-free Dekker futex tree messaging:
 *   - Fast path when peers are spinning takes zero mutexes, zero atomic RMWs,
 *     and zero syscalls.
 *   - Slow path increments sync_futex_waiters with SeqCst before re-checking
 *     the message slot, pairing with the sender's Release + SeqCst fence
 *     before inspecting sync_futex_waiters so lost wakeups are impossible.
 */
#define SYNC_GET_MSG(dst,field) \
do { \
     int loops_left = SYNC_GET_MSG_SPIN_TIMEOUT; \
     while (((dst) = ___WORD_LOAD_ACQUIRE(&(field))) == SYNC_WAITING) \
       { \
         WASTE_TIME(); \
         if (--loops_left == 0) \
           { \
             ___VOLATILE uint32_t *seq_p = \
               ___CAST(___VOLATILE uint32_t*, &___ps->sync_futex_seq); \
             ___VOLATILE uint32_t *wt_p = \
               ___CAST(___VOLATILE uint32_t*, &___ps->sync_futex_waiters); \
             uint32_t seq = ___CONC_U32_LOAD_ACQUIRE(seq_p); \
             loops_left = SYNC_GET_MSG_SPIN_TIMEOUT; \
             (void)___CONC_U32_FETCH_ADD_SEQ_CST(wt_p, 1u); \
             ___SHARED_MEMORY_BARRIER(); \
             if (((dst) = ___WORD_LOAD_ACQUIRE(&(field))) == SYNC_WAITING) \
               ___CONC_FUTEX_WAIT_U32(seq_p, seq); \
             (void)___CONC_U32_FETCH_SUB_SEQ_CST(wt_p, 1u); \
             if ((dst) != SYNC_WAITING) \
               break; \
           } \
       } \
   } while (0)

#define SYNC_SEND_MSG(ps,op_field,op_val,id_field,id_val) \
do { \
     ___VOLATILE uint32_t *wt_p = \
       ___CAST(___VOLATILE uint32_t*, &(ps)->sync_futex_waiters); \
     (ps)->op_field = (op_val); \
     ___WORD_STORE_RELEASE(&(ps)->id_field, ___CAST(___WORD, (id_val))); \
     ___SHARED_MEMORY_BARRIER(); \
     if (___EXPECT_FALSE(___CONC_U32_LOAD_ACQUIRE(wt_p) != 0u)) \
       { \
         ___VOLATILE uint32_t *seq_p = \
           ___CAST(___VOLATILE uint32_t*, &(ps)->sync_futex_seq); \
         (void)___CONC_U32_FETCH_ADD_SEQ_CST(seq_p, 1u); \
         ___CONC_FUTEX_WAKE_ALL_U32(seq_p); \
       } \
   } while (0)

#else

#define SYNC_GET_MSG(dst,field) \
do { \
     int loops_left = SYNC_GET_MSG_SPIN_TIMEOUT; \
     while (((dst) = ___WORD_LOAD_ACQUIRE(&(field))) == SYNC_WAITING) \
       { \
         WASTE_TIME(); \
         if (--loops_left == 0) \
           { \
             loops_left = SYNC_GET_MSG_SPIN_TIMEOUT; \
             ___MUTEX_LOCK(___ps->sync_mut); \
             if (((dst) = ___WORD_LOAD_ACQUIRE(&(field))) == SYNC_WAITING) \
               ___sync_wait (___ps); \
             ___MUTEX_UNLOCK(___ps->sync_mut); \
           } \
       } \
   } while (0)

#define SYNC_SEND_MSG(ps,op_field,op_val,id_field,id_val) \
do { \
     ___MUTEX_LOCK((ps)->sync_mut); \
     (ps)->op_field = (op_val); \
     ___WORD_STORE_RELEASE(&(ps)->id_field, ___CAST(___WORD, (id_val))); \
     ___CONDVAR_SIGNAL((ps)->sync_cv); \
     ___MUTEX_UNLOCK((ps)->sync_mut); \
   } while (0)

#endif


___HIDDEN void ___sync_wait
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifndef ___SINGLE_THREADED_VMS

  ___ACTLOG_BEGIN_PS(sync_wait,gray);
  ___CONDVAR_WAIT(___ps->sync_cv, ___ps->sync_mut);
  ___ACTLOG_END_PS();

#endif
}


___HIDDEN int barrier_sync_op
   ___P((___PSD
         ___sync_op_struct *sop_ptr),
        (___PSV
         sop_ptr)
___PSDKR
___sync_op_struct *sop_ptr;)
{
#ifdef ___SINGLE_THREADED_VMS

  return 0;

#else

  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___vm_lifecycle *life = ___CAST(___vm_lifecycle*, ___vms->lifecycle);
  int id = ___PROCESSOR_ID(___ps, ___vms); /* id of this processor */
  int child_id1 = id*2+1;          /* id of child 1 */
  int child_id2 = id*2+2;          /* id of child 2 */
  int n = vm_int_load_acq (&___vms->processor_count); /* processor count */
  ___sync_op_struct sop = *sop_ptr;
  ___WORD sid = id;

  /*
   * When one or more processors are parked in blocking FFI, synchronize only
   * across the snapshotted active subset using a double-buffered sense-reversing
   * adaptive-spin + futex barrier (zero overhead when sync_parked_count == 0).
   */
  if (life != NULL &&
      ___WORD_LOAD_ACQUIRE (&life->sync_use_active_barrier) != 0)
    {
      if (life->sync_active_count <= 1)
        return id;

#ifdef ___SYNC_USE_FUTEX
      {
        ___CONC_VOLATILE uint32_t *gen_p =
          ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&life->sync_bar_gen_));
        uint32_t my_gen;
        unsigned int slot;

        SYNC_BAR_LOCK (life);
        my_gen = ___CONC_U32_LOAD_RELAXED (gen_p) >> 1;
        slot = my_gen & 1u;
        if (life->sync_bar_arrived == 0)
          {
            life->sync_bar_sop = sop;
            life->sync_bar_winner = id;
          }
        else
          {
            ___sync_op_struct *cur = &life->sync_bar_sop;
            if (sop.op < cur->op)
              {
                *cur = sop;
                life->sync_bar_winner = id;
              }
            else if (sop.op == cur->op)
              {
                if (COMBINING_OP(sop.op))
                  {
                    switch (COMBINING_OP(sop.op))
                      {
                      case COMBINING_AND:
                        cur->arg[0] &= sop.arg[0];
                        break;
                      case COMBINING_ADD:
                        cur->arg[0] += sop.arg[0];
                        break;
                      case COMBINING_MAX:
                        if (cur->arg[0] < sop.arg[0]) cur->arg[0] = sop.arg[0];
                        break;
                      }
                    if (id < life->sync_bar_winner)
                      life->sync_bar_winner = id;
                  }
                else if (id < life->sync_bar_winner)
                  {
                    *cur = sop;
                    life->sync_bar_winner = id;
                  }
              }
          }

        life->sync_bar_arrived++;
        if (life->sync_bar_arrived == life->sync_active_count)
          {
            uint32_t next_word = (my_gen + 1u) << 1;
            uint32_t old_word;
            life->sync_bar_out_sop[slot] = life->sync_bar_sop;
            life->sync_bar_out_winner[slot] = life->sync_bar_winner;
            life->sync_bar_arrived = 0;
            old_word = ___CONC_U32_XCHG_ACQ_REL (gen_p, next_word);
            SYNC_BAR_UNLOCK (life);
            if (old_word & 1u)
              ___CONC_FUTEX_WAKE_ALL_U32 (gen_p);
          }
        else
          {
            unsigned int spins = 0u;
            uint32_t expected_base = my_gen << 1;
            uint32_t waiter_word = expected_base | 1u;
            SYNC_BAR_UNLOCK (life);
            while ((___CONC_U32_LOAD_ACQUIRE (gen_p) >> 1) == my_gen)
              {
                if (spins < 1024u)
                  {
                    ___CPU_RELAX ();
                    spins++;
                  }
                else
                  {
                    uint32_t expected = expected_base;
                    if (___CONC_U32_CAS_ACQ_REL (gen_p, &expected, waiter_word) ||
                        expected == waiter_word)
                      {
                        while (___CONC_U32_LOAD_ACQUIRE (gen_p) == waiter_word)
                          ___CONC_FUTEX_WAIT_U32 (gen_p, waiter_word);
                      }
                    break;
                  }
              }
          }

        *sop_ptr = life->sync_bar_out_sop[slot];
        return life->sync_bar_out_winner[slot];
      }
#else
      {
        uint32_t my_gen;
        unsigned int slot;
        ___VOLATILE ___U32 *gen_p = ___AU32_PTR (&life->sync_bar_gen_);
        ___MUTEX_LOCK (life->sync_part_mut);
        my_gen = ___CAST(uint32_t, *gen_p);
        slot = my_gen & 1u;
        if (life->sync_bar_arrived == 0)
          {
            life->sync_bar_sop = sop;
            life->sync_bar_winner = id;
          }
        else
          {
            ___sync_op_struct *cur = &life->sync_bar_sop;
            if (sop.op < cur->op)
              {
                *cur = sop;
                life->sync_bar_winner = id;
              }
            else if (sop.op == cur->op && COMBINING_OP(sop.op))
              {
                switch (COMBINING_OP(sop.op))
                  {
                  case COMBINING_AND: cur->arg[0] &= sop.arg[0]; break;
                  case COMBINING_ADD: cur->arg[0] += sop.arg[0]; break;
                  case COMBINING_MAX:
                    if (cur->arg[0] < sop.arg[0]) cur->arg[0] = sop.arg[0];
                    break;
                  }
                if (id < life->sync_bar_winner)
                  life->sync_bar_winner = id;
              }
            else if (sop.op == cur->op && id < life->sync_bar_winner)
              {
                *cur = sop;
                life->sync_bar_winner = id;
              }
          }
        life->sync_bar_arrived++;
        if (life->sync_bar_arrived == life->sync_active_count)
          {
            life->sync_bar_out_sop[slot] = life->sync_bar_sop;
            life->sync_bar_out_winner[slot] = life->sync_bar_winner;
            life->sync_bar_arrived = 0;
            *gen_p = my_gen + 1u;
            ___CONDVAR_BROADCAST (life->sync_part_cv);
          }
        else
          {
            while (*gen_p == my_gen)
              ___CONDVAR_WAIT (life->sync_part_cv, life->sync_part_mut);
          }
        ___MUTEX_UNLOCK (life->sync_part_mut);
        *sop_ptr = life->sync_bar_out_sop[slot];
        return life->sync_bar_out_winner[slot];
      }
#endif
    }

  /*
   * Full-roster binary-tree barrier across all processors in this Gambit VM.
   */

  if (child_id1 < n)
    {
      ___WORD sid1;
      ___sync_op_struct sop1;

      SYNC_GET_MSG(sid1, ___ps->sync_id1);
      sop1 = ___ps->sync_op1;
      SYNC_INIT_MSG(___ps->sync_id1);

      if (sop1.op < sop.op)
        {
          sop = sop1;
          sid = sid1;
        }
      else if (sop1.op == sop.op && COMBINING_OP(sop1.op))
        {
          switch (COMBINING_OP(sop1.op))
            {
            case COMBINING_AND:
              sop1.arg[0] &= sop.arg[0];
              break;
            case COMBINING_ADD:
              sop1.arg[0] += sop.arg[0];
              break;
            case COMBINING_MAX:
              if (sop1.arg[0] < sop.arg[0]) sop1.arg[0] = sop.arg[0];
              break;
            }

          sop = sop1;
          sid = sid1;
        }

      if (child_id2 < n)
        {
          ___WORD sid2;
          ___sync_op_struct sop2;

          SYNC_GET_MSG(sid2, ___ps->sync_id2);
          sop2 = ___ps->sync_op2;
          SYNC_INIT_MSG(___ps->sync_id2);

          if (sop2.op < sop.op)
            {
              sop = sop2;
              sid = sid2;
            }
          else if (sop2.op == sop.op && COMBINING_OP(sop2.op))
            {
              switch (COMBINING_OP(sop2.op))
                {
                case COMBINING_AND:
                  sop2.arg[0] &= sop.arg[0];
                  break;
                case COMBINING_ADD:
                  sop2.arg[0] += sop.arg[0];
                  break;
                case COMBINING_MAX:
                  if (sop2.arg[0] < sop.arg[0]) sop2.arg[0] = sop.arg[0];
                  break;
                }

              sop = sop2;
              sid = sid2;
            }
        }
    }

  if (id == 0)
    {
      if (sop.op == OP_SET_PROCESSOR_COUNT)
        {
          int old_pc = ___vms->processor_count;
          int new_pc = ___CAST(int, sop.arg[0]);
          int pi;
          int smp_flag = (new_pc > 1) ? 1 : 0;
          for (pi = 0; pi < new_pc; pi++)
            {
              ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(pi, ___vms);
              pps->mem.smp_active_ = smp_flag;
              pps->mem.wb_solo_lease_ = 0;
              ___GC_SYNC_WB_FLAGS (pps);
            }
          if (old_pc <= 1 && new_pc > 1)
            {
              /* While smp_active_ == 0, processor 0 skipped runq bitmap updates.
               * Conservatively mark bit 0 active before waking sibling cores;
               * the lazy self-cleaning stealer clears bit 0 if p0's runq is empty. */
              ___processor_state p0 = ___PSTATE_FROM_PROCESSOR_ID(0, ___vms);
              ___AW_STORE_RELEASE(&p0->runq_bit_active_, 1);
              ___AW_FETCH_OR_RELEASE(&___vms->runq_nonempty_bits_[0], ___CAST(___WORD, 1));
            }
          vm_int_store_rel (&___vms->processor_count, new_pc);
        }
    }
  else
    {
      ___processor_state parent = ___PSTATE_FROM_PROCESSOR_ID((id-1)>>1,___vms);

      if (id & 1)
        SYNC_SEND_MSG(parent, sync_op1, sop, sync_id1, sid);
      else
        SYNC_SEND_MSG(parent, sync_op2, sop, sync_id2, sid);

      SYNC_GET_MSG(sid, ___ps->sync_id0);
      sop = ___ps->sync_op0;
      SYNC_INIT_MSG(___ps->sync_id0);
    }

  if (child_id1 < n)
    {
      ___processor_state child1 = ___PSTATE_FROM_PROCESSOR_ID(child_id1,___vms);

      SYNC_SEND_MSG(child1, sync_op0, sop, sync_id0, sid);

      if (child_id2 < n)
        {
          ___processor_state child2 = ___PSTATE_FROM_PROCESSOR_ID(child_id2,___vms);

          SYNC_SEND_MSG(child2, sync_op0, sop, sync_id0, sid);
        }
    }

  *sop_ptr = sop;

  return ___CAST(int, sid);

#endif
}


void barrier_sync_noop
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
#ifndef ___SINGLE_THREADED_VMS

  ___PSGET

  ___sync_op_struct sop;

  sop.op = OP_NOOP;
  barrier_sync_op (___PSP &sop);

#endif
}


___SCMOBJ ___setup_pstate
   ___P((___processor_state ___ps,
         ___virtual_machine_state ___vms),
        ());


void ___cleanup_pstate
   ___P((___processor_state ___ps),
        ());


___SCMOBJ ___run
   ___P((___PSD
         ___SCMOBJ thunk),
        ());


void execute_sync_op_loop
   ___P((___PSD
         ___sync_op_struct *sop_ptr,
         ___BOOL first_iter),
        ());


void on_all_processors
   ___P((___PSD
         ___sync_op_struct *sop_ptr),
        ());


void ___run_and_throw_error_on_processor_0
   ___P((___PSD
         ___SCMOBJ thunk),
        (___PSV
         thunk)
___PSDKR
___SCMOBJ thunk;)
{
  ___PSGET
  ___SCMOBJ ___err;
  ___sync_op_struct sop;

  ___err = ___run (___PSP thunk);

  sop.op = OP_PROCESSOR_0_THROW_ERROR;
  sop.arg[0] = ___err;

  on_all_processors (___PSP &sop);

  for (;;)
    service_sync_op (___PSPNC);
}


___HIDDEN void start_processor_execution
   ___P((___thread *self),
        (self)
___thread *self;)
{
  ___processor_state ___ps = ___CAST(___processor_state,self->data_ptr);
  ___SCMOBJ thunk = self->data_scmobj;
  self->data_scmobj = ___FAL;
#ifndef ___SINGLE_THREADED_VMS
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___vm_lifecycle *life = ___CAST(___vm_lifecycle*, ___vms->lifecycle);
  int id = ___PROCESSOR_ID(___ps, ___vms);
#endif
  ___sync_op_struct sop;

#ifndef ___SINGLE_THREADED_VMS
  if (life != NULL && vm_launch_wait (life, id) != ___LAUNCH_RUN)
    return;
#endif

  ___thread_set_pstate (___ps);

  sop.op = OP_NOOP;
  execute_sync_op_loop (___PSP &sop, 0);

  ___run_and_throw_error_on_processor_0 (___PSP thunk);
}


___EXP_FUNC(void,___throw_error)
   ___P((___PSD
         ___SCMOBJ err),
        (___PSV
         err)
___PSDKR
___SCMOBJ err;)
{
  ___PSGET

  if (___ps != NULL && ___ps->zero_gc_region_depth_ > 0)
    ___ps->zero_gc_region_depth_ = 0;

  if (___ps != NULL && ___ps->ffi_park_depth > 0)
    (void)___leave_blocking_ffi_all (___ps);

  ___THROW (err);
}


___EXP_FUNC(void,___propagate_error)
   ___P((___PSD
         ___SCMOBJ err),
        (___PSV
         err)
___PSDKR
___SCMOBJ err;)
{
  ___PSGET

  if (err != ___FIX(___NO_ERR))
    {
      ___throw_error (___PSP err);
    }
}


___SCMOBJ ___vm_resize_pstate
   ___P((___processor_state ___ps,
         ___SCMOBJ thunk,
         ___WORD target_processor_count),
        ());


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
      sop_ptr->arg[0] = ___vm_resize_pstate (___ps, sop_ptr->arg[0], sop_ptr->arg[1]);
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
      int winner_id = barrier_sync_op (___PSP &sop);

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
  sync_op_leave (___vms);
#endif

  if (id == 0 && ___err != ___FIX(___NO_ERR))
    ___throw_error (___PSP ___err);
}


void service_sync_op
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___sync_op_struct sop;

  sop.op = OP_NOOP;
  ___ACTLOG_BEGIN(service_sync_op,_);
  execute_sync_op_loop (___PSP &sop, 1);
  ___ACTLOG_END();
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
  int saved_park = 0;

  /* Fail closed if a zero-GC enclave or C-level zero-GC region attempts a sync op. */
  if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
    ___zero_gc_region_trap (___ps, ___ZERO_GC_VIOLATION_TRAP);

  if (___EXPECT_FALSE(___ps->zero_gc_region_depth_ > 0))
    {
      ___ps->zero_gc_violations_++;
      return;
    }

  /* Defensively unpark if a parked blocking-FFI thread invokes a sync op. */
  if (___ps->ffi_park_depth > 0)
    saved_park = ___leave_blocking_ffi_all (___ps);

  ___vm_revoke_solo_lease_self (___ps);

  ___ACTLOG_BEGIN(on_all,_);

#ifndef ___SINGLE_THREADED_VMS
  {
    ___vm_lifecycle *life = ___CAST(___vm_lifecycle*, ___vms->lifecycle);
    int requester = ___PROCESSOR_ID (___ps, ___vms);
    int requires_full = (sop_ptr->op == OP_VM_RESIZE ||
                         sop_ptr->op == OP_PROCESSOR_0_THROW_ERROR ||
                         sop_ptr->op == OP_FDSET_RESIZE);
    int blocking_parks = 0;
    int enlisting_mine = 0;
    int enlist_done = 0;
    int enlist_count = 0;
    unsigned char enlist_mask[___MAX_PROCESSORS];
    int initiator = 0;
    int target_n = 0;

    if (life != NULL)
      {
        for (;;)
          {
            uint32_t wake_prev = 0u;
            SYNC_PART_LOCK (life);
            if (life->sync_op_state == SYNC_OP_RUNNING)
              {
                if (life->sync_active[requester])
                  {
                    if (!requires_full ||
                        ___WORD_LOAD_ACQUIRE (&life->sync_use_active_barrier) == 0)
                      {
                        if (enlisting_mine)
                          {
                            life->sync_enlisting = 0;
                            enlisting_mine = 0;
                          }
                        if (blocking_parks)
                          {
                            life->sync_block_new_parks--;
                            blocking_parks = 0;
                            wake_prev = SYNC_PART_BUMP (life);
                          }
                        SYNC_PART_UNLOCK (life);
                        SYNC_PART_WAKE (life, wake_prev);
                        break;
                      }
                    /* A partial-roster GC round is running while we need a full roster:
                     * service the partial round cleanly first so parked threads can unpark. */
                    SYNC_PART_UNLOCK (life);
                    {
                      ___sync_op_struct noop;
                      noop.op = OP_NOOP;
                      noop.arg[0] = 0;
                      noop.arg[1] = 0;
                      execute_sync_op_loop (___PSP &noop, 1);
                    }
                    continue;
                  }
                SYNC_PART_WAIT (life);
                SYNC_PART_UNLOCK (life);
                continue;
              }
            if (life->sync_op_state == SYNC_OP_DRAINING ||
                (life->sync_enlisting != 0 && !enlisting_mine))
              {
                SYNC_PART_WAIT (life);
                SYNC_PART_UNLOCK (life);
                continue;
              }

            /* SYNC_OP_IDLE: close & drain lock-free blocking-FFI fast gate before
             * reading sync_parked_count / sync_parked[]. */
            sync_ffi_gate_lock_and_drain (life);
            {
              int parked_n = SYNC_PARKED_COUNT_LOAD (life);
              if (requires_full && parked_n > 0)
                {
                  int k;
                  int np = vm_int_load_acq (&___vms->processor_count);
                  if (!blocking_parks)
                    {
                      life->sync_block_new_parks++;
                      blocking_parks = 1;
                    }
                  /* Wake any reactors parked in blocking OS I/O waits or idle futexes
                   * so requires_full (OP_VM_RESIZE / OP_FDSET_RESIZE / shutdown) never deadlocks. */
                  ___vm_work_notify_all (___vms);
                  for (k = 0; k < np; k++)
                    {
                      if (SYNC_PARKED_LOAD (life, k))
                        ___device_select_abort (___PSTATE_FROM_PROCESSOR_ID (k, ___vms));
                    }
                  SYNC_PART_WAIT (life);
                  SYNC_PART_UNLOCK (life);
                  continue;
                }
              /* Work-proportional idle-only parallel STW GC worker enlistment:
               * wake IDLE_PARKED cores strictly when actual STW GC work spans
               * >= 2 * l2_sections_ per worker, without waking sleeping cores for
               * small Minor GCs or disturbing FFI_PARKED / Zero-GC Enclave cores. */
              if (!requires_full && sop_ptr->op == OP_GARBAGE_COLLECT && !enlist_done && parked_n > 0)
                {
                  int k;
                  int np = vm_int_load_acq (&___vms->processor_count);
                  if (!enlisting_mine)
                    {
                      int avail_idle = 0;
                      int max_enlist = 0;
                      enlist_count = 0;
                      if (np > 1)
                        {
                          for (k = 0; k < np; k++)
                            {
                              enlist_mask[k] = 0;
                              if (k != requester && SYNC_PARKED_LOAD (life, k))
                                {
                                  ___processor_state pk = ___PSTATE_FROM_PROCESSOR_ID (k, ___vms);
                                  if (___AW_LOAD_ACQUIRE (&pk->idle_parked_) != 0 &&
                                      pk->zero_gc_region_depth_ == 0)
                                    {
                                      enlist_mask[k] = 1;
                                      avail_idle++;
                                    }
                                }
                            }
                          max_enlist = ___gc_stw_enlist_idle_workers (___vms, avail_idle);
                          for (k = 0; k < np; k++)
                            if (enlist_mask[k])
                              {
                                if (enlist_count < max_enlist)
                                  enlist_count++;
                                else
                                  enlist_mask[k] = 0;
                              }
                        }
                      if (enlist_count > 0)
                        {
                          life->sync_enlisting = 1;
                          enlisting_mine = 1;
                          if (!blocking_parks)
                            {
                              life->sync_block_new_parks++;
                              blocking_parks = 1;
                            }
                          ___vm_work_notify_all (___vms);
                          SYNC_PART_WAIT (life);
                          SYNC_PART_UNLOCK (life);
                          continue;
                        }
                      enlist_done = 1;
                    }
                  else
                    {
                      int still_parked = 0;
                      for (k = 0; k < np; k++)
                        if (enlist_mask[k] && SYNC_PARKED_LOAD (life, k))
                          still_parked++;
                      if (still_parked > 0)
                        {
                          ___vm_work_notify_all (___vms);
                          SYNC_PART_WAIT (life);
                          SYNC_PART_UNLOCK (life);
                          continue;
                        }
                      enlist_done = 1;
                    }
                }
              if (enlisting_mine)
                {
                  life->sync_enlisting = 0;
                  enlisting_mine = 0;
                }
              if (blocking_parks)
                {
                  life->sync_block_new_parks--;
                  blocking_parks = 0;
                }
              {
                int i;
                int active_n = 0;
                int coord = -1;
                int post_parked_n = SYNC_PARKED_COUNT_LOAD (life);
                target_n = vm_int_load_acq (&___vms->processor_count);
                for (i = 0; i < ___MAX_PROCESSORS; i++)
                  {
                    life->sync_active[i] = 0;
                    life->sync_targets[i] = 0;
                    life->sync_active_rank[i] = -1;
                  }
                for (i = 0; i < target_n; i++)
                  {
                    if (!SYNC_PARKED_LOAD (life, i))
                      {
                        life->sync_active[i] = 1;
                        life->sync_active_rank[i] = active_n;
                        if (i != requester)
                          life->sync_targets[i] = 1;
                        if (coord < 0)
                          coord = i;
                        active_n++;
                      }
                  }
                if (coord < 0)
                  {
                    life->sync_active[requester] = 1;
                    life->sync_active_rank[requester] = 0;
                    coord = requester;
                    active_n = 1;
                  }
                life->sync_active_count = active_n;
                life->sync_active_remaining = active_n;
                life->sync_enlisted_idle_count = enlist_count;
                life->sync_coord_id = coord;
                life->sync_bar_arrived = 0;
                life->sync_op_state = SYNC_OP_RUNNING;
                SYNC_OP_STATE_STORE_REL (life, SYNC_OP_RUNNING);
                ___WORD_STORE_RELEASE (&life->sync_use_active_barrier,
                                       (post_parked_n > 0) ? 1 : 0);
                initiator = 1;
                wake_prev = SYNC_PART_BUMP (life);
              }
            }
            SYNC_PART_UNLOCK (life);
            SYNC_PART_WAKE (life, wake_prev);
            break;
          }

        if (initiator)
          raise_sync_op_interrupt_targets (___vms, life->sync_targets, target_n);
      }
    else
      {
        ___raise_interrupt_vmstate (___vms, ___INTR_SYNC_OP);
      }
  }
#else
  ___raise_interrupt_vmstate (___vms, ___INTR_SYNC_OP);
#endif

  execute_sync_op_loop (___PSP sop_ptr, 1);

  ___ACTLOG_END();

  if (saved_park > 0)
    ___enter_blocking_ffi_depth (___ps, saved_park);
}

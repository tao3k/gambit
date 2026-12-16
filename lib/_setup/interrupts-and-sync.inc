/*---------------------------------------------------------------------------*/

/*
 * Synchronous operations.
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

#if defined(___CONC_HAVE_U32_ATOMICS) && \
    (defined(___CONC_HAVE_DARWIN_FUTEX) || \
     defined(___CONC_HAVE_LINUX_FUTEX) || \
     defined(___CONC_HAVE_WIN32_FUTEX)) && \
    !defined(___USE_emulated_sync) && \
    !defined(___USE_sequential_sync)
#define ___SYNC_USE_FUTEX 1
#endif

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
  int id = ___PROCESSOR_ID(___ps, ___vms); /* id of this processor */
  int child_id1 = id*2+1;          /* id of child 1 */
  int child_id2 = id*2+2;          /* id of child 2 */
  int n = vm_int_load_acq (&___vms->processor_count); /* processor count */
  ___sync_op_struct sop = *sop_ptr;
  ___WORD sid = id;

  /*
   * This function performs a barrier synchronization by imposing a
   * tree structure on the set of processors in this Gambit VM.
   */

  /*
   * Check operations from children processors and self to
   * determine the highest priority operation.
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

  /*
   * Propagate highest priority operation to parent processor.
   */

  if (id == 0)
    {
      /*
       * Special case operation that sets processor_count because this
       * information is used by the barrier_sync algorithm itself.
       */
      if (sop.op == OP_SET_PROCESSOR_COUNT)
        vm_int_store_rel (&___vms->processor_count, ___CAST(int, sop.arg[0]));
    }
  else
    {
      ___processor_state parent = ___PSTATE_FROM_PROCESSOR_ID((id-1)>>1,___vms);

      if (id & 1)
        SYNC_SEND_MSG(parent, sync_op1, sop, sync_id1, sid);
      else
        SYNC_SEND_MSG(parent, sync_op2, sop, sync_id2, sid);

      /*
       * Wait for parent to reply with winning operation.
       */

      SYNC_GET_MSG(sid, ___ps->sync_id0);
      sop = ___ps->sync_op0;
      SYNC_INIT_MSG(___ps->sync_id0);
    }

  /*
   * Propagate winning operation to children processors.
   */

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

  /*
   * Return winning operation and id of originating processor.
   */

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

  /*
   * Start the processor's execution by a call to thunk.  This call
   * will return when the processor's execution terminates, typically
   * when the Gambit VM terminates normally or with an error.
   */

  ___err = ___run (___PSP thunk);

  /*
   * The error code must be sent to processor 0 because it is the one
   * that must handle this error code (terminate the VM) and it has
   * started the VM.
   */

  sop.op = OP_PROCESSOR_0_THROW_ERROR;
  sop.arg[0] = ___err;

  on_all_processors (___PSP &sop);

  /*
   * Participate in future synchronous operations (this is needed
   * because the cleanup and termination of a processor is done using
   * a synchronous operation).
   */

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
#ifndef ___SINGLE_THREADED_VMS
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___vm_lifecycle *life = ___CAST(___vm_lifecycle*, ___vms->lifecycle);
  int id = ___PROCESSOR_ID(___ps, ___vms);
#endif
  ___sync_op_struct sop;

#ifndef ___SINGLE_THREADED_VMS
  if (life != NULL && vm_launch_wait (life, id) != ___LAUNCH_RUN)
    {
      /*
       * Grow transaction rolled back before commit: exit OS thread cleanly
       * without joining execute_sync_op_loop or executing Scheme code.
       */
      return;
    }
#endif

  /*
   * Setup current OS thread so that it can find the processor state
   * it is running.
   */

  ___thread_set_pstate (___ps);

  /*
   * Participate in the synchronous operation that initiated the
   * resizing of the VM.
   */

  sop.op = OP_NOOP;
  execute_sync_op_loop (___PSP &sop, 0);

  /*
   * Start processor's execution by a call to thunk.  The processor's
   * termination code will be propagated to processor 0 which will
   * call ___throw_error with this code, normally terminating the VM.
   */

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


#ifndef ___SINGLE_THREADED_VMS

enum ___resize_cut
  {
    ___RESIZE_CUT_BEGIN = 1,
    ___RESIZE_CUT_CAPACITY_NEEDED = 2,
    ___RESIZE_CUT_CAPACITY_RESULT = 3,
    ___RESIZE_CUT_PREPARED = 4,
    ___RESIZE_CUT_RETIREABLE = 5,
    ___RESIZE_CUT_READERS_CLOSED = 6,
    ___RESIZE_CUT_JOIN_CUSTODY = 7
  };

/*
 * Check whether a retiring processor is quiescent (no running Scheme thread,
 * empty run/timeout/device-condvar queues, and no queued interrupts) before
 * retiring it during an online shrink.
 */
static ___BOOL processor_is_retireable
   ___P((___processor_state ps),
        (ps)
___processor_state ps;)
{
  ___SCMOBJ proc = ___PROCESSOR_SCMOBJ(ps);
  ___SCMOBJ condvar_next = ___FIELD(STRUCTURE, proc, ___PROCESSOR_CONDVAR_DEQ_NEXT);
  ___SCMOBJ btq_leftmost = ___FIELD(STRUCTURE, proc, ___PROCESSOR_BTQ_LEFTMOST);
  ___SCMOBJ toq_leftmost = ___FIELD(STRUCTURE, proc, ___PROCESSOR_TOQ_LEFTMOST);
  ___SCMOBJ cur_thread = ___PROCESSOR_CURRENT_THREAD_FIELD(proc);
  ___SCMOBJ intr_head = ___PROCESSOR_INTERRUPTS_HEAD_FIELD(proc);

  if (cur_thread != ___FAL)
    return 0;
  if (btq_leftmost != proc && btq_leftmost != ___FAL)
    return 0;
  if (toq_leftmost != proc && toq_leftmost != ___FAL)
    return 0;
  if (condvar_next != proc && condvar_next != ___FAL)
    return 0;
  if (intr_head != ___NUL && intr_head != ___FAL)
    return 0;
  if (ps->procedural_interrupts_head != NULL)
    return 0;

  return 1;
}

/*
 * Unlink a retiring processor from the VM's idle processor deque while all
 * processors are stopped at the sync barrier, decrement vm->idle-processor-count
 * iff the processor was linked (preserving idle_count == |processor-deq|), and
 * clear its lazy runq summary bit so no stale mask bit survives shrink.
 */
static void unlink_retiring_processor_deq
   ___P((___processor_state ps),
        (ps)
___processor_state ps;)
{
  ___virtual_machine_state vms = ___VMSTATE_FROM_PSTATE(ps);
  ___SCMOBJ proc = ___PROCESSOR_SCMOBJ(ps);
  ___SCMOBJ next = ___FIELD(STRUCTURE, proc, ___PROCESSOR_DEQ_NEXT);
  ___SCMOBJ prev = ___FIELD(STRUCTURE, proc, ___PROCESSOR_DEQ_PREV);
  ___WORD id = ___PROCESSOR_ID(ps, vms);

  if (next != ___FAL && prev != ___FAL && next != proc && prev != proc)
    {
      ___SCMOBJ vm = ___VM_SCMOBJ(vms);
      ___SCMOBJ idle = ___WORD_LOAD_ACQUIRE(
        ___CAST(___VOLATILE ___WORD*, &___FIELD(STRUCTURE, vm, ___VM_IDLE_PROCESSOR_COUNT)));

      ___GC_WRITE_BARRIER(ps, prev, &___FIELD(STRUCTURE, prev, ___PROCESSOR_DEQ_NEXT), next);
      ___FIELD(STRUCTURE, prev, ___PROCESSOR_DEQ_NEXT) = next;
      ___GC_WRITE_BARRIER(ps, next, &___FIELD(STRUCTURE, next, ___PROCESSOR_DEQ_PREV), prev);
      ___FIELD(STRUCTURE, next, ___PROCESSOR_DEQ_PREV) = prev;
      ___GC_WRITE_BARRIER(ps, proc, &___FIELD(STRUCTURE, proc, ___PROCESSOR_DEQ_NEXT), proc);
      ___FIELD(STRUCTURE, proc, ___PROCESSOR_DEQ_NEXT) = proc;
      ___GC_WRITE_BARRIER(ps, proc, &___FIELD(STRUCTURE, proc, ___PROCESSOR_DEQ_PREV), proc);
      ___FIELD(STRUCTURE, proc, ___PROCESSOR_DEQ_PREV) = proc;

      if (___FIXNUMP(idle) && ___FIXGT(idle, ___FIX(0)))
        ___WORD_STORE_RELEASE(
          ___CAST(___VOLATILE ___WORD*, &___FIELD(STRUCTURE, vm, ___VM_IDLE_PROCESSOR_COUNT)),
          ___FIXSUB(idle, ___FIX(1)));
    }

  ___AW_STORE_RELEASE (&ps->idle_parked_, 0);

  if (___AW_LOAD_ACQUIRE (&ps->runq_bit_active_) != 0)
    {
      ___AW_STORE_RELEASE (&ps->runq_bit_active_, 0);
      if (id >= 0 && id < ___MAX_PROCESSORS)
        {
          ___WORD widx = id / ___WORD_WIDTH;
          ___WORD bit = id % ___WORD_WIDTH;
          ___AW_FETCH_AND_RELEASE (
            &vms->runq_nonempty_bits_[widx],
            ___CAST(___WORD, ~(___CAST(___UWORD, 1) << bit)));
        }
    }
}

/*
 * Broadcast a root-owned decision across all currently active processors
 * using the existing binary-tree sync barrier. Equal OP_NOOP messages retain
 * processor 0's payload.
 */
static ___SCMOBJ resize_decision
   ___P((___processor_state ___ps,
         ___SCMOBJ decision,
         int cut),
        (___ps,
         decision,
         cut)
___processor_state ___ps;
___SCMOBJ decision;
int cut;)
{
  ___sync_op_struct msg;

  msg.op = OP_NOOP;
  msg.arg[0] = decision;
  msg.arg[1] = ___CAST(___WORD, cut);
  barrier_sync_op (___PSP &msg);
  return msg.arg[0];
}

static ___SCMOBJ resize_capacity_vote
   ___P((___virtual_machine_state vm,
         int additional),
        (vm,
         additional)
___virtual_machine_state vm;
int additional;)
{
  int avail;
  int needed;

  if (additional <= 0)
    return ___FIX(0);

  if (additional > INT_MAX / ___MIN_NB_MSECTIONS_PER_PROCESSOR)
    return ___FIX(___HEAP_OVERFLOW_ERR);

  avail = vm->mem.the_msections_->nb_sections - vm->mem.nb_msections_assigned_;
  needed = ___MIN_NB_MSECTIONS_PER_PROCESSOR * additional;

  return ___FIX(avail < needed ? 1 : 0);
}

/*
 * Roll back an uncommitted grow transaction on processor 0: abort and join
 * any newly spawned parked OS threads, then clean up initialized pstates in
 * reverse order.
 */
static void rollback_resize
   ___P((___virtual_machine_state vm,
         ___vm_lifecycle *life,
         int initial,
         int target),
        (vm,
         life,
         initial,
         target)
___virtual_machine_state vm;
___vm_lifecycle *life;
int initial;
int target;)
{
  int i;

  vm_word_store_rel (&life->resize_phase, ___RESIZE_PHASE_ABORT);
  vm_launch_publish (life, initial, target, ___LAUNCH_ABORT);

  for (i = target - 1; i >= initial; i--)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(i, vm);

      if (life->slots[i].phase == ___SLOT_PHASE_CREATED)
        {
          if (___thread_join (&ps->os_thread) != ___FIX(___NO_ERR))
            {
              vm_word_store_rel (&life->slots[i].uncertain, 1);
              vm_word_store_rel (&life->resize_phase, ___RESIZE_PHASE_RETAINED);
            }
        }

      if (life->slots[i].phase >= ___SLOT_PHASE_INITIALIZED &&
          vm_word_load_acq (&life->slots[i].uncertain) == 0)
        {
          ___cleanup_pstate (ps);
          life->slots[i].phase = ___SLOT_PHASE_EMPTY;
        }
    }

  vm->mem.target_processor_count_ = initial;
  if (vm_word_load_acq (&life->resize_phase) != ___RESIZE_PHASE_RETAINED)
    vm_word_store_rel (&life->resize_phase, ___RESIZE_PHASE_IDLE);
}

#endif


___SCMOBJ ___vm_resize_pstate
   ___P((___processor_state ___ps,
         ___SCMOBJ thunk,
         ___WORD target_processor_count),
        (___ps,
         thunk,
         target_processor_count)
___processor_state ___ps;
___SCMOBJ thunk;
___WORD target_processor_count;)
{
  ___SCMOBJ err = ___FIX(___NO_ERR);

#ifndef ___SINGLE_THREADED_VMS

  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___vm_lifecycle *life = ___CAST(___vm_lifecycle*, ___vms->lifecycle);
  int id = ___PROCESSOR_ID(___ps, ___vms);
  int initial = vm_int_load_acq (&___vms->processor_count);
  int target;
  ___sync_op_struct sop;

  if (target_processor_count < 1)
    target_processor_count = 1;
  if (target_processor_count > ___MAX_PROCESSORS)
    target_processor_count = ___MAX_PROCESSORS;
  target = ___CAST(int, target_processor_count);

  if (id == 0)
    {
      if (life == NULL ||
          vm_word_load_acq (&life->resize_phase) == ___RESIZE_PHASE_RETAINED)
        {
          if (life != NULL)
            life->resize_result = ___FIX(___UNKNOWN_ERR);
        }
      else
        {
          life->resize_result = ___FIX(___NO_ERR);
          life->resize_first = initial;
          life->resize_target = target;
          ___vms->mem.target_processor_count_ = target;

          if (target > initial)
            vm_word_store_rel (&life->resize_phase, ___RESIZE_PHASE_PREPARING);

#ifdef ___ACTIVITY_LOG
          if (target > ___vms->actlog.max_processor_count)
            ___vms->actlog.max_processor_count = target;
#endif
        }
    }

  err = resize_decision (___ps,
                         id == 0
                           ? (life != NULL ? life->resize_result : ___FIX(___UNKNOWN_ERR))
                           : ___FIX(___NO_ERR),
                         ___RESIZE_CUT_BEGIN);
  if (err != ___FIX(___NO_ERR) || target == initial)
    return err;

  if (target > initial)
    {
      /*
       * Root-owned capacity check: prevents divergent GC entry across
       * processors if global msection counters change concurrently.
       */
      err = resize_decision (___ps,
                             id == 0 ? resize_capacity_vote (___vms, target - initial) : ___FIX(0),
                             ___RESIZE_CUT_CAPACITY_NEEDED);
      if (err != ___FIX(0) && err != ___FIX(1))
        {
          if (id == 0)
            {
              ___vms->mem.target_processor_count_ = initial;
              vm_word_store_rel (&life->resize_phase, ___RESIZE_PHASE_IDLE);
            }
          return err;
        }

      if (err == ___FIX(1))
        {
          ___BOOL overflow = ___garbage_collect_pstate (___ps, 0);
          err = resize_decision (___ps,
                                 id == 0
                                   ? (overflow ? ___FIX(___HEAP_OVERFLOW_ERR) : ___FIX(___NO_ERR))
                                   : ___FIX(___NO_ERR),
                                 ___RESIZE_CUT_CAPACITY_RESULT);
          if (err != ___FIX(___NO_ERR))
            {
              if (id == 0)
                {
                  ___vms->mem.target_processor_count_ = initial;
                  vm_word_store_rel (&life->resize_phase, ___RESIZE_PHASE_IDLE);
                }
              return err;
            }
        }

      if (id == 0)
        {
          int i;
          ___WORD gen;

          life->resize_result = ___FIX(___NO_ERR);

          for (i = initial; i < target; i++)
            {
              if (vm_word_load_acq (&life->slots[i].uncertain) != 0)
                {
                  life->resize_result = ___FIX(___UNKNOWN_ERR);
                  break;
                }
            }

          if (life->resize_result == ___FIX(___NO_ERR))
            {
              gen = vm_word_load_acq (&life->resize_generation) + 1;
              vm_word_store_rel (&life->resize_generation, gen);

              for (i = initial; i < target; i++)
                {
                  life->slots[i].phase = ___SLOT_PHASE_EMPTY;
                  vm_word_store_rel (&life->slots[i].launch_state, ___LAUNCH_PARKED);
                  vm_word_store_rel (&life->slots[i].generation, gen);
                }

              for (i = initial; i < target; i++)
                {
                  ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);
                  life->resize_result = ___setup_pstate (ps, ___vms);
                  if (life->resize_result != ___FIX(___NO_ERR))
                    break;
                  life->slots[i].phase = ___SLOT_PHASE_INITIALIZED;
                }

              if (life->resize_result == ___FIX(___NO_ERR))
                {
                  for (i = initial; i < target; i++)
                    {
                      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);
                      ___thread *t = &ps->os_thread;

                      t->start_fn = start_processor_execution;
                      t->data_ptr = ___CAST(void*, ps);
                      t->data_scmobj = thunk;

                      life->resize_result = ___thread_create (t);
                      if (life->resize_result != ___FIX(___NO_ERR))
                        break;
                      life->slots[i].phase = ___SLOT_PHASE_CREATED;
                    }
                }

              if (life->resize_result == ___FIX(___NO_ERR) &&
                  !vm_members_close (___vms))
                life->resize_result = ___FIX(___UNKNOWN_ERR);

              if (life->resize_result != ___FIX(___NO_ERR))
                rollback_resize (___vms, life, initial, target);
            }
          else
            {
              ___vms->mem.target_processor_count_ = initial;
              vm_word_store_rel (&life->resize_phase, ___RESIZE_PHASE_IDLE);
            }
        }

      err = resize_decision (___ps,
                             id == 0 ? life->resize_result : ___FIX(___NO_ERR),
                             ___RESIZE_CUT_PREPARED);
      if (err != ___FIX(___NO_ERR))
        return err;

      /*
       * Commit new processor_count synchronously across existing processors,
       * then release parked child threads and reopen the membership gate.
       */
      sop.op = (id == 0) ? OP_SET_PROCESSOR_COUNT : OP_NOOP;
      sop.arg[0] = ___CAST(___WORD, target);
      sop.arg[1] = 0;
      barrier_sync_op (___PSP &sop);

      if (id == 0)
        {
          vm_word_store_rel (&life->membership_epoch,
                             vm_word_load_acq (&life->membership_epoch) + 1);
          vm_word_store_rel (&life->resize_phase, ___RESIZE_PHASE_IDLE);
          vm_launch_publish (life, initial, target, ___LAUNCH_RUN);
          vm_members_open (___vms);
        }

      return ___FIX(___NO_ERR);
    }

  /*
   * Shrink transaction (target < initial):
   *   1. For online shrink (thunk != ___FAL), verify every retiring processor
   *      is quiescent so live Scheme threads and queued work are never killed.
   *   2. Close external interrupt readers before retiring processors.
   *   3. Unlink retiring processors from the VM's idle processor-deq while
   *      stopped at the barrier.
   */
  if (id == 0)
    {
      life->resize_result = ___FIX(___NO_ERR);
      if (thunk != ___FAL)
        {
          int i;
          for (i = target; i < initial; i++)
            {
              if (!processor_is_retireable (___PSTATE_FROM_PROCESSOR_ID(i, ___vms)))
                {
                  life->resize_result = ___FIX(___UNKNOWN_ERR);
                  break;
                }
            }
        }
    }

  err = resize_decision (___ps,
                         id == 0 ? life->resize_result : ___FIX(___NO_ERR),
                         ___RESIZE_CUT_RETIREABLE);
  if (err != ___FIX(___NO_ERR))
    {
      if (id == 0)
        ___vms->mem.target_processor_count_ = initial;
      return err;
    }

  if (id == 0)
    life->resize_result = vm_members_close (___vms)
                            ? ___FIX(___NO_ERR)
                            : ___FIX(___UNKNOWN_ERR);

  err = resize_decision (___ps,
                         id == 0 ? life->resize_result : ___FIX(___NO_ERR),
                         ___RESIZE_CUT_READERS_CLOSED);
  if (err != ___FIX(___NO_ERR))
    {
      if (id == 0)
        ___vms->mem.target_processor_count_ = initial;
      return err;
    }

  if (id == 0)
    {
      int i;
      ___processor_state p0 = ___PSTATE_FROM_PROCESSOR_ID(0, ___vms);
      for (i = target; i < initial; i++)
        {
          ___processor_state ps_i = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);
          unlink_retiring_processor_deq (ps_i);
          ___transfer_mem_pstate_on_shrink (p0, ps_i);
        }
    }

  sop.op = (id == 0) ? OP_SET_PROCESSOR_COUNT : OP_NOOP;
  sop.arg[0] = ___CAST(___WORD, target);
  sop.arg[1] = 0;
  barrier_sync_op (___PSP &sop);

  if (id >= target)
    {
      ___cleanup_pstate (___ps);
      ___thread_exit (); /* does not return */
    }

  if (id == 0)
    {
      int i;
      ___SCMOBJ join_err = ___FIX(___NO_ERR);

      for (i = initial - 1; i >= target; i--)
        {
          ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);

          if (___thread_join (&ps->os_thread) != ___FIX(___NO_ERR))
            {
              vm_word_store_rel (&life->slots[i].uncertain, 1);
              vm_word_store_rel (&life->resize_phase, ___RESIZE_PHASE_RETAINED);
              join_err = ___FIX(___UNKNOWN_ERR);
            }
          else
            {
              life->slots[i].phase = ___SLOT_PHASE_EMPTY;
            }
        }

      vm_word_store_rel (&life->membership_epoch,
                         vm_word_load_acq (&life->membership_epoch) + 1);
      vm_members_open (___vms);
      life->resize_result = join_err;
    }

  err = resize_decision (___ps,
                         id == 0 ? life->resize_result : ___FIX(___NO_ERR),
                         ___RESIZE_CUT_JOIN_CUSTODY);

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

  /* force processors to call service_sync_op */

  ___ACTLOG_BEGIN(on_all,_);

  ___raise_interrupt_vmstate (___vms, ___INTR_SYNC_OP);

  execute_sync_op_loop (___PSP sop_ptr, 1);

  ___ACTLOG_END();
}



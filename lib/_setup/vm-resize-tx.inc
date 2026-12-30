/*---------------------------------------------------------------------------*/

/*
 * Transactional Online VM Processor-Count Resize (grow and shrink).
 */

#ifndef ___SINGLE_THREADED_VMS

enum ___resize_cut
  {
    ___RESIZE_CUT_BEGIN = 1,
    ___RESIZE_CUT_CAPACITY_NEEDED = 2,
    ___RESIZE_CUT_CAPACITY_RESULT = 3,
    ___RESIZE_CUT_PREPARED = 4,
    ___RESIZE_CUT_RETIREABLE = 5,
    ___RESIZE_CUT_READERS_CLOSED = 6,
    ___RESIZE_CUT_JOIN_CUSTODY = 7,
    ___RESIZE_CUT_QUIESCE_MAJOR = 8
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

      ___GC_STORE_SLOT(ps, prev, &___FIELD(STRUCTURE, prev, ___PROCESSOR_DEQ_NEXT), next);
      ___GC_STORE_SLOT(ps, next, &___FIELD(STRUCTURE, next, ___PROCESSOR_DEQ_PREV), prev);
      ___GC_STORE_SLOT(ps, proc, &___FIELD(STRUCTURE, proc, ___PROCESSOR_DEQ_NEXT), proc);
      ___GC_STORE_SLOT(ps, proc, &___FIELD(STRUCTURE, proc, ___PROCESSOR_DEQ_PREV), proc);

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

  if (___GC_ATOMIC_LOAD_ACQUIRE(&vm->mem.major_phase_) != ___GC_MAJOR_IDLE)
    return ___FIX(1);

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
       * account for newly released child threads joining execute_sync_op_loop,
       * then release parked child threads and reopen the membership gate.
       */
      sop.op = (id == 0) ? OP_SET_PROCESSOR_COUNT : OP_NOOP;
      sop.arg[0] = ___CAST(___WORD, target);
      sop.arg[1] = 0;
      barrier_sync_op (___PSP &sop);

      if (id == 0)
        {
          int i;
          SYNC_PART_LOCK (life);
          for (i = initial; i < target; i++)
            {
              life->sync_active[i] = 1;
              life->sync_active_rank[i] = i;
              SYNC_PARKED_STORE (life, i, 0);
            }
          life->sync_active_count = target;
          life->sync_active_remaining += (target - initial);
          SYNC_PART_UNLOCK (life);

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

  /* Quiesce any active concurrent Major/Sweep cycle to ___GC_MAJOR_IDLE before
   * retiring processors so shrinking to 1 core never leaves SATB armed or
   * stale major_sweep_still_limit_ > processor_count.
   *
   * During VM teardown (___GSTATE->setup_state == 2, called from ___cleanup()
   * after ___run() has already unwound), processor GVM registers/frames are no
   * longer at a valid Scheme safepoint and the heap is about to be freed;
   * disarm SATB/major phase directly instead of tracing unwound registers. */
  err = resize_decision (___ps,
                         id == 0
                           ? (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_IDLE
                                ? (___GSTATE->setup_state == 2 ? ___FIX(2) : ___FIX(1))
                                : ___FIX(0))
                           : ___FIX(0),
                         ___RESIZE_CUT_QUIESCE_MAJOR);
  if (err == ___FIX(1))
    (void)___garbage_collect_pstate (___ps, 0);
  else if (err == ___FIX(2))
    {
      ___ps->mem.satb_active_ = 0;
      ___WORD_STORE_RELEASE(&___ps->mem.satb_idx_, 0);
      ___WORD_STORE_RELEASE(&___ps->mem.satb_overflow_, 0);
      ___ps->mem.major_mark_local_idx_ = 0;
      if (id == 0)
        {
          ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_limit_, 0);
          ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_limit_, 0);
          ___GC_ATOMIC_STORE_RELEASE (&___vms->mem.major_phase_, ___GC_MAJOR_IDLE);
        }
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
          if (ps_i->os_thread.data_scmobj != ___FAL)
            {
              ___kill_sfun_stack_marker (ps_i->os_thread.data_scmobj);
              ps_i->os_thread.data_scmobj = ___FAL;
            }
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

      /* Retiring processors exit directly without calling sync_op_leave. */
      SYNC_PART_LOCK (life);
      for (i = target; i < initial; i++)
        {
          life->sync_active[i] = 0;
          life->sync_active_rank[i] = -1;
          SYNC_PARKED_STORE (life, i, 0);
        }
      life->sync_active_count = target;
      life->sync_active_remaining -= (initial - target);
      SYNC_PART_UNLOCK (life);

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

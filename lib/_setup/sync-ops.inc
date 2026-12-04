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

#define SYNC_WAITING -1

#define SYNC_INIT_MSG(var) ((var) = SYNC_WAITING) /* exclusive construction */
#define SYNC_ACK_MSG(var) ___WORD_STORE_RELEASE(&(var),SYNC_WAITING)

#if defined(___GC_HAVE_DARWIN_FUTEX) || defined(___GC_HAVE_LINUX_FUTEX)
#define SYNC_GET_MSG_SPIN_TIMEOUT_DEDICATED     4096
#define SYNC_GET_MSG_SPIN_TIMEOUT_OVERSUB       256
#define SYNC_NOOP_BARRIER_SPIN_DEDICATED        1024
#define SYNC_NOOP_BARRIER_SPIN_OVERSUB          256
#define SYNC_IS_OVERSUBSCRIBED(vms, nproc) \
  ((nproc) > ((vms)->mem.host_cpu_count_))
#define SYNC_GET_MSG_SPIN_TIMEOUT_FOR(vms, nproc) \
  ___CAST(int, ___conc_sync_spin_budget( \
    SYNC_GET_MSG_SPIN_TIMEOUT_DEDICATED, \
    SYNC_GET_MSG_SPIN_TIMEOUT_OVERSUB, \
    (nproc), \
    (vms)->mem.host_cpu_count_, \
    ___conc_unpack_barrier_thr( \
      ___CAST(uint64_t, ___CAST(___UWORD, \
        ___WORD_LOAD_RELAXED(&(vms)->mem.yield_os_hint_threshold_))))))
#define SYNC_NOOP_BARRIER_SPIN_FOR(vms, nproc) \
  ___CAST(int, ___conc_sync_spin_budget( \
    SYNC_NOOP_BARRIER_SPIN_DEDICATED, \
    SYNC_NOOP_BARRIER_SPIN_OVERSUB, \
    (nproc), \
    (vms)->mem.host_cpu_count_, \
    ___conc_unpack_barrier_thr( \
      ___CAST(uint64_t, ___CAST(___UWORD, \
        ___WORD_LOAD_RELAXED(&(vms)->mem.yield_os_hint_threshold_))))))

#define SYNC_GET_MSG(var, field, nproc) \
do { \
     int spin_timeout = SYNC_GET_MSG_SPIN_TIMEOUT_FOR(___vms, nproc); \
     int loops_left = spin_timeout; \
     while (((var) = ___WORD_LOAD_ACQUIRE(&(field))) == SYNC_WAITING) \
       { \
         ___DEV_RESTORE_INSIDE_BARRIER() \
         WASTE_TIME(); \
         if (--loops_left == 0) \
           { \
             ___VOLATILE uint32_t *seq_p = ___CAST(___VOLATILE uint32_t*, &___ps->sync_futex_seq); \
             ___VOLATILE uint32_t *wt_p = ___CAST(___VOLATILE uint32_t*, &___ps->sync_futex_waiters); \
             uint32_t seq = __atomic_load_n(seq_p, __ATOMIC_ACQUIRE); \
             loops_left = spin_timeout; \
             (void)__atomic_fetch_add(wt_p, 1u, __ATOMIC_SEQ_CST); \
             if (((var) = __atomic_load_n(&(field), __ATOMIC_SEQ_CST)) == SYNC_WAITING) \
               ___gc_futex_wait_u32(seq_p, seq); \
             (void)__atomic_fetch_sub(wt_p, 1u, __ATOMIC_RELAXED); \
             if ((var) != SYNC_WAITING) \
               break; \
           } \
       } \
   } while (0)

#define SYNC_GET_MSG_SPIN_MARK(var, field, allow_spin_mark, nproc) \
do { \
     int spin_timeout = SYNC_GET_MSG_SPIN_TIMEOUT_FOR(___vms, nproc); \
     int loops_left = spin_timeout; \
     int spin_slices_left = 4; \
     while (((var) = ___WORD_LOAD_ACQUIRE(&(field))) == SYNC_WAITING) \
       { \
         ___DEV_RESTORE_INSIDE_BARRIER() \
         if ((allow_spin_mark) && spin_slices_left > 0 && \
             ___gc_major_mark_stw_spin_slice(___ps)) \
           { \
             spin_slices_left--; \
             continue; \
           } \
         WASTE_TIME(); \
         if (--loops_left == 0) \
           { \
             ___VOLATILE uint32_t *seq_p = ___CAST(___VOLATILE uint32_t*, &___ps->sync_futex_seq); \
             ___VOLATILE uint32_t *wt_p = ___CAST(___VOLATILE uint32_t*, &___ps->sync_futex_waiters); \
             uint32_t seq = __atomic_load_n(seq_p, __ATOMIC_ACQUIRE); \
             loops_left = spin_timeout; \
             (void)__atomic_fetch_add(wt_p, 1u, __ATOMIC_SEQ_CST); \
             if (((var) = __atomic_load_n(&(field), __ATOMIC_SEQ_CST)) == SYNC_WAITING) \
               ___gc_futex_wait_u32(seq_p, seq); \
             (void)__atomic_fetch_sub(wt_p, 1u, __ATOMIC_RELAXED); \
             if ((var) != SYNC_WAITING) \
               break; \
           } \
       } \
   } while (0)

/* Zero-RMW Dekker tree message publication: seq_cst store of message followed
 * by seq_cst load of waiter count avoids unconditional atomic RMW on
 * sync_futex_seq while all peers are actively spinning, preserving exact
 * lost-wakeup impossibility when any peer enters the futex sleep path. */
#define SYNC_SEND_MSG(ps,field,val) \
do { \
     ___VOLATILE uint32_t *wt_p = ___CAST(___VOLATILE uint32_t*, &ps->sync_futex_waiters); \
     __atomic_store_n(&ps->field, (val), __ATOMIC_SEQ_CST); \
     if (___EXPECT_FALSE(__atomic_load_n(wt_p, __ATOMIC_SEQ_CST) != 0u)) \
       { \
         ___VOLATILE uint32_t *seq_p = ___CAST(___VOLATILE uint32_t*, &ps->sync_futex_seq); \
         (void)__atomic_fetch_add(seq_p, 1u, __ATOMIC_ACQ_REL); \
         ___gc_futex_wake_all_u32(seq_p); \
       } \
   } while (0)
#else
#define SYNC_GET_MSG_SPIN_TIMEOUT 8000
#define SYNC_NOOP_BARRIER_SPIN_FOR(vms, nproc) \
  (((nproc) <= ((vms)->mem.host_cpu_count_)) ? 1024 : 256)

#define SYNC_GET_MSG(var, field, nproc) \
do { \
     int loops_left = SYNC_GET_MSG_SPIN_TIMEOUT; \
     (void)(nproc); \
     while (((var) = ___WORD_LOAD_ACQUIRE(&(field))) == SYNC_WAITING) \
       { \
         ___DEV_RESTORE_INSIDE_BARRIER() \
         WASTE_TIME(); \
         if (--loops_left == 0) \
           { \
             loops_left = SYNC_GET_MSG_SPIN_TIMEOUT; \
             ___MUTEX_LOCK(___ps->sync_mut); \
             ___WORD_STORE_RELEASE(&___ps->sync_waiters, 1); \
             ___SHARED_MEMORY_BARRIER(); \
             if (((var) = ___WORD_LOAD_ACQUIRE(&(field))) == SYNC_WAITING) \
               ___sync_wait (___ps); \
             ___WORD_STORE_RELEASE(&___ps->sync_waiters, 0); \
             ___MUTEX_UNLOCK(___ps->sync_mut); \
             if ((var) != SYNC_WAITING) \
               break; \
           } \
       } \
   } while (0)

/* Opportunistic STW entry spin-wait concurrent major marking.
 * Used exclusively during upward tree reduction on STW entry (first_iter != 0),
 * strictly BEFORE upward SYNC_SEND_MSG release publication. */
#define SYNC_GET_MSG_SPIN_MARK(var, field, allow_spin_mark, nproc) \
do { \
     int loops_left = SYNC_GET_MSG_SPIN_TIMEOUT; \
     int spin_slices_left = 4; \
     (void)(nproc); \
     while (((var) = ___WORD_LOAD_ACQUIRE(&(field))) == SYNC_WAITING) \
       { \
         ___DEV_RESTORE_INSIDE_BARRIER() \
         if ((allow_spin_mark) && spin_slices_left > 0 && \
             ___gc_major_mark_stw_spin_slice(___ps)) \
           { \
             spin_slices_left--; \
             continue; \
           } \
         WASTE_TIME(); \
         if (--loops_left == 0) \
           { \
             loops_left = SYNC_GET_MSG_SPIN_TIMEOUT; \
             ___MUTEX_LOCK(___ps->sync_mut); \
             ___WORD_STORE_RELEASE(&___ps->sync_waiters, 1); \
             ___SHARED_MEMORY_BARRIER(); \
             if (((var) = ___WORD_LOAD_ACQUIRE(&(field))) == SYNC_WAITING) \
               ___sync_wait (___ps); \
             ___WORD_STORE_RELEASE(&___ps->sync_waiters, 0); \
             ___MUTEX_UNLOCK(___ps->sync_mut); \
             if ((var) != SYNC_WAITING) \
               break; \
           } \
       } \
   } while (0)

#define SYNC_SEND_MSG(ps,field,val) \
do { \
     ___WORD_STORE_RELEASE(&ps->field,val); \
     ___SHARED_MEMORY_BARRIER(); \
     if (___WORD_LOAD_ACQUIRE(&ps->sync_waiters) != 0) \
       { \
         ___MUTEX_LOCK(ps->sync_mut); \
         ___MUTEX_UNLOCK(ps->sync_mut); \
         ___CONDVAR_SIGNAL(ps->sync_cv); \
       } \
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

#define SYNC_OP_IDLE     0
#define SYNC_OP_RUNNING  1
#define SYNC_OP_DRAINING 2

int ___sync_coordinator_id
   ___P((___virtual_machine_state vm),
        (vm)
___virtual_machine_state vm;)
{
#ifndef ___SINGLE_THREADED_VMS
  if (vm != 0 && vm->lifecycle != 0 && vm->lifecycle->sync_op_state != SYNC_OP_IDLE)
    return vm->lifecycle->sync_coord_id;
#endif
  return 0;
}

int ___sync_processor_active
   ___P((___virtual_machine_state vm,
         int id),
        (vm,
         id)
___virtual_machine_state vm;
int id;)
{
#ifndef ___SINGLE_THREADED_VMS
  if (vm != 0 && vm->lifecycle != 0 && vm->lifecycle->sync_op_state != SYNC_OP_IDLE &&
      id >= 0 && id < vm->lifecycle->slot_capacity)
    return vm->lifecycle->sync_active[id] != 0;
#endif
  return 1;
}

#ifndef ___SINGLE_THREADED_VMS
#if defined(__ATOMIC_ACQ_REL) && defined(__ATOMIC_ACQUIRE) && defined(__ATOMIC_RELEASE)
#define SYNC_PART_LOCK(life)      ___gc_futex_mutex_lock(&(life)->sync_part_lock_u32)
#define SYNC_PART_UNLOCK(life)    ___gc_futex_mutex_unlock(&(life)->sync_part_lock_u32)
#define SYNC_PART_WAIT(life)      ___gc_futex_cond_wait(&(life)->sync_part_cv_seq_u32, &(life)->sync_part_lock_u32)
#define SYNC_PART_BUMP(life)      ___gc_futex_cond_bump_locked(&(life)->sync_part_cv_seq_u32)
#define SYNC_PART_WAKE(life, pv)  ___gc_futex_cond_wake_all_unlocked(&(life)->sync_part_cv_seq_u32, (pv))
#define SYNC_BAR_LOCK(life)       ___gc_futex_mutex_lock(&(life)->sync_bar_lock_u32)
#define SYNC_BAR_UNLOCK(life)     ___gc_futex_mutex_unlock(&(life)->sync_bar_lock_u32)

static inline int sync_ffi_gate_try_enter(___vm_lifecycle *life)
{
  uint32_t g = __atomic_load_n(&life->sync_ffi_gate_u32, __ATOMIC_RELAXED);
  for (;;)
    {
      if (g & 1u)
        return 0;
      if (__atomic_compare_exchange_n(&life->sync_ffi_gate_u32, &g, g + 2u, 1,
                                      __ATOMIC_ACQUIRE, __ATOMIC_RELAXED))
        return 1;
    }
}

static inline void sync_ffi_gate_leave(___vm_lifecycle *life)
{
  uint32_t prev = __atomic_fetch_sub(&life->sync_ffi_gate_u32, 2u, __ATOMIC_RELEASE);
  if (___EXPECT_FALSE(prev == 3u))
    ___gc_futex_wake_all_u32(&life->sync_ffi_gate_u32);
}

static inline void sync_ffi_gate_lock_and_drain(___vm_lifecycle *life)
{
  uint32_t g = __atomic_fetch_or(&life->sync_ffi_gate_u32, 1u, __ATOMIC_ACQ_REL);
  if (___EXPECT_FALSE((g & ~1u) != 0u))
    {
      unsigned int spins = 0u;
      while (((g = __atomic_load_n(&life->sync_ffi_gate_u32, __ATOMIC_ACQUIRE)) & ~1u) != 0u)
        {
          if (spins < 128u)
            {
              ___CPU_RELAX();
              spins++;
            }
          else
            ___gc_futex_wait_u32(&life->sync_ffi_gate_u32, g);
        }
    }
}

static inline void sync_ffi_gate_unlock(___vm_lifecycle *life)
{
  __atomic_fetch_and(&life->sync_ffi_gate_u32, ~1u, __ATOMIC_RELEASE);
}

#define SYNC_PARKED_LOAD(life, idx)       __atomic_load_n(&(life)->sync_parked[(idx)], __ATOMIC_ACQUIRE)
#define SYNC_PARKED_STORE(life, idx, val) __atomic_store_n(&(life)->sync_parked[(idx)], (unsigned char)(val), __ATOMIC_RELEASE)
#define SYNC_PARKED_COUNT_LOAD(life)      __atomic_load_n(&(life)->sync_parked_count, __ATOMIC_ACQUIRE)
#define SYNC_PARKED_COUNT_INC(life)       ((void)__atomic_fetch_add(&(life)->sync_parked_count, 1, __ATOMIC_ACQ_REL))
#define SYNC_PARKED_COUNT_DEC(life)       ((void)__atomic_fetch_sub(&(life)->sync_parked_count, 1, __ATOMIC_ACQ_REL))
#else
#define SYNC_PART_LOCK(life)      ___MUTEX_LOCK((life)->sync_part_mut)
#define SYNC_PART_UNLOCK(life)    ___MUTEX_UNLOCK((life)->sync_part_mut)
#define SYNC_PART_WAIT(life)      ___CONDVAR_WAIT((life)->sync_part_cv, (life)->sync_part_mut)
#define SYNC_PART_BUMP(life)      (___CONDVAR_BROADCAST((life)->sync_part_cv), 0u)
#define SYNC_PART_WAKE(life, pv)  ((void)(life), (void)(pv))
#define SYNC_BAR_LOCK(life)       ___MUTEX_LOCK((life)->sync_part_mut)
#define SYNC_BAR_UNLOCK(life)     ___MUTEX_UNLOCK((life)->sync_part_mut)
#define sync_ffi_gate_try_enter(life)      ((void)(life), 0)
#define sync_ffi_gate_leave(life)          ((void)(life))
#define sync_ffi_gate_lock_and_drain(life) ((void)(life))
#define sync_ffi_gate_unlock(life)         ((void)(life))
#define SYNC_PARKED_LOAD(life, idx)       ((life)->sync_parked[(idx)])
#define SYNC_PARKED_STORE(life, idx, val) ((life)->sync_parked[(idx)] = (unsigned char)(val))
#define SYNC_PARKED_COUNT_LOAD(life)      ((life)->sync_parked_count)
#define SYNC_PARKED_COUNT_INC(life)       ((life)->sync_parked_count++)
#define SYNC_PARKED_COUNT_DEC(life)       ((life)->sync_parked_count--)
#endif

static int barrier_child_answers(___virtual_machine_state vms, int id)
{
  ___vm_lifecycle *life;
  life = vms->lifecycle;
  if (!life || id <= 0 || id >= life->slot_capacity) return 0;
  return ___WORD_LOAD_ACQUIRE(&life->launches[id].native_live) != 0;
}

static void sync_op_leave(___virtual_machine_state ___vms)
{
  ___vm_lifecycle *life = ___vms ? ___vms->lifecycle : 0;
  uint32_t wake_prev = 0u;
  if (!life) return;
  SYNC_PART_LOCK(life);
  if (life->sync_op_state == SYNC_OP_RUNNING)
    {
      life->sync_op_state = SYNC_OP_DRAINING;
      __atomic_store_n(&life->sync_op_state_u32, SYNC_OP_DRAINING, __ATOMIC_RELEASE);
    }
  if (life->sync_active_remaining > 0)
    life->sync_active_remaining--;
  if (life->sync_active_remaining == 0)
    {
      life->sync_op_state = SYNC_OP_IDLE;
      __atomic_store_n(&life->sync_op_state_u32, SYNC_OP_IDLE, __ATOMIC_RELEASE);
      ___WORD_STORE_RELEASE(&life->sync_use_active_barrier, 0);
      if (life->sync_block_new_parks == 0)
        sync_ffi_gate_unlock(life);
      wake_prev = SYNC_PART_BUMP(life);
    }
  SYNC_PART_UNLOCK(life);
  SYNC_PART_WAKE(life, wake_prev);
}

static void raise_sync_op_interrupt_targets(___virtual_machine_state ___vms,
                                            const unsigned char *targets,
                                            int n)
{
  int i;
  if (!___vms->lifecycle) return;
  if (!___lifecycle_members_begin(___vms))
    {
      ___lifecycle_interrupt_pending(___vms, ___INTR_SYNC_OP);
      return;
    }
  for (i = n - 1; i >= 0; i--)
    if (targets[i])
      raise_interrupt_pstate_open(___PSTATE_FROM_PROCESSOR_ID(i, ___vms), ___INTR_SYNC_OP);
  ___lifecycle_members_end(___vms);
}
#endif

___HIDDEN int barrier_sync_op_ex
   ___P((___PSD
         ___sync_op_struct *sop_ptr,
         int allow_spin_mark),
        (___PSV
         sop_ptr,
         allow_spin_mark)
___PSDKR
___sync_op_struct *sop_ptr;
int allow_spin_mark;)
{
#ifdef ___SINGLE_THREADED_VMS

  (void)allow_spin_mark;
  return 0;

#else

  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int id = ___PROCESSOR_ID(___ps, ___vms); /* id of this processor */
  int child_id1 = id*2+1;          /* id of child 1 */
  int child_id2 = id*2+2;          /* id of child 2 */
  int n = ___vms->processor_count; /* processor count */
  ___sync_op_struct sop = *sop_ptr;
  int sid = id;

  /* When one or more processors are parked in blocking FFI, synchronize only
   * across the snapshotted active subset using a double-buffered sense-reversing
   * adaptive-spin + OS futex barrier (zero overhead when sync_parked_count == 0). */
  if (___vms->lifecycle != 0 &&
      ___WORD_LOAD_ACQUIRE(&___vms->lifecycle->sync_use_active_barrier) != 0)
    {
      ___vm_lifecycle *life = ___vms->lifecycle;
      uint32_t my_gen;
      unsigned int slot;

      SYNC_BAR_LOCK(life);
      my_gen = __atomic_load_n(&life->sync_bar_gen, __ATOMIC_RELAXED) >> 1;
      slot = my_gen & 1u;
      if (life->sync_bar_arrived == 0)
        {
          life->sync_bar_sop = sop;
          life->sync_bar_winner = sid;
        }
      else
        {
          ___sync_op_struct *cur = &life->sync_bar_sop;
          if (sop.op < cur->op)
            {
              *cur = sop;
              life->sync_bar_winner = sid;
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
                  if (sid < life->sync_bar_winner)
                    life->sync_bar_winner = sid;
                }
              else if (sid < life->sync_bar_winner)
                {
                  *cur = sop;
                  life->sync_bar_winner = sid;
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
          old_word = __atomic_exchange_n(&life->sync_bar_gen, next_word, __ATOMIC_ACQ_REL);
          SYNC_BAR_UNLOCK(life);
          if (old_word & 1u)
            ___gc_futex_wake_all_u32(&life->sync_bar_gen);
        }
      else
        {
          unsigned int spins = 0;
          int active_cnt = life->sync_active_count;
          unsigned int barrier_thr = ___conc_unpack_barrier_thr(
            ___CAST(uint64_t, ___CAST(___UWORD,
              ___WORD_LOAD_RELAXED(&___vms->mem.yield_os_hint_threshold_))));
          unsigned int spin_limit = ___conc_sync_spin_budget(
            2048u, 256u, active_cnt, ___vms->mem.host_cpu_count_, barrier_thr);
          uint32_t expected_base = my_gen << 1;
          uint32_t waiter_word = expected_base | 1u;
          SYNC_BAR_UNLOCK(life);
          while ((__atomic_load_n(&life->sync_bar_gen, __ATOMIC_ACQUIRE) >> 1) == my_gen)
            {
              if (spins < spin_limit)
                {
                  ___CPU_RELAX();
                  spins++;
                }
              else
                {
                  uint32_t expected = expected_base;
                  if (__atomic_compare_exchange_n(&life->sync_bar_gen,
                                                  &expected,
                                                  waiter_word,
                                                  0,
                                                  __ATOMIC_ACQ_REL,
                                                  __ATOMIC_ACQUIRE) ||
                      expected == waiter_word)
                    {
                      while (__atomic_load_n(&life->sync_bar_gen, __ATOMIC_ACQUIRE) == waiter_word)
                        ___gc_futex_wait_u32(&life->sync_bar_gen, waiter_word);
                    }
                  break;
                }
            }
        }
      *sop_ptr = life->sync_bar_out_sop[slot];
      sid = life->sync_bar_out_winner[slot];
      return sid;
    }

  /* A tree edge is SPSC for one admitted population incarnation. The
   * receiver copies the payload before ACK. The next reverse-direction tree
   * message acknowledges consumption before this edge is reused; ACK alone
   * does not grant another send. No extra polling or wait bound is added.
   */

  /*
   * This function performs a barrier synchronization by imposing a
   * tree structure on the set of processors in this Gambit VM.
   */

  /*
   * Check operations from children processors and self to
   * determine the highest priority operation.
   */

  if (child_id1 < n && barrier_child_answers(___vms, child_id1))
    {
      int sid1;
      ___sync_op_struct sop1;

      SYNC_GET_MSG_SPIN_MARK(sid1, ___ps->sync_id1, allow_spin_mark, n);
      sop1 = ___ps->sync_op1;
      SYNC_ACK_MSG(___ps->sync_id1);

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

      if (child_id2 < n && barrier_child_answers(___vms, child_id2))
        {
          int sid2;
          ___sync_op_struct sop2;

          SYNC_GET_MSG_SPIN_MARK(sid2, ___ps->sync_id2, allow_spin_mark, n);
          sop2 = ___ps->sync_op2;
          SYNC_ACK_MSG(___ps->sync_id2);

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
        {
          if (___vms->lifecycle != 0)
            {
              ___vm_lifecycle *r=___vms->lifecycle;
              int old_n = ___vms->processor_count;
              int new_n = sop.arg[0];
              int k;
              SYNC_PART_LOCK(r);
              if (new_n > old_n) {
                for (k = old_n; k < new_n; k++) {
                  r->sync_active[k] = 1;
                  SYNC_PARKED_STORE(r, k, 0);
                }
                r->sync_active_remaining += (new_n - old_n);
              } else if (new_n < old_n) {
                for (k = new_n; k < old_n; k++) {
                  r->sync_active[k] = 0;
                  SYNC_PARKED_STORE(r, k, 0);
                }
                r->sync_active_remaining -= (old_n - new_n);
              }
              r->sync_active_count = new_n;
              SYNC_PART_UNLOCK(r);
              ___MUTEX_LOCK(r->gate);
              ___vms->processor_count = new_n;
              {
                unsigned int init_thr = (new_n <= ___vms->mem.host_cpu_count_) ? 256u : 32u;
                ___WORD_STORE_RELEASE(
                  &___vms->mem.yield_os_hint_threshold_,
                  ___CAST(___WORD, ___conc_pack_dual_thr(init_thr, init_thr)));
              }
              ++r->membership_epoch;
              if (r->resize_phase==___RESIZE_PREPARING) {
                int i;
                for(i=r->first;i<r->target;i++)r->launches[i].entry=___LAUNCH_RUN;
                r->resize_phase=___RESIZE_RUN;___CONDVAR_BROADCAST(r->changed);
              }
              ___MUTEX_UNLOCK(r->gate);
              ___lifecycle_members_open(___vms);
            }
          else
            {
              ___vms->processor_count = sop.arg[0];
              {
                unsigned int init_thr = (sop.arg[0] <= ___vms->mem.host_cpu_count_) ? 256u : 32u;
                ___WORD_STORE_RELEASE(
                  &___vms->mem.yield_os_hint_threshold_,
                  ___CAST(___WORD, ___conc_pack_dual_thr(init_thr, init_thr)));
              }
            }
        }
    }
  else
    {
      ___processor_state parent = ___PSTATE_FROM_PROCESSOR_ID((id-1)>>1,___vms);

      if (id & 1)
        {
          parent->sync_op1 = sop;
          SYNC_SEND_MSG(parent, sync_id1, sid);
        }
      else
        {
          parent->sync_op2 = sop;
          SYNC_SEND_MSG(parent, sync_id2, sid);
        }

      /*
       * Wait for parent to reply with winning operation.
       */

      SYNC_GET_MSG(sid, ___ps->sync_id0, n);
      sop = ___ps->sync_op0;
      SYNC_ACK_MSG(___ps->sync_id0);
    }

  /*
   * Propagate winning operation to children processors.
   */

  if (child_id1 < n && barrier_child_answers(___vms, child_id1))
    {
      ___processor_state child1 = ___PSTATE_FROM_PROCESSOR_ID(child_id1,___vms);

      child1->sync_op0 = sop;
      SYNC_SEND_MSG(child1, sync_id0, sid);

      if (child_id2 < n && barrier_child_answers(___vms, child_id2))
        {
          ___processor_state child2 = ___PSTATE_FROM_PROCESSOR_ID(child_id2,___vms);

          child2->sync_op0 = sop;
          SYNC_SEND_MSG(child2, sync_id0, sid);
        }
    }

  /*
   * Return winning operation and id of originating processor.
   */

  *sop_ptr = sop;

  return sid;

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
  return barrier_sync_op_ex(___PSP sop_ptr, 0);
}


#if !defined(___SINGLE_THREADED_VMS) && defined(__ATOMIC_ACQ_REL) && defined(__ATOMIC_ACQUIRE) && defined(__ATOMIC_RELEASE)
#if defined(__GNUC__)
static __attribute__((noinline, cold)) void barrier_noop_park_cold
#else
static void barrier_noop_park_cold
#endif
   (___virtual_machine_state ___vms,
    ___vm_lifecycle *life,
    uint32_t expected_base,
    uint32_t waiter_word,
    int target)
{
  uint32_t expected = expected_base;
  int is_first_waiter = __atomic_compare_exchange_n(&life->fast_bar_gen,
                                                    &expected,
                                                    waiter_word,
                                                    0,
                                                    __ATOMIC_ACQ_REL,
                                                    __ATOMIC_ACQUIRE);
  if (is_first_waiter || expected == waiter_word)
    {
      if (is_first_waiter)
        {
          ___U64 park_t0 = ___time_get_monotonic_ns();
          while (__atomic_load_n(&life->fast_bar_gen, __ATOMIC_ACQUIRE) == waiter_word)
            ___gc_futex_wait_u32(&life->fast_bar_gen, waiter_word);
          {
            ___U64 park_t1 = ___time_get_monotonic_ns();
            uint64_t wait_dt = (park_t1 >= park_t0)
              ? ___CAST(uint64_t, park_t1 - park_t0) : UINT64_C(0);
            ___WORD raw_cur = ___WORD_LOAD_RELAXED(&___vms->mem.yield_os_hint_threshold_);
            unsigned int cur_bthr = ___conc_unpack_barrier_thr(
              ___CAST(uint64_t, ___CAST(___UWORD, raw_cur)));
            unsigned int nxt_bthr = ___conc_barrier_adapt_on_park_v2(
              cur_bthr, wait_dt, target, ___vms->mem.host_cpu_count_, 1);
            if (___EXPECT_FALSE(nxt_bthr != cur_bthr))
              {
                int cas_try;
                for (cas_try = 0; cas_try < 4; cas_try++)
                  {
                    ___WORD raw_nxt = ___CAST(___WORD,
                      ___conc_replace_barrier_thr(
                        ___CAST(uint64_t, ___CAST(___UWORD, raw_cur)),
                        nxt_bthr));
                    if (__atomic_compare_exchange_n(
                          &___vms->mem.yield_os_hint_threshold_,
                          &raw_cur, raw_nxt, 0,
                          __ATOMIC_RELAXED, __ATOMIC_RELAXED))
                      break;
                  }
              }
          }
        }
      else
        {
          while (__atomic_load_n(&life->fast_bar_gen, __ATOMIC_ACQUIRE) == waiter_word)
            ___gc_futex_wait_u32(&life->fast_bar_gen, waiter_word);
        }
    }
}
#endif


void barrier_sync_noop
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
#ifndef ___SINGLE_THREADED_VMS

  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);

#if defined(__ATOMIC_ACQ_REL) && defined(__ATOMIC_ACQUIRE) && defined(__ATOMIC_RELEASE)
  if (___vms != 0 && ___vms->lifecycle != 0)
    {
      ___vm_lifecycle *life = ___vms->lifecycle;
      int target = life->sync_active_count;
      if (target == 1)
        return;
      if (target > 1)
        {
          uint32_t my_gen = __atomic_load_n(&life->fast_bar_gen, __ATOMIC_RELAXED) >> 1;
          ___WORD arrived = __atomic_add_fetch(&life->fast_bar_arrived, 1, __ATOMIC_ACQ_REL);
          if (arrived == target)
            {
              uint32_t next_word = (my_gen + 1u) << 1;
              uint32_t old_word;
              __atomic_store_n(&life->fast_bar_arrived, 0, __ATOMIC_RELAXED);
              old_word = __atomic_exchange_n(&life->fast_bar_gen, next_word, __ATOMIC_ACQ_REL);
              if (old_word & 1u)
                ___gc_futex_wake_all_u32(&life->fast_bar_gen);
              else
                {
                  ___WORD raw_cur = ___WORD_LOAD_RELAXED(&___vms->mem.yield_os_hint_threshold_);
                  unsigned int cur_bthr = ___conc_unpack_barrier_thr(
                    ___CAST(uint64_t, ___CAST(___UWORD, raw_cur)));
                  unsigned int nxt_bthr = ___conc_barrier_recover_on_clean(
                    cur_bthr, target, ___vms->mem.host_cpu_count_);
                  if (___EXPECT_FALSE(nxt_bthr != cur_bthr))
                    {
                      ___WORD raw_nxt = ___CAST(___WORD,
                        ___conc_replace_barrier_thr(
                          ___CAST(uint64_t, ___CAST(___UWORD, raw_cur)),
                          nxt_bthr));
                      (void)__atomic_compare_exchange_n(
                        &___vms->mem.yield_os_hint_threshold_,
                        &raw_cur, raw_nxt, 0,
                        __ATOMIC_RELAXED, __ATOMIC_RELAXED);
                    }
                }
            }
          else
            {
              int spins = 0;
              int spin_limit = SYNC_NOOP_BARRIER_SPIN_FOR(___vms, target);
              uint32_t expected_base = my_gen << 1;
              uint32_t waiter_word = expected_base | 1u;
              while ((__atomic_load_n(&life->fast_bar_gen, __ATOMIC_ACQUIRE) >> 1) == my_gen)
                {
                  if (spins < spin_limit)
                    {
                      ___CPU_RELAX();
                      spins++;
                    }
                  else
                    {
                      barrier_noop_park_cold(___vms, life, expected_base, waiter_word, target);
                      break;
                    }
                }
            }
          return;
        }
    }
#endif

  {
    ___sync_op_struct sop = {0,{0,0}};

    sop.op = OP_NOOP;
    barrier_sync_op (___PSP &sop);
  }

#endif
}


___SCMOBJ ___setup_pstate
   ___P((___processor_state ___ps,
         ___virtual_machine_state ___vms),
        ());


___BOOL ___cleanup_pstate
   ___P((___processor_state ___ps),
        ());


static ___SCMOBJ run_startup_root(___processor_state,void*,const ___SCMOBJ*);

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


#ifndef ___SINGLE_THREADED_VMS
void ___run_and_throw_error_on_processor_0
   ___P((___PSD
         void *root, const ___SCMOBJ *cell),
        (___PSV
         root, cell)
___PSDKR
void *root;
const ___SCMOBJ *cell;)
{
  ___PSGET
  ___SCMOBJ ___err;
  ___sync_op_struct sop = {0,{0,0}};

  /*
   * Start the processor's execution by a call to thunk.  This call
   * will return when the processor's execution terminates, typically
   * when the Gambit VM terminates normally or with an error.
   */

  ___err = run_startup_root (___ps, root, cell);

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


___HIDDEN void start_processor_execution(___thread *self)
{
  ___resize_launch *launch=___CAST(___resize_launch*,self->data_ptr);
  ___virtual_machine_state vm=launch->vm;
  ___vm_lifecycle *r=vm->lifecycle;
  ___processor_state ___ps;
  void *root; const ___SCMOBJ *cell;
  ___sync_op_struct sop = {0,{0,0}};
  ___MUTEX_LOCK(r->gate);
  while(launch->entry==___LAUNCH_PARKED)___CONDVAR_WAIT(r->changed,r->gate);
  if(launch->entry!=___LAUNCH_RUN || launch->generation!=r->generation) {
    ___WORD_STORE_RELEASE(&launch->data_closed,1);
    ___MUTEX_UNLOCK(r->gate);return;
  }
  /* PSTATE is obtained only after this descriptor's entry was accepted. */
  ___ps=___PSTATE_FROM_PROCESSOR_ID(launch->id,vm);
  root=r->slots[launch->id].root;cell=r->slots[launch->id].cell;
  ___MUTEX_UNLOCK(r->gate);
  ___thread_set_pstate(___ps);
  ___thread_init_from_self(&___ps->os_thread);
  ___thread_init_from_self(&r->owners[launch->id]);
  sop.op=OP_NOOP;execute_sync_op_loop(___PSP &sop,0);
  ___run_and_throw_error_on_processor_0(___PSP root,cell);
}


#endif

___EXP_FUNC(void,___throw_error)
   ___P((___PSD
         ___SCMOBJ err),
        (___PSV
         err)
___PSDKR
___SCMOBJ err;)
{
  ___PSGET

  if (___ps && ___ps->ffi_park_depth > 0)
    ___leave_blocking_ffi_all(___ps);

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

/*---------------------------------------------------------------------------*/

/*
 * Global variables needed by this module.
 */

___NEED_GLO(___G__23__23_kernel_2d_handlers) /* from "_kernel.scm" */
___NEED_GLO(___G__23__23_dynamic_2d_env_2d_bind)


/*---------------------------------------------------------------------------*/

/*
 * Interrupt handling.
 */


/*
 * '___raise_interrupt_pstate (___ps, code)' is called when an
 * interrupt has occured.  At some later point in time, the Gambit
 * kernel will cause the Scheme procedure ##interrupt-handler to be
 * called with a single integer argument indicating which interrupt
 * has been received.  Interrupt codes are defined in "gambit.h".
 * Currently, the following codes are defined:
 *
 *   ___INTR_SYNC_OP     a synchronous op. over all processors is requested
 *   ___INTR_TERMINATE   a termination of the process is requested
 *   ___INTR_HEARTBEAT   heartbeat time interval has elapsed
 *   ___INTR_USER        user has interrupted the program (e.g. ctrl-C)
 *   ___INTR_GC          a garbage collection has finished
 *   ___INTR_OTHER       some other interrupt is requested
 */

___EXP_FUNC(void,___raise_interrupt_pstate)
   ___P((___processor_state ___ps,
         int code),
        (___ps,
         code)
___processor_state ___ps;
int code;)
{
  /*
   * Note: ___raise_interrupt_pstate may be called before the
   * processor state is initialized.  As a consequence, the
   * interrupt(s) received before the initialization of the processor
   * state will be ignored.
   */

#ifdef CALL_GC_FREQUENTLY
  if (code != ___INTR_USER)
    return;
#endif

  ___SIGNAL_SAFE_WORD_STORE_RELEASE(&___ps->intr_flag[code], ___FIX(1)<<code);
  ___SHARED_MEMORY_BARRIER();

  if (___SIGNAL_SAFE_INTERRUPT_REQ(___FIX(1)<<code))
    {
      ___SIGNAL_SAFE_STACK_TRIP_ON();
      ___SHARED_MEMORY_BARRIER(); /* make sure write happens promptly */
      ___device_select_abort (___ps); /* abort select and notify idle parker */
    }
}


void ___raise_interrupt_from_signal_pstate
   ___P((___processor_state ___ps,
         int code),
        (___ps,
         code)
___processor_state ___ps;
int code;)
{
#ifdef CALL_GC_FREQUENTLY
  if (code != ___INTR_USER)
    return;
#endif

  ___SIGNAL_SAFE_WORD_STORE_RELEASE(&___ps->intr_flag[code], ___FIX(1)<<code);
  ___SIGNAL_SAFE_MEMORY_BARRIER();

  if (___SIGNAL_SAFE_INTERRUPT_REQ(___FIX(1)<<code))
    {
      ___SIGNAL_SAFE_STACK_TRIP_ON();
      ___SIGNAL_SAFE_MEMORY_BARRIER();
      ___device_select_abort (___ps);
    }
}


/*
 * Unified O(1) single-word idle work-parker (___vms->work_parker_word_).
 *
 * Replaces O(N) per-processor enqueue-epoch summation and global vm-lock
 * contention on the pure-idle park/wake path. Uses native kernel futexes
 * (Linux SYS_futex, Darwin os_sync_wait_on_address, Win32 WaitOnAddress)
 * when available and falls back cleanly to ##os-condvar-select! otherwise.
 */

___WORD ___vm_work_park_epoch
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#if defined(___CONC_HAVE_U32_ATOMICS) && defined(___CONC_HAVE_NATIVE_FUTEX) && \
    !defined(___USE_emulated_sync) && !defined(___USE_sequential_sync)
  return ___CAST(___WORD,
                 ___CONC_U32_LOAD_ACQUIRE (
                   ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&___vms->work_parker_word_))) >> 16);
#else
  /* Native futex parker is inactive (___vm_work_park_wait_if_unchanged returns -1);
   * stay strictly lock-free and async-signal-safe without touching emulated CAS. */
  (void)___vms;
  return 0;
#endif
}


static inline void vm_request_solo_lease_revoke_signal_safe
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#ifndef ___SINGLE_THREADED_VMS
  if (___vms != NULL)
    {
      ___WORD owner = ___AW_SIGNAL_LOAD_ACQUIRE (&___vms->solo_lease_owner_);
      if (___EXPECT_FALSE(owner >= 0 && owner < ___vms->processor_count))
        {
          ___processor_state ops =
            ___PSTATE_FROM_PROCESSOR_ID (___CAST(int, owner), ___vms);
          ___AW_SIGNAL_STORE_RELEASE (&___vms->solo_lease_revoke_req_, 1);
          if (___SIGNAL_SAFE_PTR_LOAD_ACQUIRE (&ops->stack_start) != 0)
            ___SIGNAL_SAFE_PTR_STORE_RELEASE (&ops->stack_trip, ___STACK_TRIP_MAX);
        }
    }
#else
  (void)___vms;
#endif
}


void ___vm_revoke_solo_lease_self
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifndef ___SINGLE_THREADED_VMS
  if (___ps != NULL)
    {
      ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
      int id = (___vms != NULL) ? ___PROCESSOR_ID(___ps, ___vms) : -1;
      if (___ps->mem.wb_solo_lease_ != 0 ||
          (___vms != NULL && ___AW_LOAD_ACQUIRE (&___vms->solo_lease_owner_) == id))
        {
          ___ps->mem.wb_solo_lease_ = 0;
          ___GC_SYNC_WB_FLAGS (___ps);
          ___SHARED_MEMORY_BARRIER ();
          if (___vms != NULL && ___AW_LOAD_ACQUIRE (&___vms->solo_lease_owner_) == id)
            {
              ___AW_STORE_RELEASE (&___vms->solo_lease_owner_, -1);
              ___SHARED_MEMORY_BARRIER ();
              if (___EXPECT_FALSE(___AW_LOAD_ACQUIRE (&___vms->solo_lease_revoke_req_) != 0))
                {
                  ___AW_STORE_RELEASE (&___vms->solo_lease_revoke_req_, 0);
#if defined(___CONC_HAVE_U32_ATOMICS) && defined(___CONC_HAVE_NATIVE_FUTEX) && \
    !defined(___USE_emulated_sync) && !defined(___USE_sequential_sync)
                  {
                    ___CONC_VOLATILE uint32_t *seq_p =
                      ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&___vms->solo_lease_seq_));
                    (void)___CONC_U32_FETCH_ADD_SEQ_CST (seq_p, 1u);
                    ___CONC_FUTEX_WAKE_ALL_U32 (seq_p);
                  }
#endif
                }
            }
        }
    }
#else
  (void)___ps;
#endif
}


void ___vm_try_acquire_solo_lease
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#if !defined(___SINGLE_THREADED_VMS) && \
    defined(___CONC_HAVE_U32_ATOMICS) && defined(___CONC_HAVE_NATIVE_FUTEX) && \
    !defined(___USE_emulated_sync) && !defined(___USE_sequential_sync)
  if (___ps == NULL || ___ps->mem.smp_active_ == 0 ||
      ___ps->mem.wb_solo_lease_ != 0 ||
      ___ps->ffi_park_depth > 0 || ___ps->zero_gc_region_depth_ > 0 ||
      ___ps->mem.satb_active_ != 0)
    return;
  {
    ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
    int np = (___vms != NULL) ? vm_int_load_acq (&___vms->processor_count) : 1;
    int id = (___vms != NULL) ? ___PROCESSOR_ID(___ps, ___vms) : -1;
    if (___vms == NULL || np <= 1 || id < 0 || id >= np)
      return;
    if (___AW_LOAD_ACQUIRE (&___vms->untimed_idle_count_) != np - 1 ||
        ___AW_LOAD_ACQUIRE (&___vms->solo_lease_revoke_req_) != 0 ||
        ___GC_ATOMIC_LOAD_ACQUIRE (&___vms->mem.major_phase_) != ___GC_MAJOR_IDLE)
      return;
    if (___AW_CAS (&___vms->solo_lease_owner_, -1, ___CAST(___WORD, id)) != -1)
      return;
    ___SHARED_MEMORY_BARRIER ();
    if (___AW_LOAD_ACQUIRE (&___vms->untimed_idle_count_) != np - 1 ||
        ___AW_LOAD_ACQUIRE (&___ps->idle_parked_) != 0 ||
        vm_int_load_acq (&___vms->processor_count) != np ||
        ___AW_LOAD_ACQUIRE (&___vms->solo_lease_revoke_req_) != 0 ||
        ___ps->mem.satb_active_ != 0 ||
        ___GC_ATOMIC_LOAD_ACQUIRE (&___vms->mem.major_phase_) != ___GC_MAJOR_IDLE)
      {
        ___AW_STORE_RELEASE (&___vms->solo_lease_owner_, -1);
        ___SHARED_MEMORY_BARRIER ();
        if (___EXPECT_FALSE(___AW_LOAD_ACQUIRE (&___vms->solo_lease_revoke_req_) != 0))
          {
            ___AW_STORE_RELEASE (&___vms->solo_lease_revoke_req_, 0);
            {
              ___CONC_VOLATILE uint32_t *seq_p =
                ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&___vms->solo_lease_seq_));
              (void)___CONC_U32_FETCH_ADD_SEQ_CST (seq_p, 1u);
              ___CONC_FUTEX_WAKE_ALL_U32 (seq_p);
            }
          }
        return;
      }
    ___ps->mem.wb_solo_lease_ = 1;
    ___GC_SYNC_WB_FLAGS (___ps);
  }
#else
  (void)___ps;
#endif
}


void ___vm_work_notify_one
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#if defined(___CONC_HAVE_U32_ATOMICS) && defined(___CONC_HAVE_NATIVE_FUTEX) && \
    !defined(___USE_emulated_sync) && !defined(___USE_sequential_sync)
#ifdef USE_POSIX
  int saved_errno = errno;
#endif
  vm_request_solo_lease_revoke_signal_safe (___vms);
  ___conc_work_notify_one (
    ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&___vms->work_parker_word_)));
#ifdef USE_POSIX
  errno = saved_errno;
#endif
#else
  /* Native futex parker is inactive; never invoke emulated mutex CAS from signal path. */
  (void)___vms;
#endif
}


void ___vm_work_notify_all
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#if defined(___CONC_HAVE_U32_ATOMICS) && defined(___CONC_HAVE_NATIVE_FUTEX) && \
    !defined(___USE_emulated_sync) && !defined(___USE_sequential_sync)
#ifdef USE_POSIX
  int saved_errno = errno;
#endif
  vm_request_solo_lease_revoke_signal_safe (___vms);
  ___conc_work_notify_all (
    ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&___vms->work_parker_word_)));
#ifdef USE_POSIX
  errno = saved_errno;
#endif
#else
  /* Native futex parker is inactive; never invoke emulated mutex CAS from signal path. */
  (void)___vms;
#endif
}


void ___vm_flush_unnotified_local_work
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifndef ___SINGLE_THREADED_VMS
  if (___AW_LOAD_RELAXED (&___ps->unnotified_local_work_) != 0)
    {
      ___AW_STORE_RELEASE (&___ps->unnotified_local_work_, 0);
      if (___AW_LOAD_ACQUIRE (&___ps->runq_bit_active_) != 0)
        {
          ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
          ___vm_revoke_solo_lease_self (___ps);
          ___SHARED_MEMORY_BARRIER ();
#if defined(___CONC_HAVE_U32_ATOMICS) && defined(___CONC_HAVE_NATIVE_FUTEX) && \
    !defined(___USE_emulated_sync) && !defined(___USE_sequential_sync)
          if ((___AU32_LOAD_ACQUIRE (&___vms->work_parker_word_) & 0xffffu) != 0u)
            ___vm_work_notify_one (___vms);
#else
          (void)___vms;
#endif
        }
    }
#else
  (void)___ps;
#endif
}


#if defined(___CONC_HAVE_U32_ATOMICS) && defined(___CONC_HAVE_NATIVE_FUTEX) && \
    !defined(___USE_emulated_sync) && !defined(___USE_sequential_sync)
static ___BOOL vm_any_other_runq_nonempty
   ___P((___virtual_machine_state ___vms,
         ___WORD self_id),
        (___vms,
         self_id)
___virtual_machine_state ___vms;
___WORD self_id;)
{
  ___WORD np = ___vms->processor_count;
  ___WORD nwords;
  ___WORD w;
  if (np <= 1)
    return 0;
  nwords = (np + ___WORD_WIDTH - 1) / ___WORD_WIDTH;
  if (nwords > ___RUNQ_BITMAP_WORDS)
    nwords = ___RUNQ_BITMAP_WORDS;
  for (w = 0; w < nwords; w++)
    {
      ___UWORD bits = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE (&___vms->runq_nonempty_bits_[w]));
      ___WORD base = w * ___WORD_WIDTH;
      ___WORD rem = np - base;
      if (rem < ___WORD_WIDTH)
        bits &= (___CAST(___UWORD, 1) << rem) - ___CAST(___UWORD, 1);
      if (self_id >= base && self_id < base + ___WORD_WIDTH)
        bits &= ~(___CAST(___UWORD, 1) << (self_id - base));
      if (bits != 0)
        return 1;
    }
  return 0;
}
#endif


int ___vm_work_park_wait_if_unchanged
   ___P((___processor_state ___ps,
         ___WORD expected_epoch),
        (___ps,
         expected_epoch)
___processor_state ___ps;
___WORD expected_epoch;)
{
#if defined(___CONC_HAVE_U32_ATOMICS) && defined(___CONC_HAVE_NATIVE_FUTEX) && \
    !defined(___USE_emulated_sync) && !defined(___USE_sequential_sync)
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___CONC_VOLATILE uint32_t *word;
  uint32_t snap;
  unsigned int spins;
  ___mask_heartbeat_interrupts_state heartbeat_interrupts;

  /* Cooperative concurrent Major GC mark/sweep slice before parking an idle core. */
  if (___gc_idle_cooperative_step (___ps))
    return 0;

  word = ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&___vms->work_parker_word_));

  /* Brief bounded user-space spin before kernel futex wait absorbs sub-microsecond
   * fork-join spawn/join handoffs while exiting immediately on work or STW interrupt. */
  {
    ___WORD self_id = ___PROCESSOR_ID(___ps, ___vms);
    for (spins = 0u; spins < ___CONC_COND_SPIN_LIMIT; spins++)
      {
        if (vm_any_other_runq_nonempty (___vms, self_id) ||
            ___AW_LOAD_ACQUIRE (&___ps->runq_bit_active_) != 0 ||
            (___CONC_U32_LOAD_ACQUIRE (word) >> 16) != (___CAST(uint32_t, expected_epoch) & 0xffffu) ||
            ___INTERRUPT_REQ(___INTERRUPT_FLAGS()))
          return 0;
        ___CONC_CPU_RELAX ();
      }

    /* Park cooperatively BEFORE sleeping in the idle futex so active mutators
     * run Minor/Major GC without waking sleeping idle processors, and mark
     * idle_parked_ strictly when ffi_park_depth == 1 && zero_gc_region_depth_ == 0
     * so parallel STW enlistment never touches FFI or Zero-GC Enclave cores. */
    ___enter_blocking_ffi (___ps);

    {
      ___BOOL counted_untimed = 0;
      int res = 1;

      if (___ps->ffi_park_depth == 1 && ___ps->zero_gc_region_depth_ == 0)
        {
          ___WORD prev_idle;
          ___AW_STORE_RELEASE (&___ps->idle_parked_, 1);
          prev_idle = ___AW_FETCH_ADD_ACQ_REL (&___vms->untimed_idle_count_, 1);
          counted_untimed = 1;
          /* When the last active sibling parks, nudge the sole remaining
           * active mutator's stack_trip so it acquires wb_solo_lease_ on its
           * next poll even when the OS heartbeat timer is disarmed. */
          {
            int np = vm_int_load_acq (&___vms->processor_count);
            if (np > 1 && prev_idle + 1 == np - 1 &&
                ___AW_LOAD_RELAXED (&___vms->solo_lease_owner_) < 0)
              {
                int k;
                for (k = 0; k < np; k++)
                  {
                    ___processor_state kps = ___PSTATE_FROM_PROCESSOR_ID (k, ___vms);
                    if (kps != ___ps &&
                        ___AW_LOAD_RELAXED (&kps->idle_parked_) == 0)
                      {
                        if (___PTR_LOAD_ACQUIRE (&kps->stack_start) != 0)
                          ___PTR_STORE_RELEASE (&kps->stack_trip, ___STACK_TRIP_MAX);
                        break;
                      }
                  }
              }
          }
        }

      for (;;)
        {
          snap = ___conc_work_park_prepare (word);

          /* Complete Dekker re-check after SeqCst park_prepare (waiters += 1):
           * pairs with producer's full fence + waiters load so wakeup elision can
           * never strand a published peer runqueue thread. */
          if ((snap >> 16) != (___CAST(uint32_t, expected_epoch) & 0xffffu) ||
              vm_any_other_runq_nonempty (___vms, self_id) ||
              ___AW_LOAD_ACQUIRE (&___ps->runq_bit_active_) != 0 ||
              ___INTERRUPT_REQ(___INTERRUPT_FLAGS()))
            {
              ___conc_work_park_cancel (word);
              res = 0;
              break;
            }

          ___mask_heartbeat_interrupts_begin (&heartbeat_interrupts);
          (void)___conc_work_park_commit (word, snap);
          ___mask_heartbeat_interrupts_end (&heartbeat_interrupts);

          /* Re-check wakeup reason so spurious kernel futex returns re-sleep
           * without revoking an active solo-mutator lease on processor 0. */
          if (((___CONC_U32_LOAD_ACQUIRE (word) >> 16) !=
               (___CAST(uint32_t, expected_epoch) & 0xffffu)) ||
              vm_any_other_runq_nonempty (___vms, self_id) ||
              ___AW_LOAD_ACQUIRE (&___ps->runq_bit_active_) != 0 ||
              ___INTERRUPT_REQ(___INTERRUPT_FLAGS()))
            {
              res = 1;
              break;
            }
        }

      if (counted_untimed)
        {
          ___WORD owner;
          (void)___AW_FETCH_SUB_ACQ_REL (&___vms->untimed_idle_count_, 1);
          ___AW_STORE_RELEASE (&___ps->idle_parked_, 0);
          ___SHARED_MEMORY_BARRIER ();

          /* Dekker exit gate: if a sole active peer held wb_solo_lease_ (relaxed
           * heap stores), block unpark until that peer executes a full barrier
           * and releases solo_lease_owner_ = -1. */
          while ((owner = ___AW_LOAD_ACQUIRE (&___vms->solo_lease_owner_)) >= 0)
            {
              ___CONC_VOLATILE uint32_t *seq_p =
                ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&___vms->solo_lease_seq_));
              uint32_t seq = ___CONC_U32_LOAD_ACQUIRE (seq_p);
              vm_request_solo_lease_revoke_signal_safe (___vms);
              ___SHARED_MEMORY_BARRIER ();
              if (___AW_LOAD_ACQUIRE (&___vms->solo_lease_owner_) >= 0)
                ___CONC_FUTEX_WAIT_U32 (seq_p, seq);
            }
        }

      ___leave_blocking_ffi (___ps);
      return res;
    }
  }
#else
  (void)___ps;
  (void)expected_epoch;
  return -1;
#endif
}


void ___raise_interrupt_from_signal_vmstate
   ___P((___virtual_machine_state ___vms,
         int code),
        (___vms,
         code)
___virtual_machine_state ___vms;
int code;)
{
  vm_members_raise_interrupt (___vms, code, 1);
}


void ___raise_interrupt_from_signal
   ___P((int code),
        (code)
int code;)
{
  vm_registry_interrupt (code, 1);
}


___EXP_FUNC(void,___raise_interrupt_vmstate)
   ___P((___virtual_machine_state ___vms,
         int code),
        (___vms,
         code)
___virtual_machine_state ___vms;
int code;)
{
  vm_members_raise_interrupt (___vms, code, 0);
}


___EXP_FUNC(void,___raise_interrupt)
   ___P((int code),
        (code)
int code;)
{
  vm_registry_interrupt (code, 0);
}


___EXP_FUNC(void,___init_procedural_interrupt)
   ___P((void *intr,
         ___SCMOBJ (*execute_fn) ___P((void *self, ___SCMOBJ op),())),
        (intr,
         execute_fn)
void *intr;
___SCMOBJ (*execute_fn) ();)
{
  ___procedural_interrupt_header *h =
    ___CAST(___procedural_interrupt_header*, intr);

  h->execute_fn = execute_fn;
}


___HIDDEN ___SCMOBJ release_procedural_interrupt
   ___P((void *intr),
        (intr)
void *intr;)
{
  ___procedural_interrupt_header *h =
    ___CAST(___procedural_interrupt_header*, intr);

  return h->execute_fn (intr, ___FAL);
}


___HIDDEN ___SCMOBJ service_procedural_interrupts_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SCMOBJ err = ___FIX(___NO_ERR);
  ___procedural_interrupt_header *probe;

  ___MUTEX_LOCK(___ps->procedural_interrupts_mut);

  while ((probe = ___ps->procedural_interrupts_head) != NULL)
    {
      ___procedural_interrupt_header *next = probe->next;

      ___ps->procedural_interrupts_head = next;

      if (next == NULL)
        ___ps->procedural_interrupts_tail = NULL;

      probe->next = NULL;

      ___SHARED_MEMORY_BARRIER(); /* make sure write happens promptly */

      ___MUTEX_UNLOCK(___ps->procedural_interrupts_mut);

      if ((err = probe->execute_fn (___CAST_VOIDPTR(probe), ___TRU))
          != ___FIX(___NO_ERR))
        return err;

      ___MUTEX_LOCK(___ps->procedural_interrupts_mut);
    }

  ___MUTEX_UNLOCK(___ps->procedural_interrupts_mut);

  return err;
}


___EXP_FUNC(___SCMOBJ,___service_interrupts_pstate)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SCMOBJ result = ___FAL;
  ___WORD ___temp;

  ___STACK_TRIP_OFF();
  ___SHARED_MEMORY_BARRIER();

  ___gc_poll_async_major_handshake (___ps, 0);
#ifndef ___SINGLE_THREADED_VMS
  {
    ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
    if (___vms != NULL)
      {
        if (___EXPECT_FALSE(___AW_LOAD_ACQUIRE (&___vms->solo_lease_revoke_req_) != 0))
          ___vm_revoke_solo_lease_self (___ps);
        else if (___ps->mem.wb_solo_lease_ == 0 &&
                 ___ps->mem.smp_active_ != 0 &&
                 ___AW_LOAD_RELAXED (&___vms->untimed_idle_count_) == ___vms->processor_count - 1)
          ___vm_try_acquire_solo_lease (___ps);
      }
  }
#endif

  ___temp = ___INT(___INTERRUPT_AFTER_MASKING(___INTERRUPT_FLAGS()));

  if (___temp != 0)
    {
      /* choose the lowest interrupt (first bit set of ___temp) */
      int code = ___FFS_WORD_TEMP()-1;

      if (code < ___INTR_OTHER)
        {
          ___WORD_STORE_RELEASE(&___ps->intr_flag[code], ___FIX(0));

          result = ___FIX(code);

          /* check if there are other unserviced interrupts */
          if ((___temp & ~(1<<code)) != ___FIX(0))
            ___STACK_TRIP_ON();
        }
      else
        {
          /* Clear before draining procedural interrupts so a concurrent
           * raise arriving during drain is never lost. */
          ___WORD_STORE_RELEASE(&___ps->intr_flag[code], ___FIX(0));
          ___SHARED_MEMORY_BARRIER();

          if (service_procedural_interrupts_pstate (___ps) == ___FIX(___NO_ERR))
            {
              result = ___FIX(code);

              /* check if there are other unserviced interrupts */
              if ((___temp & ~(1<<code)) != ___FIX(0))
                ___STACK_TRIP_ON();
            }
          else
            {
              /* Callback returned an error; re-raise ___INTR_OTHER so remaining
               * procedural or high-level interrupts are serviced promptly. */
              ___raise_interrupt_pstate (___ps, ___INTR_OTHER);
            }
        }
    }

  return result;
}


___EXP_FUNC(void,___refresh_interrupts_pstate)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___STACK_TRIP_OFF();
  ___SHARED_MEMORY_BARRIER();
  ___STACK_TRIP_ON_IF_INTERRUPT_REQ();
}


___EXP_FUNC(void,___raise_high_level_interrupt_pstate)
   ___P((___processor_state ___ps,
         ___SCMOBJ intr),
        (___ps,
         intr)
___processor_state ___ps;
___SCMOBJ intr;)
{
  ___SCMOBJ ps = ___PROCESSOR_SCMOBJ(___ps);
  ___processor_state caller_ps = ___PSTATE;
  ___SCMOBJ tail;

  if (caller_ps == 0)
    caller_ps = ___ps;

  ___PRIMLOCK(ps,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

  tail = ___PROCESSOR_INTERRUPTS_TAIL_FIELD(ps);

  ___GC_STORE_SLOT(caller_ps, intr, &___FIELD(VECTOR,intr,0), ___NUL);

  ___GC_STORE_SLOT(caller_ps, ps, &___PROCESSOR_INTERRUPTS_TAIL_FIELD(ps), intr);

  if (tail == ___NUL)
    {
      ___GC_STORE_SLOT(caller_ps, ps, &___PROCESSOR_INTERRUPTS_HEAD_FIELD(ps), intr);
    }
  else
    {
      ___GC_STORE_SLOT(caller_ps, tail, &___FIELD(VECTOR,tail,0), intr);
    }

  ___SHARED_MEMORY_BARRIER(); /* make sure write happens promptly */

  ___PRIMUNLOCK(ps,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

  ___raise_interrupt_pstate (___ps, ___INTR_OTHER);
}


___EXP_FUNC(___SCMOBJ,___get_next_high_level_interrupt_pstate)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SCMOBJ ps = ___PROCESSOR_SCMOBJ(___ps);
  ___processor_state caller_ps = ___PSTATE;
  ___SCMOBJ intr;
  int more = 0;

  if (caller_ps == 0)
    caller_ps = ___ps;

  ___PRIMLOCK(ps,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

  intr = ___PROCESSOR_INTERRUPTS_HEAD_FIELD(ps);

  if (intr != ___NUL)
    {
      ___SCMOBJ next = ___VECTORELEM(intr, 0);

      ___GC_STORE_SLOT(caller_ps, ps, &___PROCESSOR_INTERRUPTS_HEAD_FIELD(ps), next);

      if (next == ___NUL)
        {
          ___GC_STORE_SLOT(caller_ps, ps, &___PROCESSOR_INTERRUPTS_TAIL_FIELD(ps), ___NUL);
        }
      else
        more = 1;

      /* Detach node before returning so re-routing it into a thread's
       * interrupt queue cannot alias the remainder of this processor queue. */
      ___GC_STORE_SLOT(caller_ps, intr, &___FIELD(VECTOR,intr,0), ___NUL);

      ___SHARED_MEMORY_BARRIER(); /* make sure write happens promptly */
    }

  ___PRIMUNLOCK(ps,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))

  if (more)
    ___raise_interrupt_pstate (___ps, ___INTR_OTHER);

  return intr;
}


___EXP_FUNC(void,___disable_interrupts_pstate)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  /* Disable all interrupts except ___INTR_SYNC_OP */
  ___AW_STORE_RELEASE(&___ps->intr_enabled, ___FIX(1<<___INTR_SYNC_OP));

  ___refresh_interrupts_pstate (___ps);
}


___EXP_FUNC(void,___enable_interrupts_pstate)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  /* Enable all interrupts */
  ___AW_STORE_RELEASE(&___ps->intr_enabled, ___FIX((1<<___NB_INTRS)-1));

  ___refresh_interrupts_pstate (___ps);
}


___HIDDEN void setup_interrupts_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  int i;

  /* Disable all interrupts except ___INTR_SYNC_OP */
  ___AW_STORE_RELEASE(&___ps->intr_enabled, ___FIX(1<<___INTR_SYNC_OP));

  /* Mask no interrupts */
  ___AW_STORE_RELEASE(&___ps->intr_mask, ___FIX(0));

  /* None of the interrupts are requested */
  for (i=0; i<___NB_INTRS; i++)
    ___WORD_STORE_RELEASE(&___ps->intr_flag[i], ___FIX(0));

  /* Initialize empty queue of procedural interrupts */
  ___ps->procedural_interrupts_head = NULL;
  ___ps->procedural_interrupts_tail = NULL;
  ___MUTEX_INIT(___ps->procedural_interrupts_mut);
}


___EXP_FUNC(void,___raise_procedural_interrupt_pstate)
   ___P((___processor_state ___ps,
         void *intr),
        (___ps,
         intr)
___processor_state ___ps;
void *intr;)
{
  ___procedural_interrupt_header *h =
    ___CAST(___procedural_interrupt_header*, intr);
  ___procedural_interrupt_header *tail;

  h->next = NULL;

  ___MUTEX_LOCK(___ps->procedural_interrupts_mut);

  tail = ___ps->procedural_interrupts_tail;

  ___ps->procedural_interrupts_tail = h;

  if (tail == NULL)
    ___ps->procedural_interrupts_head = h;
  else
    tail->next = h;

  ___MUTEX_UNLOCK(___ps->procedural_interrupts_mut);

  ___raise_interrupt_pstate (___ps, ___INTR_OTHER);
}


___HIDDEN void cleanup_interrupts_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___procedural_interrupt_header *probe;

  ___MUTEX_LOCK(___ps->procedural_interrupts_mut);

  probe = ___ps->procedural_interrupts_head;

  while (probe != NULL)
    {
      ___procedural_interrupt_header *next = probe->next;
      release_procedural_interrupt (___CAST_VOIDPTR(probe));
      probe = next;
    }

  ___ps->procedural_interrupts_head = NULL;
  ___ps->procedural_interrupts_tail = NULL;

  ___MUTEX_UNLOCK(___ps->procedural_interrupts_mut);
  ___MUTEX_DESTROY(___ps->procedural_interrupts_mut);
}


___HIDDEN void setup_processor_scmobj_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  int i;
  ___SCMOBJ p = ___PROCESSOR_SCMOBJ(___ps);

  ___STRUCTURE_HEADER(p) = ___MAKE_HD((___PROCESSOR_SIZE<<___LWS),___sSTRUCTURE,___PERM);

  for (i=0; i<___PROCESSOR_SIZE; i++)
    ___FIELD(STRUCTURE,p,i) = ___FAL;

  /*
   * Setup primitive lock in locked state (the processor will be
   * unlocked in _thread.scm).
   */

  ___FIELD(STRUCTURE,p,___OBJ_LOCK1) = ___FIX(0);
  ___FIELD(STRUCTURE,p,___OBJ_LOCK2) = ___FIX(0);

  ___PRIMITIVELOCK(p,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))
}


___HIDDEN void setup_vm_scmobj_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int i;
  ___SCMOBJ vm = ___VM_SCMOBJ(___vms);

  ___STRUCTURE_HEADER(vm) = ___MAKE_HD((___VM_SIZE<<___LWS),___sSTRUCTURE,___PERM);

  for (i=0; i<___VM_SIZE; i++)
    ___FIELD(STRUCTURE,vm,i) = ___FAL;

  /*
   * Setup primitive lock in locked state (the VM will be
   * unlocked in _thread.scm).
   */

  ___FIELD(STRUCTURE,vm,___OBJ_LOCK1) = ___FIX(0);
  ___FIELD(STRUCTURE,vm,___OBJ_LOCK2) = ___FIX(0);

  ___PRIMITIVELOCK(vm,___FIX(___OBJ_LOCK1),___FIX(___OBJ_LOCK2))
}



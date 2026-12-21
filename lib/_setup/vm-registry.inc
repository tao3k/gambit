/*---------------------------------------------------------------------------*/

/*
 * Global state structure.
 */

___EXP_DATA(___global_state_struct,___gstate0);

/*
 * Lock-free VM registry, per-VM membership gate with Dekker pending-interrupt
 * flush, and transactional VM resize lifecycle state.
 */

#define ___VM_REGISTRY_CLOSED 0
#define ___VM_REGISTRY_OPEN   1
#define ___VM_REGISTRY_WRITER 2
#define ___VM_REGISTRY_READER 4

#define ___VM_PHASE_INIT     0
#define ___VM_PHASE_LIVE     1
#define ___VM_PHASE_CLOSING  2
#define ___VM_PHASE_DRAINED  3

#define ___VM_SETUP_ACTLOG    1
#define ___VM_SETUP_OS_MEM    2
#define ___VM_SETUP_PROCESSOR 4
#define ___VM_SETUP_PUBLISHED 8

#ifndef ___SINGLE_THREADED_VMS

#define ___RESIZE_PHASE_IDLE      0
#define ___RESIZE_PHASE_PREPARING 1
#define ___RESIZE_PHASE_ABORT     2
#define ___RESIZE_PHASE_RETAINED  3

#define ___SLOT_PHASE_EMPTY       0
#define ___SLOT_PHASE_INITIALIZED 1
#define ___SLOT_PHASE_CREATED     2

#define ___LAUNCH_PARKED 0
#define ___LAUNCH_RUN    1
#define ___LAUNCH_ABORT  2

typedef struct ___vm_resize_slot_struct
  {
    int phase;
    ___VOLATILE ___WORD launch_state;
    ___VOLATILE ___WORD generation;
    ___VOLATILE ___WORD uncertain;
  } ___vm_resize_slot;

#endif

typedef struct ___vm_lifecycle_struct
  {
    ___VOLATILE ___WORD phase;
    ___VOLATILE ___WORD member_gate;
    ___VOLATILE ___WORD pending_interrupts;
    ___VOLATILE ___WORD membership_epoch;
    ___VOLATILE ___WORD resize_generation;
    int setup_stages;
#ifndef ___SINGLE_THREADED_VMS
    ___VOLATILE ___WORD resize_phase;
    ___SCMOBJ resize_result;
    int resize_first;
    int resize_target;
    ___VOLATILE ___U32 launch_futex_seq;
    ___MUTEX_DECL(launch_mut)
    ___CONDVAR_DECL(launch_cv)
    ___vm_resize_slot slots[___MAX_PROCESSORS];
    /* Cooperative blocking-FFI parking and asymmetric active-subset sync state */
    ___conc_u32_cell sync_ffi_gate_;
    ___conc_u32_cell sync_part_lock_;
    ___conc_u32_cell sync_part_cv_seq_;
    ___conc_u32_cell sync_bar_lock_;
    ___conc_u32_cell sync_bar_gen_;
    ___conc_u32_cell sync_op_state_u32_;
    ___MUTEX_DECL(sync_part_mut)
    ___CONDVAR_DECL(sync_part_cv)
    int sync_op_state;
    int sync_block_new_parks;
    int sync_enlisting;
    int sync_enlisted_idle_count;
    ___conc_word_cell sync_parked_count;
    ___VOLATILE ___WORD sync_use_active_barrier;
    int sync_active_count;
    int sync_active_remaining;
    int sync_coord_id;
    int sync_bar_arrived;
    int sync_bar_winner;
    ___sync_op_struct sync_bar_sop;
    ___sync_op_struct sync_bar_out_sop[2];
    int sync_bar_out_winner[2];
    ___conc_word_cell sync_parked[___MAX_PROCESSORS];
    unsigned char sync_active[___MAX_PROCESSORS];
    unsigned char sync_targets[___MAX_PROCESSORS];
    int sync_active_rank[___MAX_PROCESSORS];
#endif
  } ___vm_lifecycle;

/*
 * Signal-safe and non-SMP-safe word/int atomics delegated to the unified
 * concurrency substrate in lib/_conc/prologue.h.
 */

static ___WORD vm_word_load_acq (___VOLATILE ___WORD *p)
{
  return ___CAST(___WORD,
                 ___conc_intptr_load_acq (___CAST(___VOLATILE intptr_t*, p)));
}

static void vm_word_store_rel (___VOLATILE ___WORD *p, ___WORD v)
{
  ___conc_intptr_store_rel (___CAST(___VOLATILE intptr_t*, p),
                            ___CAST(intptr_t, v));
}

static ___WORD vm_word_cas (___VOLATILE ___WORD *p, ___WORD expected, ___WORD desired)
{
  return ___CAST(___WORD,
                 ___conc_intptr_cas_acq_rel (___CAST(___VOLATILE intptr_t*, p),
                                             ___CAST(intptr_t, expected),
                                             ___CAST(intptr_t, desired)));
}

static void vm_memory_barrier (void)
{
  ___conc_full_fence ();
}

static int vm_int_load_acq (___VOLATILE int *p)
{
  return ___conc_int_load_acq (p);
}

static void vm_int_store_rel (___VOLATILE int *p, int v)
{
  ___conc_int_store_rel (p, v);
}

/* Forward declarations for interrupt delivery into processor states */
___EXP_FUNC(void,___raise_interrupt_pstate)
   ___P((___processor_state ___ps,
         int code),
        ());

void ___raise_interrupt_from_signal_pstate
   ___P((___processor_state ___ps,
         int code),
        ());

static ___VOLATILE ___WORD vm_registry_gate = ___VM_REGISTRY_CLOSED;
static ___VOLATILE ___WORD vm_pending_interrupts = 0;

/*---------------------------------------------------------------------------*/

/*
 * Per-VM lock-free membership gate + Dekker pending-interrupt delivery.
 *
 * member_gate encoding:
 *   bit 0     : 1 when closed for resize or teardown, 0 when open
 *   bits 1..N : active reader count (incremented/decremented by 2)
 */

static ___BOOL vm_members_reader_begin (___virtual_machine_state vm)
{
  ___vm_lifecycle *life = ___CAST(___vm_lifecycle*, vm->lifecycle);
  ___WORD old;

  if (life == NULL)
    return 0;

  old = vm_word_load_acq (&life->member_gate);
  while ((old & 1) == 0)
    {
      ___WORD next = old + 2;
      ___WORD found;
      if (next <= old)
        return 0;
      found = vm_word_cas (&life->member_gate, old, next);
      if (found == old)
        return 1;
      old = found;
    }

  return 0;
}

static void vm_members_reader_end (___virtual_machine_state vm)
{
  ___vm_lifecycle *life = ___CAST(___vm_lifecycle*, vm->lifecycle);
  ___WORD old = vm_word_load_acq (&life->member_gate);

  while (old >= 2)
    {
      ___WORD found = vm_word_cas (&life->member_gate, old, old - 2);
      if (found == old)
        return;
      old = found;
    }
}

static ___BOOL vm_members_close (___virtual_machine_state vm)
{
  ___vm_lifecycle *life = ___CAST(___vm_lifecycle*, vm->lifecycle);
  ___WORD old;

  if (life == NULL)
    return 0;

  /*
   * Phase 1: atomically set bit 0 (CLOSED) to fence off new readers and
   * route concurrent signal handlers into pending_interrupts without
   * blocking.
   */
  for (;;)
    {
      ___WORD found;
      old = vm_word_load_acq (&life->member_gate);
      if ((old & 1) != 0)
        return 0;
      found = vm_word_cas (&life->member_gate, old, old | 1);
      if (found == old)
        break;
    }

  /* Phase 2: drain in-flight bounded non-blocking readers to zero with
   * bounded spin-then-yield backoff to avoid livelock under oversubscription. */
  {
    unsigned int spins = 0u;
    while ((vm_word_load_acq (&life->member_gate) & ~___CAST(___WORD, 1)) != 0)
      ___conc_spin_backoff (&spins);
  }

  return 1;
}

static void vm_members_deliver_direct (___virtual_machine_state vm,
                                       int code,
                                       int from_signal)
{
  int i;
  int n = vm_int_load_acq (&vm->processor_count);

  if (from_signal)
    {
      for (i = n - 1; i >= 0; i--)
        ___raise_interrupt_from_signal_pstate (___PSTATE_FROM_PROCESSOR_ID(i, vm), code);
    }
  else
    {
      for (i = n - 1; i >= 0; i--)
        ___raise_interrupt_pstate (___PSTATE_FROM_PROCESSOR_ID(i, vm), code);
    }
}

static void vm_members_flush (___virtual_machine_state vm, int from_signal)
{
  ___vm_lifecycle *life = ___CAST(___vm_lifecycle*, vm->lifecycle);
  ___WORD bits;
  ___WORD old;
  int code;

  if (life == NULL || !vm_members_reader_begin (vm))
    return;

  old = vm_word_load_acq (&life->pending_interrupts);
  while (old != 0)
    {
      ___WORD found = vm_word_cas (&life->pending_interrupts, old, 0);
      if (found == old)
        break;
      old = found;
    }
  bits = old;

  if (bits != 0 && vm_word_load_acq (&life->phase) == ___VM_PHASE_LIVE)
    {
      for (code = 0; code < ___NB_INTRS; code++)
        {
          if (bits & (___CAST(___WORD, 1) << code))
            vm_members_deliver_direct (vm, code, from_signal);
        }
    }

  vm_members_reader_end (vm);
}

#ifndef ___SINGLE_THREADED_VMS
static void vm_members_open (___virtual_machine_state vm)
{
  ___vm_lifecycle *life = ___CAST(___vm_lifecycle*, vm->lifecycle);

  if (life == NULL)
    return;

  vm_word_store_rel (&life->member_gate, 0);
  vm_memory_barrier ();
  vm_members_flush (vm, 0);
}
#endif

static void vm_members_raise_interrupt (___virtual_machine_state vm,
                                        int code,
                                        int from_signal)
{
  ___vm_lifecycle *life;

  if (vm == NULL || code < 0 || code >= ___NB_INTRS)
    return;

  life = ___CAST(___vm_lifecycle*, vm->lifecycle);
  if (life == NULL)
    {
      vm_members_deliver_direct (vm, code, from_signal);
      return;
    }

  if (vm_members_reader_begin (vm))
    {
      if (vm_word_load_acq (&life->phase) == ___VM_PHASE_LIVE)
        vm_members_deliver_direct (vm, code, from_signal);
      vm_members_reader_end (vm);
      return;
    }

  /*
   * Dekker slow path: gate is closed for resize/teardown. Publish the
   * pending bit, issue a full barrier, and retry flush so an opener racing
   * concurrently cannot strand the interrupt.
   */
  {
    ___WORD bit = ___CAST(___WORD, 1) << code;
    ___WORD old = vm_word_load_acq (&life->pending_interrupts);
    for (;;)
      {
        ___WORD found = vm_word_cas (&life->pending_interrupts, old, old | bit);
        if (found == old)
          break;
        old = found;
      }
  }
  vm_memory_barrier ();
  vm_members_flush (vm, from_signal);
}

/*---------------------------------------------------------------------------*/

/*
 * Global lock-free VM registry gate + Dekker pending-interrupt delivery.
 *
 * vm_registry_gate encoding:
 *   bits 0..1 : ___VM_REGISTRY_CLOSED (0) | OPEN (1) | WRITER (2)
 *   bits 2..N : active reader count (incremented/decremented by 4)
 */

static ___BOOL vm_registry_reader_begin (void)
{
  ___WORD old = vm_word_load_acq (&vm_registry_gate);

  while ((old & 3) == ___VM_REGISTRY_OPEN)
    {
      ___WORD next = old + ___VM_REGISTRY_READER;
      ___WORD found;
      if (next <= old)
        return 0;
      found = vm_word_cas (&vm_registry_gate, old, next);
      if (found == old)
        return 1;
      old = found;
    }

  return 0;
}

static void vm_registry_reader_end (void)
{
  ___WORD old = vm_word_load_acq (&vm_registry_gate);

  while (old >= ___VM_REGISTRY_READER)
    {
      ___WORD found = vm_word_cas (&vm_registry_gate, old, old - ___VM_REGISTRY_READER);
      if (found == old)
        return;
      old = found;
    }
}

static ___BOOL vm_registry_writer_acquire_from_closed (void)
{
  return vm_word_cas (&vm_registry_gate,
                      ___VM_REGISTRY_CLOSED,
                      ___VM_REGISTRY_WRITER) == ___VM_REGISTRY_CLOSED;
}

static ___BOOL vm_registry_writer_acquire_from_open (void)
{
  unsigned int spins = 0u;

  for (;;)
    {
      ___WORD old = vm_word_load_acq (&vm_registry_gate);
      ___WORD state = old & 3;
      if (state == ___VM_REGISTRY_CLOSED)
        return 0;
      if (state == ___VM_REGISTRY_OPEN)
        {
          ___WORD desired = (old & ~___CAST(___WORD, 3)) | ___VM_REGISTRY_WRITER;
          if (vm_word_cas (&vm_registry_gate, old, desired) == old)
            break;
        }
      else
        ___conc_spin_backoff (&spins);
    }

  spins = 0u;
  while ((vm_word_load_acq (&vm_registry_gate) & ~___CAST(___WORD, 3)) != 0)
    ___conc_spin_backoff (&spins);

  return 1;
}

static void vm_registry_deliver_all_locked (int code, int from_signal)
{
  ___virtual_machine_state head = &___GSTATE->vmstate0;
  ___virtual_machine_state cursor = head;

#ifdef ___SINGLE_VM
  vm_members_raise_interrupt (head, code, from_signal);
#else
  do
    {
      cursor = cursor->prev;
      if (cursor != NULL)
        vm_members_raise_interrupt (cursor, code, from_signal);
    }
  while (cursor != NULL && cursor != head);
#endif
}

static void vm_registry_flush (int from_signal)
{
  ___WORD bits;
  ___WORD old;
  int code;

  if (!vm_registry_reader_begin ())
    return;

  old = vm_word_load_acq (&vm_pending_interrupts);
  while (old != 0)
    {
      ___WORD found = vm_word_cas (&vm_pending_interrupts, old, 0);
      if (found == old)
        break;
      old = found;
    }
  bits = old;

  if (bits != 0)
    {
      for (code = 0; code < ___NB_INTRS; code++)
        {
          if (bits & (___CAST(___WORD, 1) << code))
            vm_registry_deliver_all_locked (code, from_signal);
        }
    }

  vm_registry_reader_end ();
}

static void vm_registry_writer_open (void)
{
  vm_word_store_rel (&vm_registry_gate, ___VM_REGISTRY_OPEN);
  vm_memory_barrier ();
  vm_registry_flush (0);
}

static void vm_registry_writer_close (void)
{
  vm_word_store_rel (&vm_registry_gate, ___VM_REGISTRY_CLOSED);
}

static void vm_registry_interrupt (int code, int from_signal)
{
  if (code < 0 || code >= ___NB_INTRS)
    return;

  if (vm_registry_reader_begin ())
    {
      vm_registry_deliver_all_locked (code, from_signal);
      vm_registry_reader_end ();
      return;
    }

  {
    ___WORD bit = ___CAST(___WORD, 1) << code;
    ___WORD old = vm_word_load_acq (&vm_pending_interrupts);
    for (;;)
      {
        ___WORD found = vm_word_cas (&vm_pending_interrupts, old, old | bit);
        if (found == old)
          break;
        old = found;
      }
  }
  vm_memory_barrier ();
  vm_registry_flush (from_signal);
}

#ifndef ___SINGLE_VM

static ___BOOL vm_registry_contains (___virtual_machine_state vm)
{
  ___virtual_machine_state head = &___GSTATE->vmstate0;
  ___virtual_machine_state cursor = head;

  if (vm == NULL)
    return 0;

  do
    {
      if (cursor == vm)
        return cursor->lifecycle != NULL;
      cursor = cursor->next;
    }
  while (cursor != NULL && cursor != head);

  return 0;
}

static void vm_registry_publish (___virtual_machine_state vm)
{
  ___virtual_machine_state head = &___GSTATE->vmstate0;

  if (vm == head)
    {
      head->prev = head;
      head->next = head;
    }
  else
    {
      ___virtual_machine_state tail = head->prev;
      vm->prev = tail;
      vm->next = head;
      tail->next = vm;
      head->prev = vm;
    }
}

static void vm_registry_remove (___virtual_machine_state vm)
{
  if (vm->next != NULL && vm->prev != NULL)
    {
      vm->next->prev = vm->prev;
      vm->prev->next = vm->next;
    }
  vm->next = vm;
  vm->prev = vm;
}

#else

static void vm_registry_publish (___virtual_machine_state vm)
{
  (void)vm;
}

static void vm_registry_remove (___virtual_machine_state vm)
{
  (void)vm;
}

#endif

/*---------------------------------------------------------------------------*/

/*
 * Per-VM lifecycle allocation and parked child launch synchronization.
 */

static ___vm_lifecycle *vm_lifecycle_create (___virtual_machine_state vm)
{
  ___vm_lifecycle *life;

  life = ___CAST(___vm_lifecycle*, ___ALLOC_MEM (sizeof (*life)));
  if (life == NULL)
    return NULL;

  memset (life, 0, sizeof (*life));
  life->phase = ___VM_PHASE_INIT;
#ifndef ___SINGLE_THREADED_VMS
  life->resize_phase = ___RESIZE_PHASE_IDLE;
  life->launch_futex_seq = 0;
  ___MUTEX_INIT (life->launch_mut);
  ___CONDVAR_INIT (life->launch_cv);
  ___MUTEX_INIT (life->sync_part_mut);
  ___CONDVAR_INIT (life->sync_part_cv);
#endif

  vm->lifecycle = life;
  return life;
}

static void vm_lifecycle_destroy (___virtual_machine_state vm)
{
  ___vm_lifecycle *life = ___CAST(___vm_lifecycle*, vm->lifecycle);

  if (life == NULL)
    return;

#ifndef ___SINGLE_THREADED_VMS
  ___CONDVAR_DESTROY (life->launch_cv);
  ___MUTEX_DESTROY (life->launch_mut);
  ___CONDVAR_DESTROY (life->sync_part_cv);
  ___MUTEX_DESTROY (life->sync_part_mut);
#endif

  vm->lifecycle = NULL;
  ___FREE_MEM (life);
}

#ifndef ___SINGLE_THREADED_VMS

#if defined(___CONC_HAVE_U32_ATOMICS) && \
    (defined(___CONC_HAVE_DARWIN_FUTEX) || \
     defined(___CONC_HAVE_LINUX_FUTEX) || \
     defined(___CONC_HAVE_WIN32_FUTEX)) && \
    !defined(___USE_emulated_sync) && \
    !defined(___USE_sequential_sync)
#define ___VM_LAUNCH_USE_FUTEX 1
#endif

static ___WORD vm_launch_wait (___vm_lifecycle *life, int id)
{
  ___WORD st;

#ifdef ___VM_LAUNCH_USE_FUTEX
  while ((st = vm_word_load_acq (&life->slots[id].launch_state)) == ___LAUNCH_PARKED)
    {
      ___VOLATILE uint32_t *seq_p =
        ___CAST(___VOLATILE uint32_t*, &life->launch_futex_seq);
      uint32_t seq = ___CONC_U32_LOAD_ACQUIRE (seq_p);
      vm_memory_barrier ();
      if ((st = vm_word_load_acq (&life->slots[id].launch_state)) != ___LAUNCH_PARKED)
        break;
      ___CONC_FUTEX_WAIT_U32 (seq_p, seq);
    }
#else
  ___MUTEX_LOCK (life->launch_mut);
  while ((st = vm_word_load_acq (&life->slots[id].launch_state)) == ___LAUNCH_PARKED)
    ___CONDVAR_WAIT (life->launch_cv, life->launch_mut);
  ___MUTEX_UNLOCK (life->launch_mut);
#endif

  return st;
}

static void vm_launch_publish (___vm_lifecycle *life,
                               int first,
                               int target,
                               ___WORD state)
{
  int i;

#ifdef ___VM_LAUNCH_USE_FUTEX
  ___VOLATILE uint32_t *seq_p =
    ___CAST(___VOLATILE uint32_t*, &life->launch_futex_seq);
  for (i = first; i < target; i++)
    vm_word_store_rel (&life->slots[i].launch_state, state);
  vm_memory_barrier ();
  (void)___CONC_U32_FETCH_ADD_SEQ_CST (seq_p, 1u);
  ___CONC_FUTEX_WAKE_ALL_U32 (seq_p);
#else
  ___MUTEX_LOCK (life->launch_mut);
  for (i = first; i < target; i++)
    vm_word_store_rel (&life->slots[i].launch_state, state);
  ___CONDVAR_BROADCAST (life->launch_cv);
  ___MUTEX_UNLOCK (life->launch_mut);
#endif
}

#endif

/*---------------------------------------------------------------------------*/

/*
 * Cooperative Blocking-FFI Parking & Asymmetric Active-Subset Sync Handshake.
 *
 * Allows processors blocked inside long-running C FFI calls, OS I/O waits
 * (kevent/epoll_wait/select/MsgWaitForMultipleObjects), or idle futex waits
 * to park cooperatively in ~2 atomic operations without holding global locks.
 * Minor and Concurrent Major GCs snapshot only active non-parked processors
 * and proxy parked processors' frozen Scheme roots on the dynamic coordinator,
 * eliminating STW stalls from blocked native calls and sleeping idle cores.
 */

#define SYNC_OP_IDLE     0
#define SYNC_OP_RUNNING  1
#define SYNC_OP_DRAINING 2

#if defined(___CONC_HAVE_U32_ATOMICS) && \
    (defined(___CONC_HAVE_DARWIN_FUTEX) || \
     defined(___CONC_HAVE_LINUX_FUTEX) || \
     defined(___CONC_HAVE_WIN32_FUTEX)) && \
    !defined(___USE_emulated_sync) && \
    !defined(___USE_sequential_sync)
#define ___SYNC_USE_FUTEX 1
#endif

#ifndef ___SINGLE_THREADED_VMS

#ifdef ___SYNC_USE_FUTEX

#define SYNC_PART_LOCK(life) \
  ___conc_futex_mutex_lock (___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&(life)->sync_part_lock_)))
#define SYNC_PART_UNLOCK(life) \
  ___conc_futex_mutex_unlock (___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&(life)->sync_part_lock_)))
#define SYNC_PART_WAIT(life) \
  ___conc_futex_cond_wait ( \
    ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&(life)->sync_part_cv_seq_)), \
    ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&(life)->sync_part_lock_)))
#define SYNC_PART_BUMP(life) \
  ___conc_futex_cond_bump_locked (___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&(life)->sync_part_cv_seq_)))
#define SYNC_PART_WAKE(life, pv) \
  ___conc_futex_cond_wake_all_unlocked (___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&(life)->sync_part_cv_seq_)), (pv))
#define SYNC_BAR_LOCK(life) \
  ___conc_futex_mutex_lock (___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&(life)->sync_bar_lock_)))
#define SYNC_BAR_UNLOCK(life) \
  ___conc_futex_mutex_unlock (___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&(life)->sync_bar_lock_)))

static inline int sync_ffi_gate_try_enter (___vm_lifecycle *life)
{
  ___CONC_VOLATILE uint32_t *gp =
    ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&life->sync_ffi_gate_));
  uint32_t g = ___CONC_U32_LOAD_RELAXED (gp);
  for (;;)
    {
      if (g & 1u)
        return 0;
      if (___CONC_U32_CAS_ACQ (gp, &g, g + 2u))
        return 1;
    }
}

static inline void sync_ffi_gate_leave (___vm_lifecycle *life)
{
  ___CONC_VOLATILE uint32_t *gp =
    ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&life->sync_ffi_gate_));
  uint32_t prev = ___CONC_U32_FETCH_SUB_RELEASE (gp, 2u);
  if (___EXPECT_FALSE(prev == 3u))
    ___CONC_FUTEX_WAKE_ALL_U32 (gp);
}

static inline void sync_ffi_gate_lock_and_drain (___vm_lifecycle *life)
{
  ___CONC_VOLATILE uint32_t *gp =
    ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&life->sync_ffi_gate_));
  uint32_t g = ___CONC_U32_FETCH_OR_ACQ_REL (gp, 1u);
  if (___EXPECT_FALSE((g & ~1u) != 0u))
    {
      unsigned int spins = 0u;
      while (((g = ___CONC_U32_LOAD_ACQUIRE (gp)) & ~1u) != 0u)
        {
          if (spins < 128u)
            {
              ___CPU_RELAX ();
              spins++;
            }
          else
            ___CONC_FUTEX_WAIT_U32 (gp, g);
        }
    }
}

static inline void sync_ffi_gate_unlock (___vm_lifecycle *life)
{
  ___CONC_VOLATILE uint32_t *gp =
    ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&life->sync_ffi_gate_));
  (void)___CONC_U32_FETCH_AND_RELEASE (gp, ~1u);
}

#define SYNC_OP_STATE_LOAD_ACQ(life) \
  ___CONC_U32_LOAD_ACQUIRE (___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&(life)->sync_op_state_u32_)))
#define SYNC_OP_STATE_STORE_REL(life, val) \
  ___CONC_U32_STORE_RELEASE (___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR (&(life)->sync_op_state_u32_)), ___CAST(uint32_t, (val)))

#else

#define SYNC_PART_LOCK(life)      ___MUTEX_LOCK ((life)->sync_part_mut)
#define SYNC_PART_UNLOCK(life)    ___MUTEX_UNLOCK ((life)->sync_part_mut)
#define SYNC_PART_WAIT(life)      ___CONDVAR_WAIT ((life)->sync_part_cv, (life)->sync_part_mut)
#define SYNC_PART_BUMP(life)      (___CONDVAR_BROADCAST ((life)->sync_part_cv), 0u)
#define SYNC_PART_WAKE(life, pv)  ((void)(life), (void)(pv))
#define SYNC_BAR_LOCK(life)       ___MUTEX_LOCK ((life)->sync_part_mut)
#define SYNC_BAR_UNLOCK(life)     ___MUTEX_UNLOCK ((life)->sync_part_mut)
#define sync_ffi_gate_try_enter(life)      ((void)(life), 0)
#define sync_ffi_gate_leave(life)          ((void)(life))
#define sync_ffi_gate_lock_and_drain(life) ((void)(life))
#define sync_ffi_gate_unlock(life)         ((void)(life))
#define SYNC_OP_STATE_LOAD_ACQ(life)       ((life)->sync_op_state)
#define SYNC_OP_STATE_STORE_REL(life, val) ((void)(life), (void)(val))

#endif /* ___SYNC_USE_FUTEX */

#define SYNC_PARKED_LOAD(life, idx)       (___AW_LOAD_ACQUIRE (&(life)->sync_parked[(idx)]) != 0)
#define SYNC_PARKED_STORE(life, idx, val) ___AW_STORE_RELEASE (&(life)->sync_parked[(idx)], ___CAST(___WORD, (val)))
#define SYNC_PARKED_COUNT_LOAD(life)      ___CAST(int, ___AW_LOAD_ACQUIRE (&(life)->sync_parked_count))
#define SYNC_PARKED_COUNT_INC(life)       ((void)___AW_FETCH_ADD_ACQ_REL (&(life)->sync_parked_count, 1))
#define SYNC_PARKED_COUNT_DEC(life)       ((void)___AW_FETCH_ADD_ACQ_REL (&(life)->sync_parked_count, -1))

static void sync_op_leave (___virtual_machine_state ___vms)
{
  ___vm_lifecycle *life = ___vms ? ___CAST(___vm_lifecycle*, ___vms->lifecycle) : NULL;
  uint32_t wake_prev = 0u;

  if (life == NULL)
    return;

  SYNC_PART_LOCK (life);
  if (life->sync_op_state == SYNC_OP_RUNNING)
    {
      life->sync_op_state = SYNC_OP_DRAINING;
      SYNC_OP_STATE_STORE_REL (life, SYNC_OP_DRAINING);
    }
  if (life->sync_active_remaining > 0)
    life->sync_active_remaining--;
  if (life->sync_active_remaining == 0)
    {
      life->sync_op_state = SYNC_OP_IDLE;
      SYNC_OP_STATE_STORE_REL (life, SYNC_OP_IDLE);
      life->sync_enlisted_idle_count = 0;
      ___WORD_STORE_RELEASE (&life->sync_use_active_barrier, 0);
      if (life->sync_block_new_parks == 0)
        sync_ffi_gate_unlock (life);
      wake_prev = SYNC_PART_BUMP (life);
    }
  SYNC_PART_UNLOCK (life);
  SYNC_PART_WAKE (life, wake_prev);
}

static void raise_sync_op_interrupt_targets (___virtual_machine_state ___vms,
                                             const unsigned char *targets,
                                             int n)
{
  int i;

  if (!vm_members_reader_begin (___vms))
    {
      ___raise_interrupt_vmstate (___vms, ___INTR_SYNC_OP);
      return;
    }

  for (i = n - 1; i >= 0; i--)
    if (targets[i])
      ___raise_interrupt_pstate (___PSTATE_FROM_PROCESSOR_ID (i, ___vms), ___INTR_SYNC_OP);

  vm_members_reader_end (___vms);
}

#endif /* !___SINGLE_THREADED_VMS */


int ___sync_processor_active
   ___P((___virtual_machine_state ___vms,
         int id),
        (___vms,
         id)
___virtual_machine_state ___vms;
int id;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___vm_lifecycle *life = ___vms ? ___CAST(___vm_lifecycle*, ___vms->lifecycle) : NULL;
  if (life != NULL &&
      ___WORD_LOAD_ACQUIRE (&life->sync_use_active_barrier) != 0 &&
      id >= 0 && id < ___MAX_PROCESSORS)
    return life->sync_active[id] != 0;
#else
  (void)___vms;
  (void)id;
#endif
  return 1;
}


int ___sync_coordinator_id
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___vm_lifecycle *life = ___vms ? ___CAST(___vm_lifecycle*, ___vms->lifecycle) : NULL;
  if (life != NULL &&
      ___WORD_LOAD_ACQUIRE (&life->sync_use_active_barrier) != 0)
    return life->sync_coord_id;
#else
  (void)___vms;
#endif
  return 0;
}


int ___sync_active_count
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___vm_lifecycle *life = ___vms ? ___CAST(___vm_lifecycle*, ___vms->lifecycle) : NULL;
  if (life != NULL &&
      ___WORD_LOAD_ACQUIRE (&life->sync_use_active_barrier) != 0 &&
      life->sync_active_count > 0)
    return life->sync_active_count;
  return ___vms ? vm_int_load_acq (&___vms->processor_count) : 1;
#else
  (void)___vms;
  return 1;
#endif
}


int ___sync_active_mutator_count
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#ifndef ___SINGLE_THREADED_VMS
  int np = ___vms ? vm_int_load_acq (&___vms->processor_count) : 1;
  ___vm_lifecycle *life = ___vms ? ___CAST(___vm_lifecycle*, ___vms->lifecycle) : NULL;
  if (life != NULL && np > 1)
    {
      int active;
      if (SYNC_OP_STATE_LOAD_ACQ (life) != SYNC_OP_IDLE)
        {
          int stw_n = (___WORD_LOAD_ACQUIRE (&life->sync_use_active_barrier) != 0 &&
                       life->sync_active_count > 0)
                      ? life->sync_active_count
                      : np;
          active = stw_n - life->sync_enlisted_idle_count;
        }
      else
        {
          int parked = SYNC_PARKED_COUNT_LOAD (life);
          active = np - parked;
        }
      return (active > 1) ? active : 1;
    }
  return np;
#else
  (void)___vms;
  return 1;
#endif
}


int ___sync_active_rank
   ___P((___virtual_machine_state ___vms,
         int id),
        (___vms,
         id)
___virtual_machine_state ___vms;
int id;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___vm_lifecycle *life = ___vms ? ___CAST(___vm_lifecycle*, ___vms->lifecycle) : NULL;
  if (life != NULL &&
      ___WORD_LOAD_ACQUIRE (&life->sync_use_active_barrier) != 0 &&
      id >= 0 && id < ___MAX_PROCESSORS)
    return life->sync_active_rank[id];
#else
  (void)___vms;
#endif
  return id;
}


int ___sync_processor_parked
   ___P((___virtual_machine_state ___vms,
         int id),
        (___vms,
         id)
___virtual_machine_state ___vms;
int id;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___vm_lifecycle *life = ___vms ? ___CAST(___vm_lifecycle*, ___vms->lifecycle) : NULL;
  if (life != NULL && id >= 0 && id < ___MAX_PROCESSORS)
    return SYNC_PARKED_LOAD (life, id) ? 1 : 0;
#else
  (void)___vms;
  (void)id;
#endif
  return 0;
}


int ___sync_try_lock_parked_proxy
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___vm_lifecycle *life = ___vms ? ___CAST(___vm_lifecycle*, ___vms->lifecycle) : NULL;
  if (life == NULL)
    return 0;
  SYNC_PART_LOCK (life);
  if (life->sync_op_state != SYNC_OP_IDLE)
    {
      SYNC_PART_UNLOCK (life);
      return 0;
    }
  sync_ffi_gate_lock_and_drain (life);
  return 1;
#else
  (void)___vms;
  return 1;
#endif
}


void ___sync_unlock_parked_proxy
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___vm_lifecycle *life = ___vms ? ___CAST(___vm_lifecycle*, ___vms->lifecycle) : NULL;
  if (life == NULL)
    return;
  if (life->sync_block_new_parks == 0)
    sync_ffi_gate_unlock (life);
  SYNC_PART_UNLOCK (life);
#else
  (void)___vms;
#endif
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

  if (___ps == NULL || ___ps != ___PSTATE)
    return;

  if (___ps->ffi_park_depth > 0)
    {
      ___ps->ffi_park_depth++;
      return;
    }

  ___vms = ___VMSTATE_FROM_PSTATE (___ps);
  life = ___vms ? ___CAST(___vm_lifecycle*, ___vms->lifecycle) : NULL;
  id = ___PROCESSOR_ID (___ps, ___vms);
  if (life == NULL || id < 0 || id >= vm_int_load_acq (&___vms->processor_count))
    return;

  /* Release any solo-mutator lease before parking so relaxed heap stores are
   * globally ordered before this processor sleeps or another core runs. */
  ___vm_revoke_solo_lease_self (___ps);

  /* Service any pending asynchronous Major GC handshake while registers are flushed. */
  ___gc_poll_async_major_handshake (___ps, 1);

  /* Lock-free idle-path fast path: parks in 2 atomics without acquiring
   * SYNC_PART_LOCK whenever no sync_op or resize park-block is active. */
  if (sync_ffi_gate_try_enter (life))
    {
      SYNC_PARKED_STORE (life, id, 1);
      SYNC_PARKED_COUNT_INC (life);
      ___ps->ffi_park_depth = 1;
      sync_ffi_gate_leave (life);
      return;
    }

  for (;;)
    {
      SYNC_PART_LOCK (life);
      if (life->sync_op_state == SYNC_OP_RUNNING && life->sync_active[id])
        {
          /* An active sync_op already snapshotted this processor: service it first. */
          SYNC_PART_UNLOCK (life);
          service_sync_op (___PSPNC);
          continue;
        }
      if (life->sync_op_state != SYNC_OP_IDLE || life->sync_block_new_parks > 0)
        {
          SYNC_PART_WAIT (life);
          SYNC_PART_UNLOCK (life);
          continue;
        }
      SYNC_PARKED_STORE (life, id, 1);
      SYNC_PARKED_COUNT_INC (life);
      ___ps->ffi_park_depth = 1;
      SYNC_PART_UNLOCK (life);
      return;
    }
#else
  if (___ps != NULL)
    ___ps->ffi_park_depth++;
#endif
}


#ifndef ___SINGLE_THREADED_VMS
static inline void ffi_try_reacquire_solo_lease
   ___P((___processor_state ___ps,
         ___virtual_machine_state ___vms),
        (___ps,
         ___vms)
___processor_state ___ps;
___virtual_machine_state ___vms;)
{
  if (___ps->mem.smp_active_ != 0 &&
      ___ps->mem.wb_solo_lease_ == 0 &&
      ___ps->zero_gc_region_depth_ == 0 &&
      ___ps->mem.satb_active_ == 0 &&
      ___AW_LOAD_RELAXED (&___vms->untimed_idle_count_) == ___vms->processor_count - 1)
    ___vm_try_acquire_solo_lease (___ps);
}
#endif


___EXP_FUNC(void,___leave_blocking_ffi)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___virtual_machine_state ___vms;
  ___vm_lifecycle *life;
  int id;
  uint32_t wake_prev = 0u;

  if (___ps == NULL || ___ps != ___PSTATE)
    return;

  if (___ps->ffi_park_depth <= 0 ||
      ___ps->ffi_park_depth <= ___ps->zero_gc_region_depth_)
    return;

  if (___ps->ffi_park_depth > 1)
    {
      ___ps->ffi_park_depth--;
      return;
    }

  ___vms = ___VMSTATE_FROM_PSTATE (___ps);
  life = ___vms ? ___CAST(___vm_lifecycle*, ___vms->lifecycle) : NULL;
  id = ___PROCESSOR_ID (___ps, ___vms);
  if (life == NULL || id < 0 || id >= ___MAX_PROCESSORS)
    {
      ___ps->ffi_park_depth = 0;
      return;
    }

  /* Lock-free idle-path fast path: unparks and adopts active Concurrent SATB
   * phase via Dekker SeqCst fence without acquiring SYNC_PART_LOCK. */
  if (sync_ffi_gate_try_enter (life))
    {
      ___WORD mph;
      if (SYNC_PARKED_LOAD (life, id))
        {
          SYNC_PARKED_STORE (life, id, 0);
          SYNC_PARKED_COUNT_DEC (life);
        }
      ___SHARED_MEMORY_BARRIER();
      ___ps->ffi_park_depth = 0;
      mph = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
      ___ps->mem.satb_active_ = ___GC_MAJOR_PHASE_SATB_MODE (mph);
      ___ps->mem.wb_tier_silent_ =
        (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY &&
         ___vms->processor_count <= 1 &&
         ___vms->mem.nb_msections_mature_ == 0 &&
         ___vms->mem.nb_msections_survivor_ == 0 &&
         ___ps->mem.satb_active_ == 0) ? 1 : 0;
      ___GC_SYNC_WB_FLAGS (___ps);
      sync_ffi_gate_leave (life);
      if (___EXPECT_FALSE(mph >= ___GC_MAJOR_IM_SYNC1))
        ___gc_poll_async_major_handshake (___ps, 1);
      ffi_try_reacquire_solo_lease (___ps, ___vms);
      return;
    }

  {
    unsigned int spins = 0u;
    while (SYNC_OP_STATE_LOAD_ACQ (life) != SYNC_OP_IDLE && spins < 1024u)
      {
        ___CPU_RELAX ();
        spins++;
      }
  }

  if (sync_ffi_gate_try_enter (life))
    {
      ___WORD mph;
      if (SYNC_PARKED_LOAD (life, id))
        {
          SYNC_PARKED_STORE (life, id, 0);
          SYNC_PARKED_COUNT_DEC (life);
        }
      ___SHARED_MEMORY_BARRIER();
      ___ps->ffi_park_depth = 0;
      mph = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
      ___ps->mem.satb_active_ = ___GC_MAJOR_PHASE_SATB_MODE (mph);
      ___ps->mem.wb_tier_silent_ =
        (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY &&
         ___vms->processor_count <= 1 &&
         ___vms->mem.nb_msections_mature_ == 0 &&
         ___vms->mem.nb_msections_survivor_ == 0 &&
         ___ps->mem.satb_active_ == 0) ? 1 : 0;
      ___GC_SYNC_WB_FLAGS (___ps);
      sync_ffi_gate_leave (life);
      if (___EXPECT_FALSE(mph >= ___GC_MAJOR_IM_SYNC1))
        ___gc_poll_async_major_handshake (___ps, 1);
      ffi_try_reacquire_solo_lease (___ps, ___vms);
      return;
    }

  SYNC_PART_LOCK (life);
  while (life->sync_op_state != SYNC_OP_IDLE)
    SYNC_PART_WAIT (life);
  if (SYNC_PARKED_LOAD (life, id))
    {
      SYNC_PARKED_STORE (life, id, 0);
      SYNC_PARKED_COUNT_DEC (life);
    }
  ___SHARED_MEMORY_BARRIER();
  ___ps->ffi_park_depth = 0;
  /* Adopt active Concurrent SATB Major GC phase strictly before returning to Scheme. */
  {
    ___WORD mph = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
    ___ps->mem.satb_active_ = ___GC_MAJOR_PHASE_SATB_MODE (mph);
    ___ps->mem.wb_tier_silent_ =
      (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY &&
       ___vms->processor_count <= 1 &&
       ___vms->mem.nb_msections_mature_ == 0 &&
       ___vms->mem.nb_msections_survivor_ == 0 &&
       ___ps->mem.satb_active_ == 0) ? 1 : 0;
    ___GC_SYNC_WB_FLAGS (___ps);
    if (life->sync_block_new_parks > 0)
      wake_prev = SYNC_PART_BUMP (life);
    SYNC_PART_UNLOCK (life);
    SYNC_PART_WAKE (life, wake_prev);
    if (___EXPECT_FALSE(mph >= ___GC_MAJOR_IM_SYNC1))
      ___gc_poll_async_major_handshake (___ps, 1);
    ffi_try_reacquire_solo_lease (___ps, ___vms);
  }
#else
  if (___ps != NULL && ___ps->ffi_park_depth > 0)
    ___ps->ffi_park_depth--;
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
  if (___ps == NULL || depth <= 0)
    return;
  ___enter_blocking_ffi (___ps);
  if (___ps->ffi_park_depth > 0)
    ___ps->ffi_park_depth = depth;
}


int ___leave_blocking_ffi_all
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  int saved;
  if (___ps == NULL || ___ps->ffi_park_depth <= 0)
    return 0;
  saved = ___ps->ffi_park_depth;
  ___ps->ffi_park_depth = 1;
  ___leave_blocking_ffi (___ps);
  return saved;
}

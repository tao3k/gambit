/* Hardware-parameterized contraction and Major-phase-cut budget gate:
 * prevents single-mutator Eden refill from burning through dozens of bloated
 * free msections when a Major phase cut (Remark or dead-section sweep) or
 * post-spike contraction cooldown (`low_water_streak_ > 0`) is already due. */
static inline ___BOOL gc_contraction_or_major_cut_due
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___WORD mphase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
  if (mphase == ___GC_MAJOR_RM_SYNC1 &&
      ___WORD_LOAD_ACQUIRE(&___vms->mem.major_hs_rm1_ready_) != 0)
    return 1;
  if (mphase == ___GC_MAJOR_IDLE)
    {
      if (___vms->mem.major_deferred_compact_pending_ != 0 ||
          ___vms->mem.major_sweep_collapsed_ != 0)
        return 1;
      if (___vms->mem.low_water_streak_ > 0u &&
          !___GSTATE->mem.min_heap_explicit)
        {
          int satb_floor = gc_policy_satb_min_mature_sections (___vms->mem.l2_sections_);
          int assigned_young =
            ___vms->mem.nb_msections_assigned_ -
            ___vms->mem.nb_msections_mature_ -
            ___vms->mem.nb_msections_survivor_ -
            ___vms->mem.nb_msections_stacks_;
          if (assigned_young >= satb_floor)
            return 1;
        }
    }
  return 0;
}


/* Hardware-parameterized multi-mutator L2 nursery section cap: prevents warm
 * leftover tail sections from accumulating 30-50 MiB of multi-core Eden that
 * would pause all active mutators for > 1 ms during high-survival copying. */
static inline ___BOOL gc_multi_mutator_young_budget_reached
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int active_muts;
  int l2_unit;
  int max_young_secs;
  int assigned_young;

  if (___vms->processor_count <= 1 ||
      ___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY ||
      ___GSTATE->mem.min_heap_explicit ||
      ___GSTATE->setup_params.nursery_kib > 8 * 1024)
    return 0;

  active_muts = ___sync_active_mutator_count (___vms);
  if (active_muts <= 1)
    return 0;

  max_young_secs = gc_policy_multi_mutator_young_budget_secs
    (active_muts,
     ___vms->mem.nb_msections_mature_,
     ___vms->mem.l2_sections_,
     ___vms->mem.soft_cap_sections_,
     ___vms->mem.minor_surv_rate_ema_);

  if (___vms->mem.gc_pause_budget_us_ > 0 &&
      ___vms->mem.gc_copy_rate_wpus_ewma_ > 0)
    {
      int sla_secs = gc_policy_pause_sla_nursery_cap_secs
        (___vms->mem.gc_pause_budget_us_,
         ___vms->mem.gc_root_overhead_us_ewma_,
         ___vms->mem.gc_copy_rate_wpus_ewma_,
         ___vms->mem.minor_surv_rate_ema_,
         active_muts);
      if (sla_secs > 0 && sla_secs < max_young_secs)
        max_young_secs = sla_secs;
    }

  assigned_young =
    ___vms->mem.nb_msections_assigned_ -
    ___vms->mem.nb_msections_mature_ -
    ___vms->mem.nb_msections_survivor_ -
    ___vms->mem.nb_msections_stacks_;
  return (assigned_young >= max_young_secs);
}


#ifdef ___DEBUG_HEAP_LIMIT

___BOOL ___heap_limit_debug
   ___P((___PSD
         int line,
         char *file),
        (___PSV
         line,
         file)
___PSDKR
int line;
char *file;)

#else

___BOOL ___heap_limit
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)

#endif
{
  ___PSGET

  /*
   * In a multithreaded VM, the function ___heap_limit can be called
   * concurrently by multiple processors. The VM level memory allocation
   * lock is used to implement a critical section.
   */

  /* Recover processor's stack and heap pointers */

  alloc_stack_ptr = ___ps->fp;
  alloc_heap_ptr  = ___ps->hp;

  if (___EXPECT_FALSE(___AW_LOAD_RELAXED(&___ps->unnotified_local_work_) != 0))
    ___vm_flush_unnotified_local_work (___ps);

#ifdef ___DEBUG_HEAP_LIMIT
  ___ps->heap_limit_line = line;
  ___ps->heap_limit_file = file;
#endif

#ifdef ENABLE_CONSISTENCY_CHECKS
  if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1)
    check_fudge_used (___PSPNC);
#endif

  /*
   * Zero-STW per-core local nursery fast-path gate (DLG / Marlow ISMM'11):
   * On multi-processor VMs (processor_count > 1), when this processor's single
   * private young msection has zero off-nursery escapes, request a register-
   * flushed entry into ___garbage_collect so ___gc_try_local_nursery_collect
   * reclaims dead local garbage in-place WITHOUT acquiring ALLOC_MEM_LOCK or
   * pausing sibling processors. On single-processor VMs (p1), using the full
   * multi-section young nursery avoids premature 500 KiB local-flip tenuring
   * with zero sibling pause benefit.
   */
  if (___VMSTATE_FROM_PSTATE(___ps)->processor_count > 1 &&
      ___VMSTATE_FROM_PSTATE(___ps)->mem.gc_tier_ != ___GC_TIER_FLAT_COPY &&
      ___WORD_LOAD_RELAXED(&___ps->mem.local_young_escaped_) == 0 &&
      ___ps->mem.young_still_has_ptrs_ == 0 &&
      words_still_objs_deferred <= (___MSECTION_SIZE >> 1) &&
      heap_msection != 0 &&
      heap_msection != stack_msection &&
      heap_msection->gc_gen == 0 &&
      heap_msection->gc_full_span == 0 &&
      alloc_heap_ptr > alloc_heap_limit - ___MSECTION_FUDGE &&
      alloc_heap_ptr <= alloc_heap_start + (___MSECTION_SIZE >> 1) &&
      local_nursery_stack_chain_valid (___ps) &&
      (___UNTAG(nonexecutable_wills) == 0 ||
       ___UNTAG(nonexecutable_wills) < alloc_heap_start ||
       ___UNTAG(nonexecutable_wills) >= alloc_heap_ptr) &&
      (___UNTAG(executable_wills) == 0 ||
       ___UNTAG(executable_wills) < alloc_heap_start ||
       ___UNTAG(executable_wills) >= alloc_heap_ptr) &&
      local_nursery_private_roots_valid (___ps))
    {
      ___ps->mem.gc_local_eligible_ = 1;
      gc_bool_store_relaxed (&gc_triggered_by_limit, 1);
      return 1;
    }

  {
    /*
     * Get a new heap msection.
     */

    ___msection *ms = msection_free_list;

    if (!gc_contraction_or_major_cut_due (___VMSTATE_FROM_PSTATE(___ps)) &&
        stack_msection != heap_msection &&
        ms != NULL)
      {
        /* we can reuse an existing one */

        msection_free_list = ___CAST(___msection*,ms->base[0]);

        set_heap_msection (___ps, ms);
      }
    else
      {
        /* we need to allocate a new msection */

        ALLOC_MEM_LOCK();

        if (
#ifdef CALL_GC_FREQUENTLY
            --___gc_calls_to_punt >= 0 &&
#endif
            !gc_contraction_or_major_cut_due (___VMSTATE_FROM_PSTATE(___ps)) &&
            !gc_multi_mutator_young_budget_reached (___VMSTATE_FROM_PSTATE(___ps)) &&
            compute_free_msection_pool_words() >= ___MSECTION_SIZE &&
            compute_free_heap_space_approximately() >= ___MSECTION_SIZE)
          {
            if (alloc_heap_ptr > alloc_heap_limit - ___MSECTION_FUDGE)
              next_heap_msection_without_locking (___ps);

            ALLOC_MEM_UNLOCK();
          }
        else
          {
            ALLOC_MEM_UNLOCK();

            gc_bool_store_relaxed (&gc_triggered_by_limit, 1);

            return 1; /* trigger GC */
          }
      }
  }

  prepare_mem_pstate (___ps);

  {
    ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
    ___WORD mphase;
#ifndef ___SINGLE_THREADED_VMS
    if (___EXPECT_FALSE(___AW_LOAD_ACQUIRE (&___vms->solo_lease_revoke_req_) != 0))
      ___vm_revoke_solo_lease_self (___ps);
    else if (___ps->mem.wb_solo_lease_ == 0 &&
             ___ps->mem.smp_active_ != 0 &&
             ___AW_LOAD_RELAXED (&___vms->untimed_idle_count_) == ___vms->processor_count - 1)
      ___vm_try_acquire_solo_lease (___ps);
#endif
    /* ___heap_limit may be invoked from rest-param handlers before unframed
     * call arguments are popped; pass regs_flushed=0 so IM_SYNC2 defers stack
     * root scanning to ___stack_limit / ___garbage_collect. */
    ___gc_poll_async_major_handshake (___ps, 0);
    mphase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
    if (mphase == ___GC_MAJOR_CONCURRENT_MARK)
      {
        major_mark_step (___ps, major_mutator_mark_budget (___vms));
        if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) == 0)
          (void)major_async_try_initiate_rm (___ps, 0);
        if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_RM_SYNC1 &&
            ___WORD_LOAD_ACQUIRE(&___vms->mem.major_hs_rm1_ready_) != 0)
          {
            gc_bool_store_relaxed (&gc_triggered_by_limit, 1);
            return 1;
          }
      }
    else if (mphase == ___GC_MAJOR_RM_SYNC1 &&
             ___WORD_LOAD_ACQUIRE(&___vms->mem.major_hs_rm1_ready_) != 0)
      {
        gc_bool_store_relaxed (&gc_triggered_by_limit, 1);
        return 1;
      }
    else if (mphase == ___GC_MAJOR_CONCURRENT_SWEEP)
      {
        major_sweep_step (___ps, 4);
        if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_SWEEP &&
            major_sweep_is_complete (___vms) &&
            !major_async_try_finalize_sweep (___ps))
          {
            gc_bool_store_relaxed (&gc_triggered_by_limit, 1);
            return 1;
          }
      }
    else if (mphase == ___GC_MAJOR_IDLE && major_async_should_start_im (___vms))
      {
        (void)major_async_try_initiate_im (___ps, 0);
      }
  }

  return 0;
}


/*---------------------------------------------------------------------------*/


___F64 ___bytes_allocated
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);

  /* Recover processor's stack and heap pointers */

  alloc_stack_ptr = ___ps->fp;
  alloc_heap_ptr  = ___ps->hp;

  if (___vms->processor_count <= 1)
    return bytes_allocated_minus_occupied + bytes_occupied(___ps);

  /* On SMP VMs, return the monotonic VM-wide retired allocation counter
   * (exact across all processors at STW GC + zero-STW local nursery flips)
   * plus this processor's currently live young allocation bump, preventing
   * negative deltas when a thread migrates across processors. */
  return ___CAST(___F64, ___gc_atomic_u64_load_acquire (&___vms->mem.vm_gc_alloc_snapshot_bytes_)) +
         ___CAST(___F64, ___gc_atomic_u64_load_relaxed (&___vms->mem.vm_local_alloc_since_gc_bytes_)) +
         bytes_occupied(___ps);
}


int ___gc_stw_enlist_idle_workers
   ___P((___virtual_machine_state ___vms,
         int avail_idle_parked),
        (___vms,
         avail_idle_parked)
___virtual_machine_state ___vms;
int avail_idle_parked;)
{
  int np;
  int active_muts;
  int assigned;
  int non_young;
  int young_secs;
  int work_secs;
  ___BOOL explicit_or_full = 0;

  if (___vms == 0 || avail_idle_parked <= 0 || ___vms->mem.the_msections_ == 0)
    return 0;
  np = ___vms->processor_count;
  if (np <= 1)
    return 0;
  active_muts = (np > avail_idle_parked) ? (np - avail_idle_parked) : 1;

  if (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY ||
      ___vms->mem.major_deferred_compact_pending_ != 0 ||
      ___vms->mem.major_sync_immix_pending_ != 0)
    explicit_or_full = 1;
  else
    {
      int p;
      ___BOOL limit_trig = 0;
      for (p = 0; p < np; p++)
        if (gc_bool_load_relaxed (&___PSTATE_FROM_PROCESSOR_ID(p, ___vms)->mem.gc_triggered_by_limit_))
          {
            limit_trig = 1;
            break;
          }
      if (!limit_trig)
        explicit_or_full = 1;
    }

  assigned = gc_int_load_relaxed (&___vms->mem.nb_msections_assigned_);
  non_young =
    ___vms->mem.nb_msections_mature_ +
    ___vms->mem.nb_msections_survivor_ +
    gc_int_load_relaxed (&___vms->mem.nb_msections_stacks_);
  young_secs = (assigned > non_young) ? (assigned - non_young) : 1;

  if (explicit_or_full)
    {
      /* Estimate actual live/assigned Full GC work (excluding empty free/headroom
       * and stack-only sections) so tiny explicit (##gc) pauses do not wake idle
       * cores to fragment <1 MiB live sets across multiple destination sections. */
      int still_secs =
        ___CAST(int, gc_occupied_words_still_load (___vms) / ___MSECTION_SIZE);
      work_secs = ___vms->mem.nb_msections_mature_ +
                  ___vms->mem.nb_msections_survivor_ +
                  young_secs +
                  still_secs;
    }
  else
    {
      int dirty_secs =
        (___WORD_LOAD_RELAXED(&___vms->mem.dirty_sec_hint_overflow_) != 0)
        ? ___vms->mem.nb_msections_mature_
        : ___CAST(int, ___WORD_LOAD_RELAXED(&___vms->mem.dirty_sec_hint_count_));
      work_secs = young_secs + dirty_secs + ___vms->mem.nb_msections_survivor_;

      if (active_muts <= 1 && ___vms->mem.nb_msections_mature_ > 0)
        {
          int l2_s = (___vms->mem.l2_sections_ > 0) ? ___vms->mem.l2_sections_ : 1;
          ___SIZE_TS total_mat =
            ___vms->mem.occupied_words_mature_movable_ +
            gc_occupied_words_still_load (___vms);
          ___SIZE_TS min_pac = gc_policy_major_min_pacing_words (l2_s, 0);
          ___SIZE_TS pac = total_mat << 2;
          ___SIZE_TS churn =
            ___CAST(___SIZE_TS, ___WORD_LOAD_RELAXED(&___vms->mem.minor_young_words_since_major_)) +
            ___CAST(___SIZE_TS, young_secs) * (___MSECTION_SIZE >> 1);
          if (pac < min_pac)
            pac = min_pac;
          if ((___vms->mem.major_trigger_mature_sections_ > 0 &&
               ___vms->mem.nb_msections_mature_ >= ___vms->mem.major_trigger_mature_sections_) ||
              churn >= pac)
            work_secs += ___vms->mem.nb_msections_mature_;
        }
    }

  return gc_policy_stw_enlist_idle_workers (work_secs,
                                            ___vms->mem.l2_sections_,
                                            active_muts,
                                            avail_idle_parked);
}


/*---------------------------------------------------------------------------*/

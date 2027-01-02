/*---------------------------------------------------------------------------*/
/* Heap history, processor/VM memory initialization, VM shrink handoff,
 * and memory teardown. */

___HIDDEN ___SIZE_TS max_target_heap_space_in_recent_history
    ___P((___virtual_machine_state ___vms),
         (___vms)
___virtual_machine_state ___vms;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var
  ___SIZE_TS max_target_heap_space = 0;
#if ___TARGET_HEAP_SPACE_HIST_LENGTH > 0
  int i;
  for (i=0; i<___TARGET_HEAP_SPACE_HIST_LENGTH; i++)
    if (target_heap_space_hist[i] > max_target_heap_space)
      max_target_heap_space = target_heap_space_hist[i];
#endif
  return max_target_heap_space;
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}

___HIDDEN void add_to_target_heap_space_history
    ___P((___virtual_machine_state ___vms,
          ___SIZE_TS target_heap_space),
         (___vms,
          target_heap_space)
___virtual_machine_state ___vms;
___SIZE_TS target_heap_space;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var
#if ___TARGET_HEAP_SPACE_HIST_LENGTH > 0
  target_heap_space_hist_last =
    (target_heap_space_hist_last+1) % ___TARGET_HEAP_SPACE_HIST_LENGTH;

  target_heap_space_hist[target_heap_space_hist_last] = target_heap_space;

#endif
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}

___HIDDEN void decay_target_heap_space_history
    ___P((___virtual_machine_state ___vms,
          ___SIZE_TS target_heap_space,
          ___BOOL force_contract),
         (___vms,
          target_heap_space,
          force_contract)
___virtual_machine_state ___vms;
___SIZE_TS target_heap_space;
___BOOL force_contract;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var
#if ___TARGET_HEAP_SPACE_HIST_LENGTH > 0
  int i;

  for (i = 0; i < ___TARGET_HEAP_SPACE_HIST_LENGTH; i++)
    target_heap_space_hist[i] =
      gc_decay_history_entry (target_heap_space_hist[i],
                              target_heap_space,
                              force_contract);

#endif
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}

___HIDDEN ___SIZE_TS adjust_heap
   ___P((___SIZE_TS live),
        (live)
___SIZE_TS live;)
{
  ___SIZE_TS target_heap_space = live;

  if (___GSTATE->setup_params.adjust_heap_hook != 0)
    target_heap_space = ___GSTATE->setup_params.adjust_heap_hook (live);
  else
    {
      int eff_pct = gc_adaptive_live_percent
        (___GSTATE->mem.live_percent_explicit,
         ___GSTATE->setup_params.live_percent,
         live,
         gc_os_phys_memory_bytes (),
         gc_os_cpu_count (),
         ___GSTATE->setup_params.max_heap);

      if (eff_pct > 0 && eff_pct < 100)
        target_heap_space = live / eff_pct * 100;
    }

  SET_MAX(target_heap_space,
          ___CAST(___SIZE_TS,(___GSTATE->setup_params.min_heap >> ___LWS)));

  return target_heap_space;
}

___HIDDEN void prepare_mem_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SIZE_TS avail;
  ___SIZE_TS stack_avail;
  ___SIZE_TS stack_left_before_fudge;
  ___SIZE_TS heap_avail;
  ___SIZE_TS heap_left_before_fudge;

#ifdef ___CALL_GC_FREQUENTLY
  avail = 0;
  ___ps->mem.gc_calls_to_punt_ = 2000;
#else
  {
    ___SIZE_TS raw_free = compute_free_heap_space_approximately();
    /* When raw_free >= 0 and this processor owns disjoint stack/heap msections,
     * both sections are already accounted for in nb_msections_assigned: allow
     * full use of the already-assigned nursery half instead of clamping to
     * raw_free/4 under tight max_heap. */
    if (raw_free >= 0 && heap_msection != 0 && stack_msection != heap_msection)
      avail = ___MSECTION_SIZE << 1;
    else
      {
        avail = raw_free / 2;
        SET_MAX(avail,0);
      }
  }
#endif
  stack_avail = avail/2;
  stack_left_before_fudge = (alloc_stack_ptr - alloc_stack_limit)
                            - ___MSECTION_FUDGE;

  ___ps->fp = alloc_stack_ptr;
  ___ps->stack_limit = alloc_stack_ptr
                       - ((stack_avail < stack_left_before_fudge)
                          ? stack_avail
                          : stack_left_before_fudge);

  heap_avail = avail - stack_avail;
  heap_left_before_fudge = (alloc_heap_limit - alloc_heap_ptr)
                           - ___MSECTION_FUDGE;

  ___ps->hp = alloc_heap_ptr;
  ___ps->heap_limit = alloc_heap_ptr
                      + ((heap_avail < heap_left_before_fudge)
                         ? heap_avail
                         : heap_left_before_fudge);

  /* set stack overflow and interrupt detection limit */

  ___ps->mem.major_hs_need_regs_ = 0;
  ___refresh_interrupts_pstate (___ps);

#ifdef ENABLE_CONSISTENCY_CHECKS
  if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1)
    {
      ___WORD *end = ___ps->stack_limit;
      ___WORD *start = end - ___MSECTION_FUDGE;
      if (end > alloc_stack_ptr)
        end = alloc_stack_ptr;
      zap_section (start, end);
      if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) == 3)
        {
          ___printf ("heap_size          = %d\n", heap_size);
          ___printf ("avail              = %d\n", avail);
          ___printf ("stack_avail        = %d\n", stack_avail);
          ___printf ("heap_avail         = %d\n", heap_avail);
          ___printf ("stack_msection     = %p\n", stack_msection);
          ___printf ("heap_msection      = %p\n", heap_msection);
          ___printf ("___ps->stack_start = %p\n", ___ps->stack_start);
          ___printf ("___ps->stack_break = %p\n", ___ps->stack_break);
          ___printf ("___ps->fp          = %p\n", ___ps->fp);
          ___printf ("alloc_stack_ptr    = %p\n", alloc_stack_ptr);
          ___printf ("___ps->stack_limit = %p\n", ___ps->stack_limit);
          ___printf ("alloc_stack_limit  = %p\n", alloc_stack_limit);
          ___printf ("alloc_heap_limit   = %p\n", alloc_heap_limit);
          ___printf ("___ps->heap_limit  = %p\n", ___ps->heap_limit);
          ___printf ("___ps->hp          = %p\n", ___ps->hp);
          ___printf ("alloc_heap_ptr     = %p\n", alloc_heap_ptr);
          ___printf ("alloc_heap_start   = %p\n", alloc_heap_start);
        }
    }
#endif
}

___SCMOBJ ___setup_mem_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___SCMOBJ err;

  if ((err = ___setup_actlog_pstate (___ps)) != ___FIX(___NO_ERR))
    return err;

  tospace_offset = ___PSTATE_FROM_PROCESSOR_ID(0,___vms)->mem.tospace_offset_;

#ifndef ___SINGLE_THREADED_VMS
  ___SPINLOCK_INIT(heap_chunks_to_scan_lock);
#endif
  msection_free_list = 0;
  words_prev_msections = 0;

  stack_msection = 0;
  alloc_stack_start = 0;
  alloc_stack_ptr = 0;

  heap_msection = 0;
  ___ps->mem.wb_tier_silent_ = 0;
  ___GC_SET_ALLOC_MSECTION_BASE (___ps, 0);
  surv_msection = 0;
  surv_heap_start = 0;
  surv_heap_ptr = 0;
  surv_heap_limit = 0;
  surv_heap_chunk_start = 0;
  surv_heap_chunk_limit = 0;
  ___ps->mem.gc_saw_surv_ = 0;
  ___ps->mem.still_surv_retained_ = 0;
  ___ps->mem.still_retained_count_ = 0;
  ___ps->mem.still_retained_overflow_ = 0u;
  ___ps->mem.glo_retained_count_ = 0u;
  ___ps->mem.glo_retained_overflow_ = 0u;
  ___ps->mem.gc_m0_cache_epoch_ = 0;
  alloc_heap_start = 0;
  alloc_heap_ptr = 0;

  next_stack_msection (___ps); /* allocate one msection for stack */
  if (___VMSTATE_FROM_PSTATE(___ps)->processor_count == 1 &&
      ___VMSTATE_FROM_PSTATE(___ps)->mem.gc_tier_ == ___GC_TIER_FLAT_COPY &&
      ___VMSTATE_FROM_PSTATE(___ps)->mem.custom_msection_alloc_ == 0)
    set_heap_msection_possibly_sharing_with_stack (___ps, stack_msection);
  else
    next_heap_msection (___ps);  /* allocate one msection for local heap */

  /* Setup still lists, write-barrier caches, and SATB buffers. */

  still_objs = 0;
  young_still_objs = 0;
  ___ps->mem.still_ptr_count_ = 0;
  ___ps->mem.still_weak_count_ = 0;
  gc_triggered_by_limit = 0;
  ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
  ___ps->mem.gc_local_eligible_ = 0;
  ___ps->mem.local_high_surv_streak_ = 0;
  ___ps->mem.local_window_high_surv_ = 0;
  ___ps->mem.plab_acquired_this_round_ = 0;
  ___ps->mem.plab_retired_count_ = 0;
  ___ps->mem.young_still_has_ptrs_ = 0;
  ___ps->mem.local_private_dirty_ = 0;
  ___ps->mem.local_private_tc_ = 0;
  ___ps->mem.still_bloom_lo_ = ~___CAST(___UWORD, 0);
  ___ps->mem.still_bloom_hi_ = 0;
  ___ps->mem.local_young_reclaimed_words_ = 0;
  ___ps->mem.plab_msection_ = 0;
  ___ps->mem.plab_ptr_ = 0;
  ___ps->mem.plab_limit_ = 0;
  ___ps->mem.promo_chunk_words_ = 0;
  ___ps->mem.gc_wm_cut_fp_ = 0;
  ___ps->mem.gc_wm_cut_link_ = 0;
  ___ps->mem.gc_wm_cold_cf_ = ___FIX(0);
  gc_wb_reset_sticky_cards (___ps);
  gc_reset_wb_caches (___ps);
  /* Inherit active SATB mode from the current Major GC phase. */
  ___ps->mem.satb_active_ =
    ___GC_MAJOR_PHASE_SATB_MODE(
      ___GC_ATOMIC_LOAD_ACQUIRE(&___VMSTATE_FROM_PSTATE(___ps)->mem.major_phase_));
  ___ps->mem.smp_active_ =
    (___VMSTATE_FROM_PSTATE(___ps)->processor_count > 1) ? 1 : 0;
  ___ps->mem.wb_solo_lease_ = 0;
  ___ps->mem.wb_tier_silent_ =
    (___VMSTATE_FROM_PSTATE(___ps)->mem.gc_tier_ == ___GC_TIER_FLAT_COPY &&
     ___VMSTATE_FROM_PSTATE(___ps)->mem.nb_msections_mature_ == 0 &&
     ___VMSTATE_FROM_PSTATE(___ps)->mem.nb_msections_survivor_ == 0 &&
     ___ps->mem.satb_active_ == 0) ? 1 : 0;
  ___GC_SYNC_WB_FLAGS (___ps);
  ___WORD_STORE_RELEASE(&___ps->mem.satb_idx_, 0);
  ___ps->mem.satb_overflow_ = 0;
  ___ps->mem.satb_seen_epoch_ = 0;
  ___ps->mem.major_mark_local_idx_ = 0;
  ___ps->mem.snap_still_head_ = 0;
  ___ps->mem.major_hs_ack_ = 0;
  ___ps->mem.major_hs_saved_stack_limit_ = 0;
  ___ps->mem.major_hs_need_regs_ = 0;
  ___ps->mem.still_major_bits_clean_ = 1;
  ___ps->mem.young_weak_alloc_ = 0;
  words_mature_still_objs = 0;
  words_young_still_objs = 0;
  words_still_objs_deferred = 0;

  bytes_allocated_minus_occupied = 0.0;

  setup_rc (___ps);

  ___PTR_STORE_RELEASE(&___ps->stack_start, alloc_stack_start);
  alloc_stack_ptr = alloc_stack_start;

  ___FP_ADJFP(alloc_stack_ptr,___FIRST_BREAK_FRAME_SPACE)

  ___FP_SET_STK(alloc_stack_ptr,
                -___BREAK_FRAME_NEXT,
                ___END_OF_CONT_MARKER) /* no next frame */

  ___FORBID_STACK_OVERFLOW_UNDO(alloc_stack_ptr) /* not a stack section overflow */

  ___ps->stack_break = alloc_stack_ptr;

  nonexecutable_wills = ___TAG(0,0); /* tagged empty list */
  executable_wills = ___TAG(0,___EXECUTABLE_WILL); /* tagged empty list */

#ifdef ___DEBUG_CTRL_FLOW_HISTORY
  {
    int i;
    ___ps->ctrl_flow_history_index = 0;
    for (i=___CTRL_FLOW_HISTORY_LENGTH-1; i>=0; i--)
      ___ps->ctrl_flow_history[i].line = 0;
  }
#endif
#ifdef ___DEBUG_STACK_LIMIT
  ___ps->poll_location.line = 0;
  ___ps->stack_limit_location.line = 0;
#endif
#ifdef ___DEBUG_HEAP_LIMIT
  ___ps->check_heap_location.line = 0;
  ___ps->heap_limit_location.line = 0;
#endif
#ifdef ___HEARTBEAT_USING_POLL_COUNTDOWN
  ___ps->heartbeat_interval = ___HEARTBEAT_USING_POLL_COUNTDOWN;
  ___ps->heartbeat_countdown = ___ps->heartbeat_interval;
#endif
  prepare_mem_pstate (___ps);

  return err;
}

___SCMOBJ ___setup_mem_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var
  ___SIZE_TS init_heap_size;
  int init_nb_sections;

#ifndef ___SINGLE_THREADED_VMS
  ___SPINLOCK_INIT(misc_mem_lock);
  ___SPINLOCK_INIT(alloc_mem_lock);
  ___SPINLOCK_INIT(___vms->mem.major_mark_lock_);
  ___MUTEX_INIT(scan_termination_mutex);
  ___CONDVAR_INIT(scan_termination_condvar);
  ___MUTEX_INIT(___vms->mem.warm_pool_lock_);
#endif
  ___vms->mem.warm_hot_head_ = 0;
  ___vms->mem.warm_hot_count_ = 0;
  ___vms->mem.warm_cold_head_ = 0;
  ___vms->mem.warm_cold_count_ = 0;

#ifndef ___SINGLE_VM
  ___vms->glos = 0;
  ___vms->mem.glo_vm_prev_ = 0;
  ___vms->mem.glo_vm_next_ = 0;
#endif
  the_msections = 0;

  ___PSTATE_FROM_PROCESSOR_ID(0,___vms)->mem.tospace_offset_ = 0;

  normal_overflow_reserve = ___DEFAULT_NORMAL_OVERFLOW_RESERVE;
  overflow_reserve = normal_overflow_reserve;

  nb_gcs = 0.0;
  gc_user_time = 0.0;
  gc_sys_time = 0.0;
  gc_real_time = 0.0;

  latest_gc_real_time = 0.0;
  latest_gc_heap_size = ___CAST(___F64,heap_size) * ___WS;
  latest_gc_live = 0.0;
  latest_gc_movable = 0.0;
  latest_gc_still = 0.0;

  custom_msection_alloc = 0;

  /* Initialize O(1) 2-level radix section classifier. */
  ___vms->mem.section_radix_l1_ = 0;
  ___vms->mem.section_radix_pool_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.section_radix_overflow_, 0);

  /* Initialize generational partition and concurrent major GC state. */
  nb_msections_mature = 0;
  nb_msections_survivor = 0;
  survivor_head = 0;
  young_head = 0;
  occupied_words_mature_movable = 0;
  occupied_words_survivor = 0;
  ___vms->mem.minor_young_allocated_words_ = 0;
  ___vms->mem.minor_pre_mature_words_ = 0;
  ___vms->mem.minor_promoted_words_ = 0;
  ___vms->mem.minor_prev_surv_words_ = 0;
  ___vms->mem.high_survival_streak_ = 0u;
  ___vms->mem.minor_surv_rate_ema_ = 0u;
  ___vms->mem.low_water_streak_ = 0u;
  ___vms->mem.perm_build_streak_ = 0u;
  ___vms->mem.surv_low_cooldown_ = 0u;
  ___vms->mem.surv_demand_active_ = 0;
  ___vms->mem.minor_surv_enabled_ = 0;
  ___vms->mem.surv_claim_epoch_ = 1;
  ___vms->mem.gc_pause_budget_us_ = 0;
#if !defined(___SINGLE_THREADED_VMS) || !defined(___SINGLE_VM)
  ___MUTEX_LOCK(___GSTATE->mem.global_mem_lock);
#endif
  {
    const char *v = getenv ("GAMBIT_GC_VERIFY");
    const char *tr = getenv ("GAMBIT_GC_TRACE");
    const char *pause_env = getenv ("GAMBIT_GC_PAUSE_US");
    if (tr != 0 && tr[0] >= '2' && tr[0] <= '9')
      ___vms->mem.gc_trace_ = 2u;
    else if (tr != 0 && tr[0] != '\0' && tr[0] != '0')
      ___vms->mem.gc_trace_ = 1u;
    else
      ___vms->mem.gc_trace_ = 0u;
    if (v != 0 && v[0] >= '2' && v[0] <= '9')
      ___vms->mem.gc_verify_heap_ = 2;
    else if (v != 0 && v[0] != '\0' && v[0] != '0')
      ___vms->mem.gc_verify_heap_ = 1;
    else
      ___vms->mem.gc_verify_heap_ = 0;
    if (pause_env != 0 && pause_env[0] != '\0')
      {
        unsigned long pv = strtoul (pause_env, 0, 10);
        if (pv > 0ul)
          ___vms->mem.gc_pause_budget_us_ = ___CAST(___SIZE_TS, pv);
      }
  }
#if !defined(___SINGLE_THREADED_VMS) || !defined(___SINGLE_VM)
  ___MUTEX_UNLOCK(___GSTATE->mem.global_mem_lock);
#endif
  gc_is_minor = 0;
  ___vms->mem.card_overflow_any_ = 0;
  ___vms->mem.still_dirty_any_ = 0;

  ___GC_ATOMIC_STORE_RELAXED(&___vms->mem.major_phase_, ___GC_MAJOR_IDLE);
  ___vms->mem.dirty_sec_hints_ = ___vms->mem.dirty_sec_hints_inline_;
  ___vms->mem.dirty_sec_scan_ = ___vms->mem.dirty_sec_scan_inline_;
  ___vms->mem.dirty_sec_hint_cap_ = ___GC_DIRTY_SEC_HINT_CAP;
  ___vms->mem.dirty_sec_hint_count_ = 0;
  ___vms->mem.dirty_sec_hint_overflow_ = 0;
  ___vms->mem.dirty_sec_scan_count_ = 0;
  ___vms->mem.dirty_sec_scan_overflow_ = 0;
  ___vms->mem.dirty_sec_scan_cursor_ = 0;
  ___gc_atomic_u64_zero_array (___vms->mem.minor_young_bloom_, ___GC_MINOR_BLOOM_WORDS);
  ___vms->mem.minor_bloom_ready_ = 0;
  ___gc_atomic_u64_store_relaxed (&___vms->mem.vm_gc_alloc_snapshot_bytes_, 0);
  ___gc_atomic_u64_store_relaxed (&___vms->mem.vm_local_alloc_since_gc_bytes_, 0);
  memset (___vms->mem.major_giant_pool_, 0, sizeof (___vms->mem.major_giant_pool_));
  ___vms->mem.major_giant_pending_ = 0;
  memset (___vms->mem.minor_giant_stills_, 0, sizeof (___vms->mem.minor_giant_stills_));
  ___vms->mem.minor_giant_still_count_ = 0;
  ___vms->mem.major_stw_single_worker_ = 0;
  ___vms->mem.post_snap_sec_hint_count_ = 0;
  ___vms->mem.post_snap_sec_hint_overflow_ = 0;
  ___vms->mem.weak_sec_hint_count_ = 0;
  ___vms->mem.weak_sec_hint_overflow_ = 0;
  memset (___vms->mem.hole_sec_hints_, 0, sizeof (___vms->mem.hole_sec_hints_));
  ___vms->mem.hole_sec_hint_count_ = 0;
  ___vms->mem.hole_sec_hint_overflow_ = 0;
  memset (___vms->mem.evac_cand_hints_, 0, sizeof (___vms->mem.evac_cand_hints_));
  ___vms->mem.evac_cand_hint_count_ = 0;
  ___vms->mem.evac_cand_hint_overflow_ = 0;
  memset (___vms->mem.evac_active_batch_, 0, sizeof (___vms->mem.evac_active_batch_));
  ___vms->mem.evac_active_count_ = 0;
  ___vms->mem.evac_active_overflow_ = 0;
  ___GC_ATOMIC_STORE_RELAXED(&___vms->mem.evac_tracked_state_, 0);
  memset (___vms->mem.evac_tracked_secs_, 0, sizeof (___vms->mem.evac_tracked_secs_));
  ___vms->mem.evac_tracked_count_ = 0;
  ___vms->mem.evac_use_inbound_remset_ = 0;
  memset (___vms->mem.evac_inbound_hints_, 0, sizeof (___vms->mem.evac_inbound_hints_));
  ___vms->mem.evac_inbound_count_ = 0;
  ___vms->mem.evac_inbound_overflow_ = 0;
  ___vms->mem.evac_inbound_still_dirty_ = 0;
  ___vms->mem.young_tail_needs_virgin_sweep_ = 1;
  ___vms->mem.major_sweep_collapsed_ = 0;
  ___vms->mem.major_sync_immix_pending_ = 0;
  ___vms->mem.pre_gc_nb_sections_ = 0;
  ___vms->mem.major_wills_last_sig_ = 0;
  ___vms->mem.major_wills_idle_streak_ = 0;
  ___WORD_STORE_RELAXED(&___vms->mem.thread_control_state_slot_, 0);
  memset (___vms->mem.tc_private_vec_slots_, 0, sizeof (___vms->mem.tc_private_vec_slots_));
  ___WORD_STORE_RELAXED(&___vms->mem.tc_private_vec_slot_count_, 0);
  ___vms->mem.gc_is_single_worker_ = 0;
  ___vms->mem.full_compact_radix_dirty_ = 0;
  ___vms->mem.major_deferred_compact_pending_ = 0;
  ___vms->mem.minor_card_parity_ = 0u;
  ___vms->mem.quiet_minor_streak_ = 0u;
  ___vms->mem.gc_tier_ = ___GC_TIER_GEN_CONCURRENT;
  ___vms->mem.gc_tier_down_streak_ = 0u;
  ___vms->mem.gc_tier_high_pause_streak_ = 0u;
  ___vms->mem.gc_copy_rate_wpus_ewma_ = 0;
  ___vms->mem.gc_root_overhead_us_ewma_ = 0;
  ___WORD_STORE_RELAXED(&___vms->mem.nb_msections_full_eden_, 0);
  ___vms->mem.young_quar_head_ = 0;
  ___vms->mem.deferred_old_msections_count_ = 0;
  ___vms->mem.major_epoch_ = 0;
  ___vms->mem.major_mark_stack_len_atomic_ = 0;
  ___vms->mem.major_mark_quiescence_ = 0;
  ___vms->mem.l2_sections_ =
    gc_compute_l2_sections (___cpu_cache_size (0, 2));
  ___vms->mem.soft_cap_sections_ =
    gc_compute_soft_cap_sections (gc_os_phys_memory_bytes (),
                                  gc_os_cpu_count (),
                                  ___GSTATE->setup_params.max_heap,
                                  ___vms->mem.l2_sections_);
  ___vms->mem.major_trigger_mature_sections_ =
    gc_policy_satb_min_mature_sections (___vms->mem.l2_sections_);
  ___vms->mem.major_confirmed_live_words_ = 0;
  ___vms->mem.major_confirmed_still_words_ = 0;
  ___vms->mem.major_backoff_anchor_words_ = 0;
  ___vms->mem.major_idle_backoff_ = 0u;
  ___vms->mem.minor_young_words_since_major_ = 0;
  ___vms->mem.major_mark_work_head_ = ___CAST(___WORD, ___GC_MARK_SEG_NONE);
  ___vms->mem.major_mark_free_head_ = ___CAST(___WORD, ___GC_MARK_SEG_NONE);
  ___vms->mem.major_mark_seg_alloc_count_ = 0;
  ___vms->mem.major_mark_seg_pool_ = 0;
  ___vms->mem.major_sweep_secs_ = 0;
  ___vms->mem.major_sweep_cap_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_limit_, 0);
  ___vms->mem.major_sweep_cursor_ = 0;
  ___vms->mem.major_sweep_done_ = 0;
  ___vms->mem.major_sweep_live_words_ = 0;
  ___vms->mem.major_sweep_queued_reclaim_ = 0;
  ___vms->mem.major_sweep_dead_secs_ = 0;
  ___vms->mem.major_sweep_recycled_dead_ = 0;
  ___GC_ATOMIC_STORE_RELAXED(&___vms->mem.major_sweep_active_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_limit_, 0);
  ___vms->mem.major_sweep_still_cursor_ = 0;
  ___vms->mem.major_sweep_still_done_ = 0;
  ___vms->mem.major_sweep_still_freed_words_ = 0;
  ___GC_ATOMIC_STORE_RELAXED(&___vms->mem.major_still_bloom_ready_, 0);
  ___gc_atomic_u64_zero_array (___vms->mem.major_mature_bloom_, 64);
  ___gc_atomic_u64_zero_array (___vms->mem.major_still_bloom_, 64);
  ___vms->mem.major_remark_bounces_ = 0;
  ___vms->mem.major_evac_pending_ = 0;
  ___vms->mem.major_hs_lock_ = 0;
  ___GC_ATOMIC_STORE_RELAXED(&___vms->mem.major_hs_target_, 0);
  ___vms->mem.major_hs_epoch_ = 0;
  ___vms->mem.major_hs_saw_prev_young_ = 0;
  ___vms->mem.major_hs_rm1_ready_ = 0;
  ___vms->mem.major_saw_stack_cont_ = 0;

  /* Allocate msections of VM. */
  init_heap_size = ___GSTATE->setup_params.min_heap;
  init_nb_sections = compute_nb_msections_needed(init_heap_size >> ___LWS);

  SET_MAX(init_nb_sections,
          compute_nb_msections_min(___vms->processor_count) +
          compute_nb_msections_needed(normal_overflow_reserve));

  if (___GSTATE->setup_params.max_heap > 0)
    {
      int cap = gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap, 0);
      /* A full collection needs at least one section for live objects
       * in addition to the stack, fresh Eden and exception reserve. */
      if (cap < 1 + compute_nb_msections_min (___vms->processor_count) +
                    compute_nb_msections_needed (normal_overflow_reserve))
        return ___FIX(___HEAP_OVERFLOW_ERR);
      SET_MIN(init_nb_sections, cap);
    }

  adjust_msections (___vms, &the_msections, init_nb_sections);

  if (the_msections == 0 ||
      the_msections->nb_sections != init_nb_sections)
    return ___FIX(___HEAP_OVERFLOW_ERR);

  young_head = the_msections->head;
  gc_radix_rebuild (___vms);

  occupied_words_movable = 0;
  gc_occupied_words_still_store (___vms, 0);

  nb_msections_assigned = 0;
  nb_msections_stacks   = 0;

#if ___TARGET_HEAP_SPACE_HIST_LENGTH > 0
  {
    int i;

    for (i=0; i<___TARGET_HEAP_SPACE_HIST_LENGTH; i++)
      target_heap_space_hist[i] = 0;

    target_heap_space_hist_last = 0;
  }
#endif
  heap_size = compute_heap_size();

#ifndef ___SINGLE_VM
  {
    ___SCMOBJ glo_err = ___FIX(___NO_ERR);
    ___SIZE_T count;
    ___SIZE_T segments;
    ___SIZE_T seg_i;

    GLOBAL_MEM_LOCK();
    count = ___GSTATE->mem.glo_list.count;
    segments = (count >> ___GLO_SEGMENT_SHIFT) +
               ((count & ___GLO_SEGMENT_MASK) != 0);
    for (seg_i = 0; seg_i < segments; seg_i++)
      {
        glo_err = ensure_glo_segment_locked (___vms, seg_i << ___GLO_SEGMENT_SHIFT);
        if (glo_err != ___FIX(___NO_ERR))
          break;
      }
    if (glo_err == ___FIX(___NO_ERR))
      {
        ___virtual_machine_state old_head = ___GSTATE->mem.glo_vm_head;
        ___vms->mem.glo_vm_prev_ = 0;
        ___vms->mem.glo_vm_next_ = old_head;
        if (old_head != 0)
          old_head->mem.glo_vm_prev_ = ___vms;
        ___GSTATE->mem.glo_vm_head = ___vms;
      }
    GLOBAL_MEM_UNLOCK();

    if (glo_err != ___FIX(___NO_ERR))
      {
        free_glo_tables (___vms);
        gc_radix_cleanup (___vms);
        free_msections (___vms, &the_msections);
#ifndef ___SINGLE_THREADED_VMS
        ___MUTEX_DESTROY(___vms->mem.warm_pool_lock_);
        ___CONDVAR_DESTROY(scan_termination_condvar);
        ___MUTEX_DESTROY(scan_termination_mutex);
        ___SPINLOCK_DESTROY(___vms->mem.major_mark_lock_);
        ___SPINLOCK_DESTROY(alloc_mem_lock);
        ___SPINLOCK_DESTROY(misc_mem_lock);
#endif
        return glo_err;
      }
  }
#endif
  return ___FIX(___NO_ERR);

#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}

___SCMOBJ ___setup_mem ___PVOID
{
  ___GSTATE->mem.min_heap_explicit = (___GSTATE->setup_params.min_heap != 0);
  ___GSTATE->setup_params.min_heap = gc_compute_auto_min_heap
    (___GSTATE->setup_params.min_heap,
     ___cpu_cache_size (0, 2),
     gc_os_phys_memory_bytes (),
     gc_os_cpu_count (),
     ___GSTATE->setup_params.max_heap);

  if (___GSTATE->setup_params.live_percent <= 0 ||
      ___GSTATE->setup_params.live_percent > 100)
    {
      ___GSTATE->mem.live_percent_explicit = 0;
      ___GSTATE->setup_params.live_percent = ___DEFAULT_LIVE_PERCENT;
    }
  else
    {
      ___GSTATE->mem.live_percent_explicit = 1;
    }

#if !defined(___SINGLE_THREADED_VMS) || !defined(___SINGLE_VM)
  ___MUTEX_INIT(___GSTATE->mem.global_mem_lock);
#endif
  ___GSTATE->mem.psections = 0;
  ___GSTATE->mem.palloc_ptr = 0;

  ___glo_list_setup ();

  ___GC_ATOMIC_STORE_RELAXED(&___GSTATE->mem.symkey_resize_seq[0], 0);
  ___GC_ATOMIC_STORE_RELAXED(&___GSTATE->mem.symkey_resize_seq[1], 0);

  {
    ___SCMOBJ t = alloc_symkey_table_locked (___sSYMBOL, INIT_SYMBOL_TABLE_LENGTH);

    if (___FIXNUMP(t))
      return t;

    ___GSTATE->symbol_table = t;
  }

  {
    ___SCMOBJ t = alloc_symkey_table_locked (___sKEYWORD, INIT_KEYWORD_TABLE_LENGTH);

    if (___FIXNUMP(t))
      return t;

    ___GSTATE->keyword_table = t;
  }

  return ___FIX(___NO_ERR);
}

/*
 * Transfer all per-processor heap ownership lists and accounting from a
 * retiring processor `src_ps` to a surviving processor `dst_ps` (processor 0)
 * at the stop-the-world VM shrink barrier.
 */
void ___transfer_mem_pstate_on_shrink
   ___P((___processor_state dst_ps,
         ___processor_state src_ps),
        (dst_ps,
         src_ps)
___processor_state dst_ps;
___processor_state src_ps;)
{
  if (dst_ps == NULL || src_ps == NULL || dst_ps == src_ps)
    return;

  if (src_ps->mem.plab_msection_ != 0)
    {
      ___msection *sp = src_ps->mem.plab_msection_;
      sp->mature_words =
        ___CAST(___SIZE_TS, src_ps->mem.plab_ptr_ - sp->base);
      sp->mature_obj_words = sp->mature_words;
      sp->immix_has_shrunk = 0;
#if ___WS == 8
      sp->immix_swept_valid = 1;
#else
      sp->immix_swept_valid = 0;
#endif
      if (dst_ps->mem.plab_retired_count_ < ___GC_MAX_LOCAL_PLABS_PER_ROUND)
        dst_ps->mem.plab_retired_[dst_ps->mem.plab_retired_count_++] = sp;
      else
        ___WORD_STORE_RELEASE(&___VMSTATE_FROM_PSTATE(dst_ps)->mem.major_hs_saw_prev_young_, 1);
      src_ps->mem.plab_msection_ = 0;
      src_ps->mem.plab_ptr_ = 0;
      src_ps->mem.plab_limit_ = 0;
    }
  {
    unsigned char ri;
    for (ri = 0; ri < src_ps->mem.plab_retired_count_; ri++)
      {
        if (dst_ps->mem.plab_retired_count_ < ___GC_MAX_LOCAL_PLABS_PER_ROUND)
          dst_ps->mem.plab_retired_[dst_ps->mem.plab_retired_count_++] =
            src_ps->mem.plab_retired_[ri];
        else
          ___WORD_STORE_RELEASE(&___VMSTATE_FROM_PSTATE(dst_ps)->mem.major_hs_saw_prev_young_, 1);
      }
    src_ps->mem.plab_retired_count_ = 0;
  }
  src_ps->mem.plab_acquired_this_round_ = 0;
  src_ps->mem.local_high_surv_streak_ = 0;

  if (src_ps->mem.still_objs_ != 0)
    {
      ___WORD *base = ___CAST(___WORD*, src_ps->mem.still_objs_);
      while (base[___STILL_LINK] != 0)
        base = ___CAST(___WORD*, base[___STILL_LINK]);
      base[___STILL_LINK] = dst_ps->mem.still_objs_;
      dst_ps->mem.still_objs_ = src_ps->mem.still_objs_;
      src_ps->mem.still_objs_ = 0;
      if (src_ps->mem.still_major_bits_clean_ == 0)
        dst_ps->mem.still_major_bits_clean_ = 0;
    }
  if (src_ps->mem.young_still_objs_ != 0)
    {
      ___WORD *base = ___CAST(___WORD*, src_ps->mem.young_still_objs_);
      while (base[___STILL_LINK] != 0)
        base = ___CAST(___WORD*, base[___STILL_LINK]);
      base[___STILL_LINK] = dst_ps->mem.young_still_objs_;
      dst_ps->mem.young_still_objs_ = src_ps->mem.young_still_objs_;
      src_ps->mem.young_still_objs_ = 0;
      if (src_ps->mem.young_still_has_ptrs_ != 0)
        dst_ps->mem.young_still_has_ptrs_ = 1;
      src_ps->mem.young_still_has_ptrs_ = 0;
    }
  dst_ps->mem.words_mature_still_objs_ += src_ps->mem.words_mature_still_objs_;
  src_ps->mem.words_mature_still_objs_ = 0;
  dst_ps->mem.words_young_still_objs_ += src_ps->mem.words_young_still_objs_;
  src_ps->mem.words_young_still_objs_ = 0;
  dst_ps->mem.words_still_objs_deferred_ += src_ps->mem.words_still_objs_deferred_;
  src_ps->mem.words_still_objs_deferred_ = 0;
  dst_ps->mem.still_ptr_count_ += src_ps->mem.still_ptr_count_;
  src_ps->mem.still_ptr_count_ = 0;
  dst_ps->mem.still_weak_count_ += src_ps->mem.still_weak_count_;
  src_ps->mem.still_weak_count_ = 0;
  dst_ps->mem.snap_still_head_ = 0;
  src_ps->mem.snap_still_head_ = 0;

  GLOBAL_MEM_LOCK();
  if (src_ps->mem.rc_head_.next != &src_ps->mem.rc_head_)
    {
      ___rc_header *first = src_ps->mem.rc_head_.next;
      ___rc_header *last = src_ps->mem.rc_head_.prev;
      ___rc_header *dst_next = dst_ps->mem.rc_head_.next;
      ___rc_header *cur = first;

      while (cur != &src_ps->mem.rc_head_)
        {
          cur->owner_ps = dst_ps;
          cur = cur->next;
        }

      dst_ps->mem.rc_head_.next = first;
      first->prev = &dst_ps->mem.rc_head_;
      last->next = dst_next;
      dst_next->prev = last;

      src_ps->mem.rc_head_.next = &src_ps->mem.rc_head_;
      src_ps->mem.rc_head_.prev = &src_ps->mem.rc_head_;
    }
  GLOBAL_MEM_UNLOCK();

  if (___UNTAG(src_ps->mem.nonexecutable_wills_) != 0)
    {
      ___WORD curr = src_ps->mem.nonexecutable_wills_;
      ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(curr));
      while (___UNTAG(___WILL_NEXT_FIELD(will)) != 0)
        {
          curr = ___WILL_NEXT_FIELD(will);
          will = ___SUBTYPED_FROM_START(___UNTAG(curr));
        }
      ___WILL_NEXT_FIELD(will) = dst_ps->mem.nonexecutable_wills_;
      dst_ps->mem.nonexecutable_wills_ = src_ps->mem.nonexecutable_wills_;
      src_ps->mem.nonexecutable_wills_ = ___TAG(0, 0);
    }

  if (___UNTAG(src_ps->mem.executable_wills_) != 0)
    {
      ___WORD curr = src_ps->mem.executable_wills_;
      ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(curr));
      while (___UNTAG(___WILL_NEXT_FIELD(will)) != 0)
        {
          curr = ___WILL_NEXT_FIELD(will);
          will = ___SUBTYPED_FROM_START(___UNTAG(curr));
        }
      ___WILL_NEXT_FIELD(will) = dst_ps->mem.executable_wills_;
      dst_ps->mem.executable_wills_ = src_ps->mem.executable_wills_;
      src_ps->mem.executable_wills_ = ___TAG(0, ___EXECUTABLE_WILL);
    }

  if (src_ps->mem.msection_free_list_ != NULL)
    {
      ___msection *ms = src_ps->mem.msection_free_list_;
      while (ms->base[0] != 0)
        ms = ___CAST(___msection*, ms->base[0]);
      ms->base[0] = ___CAST(___WORD, dst_ps->mem.msection_free_list_);
      dst_ps->mem.msection_free_list_ = src_ps->mem.msection_free_list_;
      src_ps->mem.msection_free_list_ = NULL;
    }

  if (src_ps->mem.alloc_heap_ptr_ > src_ps->mem.alloc_heap_start_)
    dst_ps->mem.words_prev_msections_ +=
      ___CAST(___SIZE_TS, src_ps->mem.alloc_heap_ptr_ - src_ps->mem.alloc_heap_start_);
  if (src_ps->mem.alloc_stack_start_ > src_ps->mem.alloc_stack_ptr_)
    dst_ps->mem.words_prev_msections_ +=
      ___CAST(___SIZE_TS, src_ps->mem.alloc_stack_start_ - src_ps->mem.alloc_stack_ptr_);
  dst_ps->mem.words_prev_msections_ += src_ps->mem.words_prev_msections_;
  src_ps->mem.words_prev_msections_ = 0;
  if (___WORD_LOAD_RELAXED(&src_ps->mem.local_young_escaped_) != 0 ||
      src_ps->mem.local_private_dirty_ != 0 ||
      src_ps->mem.alloc_heap_ptr_ > src_ps->mem.alloc_heap_start_)
    ___WORD_STORE_RELAXED(&dst_ps->mem.local_young_escaped_, 1);
  src_ps->mem.local_private_dirty_ = 0;
  src_ps->mem.local_private_tc_ = 0;
  if (src_ps->mem.still_surv_retained_ != 0)
    dst_ps->mem.still_surv_retained_ = 1;
  if (src_ps->mem.gc_saw_surv_ != 0)
    dst_ps->mem.gc_saw_surv_ = 1;
  if (src_ps->mem.gc_saw_old_surv_ != 0)
    dst_ps->mem.gc_saw_old_surv_ = 1;
  if (src_ps->mem.young_weak_alloc_ != 0)
    dst_ps->mem.young_weak_alloc_ = 1;
  if (src_ps->mem.still_bloom_lo_ <= src_ps->mem.still_bloom_hi_)
    {
      if (src_ps->mem.still_bloom_lo_ < dst_ps->mem.still_bloom_lo_)
        dst_ps->mem.still_bloom_lo_ = src_ps->mem.still_bloom_lo_;
      if (src_ps->mem.still_bloom_hi_ > dst_ps->mem.still_bloom_hi_)
        dst_ps->mem.still_bloom_hi_ = src_ps->mem.still_bloom_hi_;
    }
  src_ps->mem.still_surv_retained_ = 0;
  src_ps->mem.still_retained_count_ = 0;
  src_ps->mem.still_retained_overflow_ = 0u;
  src_ps->mem.gc_saw_surv_ = 0;
  src_ps->mem.gc_saw_old_surv_ = 0;
  src_ps->mem.young_weak_alloc_ = 0;
  src_ps->mem.still_bloom_lo_ = ~___CAST(___UWORD, 0);
  src_ps->mem.still_bloom_hi_ = 0;
  src_ps->mem.alloc_heap_ptr_ = src_ps->mem.alloc_heap_start_;
  src_ps->mem.alloc_stack_ptr_ = src_ps->mem.alloc_stack_start_;

  dst_ps->mem.bytes_allocated_minus_occupied_ += src_ps->mem.bytes_allocated_minus_occupied_;
  src_ps->mem.bytes_allocated_minus_occupied_ = 0.0;
  dst_ps->mem.local_young_reclaimed_words_ += src_ps->mem.local_young_reclaimed_words_;
  src_ps->mem.local_young_reclaimed_words_ = 0;

  /* Flush SATB & local mark buffers and migrate overflow/still hints so an
   * online VM shrink during active concurrent SATB marking loses zero edges.
   * When major_phase_ is IDLE or during VM teardown (setup_state == 2),
   * discard residual buffer indices directly without dereferencing headers. */
  if (___GSTATE->setup_state == 1 &&
      ___GC_ATOMIC_LOAD_ACQUIRE(&___VMSTATE_FROM_PSTATE(dst_ps)->mem.major_phase_) != ___GC_MAJOR_IDLE)
    {
      if (___WORD_LOAD_ACQUIRE(&src_ps->mem.satb_idx_) > 0)
        major_flush_satb_buf (src_ps);
      if (src_ps->mem.major_mark_local_idx_ > 0)
        major_flush_local_mark_buf (src_ps);
      if (___WORD_LOAD_ACQUIRE(&src_ps->mem.satb_overflow_) != 0)
        {
          ___WORD_STORE_RELEASE(&dst_ps->mem.satb_overflow_, 1);
          ___WORD_STORE_RELEASE(&src_ps->mem.satb_overflow_, 0);
        }
    }
  else
    {
      ___WORD_STORE_RELEASE(&src_ps->mem.satb_idx_, 0);
      ___WORD_STORE_RELEASE(&src_ps->mem.satb_overflow_, 0);
      src_ps->mem.major_mark_local_idx_ = 0;
    }
  gc_transfer_hints_on_shrink (dst_ps, src_ps);
  src_ps->mem.satb_active_ = 0;
  src_ps->mem.wb_tier_silent_ = 0;
  ___GC_SYNC_WB_FLAGS (src_ps);
  gc_reset_wb_caches (src_ps);
}

void ___cleanup_mem_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  free_still_objs (___ps);
  cleanup_rc (___ps);
}

void ___cleanup_mem_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var
#ifndef ___SINGLE_THREADED_VMS
  ___SPINLOCK_DESTROY(misc_mem_lock);
  ___SPINLOCK_DESTROY(alloc_mem_lock);
  ___SPINLOCK_DESTROY(___vms->mem.major_mark_lock_);
  ___CONDVAR_DESTROY(scan_termination_condvar);
  ___MUTEX_DESTROY(scan_termination_mutex);
#endif
  {
    int i;

    for (i = 0; i < ___vms->processor_count; i++)
      ___cleanup_mem_pstate (___PSTATE_FROM_PROCESSOR_ID(i,___vms));
  }

  if (___vms->mem.major_mark_seg_pool_ != 0)
    {
      ___WORD nseg = ___vms->mem.major_mark_seg_alloc_count_;
      ___WORD si;
      if (nseg > ___GC_MARK_SEG_MAX)
        nseg = ___GC_MARK_SEG_MAX;
      for (si = 0; si < nseg; si++)
        if (___vms->mem.major_mark_seg_pool_[si] != 0)
          ___FREE_MEM(___vms->mem.major_mark_seg_pool_[si]);
      ___FREE_MEM(___vms->mem.major_mark_seg_pool_);
      ___vms->mem.major_mark_seg_pool_ = 0;
      ___vms->mem.major_mark_seg_alloc_count_ = 0;
      ___vms->mem.major_mark_work_head_ = ___CAST(___WORD, ___GC_MARK_SEG_NONE);
      ___vms->mem.major_mark_free_head_ = ___CAST(___WORD, ___GC_MARK_SEG_NONE);
    }

  if (___vms->mem.major_sweep_secs_ != 0)
    {
      ___FREE_MEM(___vms->mem.major_sweep_secs_);
      ___vms->mem.major_sweep_secs_ = 0;
      ___vms->mem.major_sweep_cap_ = 0;
    }

  if (___vms->mem.dirty_sec_hints_ != 0 &&
      ___vms->mem.dirty_sec_hints_ != ___vms->mem.dirty_sec_hints_inline_)
    ___FREE_MEM(___vms->mem.dirty_sec_hints_);
  if (___vms->mem.dirty_sec_scan_ != 0 &&
      ___vms->mem.dirty_sec_scan_ != ___vms->mem.dirty_sec_scan_inline_)
    ___FREE_MEM(___vms->mem.dirty_sec_scan_);
  ___vms->mem.dirty_sec_hints_ = 0;
  ___vms->mem.dirty_sec_scan_ = 0;
  ___vms->mem.dirty_sec_hint_cap_ = 0;

  gc_radix_cleanup (___vms);
  free_deferred_old_msections_vmstate (___vms);
  free_msections (___vms, &the_msections);
#ifndef ___SINGLE_THREADED_VMS
  ___MUTEX_DESTROY(___vms->mem.warm_pool_lock_);
#endif
#ifndef ___SINGLE_VM
  GLOBAL_MEM_LOCK();
  {
    ___virtual_machine_state prev = ___vms->mem.glo_vm_prev_;
    ___virtual_machine_state next = ___vms->mem.glo_vm_next_;
    if (prev != 0)
      prev->mem.glo_vm_next_ = next;
    else if (___GSTATE->mem.glo_vm_head == ___vms)
      ___GSTATE->mem.glo_vm_head = next;
    if (next != 0)
      next->mem.glo_vm_prev_ = prev;
    ___vms->mem.glo_vm_prev_ = 0;
    ___vms->mem.glo_vm_next_ = 0;
  }
  GLOBAL_MEM_UNLOCK();
  free_glo_tables (___vms);
#endif
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}

void ___cleanup_mem ___PVOID
{
  free_psections ();
#if !defined(___SINGLE_THREADED_VMS) || !defined(___SINGLE_VM)
  ___MUTEX_DESTROY(___GSTATE->mem.global_mem_lock);
#endif
}

/*---------------------------------------------------------------------------*/

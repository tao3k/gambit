static void drain_parked_scan_queues
   ___P((___processor_state pps),
        (pps)
___processor_state pps;)
{
  do
    {
      scan_still_objs_to_scan (___PSANC(pps));
      scan_movable_objs_to_scan (___PSANC(pps));
    } while (___CAST(___WORD*, pps->mem.still_objs_to_scan_) != 0);
}


___HIDDEN void garbage_collect_mark_strong_phase
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int is_coord = (___PROCESSOR_ID(___ps,___vms) == ___sync_coordinator_id(___vms));
  (void)is_coord;

#ifdef ENABLE_GC_ACTLOG_PHASES
  ___ACTLOG_BEGIN_PS(mark_strong_phase,_);
#endif

#ifdef ENABLE_GC_TRACE_PHASES
  if (is_coord)
    ___printf ("garbage_collect_mark_strong_phase\n");
  BARRIER();
#endif

#ifdef ENABLE_CONSISTENCY_CHECKS
  if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1)
    {
      stack_fudge_used = 0;
      heap_fudge_used = 0;
    }
#endif

  /* maintain list of GC hash tables reached by GC */

  reached_gc_hash_tables = ___GCHASHTABLE_LIST_END;

  traverse_weak_refs = 0; /* don't traverse weak references in this phase */

  ___F64 st_u, st_s, st_t0 = 0.0, st_t1 = 0.0, st_t2 = 0.0, st_t3 = 0.0, st_t4 = 0.0;
  ___BOOL st_tr = (is_coord && ___EXPECT_FALSE(___vms->mem.gc_trace_ >= 2));

  if (st_tr)
    ___process_times (&st_u, &st_s, &st_t0);

  if (is_coord)
    {
      mark_vm_scmobj (___PSPNC);
      mark_symkey_tables (___PSPNC);
    }

  mark_rc (___PSPNC);

  mark_global_variables (___PSPNC);

  mark_continuation (___PSPNC);

  mark_registers (___PSPNC);

  mark_saved (___PSPNC);

  mark_type_cache (___PSPNC);

  mark_processor_scmobj (___PSPNC);

  if (st_tr)
    ___process_times (&st_u, &st_s, &st_t1);

  if (gc_is_minor)
    {
      scan_dirty_mature_cards (___PSPNC);
      if (st_tr)
        ___process_times (&st_u, &st_s, &st_t2);
      scan_dirty_mature_stills (___PSPNC);
    }
  else if (st_tr)
    {
      st_t2 = st_t1;
    }

  if (st_tr)
    ___process_times (&st_u, &st_s, &st_t3);

  /* Coordinator proxies strong roots and local scan queues of parked FFI processors. */
  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          {
            ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
            pps->mem.reached_gc_hash_tables_ = ___GCHASHTABLE_LIST_END;
            pps->mem.traverse_weak_refs_ = 0;
            mark_rc (___PSANC(pps));
            mark_continuation (___PSANC(pps));
            mark_registers (___PSANC(pps));
            mark_saved (___PSANC(pps));
            mark_type_cache (___PSANC(pps));
            mark_processor_scmobj (___PSANC(pps));
            if (gc_is_minor)
              scan_dirty_mature_stills (___PSANC(pps));
            drain_parked_scan_queues (pps);
          }
    }

  mark_reachable_from_marked (___PSPNC);

  if (st_tr)
    {
      ___process_times (&st_u, &st_s, &st_t4);
      if ((st_t4 - st_t0) * 1000.0 >= 1.0)
        fprintf (stderr, "  strong_sub: roots=%.2fms cards=%.2fms stills=%.2fms reach=%.2fms\n",
                 (st_t1 - st_t0) * 1000.0,
                 (st_t2 - st_t1) * 1000.0,
                 (st_t3 - st_t2) * 1000.0,
                 (st_t4 - st_t3) * 1000.0);
    }

#ifdef ENABLE_GC_ACTLOG_PHASES
  ___ACTLOG_END_PS();
#endif
}


___HIDDEN void garbage_collect_mark_weak_phase
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int is_coord = (___PROCESSOR_ID(___ps,___vms) == ___sync_coordinator_id(___vms));
  (void)is_coord;

  /*
   * At this point all of the objects accessible from the roots
   * without having to traverse a weak reference have been scanned
   * by the GC.
   */

#ifdef ENABLE_GC_ACTLOG_PHASES
  ___ACTLOG_BEGIN_PS(mark_weak_phase,_);
#endif

#ifdef ENABLE_GC_TRACE_PHASES
  if (is_coord)
    ___printf ("garbage_collect_mark_weak_phase\n");
  BARRIER();
#endif

  traverse_weak_refs = 1; /* traverse weak references in this phase */

  process_wills (___PSPNC);

  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          {
            ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
            pps->mem.traverse_weak_refs_ = 1;
            process_wills (___PSANC(pps));
            drain_parked_scan_queues (pps);
          }
    }

  mark_reachable_from_marked (___PSPNC);

  move_continuation (___PSPNC);

  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          move_continuation (___PSANC(___PSTATE_FROM_PROCESSOR_ID(k, ___vms)));
    }

#ifdef ENABLE_GC_ACTLOG_PHASES
  ___ACTLOG_END_PS();
#endif
}


___HIDDEN void garbage_collect_cleanup_phase
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int is_coord = (___PROCESSOR_ID(___ps,___vms) == ___sync_coordinator_id(___vms));
  (void)is_coord;

#ifdef ENABLE_GC_ACTLOG_PHASES
  ___ACTLOG_BEGIN_PS(cleanup_phase,_);
#endif

#ifdef ENABLE_GC_TRACE_PHASES
  if (is_coord)
    ___printf ("garbage_collect_cleanup_phase\n");
  BARRIER();
#endif

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.gc_any_gcht_) != 0)
    {
      process_gc_hash_tables (___PSPNC);
#ifndef ___SINGLE_THREADED_VMS
      if (is_coord)
        {
          int k;
          int np = ___vms->processor_count;
          for (k = 0; k < np; k++)
            if (!___sync_processor_active(___vms, k))
              process_gc_hash_tables (___PSANC(___PSTATE_FROM_PROCESSOR_ID(k, ___vms)));
        }
#endif
      BARRIER();
    }

  free_unmarked_still_objs (___PSPNC);

#ifndef ___SINGLE_THREADED_VMS
  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          {
            ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
            free_unmarked_still_objs (___PSANC(pps));
          }
    }
#endif

#ifdef ENABLE_GC_ACTLOG_PHASES
  ___ACTLOG_END_PS();
#endif
}


___BOOL ___garbage_collect_pstate
   ___P((___processor_state ___ps,
         ___SIZE_TS requested_words_still),
        (___ps,
         requested_words_still)
___processor_state ___ps;
___SIZE_TS requested_words_still;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int is_coord = (___PROCESSOR_ID(___ps,___vms) == ___sync_coordinator_id(___vms));
  (void)is_coord;
  ___BOOL overflow = 0;
  ___BOOL force_contract = 0;
  ___BOOL force_full = 0;
  ___F64 user_time_start, sys_time_start, real_time_start;
  ___F64 user_time_end, sys_time_end, real_time_end;
  ___F64 user_time, sys_time, real_time;
  ___F64 tr_u, tr_s, tr_t0 = 0.0, tr_t1 = 0.0, tr_t2 = 0.0, tr_t3 = 0.0;
  ___F64 tr_t4 = 0.0, tr_t5 = 0.0, tr_t6 = 0.0, tr_t7 = 0.0;
  int tr_mode_in = 0;
  ___WORD tr_mphase_in = 0;
  ___WORD tr_dirty_n = 0;
  ___WORD tr_dirty_ovf = 0;

  ___ACTLOG_BEGIN_PS(gc,red);

  /* Start measuring GC statistics */

  if (is_coord)
    {
#ifdef ENABLE_GC_TRACE_PHASES
      ___printf ("----------------------------------------- GC START #%d\n", ___CAST(int,nb_gcs)+1);
#endif
      ___process_times (&user_time_start, &sys_time_start, &real_time_start);
    }

  /* Print debugging info */

#ifdef ___DEBUG_GARBAGE_COLLECT

  {
    int p;
    int np = ___vms->processor_count;
    for (p=0; p<np; p++)
      {
        if (___PROCESSOR_ID(___ps,___vms) == p)
          {
            ___printf ("processor #%d\n", p);
            ___printf ("heap_size          = %d\n", heap_size);
            ___printf ("tospace_offset     = %d\n", ___ps->mem.tospace_offset_);
            ___printf ("___ps->stack_start = %p\n", ___ps->stack_start);
            ___printf ("___ps->stack_break = %p\n", ___ps->stack_break);
            ___printf ("___ps->fp          = %p\n", ___ps->fp);
            ___printf ("___ps->stack_limit = %p\n", ___ps->stack_limit);
            ___printf ("___ps->heap_limit  = %p\n", ___ps->heap_limit);
            ___printf ("___ps->hp          = %p\n", ___ps->hp);
          }
        BARRIER();
      }
  }

#endif


  /* Recover processor's stack and heap pointers */

  alloc_stack_ptr = ___ps->fp;
  alloc_heap_ptr  = ___ps->hp;


  /* Keep track of bytes allocated by this processor */

  bytes_allocated_minus_occupied += bytes_occupied(___ps);

  /* Coordinator proxies fp/hp recovery and byte accounting for parked FFI processors. */
  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          {
            ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
            pps->mem.alloc_stack_ptr_ = pps->fp;
            pps->mem.alloc_heap_ptr_  = pps->hp;
            pps->mem.bytes_allocated_minus_occupied_ += bytes_occupied(pps);
          }
    }

  BARRIER();


  /* Determine whether this GC was explicitly requested (not limit-triggered). */

  if (is_coord)
    {
      int p;
      int np = ___vms->processor_count;

      force_contract = (requested_words_still == 0);
      for (p = 0; p < np; p++)
        {
          ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
          if (gc_bool_load_relaxed (&ps->mem.gc_triggered_by_limit_))
            {
              force_contract = 0;
              gc_bool_store_relaxed (&ps->mem.gc_triggered_by_limit_, 0);
            }
        }
    }

  /* Setup the stacks and heaps of all the processors */

 retry_gc:

  if (is_coord && ___EXPECT_FALSE(___vms->mem.gc_trace_ >= 2))
    ___process_times (&tr_u, &tr_s, &tr_t0);

  garbage_collect_setup_phase (___PSP requested_words_still,
                               force_contract || force_full);

  if (is_coord)
    {
      if (gc_is_minor)
        gc_prepare_minor_giant_stills_vmstate (___vms);
      gc_verify_heap_setup_post (___vms);
      if (___EXPECT_FALSE(___vms->mem.gc_trace_ >= 2))
        {
          ___process_times (&tr_u, &tr_s, &tr_t1);
          tr_mode_in = gc_is_minor;
          tr_mphase_in = ___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.major_phase_);
          tr_dirty_n = ___vms->mem.dirty_sec_scan_count_;
          tr_dirty_ovf = ___vms->mem.dirty_sec_scan_overflow_;
        }
    }

  if (is_coord && ___EXPECT_FALSE(___vms->mem.gc_trace_ == 1))
    fprintf (stderr, "gc %s survivor=%d mature=%d forced=%d\n",
             (gc_is_minor == ___GC_MODE_MINOR || gc_is_minor == ___GC_MODE_MINOR_EVAC) ? "minor" : "full",
             (int)___vms->mem.nb_msections_survivor_,
             (int)___vms->mem.nb_msections_mature_,
             force_contract || force_full);

  BARRIER();


  /* Mark the objects that are reachable strongly */

  garbage_collect_mark_strong_phase (___PSPNC);

  BARRIER();

  if (is_coord && ___EXPECT_FALSE(___vms->mem.gc_trace_ >= 2))
    ___process_times (&tr_u, &tr_s, &tr_t2);


  /* Mark the objects that are reachable weakly (fast-bypassed when 0 wills exist) */

  if (___vms->mem.gc_any_wills_ != 0)
    {
      garbage_collect_mark_weak_phase (___PSPNC);
      BARRIER();
    }
  else
    {
      move_continuation (___PSPNC);
      if (is_coord)
        {
          int k;
          int np = ___vms->processor_count;
          for (k = 0; k < np; k++)
            if (!___sync_processor_active(___vms, k))
              move_continuation (___PSANC(___PSTATE_FROM_PROCESSOR_ID(k, ___vms)));
        }
      BARRIER();
    }


  if (is_coord && ___EXPECT_FALSE(___vms->mem.gc_trace_ >= 2))
    ___process_times (&tr_u, &tr_s, &tr_t3);

  /* Process gc hash tables and free unreachable still objects */

  garbage_collect_cleanup_phase (___PSPNC);

  BARRIER();

  if (is_coord && ___EXPECT_FALSE(___vms->mem.gc_trace_ >= 2))
    ___process_times (&tr_u, &tr_s, &tr_t4);


  /* Seal promoted mature sections (Tier 2) or finalize Flat-Copy (Tier 1) */

  if (is_coord)
    {
      gc_refresh_occupied_words_still_vmstate (___vms);

      if (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY &&
          gc_is_minor == ___GC_MODE_FULL)
        {
          gc_finalize_flat_copy_pre_resize_vmstate (___vms);
        }
      else
        {
          gc_seal_and_promote_sections_vmstate (___vms);
        }
      if (gc_is_minor == ___GC_MODE_FULL)
        {
          if (___vms->mem.minor_pre_mature_words_ > 0 &&
              ___vms->mem.occupied_words_mature_movable_ * 2 <=
                ___vms->mem.minor_pre_mature_words_)
            ___vms->mem.major_sweep_collapsed_ = 1;
          gc_policy_record_major_confirmed_live
            (___vms->mem.occupied_words_mature_movable_,
             gc_occupied_words_still_load (___vms),
             force_contract,
             &___vms->mem.major_confirmed_live_words_,
             &___vms->mem.major_confirmed_still_words_,
             &___vms->mem.major_idle_backoff_);
        }
      gc_verify_heap_seal_post (___vms);
      ___vms->mem.gc_need_major_piggyback_ =
        major_gc_prepare_piggyback_coord (___vms) ? 1u : 0u;
      if (___EXPECT_FALSE(___vms->mem.gc_trace_ >= 2))
        ___process_times (&tr_u, &tr_s, &tr_t5);
    }

  BARRIER();

  /* Piggyback concurrent SATB Initial Mark or 4-barrier STW Remark on Minor GC */

  if (___vms->mem.gc_need_major_piggyback_ != 0)
    major_gc_piggyback_at_minor_end (___PSPNC);

  if (is_coord && ___EXPECT_FALSE(___vms->mem.gc_trace_ >= 2))
    ___process_times (&tr_u, &tr_s, &tr_t6);

  /* Resize heap and assign fresh young nurseries (Tier 2) or resume Flat-Copy (Tier 1) */

  if (is_coord)
    {
      overflow = resize_heap (___vms, requested_words_still, force_contract);
      if (overflow && gc_is_minor && gc_is_minor != ___GC_MODE_FULL_IMMIX && !force_full)
        {
          /* Never raise Heap overflow after a Minor GC while dead mature
           * objects remain uncollected: escalate lockstep to a Full Immix GC. */
          overflow = 0;
          overflow_reserve = normal_overflow_reserve;
          gc_is_minor = ___GC_MODE_ESCALATE_FULL;
        }
      else if (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY &&
               gc_is_minor == ___GC_MODE_FULL)
        {
          gc_finalize_flat_copy_post_resize_vmstate (___vms);
          gc_verify_heap_post_gc (___vms);
        }
      else
        {
          gc_assign_post_gc_young_heaps_vmstate (___vms);
          gc_verify_heap_post_gc (___vms);
        }
    }

  BARRIER();

  if (gc_is_minor == ___GC_MODE_ESCALATE_FULL)
    {
      /* Pass 1 move_continuation moved stack_start/stack_break into the new
       * stack_msection and sealed all young heap objects into the mature prefix;
       * sync ___ps->fp and clear stale young-heap cursors before Pass 2! */
      ___ps->fp = alloc_stack_ptr;
      heap_msection = 0;
      ___GC_SET_ALLOC_MSECTION_BASE (___ps, 0);
      alloc_heap_start = 0;
      alloc_heap_ptr = 0;
      alloc_heap_limit = 0;
      words_prev_msections = 0;
      if (is_coord)
        {
          int k;
          int np = ___vms->processor_count;
          for (k = 0; k < np; k++)
            if (!___sync_processor_active(___vms, k))
              {
                ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
                pps->fp = pps->mem.alloc_stack_ptr_;
                pps->mem.heap_msection_ = 0;
                ___GC_SET_ALLOC_MSECTION_BASE (pps, 0);
                pps->mem.alloc_heap_start_ = 0;
                pps->mem.alloc_heap_ptr_ = 0;
                pps->mem.alloc_heap_limit_ = 0;
                pps->mem.words_prev_msections_ = 0;
              }
        }
      force_full = 1;
      BARRIER();
      goto retry_gc;
    }


  /* Guarantee heap fudge */

  if (alloc_heap_ptr > alloc_heap_limit - ___MSECTION_FUDGE)
    next_heap_msection (___ps);


  /* Keep track of bytes allocated by this processor */

  bytes_allocated_minus_occupied -= bytes_occupied(___ps);


  /* Finalize measuring GC statistics and proxy post-GC prep for parked processors */

  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          {
            ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
            if (pps->mem.alloc_heap_ptr_ > pps->mem.alloc_heap_limit_ - ___MSECTION_FUDGE)
              next_heap_msection (pps);
            pps->mem.bytes_allocated_minus_occupied_ -= bytes_occupied(pps);
          }

      ___process_times (&user_time_end, &sys_time_end, &real_time_end);

      user_time = user_time_end - user_time_start;
      sys_time = sys_time_end - sys_time_start;
      real_time = real_time_end - real_time_start;

      if (___EXPECT_FALSE(___vms->mem.gc_trace_ >= 2))
        {
          const char *mstr =
            (tr_mode_in == ___GC_MODE_MINOR) ? "minor" :
            (tr_mode_in == ___GC_MODE_MINOR_EVAC) ? "evac" :
            (tr_mode_in == ___GC_MODE_FULL_IMMIX) ? "full_immix" : "full";
          tr_t7 = real_time_end;
          fprintf (stderr,
            "gc2 #%d mode=%s tot=%.2fms setup=%.2f strong=%.2f weak=%.2f clean=%.2f seal=%.2f piggy=%.2f resize=%.2f "
            "mp=%ld->%ld l2=%d surv=%d mat=%d eff=%d trig=%d secs=%d dirty=%ld(ovf=%ld) "
            "yalloc=%.1fM promo=%.1fM matW=%.1fM holeW=%.1fM stillW=%.1fM bk=%u forced=%d\n",
            (int)nb_gcs + 1, mstr,
            real_time * 1000.0,
            (tr_t1 - tr_t0) * 1000.0,
            (tr_t2 - tr_t1) * 1000.0,
            (tr_t3 - tr_t2) * 1000.0,
            (tr_t4 - tr_t3) * 1000.0,
            (tr_t5 - tr_t4) * 1000.0,
            (tr_t6 - tr_t5) * 1000.0,
            (tr_t7 - tr_t6) * 1000.0,
            (long)tr_mphase_in,
            (long)___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.major_phase_),
            (int)___vms->mem.l2_sections_,
            (int)___vms->mem.nb_msections_survivor_,
            (int)___vms->mem.nb_msections_mature_,
            (int)gc_immix_effective_mature_sections_vmstate (___vms),
            (int)___vms->mem.major_trigger_mature_sections_,
            (___vms->mem.the_msections_ != 0) ? (int)___vms->mem.the_msections_->nb_sections : 0,
            (long)tr_dirty_n,
            (long)tr_dirty_ovf,
            ___CAST(double, ___vms->mem.minor_young_allocated_words_) * ___WS / 1048576.0,
            ___CAST(double, ___vms->mem.minor_promoted_words_) * ___WS / 1048576.0,
            ___CAST(double, ___vms->mem.occupied_words_mature_movable_) * ___WS / 1048576.0,
            ___CAST(double, gc_immix_available_hole_words_vmstate (___vms)) * ___WS / 1048576.0,
            ___CAST(double, gc_occupied_words_still_load (___vms)) * ___WS / 1048576.0,
            (unsigned int)___vms->mem.major_idle_backoff_,
            (int)(force_contract || force_full));
        }

      nb_gcs = nb_gcs + 1.0;
      gc_user_time += user_time;
      gc_sys_time += sys_time;
      gc_real_time += real_time;

      latest_gc_user_time = user_time;
      latest_gc_sys_time = sys_time;
      latest_gc_real_time = real_time;

      {
        ___SIZE_TS pause_us =
          (real_time > 0.0) ? ___CAST(___SIZE_TS, real_time * 1000000.0) : 1;
        ___SIZE_TS live_mov = occupied_words_movable >> 1;
        {
          ___SIZE_TS copied_w =
            (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY)
            ? live_mov
            : ((gc_is_minor == ___GC_MODE_FULL)
               ? ___vms->mem.occupied_words_mature_movable_
               : ___vms->mem.minor_promoted_words_);
          gc_policy_update_pause_telemetry
            (copied_w,
             pause_us,
             &___vms->mem.gc_copy_rate_wpus_ewma_,
             &___vms->mem.gc_root_overhead_us_ewma_);
        }
        if (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY &&
            ___vms->mem.custom_msection_alloc_ == 0 &&
            gc_policy_tier1_should_escalate (live_mov + gc_occupied_words_still_load (___vms),
                                             ___vms->mem.l2_sections_,
                                             ___vms->mem.gc_pause_budget_us_,
                                             pause_us,
                                             &___vms->mem.gc_tier_high_pause_streak_))
          {
            /* Path T-B: escalate to Tier 2 on next GC so FULL promotion cleanly
             * builds card_starts[], separates stack/mature, and arms wb_fast_mask_. */
            ___vms->mem.gc_tier_ = ___GC_TIER_GEN_CONCURRENT;
            ___vms->mem.gc_tier_down_streak_ = 0u;
          }
      }

      {
        /* Deliver ___INTR_GC to an actively executing mutator processor (never
         * into an enlisted IDLE_PARKED worker that immediately returns to sleep),
         * so executable wills and GC finalizers are never starved. */
        ___processor_state intr_ps = ___ps;
        int k;
        int np = ___vms->processor_count;
        for (k = 0; k < np; k++)
          {
            if (___sync_processor_active(___vms, k))
              {
                ___processor_state pk = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
                if (___PROCESSOR_CURRENT_THREAD_FIELD(___PROCESSOR_SCMOBJ(pk)) != ___FAL)
                  {
                    intr_ps = pk;
                    break;
                  }
              }
          }
        ___raise_interrupt_pstate (intr_ps, ___INTR_GC); /* raise gc interrupt */
      }

#ifdef ENABLE_GC_TRACE_PHASES
      ___printf ("----------------------------------------- GC END #%d\n", ___CAST(int,nb_gcs));
#endif
    }

  /* Wait for all processors to finish post-resize msection assignment before
   * reading nb_msections_assigned in prepare_mem_pstate. */
  BARRIER();

  /* Prepare to continue executing program */

  prepare_mem_pstate (___ps);

  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          prepare_mem_pstate (___PSTATE_FROM_PROCESSOR_ID(k, ___vms));
    }

#ifndef ___SINGLE_THREADED_VMS
  if (___ps->mem.wb_solo_lease_ == 0 &&
      ___ps->mem.smp_active_ != 0 &&
      ___AW_LOAD_RELAXED (&___vms->untimed_idle_count_) == ___vms->processor_count - 1)
    ___vm_try_acquire_solo_lease (___ps);
#endif


  ___ACTLOG_END_PS();

  return overflow;
}


#ifdef ___DEBUG_STACK_LIMIT

___BOOL ___stack_limit_debug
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

___BOOL ___stack_limit
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)

#endif
{
  ___PSGET

  /*
   * In a multithreaded VM, the function ___stack_limit can be called
   * concurrently by multiple processors. The VM level memory allocation
   * lock is used to implement a critical section.
   */

  /* Recover processor's stack and heap pointers */

  alloc_stack_ptr = ___ps->fp;
  alloc_heap_ptr  = ___ps->hp;

  /* Service pending asynchronous Major GC handshakes with flushed registers
   * and restore stack_limit before checking for real stack msection overflow. */
  ___gc_poll_async_major_handshake (___ps, 1);
  if (___EXPECT_FALSE(___AW_LOAD_RELAXED(&___ps->unnotified_local_work_) != 0))
    ___vm_flush_unnotified_local_work (___ps);
#ifndef ___SINGLE_THREADED_VMS
  {
    ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
    if (___EXPECT_FALSE(___AW_LOAD_ACQUIRE (&___vms->solo_lease_revoke_req_) != 0))
      ___vm_revoke_solo_lease_self (___ps);
    else if (___ps->mem.wb_solo_lease_ == 0 &&
             ___ps->mem.smp_active_ != 0 &&
             ___AW_LOAD_RELAXED (&___vms->untimed_idle_count_) == ___vms->processor_count - 1)
      ___vm_try_acquire_solo_lease (___ps);
  }
#endif

#ifdef ___DEBUG_STACK_LIMIT
  ___ps->stack_limit_line = line;
  ___ps->stack_limit_file = file;
  ___printf ("___POLL caused ___stack_limit call at %s:%d\n",
             ___ps->poll_file,
             ___ps->poll_line);
#endif

#ifdef ENABLE_CONSISTENCY_CHECKS
  if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1)
    check_fudge_used (___PSPNC);
#endif

  if (alloc_stack_ptr < alloc_stack_limit + ___MSECTION_FUDGE)
    {
      /* Spilling to a new stack msection creates a break frame: mark escaped. */
      ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
      /*
       * There isn't enough free space in the current stack msection.
       */

      ___msection *prev_stack_msection = stack_msection;
      ___WORD *prev_alloc_stack_start = alloc_stack_start;
      ___WORD *prev_alloc_stack_ptr = alloc_stack_ptr;
      ___WORD *prev_stack_break = ___ps->stack_break;
      ___WORD *fp;
      int frame_count;
      int words;

      /*
       * Get a new stack msection.
       */

      ___msection *ms = msection_free_list;

      if (stack_msection != heap_msection &&
          ms != NULL)
        {
          /* we can reuse an existing one */

          msection_free_list = ___CAST(___msection*,ms->base[0]);

          set_stack_msection (___ps, ms);
        }
      else
        {
          /* we need to allocate a new msection */

          ALLOC_MEM_LOCK();

          if (
#ifdef CALL_GC_FREQUENTLY
              --___gc_calls_to_punt < 0 ||
#endif
              compute_free_msection_pool_words() < ___MSECTION_SIZE ||
              compute_free_heap_space_approximately() < ___MSECTION_SIZE)
            {
              ALLOC_MEM_UNLOCK();

              /*
               * Because the GC preserves the topmost contiguous
               * frames in the stack msection (the frames between the
               * stack pointer and the latest break frame), the
               * occupation of the stack msection would increase
               * gradually with subsequent calls to ___stack_limit and
               * this would eventually cause an uncontrolled overflow
               * of the stack msection.
               *
               * To avoid this, a break frame is added at the top of
               * the stack when the topmost contiguous frames in the
               * stack msection take too much space.  This will cause
               * the GC to move all the frames to the heap.
               */

              if ((___ps->stack_break - alloc_stack_ptr) >
                  (___ps->stack_start - ___ps->stack_limit)*2/3)
                {
                  /*
                   * At the top of the current stack msection there are
                   * contiguous frames that occupy more than 2/3 of the
                   * available space.
                   */

                  /*
                   * Add a break frame.
                   */

                  ___FP_ADJFP(alloc_stack_ptr,___BREAK_FRAME_SPACE)
                  ___FP_SET_STK(alloc_stack_ptr,
                                -___BREAK_FRAME_NEXT,
                                ___CAST_WORD(prev_alloc_stack_ptr))
                  ___ps->stack_break = alloc_stack_ptr;
                }

              prepare_mem_pstate (___ps);

              gc_bool_store_relaxed (&gc_triggered_by_limit, 1);

              return 1; /* trigger GC */
            }

          next_stack_msection_without_locking (___ps);

          ALLOC_MEM_UNLOCK();
        }

      /*
       * Move to the new stack msection.
       */

      ___PTR_STORE_RELEASE(&___ps->stack_start, alloc_stack_start);
      alloc_stack_ptr = alloc_stack_start;

      /*
       * Create a "break frame" in the new stack msection.  The break
       * frame is used by the break handler (see _kernel.scm).
       */

      ___FP_ADJFP(alloc_stack_ptr,___FIRST_BREAK_FRAME_SPACE)

      /*
       * Because ___stack_limit is only called by the stack-limit
       * handler in _kernel.scm and it has pushed an internal
       * return frame to the top of the stack, the frame pointer
       * can't be pointing to a break frame,
       * i.e. prev_alloc_stack_ptr != prev_stack_break.
       *
       * If the topmost frame were to be left on the stack, when
       * ___stack_overflow_undo_if_possible would return to it, an
       * uncontrolled overflow of the stack would be possible (because
       * the generated code assumes that after returning from a call
       * to ___stack_limit it is OK to perform a function call without
       * checking the stack limit).
       *
       * For this reason, is is necessary for correctness to transfer
       * the topmost frame to the new stack msection.  However, only
       * transferring the topmost frame may cause the stack limit
       * handler to be called frequently if there are many shallow
       * function calls in a row (calls to ___stack_limit followed by
       * ___stack_overflow_undo_if_possible in a tight loop).  To
       * avoid this performance issue, it is best to transfer a
       * certain number of frames, but no more than up to the break
       * frame.
       */

      fp = prev_alloc_stack_ptr;
      frame_count = 0; /* count of frames to transfer */

      for (;;)
        {
          int fs, link;
          ___WORD ra1 = ___FP_STK(fp,-___FRAME_STACK_RA);
          ___WORD ra2;

          frame_count++;

          if (ra1 == ___GSTATE->internal_return)
            {
              ___WORD actual_ra = ___FP_STK(fp,___RETI_RA);
              ___RETI_GET_FS_LINK(actual_ra,fs,link)
            }
          else
            {
              ___RETN_GET_FS_LINK(ra1,fs,link)
            }

          ___FP_ADJFP(fp,-___FRAME_SPACE(fs)) /* get base of frame */

          ra2 = ___FP_STK(fp,link+1);

          words = fp - prev_alloc_stack_ptr;

          if (fp == prev_stack_break)
            {
              /* reached the break frame */

              /*
               * It is best to not transfer any frames to the new
               * stack msection because there is no performance
               * advantage to do so (there is too little space in the
               * previous stack msection to reuse).
               */

              ___FP_SET_STK(alloc_stack_ptr,
                            -___BREAK_FRAME_NEXT,
                            ___CAST_WORD(prev_alloc_stack_ptr))
              ___FORBID_STACK_OVERFLOW_UNDO(alloc_stack_ptr)
              ___ps->stack_break = alloc_stack_ptr;

              fp = prev_alloc_stack_ptr;

              break;
            }

          ___FP_SET_STK(fp,-___FRAME_STACK_RA,ra2)

          words = fp - prev_alloc_stack_ptr;

          if (frame_count >= 5 || words >= 100)
            {
              /* reached max frame count or max volume */

              /*
               * Save state of previous stack msection in the
               * first break frame of new stack msection to allow
               * returning to the previous stack msection when
               * ___stack_overflow_undo_if_possible is called.
               */

              if ((___GC_SEC_FLAGS_LOAD(prev_stack_msection) & ___GC_SEC_SHARED_STACK_HEAP) != 0)
                {
                  ___FORBID_STACK_OVERFLOW_UNDO(alloc_stack_ptr)
                }
              else
                {
                  ___FP_SET_STK(alloc_stack_ptr,
                                -___FIRST_BREAK_FRAME_STACK_MSECTION,
                                ___CAST_WORD(prev_stack_msection))

                  ___FP_SET_STK(alloc_stack_ptr,
                                -___FIRST_BREAK_FRAME_STACK_BREAK,
                                ___CAST_WORD(prev_stack_break))
                }

              ___FP_SET_STK(alloc_stack_ptr,
                            -___BREAK_FRAME_NEXT,
                            ___CAST_WORD(fp))

              ___ps->stack_break = alloc_stack_ptr;

              memmove (alloc_stack_ptr - words,
                       prev_alloc_stack_ptr,
                       words << ___LWS);

              ___FP_SET_STK(alloc_stack_ptr,
                            link+1,
                            ___GSTATE->handler_break)

              ___FP_ADJFP(alloc_stack_ptr, words)

              break;
            }
        }

      stack_msection_stop_using (___ps, prev_alloc_stack_start, fp);
    }

  prepare_mem_pstate (___ps);

  return 0;
}


___WORD ___stack_overflow_undo_if_possible
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___D_FP
  ___R_FP

  ___msection *ms;

  if (stack_msection != heap_msection &&
      (___GC_SEC_FLAGS_LOAD(stack_msection) & ___GC_SEC_SHARED_STACK_HEAP) == 0 &&
      ___ps->stack_start == &___STK(-___FIRST_BREAK_FRAME_SPACE) &&
      (ms = ___CAST(___msection*,___STK(-___FIRST_BREAK_FRAME_STACK_MSECTION)))
      != NULL &&
      (___GC_SEC_FLAGS_LOAD(ms) & ___GC_SEC_SHARED_STACK_HEAP) == 0)
    {
      /*
       * The current stack msection is not shared with the heap and
       * the break frame is at the start of the stack msection and it
       * was created due to a stack section overflow, so the stack can
       * be moved to the previous stack msection.
       */

      stack_msection->base[0] = ___CAST_WORD(msection_free_list);
      msection_free_list = stack_msection;

      set_stack_msection (___ps, ms);

      ___ps->stack_break =
        ___CAST_WORDPTR(___STK(-___FIRST_BREAK_FRAME_STACK_BREAK));

      alloc_stack_ptr =
        ___CAST_WORDPTR(___STK(-___BREAK_FRAME_NEXT));

      ___PTR_STORE_RELEASE(&___ps->stack_start, alloc_stack_start);

      stack_msection_resume_using (___ps, alloc_stack_start, alloc_stack_ptr);

      prepare_mem_pstate (___ps);

      ___SET_FP(alloc_stack_ptr)

      return ___FRAME_FETCH_RA;
    }

  return ___FAL;
}



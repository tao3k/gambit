___HIDDEN void determine_occupied_words
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var

  /*
   * Compute space occupied by live objects.
   */

  int p;
  int np = ___vms->processor_count;
  /* Non-moving Immix mature sections utilize 100% of their 128,000-word payload
   * without a 2x semispace copy reserve; only young stacks keep 2x reserve. */
  ___SIZE_TS movable = occupied_words_mature_movable + occupied_words_survivor;
  ___SIZE_TS still = 0;
  ___F64 bytes_allocated = 0.0;
  ___BOOL is_flat_copy =
    (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY &&
     nb_msections_mature == 0 &&
     nb_msections_survivor == 0);

  for (p=0; p<np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p,___vms);

      if (is_flat_copy && ps->mem.alloc_heap_ptr_ > ps->mem.alloc_heap_start_)
        movable += 2 * (ps->mem.words_prev_msections_ +
                        ___CAST(___SIZE_TS, ps->mem.alloc_heap_ptr_ - ps->mem.alloc_heap_start_));
      else if (is_flat_copy)
        movable += 2 * ps->mem.words_prev_msections_;

      if (ps->mem.alloc_stack_start_ > ps->mem.alloc_stack_ptr_)
        movable += 2 * ___CAST(___SIZE_TS, ps->mem.alloc_stack_start_ - ps->mem.alloc_stack_ptr_);

      still += ps->mem.words_mature_still_objs_ +
               ps->mem.words_young_still_objs_;

      /*
       * Note that at this point bytes_allocated_minus_occupied is
       * actually the number of bytes allocated by the processor.
       */

      bytes_allocated += ps->mem.bytes_allocated_minus_occupied_;
    }

  occupied_words_movable = movable;
  gc_occupied_words_still_store (___vms, still);

  latest_gc_alloc = bytes_allocated;
  ___gc_atomic_u64_store_release (
    &___vms->mem.vm_gc_alloc_snapshot_bytes_,
    (bytes_allocated > 0.0) ? ___CAST(___U64, bytes_allocated) : 0);
  ___gc_atomic_u64_store_release (&___vms->mem.vm_local_alloc_since_gc_bytes_, 0);

#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}


___HIDDEN ___BOOL resize_heap
   ___P((___virtual_machine_state ___vms,
         ___SIZE_TS requested_words_still,
         ___BOOL force_contract),
        (___vms,
         requested_words_still,
         force_contract)
___virtual_machine_state ___vms;
___SIZE_TS requested_words_still;
___BOOL force_contract;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var

  ___BOOL overflow = 0;
  ___SIZE_TS target_heap_space;
  ___SIZE_TS ths;
  ___SIZE_TS target_movable_space;
  int target_nb_sections;
  ___SIZE_TS recent_history;
  int lower_bound_nb_sections;
  int upper_bound_nb_sections;
  ___SIZE_TS live;
  ___SIZE_TS demand_still;
  ___SIZE_TS free_space;

  /*
   * Compute the space occupied by live objects.
   */

  determine_occupied_words (___vms);
  ___WORD_STORE_RELAXED(&___vms->mem.nb_msections_full_eden_, 0);

  /*
   * Determine the strict minimum number of msections required after
   * the GC.  The code reserves ___MIN_NB_MSECTIONS_PER_PROCESSOR per
   * processor taking the target number of processors into account in
   * case the GC was called as part of the resizing of the VM.
   */

  lower_bound_nb_sections =
    nb_msections_mature + nb_msections_survivor + compute_nb_msections_min(target_processor_count);

  if (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY &&
      nb_msections_mature == 0 &&
      nb_msections_survivor == 0)
    {
      SET_MAX(lower_bound_nb_sections, nb_msections_assigned);
    }
  else
    {
      /* Apply the physical assigned + fresh-Eden floor before checking the cap
       * so a bounded-heap deficit enters recoverable overflow while space
       * remains to execute the exception handler. */
      SET_MAX(lower_bound_nb_sections, nb_msections_assigned + target_processor_count);
      lower_bound_nb_sections += compute_nb_msections_needed (normal_overflow_reserve);
    }

  SET_MAX(lower_bound_nb_sections,
          (compute_nb_msections_needed(occupied_words_movable) +
           nb_msections_stacks));

  /*
   * Collapse-aware history decay: explicit GC or post-sweep mature collapse
   * (>=50% dead mature sections unlinked) collapses burst history in 1 GC;
   * normal automatic GC decays stale history by 25% once demand drops <50%.
   */

  ___BOOL sweep_collapsed = (___vms->mem.major_sweep_collapsed_ != 0);
  ___vms->mem.major_sweep_collapsed_ = 0;

  {
    ___SIZE_TS current_target =
      adjust_heap (occupied_words_movable + occupied_words_still + requested_words_still) +
      normal_overflow_reserve;
    ___SIZE_TS pre_hist = max_target_heap_space_in_recent_history (___vms);
    ___BOOL immediate_history_collapse =
      gc_policy_should_collapse_history (force_contract,
                                         sweep_collapsed,
                                         ___GSTATE->setup_params.max_heap,
                                         current_target,
                                         pre_hist,
                                         ___vms->mem.low_water_streak_);
    decay_target_heap_space_history (___vms, current_target, immediate_history_collapse);
  }

  recent_history = max_target_heap_space_in_recent_history (___vms);

  /*
   * Determine how to resize the heap assuming the requested space is
   * live and no heap overflow happens, but if this would cause a heap
   * overflow then try again after setting requested_words_still to
   * zero and lowering the overflow reserve to make some free space
   * available to handle the heap overflow.
   */

  while (1)
    {
      /*
       * At most 2 iterations are executed. From the first to second
       * iteration, the following variables will change values:
       *
       *   overflow will be 0 at first iteration and 1 at second iteration
       *   overflow_reserve will be lower at second iteration
       *   requested_words_still will be 0 at second iteration
       */

      /* Size the heap for confirmed live stills plus pending request without
       * mutating occupied_words_still or latest_gc_still prior to C-heap alloc. */
      demand_still = occupied_words_still + requested_words_still;

      live = occupied_words_movable + occupied_words_still;

      /*
       * Determine the size to grow/shrink the heap at the end of the
       * GC, taking into account the resizing policy (live ratio and
       * min/max heap size).
       */

      target_heap_space = adjust_heap (occupied_words_movable + demand_still) + normal_overflow_reserve;

      /*
       * Sub-linear MemBalancer generational nursery cap at steady state, paired
       * with closed-loop high-survival nursery stride (White ISMM'13):
       *   - Cap the current GC's live-driven demand (target_heap_space) to
       *     mature + O(sqrt(mature)) while letting recent_history smoothly
       *     absorb transient working-set drops (preventing mmap/munmap yo-yo
       *     and premature mature promotion on cyclic workloads).
       *   - Under sustained >=50% survival ramps (high_survival_streak_ >= 1
       *     and retained >= l2_sections_), widen nursery stride up to 1x retained
       *     (capped at hardware soft_cap_sections_) for O(log L) builds.
       */
      if (force_contract)
        {
          ___vms->mem.high_survival_streak_ = 0;
          ___vms->mem.minor_surv_rate_ema_ = 0u;
        }

      if (!force_contract &&
          (nb_msections_mature + nb_msections_survivor) > 0 &&
          !___GSTATE->mem.min_heap_explicit &&
          !___GSTATE->mem.live_percent_explicit)
        {
          int retained_secs = nb_msections_mature + nb_msections_survivor;
          int smp_floor = 0;
          if (target_processor_count > 1)
            smp_floor =
              retained_secs +
              compute_nb_msections_min(target_processor_count) +
              compute_nb_msections_needed(requested_words_still + normal_overflow_reserve) +
              gc_policy_lazy_smp_nursery_headroom
                (target_processor_count,
                 retained_secs,
                 ___vms->mem.l2_sections_,
                 0,
                 gc_smp_nursery_headroom(target_processor_count));
          target_heap_space = gc_policy_bound_target_heap_words
            (target_heap_space,
             retained_secs,
             nb_msections_stacks,
             occupied_words_movable,
             demand_still,
             requested_words_still,
             normal_overflow_reserve,
             lower_bound_nb_sections,
             target_processor_count,
             ___GSTATE->setup_params.max_heap,
             ___vms->mem.high_survival_streak_,
             smp_floor,
             ___vms->mem.l2_sections_,
             ___vms->mem.soft_cap_sections_);

          /* Closed-loop Pause-SLA nursery cap (Path P3): when GAMBIT_GC_PAUSE_US > 0,
           * cap Tier 2 nursery sections using measured copy bandwidth & survival EWMA. */
          if (___vms->mem.gc_pause_budget_us_ > 0 &&
              ___vms->mem.gc_copy_rate_wpus_ewma_ > 0)
            {
              int sla_nursery = gc_policy_pause_sla_nursery_cap_secs
                (___vms->mem.gc_pause_budget_us_,
                 ___vms->mem.gc_root_overhead_us_ewma_,
                 ___vms->mem.gc_copy_rate_wpus_ewma_,
                 ___vms->mem.minor_surv_rate_ema_,
                 target_processor_count);
              if (sla_nursery > 0)
                {
                  int sla_base = compute_nb_msections_needed (occupied_words_movable);
                  int sla_non_stack_secs;
                  if (retained_secs > sla_base)
                    sla_base = retained_secs;
                  sla_non_stack_secs =
                    sla_base + sla_nursery +
                    compute_nb_msections_needed (requested_words_still + normal_overflow_reserve);
                  ___SIZE_TS sla_words =
                    ___CAST(___SIZE_TS, sla_non_stack_secs) *
                      (___MSECTION_SIZE - 2 * ___MSECTION_FUDGE) +
                    demand_still;
                  if (sla_words < target_heap_space)
                    target_heap_space = sla_words;
                }
            }
        }

      ths = target_heap_space; /* remember target_heap_space for history */

      SET_MAX(ths, recent_history);

      target_movable_space = (ths > demand_still) ? (ths - demand_still) : 0;

      /*
       * Compute the number of msections required after the GC.
       */

      target_nb_sections =
        compute_nb_msections_needed(target_movable_space) +
        nb_msections_stacks;

      SET_MAX(target_nb_sections, lower_bound_nb_sections);

      if (target_processor_count > 1)
        {
          /*
           * Parallel copying GC spreads live objects across per-processor
           * assigned msections, and each processor may acquire a fresh heap
           * msection immediately after resize_heap. Keep SMP heaps above
           * nb_msections_assigned plus per-processor headroom (smoothly
           * clamped by upper_bound_nb_sections below when max_heap > 0).
           */
          int smp_base_sections =
            nb_msections_mature + nb_msections_survivor + compute_nb_msections_min(target_processor_count);
          int smp_min_sections;

          SET_MAX(smp_base_sections, nb_msections_assigned);

          smp_min_sections =
            smp_base_sections +
            compute_nb_msections_needed(requested_words_still + normal_overflow_reserve) +
            gc_policy_lazy_smp_nursery_headroom
              (target_processor_count,
               nb_msections_mature + nb_msections_survivor,
               ___vms->mem.l2_sections_,
               force_contract,
               gc_smp_nursery_headroom (target_processor_count));

          SET_MAX(target_nb_sections, smp_min_sections);
        }

      upper_bound_nb_sections = target_nb_sections;

      if (___GSTATE->setup_params.max_heap > 0)
        {
          int raw_cap = gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                                     demand_still);
          ___BOOL full_d = gc_policy_allow_full_span_mature (___GSTATE->setup_params.max_heap,
                                                             custom_msection_alloc != 0,
                                                             raw_cap,
                                                             target_processor_count);
          int mut_cap = gc_policy_mutator_section_cap (___GSTATE->setup_params.max_heap,
                                                       raw_cap,
                                                       nb_msections_mature,
                                                       nb_msections_survivor,
                                                       full_d,
                                                       target_processor_count);
          upper_bound_nb_sections =
            (mut_cap < target_nb_sections) ? mut_cap : target_nb_sections;

          SET_MIN(target_nb_sections, upper_bound_nb_sections);
        }

      /*
       * Check if there was a heap overflow.
       */

      if (overflow) break;

      if (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY &&
          nb_msections_mature == 0 &&
          nb_msections_survivor == 0)
        free_space = compute_msection_space(target_nb_sections - nb_msections_stacks) -
                     occupied_words_movable;
      else
        free_space = compute_free_heap_space_in_msections(target_nb_sections);

      if (free_space <  overflow_reserve)
        {
          /*
           * Trigger a recoverable heap overflow.
           */

          overflow = 1;

          /*
           * Get space from overflow reserve to handle heap overflow.
           */

          overflow_reserve >>= 1; /* make 50% of reserve usable */

          if (overflow_reserve < (normal_overflow_reserve>>2))
            fatal_heap_overflow ();

          /*
           * Retry sizing without the pending still request.
           */

          requested_words_still = 0;
          demand_still = occupied_words_still;
        }
      else
        break;
    }

  /* Never contract below mature + per-processor stack/heap sections + overflow
   * reserve sections (+ scaled young runway when unbounded and not explicitly
   * contracting, avoiding both nursery starvation on large mature heaps and
   * page-fault bloat on tiny p1 heaps). */
  {
    int retained_ms = nb_msections_mature + nb_msections_survivor;
    int min_proc_secs = compute_nb_msections_min (target_processor_count);
    int reserve_secs = compute_nb_msections_needed (normal_overflow_reserve);
    int raw_cap_sec = gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                                   demand_still);
    ___BOOL full_d_post = gc_policy_allow_full_span_mature (___GSTATE->setup_params.max_heap,
                                                            custom_msection_alloc != 0,
                                                            raw_cap_sec,
                                                            target_processor_count);
    int cap_sec = gc_policy_mutator_section_cap (___GSTATE->setup_params.max_heap,
                                                 raw_cap_sec,
                                                 nb_msections_mature,
                                                 nb_msections_survivor,
                                                 full_d_post,
                                                 target_processor_count);
    int min_young_runway =
      gc_policy_min_young_runway (retained_ms,
                                  ___vms->mem.l2_sections_,
                                  0,
                                  force_contract,
                                  ___GSTATE->setup_params.max_heap,
                                  cap_sec,
                                  min_proc_secs,
                                  reserve_secs);
    int min_post_gc =
      retained_ms + min_proc_secs + reserve_secs + min_young_runway;
    int live_target_nb_sections;
    if (!force_contract &&
        ___GSTATE->setup_params.nursery_kib != 0 &&
        !___GSTATE->mem.live_percent_explicit &&
        ___GSTATE->setup_params.max_heap == 0 &&
        ___vms->mem.gc_pause_budget_us_ == 0)
      {
        int nursery = nursery_floor_sections (___GSTATE->setup_params.nursery_kib);
        if (___vms->mem.major_idle_backoff_ > 0 &&
            !___vms->mem.surv_demand_active_ &&
            !___vms->mem.high_survival_streak_)
          {
            /* Only scale the movable msection nursery floor by confirmed live
             * movable words — off-heap C-malloc stills live outside msections
             * and must not inflate movable nursery by 4x RSS. */
            ___SIZE_TS live_words = ___vms->mem.major_confirmed_live_words_;
            ___SIZE_TS sections = 4 * compute_nb_msections_needed (live_words);
            int cap = ___vms->mem.soft_cap_sections_;
            int target = sections < ___CAST(___SIZE_TS, cap)
                         ? ___CAST(int, sections) : cap;
            SET_MAX(nursery, target);
          }
        SET_MAX(min_post_gc, retained_ms + nb_msections_stacks +
                reserve_secs + nursery);
      }

    SET_MAX(target_nb_sections, min_post_gc);

    /* Compute current-GC live-demand section count WITHOUT stale recent_history
     * inflation so `gc_policy_apply_contraction_deadband` detects true low-water
     * (`live_target * 2 < prev`) on GC 1 instead of stacking history-decay GCs
     * on top of the K = 4 cooldown (which otherwise stalls `low_water_streak_`
     * at 0 behind local nursery recycling on large-L2 CPUs). */
    {
      ___SIZE_TS live_movable =
        (target_heap_space > demand_still)
        ? (target_heap_space - demand_still)
        : 0;
      live_target_nb_sections =
        compute_nb_msections_needed (live_movable) + nb_msections_stacks;
      SET_MAX(live_target_nb_sections, lower_bound_nb_sections);
      if (target_processor_count > 1)
        {
          int smp_base_sections =
            nb_msections_mature + nb_msections_survivor +
            compute_nb_msections_min (target_processor_count);
          int smp_min_sections;
          SET_MAX(smp_base_sections, nb_msections_assigned);
          smp_min_sections =
            smp_base_sections +
            compute_nb_msections_needed (requested_words_still + normal_overflow_reserve) +
            gc_policy_lazy_smp_nursery_headroom
              (target_processor_count,
               nb_msections_mature + nb_msections_survivor,
               ___vms->mem.l2_sections_,
               force_contract,
               gc_smp_nursery_headroom (target_processor_count));
          SET_MAX(live_target_nb_sections, smp_min_sections);
        }
      if (___GSTATE->setup_params.max_heap > 0 &&
          live_target_nb_sections > upper_bound_nb_sections)
        live_target_nb_sections = upper_bound_nb_sections;
      SET_MAX(live_target_nb_sections, min_post_gc);
      if (live_target_nb_sections > target_nb_sections)
        live_target_nb_sections = target_nb_sections;
    }

    {
      int prev_nb_sections = (the_msections != 0) ? the_msections->nb_sections : 0;
      int pre_gc_nb_sections = ___vms->mem.pre_gc_nb_sections_;
      int retained_ms_now = nb_msections_mature + nb_msections_survivor;
      int satb_floor = gc_policy_satb_min_mature_sections (___vms->mem.l2_sections_);
      int policy_target_secs = target_nb_sections;
      ___vms->mem.pre_gc_nb_sections_ = 0;
      if (!force_contract &&
          prev_nb_sections > 0 &&
          live_target_nb_sections < target_nb_sections &&
          live_target_nb_sections * 2 < prev_nb_sections)
        policy_target_secs = live_target_nb_sections;
      target_nb_sections = gc_policy_apply_contraction_deadband
        (policy_target_secs,
         prev_nb_sections,
         pre_gc_nb_sections,
         retained_ms_now,
         ___vms->mem.l2_sections_,
         ___vms->mem.high_survival_streak_,
         force_contract,
         sweep_collapsed,
         ___GSTATE->setup_params.max_heap,
         cap_sec,
         &___vms->mem.low_water_streak_);
      if (___GSTATE->setup_params.max_heap > 0 && target_nb_sections > cap_sec)
        target_nb_sections = cap_sec;
      if (target_nb_sections < prev_nb_sections)
        decay_target_heap_space_history (___vms, target_heap_space, 1);
      /* Unconditional STW Hint-Table Coherence Barrier (Pillar 1): evict any
       * dead mature sections unlinked during sweep/evac even when the heap holds
       * steady under hysteresis or expands during OP_VM_RESIZE. */
      gc_compact_all_mature_hint_tables_vmstate (___vms);
      if (target_nb_sections < prev_nb_sections)
        ___vms->mem.young_tail_needs_virgin_sweep_ = 1;
      adjust_msections (___vms, &the_msections, target_nb_sections);
      if (force_contract)
        flush_warm_msection_pool (___vms);
      else if (target_nb_sections < prev_nb_sections)
        {
          int hot_cap = gc_policy_warm_hot_cap (target_nb_sections,
                                                ___vms->mem.l2_sections_,
                                                ___vms->mem.soft_cap_sections_);
          if (sweep_collapsed && hot_cap > satb_floor)
            hot_cap = satb_floor;
          trim_warm_msection_pool (___vms, hot_cap);
        }
      if (the_msections != 0 && the_msections->nb_sections != prev_nb_sections)
        {
          /* `gc_compact_all_mature_hint_tables_vmstate` already evicted dead
           * mature sections above, and `adjust_msections` strictly trims unused
           * young-tail sections (`gc_gen == 0`) above `retained_ms_now`, so
           * mature hint tables remain intact without spurious overflow=1. */
          gc_ensure_dirty_sec_hint_cap_vmstate (___vms, the_msections->nb_sections);
          gc_refresh_young_head (___vms);
          gc_radix_rebuild (___vms);
        }
    }
  }

  /*
   * Detect heap overflows caused by failure to allocate msections
   * from the C heap. These heap overflows can happen even when a
   * maximum heap size was not set in the runtime options, for example
   * if the virtual memory is exhausted.
   */

  if (the_msections->nb_sections < target_nb_sections)
    {
      /*
       * Trigger a recoverable heap overflow.
       */

      overflow = 1;

      /*
       * Get space from overflow reserve to handle heap overflow.
       */

      overflow_reserve >>= 1; /* make 50% of reserve usable */

      if (overflow_reserve < (normal_overflow_reserve>>2))
        fatal_heap_overflow ();

      /*
       * Drop pending still demand on section-allocation overflow.
       */

      requested_words_still = 0;
      demand_still = occupied_words_still;
    }

  if (!overflow)
    {
      add_to_target_heap_space_history (___vms, target_heap_space);

      free_space = compute_free_heap_space_in_msections(the_msections->nb_sections);

      if (free_space > normal_overflow_reserve)
        {
          /*
           * Now that there is enough free space, reset the overflow
           * reserve to its normal value.
           */

          overflow_reserve = normal_overflow_reserve;
        }
    }

  heap_size = compute_heap_size();

  /*
   * Maintain GC statistics.
   */

  latest_gc_heap_size = ___CAST(___F64,heap_size) * ___WS;

  latest_gc_live = ___CAST(___F64,live) * ___WS;
  latest_gc_movable = ___CAST(___F64,occupied_words_movable) * ___WS;
  latest_gc_still = ___CAST(___F64,occupied_words_still) * ___WS;

  return overflow;

#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}


___HIDDEN void mark_registers_from
   ___P((___PSD
         ___processor_state src_ps),
        (___PSV
         src_ps)
___PSDKR
___processor_state src_ps;)
{
  ___PSGET

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_REGISTER;
#endif

  mark_array (___PSP src_ps->r, sizeof(src_ps->r)/sizeof(*src_ps->r));
}


___HIDDEN void mark_registers
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  mark_registers_from (___PSP ___ps);
}


___HIDDEN void mark_saved_from
   ___P((___PSD
         ___processor_state src_ps),
        (___PSV
         src_ps)
___PSDKR
___processor_state src_ps;)
{
  ___PSGET

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_SAVED;
#endif

  mark_array (___PSP src_ps->saved, sizeof(src_ps->saved)/sizeof(*src_ps->saved));
}


___HIDDEN void mark_saved
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  mark_saved_from (___PSP ___ps);
}


___HIDDEN void mark_type_cache_from
   ___P((___PSD
         ___processor_state src_ps),
        (___PSV
         src_ps)
___PSDKR
___processor_state src_ps;)
{
  ___PSGET

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_TYPE_CACHE;
#endif

  mark_array (___PSP src_ps->type_cache, sizeof(src_ps->type_cache)/sizeof(*src_ps->type_cache));
}


___HIDDEN void mark_type_cache
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  mark_type_cache_from (___PSP ___ps);
}


___HIDDEN void mark_processor_scmobj_from
   ___P((___PSD
         ___processor_state src_ps),
        (___PSV
         src_ps)
___PSDKR
___processor_state src_ps;)
{
  ___PSGET

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_PROCESSOR_SCMOBJ;
#endif

  mark_array (___PSP
              ___BODY0_AS(___PROCESSOR_SCMOBJ(src_ps),___tSTRUCTURE),
              ___PROCESSOR_SIZE);
}


___HIDDEN void mark_processor_scmobj
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  mark_processor_scmobj_from (___PSP ___ps);
}


___HIDDEN void mark_vm_scmobj
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_VM_SCMOBJ;
#endif

  mark_array (___PSP
              ___BODY0_AS(___VM_SCMOBJ(___vms),___tSTRUCTURE),
              ___VM_SIZE);
}


___HIDDEN void mark_reachable_from_marked
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET

#ifndef ___SINGLE_THREADED_VMS

  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___VOLATILE ___WORD *workers_count = &scan_workers_count[traverse_weak_refs];
  int np = ___vms->processor_count;
  int id = ___PROCESSOR_ID(___ps,___vms); /* id of this processor */
  int i;

 continue_local_scan:

#endif

  do
    {
      scan_still_objs_to_scan (___PSPNC);
      scan_movable_objs_to_scan (___PSPNC);
    } while (___CAST_WORDPTR(still_objs_to_scan) != 0);

#ifndef ___SINGLE_THREADED_VMS

  if (___vms->mem.gc_is_single_worker_ != 0)
    return;

#define ___GC_SCAN_STEAL_WORK_CYCLES 64

  {
    int _cph = traverse_weak_refs;
    ___VOLATILE ___WORD *pub_word = &___vms->mem.scan_chunks_published_[_cph];

    for (;;)
      {
        if ((___WORD_LOAD_ACQUIRE(pub_word) & ~___CAST(___WORD, 1)) != 0)
          {
            for (i = (np - 1) * ___GC_SCAN_STEAL_WORK_CYCLES - 1; i >= 0; i--)
              {
                ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID((id + i % (np - 1) + 1) % np, ___vms);
                ___VOLATILE ___WORD *hcsh;

                if (___PTR_LOAD_ACQUIRE(&ps->mem.heap_chunks_to_scan_head_) !=
                    ___PTR_LOAD_ACQUIRE(&ps->mem.heap_chunks_to_scan_tail_))
                  {
                    ___SPINLOCK_LOCK(ps->mem.heap_chunks_to_scan_lock_);
                    if ((hcsh = ___CAST(___VOLATILE ___WORD*, ___PTR_LOAD_ACQUIRE(&ps->mem.heap_chunks_to_scan_head_))) !=
                        ___CAST(___VOLATILE ___WORD*, ___PTR_LOAD_ACQUIRE(&ps->mem.heap_chunks_to_scan_tail_)))
                      {
                        ___WORD *ptr = ___UNTAG_AS(___WORD_LOAD_ACQUIRE(hcsh), ___FORW);
                        ___PTR_STORE_RELEASE(&ps->mem.heap_chunks_to_scan_head_, ptr);
                        ___SHARED_MEMORY_BARRIER();
                        ___SPINLOCK_UNLOCK(ps->mem.heap_chunks_to_scan_lock_);
                        scan_complete_heap_chunk (___PSP ptr + 1);
                        goto continue_local_scan;
                      }
                    ___SPINLOCK_UNLOCK(ps->mem.heap_chunks_to_scan_lock_);
                  }
              }
          }

        {
          ___WORD pub_snap = ___WORD_LOAD_ACQUIRE(pub_word) & ~___CAST(___WORD, 1);
          ___WORD remaining = ___WORD_FETCH_ADD_ACQ_REL(workers_count, -1) - 1;

          if (remaining == 0)
            {
              ___SHARED_MEMORY_BARRIER();
              if ((___WORD_LOAD_ACQUIRE(pub_word) & 1) != 0)
                {
#ifdef ___SYNC_USE_FUTEX
                  ___CONC_VOLATILE uint32_t *_flk =
                    ___CAST(___CONC_VOLATILE uint32_t*, &___vms->mem.scan_futex_lock_[_cph]);
                  ___CONC_VOLATILE uint32_t *_fsq =
                    ___CAST(___CONC_VOLATILE uint32_t*, &___vms->mem.scan_futex_seq_[_cph]);
                  uint32_t _pv;
                  ___conc_futex_mutex_lock (_flk);
                  _pv = ___conc_futex_cond_bump_locked (_fsq);
                  ___conc_futex_mutex_unlock (_flk);
                  ___conc_futex_cond_wake_all_unlocked (_fsq, _pv);
#else
                  ___MUTEX_LOCK(scan_termination_mutex);
                  ___CONDVAR_BROADCAST(scan_termination_condvar);
                  ___MUTEX_UNLOCK(scan_termination_mutex);
#endif
                }
              break;
            }

          {
            int spin;
            ___BOOL reenlisted = 0;
            for (spin = 0; spin < 1024; spin++)
              {
                if (___WORD_LOAD_ACQUIRE(workers_count) == 0)
                  goto scan_done;
                if ((___WORD_LOAD_ACQUIRE(pub_word) & ~___CAST(___WORD, 1)) != pub_snap)
                  {
                    ___WORD cur = ___WORD_LOAD_ACQUIRE(workers_count);
                    while (cur > 0)
                      {
                        if (___COMPARE_AND_SWAP_WORD(workers_count, cur, cur + 1) == cur)
                          {
                            reenlisted = 1;
                            break;
                          }
                        cur = ___WORD_LOAD_ACQUIRE(workers_count);
                      }
                    if (!reenlisted)
                      goto scan_done;
                    break;
                  }
                ___CPU_RELAX();
              }
            if (reenlisted)
              continue;

#ifdef ___SYNC_USE_FUTEX
            {
              ___CONC_VOLATILE uint32_t *_flk =
                ___CAST(___CONC_VOLATILE uint32_t*, &___vms->mem.scan_futex_lock_[_cph]);
              ___CONC_VOLATILE uint32_t *_fsq =
                ___CAST(___CONC_VOLATILE uint32_t*, &___vms->mem.scan_futex_seq_[_cph]);
              ___conc_futex_mutex_lock (_flk);
              (void)___WORD_FETCH_OR_RELEASE(pub_word, 1);
              ___SHARED_MEMORY_BARRIER();
              while (___WORD_LOAD_ACQUIRE(workers_count) > 0 &&
                     (___WORD_LOAD_ACQUIRE(pub_word) & ~___CAST(___WORD, 1)) == pub_snap)
                ___conc_futex_cond_wait (_fsq, _flk);
              ___conc_futex_mutex_unlock (_flk);
            }
#else
            ___MUTEX_LOCK(scan_termination_mutex);
            (void)___WORD_FETCH_OR_RELEASE(pub_word, 1);
            ___SHARED_MEMORY_BARRIER();
            while (___WORD_LOAD_ACQUIRE(workers_count) > 0 &&
                   (___WORD_LOAD_ACQUIRE(pub_word) & ~___CAST(___WORD, 1)) == pub_snap)
              ___CONDVAR_WAIT(scan_termination_condvar, scan_termination_mutex);
            ___MUTEX_UNLOCK(scan_termination_mutex);
#endif
            {
              ___WORD cur = ___WORD_LOAD_ACQUIRE(workers_count);
              while (cur > 0)
                {
                  if (___COMPARE_AND_SWAP_WORD(workers_count, cur, cur + 1) == cur)
                    {
                      reenlisted = 1;
                      break;
                    }
                  cur = ___WORD_LOAD_ACQUIRE(workers_count);
                }
              if (!reenlisted)
                goto scan_done;
            }
          }
        }
      }
  scan_done: ;
  }

#endif
}


___HIDDEN void garbage_collect_setup_phase
   ___P((___PSD
         ___SIZE_TS requested_words_still,
         ___BOOL force_contract),
        (___PSV
         requested_words_still,
         force_contract)
___PSDKR
___SIZE_TS requested_words_still;
___BOOL force_contract;)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int is_coord = (___PROCESSOR_ID(___ps,___vms) == ___sync_coordinator_id(___vms));

#ifdef ENABLE_GC_ACTLOG_PHASES
  ___ACTLOG_BEGIN_PS(setup_phase,_);
#endif

#ifdef ENABLE_GC_TRACE_PHASES
  if (is_coord)
    ___printf ("garbage_collect_setup_phase\n");
  BARRIER();
#endif

  /* Select Minor vs Full GC and assign initial stack & promotion msections. */

  if (is_coord)
    {
      int p;
      int np = ___vms->processor_count;

      /* Flush all per-processor deferred young stills into young still counters
       * and synchronize occupied_words_still_ before GC mode & cap selection. */
      for (p = 0; p < np; p++)
        {
          ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
          ps->mem.words_young_still_objs_ += ps->mem.words_still_objs_deferred_;
          ps->mem.words_still_objs_deferred_ = 0;
        }
      gc_refresh_occupied_words_still_vmstate (___vms);

#ifndef ___SINGLE_THREADED_VMS
      ___vms->mem.gc_is_single_worker_ = (___sync_active_count(___vms) <= 1) ? 1u : 0u;
#else
      ___vms->mem.gc_is_single_worker_ = 1u;
#endif
      ___vms->mem.full_compact_radix_dirty_ = 0u;
      ___WORD_STORE_RELAXED(&___vms->mem.gc_any_gcht_, 0);
      ___vms->mem.gc_need_major_piggyback_ = 0u;
      {
        int wp;
        int wnp = ___vms->processor_count;
        unsigned char any_w = 0u;
        for (wp = 0; wp < wnp; wp++)
          {
            ___processor_state wps = ___PSTATE_FROM_PROCESSOR_ID(wp, ___vms);
            if (___UNTAG(wps->mem.nonexecutable_wills_) != 0 ||
                ___UNTAG(wps->mem.executable_wills_) != 0)
              {
                any_w = 1u;
                break;
              }
          }
        ___vms->mem.gc_any_wills_ = any_w;
      }
      gc_commit_plab_sections_stw (___vms);
      ___vms->mem.gc_is_minor_ =
        gc_select_minor_or_full (___vms, requested_words_still, force_contract);

      if (___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX)
        {
          major_abort_on_full_gc_vmstate (___vms);
          setup_stack_heap_vmstate_minor (___vms);
        }
      else if (___vms->mem.gc_is_minor_)
        setup_stack_heap_vmstate_minor (___vms);
      else
        {
          major_abort_on_full_gc_vmstate (___vms);
          setup_stack_heap_vmstate (___vms);
        }

#ifndef ___SINGLE_VM
      GLOBAL_MEM_LOCK();
      ___vms->mem.gc_glo_count_ = ___GSTATE->mem.glo_list.count;
      GLOBAL_MEM_UNLOCK();
#endif
    }

  /* Ensure every processor observes gc_is_minor_ before setting up still lists. */
  BARRIER();

  /* Create list of externally referenced still objects to trace */

  setup_still_objs_to_scan (___PSPNC);

  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          {
            ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
            setup_still_objs_to_scan (___PSANC(pps));
          }
    }

#ifdef ENABLE_GC_ACTLOG_PHASES
  ___ACTLOG_END_PS();
#endif
}



___HIDDEN void move_continuation
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET

  ___WORD *start;
  ___SIZE_TS length;
  ___WORD *p1;
  ___WORD *p2;

  start = ___ps->fp;

  if (___ps->mem.gc_wm_cut_fp_ != 0)
    {
      /*
       * Phase 2 of stack watermark promotion (strictly after all marking):
       * copy only the hot slice [fp, gc_wm_cut_fp_) into the fresh stack
       * section and install a break frame linked to the mature ___sFRAME chain.
       */
      ___WORD *cut_fp = ___ps->mem.gc_wm_cut_fp_;
      ___WORD *new_sb = alloc_stack_ptr - ___FIRST_BREAK_FRAME_SPACE;
      length = ___CAST(___SIZE_TS, cut_fp - start);
      p1 = cut_fp;
      p2 = new_sb;

      ___PTR_STORE_RELEASE(&___ps->stack_start, alloc_stack_start);
      ___ps->stack_break = new_sb;

      while (p1 != start)
        *--p2 = *--p1;

      ___FP_SET_STK(new_sb, -___BREAK_FRAME_NEXT, ___ps->mem.gc_wm_cold_cf_)
      ___FORBID_STACK_OVERFLOW_UNDO(new_sb)
      ___FP_SET_STK(new_sb, ___ps->mem.gc_wm_cut_link_ + 1, ___GSTATE->handler_break)

      alloc_stack_ptr = p2;
      ___ps->mem.gc_wm_cut_fp_ = 0;
      ___ps->mem.gc_wm_cut_link_ = 0;
      ___ps->mem.gc_wm_cold_cf_ = ___FIX(0);
      return;
    }

  length = (___ps->stack_break + ___FIRST_BREAK_FRAME_SPACE) - start;

  p1 = start + length;
  p2 = alloc_stack_ptr;

  ___PTR_STORE_RELEASE(&___ps->stack_start, alloc_stack_start);
  ___ps->stack_break = p2 - ___FIRST_BREAK_FRAME_SPACE;

  while (p1 != start)
    *--p2 = *--p1;

  alloc_stack_ptr = p2;

  ___FORBID_STACK_OVERFLOW_UNDO(alloc_stack_ptr) /* not a stack section overflow */
}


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

  for (p=0; p<np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p,___vms);

      if (ps->mem.alloc_stack_start_ > ps->mem.alloc_stack_ptr_)
        movable += 2 * ___CAST(___SIZE_TS, ps->mem.alloc_stack_start_ - ps->mem.alloc_stack_ptr_);

      still += ps->mem.words_still_objs_;

      /*
       * Note that at this point bytes_allocated_minus_occupied is
       * actually the number of bytes allocated by the processor.
       */

      bytes_allocated += ps->mem.bytes_allocated_minus_occupied_;
    }

  occupied_words_movable = movable;
  occupied_words_still = still;

  latest_gc_alloc = bytes_allocated;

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
  ___SIZE_TS free_space;

  /*
   * Compute the space occupied by live objects.
   */

  determine_occupied_words (___vms);

  /*
   * Determine the strict minimum number of msections required after
   * the GC.  The code reserves ___MIN_NB_MSECTIONS_PER_PROCESSOR per
   * processor taking the target number of processors into account in
   * case the GC was called as part of the resizing of the VM.
   */

  lower_bound_nb_sections =
    nb_msections_mature + nb_msections_survivor + compute_nb_msections_min(target_processor_count);

  SET_MAX(lower_bound_nb_sections, nb_msections_assigned);

  SET_MAX(lower_bound_nb_sections,
          (compute_nb_msections_needed(occupied_words_movable) +
           nb_msections_stacks));

  /*
   * Collapse-aware history decay: explicit GC collapses burst history in 1 GC;
   * automatic GC decays stale history by 25% once live demand drops below half.
   */

  {
    ___SIZE_TS current_target =
      adjust_heap (occupied_words_movable + occupied_words_still + requested_words_still) +
      normal_overflow_reserve;
    decay_target_heap_space_history (___vms, current_target, force_contract);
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

      /* Pretend requested space is live */
      occupied_words_still += requested_words_still;

      live = occupied_words_movable + occupied_words_still;

      /*
       * Determine the size to grow/shrink the heap at the end of the
       * GC, taking into account the resizing policy (live ratio and
       * min/max heap size).
       */

      target_heap_space = adjust_heap (live) + normal_overflow_reserve;

      /*
       * Sub-linear MemBalancer generational nursery cap at steady state, paired
       * with closed-loop high-survival nursery stride (White ISMM'13):
       *   - Cap the current GC's live-driven demand (target_heap_space) to
       *     mature + O(sqrt(mature)) while letting recent_history smoothly
       *     absorb transient working-set drops (preventing mmap/munmap yo-yo
       *     and premature mature promotion on cyclic workloads).
       *   - Under sustained >=50% survival ramps (high_survival_streak_ >= 2
       *     and nb_msections_mature >= 4), widen nursery stride up to 1x mature
       *     (capped at ___GC_HIGH_SURVIVAL_STRIDE_CAP_SECS) for O(log L) builds.
       */
      if (force_contract)
        ___vms->mem.high_survival_streak_ = 0;

      if (!force_contract &&
          (nb_msections_mature + nb_msections_survivor) > 0 &&
          !___GSTATE->mem.min_heap_explicit &&
          !___GSTATE->mem.live_percent_explicit)
        {
          int retained_secs = nb_msections_mature + nb_msections_survivor;
          int nursery_cap =
            gc_high_survival_nursery_cap_sections (retained_secs,
                                                   ___vms->mem.high_survival_streak_);
          int gen_cap_sections =
            retained_secs +
            nb_msections_stacks +
            nursery_cap +
            compute_nb_msections_needed(occupied_words_still + normal_overflow_reserve);
          int floor_sections = lower_bound_nb_sections;
          if (___GSTATE->setup_params.max_heap == 0 && target_processor_count > 1)
            {
              int smp_floor =
                retained_secs +
                compute_nb_msections_min(target_processor_count) +
                compute_nb_msections_needed(occupied_words_still + normal_overflow_reserve) +
                gc_smp_nursery_headroom(target_processor_count);
              SET_MAX(floor_sections, smp_floor);
            }
          SET_MAX(gen_cap_sections, floor_sections);
          {
            ___SIZE_TS gen_cap_words =
              ___CAST(___SIZE_TS, gen_cap_sections) * ___MSECTION_SIZE +
              occupied_words_still;
            SET_MIN(target_heap_space, gen_cap_words);
          }
          if ((___vms->mem.high_survival_streak_ >= 2 && retained_secs >= 2) ||
              (___vms->mem.high_survival_streak_ >= 1 && retained_secs >= 1 && retained_secs <= 48))
            {
              int ramp_cap = (retained_secs > 64) ? 96 : 128;
              int ramp_nursery = retained_secs * 2;
              if (ramp_nursery > ___GC_HIGH_SURVIVAL_STRIDE_CAP_SECS)
                ramp_nursery = ___GC_HIGH_SURVIVAL_STRIDE_CAP_SECS;
              if (ramp_nursery > ramp_cap)
                ramp_nursery = ramp_cap;
              {
                int ramp_target =
                  retained_secs +
                  nb_msections_stacks +
                  ramp_nursery +
                  compute_nb_msections_needed(occupied_words_still + normal_overflow_reserve);
                ___SIZE_TS ramp_words =
                  ___CAST(___SIZE_TS, ramp_target) * ___MSECTION_SIZE +
                  occupied_words_still;
                SET_MAX(target_heap_space, ramp_words);
              }
            }
        }

      ths = target_heap_space; /* remember target_heap_space for history */

      SET_MAX(ths, recent_history);

      target_movable_space = ths - occupied_words_still;

      /*
       * Compute the number of msections required after the GC.
       */

      target_nb_sections = compute_nb_msections_needed(target_movable_space) +
                           nb_msections_stacks;

      SET_MAX(target_nb_sections, lower_bound_nb_sections);

      if (___GSTATE->setup_params.max_heap == 0 && target_processor_count > 1)
        {
          /*
           * Parallel copying GC spreads live objects across per-processor
           * assigned msections, and each processor may acquire a fresh heap
           * msection immediately after resize_heap. Keep unbounded SMP heaps
           * above nb_msections_assigned plus per-processor headroom and
           * still/reserve footprint so active msections are never freed and
           * post-GC allocation budgets stay positive.
           */
          int smp_base_sections =
            nb_msections_mature + nb_msections_survivor + compute_nb_msections_min(target_processor_count);
          int smp_min_sections;

          SET_MAX(smp_base_sections, nb_msections_assigned);

          smp_min_sections =
            smp_base_sections +
            compute_nb_msections_needed(occupied_words_still + normal_overflow_reserve) +
            gc_smp_nursery_headroom(target_processor_count);

          SET_MAX(target_nb_sections, smp_min_sections);
        }

      upper_bound_nb_sections = target_nb_sections;

      if (___GSTATE->setup_params.max_heap > 0)
        {
          ___SIZE_TS max_heap_words =
            ___CAST(___SIZE_TS, ___GSTATE->setup_params.max_heap >> ___LWS);
          if (occupied_words_still >= max_heap_words)
            upper_bound_nb_sections = 0;
          else
            {
              ___SIZE_TS avail_sections =
                (max_heap_words - occupied_words_still) / ___MSECTION_SIZE;
              upper_bound_nb_sections =
                (avail_sections < target_nb_sections)
                ? ___CAST(int, avail_sections)
                : target_nb_sections;
            }

          SET_MIN(target_nb_sections, upper_bound_nb_sections);
        }

      /*
       * Check if there was a heap overflow.
       */

      if (overflow) break;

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
           * Stop pretending requested space is live.
           */

          occupied_words_still -= requested_words_still;
          requested_words_still = 0;
        }
      else
        break;
    }

  /* Never contract below mature + per-processor stack/heap sections + overflow
   * reserve sections (+ small young runway when unbounded and not explicitly
   * contracting, preventing 190 KiB nursery starvation once mature >= 2). */
  {
    int min_young_runway =
      (!force_contract && (nb_msections_mature + nb_msections_survivor) > 0 && ___GSTATE->setup_params.max_heap == 0)
      ? 4
      : 0;
    int min_post_gc =
      nb_msections_mature + nb_msections_survivor +
      compute_nb_msections_min(target_processor_count) +
      compute_nb_msections_needed(normal_overflow_reserve) +
      min_young_runway;
    SET_MAX(target_nb_sections, nb_msections_assigned + compute_nb_msections_needed(normal_overflow_reserve));
    SET_MAX(target_nb_sections, min_post_gc);
  }

  {
    int prev_nb_sections = (the_msections != 0) ? the_msections->nb_sections : 0;
    /* Hysteresis deadband on automatic contraction prevents 1-section
     * mmap/munmap page-fault thrashing while still contracting promptly
     * on explicit (##gc) (force_contract) or >25% live-set drops. */
    if (!force_contract &&
        ___GSTATE->setup_params.max_heap == 0 &&
        prev_nb_sections > 0 &&
        target_nb_sections < prev_nb_sections)
      {
        int deadband = (prev_nb_sections >> 2) + 2;
        if (prev_nb_sections - target_nb_sections < deadband)
          target_nb_sections = prev_nb_sections;
      }
    adjust_msections (&the_msections, target_nb_sections);
    if (force_contract || target_nb_sections <= 4)
      flush_warm_msection_pool ();
    if (the_msections != 0 && the_msections->nb_sections != prev_nb_sections)
      {
        gc_refresh_young_head (___vms);
        gc_radix_rebuild (___vms);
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
       * Stop pretending requested space is live.
       */

      occupied_words_still -= requested_words_still;
      requested_words_still = 0;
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


___HIDDEN void mark_registers
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_REGISTER;
#endif

  mark_array (___PSP ___ps->r, sizeof(___ps->r)/sizeof(*___ps->r));
}


___HIDDEN void mark_saved
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_SAVED;
#endif

  mark_array (___PSP ___ps->saved, sizeof(___ps->saved)/sizeof(*___ps->saved));
}


___HIDDEN void mark_type_cache
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_TYPE_CACHE;
#endif

  mark_array (___PSP ___ps->type_cache, sizeof(___ps->type_cache)/sizeof(*___ps->type_cache));
}


___HIDDEN void mark_processor_scmobj
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_PROCESSOR_SCMOBJ;
#endif

  mark_array (___PSP
              ___BODY0_AS(___PROCESSOR_SCMOBJ(___ps),___tSTRUCTURE),
              ___PROCESSOR_SIZE);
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


___HIDDEN void mark_global_variables
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int id = ___PROCESSOR_ID(___ps,___vms); /* id of this processor */
  int active_n = ___sync_active_count(___vms);
  int active_rank = ___sync_active_rank(___vms, id);

  if (active_n <= 0 || active_rank < 0)
    return;

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_GLOBAL_VAR;
#endif

  /*
   * Mark a portion of the global variables across the dense active roster.
   */

#ifdef ___SINGLE_VM

  {
    int lo = (active_rank * ___GLO_SUBLIST_COUNT) / active_n;
    int hi = ((active_rank + 1) * ___GLO_SUBLIST_COUNT) / active_n;

    while (lo < hi)
      {
        ___glo_sublist_struct *sl = &___GSTATE->mem.glo_list.sublist[lo];
        ___glo_struct *glo = sl->head;

        while (glo != 0)
          {
#ifdef ___DEBUG_GARBAGE_COLLECT_globals
            print_global_var_name (glo);
            ___printf ("\n");
#endif
            mark_array (___PSP &___GLOCELL(glo->val), 1);
            glo = glo->next;
          }

        lo++;
      }
  }

#else

  {
    int n = ___vms->mem.gc_glo_count_;
    int lo = (active_rank * n) / active_n;
    int hi = ((active_rank + 1) * n) / active_n;

    mark_array (___PSP
                ___VMSTATE_FROM_PSTATE(___ps)->glos+lo,
                hi-lo);
  }

#endif
}


___HIDDEN void mark_symkey_tables
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_SYMKEY_TABLE;
#endif

  mark_array (___PSP &___GSTATE->symbol_table, 1);
  mark_array (___PSP &___GSTATE->keyword_table, 1);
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

#define ___GC_SCAN_STEAL_WORK_CYCLES 1000

  for (;;)
    {
      /* Try stealing a queued chunk from another processor */

      for (i = (np-1) * ___GC_SCAN_STEAL_WORK_CYCLES - 1; i>=0; i--)
        {
          ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID((i + i%(np-1) + 1) % np,___vms);
          ___VOLATILE ___WORD *hcsh;

          if (ps->mem.heap_chunks_to_scan_head_ !=
              ps->mem.heap_chunks_to_scan_tail_)
            {
              /* only try stealing when chunk FIFO is non-empty */

              ___SPINLOCK_LOCK(ps->mem.heap_chunks_to_scan_lock_);

              if ((hcsh=ps->mem.heap_chunks_to_scan_head_) !=
                  ps->mem.heap_chunks_to_scan_tail_)
                {
                  /* chunk FIFO is really non-empty */

                  ___WORD *ptr = ___UNTAG_AS(*hcsh, ___FORW);

                  ps->mem.heap_chunks_to_scan_head_ = ptr;

                  ___SHARED_MEMORY_BARRIER(); /* share heap_chunks_to_scan_head */

                  ___SPINLOCK_UNLOCK(ps->mem.heap_chunks_to_scan_lock_);

                  scan_complete_heap_chunk (___PSP ptr+1);

                  goto continue_local_scan;
                }
              else
                {
                  ___SPINLOCK_UNLOCK(ps->mem.heap_chunks_to_scan_lock_);
                }
            }
        }

      /* Signal being idle and wait for more work or termination */

      ___MUTEX_LOCK(scan_termination_mutex);

      {
        ___WORD remaining = ___WORD_LOAD_RELAXED(workers_count) - 1;
        ___WORD_STORE_RELEASE(workers_count, remaining);

        if (remaining == 0)
          {
            /* Scan has terminated */

            ___CONDVAR_BROADCAST(scan_termination_condvar);

            ___MUTEX_UNLOCK(scan_termination_mutex);

            break;
          }
        else
          {
            /* Other processors are still actively scanning chunks */

            ___ACTLOG_BEGIN_PS(gc_wait,lightgray);
            ___CONDVAR_WAIT(scan_termination_condvar,scan_termination_mutex);
            ___ACTLOG_END_PS();

            if (___WORD_LOAD_RELAXED(workers_count) == 0)
              {
                ___MUTEX_UNLOCK(scan_termination_mutex);
                break;
              }

            ___WORD_STORE_RELEASE(workers_count,
                                  ___WORD_LOAD_RELAXED(workers_count) + 1);

            ___MUTEX_UNLOCK(scan_termination_mutex);
          }
      }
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

  /* Account for deferred accounting of still object allocation */

  words_still_objs += words_still_objs_deferred;
  words_still_objs_deferred = 0;

  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          {
            ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
            setup_still_objs_to_scan (___PSANC(pps));
            pps->mem.words_still_objs_ += pps->mem.words_still_objs_deferred_;
            pps->mem.words_still_objs_deferred_ = 0;
          }
    }

#ifdef ENABLE_GC_ACTLOG_PHASES
  ___ACTLOG_END_PS();
#endif
}



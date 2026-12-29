___HIDDEN void garbage_collect_mark_strong_phase
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);

#ifdef ENABLE_GC_ACTLOG_PHASES
  ___ACTLOG_BEGIN_PS(mark_strong_phase,_);
#endif

#ifdef ENABLE_GC_TRACE_PHASES
  ___printf ("garbage_collect_mark_strong_phase\n");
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

  mark_vm_scmobj (___PSPNC);
  mark_symkey_tables (___PSPNC);

  mark_rc (___PSPNC);

  mark_global_variables (___PSPNC);

  mark_continuation (___PSPNC);

  mark_registers (___PSPNC);

  mark_saved (___PSPNC);

  mark_type_cache (___PSPNC);

  mark_processor_scmobj (___PSPNC);

  if (gc_is_minor)
    {
      scan_dirty_mature_cards (___PSPNC);
      scan_dirty_mature_stills (___PSPNC);
    }

  mark_reachable_from_marked (___PSPNC);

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

  /*
   * At this point all of the objects accessible from the roots
   * without having to traverse a weak reference have been scanned
   * by the GC.
   */

#ifdef ENABLE_GC_ACTLOG_PHASES
  ___ACTLOG_BEGIN_PS(mark_weak_phase,_);
#endif

#ifdef ENABLE_GC_TRACE_PHASES
  ___printf ("garbage_collect_mark_weak_phase\n");
#endif

  traverse_weak_refs = 1; /* traverse weak references in this phase */

  process_wills (___PSPNC);

  mark_reachable_from_marked (___PSPNC);

  move_continuation (___PSPNC);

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

#ifdef ENABLE_GC_ACTLOG_PHASES
  ___ACTLOG_BEGIN_PS(cleanup_phase,_);
#endif

#ifdef ENABLE_GC_TRACE_PHASES
  ___printf ("garbage_collect_cleanup_phase\n");
#endif

  process_gc_hash_tables (___PSPNC);

  free_unmarked_still_objs (___PSPNC);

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
  ___BOOL overflow = 0;
  ___BOOL force_contract = 0;
  ___BOOL force_full = 0;
  ___F64 user_time_start, sys_time_start, real_time_start;
  ___F64 user_time_end, sys_time_end, real_time_end;
  ___F64 user_time, sys_time, real_time;

  ___ACTLOG_BEGIN_PS(gc,red);

  /* Start measuring GC statistics */

#ifdef ENABLE_GC_TRACE_PHASES
  ___printf ("----------------------------------------- GC START #%d\n", ___CAST(int,nb_gcs)+1);
#endif
  ___process_times (&user_time_start, &sys_time_start, &real_time_start);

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

  /* Heap and stack limits request a nursery collection. An explicit
   * collection or a large still allocation collects all generations. */
  force_contract = (requested_words_still == 0 && !gc_triggered_by_limit);
  gc_triggered_by_limit = 0;

 retry_gc:

  garbage_collect_setup_phase (___PSP requested_words_still,
                               force_contract || force_full);

  gc_verify_heap_setup_post (___vms);

  if (getenv ("GAMBIT_GC_TRACE"))
    fprintf (stderr, "gc %s survivor=%d mature=%d forced=%d\n",
             gc_is_minor == ___GC_MODE_MINOR ? "minor" : "full",
             (int)___vms->mem.nb_msections_survivor_,
             (int)___vms->mem.nb_msections_mature_,
             force_contract || force_full);


  /* Mark the objects that are reachable strongly */

  garbage_collect_mark_strong_phase (___PSPNC);


  /* Mark the objects that are reachable weakly */

  garbage_collect_mark_weak_phase (___PSPNC);


  /* Process gc hash tables and free unreachable still objects */

  garbage_collect_cleanup_phase (___PSPNC);


  gc_seal_and_promote_sections_vmstate (___vms);
  /* Aggregate post-sweep processor counts before sampling the live set
   * for either policy, and before resize charges any pending request. */
  determine_occupied_words (___vms);
  if (gc_is_minor == ___GC_MODE_FULL)
    {
      gc_update_major_trigger_vmstate (___vms);
      if (___vms->mem.minor_pre_mature_words_ > 0 &&
          ___vms->mem.occupied_words_mature_movable_ * 2 <=
            ___vms->mem.minor_pre_mature_words_)
        ___vms->mem.major_sweep_collapsed_ = 1;
      gc_policy_record_major_confirmed_live
        (___vms->mem.occupied_words_mature_movable_,
         ___vms->mem.occupied_words_still_,
         force_contract || force_full || requested_words_still > 0,
         &___vms->mem.major_confirmed_live_words_,
         &___vms->mem.major_confirmed_still_words_,
         &___vms->mem.major_idle_backoff_);
    }
  gc_verify_heap_seal_post (___vms);

  overflow = resize_heap (___vms, requested_words_still, force_contract);
  if (overflow && gc_is_minor && !force_full)
    {
      /* Never raise Heap overflow after a Minor GC while dead mature
       * objects remain uncollected: retry with a copying major. */
      overflow = 0;
      overflow_reserve = normal_overflow_reserve;
      gc_is_minor = ___GC_MODE_ESCALATE_FULL;
    }
  else
    {
      gc_assign_post_gc_young_heaps_vmstate (___vms);
      gc_verify_heap_post_gc (___vms);
    }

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
      force_full = 1;
      BARRIER();
      goto retry_gc;
    }

  gc_reset_wb_caches (___ps);


  /* Guarantee heap fudge */

  if (alloc_heap_ptr > alloc_heap_limit - ___MSECTION_FUDGE)
    next_heap_msection (___ps);


  /* Keep track of bytes allocated by this processor */

  bytes_allocated_minus_occupied -= bytes_occupied(___ps);


  ___process_times (&user_time_end, &sys_time_end, &real_time_end);

  user_time = user_time_end - user_time_start;
  sys_time = sys_time_end - sys_time_start;
  real_time = real_time_end - real_time_start;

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
    if (___vms->mem.gc_pause_budget_us_ > 0)
      {
        /* A full collection copies the entire live movable heap,
         * even when the mature generation shrinks. */
        ___SIZE_TS copied_w =
          gc_is_minor == ___GC_MODE_FULL
          ? ___vms->mem.occupied_words_mature_movable_
          : ___vms->mem.minor_promoted_words_;
        gc_policy_update_pause_telemetry
          (copied_w,
           pause_us,
           &___vms->mem.gc_copy_rate_wpus_ewma_,
           &___vms->mem.gc_root_overhead_us_ewma_);
      }
  }

  ___raise_interrupt_pstate (___ps, ___INTR_GC);

#ifdef ENABLE_GC_TRACE_PHASES
      ___printf ("----------------------------------------- GC END #%d\n", ___CAST(int,nb_gcs));
#endif
  /* Prepare to continue executing program */

  prepare_mem_pstate (___ps);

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

              gc_triggered_by_limit = 1;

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

              if ((prev_stack_msection->gc_flags & ___GC_SEC_SHARED_STACK_HEAP) != 0)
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
      (stack_msection->gc_flags & ___GC_SEC_SHARED_STACK_HEAP) == 0 &&
      ___ps->stack_start == &___STK(-___FIRST_BREAK_FRAME_SPACE) &&
      (ms = ___CAST(___msection*,___STK(-___FIRST_BREAK_FRAME_STACK_MSECTION)))
      != NULL &&
      (ms->gc_flags & ___GC_SEC_SHARED_STACK_HEAP) == 0)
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

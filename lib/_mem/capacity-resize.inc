#line 6170 ___MEM_SOURCE_FILE
___HIDDEN ___BOOL move_continuation
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int id = ___PROCESSOR_ID(___ps,___vms);
  ___gc_resume_space *r = &___RESUME(___vms,id);
  ___WORD *source_base, *source_past, *dest_base, *dest_past;
  ___SIZE_TS length = 0;
  ___WORD *start;
  ___WORD *p1;
  ___WORD *p2;

  r->copy_admitted = 0;
  if (!___gc_resume_owner_matches(r,___ps) || r->context != ___ps->context)
    { rc_contract_error("Continuation restore has the wrong context"); return 0; }
  if (r->epoch != ___COLLECTION(___vms).epoch)
    { rc_contract_error("Continuation restore has a stale epoch"); return 0; }
  if (___ps->context->fp != r->source_fp ||
      ___ps->context->stack_break != r->source_break)
    { rc_contract_error("Continuation source extent changed after preflight"); return 0; }
  if (!r->source_section || !r->stack_section || stack_msection != r->stack_section)
    { rc_contract_error("Continuation restore lacks its source or destination section"); return 0; }
  source_base = r->source_section->base + r->source_half;
  source_past = source_base + (___MSECTION_SIZE>>1);
  if (!___gc_stack_span_words(source_base, source_past, r->source_fp, r->source_break,
        ___FIRST_BREAK_FRAME_SPACE, &length) || length != r->source_words)
    { rc_contract_error("Continuation source extent leaves its section"); return 0; }
  {
    /* Source identity was captured from the owner's stack_msection_. The
     * carrier's current stack_msection_ is the destination section. */
    section_claim *claim=section_claim_at(r->source_section, r->source_half);
    ___WORD *cell=___gc_stack_first_read_cell(r->source_fp);
    if (claim->stack_state==STACK_ACTIVE && claim->stack_owner!=r->owner)
      { rc_contract_error("Continuation source stack is owned by another carrier"); return 0; }
    if (claim->stack_state!=STACK_ACTIVE || claim->stack_owner!=___ps ||
        r->owner!=___ps || !___gc_stack_cell_inside(r->source_fp, length, cell))
      { rc_contract_error("Continuation source identity does not match its captured stack"); return 0; }
  }
  dest_base = start_of_tospace(r->stack_section);
  dest_past = dest_base + (___MSECTION_SIZE>>1);
  /* The admitted stack floor is the destination lower bound. Exact fit
   * copies every word of that room; one word short copies nothing. */
  if (r->stack_floor == 0 || r->stack_floor != alloc_stack_limit ||
      !___gc_stack_span_fits(dest_base, dest_past, r->stack_floor,
        alloc_stack_ptr, length))
    { rc_contract_error("Continuation copy extent does not fit its destination"); return 0; }

  start = r->source_fp;
  p1 = start + length;
  p2 = alloc_stack_ptr;

  ___WORD_STORE_RELEASE(
    ___CAST(___VOLATILE ___WORD*, &___ps->context->stack_start),
    ___CAST(___WORD, alloc_stack_start));
  ___ps->context->stack_break = p2 - ___FIRST_BREAK_FRAME_SPACE;

  while (p1 != start)
    {
#ifdef ___GAMBIT_DEV_RESTORE_PROBE
      if (p1 == start + 1)
        ___dev_restore_before_final_read(___ps, r->epoch);
#endif
#ifdef ___GC_TEST_BEFORE_FINAL_RESTORE_READ
      if (p1 == start + 1)
        ___GC_TEST_BEFORE_FINAL_RESTORE_READ (p1 - 1);
#endif
      *--p2 = *--p1;
    }

  alloc_stack_ptr = p2;

  /* The copied overflow link belongs to the first break, not the active
   * frame at alloc_stack_ptr.  Restoration replaces its physical ownership
   * just as capture does; use the same canonical first-break projection. */
  ___INVALIDATE_STACK_OVERFLOW_UNDO
  r->copy_admitted = 1;
  return 1;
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
  ___SIZE_TS movable = 0;
  ___SIZE_TS still = 0;
  ___F64 bytes_allocated = 0.0;

  for (p=0; p<np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p,___vms);

      movable += words_movable_objs(ps);

      still += ps->mem.words_still_objs_;
      ps->mem.local_still_credit_ = 0;

      /*
       * Note that at this point bytes_allocated_minus_occupied is
       * actually the number of bytes allocated by the processor.
       */

      bytes_allocated += ps->mem.bytes_allocated_minus_occupied_;
    }

  movable += 2 * ___vms->mem.occupied_words_mature_;

  occupied_words_movable = movable;
  occupied_words_still = still + ___lifecycle_retained_words(___vms);
  reserved_words_still = 0;
  ___vms->mem.still_words_reclaimed_pending_ = 0;

  latest_gc_alloc = bytes_allocated;

#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}


static ___VOLATILE int gc_explicit_contraction_hint_ = 0;

void ___gc_request_contraction ___PVOID
{
#if defined(__ATOMIC_RELEASE)
  __atomic_store_n(&gc_explicit_contraction_hint_, 1, __ATOMIC_RELEASE);
#else
  gc_explicit_contraction_hint_ = 1;
#endif
}

___HIDDEN int gc_take_contraction_hint ___PVOID
{
#if defined(__ATOMIC_ACQ_REL)
  return __atomic_exchange_n(&gc_explicit_contraction_hint_, 0, __ATOMIC_ACQ_REL);
#else
  int v = gc_explicit_contraction_hint_;
  gc_explicit_contraction_hint_ = 0;
  return v;
#endif
}

___HIDDEN uint32_t gc_isqrt_u32(uint32_t n)
{
  uint32_t x = 0;
  uint32_t bit = (uint32_t)1u << 14;
  while (bit > n) bit >>= 2;
  while (bit != 0u)
    {
      if (n >= x + bit)
        {
          n -= x + bit;
          x = (x >> 1) + bit;
        }
      else
        x >>= 1;
      bit >>= 2;
    }
  return x;
}

/* Sub-linear SMP extra nursery headroom (AdaptiveHeapScalingRefinement.lean):
 * avoids O(P) linear 2*P floor bloat at P=8..64 while preserving refill room. */
___HIDDEN int gc_smp_nursery_headroom(int processor_count)
{
  if (processor_count <= 1) return 1;
  if (processor_count <= 2) return processor_count;
  if (processor_count > 1024) processor_count = 1024;
  return 2 + (int)gc_isqrt_u32((uint32_t)processor_count);
}

/* Active multi-core young-nursery floor applied during non-contracting Minor
 * GCs (never at idle startup and never during explicit contraction). Scales
 * proportionally to processor_count (8 sections/core), strictly capped by
 * min(max_heap / 4, phys_mem / 32, 256 sections) so multi-core allocation
 * churn amortizes STW Minor GC barriers without idle-VM memory bloat. */
___HIDDEN int gc_smp_active_young_sections(int processor_count,
                                           ___SIZE_T max_heap_bytes,
                                           ___SIZE_T phys_mem_bytes)
{
  int target;
  int cap = 256;
  if (processor_count <= 1)
    return 0;
  if (processor_count > 1024)
    processor_count = 1024;
  target = processor_count * 8;
  if (max_heap_bytes > 0)
    {
      ___SIZE_T mh_secs = (max_heap_bytes >> ___LWS) / ___MSECTION_SIZE;
      int mh_cap = (mh_secs > 1024u) ? 256 : (int)(mh_secs / 4u);
      if (mh_cap < cap)
        cap = mh_cap;
    }
  if (phys_mem_bytes > 0)
    {
      ___SIZE_T pm_secs = (phys_mem_bytes >> ___LWS) / ___MSECTION_SIZE;
      int pm_cap = (pm_secs > 8192u) ? 256 : (int)(pm_secs / 32u);
      if (pm_cap < cap)
        cap = pm_cap;
    }
  if (target > cap)
    target = cap;
  return target;
}

/* Sub-linear generational young-nursery headroom cap above Immix non-moving
 * mature sections (Slice2V3MemoryEndgameRefinement.lean): avoids growing the
 * young nursery 1:1 with a large non-moving mature heap while preserving full
 * default sizing on small/medium heaps (<= 32 mature sections). */
___HIDDEN int gc_gen_nursery_cap_sections(int mature_sections)
{
  uint32_t clamped;
  int cap;
  if (mature_sections <= 0) return 32;
  clamped = (mature_sections > 65536) ? 65536u : (uint32_t)mature_sections;
  cap = 16 + 4 * (int)gc_isqrt_u32(clamped);
  return (cap < 32) ? 32 : cap;
}

___HIDDEN ___SIZE_TS decay_target_heap_space_history
   (___virtual_machine_state ___vms,
    ___SIZE_TS current_target,
    int force_contract)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var
  ___SIZE_TS max_h = 0;
#if ___TARGET_HEAP_SPACE_HIST_LENGTH > 0
  int i;
  for (i = 0; i < ___TARGET_HEAP_SPACE_HIST_LENGTH; i++)
    {
      ___SIZE_TS e = target_heap_space_hist[i];
      if (force_contract)
        {
          e = (e > current_target) ? current_target : e;
          target_heap_space_hist[i] = e;
        }
      else if (current_target > 0 && e > 0 &&
               (___SIZE_T)current_target <= (~(___SIZE_T)0) / 2u &&
               (___SIZE_T)current_target * 2u < (___SIZE_T)e)
        {
          ___SIZE_TS decayed = e - (e / 4);
          e = (decayed > current_target) ? decayed : current_target;
          target_heap_space_hist[i] = e;
        }
      if (e > max_h)
        max_h = e;
    }
#else
  (void)___vms;
  (void)current_target;
  (void)force_contract;
#endif
  return max_h;
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}


___HIDDEN ___BOOL resize_heap
   ___P((___virtual_machine_state ___vms,
         ___SIZE_TS requested_words_still),
        (___vms,
         requested_words_still)
___virtual_machine_state ___vms;
___SIZE_TS requested_words_still;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var

  ___BOOL overflow = 0;
  ___SIZE_TS target_heap_space;
  ___SIZE_TS ths;
  ___SIZE_TS target_movable_space;
  int target_nb_sections;
  ___SIZE_TS recent_history;
  int force_contract = gc_take_contraction_hint();
  int major_reclaimed =
    ((___COLLECTION(___vms).major_action == 3 || ___COLLECTION(___vms).evac_selective) &&
     ___vms->mem.major_last_reclaimed_sections_ > 0);
  int lower_bound_nb_sections;
  int upper_bound_nb_sections;
  ___SIZE_TS live;
  ___SIZE_TS free_space;

  if (major_reclaimed)
    force_contract = 1;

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

  lower_bound_nb_sections = compute_nb_msections_min(___vms->processor_count);
#ifndef ___SINGLE_THREADED_VMS
  /* GC owns its current closed cohort; future startup pairs are reserved
   * independently. Never contract away assigned or imminent restore ranges. */
  SET_MAX(lower_bound_nb_sections, nb_msections_assigned+
          ___restore_msections(___vms)+___resume_msections(___vms));
#endif

  SET_MAX(lower_bound_nb_sections,
          (compute_nb_msections_needed(occupied_words_movable) +
           nb_msections_stacks));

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

      recent_history = decay_target_heap_space_history (___vms, target_heap_space, force_contract);

      ths = target_heap_space; /* remember target_heap_space for history */

      if (!major_reclaimed)
        SET_MAX(ths, recent_history);

      target_movable_space = ths - occupied_words_still;

      /*
       * Compute the number of msections required after the GC.
       */

      target_nb_sections = compute_nb_msections_needed(target_movable_space) +
                           nb_msections_stacks;

      /* Under non-moving generational Immix, mature sections are NOT copied on
       * Minor GC; bound the young nursery headroom sub-linearly above assigned
       * sections so multi-hundred-MiB mature heaps do not bloat a 1:1 nursery.
       * Strictly honors explicit -:l<N>, min_heap, adjust_heap_hook, and lower_bound. */
      if (___vms->mem.gen_gc_enabled_ != 0 &&
          ___vms->mem.nb_msections_mature_ > 0 &&
          !___live_percent_is_explicit() &&
          ___GSTATE->setup_params.adjust_heap_hook == 0)
        {
          int min_heap_secs =
            compute_nb_msections_needed(___CAST(___SIZE_TS, (___GSTATE->setup_params.min_heap >> ___LWS)));
          int gen_cap =
            nb_msections_assigned +
            compute_nb_msections_needed(normal_overflow_reserve) +
            gc_gen_nursery_cap_sections(___vms->mem.nb_msections_mature_);
          SET_MAX(gen_cap, min_heap_secs);
          SET_MAX(gen_cap, lower_bound_nb_sections);
          if (target_nb_sections > gen_cap)
            target_nb_sections = gen_cap;
        }

      SET_MAX(target_nb_sections, lower_bound_nb_sections);
      if (___COLLECTION(___vms).is_minor &&
          !major_reclaimed &&
          !force_contract &&
          the_msections != 0)
        {
          int keep_nb = (___COLLECTION(___vms).fast_minor_pre_nb > 0)
                        ? ___COLLECTION(___vms).fast_minor_pre_nb
                        : the_msections->nb_sections;
          if (target_nb_sections < keep_nb)
            target_nb_sections = keep_nb;
        }
      if (___vms->processor_count > 1)
        {
          int extra_young = gc_smp_nursery_headroom(___vms->processor_count);
          if (___COLLECTION(___vms).is_minor && !force_contract && !major_reclaimed)
            {
              ___SIZE_T phys_mem = 0;
#ifdef ___USE_MMAP_MSECTIONS
              phys_mem = msection_os_phys_memory_bytes();
#endif
              int active_young =
                gc_smp_active_young_sections(___vms->processor_count,
                                             ___GSTATE->setup_params.max_heap,
                                             phys_mem);
              if (___GSTATE->setup_params.min_heap > 0)
                {
                  ___SIZE_T min_secs =
                    (___GSTATE->setup_params.min_heap >> ___LWS) / ___MSECTION_SIZE;
                  int min_cap = (min_secs > 256u) ? 256 : (int)min_secs;
                  if (active_young > min_cap)
                    active_young = min_cap;
                }
              if (active_young > extra_young)
                extra_young = active_young;
            }
          int smp_nursery_sections =
            nb_msections_assigned +
            compute_nb_msections_needed(normal_overflow_reserve) +
            extra_young;
          SET_MAX(target_nb_sections, smp_nursery_sections);
        }
      upper_bound_nb_sections = target_nb_sections;

      if (___GSTATE->setup_params.max_heap > 0)
        {
          upper_bound_nb_sections =
            ((___GSTATE->setup_params.max_heap >> ___LWS) -
             occupied_words_still) / ___MSECTION_SIZE;

          SET_MAX(target_nb_sections, lower_bound_nb_sections);
          SET_MIN(target_nb_sections, upper_bound_nb_sections);
#ifndef ___SINGLE_THREADED_VMS
          SET_MAX(target_nb_sections, nb_msections_assigned+___restore_msections(___vms));
#endif
        }

      /*
       * Check if there was a heap overflow.
       */

      if (overflow) break;

      free_space = compute_free_heap_space_in_msections(target_nb_sections);

      /* AdaptiveHeapScalingRefinement.lean#Part7 & max_heap_gc_livelock_guard.qnt:
       * Fail-fast circuit breaker against unbounded max_heap GC-thrashing livelock.
       * When explicit max_heap > 0 pins target_nb_sections at upper_bound_nb_sections
       * and 4 consecutive full collections (!is_minor || REMARK) all leave less than
       * 6.25% (1/16) usable headroom (strictly above legacy overflow_reserve so small
       * heaps are untouched), raise recoverable Heap overflow cleanly instead of
       * spinning indefinitely in back-to-back full GCs. Minor GCs preserve streak. */
      {
        int thrash_overflow = 0;
        if (___GSTATE->setup_params.max_heap > 0)
          {
            int is_full_gc = (!___COLLECTION(___vms).is_minor ||
                              ___COLLECTION(___vms).major_action == 3);
            if (is_full_gc)
              {
                int usable_secs = (upper_bound_nb_sections > nb_msections_stacks)
                                    ? (upper_bound_nb_sections - nb_msections_stacks)
                                    : 0;
                ___SIZE_TS usable_max_words = compute_msection_space(usable_secs);
                ___SIZE_TS thrash_headroom = usable_max_words >> 4;
                if (target_nb_sections >= upper_bound_nb_sections &&
                    thrash_headroom > overflow_reserve &&
                    free_space < thrash_headroom)
                  {
                    ___vms->mem.max_heap_thrash_streak_++;
                    if (___vms->mem.max_heap_thrash_streak_ >= 4)
                      {
                        ___vms->mem.max_heap_thrash_streak_ = 0;
                        thrash_overflow = 1;
                      }
                  }
                else
                  ___vms->mem.max_heap_thrash_streak_ = 0;
              }
          }
        else
          ___vms->mem.max_heap_thrash_streak_ = 0;

        if (target_nb_sections > upper_bound_nb_sections ||
            free_space < overflow_reserve ||
            thrash_overflow)
          {
            /*
             * Trigger a recoverable heap overflow.
             */

            ___vms->mem.max_heap_thrash_streak_ = 0;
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
    }

  {
    int keep_spare = (___COLLECTION(___vms).is_minor && !major_reclaimed && !force_contract);
    adjust_msections_ex (___vms, &the_msections, target_nb_sections, keep_spare);
    if (!keep_spare)
      msection_spare_pool_purge(___vms);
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


/* End internal memory fragment. */

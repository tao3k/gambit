/*---------------------------------------------------------------------------*/

#ifdef ___DEBUG_GARBAGE_COLLECT

#define fatal_heap_overflow() fatal_heap_overflow_debug (__LINE__)

___HIDDEN void fatal_heap_overflow_debug
   ___P((int line),
        (line)
int line;)

#else

___HIDDEN void fatal_heap_overflow ___PVOID

#endif
{
  char *msgs[2];

#ifdef ___DEBUG_GARBAGE_COLLECT
  ___printf ("fatal_heap_overflow called at mem.c:%d\n", line);
#endif

  msgs[0] = ___CAST(char*,"Heap overflow");
  msgs[1] = 0;

  ___fatal_error (msgs);
}


___HIDDEN ___msection *next_msection_without_locking
   ___P((___processor_state ___ps,
         ___msection *ms),
        (___ps,
         ms)
___processor_state ___ps;
___msection *ms;)
{
  ___msection *result;

  /*
   * This function allocates an msection from the list of free
   * msections.  This is done when a processor has used up all of the
   * space in its current reserved msection (either heap_msection for
   * a heap allocation or stack_msection for a stack allocation).
   * This operation must be done in a critical section because
   * multiple processors may exhaust their space concurrently, either
   * when doing a GC or when ___stack_limit or ___heap_limit are
   * called.  However, this mutual exclusion is the responsibility of
   * the caller of next_msection_without_locking.
   *
   * A spinlock is appropriate for this critical section because the
   * critical section takes very little time and the requests for new
   * msections happen relatively much less frequently.  An experiment
   * on a 2.6 GHz Intel Core i7 using a tight allocation loop of pairs
   * and ___MSECTION_SIZE=131072, indicates that the critical section
   * lasts 0.2 microseconds and next_msection_without_locking
   * is called every 300 microseconds.
   */

  if (custom_msection_alloc != 0)
    return custom_msection_alloc ();

  if (nb_msections_assigned == nb_msections_mature + nb_msections_survivor)
    result = young_head; /* start at head of free young msections */
  else
    result = alloc_msection->next; /* move to next free msection */

  /* Quarantined full-span Eden from-space (gc_role == 8) and core-private Mature
   * PLAB sections (gc_role == 9) must never be overwritten as young destinations. */
  if (result != 0 && (___U8_LOAD_ACQUIRE(&result->gc_role) == 8 || ___U8_LOAD_ACQUIRE(&result->gc_role) == 9))
    result = 0;

  if (result == 0)
    {
      /*
       * If there are no free msections to allocate the next heap or
       * stack msection, it is possible to use ms for both the heap
       * allocations and stack allocations.  But if it is currently
       * the case that both use the same msection, then it is an error
       * because the garbage collector should have been called to free
       * some space.
       */

      if (stack_msection == heap_msection)
        fatal_heap_overflow ();

      result = ms;
    }
  else
    {
      alloc_msection = result;
      gc_int_store_relaxed (&nb_msections_assigned, nb_msections_assigned + 1);
    }

  return result;
}


___HIDDEN void set_stack_msection
   ___P((___processor_state ___ps,
         ___msection *ms),
        (___ps,
         ms)
___processor_state ___ps;
___msection *ms;)
{
  stack_msection = ms;
  if (ms != 0)
    ___GC_SEC_FLAGS_CLEAR(ms, ___GC_SEC_VIRGIN_EMPTY);

  alloc_stack_limit = start_of_tospace(ms);
  alloc_stack_start = alloc_stack_limit + (___MSECTION_SIZE>>1);
  alloc_stack_ptr = alloc_stack_start;
}


___HIDDEN void set_stack_msection_possibly_sharing_with_heap
   ___P((___processor_state ___ps,
         ___msection *ms),
        (___ps,
         ms)
___processor_state ___ps;
___msection *ms;)
{
  set_stack_msection (___ps, ms);

  if (ms == heap_msection)
    {
      if (ms->gc_full_span != 0)
        fatal_heap_overflow ();
      /*
       * The same msection will be used for the stack and the heap, so
       * adjust the heap and stack limits accordingly.  3/4 of the
       * remaining usable space is assigned to the stack.
       */

      ___SIZE_TS space = alloc_heap_limit - alloc_heap_ptr;

      if (space < 2*___MSECTION_FUDGE)
        fatal_heap_overflow ();

      space = (space - 2*___MSECTION_FUDGE) >> 2; /* 1/4 of usable space */

      alloc_heap_limit = alloc_heap_ptr + (space + ___MSECTION_FUDGE);
      alloc_stack_limit = alloc_stack_ptr - (3*space + ___MSECTION_FUDGE);
      ___GC_SEC_FLAGS_SET(ms, ___GC_SEC_SHARED_STACK_HEAP);
    }

#ifdef ENABLE_CONSISTENCY_CHECKS
  if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1)
    zap_section (alloc_stack_limit, alloc_stack_ptr);
#endif
}


___HIDDEN void stack_msection_stop_using
   ___P((___processor_state ___ps,
         ___WORD *stack_start,
         ___WORD *stack_ptr),
        (___ps,
         stack_start,
         stack_ptr)
___processor_state ___ps;
___WORD *stack_start;
___WORD *stack_ptr;)
{
  words_prev_msections += stack_start - stack_ptr;
}


___HIDDEN void stack_msection_resume_using
   ___P((___processor_state ___ps,
         ___WORD *stack_start,
         ___WORD *stack_ptr),
        (___ps,
         stack_start,
         stack_ptr)
___processor_state ___ps;
___WORD *stack_start;
___WORD *stack_ptr;)
{
  words_prev_msections -= stack_start - stack_ptr;
}


___HIDDEN void next_stack_msection_without_locking
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___msection *ms;
  ms = next_msection_without_locking (___ps, heap_msection);
  gc_int_store_relaxed (&nb_msections_stacks, gc_int_load_relaxed (&nb_msections_stacks) + 1); /* one more msection assigned to stacks */
  set_stack_msection_possibly_sharing_with_heap (___ps, ms);
}


___HIDDEN void next_stack_msection
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___msection *ms;
  ALLOC_MEM_LOCK();
  ms = next_msection_without_locking (___ps, heap_msection);
  gc_int_store_relaxed (&nb_msections_stacks, gc_int_load_relaxed (&nb_msections_stacks) + 1); /* one more msection assigned to stacks */
  ALLOC_MEM_UNLOCK();
  set_stack_msection_possibly_sharing_with_heap (___ps, ms);
}


___HIDDEN void start_heap_chunk
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  alloc_heap_chunk_start = alloc_heap_ptr;
  alloc_heap_chunk_limit = alloc_heap_ptr + ___MSECTION_CHUNK;
}


#define NULL_CHUNK_LINK ___TAG(0, ___FORW)


___HIDDEN void publish_heap_chunk
   ___P((___processor_state ___ps,
         ___WORD *chunk_start,
         ___WORD *chunk_end),
        (___ps,
         chunk_start,
         chunk_end)
___processor_state ___ps;
___WORD *chunk_start;
___WORD *chunk_end;)
{
  if (chunk_end != chunk_start &&
      !(scan_ptr >= chunk_start && scan_ptr < chunk_end))
    {
      /*
       * The chunk being ended is not empty and it isn't currently
       * being scanned, so add it to the heap chunk FIFO and wake any
       * idle processor.
       */

      ___WORD *new_tail = chunk_start - 1;

#ifndef ___SINGLE_THREADED_VMS
      ___SPINLOCK_LOCK(heap_chunks_to_scan_lock);
#endif

      ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, heap_chunks_to_scan_tail),
                            ___TAG(new_tail, ___FORW));

      ___SHARED_MEMORY_BARRIER();

      ___PTR_STORE_RELEASE(&heap_chunks_to_scan_tail, new_tail);

      ___SHARED_MEMORY_BARRIER();

#ifndef ___SINGLE_THREADED_VMS
      ___SPINLOCK_UNLOCK(heap_chunks_to_scan_lock);
      {
        ___virtual_machine_state _cvms = ___VMSTATE_FROM_PSTATE(___ps);
        int _cph = traverse_weak_refs;
        ___WORD _prev_pub =
          ___WORD_FETCH_ADD_ACQ_REL(&_cvms->mem.scan_chunks_published_[_cph], 2);
        if ((_prev_pub & 1) != 0)
          {
#ifdef ___SYNC_USE_FUTEX
            ___CONC_VOLATILE uint32_t *_flk =
              ___CAST(___CONC_VOLATILE uint32_t*, &_cvms->mem.scan_futex_lock_[_cph]);
            ___CONC_VOLATILE uint32_t *_fsq =
              ___CAST(___CONC_VOLATILE uint32_t*, &_cvms->mem.scan_futex_seq_[_cph]);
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
      }
#endif
    }
}


___HIDDEN void end_heap_chunk
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  /*
   * Add the end of chunk marker.
   *
   * This is done even when the chunk is empty, in case the chunk is
   * currently being scanned.
   */

  if (heap_msection == 0)
    return;

  *alloc_heap_ptr++ = NULL_CHUNK_LINK; /* leave space for next chunk's link */
  ___ps->mem.promo_chunk_words_++;

  publish_heap_chunk (___ps, alloc_heap_chunk_start, alloc_heap_ptr);
}


___HIDDEN void set_heap_msection
   ___P((___processor_state ___ps,
         ___msection *ms),
        (___ps,
         ms)
___processor_state ___ps;
___msection *ms;)
{
  heap_msection = ms;
  ___GC_SET_ALLOC_MSECTION_BASE (
    ___ps,
    (___VMSTATE_FROM_PSTATE(___ps)->mem.custom_msection_alloc_ == 0 &&
     ms != 0 &&
     ms->gc_gen == 0)
    ? (___CAST(___UWORD, ms) & ~___GC_MSECTION_ALIGN_MASK)
    : ___CAST(___UWORD, 0));

  if (ms != 0)
    ___GC_SEC_FLAGS_CLEAR(ms, ___GC_SEC_VIRGIN_EMPTY);
  alloc_heap_start = start_of_tospace(ms);
  alloc_heap_limit = alloc_heap_start + (___MSECTION_SIZE>>1);
  alloc_heap_ptr = alloc_heap_start;
}


___HIDDEN void set_heap_msection_possibly_sharing_with_stack
   ___P((___processor_state ___ps,
         ___msection *ms),
        (___ps,
         ms)
___processor_state ___ps;
___msection *ms;)
{
  set_heap_msection (___ps, ms);

  if (ms == stack_msection)
    {
      /*
       * The same msection will be used for the stack and the heap, so
       * adjust the heap and stack limits accordingly.  3/4 of the
       * remaining usable space is assigned to the heap.
       */

      ___SIZE_TS space = alloc_stack_ptr - alloc_stack_limit;

      if (space < 2*___MSECTION_FUDGE)
        fatal_heap_overflow ();

      space = (space - 2*___MSECTION_FUDGE) >> 2; /* 1/4 of usable space */

      alloc_stack_limit = alloc_stack_ptr - (space + ___MSECTION_FUDGE);
      alloc_heap_limit = alloc_heap_ptr + (3*space + ___MSECTION_FUDGE);
      ___GC_SEC_FLAGS_SET(ms, ___GC_SEC_SHARED_STACK_HEAP);
    }

#ifdef ENABLE_CONSISTENCY_CHECKS
  //  if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1)
  //    zap_section (alloc_heap_ptr, alloc_heap_limit);
#endif
}


___HIDDEN void set_promo_heap_msection
   ___P((___processor_state ___ps,
         ___msection *ms),
        (___ps,
         ms)
___processor_state ___ps;
___msection *ms;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  if (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY &&
      ___vms->mem.gc_is_minor_ == ___GC_MODE_FULL)
    {
      ___U8_STORE_RELEASE(&ms->gc_full_span, 0);
      ___U8_STORE_RELEASE(&ms->gc_role, 0);
      ms->gc_gen = 0;
      ms->mature_words = 0;
      set_heap_msection_possibly_sharing_with_stack (___ps, ms);
      ___SHARED_MEMORY_BARRIER();
      return;
    }
  if (___vms->mem.gc_tier_ != ___GC_TIER_FLAT_COPY &&
      (ms == 0 || ms == stack_msection))
    fatal_heap_overflow ();
  ms->minor_scan_words = 0;
  ms->minor_scan_dirty = 0;
  gc_section_reset_cards (ms);
  gc_section_reset_card_starts (ms);
  if (ms != stack_msection &&
      (___GC_SEC_FLAGS_LOAD(ms) & ___GC_SEC_VIRGIN_EMPTY) != 0 &&
      gc_policy_allow_full_span_mature (
        ___GSTATE->setup_params.max_heap,
        ___vms->mem.custom_msection_alloc_ != 0,
        gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                     gc_occupied_words_still_load (___vms)),
        ___vms->processor_count))
    {
      /* Virgin-empty section: promote across 100% of the 128,000-word block
       * (zero 2x semispace reserve tax for non-moving Immix mature sections). */
      ms->active_offset = 0;
      ___U8_STORE_RELEASE(&ms->gc_full_span, 1);
      ___GC_SEC_FLAGS_CLEAR(ms, ___GC_SEC_VIRGIN_EMPTY);
      heap_msection = ms;
      alloc_heap_start = ms->base;
      alloc_heap_limit = ms->base + ___MSECTION_SIZE;
      alloc_heap_ptr = alloc_heap_start;
    }
  else
    {
      ___U8_STORE_RELEASE(&ms->gc_full_span, 0);
      set_heap_msection_possibly_sharing_with_stack (___ps, ms);
    }
  ___GC_SET_ALLOC_MSECTION_BASE (___ps, 0);
  ___ps->mem.promo_chunk_words_ = 0;
  if (ms != stack_msection)
    ___U8_STORE_RELEASE(&ms->gc_role, 1);
  ___SHARED_MEMORY_BARRIER();
}


static inline ___BOOL gc_can_self_heal_local_window
   ___P((___processor_state ___ps,
         ___msection *ms),
        (___ps,
         ms)
___processor_state ___ps;
___msection *ms;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int np = ___vms->processor_count;
  int total_secs;
  int cap_sec;

  if (np <= 1 ||
      ___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY ||
      ms == 0 ||
      ms == stack_msection ||
      ___ps->mem.local_window_high_surv_ != 0 ||
      ___ps->mem.young_still_has_ptrs_ != 0 ||
      words_still_objs_deferred > (___MSECTION_SIZE >> 1))
    return 0;

  total_secs = (___vms->mem.the_msections_ != 0) ? ___vms->mem.the_msections_->nb_sections : 0;
  cap_sec = gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                         gc_occupied_words_still_load (___vms));
  return gc_policy_allow_local_nursery_plab (
    ___GSTATE->setup_params.max_heap,
    ___vms->mem.custom_msection_alloc_ != 0,
    ___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_survivor_,
    total_secs,
    cap_sec,
    np);
}


static inline void set_eden_heap_msection
   ___P((___processor_state ___ps,
         ___msection *ms),
        (___ps,
         ms)
___processor_state ___ps;
___msection *ms;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___UWORD prev_base = ___ps->mem.alloc_msection_base_;
  ___BOOL self_heal_local = gc_can_self_heal_local_window (___ps, ms);
  int cap_sec = gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                             gc_occupied_words_still_load (___vms));
  ___BOOL full_dest = gc_policy_allow_full_span_mature (___GSTATE->setup_params.max_heap,
                                                        ___vms->mem.custom_msection_alloc_ != 0,
                                                        cap_sec,
                                                        ___vms->processor_count);
  int used_full_eden = ___CAST(int, ___WORD_LOAD_RELAXED(&___vms->mem.nb_msections_full_eden_));
  int total_secs = (___vms->mem.the_msections_ != 0) ? ___vms->mem.the_msections_->nb_sections : 0;
  if (!self_heal_local &&
      ms != stack_msection &&
      (___GC_SEC_FLAGS_LOAD(ms) & ___GC_SEC_VIRGIN_EMPTY) != 0 &&
      gc_policy_allow_full_span_eden (___vms->processor_count,
                                      ___vms->mem.nb_msections_mature_,
                                      ___vms->mem.nb_msections_survivor_,
                                      used_full_eden,
                                      total_secs,
                                      ___vms->mem.l2_sections_,
                                      ___GSTATE->setup_params.max_heap,
                                      ___vms->mem.custom_msection_alloc_ != 0,
                                      full_dest,
                                      cap_sec))
    {
      ms->active_offset = 0;
      ms->gc_gen = 0;
      ___U8_STORE_RELEASE(&ms->gc_role, 0);
      ms->gc_full_span = 1;
      ___GC_SEC_FLAGS_CLEAR(ms, ___GC_SEC_VIRGIN_EMPTY);
      ___WORD_FETCH_ADD_RELEASE(&___vms->mem.nb_msections_full_eden_, 1);
      heap_msection = ms;
      ___GC_SET_ALLOC_MSECTION_BASE (
        ___ps,
        ___CAST(___UWORD, ms) & ~___GC_MSECTION_ALIGN_MASK);
      alloc_heap_start = ms->base;
      alloc_heap_limit = ms->base + ___MSECTION_SIZE;
      alloc_heap_ptr = alloc_heap_start;
      ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
      if (prev_base != 0)
        ___ps->mem.wb_young_sec_cache_[(prev_base >> (___LWS + 17)) & (___GC_WB_YOUNG_SEC_CACHE_SIZE - 1)] = prev_base;
    }
  else
    {
      ___GC_SEC_FLAGS_CLEAR(ms, ___GC_SEC_VIRGIN_EMPTY);
      ms->gc_full_span = 0;
      set_heap_msection_possibly_sharing_with_stack (___ps, ms);
      if (self_heal_local && heap_msection == ms && heap_msection != stack_msection)
        {
          memset (___ps->mem.wb_young_sec_cache_, 0, sizeof (___ps->mem.wb_young_sec_cache_));
          memset (___ps->mem.wb_card_cache_, 0, sizeof (___ps->mem.wb_card_cache_));
          ___GC_CLEAR_WB_HOT_CARDS (___ps);
          ___ps->mem.wb_last_glo_slot_ = 0;
          ___ps->mem.local_private_dirty_ = 0;
          ___ps->mem.local_private_tc_ = 0;
          ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 0);
        }
      else
        {
          ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
          if (prev_base != 0)
            ___ps->mem.wb_young_sec_cache_[(prev_base >> (___LWS + 17)) & (___GC_WB_YOUNG_SEC_CACHE_SIZE - 1)] = prev_base;
        }
    }
}


___HIDDEN void next_heap_msection_without_locking
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___msection *ms;
  words_prev_msections += alloc_heap_ptr - alloc_heap_start;
  ms = next_msection_without_locking (___ps, stack_msection);
  set_eden_heap_msection (___ps, ms);
}


___HIDDEN void next_heap_msection
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___msection *ms;
  words_prev_msections += alloc_heap_ptr - alloc_heap_start;
  ALLOC_MEM_LOCK();
  ms = next_msection_without_locking (___ps, stack_msection);
  ALLOC_MEM_UNLOCK();
  set_eden_heap_msection (___ps, ms);
}


/*
 * Acquire the next GC promotion msection (only called from mark_array and
 * mark_captured_continuation during STW collection). Seals the outgoing
 * promotion section's mature_words extent and tags the incoming section for
 * promotion into the mature prefix.
 */
___HIDDEN void next_promo_heap_msection
   ___P((___processor_state ___ps,
         ___SIZE_TS min_words),
        (___ps,
         min_words)
___processor_state ___ps;
___SIZE_TS min_words;)
{
  ___msection *ms;
  words_prev_msections += alloc_heap_ptr - alloc_heap_start;
  if (heap_msection != 0 && heap_msection != stack_msection)
    {
      if (___U8_LOAD_ACQUIRE(&heap_msection->gc_role) == 3)
        {
          if (gc_immix_try_advance_hole_in_section (___ps,
                                                    heap_msection,
                                                    alloc_heap_ptr,
                                                    min_words))
            return;
          gc_immix_seal_hole_section (___VMSTATE_FROM_PSTATE(___ps),
                                      heap_msection,
                                      alloc_heap_ptr,
                                      ___ps->mem.promo_chunk_words_);
        }
      else if (___VMSTATE_FROM_PSTATE(___ps)->mem.gc_tier_ == ___GC_TIER_FLAT_COPY &&
               gc_is_minor == ___GC_MODE_FULL)
        {
          heap_msection->mature_words = 0;
          heap_msection->gc_gen = 0;
          ___U8_STORE_RELEASE(&heap_msection->gc_role, 0);
        }
      else
        {
          gc_immix_seal_fresh_promo_section (___VMSTATE_FROM_PSTATE(___ps),
                                             heap_msection,
                                             alloc_heap_start,
                                             alloc_heap_ptr,
                                             ___ps->mem.promo_chunk_words_,
                                             0);
        }
    }

  if (gc_immix_try_claim_hole_section (___ps, min_words))
    return;

  /* Under tight max_heap, lazily initialize heap_msection == 0 workers: retry
   * claiming a hole section or splice/take one virgin section on first copy. */
  ALLOC_MEM_LOCK();
  {
    ___msection *cand =
      (custom_msection_alloc != 0)
      ? 0
      : ((nb_msections_assigned == nb_msections_mature + nb_msections_survivor)
         ? young_head
         : ((alloc_msection != 0) ? alloc_msection->next : 0));
    if (custom_msection_alloc == 0 &&
        (cand == 0 || ___U8_LOAD_ACQUIRE(&cand->gc_role) == 8 || ___U8_LOAD_ACQUIRE(&cand->gc_role) == 9) &&
        gc_policy_allow_ondemand_copy_tospace (
          ___GSTATE->setup_params.max_heap,
          0,
          gc_is_minor,
          (the_msections != 0) ? the_msections->nb_sections : 0,
          gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                       occupied_words_still)))
      {
        ___msection *after =
          (nb_msections_assigned == nb_msections_mature + nb_msections_survivor)
          ? ((young_head != 0) ? young_head->prev : ((the_msections != 0) ? the_msections->tail : 0))
          : alloc_msection;
        ___msection *fresh =
          splice_fresh_msection_after_without_locking (___VMSTATE_FROM_PSTATE(___ps), &the_msections, after);
        if (fresh != 0)
          {
            if (nb_msections_assigned == nb_msections_mature + nb_msections_survivor)
              young_head = fresh;
            alloc_msection = fresh;
            gc_int_store_relaxed (&nb_msections_assigned, nb_msections_assigned + 1);
            ___VMSTATE_FROM_PSTATE(___ps)->mem.full_compact_radix_dirty_ = 1u;
            ms = fresh;
          }
        else
          ms = next_msection_without_locking (___ps, stack_msection);
      }
    else
      ms = next_msection_without_locking (___ps, stack_msection);
  }
  ALLOC_MEM_UNLOCK();
  set_promo_heap_msection (___ps, ms);
}


___HIDDEN void prepare_heap_msection
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  /*
   * Heap chunks are non-empty, except possibly for the last chunk in
   * the msection.  Consequently, an msection may end with 2
   * consecutive end of chunk markers.  One for the last non-empty
   * chunk and one for an empty chunk.  The heap allocation limit must
   * be adjusted to handle this case.
   */

  alloc_heap_limit -= 2; /* leave space for 2 end of chunk markers */
  ___ps->mem.promo_last_card_key_ = ~___CAST(___UWORD, 0);

  if (heap_msection != 0 &&
      heap_msection != stack_msection &&
      (___CAST(___UWORD, alloc_heap_ptr) & ((___GC_CARD_WORDS << ___LWS) - 1u)) == 0)
    record_mature_obj_start (heap_msection, alloc_heap_ptr);
  *alloc_heap_ptr++ = NULL_CHUNK_LINK; /* link of msection's first chunk */
  ___ps->mem.promo_chunk_words_++;

  start_heap_chunk (___ps);
  if (scan_ptr == 0)
    scan_ptr = alloc_heap_chunk_start;
}


/*
 * Return true iff a processor's contiguous active stack fits strictly inside
 * the 1/4 stack partition of a dual-end shared stack+heap msection with at
 * least 2*___MSECTION_FUDGE headroom so move_continuation can never overrun
 * the shared heap partition.
 */
static inline ___BOOL gc_tier1_stack_fits_shared
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SIZE_TS half = ___MSECTION_SIZE >> 1;
  ___SIZE_TS shared_cap;
  ___SIZE_TS stack_len = 0;

  if (half <= 2 * ___MSECTION_FUDGE)
    return 0;
  shared_cap = ((half - 2 * ___MSECTION_FUDGE) >> 2) + ___MSECTION_FUDGE;
  if (___ps->stack_break != 0 &&
      ___ps->fp != 0 &&
      ___ps->stack_break >= ___ps->fp)
    stack_len = ___CAST(___SIZE_TS,
                        (___ps->stack_break + ___FIRST_BREAK_FRAME_SPACE) - ___ps->fp);
  return (stack_len + 2 * ___MSECTION_FUDGE <= shared_cap);
}


___HIDDEN void setup_stack_heap_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var

  ___msection *s;
  ___msection *alloc;
  ___msection *virg_head = 0, *virg_tail = 0;
  ___msection *half_head = 0, *half_tail = 0;
  ___msection *quar_head = 0, *quar_tail = 0;
  int np = ___vms->processor_count;
  int i;

  /* Clear ___GC_SEC_VIRGIN_EMPTY on every processor's currently active stack
   * and heap msections so live frames/objects can never be misclassified as
   * virgin-empty (and left unflipped) during FULL_COMPACT. */
  for (i = 0; i < np; i++)
    {
      ___processor_state ___ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);
      if (___ps->mem.stack_msection_ != 0)
        ___GC_SEC_FLAGS_CLEAR(___ps->mem.stack_msection_, ___GC_SEC_VIRGIN_EMPTY);
      if (___ps->mem.heap_msection_ != 0)
        ___GC_SEC_FLAGS_CLEAR(___ps->mem.heap_msection_, ___GC_SEC_VIRGIN_EMPTY);
    }

  /* Full-span-safe Cheney compaction (FULL_COMPACT):
   *   1. Quarantine every full-span section (old Mature / Survivor / full-Eden)
   *      at the tail with gc_role == 8 so both halves remain readable Fromspace.
   *   2. Preserve virgin-empty sections at the very front so stacks and dense
   *      1 MiB full-span to-space promotion destinations claim them first.
   *   3. Flip active_offset on half-span sections and place them between virgin
   *      and quarantined sections. */
  s = the_msections->head;
  while (s != 0)
    {
      ___msection *nxt = s->next;
      ___BOOL was_virgin =
        (s->gc_full_span == 0 &&
         s->gc_gen == 0 &&
         (___GC_SEC_FLAGS_LOAD(s) & ___GC_SEC_VIRGIN_EMPTY) != 0);
      s->prev = 0;
      s->next = 0;
      gc_msection_reset_ephemeral_metadata (s);
      if (s->gc_full_span != 0)
        {
          s->gc_gen = 0;
          ___U8_STORE_RELEASE(&s->gc_role, 8);
          ___GC_SEC_FLAGS_STORE(s, 0);
          if (quar_tail != 0) { quar_tail->next = s; s->prev = quar_tail; }
          else quar_head = s;
          quar_tail = s;
        }
      else if (was_virgin)
        {
          s->active_offset = 0;
          s->gc_gen = 0;
          ___U8_STORE_RELEASE(&s->gc_role, 0);
          s->gc_full_span = 0;
          ___GC_SEC_FLAGS_STORE(s, ___GC_SEC_VIRGIN_EMPTY);
          if (virg_tail != 0) { virg_tail->next = s; s->prev = virg_tail; }
          else virg_head = s;
          virg_tail = s;
        }
      else
        {
          s->active_offset = (___MSECTION_SIZE >> 1) - s->active_offset;
          s->gc_gen = 0;
          ___U8_STORE_RELEASE(&s->gc_role, 0);
          s->gc_full_span = 0;
          ___GC_SEC_FLAGS_STORE(s, 0);
          if (half_tail != 0) { half_tail->next = s; s->prev = half_tail; }
          else half_head = s;
          half_tail = s;
        }
      s = nxt;
    }

  {
    /* Draw up to `np` stack sections from `half_head` first so virgin-empty
     * sections preserve full 128K promotion capacity in `FULL_COMPACT`. */
    ___msection *stk_head = 0, *stk_tail = 0;
    int stk_taken = 0;
    while (stk_taken < np && half_head != 0)
      {
        ___msection *hs = half_head;
        half_head = hs->next;
        if (half_head != 0) half_head->prev = 0;
        else half_tail = 0;
        hs->prev = stk_tail;
        hs->next = 0;
        if (stk_tail != 0) stk_tail->next = hs;
        else stk_head = hs;
        stk_tail = hs;
        stk_taken++;
      }
    ___msection *new_head = 0, *new_tail = 0;
    if (stk_head != 0) { new_head = stk_head; new_tail = stk_tail; }
    if (virg_head != 0)
      {
        if (new_tail != 0) { new_tail->next = virg_head; virg_head->prev = new_tail; }
        else new_head = virg_head;
        new_tail = virg_tail;
      }
    if (half_head != 0)
      {
        if (new_tail != 0) { new_tail->next = half_head; half_head->prev = new_tail; }
        else new_head = half_head;
        new_tail = half_tail;
      }
    if (quar_head != 0)
      {
        if (new_tail != 0) { new_tail->next = quar_head; quar_head->prev = new_tail; }
        else new_head = quar_head;
        new_tail = quar_tail;
      }
    the_msections->head = new_head;
    the_msections->tail = new_tail;
  }

  ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_overflow_, 0);
  ___vms->mem.dirty_sec_scan_count_ = 0;
  ___vms->mem.dirty_sec_scan_overflow_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_overflow_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.weak_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.weak_sec_hint_overflow_, 0);
  gc_reset_hole_sec_hints_vmstate (___vms);
  gc_reset_evac_cand_hints_vmstate (___vms);
  gc_reset_evac_tracked_vmstate (___vms);
  ___vms->mem.evac_active_count_ = 0;
  ___vms->mem.evac_active_overflow_ = 0;
  ___vms->mem.major_evac_pending_ = 0;

  ___WORD_STORE_RELAXED(&___vms->mem.surv_claim_epoch_,
                        ___WORD_LOAD_RELAXED(&___vms->mem.surv_claim_epoch_) + 1);
  nb_msections_mature = 0;
  nb_msections_survivor = 0;
  survivor_head = 0;
  occupied_words_mature_movable = 0;
  occupied_words_survivor = 0;
  ___vms->mem.minor_surv_enabled_ = 0;
  ___vms->mem.minor_inplace_surv_words_ = 0;
  ___vms->mem.young_tail_needs_virgin_sweep_ = 1;
  ___vms->mem.young_quar_head_ = quar_head;
  young_head = the_msections->head;
  alloc = young_head;

  /* Assign contiguous stack sections [0..np-1] right at young_head. */
  for (i = 0; i < np; i++)
    {
      ___processor_state ___ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);

      msection_free_list = 0;
      words_prev_msections = 0;
      stack_msection = 0;
      heap_msection = 0;
      ___GC_SET_ALLOC_MSECTION_BASE (___ps, 0);
      surv_msection = 0;
      surv_heap_start = 0;
      surv_heap_ptr = 0;
      surv_heap_limit = 0;
      surv_heap_chunk_start = 0;
      surv_heap_chunk_limit = 0;
      ___ps->mem.gc_saw_surv_ = 0;
      ___ps->mem.gc_saw_old_surv_ = 0;
      ___ps->mem.still_surv_retained_ = 0;
      ___ps->mem.still_retained_count_ = 0;
      ___ps->mem.still_retained_overflow_ = 0u;
      ___ps->mem.glo_retained_count_ = 0u;
      ___ps->mem.glo_retained_overflow_ = 0u;
      gc_wb_reset_sticky_cards (___ps);
      ___ps->mem.gc_wm_cut_fp_ = 0;
      ___ps->mem.gc_wm_cut_link_ = 0;
      ___ps->mem.gc_wm_cold_cf_ = ___FIX(0);

      alloc_msection = alloc;
      ___U8_STORE_RELEASE(&alloc->gc_role, 0);
      ___GC_SEC_FLAGS_CLEAR(alloc, ___GC_SEC_VIRGIN_EMPTY);
      set_stack_msection (___ps, alloc);
      alloc = alloc->next;
    }

  nb_msections_assigned = np;
  nb_msections_stacks   = np;

  /* Assign initial promotion heap sections immediately after the stacks.
   * In Tier 1 Flat-Copy on single-core VMs, share stack & heap dual-ended
   * inside one cache-resident msection (zero split-section RSS tax). */
  for (i = 0; i < np; i++)
    {
      ___processor_state ___ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);

      if (___vms->mem.gc_tier_ != ___GC_TIER_FLAT_COPY &&
          !___sync_processor_active(___vms, i))
        {
          heap_msection = 0;
          ___GC_SET_ALLOC_MSECTION_BASE (___ps, 0);
          alloc_heap_start = 0;
          alloc_heap_ptr = 0;
          alloc_heap_limit = 0;
          alloc_heap_chunk_start = 0;
          alloc_heap_chunk_limit = 0;
          ___ps->mem.promo_chunk_words_ = 0;
          scan_ptr = 0;
          heap_chunks_to_scan = NULL_CHUNK_LINK;
          heap_chunks_to_scan_head = &heap_chunks_to_scan;
          heap_chunks_to_scan_tail = &heap_chunks_to_scan;
          continue;
        }

      if (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY &&
          ((np == 1 && gc_tier1_stack_fits_shared (___ps)) ||
           alloc == 0 || ___U8_LOAD_ACQUIRE(&alloc->gc_role) == 8 || ___U8_LOAD_ACQUIRE(&alloc->gc_role) == 9))
        {
          ___U8_STORE_RELEASE(&stack_msection->gc_role, 0);
          stack_msection->gc_full_span = 0;
          set_heap_msection_possibly_sharing_with_stack (___ps, stack_msection);
        }
      else if (alloc != 0 && ___U8_LOAD_ACQUIRE(&alloc->gc_role) != 8 && ___U8_LOAD_ACQUIRE(&alloc->gc_role) != 9)
        {
          alloc_msection = alloc;
          ___U8_STORE_RELEASE(&alloc->gc_role, (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY) ? 0 : 1);
          set_promo_heap_msection (___ps, alloc);
          alloc = alloc->next;
          nb_msections_assigned++;
        }
      else
        {
          if (___vms->mem.gc_tier_ != ___GC_TIER_FLAT_COPY)
            {
              ___msection *fresh = 0;
              if (gc_policy_allow_ondemand_copy_tospace (
                    ___GSTATE->setup_params.max_heap,
                    ___vms->mem.custom_msection_alloc_ != 0,
                    ___vms->mem.gc_is_minor_,
                    (the_msections != 0) ? the_msections->nb_sections : 0,
                    gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                                 gc_occupied_words_still_load (___vms))))
                fresh = splice_fresh_msection_after_without_locking (___vms, &the_msections, alloc_msection);
              if (fresh == 0)
                fatal_heap_overflow ();
              alloc_msection = fresh;
              ___U8_STORE_RELEASE(&fresh->gc_role, 1);
              set_promo_heap_msection (___ps, fresh);
              nb_msections_assigned++;
              ___vms->mem.full_compact_radix_dirty_ = 1u;
            }
          else
            set_heap_msection_possibly_sharing_with_stack (___ps, stack_msection);
        }

      prepare_heap_msection (___ps);
      scan_ptr = alloc_heap_chunk_start;

      heap_chunks_to_scan = NULL_CHUNK_LINK;
      heap_chunks_to_scan_head = &heap_chunks_to_scan;
      heap_chunks_to_scan_tail = &heap_chunks_to_scan;
    }

#ifndef ___SINGLE_THREADED_VMS

  /* Initialize the active scanning workers count */

  ___WORD_STORE_RELEASE(&scan_workers_count[0], ___sync_active_count(___vms));
  ___WORD_STORE_RELEASE(&scan_workers_count[1], ___sync_active_count(___vms));
  ___WORD_STORE_RELEASE(&___vms->mem.scan_chunks_published_[0], 0);
  ___WORD_STORE_RELEASE(&___vms->mem.scan_chunks_published_[1], 0);

#endif

#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}



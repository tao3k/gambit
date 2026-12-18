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

  msgs[0] = "Heap overflow";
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
  if (result != 0 && (result->gc_role == 8 || result->gc_role == 9))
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
      nb_msections_assigned++;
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
  nb_msections_stacks++; /* one more msection assigned to stacks */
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
  nb_msections_stacks++; /* one more msection assigned to stacks */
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

      *heap_chunks_to_scan_tail = ___TAG(new_tail, ___FORW);

      ___SHARED_MEMORY_BARRIER();

      heap_chunks_to_scan_tail = new_tail;

      ___SHARED_MEMORY_BARRIER();

#ifndef ___SINGLE_THREADED_VMS
      ___SPINLOCK_UNLOCK(heap_chunks_to_scan_lock);
      if (___WORD_LOAD_ACQUIRE(&scan_workers_count[traverse_weak_refs]) <
          ___sync_active_count(___VMSTATE_FROM_PSTATE(___ps)))
        {
          ___MUTEX_LOCK(scan_termination_mutex);
          if (___WORD_LOAD_RELAXED(&scan_workers_count[traverse_weak_refs]) <
              ___sync_active_count(___VMSTATE_FROM_PSTATE(___ps)))
            ___CONDVAR_SIGNAL(scan_termination_condvar);
          ___MUTEX_UNLOCK(scan_termination_mutex);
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

  *alloc_heap_ptr++ = NULL_CHUNK_LINK; /* leave space for next chunk's link */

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
  ___ps->mem.alloc_msection_base_ =
    (___VMSTATE_FROM_PSTATE(___ps)->mem.custom_msection_alloc_ == 0 &&
     ms != 0 &&
     ms->gc_gen == 0)
    ? (___CAST(___UWORD, ms) & ~___GC_MSECTION_ALIGN_MASK)
    : 0;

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
  gc_section_reset_cards (ms);
  gc_section_reset_card_starts (ms);
  if (ms != stack_msection &&
      (ms->gc_flags & ___GC_SEC_VIRGIN_EMPTY) != 0 &&
      ___GSTATE->setup_params.max_heap == 0 &&
      ___VMSTATE_FROM_PSTATE(___ps)->mem.custom_msection_alloc_ == 0)
    {
      /* Virgin-empty section: promote across 100% of the 128,000-word block
       * (zero 2x semispace reserve tax for non-moving Immix mature sections). */
      ms->active_offset = 0;
      ms->gc_full_span = 1;
      ms->gc_flags &= ~___GC_SEC_VIRGIN_EMPTY;
      heap_msection = ms;
      alloc_heap_start = ms->base;
      alloc_heap_limit = ms->base + ___MSECTION_SIZE;
      alloc_heap_ptr = alloc_heap_start;
    }
  else
    {
      ms->gc_full_span = 0;
      set_heap_msection_possibly_sharing_with_stack (___ps, ms);
    }
  ___ps->mem.alloc_msection_base_ = 0;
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
  if (ms != stack_msection &&
      (ms->gc_flags & ___GC_SEC_VIRGIN_EMPTY) != 0 &&
      ___GSTATE->setup_params.max_heap == 0 &&
      ___vms->mem.custom_msection_alloc_ == 0 &&
      (___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_survivor_) > 0)
    {
      ms->active_offset = 0;
      ms->gc_gen = 0;
      ms->gc_role = 0;
      ms->gc_full_span = 1;
      ms->gc_flags &= ~___GC_SEC_VIRGIN_EMPTY;
      heap_msection = ms;
      ___ps->mem.alloc_msection_base_ =
        ___CAST(___UWORD, ms) & ~___GC_MSECTION_ALIGN_MASK;
      alloc_heap_start = ms->base;
      alloc_heap_limit = ms->base + ___MSECTION_SIZE;
      alloc_heap_ptr = alloc_heap_start;
    }
  else
    {
      ms->gc_flags &= ~___GC_SEC_VIRGIN_EMPTY;
      ms->gc_full_span = 0;
      set_heap_msection_possibly_sharing_with_stack (___ps, ms);
    }
}


___HIDDEN void next_heap_msection_without_locking
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___msection *ms;
  ___UWORD prev_base = ___ps->mem.alloc_msection_base_;
  words_prev_msections += alloc_heap_ptr - alloc_heap_start;
  ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
  if (prev_base != 0)
    ___ps->mem.wb_young_sec_cache_[(prev_base >> (___LWS + 17)) & (___GC_WB_YOUNG_SEC_CACHE_SIZE - 1)] = prev_base;
  ms = next_msection_without_locking (___ps, stack_msection);
  set_eden_heap_msection (___ps, ms);
}


___HIDDEN void next_heap_msection
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___msection *ms;
  ___UWORD prev_base = ___ps->mem.alloc_msection_base_;
  words_prev_msections += alloc_heap_ptr - alloc_heap_start;
  ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
  if (prev_base != 0)
    ___ps->mem.wb_young_sec_cache_[(prev_base >> (___LWS + 17)) & (___GC_WB_YOUNG_SEC_CACHE_SIZE - 1)] = prev_base;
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
  if (heap_msection != 0 && heap_msection != stack_msection)
    {
      if (heap_msection->gc_role == 3)
        gc_immix_seal_hole_section (___VMSTATE_FROM_PSTATE(___ps),
                                    heap_msection,
                                    alloc_heap_ptr);
      else
        {
          heap_msection->mature_words =
            ___CAST(___SIZE_TS, alloc_heap_ptr - alloc_heap_start);
          heap_msection->gc_role = 1;
        }
    }
  words_prev_msections += alloc_heap_ptr - alloc_heap_start;

  if (gc_immix_try_claim_hole_section (___ps, min_words))
    return;

  ALLOC_MEM_LOCK();
  ms = next_msection_without_locking (___ps, stack_msection);
  ALLOC_MEM_UNLOCK();
  if (ms != stack_msection)
    ms->gc_role = 1;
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

  *alloc_heap_ptr++ = NULL_CHUNK_LINK; /* link of msection's first chunk */

  start_heap_chunk (___ps);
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
  int np = ___vms->processor_count;
  int i;

  /* Full GC (initial / custom allocator): flip active_offset on EVERY section. */
  for (s = the_msections->head; s != 0; s = s->next)
    {
      s->active_offset = (___MSECTION_SIZE >> 1) - s->active_offset;
      s->gc_gen = 0;
      s->gc_role = 0;
      s->gc_flags = 0;
      s->gc_full_span = 0;
      s->mature_words = 0;
      s->major_snapshot_words = 0;
      s->major_hole_start = 0;
      s->major_hole_end = 0;
      s->major_hole_count = 0;
      s->major_sweep_state = 0;
    }

  ___WORD_STORE_RELAXED(&___vms->mem.surv_claim_epoch_,
                        ___WORD_LOAD_RELAXED(&___vms->mem.surv_claim_epoch_) + 1);
  nb_msections_mature = 0;
  nb_msections_survivor = 0;
  survivor_head = 0;
  occupied_words_mature_movable = 0;
  occupied_words_survivor = 0;
  ___vms->mem.minor_surv_enabled_ = 0;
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
      ___ps->mem.alloc_msection_base_ = 0;
      surv_msection = 0;
      surv_heap_start = 0;
      surv_heap_ptr = 0;
      surv_heap_limit = 0;
      surv_heap_chunk_start = 0;
      surv_heap_chunk_limit = 0;
      ___ps->mem.gc_saw_surv_ = 0;
      ___ps->mem.still_surv_retained_ = 0;
      ___ps->mem.gc_wm_cut_fp_ = 0;
      ___ps->mem.gc_wm_cut_link_ = 0;
      ___ps->mem.gc_wm_cold_cf_ = ___FIX(0);

      alloc->gc_role = 0;
      set_stack_msection (___ps, alloc);
      alloc = alloc->next;
    }

  nb_msections_assigned = np;
  nb_msections_stacks   = np;

  /* Assign initial promotion heap sections immediately after the stacks. */
  for (i = 0; i < np; i++)
    {
      ___processor_state ___ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);

      if (alloc != 0)
        {
          alloc_msection = alloc;
          alloc->gc_role = 1;
          gc_section_reset_cards (alloc);
          gc_section_reset_card_starts (alloc);
          set_heap_msection (___ps, alloc);
          alloc = alloc->next;
          nb_msections_assigned++;
        }
      else
        {
          gc_section_reset_cards (stack_msection);
          gc_section_reset_card_starts (stack_msection);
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

#endif

#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}



/*---------------------------------------------------------------------------*/

/*
 * Tospace object scanning and generational still-object sweep.
 */

#ifdef ___USE_SCAN_NO_FAST_PATH

#define scan_and_advance(ptr, head) scan_no_fast_path(ptr, head)

#else

#define scan_and_advance(ptr, head) \
do { \
  if (((head) & ~___TMASK) == ___MAKE_HD((___PAIR_SIZE<<___LWS),___sPAIR,0)) \
    { \
      mark_array (___PSP (ptr)+2, ___PAIR_SIZE-1); \
      ptr += ___PAIR_SIZE+1; \
    } \
  else \
    scan_no_fast_path(ptr, head); \
} while (0)

#endif


___HIDDEN void setup_still_list_to_scan
   ___P((___WORD list,
         ___WORD **to_scan_out),
        (list,
         to_scan_out)
___WORD list;
___WORD **to_scan_out;)
{
  ___WORD *base = ___CAST(___WORD*, list);
  ___WORD *to_scan = *to_scan_out;

  while (base != 0)
    {
      ___WORD refcnt =
#ifndef ___SINGLE_THREADED_VMS
        ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &base[___STILL_REFCOUNT]));
#else
        base[___STILL_REFCOUNT];
#endif
      if (refcnt == 0)
        base[___STILL_MARK] = -1;
      else if (!___subtype_has_scmobj_ptrs(___HD_SUBTYPE(base[___STILL_HEADER])))
        base[___STILL_MARK] = 0; /* leaf still object: keep live without scanning */
      else
        {
          base[___STILL_MARK] = ___CAST(___WORD, to_scan);
          to_scan = base;
        }
      base = ___CAST(___WORD*, base[___STILL_LINK]);
    }

  *to_scan_out = to_scan;
}


___HIDDEN void setup_still_objs_to_scan
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___WORD *to_scan = 0;

  /* Minor GC traces only young_still_objs; Full GC traces both lists. */
  setup_still_list_to_scan (young_still_objs, &to_scan);
  if (!gc_is_minor)
    setup_still_list_to_scan (still_objs, &to_scan);

  still_objs_to_scan = ___CAST(___WORD, to_scan);
}


___HIDDEN void scan_still_objs_to_scan
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___WORD *base;

  while ((base = ___CAST(___WORD*,still_objs_to_scan)) != 0)
    {
      ___WORD *body = base + ___STILL_BODY;
      still_objs_to_scan =
#ifndef ___SINGLE_THREADED_VMS
        ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]));
#else
        base[___STILL_MARK];
#endif
      scan (___PSP body, body[-1], 0);
    }
}


___HIDDEN void scan_complete_heap_chunk
   ___P((___PSD
         ___WORD *start),
        (___PSV
         start)
___PSDKR
___WORD *start;)
{
  ___PSGET
  ___WORD *ptr = start;
  ___WORD head;
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___msection *mat_sec = 0;
  ___msection *new_surv_sec = 0;

  if ((___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0) &&
      ___vms->mem.custom_msection_alloc_ == 0)
    {
      ___msection *csec =
        ___CAST(___msection*, ___CAST(___UWORD, start) & ~___GC_MSECTION_ALIGN_MASK);
      unsigned char crole = (csec != 0) ? ___U8_LOAD_ACQUIRE(&csec->gc_role) : 0;
      if (csec != 0 && (csec->gc_gen == 1 || crole == 1 || crole == 3))
        mat_sec = csec;
      else if (csec != 0 && csec->gc_gen == 0 && crole == 7 &&
               ___vms->mem.nb_msections_survivor_ > 0)
        new_surv_sec = csec;
    }

#ifdef ENABLE_GC_ACTLOG_SCAN_COMPLETE_HEAP_CHUNK
  ___ACTLOG_BEGIN_PS(scan_complete_heap_chunk,_);
#endif

  if (mat_sec != 0)
    {
      while (!___TESTTYPE(head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ptr)), ___FORW))
        {
          ___WORD *obj_lo = ptr;
          ___ps->mem.gc_saw_surv_ = 0;
          scan_and_advance(ptr, head);
          if (___EXPECT_FALSE(___ps->mem.gc_saw_surv_ != 0))
            gc_dirty_mature_range (___VMSTATE_FROM_PSTATE(___ps), mat_sec, obj_lo, ptr);
        }
    }
  else if (new_surv_sec != 0)
    {
      while (!___TESTTYPE(head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ptr)), ___FORW))
        {
          ___WORD *obj_lo = ptr;
          ___ps->mem.gc_saw_old_surv_ = 0;
          scan_and_advance(ptr, head);
          if (___EXPECT_FALSE(___ps->mem.gc_saw_old_surv_ != 0))
            gc_dirty_mature_range (___VMSTATE_FROM_PSTATE(___ps), new_surv_sec, obj_lo, ptr);
        }
    }
  else
    {
      while (!___TESTTYPE(head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ptr)), ___FORW)) /* not end of complete chunk? */
        {
          scan_and_advance(ptr, head); /* note: this advances ptr */
        }
    }

#ifdef ENABLE_GC_ACTLOG_SCAN_COMPLETE_HEAP_CHUNK
  ___ACTLOG_END_PS();
#endif
}


___HIDDEN void scan_movable_objs_to_scan
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___WORD *ptr = scan_ptr;
  ___VOLATILE ___WORD *hcsh;

  for (;;)
    {
      ___WORD head;
      {
        ___BOOL track_mat =
          ((___VMSTATE_FROM_PSTATE(___ps)->mem.minor_surv_enabled_ != 0 ||
            ___VMSTATE_FROM_PSTATE(___ps)->mem.nb_msections_survivor_ != 0) &&
           heap_msection != 0 &&
           heap_msection != stack_msection);
        while (ptr != alloc_heap_ptr)
          {
            ___WORD *obj_lo = ptr;
            if (___TESTTYPE(head = *ptr, ___FORW))
              break;
            if (track_mat)
              {
                ___msection *cur_mat = heap_msection;
                ___ps->mem.gc_saw_surv_ = 0;
                scan_and_advance(ptr, head);
                if (___EXPECT_FALSE(___ps->mem.gc_saw_surv_ != 0))
                  {
                    ___msection *osec =
                      (___VMSTATE_FROM_PSTATE(___ps)->mem.custom_msection_alloc_ == 0)
                      ? ___CAST(___msection*, ___CAST(___UWORD, obj_lo) & ~___GC_MSECTION_ALIGN_MASK)
                      : cur_mat;
                    gc_dirty_mature_range (___VMSTATE_FROM_PSTATE(___ps), osec, obj_lo, ptr);
                  }
              }
            else
              scan_and_advance(ptr, head);
          }
      }

      scan_ptr = ptr; /* remember where scan ended */

      if (surv_msection != 0 && surv_heap_ptr > surv_heap_chunk_start)
        {
          end_surv_chunk (___ps);
          if (surv_heap_ptr >= surv_heap_limit)
            {
              surv_msection->mature_words =
                ___CAST(___SIZE_TS, surv_heap_ptr - surv_heap_start);
              ___U8_STORE_RELEASE(&surv_msection->gc_role, 7);
              surv_msection = 0;
              surv_heap_ptr = 0;
              surv_heap_limit = 0;
            }
          else
            start_surv_chunk (___ps);
        }

      if (ptr == alloc_heap_ptr &&
          ___PTR_LOAD_ACQUIRE(&heap_chunks_to_scan_head) ==
          ___PTR_LOAD_ACQUIRE(&heap_chunks_to_scan_tail))
        return;

#ifndef ___SINGLE_THREADED_VMS
      ___SPINLOCK_LOCK(heap_chunks_to_scan_lock);
#endif

      while ((hcsh=___CAST(___VOLATILE ___WORD*, ___PTR_LOAD_ACQUIRE(&heap_chunks_to_scan_head))) !=
             ___CAST(___VOLATILE ___WORD*, ___PTR_LOAD_ACQUIRE(&heap_chunks_to_scan_tail)))
        {
          ___WORD *cptr = ___UNTAG_AS(___WORD_LOAD_ACQUIRE(hcsh), ___FORW);

          ___PTR_STORE_RELEASE(&heap_chunks_to_scan_head, cptr);

          ___SHARED_MEMORY_BARRIER(); /* share heap_chunks_to_scan_head */

#ifndef ___SINGLE_THREADED_VMS
          ___SPINLOCK_UNLOCK(heap_chunks_to_scan_lock);
#endif

          scan_complete_heap_chunk (___PSP cptr+1);

#ifndef ___SINGLE_THREADED_VMS
          ___SPINLOCK_LOCK(heap_chunks_to_scan_lock);
#endif
        }

#ifndef ___SINGLE_THREADED_VMS
      ___SPINLOCK_UNLOCK(heap_chunks_to_scan_lock);
#endif

      ptr = scan_ptr;
      if (ptr != alloc_heap_ptr &&
          (ptr == 0 || ___TESTTYPE(*ptr, ___FORW)))
        {
          ptr = alloc_heap_chunk_start;
          scan_ptr = ptr;
        }
    }
}


___HIDDEN void free_unmarked_still_objs
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET

  if (gc_is_minor)
    {
      /* Minor GC: sweep ONLY young_still_objs and promote survivors to still_objs. */
      ___WORD *base = ___CAST(___WORD*, young_still_objs);
      ___SIZE_TS promoted_words_still = 0;

      young_still_objs = 0;
      ___ps->mem.young_still_has_ptrs_ = 0;

      while (base != 0)
        {
          ___WORD link = base[___STILL_LINK];
          if (base[___STILL_MARK] == -1)
            {
              ___WORD head = base[___STILL_BODY-1];
              if (___HD_SUBTYPE(head) == ___sFOREIGN)
                ___release_foreign
                  (___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY, ___tSUBTYPED));
              free_mem_aligned_heap (base);
            }
          else
            {
              ___WORD promoted_mark = ___STILL_MATURE_CLEAN;
              int psub = ___HD_SUBTYPE(base[___STILL_HEADER]);
              promoted_words_still += base[___STILL_LENGTH];
              if (___subtype_has_scmobj_ptrs(psub))
                {
                  ___ps->mem.still_ptr_count_++;
                  if (psub == ___sWEAK)
                    ___ps->mem.still_weak_count_++;
                  if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.evac_tracked_state_) != 0))
                    ___WORD_STORE_RELEASE(&___VMSTATE_FROM_PSTATE(___ps)->mem.evac_inbound_still_dirty_, 1);
                  if (___VMSTATE_FROM_PSTATE(___ps)->mem.minor_surv_enabled_ != 0 ||
                      ___VMSTATE_FROM_PSTATE(___ps)->mem.nb_msections_survivor_ != 0)
                    {
                      promoted_mark = ___STILL_MATURE_DIRTY;
                      gc_record_retained_still_hint (___ps, base);
                    }
                }
              if (___GC_ATOMIC_LOAD_ACQUIRE(&___VMSTATE_FROM_PSTATE(___ps)->mem.major_phase_)
                  != ___GC_MAJOR_IDLE)
                {
                  promoted_mark |= ___STILL_MAJOR_MARK_BIT; /* black-allocate post-snapshot */
                  ___ps->mem.still_major_bits_clean_ = 0;
                }
              base[___STILL_MARK] = promoted_mark;
              base[___STILL_LINK] = still_objs;
              still_objs = ___CAST(___WORD, base);
            }
          base = ___CAST(___WORD*, link);
        }

      words_mature_still_objs += promoted_words_still;
      words_young_still_objs = 0;
      words_still_objs_deferred = 0;
      return;
    }

  /* Full GC: sweep both mature still_objs and young_still_objs. */
  {
    ___WORD *last = &still_objs;
    ___WORD *base = ___CAST(___WORD*, *last);
    ___SIZE_TS live_words_still = 0;
    ___WORD ptr_cnt = 0;
    ___WORD weak_cnt = 0;

    while (base != 0)
      {
        ___WORD link = base[___STILL_LINK];
        if (base[___STILL_MARK] == -1)
          {
            ___WORD head = base[___STILL_BODY-1];
            if (___HD_SUBTYPE(head) == ___sFOREIGN)
              ___release_foreign
                (___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY, ___tSUBTYPED));
            free_mem_aligned_heap (base);
          }
        else
          {
            int ssub = ___HD_SUBTYPE(base[___STILL_HEADER]);
            if (___subtype_has_scmobj_ptrs(ssub))
              {
                ptr_cnt++;
                if (ssub == ___sWEAK)
                  weak_cnt++;
              }
            if (gc_still_subtype_supports_card_bitmap (ssub))
              gc_still_clear_tail_bitmap (base);
            base[___STILL_MARK] = ___STILL_MATURE_CLEAN;
            live_words_still += base[___STILL_LENGTH];
            *last = ___CAST(___WORD, base);
            last = base + ___STILL_LINK;
          }
        base = ___CAST(___WORD*, link);
      }

    base = ___CAST(___WORD*, young_still_objs);
    young_still_objs = 0;
      ___ps->mem.young_still_has_ptrs_ = 0;

    while (base != 0)
      {
        ___WORD link = base[___STILL_LINK];
        if (base[___STILL_MARK] == -1)
          {
            ___WORD head = base[___STILL_BODY-1];
            if (___HD_SUBTYPE(head) == ___sFOREIGN)
              ___release_foreign
                (___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY, ___tSUBTYPED));
            free_mem_aligned_heap (base);
          }
        else
          {
            int ssub = ___HD_SUBTYPE(base[___STILL_HEADER]);
            if (___subtype_has_scmobj_ptrs(ssub))
              {
                ptr_cnt++;
                if (ssub == ___sWEAK)
                  weak_cnt++;
              }
            if (gc_still_subtype_supports_card_bitmap (ssub))
              gc_still_clear_tail_bitmap (base);
            base[___STILL_MARK] = ___STILL_MATURE_CLEAN;
            live_words_still += base[___STILL_LENGTH];
            *last = ___CAST(___WORD, base);
            last = base + ___STILL_LINK;
          }
        base = ___CAST(___WORD*, link);
      }

    *last = 0;

    words_mature_still_objs = live_words_still;
    words_young_still_objs = 0;
    words_still_objs_deferred = 0;
    ___ps->mem.still_ptr_count_ = ptr_cnt;
    ___ps->mem.still_weak_count_ = weak_cnt;
    ___ps->mem.still_major_bits_clean_ = 1;
  }
}


___HIDDEN void free_still_list
   ___P((___WORD list),
        (list)
___WORD list;)
{
  ___WORD *base = ___CAST(___WORD*, list);

  while (base != 0)
    {
      ___WORD link = base[___STILL_LINK];
      ___WORD head = base[___STILL_BODY-1];
      if (___HD_SUBTYPE(head) == ___sFOREIGN)
        ___release_foreign
          (___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY, ___tSUBTYPED));
      free_mem_aligned_heap (base);
      base = ___CAST(___WORD*,link);
    }
}


___HIDDEN void free_still_objs
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___WORD mature = still_objs;
  ___WORD young = young_still_objs;

  still_objs = 0;
  young_still_objs = 0;
  words_mature_still_objs = 0;
  words_young_still_objs = 0;
  words_still_objs_deferred = 0;
  ___ps->mem.young_still_has_ptrs_ = 0;
  ___ps->mem.still_ptr_count_ = 0;
  ___ps->mem.still_weak_count_ = 0;

  free_still_list (young);
  free_still_list (mature);
}

/*---------------------------------------------------------------------------*/

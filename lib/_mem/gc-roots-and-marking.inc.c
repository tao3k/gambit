/*---------------------------------------------------------------------------*/

#ifdef ENABLE_CONSISTENCY_CHECKS

#define mark_array(start,n) mark_array_debug (start,n,__LINE__)

___HIDDEN void mark_array_debug
   ___P((___PSD
         ___WORD *start,
         ___WORD n,
         int line),
        (___PSV
         start,
         n,
         line)
___PSDKR
___WORD *start;
___WORD n;
int line;)

#else

___HIDDEN void mark_array
   ___P((___PSD
         ___WORD *start,
         ___WORD n),
        (___PSV
         start,
         n)
___PSDKR
___WORD *start;
___WORD n;)

#endif
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___WORD *alloc = alloc_heap_ptr;
  ___WORD *limit = alloc_heap_limit;
  ___BOOL check_mature_evac =
    (gc_is_minor == ___GC_MODE_FULL || gc_is_minor == ___GC_MODE_MINOR_EVAC);
  ___BOOL surv_on = (___vms->mem.minor_surv_enabled_ != 0);
  ___BOOL has_surv = (surv_on || ___vms->mem.nb_msections_survivor_ != 0);
  ___WORD *salloc = surv_on ? surv_heap_ptr : 0;
  ___WORD *slimit = surv_on ? surv_heap_limit : 0;
  ___UWORD last_card_key = ~___CAST(___UWORD, 0);
  ___msection *tail_mat_sec = 0;
  ___msection *tail_surv_sec = 0;
#ifndef ___SINGLE_THREADED_VMS
  ___BOOL is_single = (___vms->mem.gc_is_single_worker_ != 0);
#else
  ___BOOL is_single = 1;
#endif

#ifdef ENABLE_CONSISTENCY_CHECKS
  mark_array_call_line = line;
#endif

  /* Steady-state pure-Minor fast path: zero Survivor/Evac branches or state. */
  if (___EXPECT_TRUE(gc_is_minor == ___GC_MODE_MINOR && !has_surv))
    {
      while (n-- > 0)
        {
          ___WORD *cell = start++;
        pm_again:
          {
            ___WORD obj = *cell;
            if (___MEM_ALLOCATED(obj))
              {
                ___WORD *body = ___BODY0(obj);
#ifdef ___SINGLE_THREADED_VMS
                ___WORD head = body[-1];
#else
                ___WORD head = is_single
                  ? body[-1]
                  : ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &body[-1]));
#endif
                int head_typ = ___HD_TYP(head);
#ifdef ENABLE_CONSISTENCY_CHECKS
                if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1)
                  validate_old_obj (___PSP obj);
#endif
                if (head_typ == ___MOVABLE0)
                  {
                    int subtype = ___HD_SUBTYPE(head);
                    ___SIZE_TS words = ___HD_WORDS(head);
                    ___WORD promoted_head = (head & ~___TMASK) | ___MOVABLE1;
                    ___WORD *hdr_ptr;
#if ___WS == 4
                    ___BOOL pad = 0;
                    while (alloc == 0 ||
                           ___CAST(___SIZE_TS, limit - alloc) < words + (subtype >= ___sS64VECTOR ? 2 : 1))
#else
                    while (alloc == 0 || ___CAST(___SIZE_TS, limit - alloc) < words + 1)
#endif
                      {
                        alloc_heap_ptr = alloc;
                        end_heap_chunk (___ps);
                        next_promo_heap_msection (___ps, words + 2);
                        prepare_heap_msection (___ps);
                        alloc = alloc_heap_ptr;
                        limit = alloc_heap_limit;
                        last_card_key = ~___CAST(___UWORD, 0);
                      }
#if ___WS != 8
                    if (subtype >= ___sS64VECTOR)
                      {
                        if ((___CAST(___WORD,alloc) & (8-1)) == 0)
                          {
                            record_mature_obj_start (heap_msection, alloc);
                            *alloc++ = ___MAKE_HD(0, ___sVECTOR, ___MOVABLE1);
                          }
                        else
                          pad = 1;
                      }
#endif
                    hdr_ptr = alloc;
                    *alloc++ = promoted_head;
#ifdef ___SINGLE_THREADED_VMS
                    body[-1] = ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW);
#else
                    if (is_single)
                      body[-1] = ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW);
                    else
                      {
                        ___WORD head_now =
                          ___COMPARE_AND_SWAP_WORD(&body[-1],
                                                   head,
                                                   ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW));
                        if (head_now != head)
                          {
                            alloc--;
                            *cell = ___TAG(___UNTAG_AS(head_now, ___FORW), ___TYP(obj));
                            continue;
                          }
                      }
#endif
                    {
                      ___UWORD ckey =
                        ___CAST(___UWORD, hdr_ptr) >> (___GC_CARD_SHIFT_WORDS + ___LWS);
                      if (___EXPECT_FALSE(ckey != last_card_key))
                        {
                          last_card_key = ckey;
                          record_mature_obj_start (heap_msection, hdr_ptr);
                        }
                    }
                    if (___EXPECT_FALSE(subtype == ___sWEAK))
                      gc_mark_section_has_weak_vmstate (___vms, heap_msection);

                    *cell = ___TAG(alloc - ___REFERENCE_TO_BODY, ___TYP(obj));

                    cell = (words > 0 && subtype <= ___sBOXVALUES) ? alloc : 0;

                    if (___EXPECT_TRUE(words == 2))
                      {
                        alloc[0] = body[0];
                        alloc[1] = body[1];
                        alloc += 2;
                      }
                    else
                      {
                        while (words > 0)
                          {
                            *alloc++ = *body++;
                            words--;
                          }
                      }
#if ___WS == 4
                    if (pad)
                      {
                        record_mature_obj_start (heap_msection, alloc);
                        *alloc++ = ___MAKE_HD(0, ___sVECTOR, ___MOVABLE1);
                      }
#endif
                    if (___EXPECT_FALSE(alloc >= alloc_heap_chunk_limit))
                      {
                        alloc_heap_ptr = alloc;
                        end_heap_chunk (___ps);
                        start_heap_chunk (___ps);
                        alloc = alloc_heap_ptr;
                      }
                    if (cell != 0) goto pm_again;
                  }
                else if (___TESTTYPE(head_typ, ___FORW))
                  {
                    *cell = ___TAG(___UNTAG_AS(head, ___FORW), ___TYP(obj));
                  }
                else if (head_typ == ___STILL)
                  {
                    int subtype = ___HD_SUBTYPE(head);
                    if (!___subtype_has_scmobj_ptrs(subtype))
                      {
#ifdef ___SINGLE_THREADED_VMS
                        if (body[___STILL_MARK - ___STILL_BODY] == -1)
                          body[___STILL_MARK - ___STILL_BODY] = 0;
#else
                        if (___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &body[___STILL_MARK - ___STILL_BODY])) == -1)
                          {
                            if (is_single)
                              body[___STILL_MARK - ___STILL_BODY] = 0;
                            else
                              (void)___COMPARE_AND_SWAP_WORD(&body[___STILL_MARK - ___STILL_BODY],
                                                             -1, 0);
                          }
#endif
                      }
                    else
                      {
#ifdef ___SINGLE_THREADED_VMS
                        if (body[___STILL_MARK - ___STILL_BODY] == -1)
                          {
                            body[___STILL_MARK - ___STILL_BODY] = ___CAST(___WORD, still_objs_to_scan);
                            still_objs_to_scan = ___CAST(___WORD, body - ___STILL_BODY);
                          }
#else
                        if (is_single)
                          {
                            if (body[___STILL_MARK - ___STILL_BODY] == -1)
                              {
                                body[___STILL_MARK - ___STILL_BODY] = ___CAST(___WORD, still_objs_to_scan);
                                still_objs_to_scan = ___CAST(___WORD, body - ___STILL_BODY);
                              }
                          }
                        else if (___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &body[___STILL_MARK - ___STILL_BODY])) == -1 &&
                                 ___COMPARE_AND_SWAP_WORD(&body[___STILL_MARK - ___STILL_BODY],
                                                          -1,
                                                          ___CAST(___WORD, still_objs_to_scan)) == -1)
                          {
                            still_objs_to_scan = ___CAST(___WORD, body - ___STILL_BODY);
                          }
#endif
                      }
                  }
#ifdef ENABLE_CONSISTENCY_CHECKS
                else if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1 &&
                         head_typ != ___MOVABLE1 && head_typ != ___PERM)
                  bug (___PSP obj, 0, "was not ___PERM, ___STILL, ___MOVABLE0, ___MOVABLE1 or ___FORW");
#endif
              }
          }
        }
      alloc_heap_ptr = alloc;
      return;
    }

  /* Dedicated full-span-safe FULL_COMPACT Cheney fast path: zero Survivor/Evac
   * branches and direct O(1) self-aligned msection role check on ___MOVABLE1. */
  if (gc_is_minor == ___GC_MODE_FULL && ___vms->mem.custom_msection_alloc_ == 0)
    {
      while (n-- > 0)
        {
          ___WORD *cell = start++;
        fc_again:
          {
            ___WORD obj = *cell;
            if (___MEM_ALLOCATED(obj))
              {
                ___WORD *body = ___BODY0(obj);
#ifdef ___SINGLE_THREADED_VMS
                ___WORD head = body[-1];
#else
                ___WORD head = is_single
                  ? body[-1]
                  : ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &body[-1]));
#endif
                int head_typ = ___HD_TYP(head);
                ___BOOL do_copy = (head_typ == ___MOVABLE0);
#ifdef ENABLE_CONSISTENCY_CHECKS
                if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1)
                  validate_old_obj (___PSP obj);
#endif
                if (!do_copy && head_typ == ___MOVABLE1)
                  {
                    ___msection *ms = ___CAST(___msection*,
                      ___CAST(___UWORD, body - 1) & ~___GC_MSECTION_ALIGN_MASK);
                    if (___EXPECT_TRUE(___U8_LOAD_ACQUIRE(&ms->gc_role) == 8))
                      do_copy = 1;
                    else if (___U8_LOAD_ACQUIRE(&ms->gc_full_span) == 0)
                      {
                        ___SIZE_TS woff = ___CAST(___SIZE_TS, (body - 1) - ms->base);
                        if (woff < ms->active_offset ||
                            woff >= ms->active_offset + (___MSECTION_SIZE >> 1))
                          do_copy = 1;
                      }
                  }
                if (do_copy)
                  {
                    int subtype = ___HD_SUBTYPE(head);
                    ___SIZE_TS words = ___HD_WORDS(head);
                    ___WORD promoted_head = (head & ~___TMASK) | ___MOVABLE1;
                    ___WORD *hdr_ptr;
#if ___WS == 4
                    ___BOOL pad = 0;
                    while (alloc == 0 ||
                           ___CAST(___SIZE_TS, limit - alloc) < words + (subtype >= ___sS64VECTOR ? 2 : 1))
#else
                    while (alloc == 0 || ___CAST(___SIZE_TS, limit - alloc) < words + 1)
#endif
                      {
                        alloc_heap_ptr = alloc;
                        end_heap_chunk (___ps);
                        next_promo_heap_msection (___ps, words + 2);
                        prepare_heap_msection (___ps);
                        alloc = alloc_heap_ptr;
                        limit = alloc_heap_limit;
                        last_card_key = ~___CAST(___UWORD, 0);
                      }
#if ___WS != 8
                    if (subtype >= ___sS64VECTOR)
                      {
                        if ((___CAST(___WORD,alloc) & (8-1)) == 0)
                          {
                            record_mature_obj_start (heap_msection, alloc);
                            *alloc++ = ___MAKE_HD(0, ___sVECTOR, ___MOVABLE1);
                          }
                        else
                          pad = 1;
                      }
#endif
                    hdr_ptr = alloc;
                    *alloc++ = promoted_head;
#ifdef ___SINGLE_THREADED_VMS
                    body[-1] = ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW);
#else
                    if (is_single)
                      body[-1] = ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW);
                    else
                      {
                        ___WORD head_now =
                          ___COMPARE_AND_SWAP_WORD(&body[-1],
                                                   head,
                                                   ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW));
                        if (head_now != head)
                          {
                            alloc--;
                            *cell = ___TAG(___UNTAG_AS(head_now, ___FORW), ___TYP(obj));
                            continue;
                          }
                      }
#endif
                    {
                      ___UWORD ckey =
                        ___CAST(___UWORD, hdr_ptr) >> (___GC_CARD_SHIFT_WORDS + ___LWS);
                      if (___EXPECT_FALSE(ckey != last_card_key))
                        {
                          last_card_key = ckey;
                          record_mature_obj_start (heap_msection, hdr_ptr);
                        }
                    }
                    if (___EXPECT_FALSE(subtype == ___sWEAK))
                      gc_mark_section_has_weak_vmstate (___vms, heap_msection);

                    *cell = ___TAG(alloc - ___REFERENCE_TO_BODY, ___TYP(obj));
                    cell = (words > 0 && subtype <= ___sBOXVALUES) ? alloc : 0;

                    if (___EXPECT_TRUE(words == 2))
                      {
                        alloc[0] = body[0];
                        alloc[1] = body[1];
                        alloc += 2;
                      }
                    else
                      {
                        while (words > 0)
                          {
                            *alloc++ = *body++;
                            words--;
                          }
                      }
#if ___WS == 4
                    if (pad)
                      {
                        record_mature_obj_start (heap_msection, alloc);
                        *alloc++ = ___MAKE_HD(0, ___sVECTOR, ___MOVABLE1);
                      }
#endif
                    if (___EXPECT_FALSE(alloc >= alloc_heap_chunk_limit))
                      {
                        alloc_heap_ptr = alloc;
                        end_heap_chunk (___ps);
                        start_heap_chunk (___ps);
                        alloc = alloc_heap_ptr;
                      }
                    if (cell != 0) goto fc_again;
                  }
                else if (___TESTTYPE(head_typ, ___FORW))
                  {
                    *cell = ___TAG(___UNTAG_AS(head, ___FORW), ___TYP(obj));
                  }
                else if (head_typ == ___STILL)
                  {
                    int subtype = ___HD_SUBTYPE(head);
                    if (!___subtype_has_scmobj_ptrs(subtype))
                      {
#ifdef ___SINGLE_THREADED_VMS
                        if (body[___STILL_MARK - ___STILL_BODY] == -1)
                          body[___STILL_MARK - ___STILL_BODY] = 0;
#else
                        if (___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &body[___STILL_MARK - ___STILL_BODY])) == -1)
                          {
                            if (is_single)
                              body[___STILL_MARK - ___STILL_BODY] = 0;
                            else
                              (void)___COMPARE_AND_SWAP_WORD(&body[___STILL_MARK - ___STILL_BODY],
                                                             -1, 0);
                          }
#endif
                      }
                    else
                      {
#ifdef ___SINGLE_THREADED_VMS
                        if (body[___STILL_MARK - ___STILL_BODY] == -1)
                          {
                            body[___STILL_MARK - ___STILL_BODY] = ___CAST(___WORD, still_objs_to_scan);
                            still_objs_to_scan = ___CAST(___WORD, body - ___STILL_BODY);
                          }
#else
                        if (is_single)
                          {
                            if (body[___STILL_MARK - ___STILL_BODY] == -1)
                              {
                                body[___STILL_MARK - ___STILL_BODY] = ___CAST(___WORD, still_objs_to_scan);
                                still_objs_to_scan = ___CAST(___WORD, body - ___STILL_BODY);
                              }
                          }
                        else if (___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &body[___STILL_MARK - ___STILL_BODY])) == -1 &&
                                 ___COMPARE_AND_SWAP_WORD(&body[___STILL_MARK - ___STILL_BODY],
                                                          -1,
                                                          ___CAST(___WORD, still_objs_to_scan)) == -1)
                          {
                            still_objs_to_scan = ___CAST(___WORD, body - ___STILL_BODY);
                          }
#endif
                      }
                  }
              }
          }
        }
      alloc_heap_ptr = alloc;
      return;
    }

  while (n-- > 0)
    {
      ___WORD *cell = start++;
      tail_mat_sec = 0;
      tail_surv_sec = 0;

    again: /* looping back here is possible when tail marking */
      {
        ___WORD obj = *cell;

        if (___MEM_ALLOCATED(obj))
          {
            ___WORD *body;
            ___WORD head;
            int head_typ;
            int subtype;
            int m0_loc = 0;

#ifdef ENABLE_CONSISTENCY_CHECKS
            if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1)
              validate_old_obj (___PSP obj);
#endif

            body = ___BODY0(obj);
#ifdef ___SINGLE_THREADED_VMS
            head = body[-1];
#else
            head = is_single
              ? body[-1]
              : ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &body[-1]));
#endif
            subtype = ___HD_SUBTYPE(head);
            head_typ = ___HD_TYP(head);

            if (___EXPECT_FALSE(has_surv) &&
                head_typ == ___MOVABLE0 &&
                ___vms->mem.custom_msection_alloc_ == 0)
              m0_loc = gc_movable0_loc_cached (___ps, ___vms, body - 1);

            if (___EXPECT_FALSE(m0_loc == 2))
              {
                /* Already live in Survivor (either new to-space or in-place Beltway cohort). */
                ___ps->mem.gc_saw_surv_ = 1;
                if (___vms->mem.custom_msection_alloc_ == 0)
                  {
                    ___msection *s2 = ___CAST(___msection*,
                      ___CAST(___UWORD, body - 1) & ~___GC_MSECTION_ALIGN_MASK);
                    if (s2->gc_gen == 2)
                      {
                        ___ps->mem.gc_saw_old_surv_ = 1;
                        if (tail_surv_sec != 0 && tail_surv_sec != s2)
                          gc_dirty_mature_range (___vms, tail_surv_sec, cell, cell + 1);
                      }
                  }
                if (tail_mat_sec != 0)
                  gc_dirty_mature_range (___vms, tail_mat_sec, cell, cell + 1);
              }
            else if (surv_on &&
                     head_typ == ___MOVABLE0 &&
                     m0_loc == 0 &&
                     subtype != ___sWEAK &&
                     gc_try_copy_eden_to_survivor (___ps, cell, obj, body, head,
                                                   subtype, is_single,
                                                   &salloc, &slimit,
                                                   &tail_mat_sec, &cell))
              {
                if (cell != 0)
                  {
                    tail_surv_sec = (___vms->mem.custom_msection_alloc_ == 0)
                      ? ___CAST(___msection*, ___CAST(___UWORD, cell) & ~___GC_MSECTION_ALIGN_MASK)
                      : surv_msection;
                    goto again;
                  }
                tail_surv_sec = 0;
              }
            else if (head_typ == ___MOVABLE0 ||
                (check_mature_evac &&
                 head_typ == ___MOVABLE1 &&
                 ((gc_is_minor == ___GC_MODE_FULL &&
                   gc_addr_is_full_fromspace_cached (___ps, ___vms, body - 1)) ||
                  (gc_is_minor == ___GC_MODE_MINOR_EVAC &&
                   gc_addr_in_evac_section (___vms, body - 1)))))
              {
                ___SIZE_TS words = ___HD_WORDS(head);
                ___WORD promoted_head = (head & ~___TMASK) | ___MOVABLE1;
                ___WORD *hdr_ptr;

                /*TODO: add allocation of handle if using handles*/
#if ___WS == 4
                ___BOOL pad = 0;
                while (alloc == 0 ||
                       ___CAST(___SIZE_TS, limit - alloc) < words + (subtype >= ___sS64VECTOR ? 2 : 1))
#else
                while (alloc == 0 || ___CAST(___SIZE_TS, limit - alloc) < words + 1)
#endif
                  {
                    alloc_heap_ptr = alloc;
                    end_heap_chunk (___ps);
                    next_promo_heap_msection (___ps, words + 2);
                    prepare_heap_msection (___ps);
                    alloc = alloc_heap_ptr;
                    limit = alloc_heap_limit;
                    last_card_key = ~___CAST(___UWORD, 0);
                  }
#if ___WS != 8
                /*
                 * ___sS64VECTOR, ___sU64VECTOR, ___sF64VECTOR,
                 * ___sFLONUM and ___sBIGNUM need to be aligned on a
                 * multiple of 8.
                 */
                if (subtype >= ___sS64VECTOR)
                  {
                    if ((___CAST(___WORD,alloc) & (8-1)) == 0)
                      {
                        record_mature_obj_start (heap_msection, alloc);
                        *alloc++ = ___MAKE_HD(0, ___sVECTOR, ___MOVABLE1);
                      }
                    else
                      pad = 1;
                  }
#endif
                hdr_ptr = alloc;
                *alloc++ = promoted_head;

#ifdef ___SINGLE_THREADED_VMS

                body[-1] = ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW);

#else

                if (is_single)
                  {
                    body[-1] = ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW);
                  }
                else
                  {
                    ___WORD head_now =
                      ___COMPARE_AND_SWAP_WORD(&body[-1],
                                               head,
                                               ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW));

                    if (head_now != head)
                      {
                        /*
                         * Other processor forwarded the object first so
                         * the allocation must be undone and head_now is
                         * the correct forwarding pointer.
                         */

                        alloc--;
                        *cell = ___TAG(___UNTAG_AS(head_now, ___FORW), ___TYP(obj));
                        if (has_surv &&
                            ___HD_TYP(___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ___BODY0(*cell) - 1))) == ___MOVABLE0)
                          {
                            ___ps->mem.gc_saw_surv_ = 1;
                            if (___vms->mem.custom_msection_alloc_ == 0)
                              {
                                ___msection *s2 = ___CAST(___msection*,
                                  ___CAST(___UWORD, ___BODY0(*cell) - 1) & ~___GC_MSECTION_ALIGN_MASK);
                                if (s2->gc_gen == 2)
                                  {
                                    ___ps->mem.gc_saw_old_surv_ = 1;
                                    if (tail_surv_sec != 0 && tail_surv_sec != s2)
                                      gc_dirty_mature_range (___vms, tail_surv_sec, cell, cell + 1);
                                  }
                              }
                            if (tail_mat_sec != 0)
                              gc_dirty_mature_range (___vms, tail_mat_sec, cell, cell + 1);
                          }
                        continue;
                      }
                  }

#endif

                {
                  ___UWORD ckey =
                    ___CAST(___UWORD, hdr_ptr) >> (___GC_CARD_SHIFT_WORDS + ___LWS);
                  if (___EXPECT_FALSE(ckey != last_card_key))
                    {
                      last_card_key = ckey;
                      record_mature_obj_start (heap_msection, hdr_ptr);
                    }
                }
                if (___EXPECT_FALSE(subtype == ___sWEAK))
                  gc_mark_section_has_weak_vmstate (___VMSTATE_FROM_PSTATE(___ps), heap_msection);

                *cell = ___TAG(alloc - ___REFERENCE_TO_BODY, ___TYP(obj));

                if (words > 0 && subtype <= ___sBOXVALUES)
                  {
                    cell = alloc;
                    tail_mat_sec = has_surv ? heap_msection : 0;
                    tail_surv_sec = 0;
                  }
                else
                  {
                    cell = 0;
                    tail_mat_sec = 0;
                    tail_surv_sec = 0;
                  }

                if (___EXPECT_TRUE(words == 2))
                  {
                    alloc[0] = body[0];
                    alloc[1] = body[1];
                    alloc += 2;
                  }
                else
                  {
                    while (words > 0)
                      {
                        *alloc++ = *body++;
                        words--;
                      }
                  }
#if ___WS == 4
                if (pad)
                  {
                    record_mature_obj_start (heap_msection, alloc);
                    *alloc++ = ___MAKE_HD(0, ___sVECTOR, ___MOVABLE1);
                  }
#endif
                if (alloc >= alloc_heap_chunk_limit)
                  {
                    alloc_heap_ptr = alloc;
                    end_heap_chunk (___ps);
                    start_heap_chunk (___ps);
                    alloc = alloc_heap_ptr;
                  }

                if (cell != 0) goto again;
              }
            else if (head_typ == ___MOVABLE1)
              {
                /* Mature object during Minor GC: stays live in place. */
              }
            else if (head_typ == ___STILL)
              {
                if (!___subtype_has_scmobj_ptrs(subtype))
                  {
                    /*
                     * Leaf still object (f64/u8/string/bignum/flonum/foreign):
                     * mark live in-place without linking into still_objs_to_scan.
                     */
#ifdef ___SINGLE_THREADED_VMS
                    if (body[___STILL_MARK - ___STILL_BODY] == -1)
                      body[___STILL_MARK - ___STILL_BODY] = 0;
#else
                    if (___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &body[___STILL_MARK - ___STILL_BODY])) == -1)
                      {
                        if (is_single)
                          body[___STILL_MARK - ___STILL_BODY] = 0;
                        else
                          (void)___COMPARE_AND_SWAP_WORD(&body[___STILL_MARK - ___STILL_BODY],
                                                         -1,
                                                         0);
                      }
#endif
                  }
                else
                  {
#ifdef ___SINGLE_THREADED_VMS

                    if (body[___STILL_MARK - ___STILL_BODY] == -1)
                      {
                        body[___STILL_MARK - ___STILL_BODY]
                          = ___CAST(___WORD,still_objs_to_scan);
                        still_objs_to_scan
                          = ___CAST(___WORD,body - ___STILL_BODY);
                      }

#else

                    if (is_single)
                      {
                        if (body[___STILL_MARK - ___STILL_BODY] == -1)
                          {
                            body[___STILL_MARK - ___STILL_BODY]
                              = ___CAST(___WORD,still_objs_to_scan);
                            still_objs_to_scan
                              = ___CAST(___WORD,body - ___STILL_BODY);
                          }
                      }
                    else if (___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &body[___STILL_MARK - ___STILL_BODY])) == -1 &&
                             ___COMPARE_AND_SWAP_WORD(&body[___STILL_MARK - ___STILL_BODY],
                                                      -1,
                                                      ___CAST(___WORD,still_objs_to_scan))
                             == -1)
                      {
                        still_objs_to_scan
                          = ___CAST(___WORD,body - ___STILL_BODY);
                      }
#endif
                  }
              }
            else if (___TESTTYPE(head_typ, ___FORW))
              {
                ___SCMOBJ fw = ___TAG(___UNTAG_AS(head, ___FORW), ___TYP(obj));
                *cell = fw;
                if (has_surv &&
                    ___HD_TYP(___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ___BODY0(fw) - 1))) == ___MOVABLE0)
                  {
                    ___ps->mem.gc_saw_surv_ = 1;
                    if (___vms->mem.custom_msection_alloc_ == 0)
                      {
                        ___msection *s2 = ___CAST(___msection*,
                          ___CAST(___UWORD, ___BODY0(fw) - 1) & ~___GC_MSECTION_ALIGN_MASK);
                        if (s2->gc_gen == 2)
                          {
                            ___ps->mem.gc_saw_old_surv_ = 1;
                            if (tail_surv_sec != 0 && tail_surv_sec != s2)
                              gc_dirty_mature_range (___vms, tail_surv_sec, cell, cell + 1);
                          }
                      }
                    if (tail_mat_sec != 0)
                      gc_dirty_mature_range (___vms, tail_mat_sec, cell, cell + 1);
                  }
              }
#ifdef ENABLE_CONSISTENCY_CHECKS
            else if (___DEBUG_SETTINGS_LEVEL(___GSTATE->setup_params.debug_settings) >= 1 &&
                     head_typ != ___PERM)
              bug (___PSP obj, 0, "was not ___PERM, ___STILL, ___MOVABLE0, ___MOVABLE1 or ___FORW");
#endif
          }
      }
    }

  alloc_heap_ptr = alloc;
  if (surv_on)
    surv_heap_ptr = salloc;
}


#ifndef ___SINGLE_THREADED_VMS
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
#else
___HIDDEN void mark_global_variables
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int id = ___PROCESSOR_ID(___ps, ___vms);
  int active_n = ___sync_active_count(___vms);
  int active_rank = ___sync_active_rank(___vms, id);

  if (active_n <= 0 || active_rank < 0)
    return;

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_GLOBAL_VAR;
#endif

#ifdef ___SINGLE_VM
  {
    int np = ___vms->processor_count;
    ___BOOL track_surv =
      (gc_is_minor != ___GC_MODE_FULL) &&
      (___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0);
    ___BOOL use_hints =
      (gc_is_minor == ___GC_MODE_MINOR && ___vms->mem.custom_msection_alloc_ == 0);
    int p;

    if (use_hints)
      {
        for (p = 0; p < np; p++)
          if (___PSTATE_FROM_PROCESSOR_ID(p, ___vms)->mem.gc_glo_hints_.overflow != 0u)
            {
              use_hints = 0;
              break;
            }
      }

    if (use_hints)
      {
        ___WORD *seen_slots[16] = {0};
        for (p = 0; p < np; p++)
          {
            ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
            unsigned int cnt = pps->mem.gc_glo_hints_.count;
            unsigned int k;
            for (k = 0u; k < cnt; k++)
              {
                ___WORD *slot = pps->mem.gc_glo_hints_.entries[k];
                ___UWORD h =
                  (___CAST(___UWORD, slot) >> ___LWS) ^
                  (___CAST(___UWORD, slot) >> (___LWS + 7));
                unsigned int sidx;
                if ((h % ___CAST(___UWORD, active_n)) != ___CAST(___UWORD, active_rank))
                  continue;
                sidx = ___CAST(unsigned int, (h >> 2) & 15u);
                if (seen_slots[sidx] == slot)
                  continue;
                seen_slots[sidx] = slot;
                mark_array (___PSP slot, 1);
                if (track_surv)
                  {
                    ___SCMOBJ pv = *slot;
                    if (___MEM_ALLOCATED(pv) &&
                        ___HD_TYP(___BODY0(pv)[-1]) == ___MOVABLE0)
                      gc_record_retained_glo_slot (___ps, slot);
                  }
              }
          }
        return;
      }

    {
      int lo = (active_rank * ___GLO_SUBLIST_COUNT) / active_n;
      int hi = ((active_rank + 1) * ___GLO_SUBLIST_COUNT) / active_n;

      while (lo < hi)
        {
          ___glo_sublist_struct *sl = &___GSTATE->mem.glo_list.sublist[lo];
          ___glo_struct *glo = sl->head;

          while (glo != 0)
            {
              ___WORD *slot = &___GLOCELL(glo->val);
#ifdef ___DEBUG_GARBAGE_COLLECT_globals
              print_global_var_name (glo);
              ___printf ("\n");
#endif
              mark_array (___PSP slot, 1);
              if (track_surv)
                {
                  ___SCMOBJ pv = *slot;
                  if (___MEM_ALLOCATED(pv) &&
                      ___HD_TYP(___BODY0(pv)[-1]) == ___MOVABLE0)
                    gc_record_retained_glo_slot (___ps, slot);
                }
              glo = glo->next;
            }

          lo++;
        }
    }
  }
#else
  {
    int n = ___vms->mem.gc_glo_count_;
    int lo = (active_rank * n) / active_n;
    int hi = ((active_rank + 1) * n) / active_n;

    mark_array (___PSP
                ___VMSTATE_FROM_PSTATE(___ps)->glos + lo,
                hi - lo);
  }
#endif
}
#endif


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

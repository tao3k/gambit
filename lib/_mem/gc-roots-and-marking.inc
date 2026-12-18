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
#ifndef ___SINGLE_THREADED_VMS
  ___BOOL is_single = (___vms->processor_count <= 1);
#else
  ___BOOL is_single = 1;
#endif

#ifdef ENABLE_CONSISTENCY_CHECKS
  mark_array_call_line = line;
#endif

  while (n-- > 0)
    {
      ___WORD *cell = start++;
      tail_mat_sec = 0;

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
            head = body[-1];
            subtype = ___HD_SUBTYPE(head);
            head_typ = ___HD_TYP(head);

            if (___EXPECT_FALSE(has_surv) &&
                head_typ == ___MOVABLE0 &&
                ___vms->mem.custom_msection_alloc_ == 0)
              m0_loc = gc_movable0_loc_cached (___ps, ___vms, body - 1);

            if (___EXPECT_FALSE(m0_loc == 2))
              {
                /* Already copied into new Survivor to-space during this GC: live in place. */
                ___ps->mem.gc_saw_surv_ = 1;
                if (tail_mat_sec != 0)
                  gc_dirty_mature_range (tail_mat_sec, cell, cell + 1);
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
                if (cell != 0) goto again;
              }
            else if (head_typ == ___MOVABLE0 ||
                (___EXPECT_FALSE(check_mature_evac) &&
                 head_typ == ___MOVABLE1 &&
                 ((gc_is_minor == ___GC_MODE_FULL &&
                   gc_addr_is_full_fromspace (___vms, body - 1)) ||
                  (gc_is_minor == ___GC_MODE_MINOR_EVAC &&
                   gc_addr_in_evac_section (___vms, body - 1)))))
              {
                ___SIZE_TS words = ___HD_WORDS(head);
                ___WORD promoted_head = (head & ~___TMASK) | ___MOVABLE1;
                ___WORD *hdr_ptr;

                /*TODO: add allocation of handle if using handles*/
#if ___WS == 4
                ___BOOL pad = 0;
                while (alloc + words + (subtype >= ___sS64VECTOR ? 2 : 1) >
                       limit)
#else
                while (alloc + words + 1 > limit)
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
                  heap_msection->gc_flags |= ___GC_SEC_HAS_WEAK;

                *cell = ___TAG(alloc - ___REFERENCE_TO_BODY, ___TYP(obj));

                if (words > 0 && subtype <= ___sBOXVALUES)
                  {
                    cell = alloc;
                    tail_mat_sec = surv_on ? heap_msection : 0;
                  }
                else
                  {
                    cell = 0;
                    tail_mat_sec = 0;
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
                    if (___WORD_LOAD_RELAXED(&body[___STILL_MARK - ___STILL_BODY]) == -1)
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
                    else if (___COMPARE_AND_SWAP_WORD(&body[___STILL_MARK - ___STILL_BODY],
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
                if (surv_on && ___HD_TYP(___BODY0(fw)[-1]) == ___MOVABLE0)
                  {
                    ___ps->mem.gc_saw_surv_ = 1;
                    if (tail_mat_sec != 0)
                      gc_dirty_mature_range (tail_mat_sec, cell, cell + 1);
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


___HIDDEN void mark_captured_continuation
   ___P((___PSD
         ___WORD *orig_ptr),
        (___PSV
         orig_ptr)
___PSDKR
___WORD *orig_ptr;)
{
  ___PSGET
  ___WORD *ptr = orig_ptr;
  int fs, link, i;
  ___WORD *fp;
  ___WORD ra1;
  ___WORD ra2;
  ___WORD cf;

  cf = *ptr;

#ifdef SHOW_FRAMES
  ___printf ("mark_captured_continuation cf=%p\n", ___CAST(void*,cf));
#endif

  if (___FIXNUMP(cf) && cf != ___END_OF_CONT_MARKER)
    {
      /* continuation frame is in the stack */

      ___WORD *alloc = alloc_heap_ptr;
      ___WORD *limit = alloc_heap_limit;
      /*
       * Defer publishing any chunk containing the still-open `*ptr` link slot
       * until the next frame writes the final ___tSUBTYPED pointer into `*ptr`.
       * Otherwise work-stealing SMP processors scan the previous chunk while
       * `*ptr` still holds a placeholder/fixnum and race with `*ptr = forw`.
       */
      ___WORD *pending_chunk_start = 0;
      ___WORD *pending_chunk_end = 0;

      MISC_MEM_LOCK();

      next_frame:

      fp = ___CAST(___WORD*,cf);

      ra1 = ___FP_STK(fp,-___FRAME_STACK_RA);

#ifdef SHOW_FRAMES
        ___printf ("  frame [ra=0x%" ___PRIxWORD "] ", ra1);
#endif

      if (ra1 == ___GSTATE->internal_return)
        {
          ___WORD actual_ra = ___FP_STK(fp,___RETI_RA);
          ___RETI_GET_FS_LINK(actual_ra,fs,link)
          ___COVER_MARK_CAPTURED_CONTINUATION_RETI;
        }
      else
        {
          ___RETN_GET_FS_LINK(ra1,fs,link)
          ___COVER_MARK_CAPTURED_CONTINUATION_RETN;
        }

#ifdef SHOW_FRAMES
        ___printf ("fs=%d link=%d fp=%p ra=", fs, link, fp);
        print_value (ra1);
        ___printf ("\n");
#endif

      ___FP_ADJFP(fp,-___FRAME_SPACE(fs)) /* get base of frame */

      ra2 = ___FP_STK(fp,link+1);

      if (___FIXNUMP(ra2))
        {
          ___COVER_MARK_CAPTURED_CONTINUATION_ALREADY_COPIED;
          /* Already copied: install final ___tSUBTYPED pointer before publishing. */
          *ptr = ___TAG(___UNTAG_AS(ra2, ___tFIXNUM), ___tSUBTYPED);
          if (pending_chunk_start != 0)
            {
              publish_heap_chunk (___ps, pending_chunk_start, pending_chunk_end);
              pending_chunk_start = 0;
            }
        }
      else
        {
          ___WORD forw;
          ___WORD forw_sub;
          ___SIZE_TS words;
          ___BOOL more_stack_frames;

          ___COVER_MARK_CAPTURED_CONTINUATION_COPY;

          words = fs + ___FRAME_EXTRA_SLOTS;

          while (alloc + words + ___SUBTYPED_BODY > limit)
            {
              if (pending_chunk_start == 0)
                {
                  pending_chunk_start = alloc_heap_chunk_start;
                  *alloc++ = NULL_CHUNK_LINK;
                  pending_chunk_end = alloc;
                  alloc_heap_ptr = alloc;
                }
              else
                {
                  alloc_heap_ptr = alloc;
                  end_heap_chunk (___ps);
                }
              next_promo_heap_msection (___ps, words + ___SUBTYPED_BODY);
              prepare_heap_msection (___ps);
              alloc = alloc_heap_ptr;
              limit = alloc_heap_limit;
            }

          /*TODO: add allocation of handle if using handles*/

          record_mature_obj_start (heap_msection, alloc);
          *alloc++ = ___MAKE_HD((words << ___LWS), ___sFRAME, ___MOVABLE1);
#if ___SUBTYPED_BODY != 1
          #error "___SUBTYPED_BODY != 1"
#endif
          forw = ___TAG(alloc - ___REFERENCE_TO_BODY, ___tFIXNUM);
          forw_sub = ___TAG(alloc - ___REFERENCE_TO_BODY, ___tSUBTYPED);
          *alloc++ = ra1;
#if ___FRAME_EXTRA_SLOTS != 1
          #error "___FRAME_EXTRA_SLOTS != 1"
#endif

          for (i=fs; i>0; i--)
            *alloc++ = ___FP_STK(fp,i);

          if (ra2 == ___GSTATE->handler_break)
            {
              /* first frame of that section */

              ___COVER_MARK_CAPTURED_CONTINUATION_FIRST_FRAME;

              cf = ___FP_STK(fp,-___BREAK_FRAME_NEXT);
            }
          else
            {
              /* not the first frame of that section */

              ___COVER_MARK_CAPTURED_CONTINUATION_NOT_FIRST_FRAME;

              ___FP_SET_STK(fp,-___FRAME_STACK_RA,ra2)
              cf = ___CAST(___WORD,fp);
            }

          more_stack_frames = (___FIXNUMP(cf) && cf != ___END_OF_CONT_MARKER);

          ___FP_SET_STK(alloc,link+1,more_stack_frames ? ___FAL : cf)
          ___FP_SET_STK(fp,link+1,forw) /* leave a forwarding pointer on old stack */

          /* Finalize previous frame's link with tagged ___tSUBTYPED pointer. */
          *ptr = forw_sub;

          if (pending_chunk_start != 0)
            {
              publish_heap_chunk (___ps, pending_chunk_start, pending_chunk_end);
              pending_chunk_start = 0;
            }

          ptr = &___FP_STK(alloc,link+1);

          if (alloc >= alloc_heap_chunk_limit)
            {
              if (more_stack_frames)
                {
                  pending_chunk_start = alloc_heap_chunk_start;
                  *alloc++ = NULL_CHUNK_LINK;
                  pending_chunk_end = alloc;
                  alloc_heap_ptr = alloc;
                  start_heap_chunk (___ps);
                  alloc = alloc_heap_ptr;
                }
              else
                {
                  alloc_heap_ptr = alloc;
                  end_heap_chunk (___ps);
                  start_heap_chunk (___ps);
                  alloc = alloc_heap_ptr;
                }
            }

          if (more_stack_frames)
            goto next_frame;
        }

      if (pending_chunk_start != 0)
        publish_heap_chunk (___ps, pending_chunk_start, pending_chunk_end);

      alloc_heap_ptr = alloc;

      MISC_MEM_UNLOCK();
    }
  else
    mark_array (___PSP orig_ptr, 1);
}


___HIDDEN void mark_frame
   ___P((___PSD
         ___WORD *fp,
         int fs,
         ___WORD gcmap,
         ___WORD *nextgcmap),
        (___PSV
         fp,
         fs,
         gcmap,
         nextgcmap)
___PSDKR
___WORD *fp;
int fs;
___WORD gcmap;
___WORD *nextgcmap;)
{
  int i = 1;

  for (;;)
    {
      if (gcmap & 1)
        {
          int j = i;
          do
            {
              if (i == fs)
                {
#ifdef SHOW_FRAMES
                  {
                    int k = j;
                    while (k <= i)
                      {
                        ___WORD obj = ___FP_STK(fp,k);
                        ___printf ("  %2d: ", k);
                        print_value (obj);
                        ___printf ("\n");
                        k++;
                      }
                  }
#endif
                  mark_array (___PSP &___FP_STK(fp,i), i-j+1);
                  return;
                }
              if ((i & (___WORD_WIDTH-1)) == 0)
                gcmap = *nextgcmap++;
              else
                gcmap >>= 1;
              i++;
            } while (gcmap & 1);
#ifdef SHOW_FRAMES
          {
            int k = j;
            while (k < i)
              {
                ___WORD obj = ___FP_STK(fp,k);
                ___printf ("  %2d: ", k);
                print_value (obj);
                ___printf ("\n");
                k++;
              }
          }
#endif
          mark_array (___PSP &___FP_STK(fp,i-1), i-j);
        }
      if (i == fs)
        return;
      if ((i & (___WORD_WIDTH-1)) == 0)
        {
          gcmap = *nextgcmap++;
#ifdef SHOW_FRAMES
          ___printf ("gcmap = 0x%" ___PRIxWORD "\n", gcmap);
#endif
        }
      else
        gcmap >>= 1;
      i++;
    }
}


___HIDDEN void mark_continuation
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  int fs, link;
  ___WORD *fp;
  ___WORD ra1;
  ___WORD ra2;
  ___WORD gcmap;
  ___WORD *nextgcmap = 0;
  ___BOOL allow_watermark;

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_CONTINUATION;
#endif

  ___ps->mem.gc_wm_cut_fp_ = 0;
  ___ps->mem.gc_wm_cut_link_ = 0;
  ___ps->mem.gc_wm_cold_cf_ = ___FIX(0);

  fp = ___ps->fp;
  allow_watermark =
    (gc_is_minor == ___GC_MODE_MINOR || gc_is_minor == ___GC_MODE_MINOR_EVAC) &&
    ___VMSTATE_FROM_PSTATE(___ps)->mem.custom_msection_alloc_ == 0 &&
    (___ps->stack_break > fp) &&
    ((___ps->stack_break - fp) >= ___GC_STACK_WATERMARK_MIN_WORDS);

#ifdef SHOW_FRAMES
  ___printf ("mark_continuation fp=%p\n", fp);
#endif

  if (fp != ___ps->stack_break)
    for (;;)
      {
        ra1 = ___FP_STK(fp,-___FRAME_STACK_RA);

#ifdef SHOW_FRAMES
        ___printf ("  frame [ra=0x%" ___PRIxWORD "] ", ra1);
#endif

        if (ra1 == ___GSTATE->internal_return)
          {
            ___WORD actual_ra = ___FP_STK(fp,___RETI_RA);
            ___RETI_GET_FS_LINK_GCMAP(actual_ra,fs,link,gcmap,nextgcmap)
            ___COVER_MARK_CONTINUATION_RETI;
          }
        else
          {
            ___RETN_GET_FS_LINK_GCMAP(ra1,fs,link,gcmap,nextgcmap)
            ___COVER_MARK_CONTINUATION_RETN;
          }

#ifdef SHOW_FRAMES
        ___printf ("fs=%d link=%d fp=%p ra=", fs, link, fp);
        print_value (ra1);
        ___printf ("\n");
#endif

        ___FP_ADJFP(fp,-___FRAME_SPACE(fs)) /* get base of frame */

        ra2 = ___FP_STK(fp,link+1);

#ifdef SHOW_FRAMES
        if (fp == ___ps->stack_break)
          ___printf ("  (first frame above break frame)\n");
#endif

        mark_frame (___PSP fp, fs, gcmap, nextgcmap);

        if (fp == ___ps->stack_break)
          break;

        ___FP_SET_STK(fp,-___FRAME_STACK_RA,ra2)

        /*
         * Two-phase stack watermark promotion (JEP 376 return-barrier):
         * once the top hot window is scanned on a deep active stack, promote
         * the cold tail [fp..stack_break] into mature ___MOVABLE1 ___sFRAME
         * objects without overwriting old stack forwarding slots; move_continuation
         * installs the fresh break frame strictly after all marking completes.
         */
        if (allow_watermark &&
            (fp - ___ps->fp) >= ___GC_STACK_WATERMARK_HOT_WORDS &&
            (___ps->stack_break - fp) >= ___GC_STACK_WATERMARK_COLD_MIN_WORDS)
          {
            ___ps->mem.gc_wm_cut_fp_ = fp;
            ___ps->mem.gc_wm_cut_link_ = link;
            ___ps->mem.gc_wm_cold_cf_ = ___CAST(___WORD, fp);
            mark_captured_continuation (___PSP &___ps->mem.gc_wm_cold_cf_);
            return;
          }
      }

  mark_captured_continuation (___PSP &___FP_STK(fp,-___BREAK_FRAME_NEXT));
}


___HIDDEN void mark_rc
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___rc_header *h = rc_head.next;

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_RC;
#endif

  while (h != &rc_head)
    {
      ___rc_header *next = h->next;
      mark_array (___PSP &h->data, 1);
      h = next;
    }
}


#define UNMARKED_MOVABLE(obj) \
(((unmarked_typ = ___HD_TYP((unmarked_body=___BODY0(obj))[-1])) == ___MOVABLE0 && \
  gc_movable0_is_fromspace (___VMSTATE_FROM_PSTATE(___ps), unmarked_body - 1)) || \
 (unmarked_typ == ___MOVABLE1 && \
  ((gc_is_minor == ___GC_MODE_FULL && \
    gc_addr_is_full_fromspace (___VMSTATE_FROM_PSTATE(___ps), unmarked_body - 1)) || \
   (gc_is_minor == ___GC_MODE_MINOR_EVAC && \
    gc_addr_in_evac_section (___VMSTATE_FROM_PSTATE(___ps), unmarked_body - 1)))))

#define UNMARKED_STILL(obj) \
(unmarked_typ == ___STILL && \
 unmarked_body[___STILL_MARK - ___STILL_BODY] == -1)

#define UNMARKED(obj) \
(UNMARKED_MOVABLE(obj) || UNMARKED_STILL(obj))


/* Idempotent atomic enqueue onto the per-worker reached_gc_hash_tables list. */
static inline void enqueue_reached_gc_hash_table
   ___P((___PSD
         ___WORD *body),
        (___PSV
         body)
___PSDKR
___WORD *body;)
{
  ___PSGET
  ___VOLATILE ___WORD *next_slot =
    ___CAST(___VOLATILE ___WORD*, &body[___GCHASHTABLE_NEXT]);
  ___WORD head = reached_gc_hash_tables;
#ifndef ___SINGLE_THREADED_VMS
  if (___WORD_CAS_ACQUIRE(next_slot, ___FIX(0), head))
    reached_gc_hash_tables = ___CAST(___WORD, body);
#else
  if (*next_slot == ___FIX(0))
    {
      *next_slot = head;
      reached_gc_hash_tables = ___CAST(___WORD, body);
    }
#endif
}


___HIDDEN ___SIZE_TS scan
   ___P((___PSD
         ___WORD *body,
         ___WORD head,
         ___BOOL skip_first_slot),
        (___PSV
         body,
         head,
         skip_first_slot)
___PSDKR
___WORD *body;
___WORD head;
___BOOL skip_first_slot;)
{
  ___PSGET
  ___SIZE_TS words = ___HD_WORDS(head);
  int subtype = ___HD_SUBTYPE(head);

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_OBJECT;
  container_body = body;
#endif

  switch (subtype)
    {
    case ___sFOREIGN:
    case ___sSTRING:
    case ___sS8VECTOR:
    case ___sU8VECTOR:
    case ___sS16VECTOR:
    case ___sU16VECTOR:
    case ___sS32VECTOR:
    case ___sU32VECTOR:
    case ___sS64VECTOR:
    case ___sU64VECTOR:
    case ___sF32VECTOR:
    case ___sF64VECTOR:
    case ___sFLONUM:
    case ___sBIGNUM:
      break;

    case ___sWEAK:
      if (words == ___WILL_SIZE)
        {
          /* Object is a will */

          /*
           * The will contains a weak reference to its testator object
           * and a strong reference to the action procedure.
           * Consequently, the action procedure must be marked and,
           * only if traverse_weak_refs is true, the testator object
           * is also marked.  The link field is never scanned.
           */

          if (traverse_weak_refs)
            mark_array (___PSP body+1, 2); /* scan action and testator */
          else
            {
              mark_array (___PSP body+2, 1); /* scan action only */

              /*
               * Remember that this will's testator object remains to
               * be marked by the process_wills function.
               */

              body[0] = body[0] | ___UNMARKED_TESTATOR_WILL;
            }
        }
      else
        {
          /* Object is a GC hash table */

          int flags = ___INT(body[___GCHASHTABLE_FLAGS]);
          int i;

          if ((flags & ___GCHASHTABLE_FLAG_WEAK_KEYS) == 0 &&
              (flags & ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS))
            {
              for (i=words-2; i>=___GCHASHTABLE_KEY0; i-=2)
                {
                  ___SCMOBJ key = body[i];
                  mark_array (___PSP body+i, 1); /* repair this key in place */
                  if (body[i] != key)
                    body[___GCHASHTABLE_FLAGS] =
                      ___FIXIOR(body[___GCHASHTABLE_FLAGS],
                                ___FIX(___GCHASHTABLE_FLAG_KEY_MOVED));
                }
            }

          if ((flags & ___GCHASHTABLE_FLAG_WEAK_VALS) == 0)
            {
              for (i=words-1; i>=___GCHASHTABLE_VAL0; i-=2)
                mark_array (___PSP body+i, 1); /* mark objects in value fields */
            }

          enqueue_reached_gc_hash_table (___PSP body);
        }
      break;

    case ___sSYMBOL:
    case ___sKEYWORD:
      mark_array (___PSP body, 1); /* only scan name of symbols & keywords */
      break;

    case ___sCONTINUATION:
      mark_captured_continuation (___PSP &body[___CONTINUATION_FRAME]);
      mark_array (___PSP body+1, words-1); /* skip the frame pointer */
      break;

    case ___sFRAME:
      {
        int fs, link;
        ___WORD *fp = body + ___FRAME_EXTRA_SLOTS;
        ___WORD ra = body[0];
        ___WORD gcmap;
        ___WORD *nextgcmap = 0;
        ___WORD frame;

#ifdef SHOW_FRAMES
        ___printf ("___sFRAME object\n");
        ___printf ("  frame [ra=0x%" ___PRIxWORD "] ", ra);
#endif

        if (ra == ___GSTATE->internal_return)
          {
            ___WORD actual_ra = body[___FRAME_RETI_RA];
            ___RETI_GET_FS_LINK_GCMAP(actual_ra,fs,link,gcmap,nextgcmap)
            ___COVER_SCAN_FRAME_RETI;
          }
        else
          {
            ___RETN_GET_FS_LINK_GCMAP(ra,fs,link,gcmap,nextgcmap)
            ___COVER_SCAN_FRAME_RETN;
          }

#ifdef SHOW_FRAMES
        ___printf ("fs=%d link=%d fp=%p ra=", fs, link, fp);
        print_value (ra);
        ___printf ("\n");
#endif

        fp += fs;

        frame = ___FP_STK(fp,link+1);

        if (___FIXNUMP(frame) && frame != ___END_OF_CONT_MARKER)
          ___FP_SET_STK(fp,link+1,___FAL)

        mark_frame (___PSP fp, fs, gcmap, nextgcmap);

        if (___FIXNUMP(frame) && frame != ___END_OF_CONT_MARKER)
          ___FP_SET_STK(fp,link+1,___TAG(___UNTAG_AS(frame, ___tFIXNUM), ___tSUBTYPED))

        mark_array (___PSP &body[0], 1);
      }
      break;

    case ___sPROCEDURE:

      /*
       * The object can only be a closure (nonclosures are permanent objects).
       */

#ifdef ___SUPPORT_LOWLEVEL_EXEC

      /* update the closure's lowlevel code trampoline */

      ___CLO_LOWLEVEL_TRAMPOLINE_SETUP(body,
                                       body[___LABEL_ENTRY_OR_DESCR]);

#endif

      /* only need to scan the free variables */

      mark_array (___PSP body+___CLO_FREEVARS, words-___CLO_FREEVARS);

      break;

    default:

      if (skip_first_slot && subtype <= ___sBOXVALUES)
        mark_array (___PSP body+1, words-1);
      else
        mark_array (___PSP body, words);

      break;
    }

  return words;
}


#define scan_no_fast_path(ptr, head) \
do { \
  ptr += scan (___PSP (ptr)+1, head, 1) + 1; \
} while (0)



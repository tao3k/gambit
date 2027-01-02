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

          while (alloc == 0 ||
                 ___CAST(___SIZE_TS, limit - alloc) < words + ___SUBTYPED_BODY)
            {
              if (alloc != 0 && pending_chunk_start == 0)
                {
                  pending_chunk_start = alloc_heap_chunk_start;
                  *alloc++ = NULL_CHUNK_LINK;
                  ___ps->mem.promo_chunk_words_++;
                  pending_chunk_end = alloc;
                  alloc_heap_ptr = alloc;
                }
              else if (alloc != 0)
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
                  ___ps->mem.promo_chunk_words_++;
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


___HIDDEN void mark_continuation_from
   ___P((___PSD
         ___processor_state src_ps),
        (___PSV
         src_ps)
___PSDKR
___processor_state src_ps;)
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

  src_ps->mem.gc_wm_cut_fp_ = 0;
  src_ps->mem.gc_wm_cut_link_ = 0;
  src_ps->mem.gc_wm_cold_cf_ = ___FIX(0);

  fp = src_ps->fp;
  allow_watermark =
    (gc_is_minor == ___GC_MODE_MINOR || gc_is_minor == ___GC_MODE_MINOR_EVAC) &&
    ___VMSTATE_FROM_PSTATE(___ps)->mem.custom_msection_alloc_ == 0 &&
    (src_ps->stack_break > fp) &&
    ((src_ps->stack_break - fp) >= ___GC_STACK_WATERMARK_MIN_WORDS);

#ifdef SHOW_FRAMES
  ___printf ("mark_continuation fp=%p\n", fp);
#endif

  if (fp != src_ps->stack_break)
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
        if (fp == src_ps->stack_break)
          ___printf ("  (first frame above break frame)\n");
#endif

        mark_frame (___PSP fp, fs, gcmap, nextgcmap);

        if (fp == src_ps->stack_break)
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
            (fp - src_ps->fp) >= ___GC_STACK_WATERMARK_HOT_WORDS &&
            (src_ps->stack_break - fp) >= ___GC_STACK_WATERMARK_COLD_MIN_WORDS)
          {
            src_ps->mem.gc_wm_cut_fp_ = fp;
            src_ps->mem.gc_wm_cut_link_ = link;
            src_ps->mem.gc_wm_cold_cf_ = ___CAST(___WORD, fp);
            mark_captured_continuation (___PSP &src_ps->mem.gc_wm_cold_cf_);
            return;
          }
      }

  mark_captured_continuation (___PSP &___FP_STK(fp,-___BREAK_FRAME_NEXT));
}


___HIDDEN void mark_continuation
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  mark_continuation_from (___PSP ___ps);
}


___HIDDEN void mark_rc_from
   ___P((___PSD
         ___processor_state src_ps),
        (___PSV
         src_ps)
___PSDKR
___processor_state src_ps;)
{
  ___PSGET
  ___rc_header *h = src_ps->mem.rc_head_.next;

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_RC;
#endif

  while (h != &src_ps->mem.rc_head_)
    {
      ___rc_header *next = h->next;
      mark_array (___PSP &h->data, 1);
      h = next;
    }
}


___HIDDEN void mark_rc
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  mark_rc_from (___PSP ___ps);
}


#ifndef ___SINGLE_THREADED_VMS
#define UNMARKED_MOVABLE(obj) \
(((unmarked_typ = ___HD_TYP(___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, (unmarked_body=___BODY0(obj)) - 1)))) == ___MOVABLE0 && \
  gc_movable0_is_fromspace (___VMSTATE_FROM_PSTATE(___ps), unmarked_body - 1)) || \
 (unmarked_typ == ___MOVABLE1 && \
  ((gc_is_minor == ___GC_MODE_FULL && \
    gc_addr_is_full_fromspace (___VMSTATE_FROM_PSTATE(___ps), unmarked_body - 1)) || \
   (gc_is_minor == ___GC_MODE_MINOR_EVAC && \
    gc_addr_in_evac_section (___VMSTATE_FROM_PSTATE(___ps), unmarked_body - 1)))))

#define UNMARKED_STILL(obj) \
(unmarked_typ == ___STILL && \
 ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &unmarked_body[___STILL_MARK - ___STILL_BODY])) == -1)
#else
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
#endif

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
    {
      reached_gc_hash_tables = ___CAST(___WORD, body);
      if (___WORD_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.gc_any_gcht_) == 0)
        ___WORD_STORE_RELEASE(&___VMSTATE_FROM_PSTATE(___ps)->mem.gc_any_gcht_, 1);
    }
#else
  if (*next_slot == ___FIX(0))
    {
      *next_slot = head;
      reached_gc_hash_tables = ___CAST(___WORD, body);
      ___VMSTATE_FROM_PSTATE(___ps)->mem.gc_any_gcht_ = 1;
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
              ___BOOL track_moved = ((flags & ___GCHASHTABLE_FLAG_SCHEME_INDEX) == 0);
              for (i=words-2; i>=___GCHASHTABLE_KEY0; i-=2)
                {
                  ___SCMOBJ key = body[i];
                  mark_array (___PSP body+i, 1); /* repair this key in place */
                  if (track_moved && body[i] != key)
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
      if (___EXPECT_FALSE(___VMSTATE_FROM_PSTATE(___ps)->mem.gc_verify_heap_ >= 2))
        {
          ___SCMOBJ sname = body[0];
          if (___MEM_ALLOCATED(sname))
            {
              ___WORD nh = ___WORD_LOAD_ACQUIRE(
                ___CAST(___VOLATILE ___WORD*, ___BODY0(sname) - 1));
              if (___TYP(sname) != ___tSUBTYPED ||
                  (!___TESTTYPE(nh, ___FORW) && ___HD_SUBTYPE(nh) != ___sSTRING))
                gc_verify_fail ("scan_symkey",
                                "corrupt_symkey_name",
                                ___CAST(___WORD, nh),
                                gc_is_minor);
            }
        }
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
       * Second pass of stack watermark promotion (strictly after all marking):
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

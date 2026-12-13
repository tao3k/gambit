#line 4389 ___MEM_SOURCE_FILE
#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
_Static_assert(___sVECTOR == 0 && ___sBOXVALUES == 5 && ___sJAZZ == 7 &&
               ___sSYMBOL == 8 && ___sFOREIGN == 18 && ___sBIGNUM == 31 &&
               ___sRETURN < ___sFOREIGN,
               "Ordinary and leaf object subtypes must remain contiguous");
#if !defined(___NAN_BOXING) && (!defined(___FLONUM_SELF_TAGGING_TAGS) || ___FLONUM_SELF_TAGGING_TAGS <= 2)
_Static_assert((___tFIXNUM & 1) == 0 && (___tSPECIAL & 1) == 0 &&
               (___tSUBTYPED & 1) == 1 && (___tPAIR & 1) == 1,
               "Heap-tag bit 0 must distinguish heap-allocated words");
#endif
#endif

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
_Static_assert(___GCHASHTABLE_LIST_END != ___FIX(0),
               "reached_gc_hash_tables sentinel must differ from idle ___FIX(0)");
#if !defined(___NAN_BOXING)
_Static_assert((___CAST(___UWORD, ___GCHASHTABLE_LIST_END) & (___WS - 1)) != 0,
               "reached_gc_hash_tables sentinel must not alias any word-aligned body");
#endif
#endif

/* Idempotently link a reached GC hash table onto the worker's private
 * intrusive cleanup list using a non-zero sentinel so a duplicate scan can
 * never form a self-loop or sever previously linked tables. */
static inline void enqueue_reached_gc_hash_table
   (___collector_worker *work,
    ___WORD *body)
{
  ___VOLATILE ___WORD *next_slot =
    ___CAST(___VOLATILE ___WORD*, &body[___GCHASHTABLE_NEXT]);
  ___WORD expected = ___FIX(0);
  ___WORD head = reached_gc_hash_tables;
  if (___EXPECT_TRUE(___WORD_CAS_ACQUIRE(next_slot, expected, head)))
    {
      reached_gc_hash_tables = ___CAST(___WORD, body);
      if (___WORD_LOAD_RELAXED(&___COLLECTION(work->vm).has_reached_gc_hash_tables) == 0)
        ___WORD_STORE_RELEASE(&___COLLECTION(work->vm).has_reached_gc_hash_tables, 1);
    }
#ifdef ENABLE_CONSISTENCY_CHECKS
  else
    {
      static char *msgs[] = { "GC hash table reached more than once in one round", NULL };
      ___fatal_error(msgs);
    }
#endif
}

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline)) ___SIZE_TS scan_ex
#else
___HIDDEN ___SIZE_TS scan_ex
#endif
   (___collector_worker *work,
    ___WORD *body,
    ___WORD head,
    int single_worker,
    ___SIZE_TS epoch)
{
  ___processor_state ___ps = work->carrier;
  ___SIZE_TS words = ___HD_WORDS(head);
  int subtype = ___HD_SUBTYPE(head);
  ___BOOL movable = ___HD_TYP(head) == ___MOVABLE0;
  ___WORD *scan_cell = 0;
  int scan_shift = 0;
  ___WORD scan_mask = 0;

  if (movable && work->census==0)
    {
      int leaf = (subtype >= ___sFOREIGN) || (subtype <= ___sBOXVALUES && words <= 1);
      int state;
      scan_cell = locate_object_scan_cell_ex(work, body-1, epoch, &scan_shift, &scan_mask);
      if (leaf)
        {
          state = change_object_scan_state_at_ex(
            single_worker, scan_cell, scan_shift, scan_mask,
            GC_SCAN_READY, GC_SCAN_DONE);
          if (state == GC_SCAN_OWNED || state == GC_SCAN_DONE)
            {
              work->duplicate_scans++;
              return words;
            }
          if (__builtin_expect(state != GC_SCAN_READY, 0))
            {
              static char *msgs[] = { "GC scan before object initialization", NULL };
              ___fatal_error (msgs);
            }
          return words;
        }
      state = change_object_scan_state_at_ex(
        single_worker, scan_cell, scan_shift, scan_mask,
        GC_SCAN_READY, GC_SCAN_OWNED);
      if (state == GC_SCAN_OWNED || state == GC_SCAN_DONE)
        {
          work->duplicate_scans++;
          return words; /* no field mutation; the first owner carries debt */
        }
      if (__builtin_expect(state != GC_SCAN_READY, 0))
        {
          static char *msgs[] = { "GC scan before object initialization", NULL };
          ___fatal_error (msgs);
        }
    }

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

          /*
           * An already-executable will (including one detached from
           * executable_wills_ by ##gc-pop-executable-will! before execution)
           * must keep its testator strongly forwarded across any intervening
           * GC; non-executable wills remain weak until mark_weak_phase.
           */
          if (traverse_weak_refs || (body[___WILL_NEXT] & ___EXECUTABLE_WILL))
            mark_array (work, body+1, 2); /* scan action and testator */
          else
            {
              mark_array (work, body+2, 1); /* scan action only */

              /*
               * Remember that this will's testator object remains to
               * be marked by the process_wills function.
               */

              if(work->census==0) body[0] = body[0] | ___UNMARKED_TESTATOR_WILL;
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
                  mark_array (work, body+i, 1); /* repair this key in place */
                  if (body[i] != key)
                    body[___GCHASHTABLE_FLAGS] =
                      ___FIXIOR(body[___GCHASHTABLE_FLAGS],
                                ___FIX(___GCHASHTABLE_FLAG_KEY_MOVED));
                }
            }

          if ((flags & ___GCHASHTABLE_FLAG_WEAK_VALS) == 0)
            {
              for (i=words-1; i>=___GCHASHTABLE_VAL0; i-=2)
                mark_array (work, body+i, 1); /* mark objects in value fields */
            }

          if(work->census==0) {
            enqueue_reached_gc_hash_table(work, body);
            if (___EXPECT_FALSE(
                  ___COLLECTION(work->vm).is_minor &&
                  ___WORD_LOAD_RELAXED(&work->vm->mem.major_phase_) == ___GC_MAJOR_MARKING &&
                  (flags & (___GCHASHTABLE_FLAG_WEAK_KEYS | ___GCHASHTABLE_FLAG_WEAK_VALS)) != 0))
              major_register_weak_table(work->vm, ___SUBTYPED_FROM_BODY(body));
          }
        }
      break;

    case ___sSYMBOL:
    case ___sKEYWORD:
      mark_array (work, body, 1); /* only scan name of symbols & keywords */
      break;

    case ___sCONTINUATION:
      mark_captured_continuation (work, &body[___CONTINUATION_FRAME]);
      mark_array (work, body+1, words-1); /* skip the frame pointer */
      break;

    case ___sFRAME:
      {
        ___frame_descriptor descriptor;
        ___WORD *fp = body + ___FRAME_EXTRA_SLOTS;
        ___WORD ra = body[0];
        ___WORD *link_slot;
        ___WORD frame;

        acquire_frame_access(work);

#ifdef SHOW_FRAMES
        ___printf ("___sFRAME object\n");
        ___printf ("  frame [ra=0x%" ___PRIxWORD "] ", ra);
#endif

        if (!___decode_heap_frame_descriptor(body, ___GSTATE->internal_return, &descriptor) ||
            words != descriptor.fs + ___FRAME_EXTRA_SLOTS)
          {
            static char *msgs[] = { "GC frame payload/descriptor mismatch", NULL };
            ___fatal_error(msgs);
          }

        if (ra == ___GSTATE->internal_return)
          {
            ___COVER_SCAN_FRAME_RETI;
          }
        else
          {
            ___COVER_SCAN_FRAME_RETN;
          }

#ifdef SHOW_FRAMES
        ___printf ("fs=%d link=%d fp=%p ra=", descriptor.fs, descriptor.link, fp);
        print_value (ra);
        ___printf ("\n");
#endif

        fp += descriptor.fs;
        link_slot = ___frame_heap_link_ptr(body, &descriptor);
        frame = *link_slot;

        mark_frame (work, fp, &descriptor);

        if (work->census!=0)
          census_capture(work, link_slot);
        else if (___FIXNUMP(frame) && frame != ___END_OF_CONT_MARKER)
          *link_slot = ___TAG(___UNTAG_AS(frame, ___tFIXNUM), ___tSUBTYPED);
        else
          mark_array(work, link_slot, 1);

        mark_array (work, &body[0], 1);
        release_frame_access(work);
      }
      break;

    case ___sPROCEDURE:

      /*
       * The object can only be a closure (nonclosures are permanent objects).
       */

#ifdef ___SUPPORT_LOWLEVEL_EXEC

      /* update the closure's lowlevel code trampoline */

      if(work->census==0) ___CLO_LOWLEVEL_TRAMPOLINE_SETUP(body,
                                       body[___LABEL_ENTRY_OR_DESCR]);

#endif

      /* only need to scan the free variables */

      mark_array (work, body+___CLO_FREEVARS, words-___CLO_FREEVARS);

      break;

    default:

      if (work->census==0 && ___HD_TYP(head) == ___MOVABLE0 && subtype <= ___sBOXVALUES)
        mark_array (work, body+1, words-1);
      else
        mark_array (work, body, words);

      break;
    }

  if (scan_cell != 0 &&
      __builtin_expect(
        change_object_scan_state_at_ex(single_worker, scan_cell, scan_shift, scan_mask,
                                       GC_SCAN_OWNED, GC_SCAN_DONE)
        != GC_SCAN_OWNED, 0))
    {
      static char *msgs[] = { "GC scan owner lost before completion", NULL };
      ___fatal_error (msgs);
    }
  return words;
}

___HIDDEN ___SIZE_TS scan
   ___P((___collector_worker *work,
         ___WORD *body,
         ___WORD head),
        (work,
         body,
         head)
___collector_worker *work;
___WORD *body;
___WORD head;)
{
  ___gc_round *gc_round = &___COLLECTION(work->vm);
  return scan_ex(work, body, head, gc_round->worker_count <= 1, gc_round->epoch);
}


/* Scan an in-place mature movable or dirty still object during Minor GC
 * (and Minor GC preflight census). Unlike scan(), this object was not copied
 * in the current round: it has no scan-state bitmap entry and its body[0]
 * was NOT tail-marked, so all pointer fields including body[0] are scanned. */
___HIDDEN void scan_mature_object
   (___collector_worker *work,
    ___WORD *body,
    ___WORD head)
{
  ___SIZE_TS words = ___HD_WORDS(head);
  int subtype = ___HD_SUBTYPE(head);

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_OBJECT;
  container_body = body;
#endif

  if (subtype >= ___sFOREIGN)
    return;
  if (subtype <= ___sJAZZ)
    {
      mark_array (work, body, words);
      return;
    }

  switch (subtype)
    {
    case ___sWEAK:
      if (words == ___WILL_SIZE)
        {
          if (traverse_weak_refs || (body[___WILL_NEXT] & ___EXECUTABLE_WILL))
            mark_array (work, body+1, 2);
          else
            {
              mark_array (work, body+2, 1);
              if (work->census == 0)
                body[0] = body[0] | ___UNMARKED_TESTATOR_WILL;
            }
        }
      else
        {
          int flags = ___INT(body[___GCHASHTABLE_FLAGS]);
          int i;

          if ((flags & ___GCHASHTABLE_FLAG_WEAK_KEYS) == 0 &&
              (flags & ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS))
            {
              for (i=words-2; i>=___GCHASHTABLE_KEY0; i-=2)
                {
                  ___SCMOBJ key = body[i];
                  mark_array (work, body+i, 1);
                  if (work->census == 0 && body[i] != key)
                    body[___GCHASHTABLE_FLAGS] =
                      ___FIXIOR(body[___GCHASHTABLE_FLAGS],
                                ___FIX(___GCHASHTABLE_FLAG_KEY_MOVED));
                }
            }

          if ((flags & ___GCHASHTABLE_FLAG_WEAK_VALS) == 0)
            {
              for (i=words-1; i>=___GCHASHTABLE_VAL0; i-=2)
                mark_array (work, body+i, 1);
            }

          if (work->census == 0)
            {
              enqueue_reached_gc_hash_table(work, body);
              if (___EXPECT_FALSE(
                    ___COLLECTION(work->vm).is_minor &&
                    ___WORD_LOAD_RELAXED(&work->vm->mem.major_phase_) == ___GC_MAJOR_MARKING &&
                    (flags & (___GCHASHTABLE_FLAG_WEAK_KEYS | ___GCHASHTABLE_FLAG_WEAK_VALS)) != 0))
                major_register_weak_table(work->vm, ___SUBTYPED_FROM_BODY(body));
            }
        }
      break;

    case ___sSYMBOL:
    case ___sKEYWORD:
      mark_array (work, body, 1);
      break;

    case ___sCONTINUATION:
      mark_captured_continuation (work, &body[___CONTINUATION_FRAME]);
      mark_array (work, body+1, words-1);
      break;

    case ___sFRAME:
      {
        ___frame_descriptor descriptor;
        ___WORD *fp = body + ___FRAME_EXTRA_SLOTS;
        ___WORD *link_slot;
        ___WORD frame;

        acquire_frame_access(work);
        if (!___decode_heap_frame_descriptor(body, ___GSTATE->internal_return, &descriptor) ||
            words != descriptor.fs + ___FRAME_EXTRA_SLOTS)
          {
            static char *msgs[] = { "GC mature frame payload/descriptor mismatch", NULL };
            ___fatal_error(msgs);
          }
        fp += descriptor.fs;
        link_slot = ___frame_heap_link_ptr(body, &descriptor);
        frame = *link_slot;
        mark_frame (work, fp, &descriptor);
        if (work->census != 0)
          census_capture(work, link_slot);
        else if (___FIXNUMP(frame) && frame != ___END_OF_CONT_MARKER)
          mark_captured_continuation_locked(work, link_slot);
        else
          mark_array(work, link_slot, 1);
        mark_array (work, &body[0], 1);
        release_frame_access(work);
      }
      break;

    case ___sPROCEDURE:
      mark_array (work, body + ___CLO_FREEVARS, words - ___CLO_FREEVARS);
      break;

    default:
      mark_array (work, body, words);
      break;
    }
}


#ifndef ENABLE_CONSISTENCY_CHECKS
/* Inline fast path for movable chunk scanning: handles leaf objects (binary
 * subtypes and zero-remaining-field containers) and ordinary pointer containers
 * (pairs, vectors, structures, boxes) without paying scan_ex frame overhead.
 * Rare subtypes (weak, frame, continuation, procedure, symbol, keyword) fall
 * back to noinline scan_ex. */
static inline ___SIZE_TS scan_movable_chunk_obj
   (___collector_worker *work,
    ___WORD *body,
    ___WORD head,
    int single_worker,
    ___SIZE_TS epoch)
{
  ___SIZE_TS words = ___HD_WORDS(head);
  int subtype = ___HD_SUBTYPE(head);
  if (__builtin_expect(___HD_TYP(head) == ___MOVABLE0 && work->census == 0, 1))
    {
      if (subtype >= ___sFOREIGN || (subtype <= ___sBOXVALUES && words <= 1))
        {
          int scan_shift = 0;
          ___WORD scan_mask = 0;
          ___WORD *scan_cell =
            locate_object_scan_cell_ex(work, body - 1, epoch, &scan_shift, &scan_mask);
          int state = change_object_scan_state_at_ex(
            single_worker, scan_cell, scan_shift, scan_mask,
            GC_SCAN_READY, GC_SCAN_DONE);
          if (__builtin_expect(state == GC_SCAN_READY, 1))
            return words;
          if (state == GC_SCAN_OWNED || state == GC_SCAN_DONE)
            {
              work->duplicate_scans++;
              return words;
            }
          {
            static char *msgs[] = { "GC scan before object initialization", NULL };
            ___fatal_error(msgs);
          }
        }
      if (__builtin_expect(subtype <= ___sBOXVALUES, 1))
        {
          int scan_shift = 0;
          ___WORD scan_mask = 0;
          ___WORD *scan_cell =
            locate_object_scan_cell_ex(work, body - 1, epoch, &scan_shift, &scan_mask);
          int state = change_object_scan_state_at_ex(
            single_worker, scan_cell, scan_shift, scan_mask,
            GC_SCAN_READY, GC_SCAN_DONE);
          if (__builtin_expect(state != GC_SCAN_READY, 0))
            {
              if (state == GC_SCAN_OWNED || state == GC_SCAN_DONE)
                {
                  work->duplicate_scans++;
                  return words;
                }
              {
                static char *msgs[] = { "GC scan before object initialization", NULL };
                ___fatal_error(msgs);
              }
            }
          mark_array(work, body + 1, words - 1);
          return words;
        }
    }
  return scan_ex(work, body, head, single_worker, epoch);
}

#define scan_no_fast_path_ex(ptr, head, single_worker, epoch) \
do { \
  work->active_scan_object_ = (ptr)+1; \
  ptr += scan_movable_chunk_obj (work, (ptr)+1, head, (single_worker), (epoch)) + 1; \
  work->active_scan_object_ = 0; \
} while (0)
#else
#define scan_no_fast_path_ex(ptr, head, single_worker, epoch) \
do { \
  work->active_scan_object_ = (ptr)+1; \
  ptr += scan_ex (work, (ptr)+1, head, (single_worker), (epoch)) + 1; \
  work->active_scan_object_ = 0; \
} while (0)
#endif

#define scan_no_fast_path(ptr, head) \
do { \
  work->active_scan_object_ = (ptr)+1; \
  ptr += scan (work, (ptr)+1, head) + 1; \
  work->active_scan_object_ = 0; \
} while (0)


/* Pair and general scanning consume the same object authority. The previous
 * pair macro mutated a field without going through the scan owner. */
#define scan_and_advance(ptr, head) scan_no_fast_path(ptr, head)
#define scan_and_advance_ex(ptr, head, sw, ep) scan_no_fast_path_ex(ptr, head, sw, ep)


___HIDDEN void setup_still_list_to_scan
   (___WORD *base,
    ___WORD **to_scan_io)
{
  ___WORD *to_scan = *to_scan_io;

  while (base != 0)
    {
      if (base[___STILL_REFCOUNT] == 0)
        base[___STILL_MARK] = -1;
      else if (still_subtype_has_pointers(___HD_SUBTYPE(base[___STILL_HEADER])))
        {
          base[___STILL_MARK] = ___CAST(___WORD,to_scan);
          to_scan = base;
        }
      else
        base[___STILL_MARK] = 0;
      base = ___CAST(___WORD*,base[___STILL_LINK]);
    }

  *to_scan_io = to_scan;
}


___HIDDEN void setup_still_objs_to_scan
   ___P((___collector_worker *work, ___processor_state source, int minor_only),
        (work, source, minor_only)
___collector_worker *work;
___processor_state source;
int minor_only;)
{
  ___WORD *to_scan = ___CAST(___WORD*,still_objs_to_scan);

  setup_still_list_to_scan(___CAST(___WORD*,source->mem.young_still_objs_), &to_scan);
  if (!minor_only)
    setup_still_list_to_scan(___CAST(___WORD*,source->mem.still_objs_), &to_scan);

  still_objs_to_scan = ___CAST(___WORD,to_scan);
}


___HIDDEN void scan_still_objs_to_scan
   ___P((___collector_worker *work),
        (work)
___collector_worker *work;)
{
  ___processor_state ___ps = work->carrier;
  ___WORD *base;

  while ((base = ___CAST(___WORD*,still_objs_to_scan)) != 0)
    {
      ___WORD *body = base + ___STILL_BODY;
      still_objs_to_scan = ___WORD_LOAD_RELAXED(&base[___STILL_MARK]);
      scan (work, body, body[-1]);
    }
}


#ifndef ENABLE_CONSISTENCY_CHECKS
/* Out-of-line major-marking bitmap-black probe: keeps the IDLE minor-GC hot
 * loop inside scan_complete_heap_chunk strictly register-resident (zero stack
 * spills) while still skipping BLACK mature pointers without header derefs
 * whenever concurrent major marking is active. */
/* Tri-state major-marking mature filter: returns 1 if non-evacuating mature &
 * already black (skip), -1 if non-evacuating mature & white (queue slow without
 * re-filtering header), or 0 if not mature / evacuating. Avoiding an out-pointer
 * keeps the hot scan_complete_heap_chunk inner loop free of stack stores. */
#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline)) int scan_major_mature_is_black_cold
#else
___HIDDEN int scan_major_mature_is_black_cold
#endif
   (___virtual_machine_state vm,
    ___UWORD hdr_addr)
{
  ___msection *msec = mature_radix_lookup_ro(vm, hdr_addr);
  if (msec != 0 && !msec->gc_evacuating)
    {
      ___UWORD mbase = ___CAST(___UWORD, msec->base + msec->active_offset);
      if (major_mature_already_black_ro(msec, mbase, hdr_addr, vm->mem.major_epoch_))
        return 1;
      return -1;
    }
  return 0;
}

/* Cold bitwise validator for partial/duplicate word-batch scan claims so the
 * hot loop inside scan_complete_heap_chunk maintains a single inline expansion
 * without per-object `all_shift[]` / `b_shift[]` stack arrays. */
#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) void scan_word_batch_validate_partial
#else
___HIDDEN void scan_word_batch_validate_partial
#endif
   (___collector_worker *work,
    ___WORD *scan_bits,
    ___SIZE_TS w,
    int single_worker,
    ___UWORD prev,
    ___UWORD ready_mask)
{
  const uint64_t pm = ___CAST(uint64_t, prev);
  const uint64_t rm = ___CAST(uint64_t, ready_mask);
  uint64_t dup;
  if (___conc_scan_batch_unpub_mask(pm, rm) != UINT64_C(0))
    {
      static char *msgs[] = { "GC scan before object initialization", NULL };
      ___fatal_error(msgs);
    }
  dup = ___conc_scan_batch_dup_mask(pm, rm);
  while (dup != UINT64_C(0))
    {
      work->duplicate_scans++;
      dup &= dup - UINT64_C(1);
    }
  if (single_worker)
    {
      ___UWORD commit_mask =
        ___CAST(___UWORD, ___conc_scan_batch_commit_mask(pm, rm));
      scan_bits[w] = ___CAST(___WORD, prev | commit_mask);
    }
}
typedef struct scan_mskip_pair_struct {
  ___UWORD m0;
  ___UWORD m1;
} scan_mskip_pair;

#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline)) scan_mskip_pair scan_flush_pending_cells
#else
___HIDDEN scan_mskip_pair scan_flush_pending_cells
#endif
   (___collector_worker *work,
    ___WORD **pending_cells,
    int n_pending,
    ___UWORD fast_m_span,
    ___SIZE_TS round_ep,
    ___UWORD m0,
    ___UWORD m1,
    int dirty)
{
  scan_mskip_pair out;
  out.m0 = m0;
  out.m1 = m1;
  if (fast_m_span != 0 && dirty)
    {
      if (work->mature_skip_epoch_ != round_ep)
        {
          work->mature_skip_bases_[2] = 0;
          work->mature_skip_bases_[3] = 0;
        }
      work->mature_skip_bases_[0] = m0;
      work->mature_skip_bases_[1] = m1;
      work->mature_skip_epoch_ = round_ep;
    }
  work->active_scan_object_ = pending_cells[0];
  mark_cells_slow(work, pending_cells, n_pending);
  work->active_scan_object_ = 0;
  if (fast_m_span != 0 && work->mature_skip_epoch_ == round_ep)
    {
      out.m0 = work->mature_skip_bases_[0];
      out.m1 = work->mature_skip_bases_[1];
    }
  return out;
}

typedef struct scan_mature_miss_res_struct {
  ___UWORD mbase;
  ___WORD skip;
} scan_mature_miss_res;

/* Cold unified minor/major read-only mature radix probe returning a 16-byte
 * register pair (mbase, skip) so the hot complete-chunk slot loop stays free
 * of inline radix walks and major-marking branches. */
#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) scan_mature_miss_res scan_resolve_mature_miss_cold
#else
___HIDDEN scan_mature_miss_res scan_resolve_mature_miss_cold
#endif
   (___collector_worker *work,
    ___UWORD hdr_addr,
    unsigned int act,
    ___UWORD mskip0,
    ___UWORD mskip1)
{
  ___virtual_machine_state vm = work->vm;
  scan_mature_miss_res res;
  res.mbase = 0;
  res.skip = 0;
  if (act == 1u)
    {
      const ___SIZE_TS half_bytes = (___MSECTION_SIZE >> 1) * ___WS;
      const ___SIZE_TS ep = work->round_epoch_;
      const ___UWORD young_lo =
        (work->census_section_ && work->census_epoch_ == ep)
          ? ___CAST(___UWORD, work->census_base_ + work->census_offset_)
          : 0;
      if (___conc_scan_mature_miss_action_with_young(
            1,
            ___CAST(uint64_t, hdr_addr),
            ___CAST(uint64_t, young_lo),
            ___CAST(uint64_t, half_bytes),
            ___CAST(uint64_t, work->round_m_lo_),
            ___CAST(uint64_t, work->round_fast_m_span_),
            0, 0) == 0u)
        return res;
      if (___EXPECT_TRUE(vm->mem.mature_sections_ != 0 &&
                         vm->mem.mature_sections_cap_ > 0))
        {
          const uint64_t *mbloom = ___CAST(
            const uint64_t*,
            vm->mem.mature_sections_ + vm->mem.mature_sections_cap_);
          uint64_t mbh = ___conc_mature_bloom_hash(
            ___conc_mature_bloom_block(___CAST(uint64_t, hdr_addr)));
          if (!___conc_mature_bloom_may_contain(
                mbloom[___conc_mature_bloom_word_idx(mbh)],
                ___conc_mature_bloom_mask(mbh)))
            return res;
        }
      ___msection *msec = mature_radix_lookup_ro(vm, hdr_addr);
      if (msec != 0 && !msec->gc_evacuating)
        {
          ___UWORD mb = ___CAST(___UWORD, msec->base + msec->active_offset);
          ___SIZE_TS ep = work->round_epoch_;
          int ep_ok = (work->mature_skip_epoch_ == ep) ? 1 : 0;
          ___UWORD pm2 = ep_ok ? work->mature_skip_bases_[2] : 0;
          ___UWORD pm3 = ep_ok ? work->mature_skip_bases_[3] : 0;
          work->mature_skip_bases_[3] = ___CAST(___UWORD,
            ___conc_scan_mskip_ext_next_m3(
              ep_ok, ___CAST(uint64_t, mskip1), ___CAST(uint64_t, pm2),
              ___CAST(uint64_t, pm3), ___CAST(uint64_t, mb)));
          work->mature_skip_bases_[2] = ___CAST(___UWORD,
            ___conc_scan_mskip_ext_next_m2(
              ep_ok, ___CAST(uint64_t, mskip1), ___CAST(uint64_t, pm2),
              ___CAST(uint64_t, mb)));
          work->mature_skip_bases_[1] = mskip0;
          work->mature_skip_bases_[0] = mb;
          work->mature_skip_epoch_ = ep;
          res.mbase = mb;
          res.skip = 1;
        }
    }
  else if (act == 2u)
    {
      if (traverse_weak_refs)
        {
          ___msection *msec = mature_radix_lookup_ro(vm, hdr_addr);
          if (msec != 0 && !msec->gc_evacuating)
            res.skip = 1;
        }
      else if (scan_major_mature_is_black_cold(vm, hdr_addr) > 0)
        res.skip = 1;
    }
  return res;
}

/* Cold large-object slot marking fallback (8 register arguments, 16-byte pair return). */
#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) scan_mskip_pair scan_large_object_cold
#else
___HIDDEN scan_mskip_pair scan_large_object_cold
#endif
   (___collector_worker *work,
    ___WORD **pending_cells,
    int n_pending,
    ___WORD *body_ptr,
    ___SIZE_TS rem_w,
    ___UWORD m0,
    ___UWORD m1,
    int dirty)
{
  const ___UWORD fast_m_span = work->round_fast_m_span_;
  const ___SIZE_TS round_ep = work->round_epoch_;
  scan_mskip_pair out;
  if (n_pending > 0)
    {
      out = scan_flush_pending_cells(
        work, pending_cells, n_pending, fast_m_span, round_ep, m0, m1, dirty);
    }
  else
    {
      out.m0 = m0;
      out.m1 = m1;
      if (fast_m_span != 0 && dirty)
        {
          if (work->mature_skip_epoch_ != round_ep)
            {
              work->mature_skip_bases_[2] = 0;
              work->mature_skip_bases_[3] = 0;
            }
          work->mature_skip_bases_[0] = m0;
          work->mature_skip_bases_[1] = m1;
          work->mature_skip_epoch_ = round_ep;
        }
    }
  work->active_scan_object_ = body_ptr;
  mark_array(work, body_ptr + 1, rem_w);
  work->active_scan_object_ = 0;
  if (fast_m_span != 0 && work->mature_skip_epoch_ == round_ep)
    {
      out.m0 = work->mature_skip_bases_[0];
      out.m1 = work->mature_skip_bases_[1];
    }
  return out;
}

/* Cold non-MOVABLE0 / special-subtype fallback for complete-chunk scanning. */
#if defined(__GNUC__) && !defined(CBMC)
static __attribute__((noinline, cold)) ___SIZE_TS scan_special_object_cold
#else
___HIDDEN ___SIZE_TS scan_special_object_cold
#endif
   (___collector_worker *work,
    ___WORD **pending_cells,
    int n_pending,
    ___WORD *ptr,
    ___WORD head,
    int single_worker,
    ___SIZE_TS epoch)
{
  ___SIZE_TS adv;
  if (n_pending > 0)
    {
      work->active_scan_object_ = pending_cells[0];
      mark_cells_slow(work, pending_cells, n_pending);
      work->active_scan_object_ = 0;
    }
  work->active_scan_object_ = ptr + 1;
  adv = scan_ex(work, ptr + 1, head, single_worker, epoch) + 1;
  work->active_scan_object_ = 0;
  return adv;
}
#endif

#if defined(__GNUC__) && !defined(__clang__) && !defined(CBMC)
___HIDDEN __attribute__((optimize("no-tree-vectorize"))) void scan_complete_heap_chunk
#else
___HIDDEN void scan_complete_heap_chunk
#endif
   ___P((___collector_worker *work,
         ___WORD *start,
         int origin),
        (work,
         start,
         origin)
___collector_worker *work;
___WORD *start;
int origin;)
{
  ___processor_state ___ps = work->carrier;
  const int single_worker =
    (work->round_epoch_ != 0)
      ? work->round_single_worker_
      : (___COLLECTION(work->vm).worker_count <= 1);
  const ___SIZE_TS epoch =
    (work->round_epoch_ != 0)
      ? work->round_epoch_
      : ___COLLECTION(work->vm).epoch;
  ___WORD *ptr = start;
  ___WORD head;

  work->active_scan_chunk_ = start;
  work->scan_origin_ = origin;

#ifdef ENABLE_GC_ACTLOG_SCAN_COMPLETE_HEAP_CHUNK
  ___ACTLOG_BEGIN_PS(scan_complete_heap_chunk,_);
#endif

#ifndef ENABLE_CONSISTENCY_CHECKS
  if (__builtin_expect(work->census == 0, 1) &&
      !___TESTTYPE(head = ___WORD_LOAD_RELAXED(ptr), ___FORW))
    {
      const ___SIZE_TS spw = ___WORD_WIDTH / 2;
      const ___SIZE_TS half = ___MSECTION_SIZE >> 1;
      const ___SIZE_TS total_scan_words = half / spw;
      int tmp_shift = 0;
      ___WORD tmp_mask = 0;
      /* Resolve chunk destination section once: a sealed complete chunk is
       * strictly contiguous inside one destination msection half. */
      (void)locate_object_scan_cell_ex(work, ptr, epoch, &tmp_shift, &tmp_mask);
      {
        ___msection *sec = work->scan_state_section_;
        ___WORD *dest_base = work->scan_state_base_ + work->scan_state_offset_;
        ___WORD *dest_end = dest_base + half;
        ___WORD *scan_bits = sec->base + ___MSECTION_SIZE;
        const ___UWORD fast_m_span = work->round_fast_m_span_;
        const ___UWORD fast_m_lo = (fast_m_span != 0) ? work->round_m_lo_ : 0;
        const ___SIZE_TS round_ep = work->round_epoch_;
        const ___SIZE_TS half_bytes = (___MSECTION_SIZE >> 1) * ___WS;
        ___UWORD mskip0 =
          (fast_m_span != 0 && work->mature_skip_epoch_ == round_ep)
            ? work->mature_skip_bases_[0]
            : 0;
        ___UWORD mskip1 =
          (fast_m_span != 0 && work->mature_skip_epoch_ == round_ep)
            ? work->mature_skip_bases_[1]
            : 0;
        ___UWORD init_mskip0 = mskip0;
        ___UWORD init_mskip1 = mskip1;
        ___WORD *pending_cells[___CONC_SCAN_PENDING_CAP];
        int n_pending = 0;

#define ___GC_SYNC_MSKIP_TO_WORK() \
        do { \
          if (fast_m_span != 0 && (mskip0 != init_mskip0 || mskip1 != init_mskip1)) \
            { \
              if (work->mature_skip_epoch_ != round_ep) \
                { \
                  work->mature_skip_bases_[2] = 0; \
                  work->mature_skip_bases_[3] = 0; \
                } \
              work->mature_skip_bases_[0] = mskip0; \
              work->mature_skip_bases_[1] = mskip1; \
              work->mature_skip_epoch_ = round_ep; \
              init_mskip0 = mskip0; \
              init_mskip1 = mskip1; \
            } \
        } while (0)

#define ___GC_RELOAD_MSKIP_FROM_WORK() \
        do { \
          if (fast_m_span != 0 && work->mature_skip_epoch_ == round_ep) \
            { \
              mskip0 = work->mature_skip_bases_[0]; \
              mskip1 = work->mature_skip_bases_[1]; \
              init_mskip0 = mskip0; \
              init_mskip1 = mskip1; \
            } \
        } while (0)

#define ___GC_FLUSH_PENDING_CELLS() \
        do { \
          if (n_pending > 0) \
            { \
              scan_mskip_pair _mp = scan_flush_pending_cells( \
                work, pending_cells, n_pending, fast_m_span, round_ep, \
                mskip0, mskip1, (mskip0 != init_mskip0 || mskip1 != init_mskip1)); \
              mskip0 = _mp.m0; \
              mskip1 = _mp.m1; \
              init_mskip0 = _mp.m0; \
              init_mskip1 = _mp.m1; \
              n_pending = 0; \
            } \
        } while (0)

#if !defined(___NAN_BOXING) && (!defined(___FLONUM_SELF_TAGGING_TAGS) || ___FLONUM_SELF_TAGGING_TAGS <= 2)
#define ___GC_SCAN_QUAD_IMM_SKIP(slot_p, rem_w) \
        while ((rem_w) >= 4 && \
               ___conc_scan_quad_all_imm( \
                 (uint64_t)___CAST(___UWORD, (slot_p)[0]), \
                 (uint64_t)___CAST(___UWORD, (slot_p)[1]), \
                 (uint64_t)___CAST(___UWORD, (slot_p)[2]), \
                 (uint64_t)___CAST(___UWORD, (slot_p)[3]))) \
          { \
            (slot_p) += 4; \
            (rem_w) -= 4; \
          }
#else
#define ___GC_SCAN_QUAD_IMM_SKIP(slot_p, rem_w) do {} while (0)
#endif

#define ___GC_QUEUE_OBJECT_SLOTS(body_ptr, obj_words_val) \
        do { \
          ___WORD *slot_p = (body_ptr) + 1; \
          ___SIZE_TS rem_w = (obj_words_val) - 1; \
          if (__builtin_expect(___conc_scan_inline_admit((uint64_t)rem_w), 1)) \
            { \
              int prev_imm = 1; \
              do \
                { \
                  ___WORD sobj; \
                  if (___conc_scan_quad_reenter(prev_imm, ___CAST(uint64_t, rem_w))) \
                    { \
                      ___GC_SCAN_QUAD_IMM_SKIP(slot_p, rem_w); \
                      if (rem_w == 0) \
                        break; \
                    } \
                  rem_w--; \
                  sobj = *slot_p; \
                  if (___MEM_ALLOCATED(sobj)) \
                    { \
                      ___WORD *sbody = ___BODY0(sobj); \
                      ___UWORD hdr_addr = ___CAST(___UWORD, sbody - 1); \
                      int skip_mature = 0; \
                      prev_imm = 0; \
                      if (__builtin_expect(fast_m_span != 0, 1)) \
                        { \
                          unsigned int _mhit = ___conc_scan_mskip_mru2_lookup( \
                            ___CAST(uint64_t, hdr_addr), \
                            ___CAST(uint64_t, mskip0), \
                            ___CAST(uint64_t, mskip1), \
                            ___CAST(uint64_t, half_bytes)); \
                          if (_mhit != 0u) \
                            { \
                              if (_mhit == 2u) \
                                { \
                                  ___UWORD _mtmp = mskip0; \
                                  mskip0 = mskip1; \
                                  mskip1 = _mtmp; \
                                } \
                              skip_mature = 1; \
                            } \
                        } \
                      if (skip_mature == 0 && fast_m_span != 0 && \
                          work->mature_skip_epoch_ == round_ep && \
                          ___conc_scan_mskip_ext2_lookup( \
                            ___CAST(uint64_t, hdr_addr), \
                            ___CAST(uint64_t, work->mature_skip_bases_[2]), \
                            ___CAST(uint64_t, work->mature_skip_bases_[3]), \
                            ___CAST(uint64_t, half_bytes)) != 0u) \
                        { \
                          skip_mature = 1; \
                        } \
                      if (skip_mature == 0) \
                        { \
                          unsigned int miss_act = ___conc_scan_mature_miss_action( \
                            fast_m_span != 0 ? 1 : 0, \
                            (fast_m_span != 0 && hdr_addr - fast_m_lo < fast_m_span) ? 1 : 0, \
                            (fast_m_span == 0 && work->round_major_marking_) ? 1 : 0, \
                            (fast_m_span == 0 && work->round_m_span_ != 0 && \
                             hdr_addr - work->round_m_lo_ < work->round_m_span_) ? 1 : 0); \
                          if (__builtin_expect(miss_act != 0u, 0)) \
                            { \
                              scan_mature_miss_res _mr = \
                                scan_resolve_mature_miss_cold(work, hdr_addr, miss_act, mskip0, mskip1); \
                              if (_mr.skip != 0) \
                                { \
                                  if (_mr.mbase != 0) \
                                    { \
                                      mskip1 = mskip0; \
                                      mskip0 = _mr.mbase; \
                                      init_mskip0 = mskip0; \
                                      init_mskip1 = mskip1; \
                                    } \
                                  skip_mature = 1; \
                                } \
                            } \
                        } \
                      if (___conc_scan_chunk_queue_kind(1, skip_mature) != 0u) \
                        { \
                          pending_cells[n_pending++] = slot_p; \
                          if (__builtin_expect( \
                                ___conc_scan_pending_flush_needed(n_pending, ___CONC_SCAN_PENDING_CAP), 0)) \
                            ___GC_FLUSH_PENDING_CELLS(); \
                        } \
                    } \
                  else \
                    prev_imm = 1; \
                  slot_p++; \
                } \
              while (rem_w > 0); \
            } \
          else \
            { \
              scan_mskip_pair _mp = scan_large_object_cold( \
                work, pending_cells, n_pending, (body_ptr), rem_w, \
                mskip0, mskip1, (mskip0 != init_mskip0 || mskip1 != init_mskip1)); \
              mskip0 = _mp.m0; \
              mskip1 = _mp.m1; \
              init_mskip0 = _mp.m0; \
              init_mskip1 = _mp.m1; \
              n_pending = 0; \
            } \
        } while (0)

        /* Word-batched atomic FETCH_OR claim + zero-dereference 2-entry MRU &
         * radix mature-skip filter + single-expansion unified dispatch: keeps
         * cold mature headers off the L1D bus and compacts L1 I-cache footprint. */
        while (!___TESTTYPE(head = ___WORD_LOAD_RELAXED(ptr), ___FORW))
          {
            int subtype = ___HD_SUBTYPE(head);
            if (__builtin_expect(
                  ___HD_TYP(head) == ___MOVABLE0 &&
                  (subtype >= ___sFOREIGN || subtype <= ___sBOXVALUES) &&
                  ptr >= dest_base && ptr < dest_end, 1))
              {
                ___PTRDIFF_T pos = ptr - dest_base;
                ___SIZE_TS w = ___CAST(___SIZE_TS, pos) / spw;
                ___WORD *word_end = dest_base + (w + 1) * spw;
                ___WORD *b_body[___WORD_WIDTH / 2];
                ___SIZE_TS b_words[___WORD_WIDTH / 2];
                int nb = 0;
                ___UWORD ready_mask = 0;
                ___UWORD done_mask;
                ___UWORD prev;
                unsigned int all_ready;
                int bi;

                if (word_end > dest_end)
                  word_end = dest_end;
                else if (___conc_scan_span_prefetch_valid(
                           ___CAST(uint64_t, (word_end - dest_base) + spw),
                           ___CAST(uint64_t, dest_end - dest_base)))
                  __builtin_prefetch(word_end + spw, 0, 3);
                else if (___conc_scan_span_prefetch_valid(
                           ___CAST(uint64_t, word_end - dest_base),
                           ___CAST(uint64_t, dest_end - dest_base)))
                  __builtin_prefetch(word_end, 0, 3);
#if defined(__GNUC__) || defined(__clang__)
                {
                  uint64_t sb_off = ___conc_scan_bits_prefetch_offset(
                    ___CAST(uint64_t, w),
                    ___CAST(uint64_t, total_scan_words),
                    UINT64_C(16),
                    UINT64_C(32),
                    UINT64_C(15));
                  if (__builtin_expect(sb_off != UINT64_C(0), 0))
                    __builtin_prefetch(___CAST(void*, &scan_bits[w + sb_off]), 1, 3);
                }
#endif

                for (;;)
                  {
                    ___SIZE_TS obj_words = ___HD_WORDS(head);
                    int obj_sub = ___HD_SUBTYPE(head);
                    int sh;
                    if (__builtin_expect(
                          ___HD_TYP(head) != ___MOVABLE0 ||
                          (obj_sub > ___sBOXVALUES && obj_sub < ___sFOREIGN), 0))
                      break;
                    sh = 2 * (int)((ptr - dest_base) & (spw - 1));
                    ready_mask |= ___CAST(___UWORD, GC_SCAN_READY) << sh;
                    if (obj_sub <= ___sBOXVALUES && obj_words > 1)
                      {
                        b_body[nb] = ptr + 1;
                        b_words[nb] = obj_words;
                        nb++;
                      }
                    ptr += obj_words + 1;
                    if (ptr >= word_end)
                      break;
                    head = ___WORD_LOAD_RELAXED(ptr);
                    if (___TESTTYPE(head, ___FORW))
                      break;
                  }

                done_mask = ___CAST(___UWORD,
                  ___conc_scan_batch_done_mask(___CAST(uint64_t, ready_mask)));

                if (single_worker)
                  {
                    prev = ___CAST(___UWORD, scan_bits[w]);
                    if (__builtin_expect(
                          ___conc_scan_batch_all_ready(
                            ___CAST(uint64_t, prev),
                            ___CAST(uint64_t, ready_mask)) != 0u, 1))
                      scan_bits[w] = ___CAST(___WORD, prev | done_mask);
                  }
                else
                  {
#ifndef ___SINGLE_THREADED_VMS
                    prev = ___CAST(___UWORD,
                      ___WORD_FETCH_OR_ACQ_REL(&scan_bits[w], ___CAST(___WORD, done_mask)));
#else
                    prev = ___CAST(___UWORD, scan_bits[w]);
                    if (__builtin_expect(
                          ___conc_scan_batch_all_ready(
                            ___CAST(uint64_t, prev),
                            ___CAST(uint64_t, ready_mask)) != 0u, 1))
                      scan_bits[w] = ___CAST(___WORD, prev | done_mask);
#endif
                  }

                all_ready = ___conc_scan_batch_all_ready(
                  ___CAST(uint64_t, prev), ___CAST(uint64_t, ready_mask));
                if (__builtin_expect(all_ready == 0u, 0))
                  scan_word_batch_validate_partial(work, scan_bits, w, single_worker,
                                                   prev, ready_mask);
                for (bi = 0; bi < nb; bi++)
                  {
                    if (__builtin_expect(
                          all_ready != 0u ||
                          (((prev >> (2 * (int)(((b_body[bi] - 1) - dest_base) & (spw - 1)))) & 3u) == GC_SCAN_READY), 1))
                      ___GC_QUEUE_OBJECT_SLOTS(b_body[bi], b_words[bi]);
                  }
              }
            else
              {
                ___GC_SYNC_MSKIP_TO_WORK();
                ptr += scan_special_object_cold(
                  work, pending_cells, n_pending, ptr, head, single_worker, epoch);
                n_pending = 0;
                ___GC_RELOAD_MSKIP_FROM_WORK();
              }
          }

        ___GC_FLUSH_PENDING_CELLS();
        ___GC_SYNC_MSKIP_TO_WORK();
#undef ___GC_QUEUE_OBJECT_SLOTS
#undef ___GC_SCAN_QUAD_IMM_SKIP
#undef ___GC_FLUSH_PENDING_CELLS
#undef ___GC_RELOAD_MSKIP_FROM_WORK
#undef ___GC_SYNC_MSKIP_TO_WORK
      }
    }
  else
#endif
  while (!___TESTTYPE(head = ___WORD_LOAD_RELAXED(ptr), ___FORW)) /* not end of complete chunk? */
    {
      work->active_scan_object_ = ptr + 1;
      ptr += scan_ex(work, ptr + 1, head, single_worker, epoch) + 1;
      work->active_scan_object_ = 0;
    }

  require_chunk_transition(work,start,2,3);
  work->chunks_completed_++;
  work->active_scan_chunk_ = 0;
  work->scan_origin_ = 0;

#ifdef ENABLE_GC_ACTLOG_SCAN_COMPLETE_HEAP_CHUNK
  ___ACTLOG_END_PS();
#endif
}


___HIDDEN void scan_movable_objs_to_scan
   ___P((___collector_worker *work),
        (work)
___collector_worker *work;)
{
  ___processor_state ___ps = work->carrier;

  /*

    SITUATION #1: scanning a complete chunk

     chunk 1  chunk 2   chunk 3   incomplete chunk
    +-------+---------+---------+------------------+-----
    |L      |L        |L        |L                 |
    +-------+---------+---------+------------------+-----
                 ^                                  ^
          scan_ptr                                  work->arena.cursor


    SITUATION #2: scanning the incomplete chunk

     chunk 1  chunk 2   chunk 3   incomplete chunk
    +-------+---------+---------+------------------+-----
    |L      |L        |L        |L                 |
    +-------+---------+---------+------------------+-----
                                         ^          ^
                                  scan_ptr          work->arena.cursor


    SITUATION #3: done scanning all movable objects

     chunk 1  chunk 2   chunk 3   incomplete chunk
    +-------+---------+---------+------------------+-----
    |L      |L        |L        |L                 |
    +-------+---------+---------+------------------+-----
                                                    ^
                                            scan_ptr work->arena.cursor

     L = link to next chunk tagged with ___FORW

   */

  ___WORD *ptr = scan_ptr;
  const int single_worker =
    (work->round_epoch_ != 0)
      ? work->round_single_worker_
      : (___COLLECTION(work->vm).worker_count <= 1);
  const ___SIZE_TS epoch =
    (work->round_epoch_ != 0)
      ? work->round_epoch_
      : ___COLLECTION(work->vm).epoch;

  while (ptr != work->arena.cursor) /* SITUATION #1 or #2 ? */
    {
      ___WORD head;
      work->active_scan_chunk_ = work->local_scan_chunk_;
      work->scan_origin_ = 1;
      while (!___TESTTYPE(head = ___WORD_LOAD_RELAXED(ptr), ___FORW)) /* not end of complete chunk? */
        {
          scan_and_advance_ex(ptr, head, single_worker, epoch); /* note: this advances ptr */
          if (ptr == work->arena.cursor) /* end of incomplete chunk? */
            {
              /* SITUATION #3, done scanning all movable objects */
              scan_ptr = ptr;
              work->active_scan_chunk_ = 0;
              work->scan_origin_ = 0;
              return;
            }
        }

      scan_ptr = ptr; /* remember where scan ended */
      require_chunk_transition(work,work->local_scan_chunk_,2,3);
      work->chunks_completed_++;
      work->local_scan_chunk_ = 0;
      work->active_scan_chunk_ = 0;
      work->scan_origin_ = 0;

      /*
       * SITUATION #1, at end of complete chunk.
       */

      while ((ptr=take_heap_chunk(work,work)) != 0)
        {
          /*
           * Get the next complete heap chunk from heap chunk FIFO and
           * scan it.
           */

          scan_complete_heap_chunk (work, ptr, 2);
        }

      /*
       * Scan the incomplete heap chunk currently being created.
       */

      ptr = alloc_heap_chunk_start;

      require_chunk_transition(work,ptr,0,2);
      work->local_scan_chunk_ = ptr;

      scan_ptr = ptr;
    }
}


/* End internal memory fragment. */

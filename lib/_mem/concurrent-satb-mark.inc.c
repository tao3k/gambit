/*---------------------------------------------------------------------------*/

/*
 * Concurrent Yuasa SATB Major GC object marking, root seeding, and initial
 * mark coordination (mark stack lives in concurrent-satb-stack.inc).
 */

/*
 * Mark a single snapshotted mature movable or mature still object live in the
 * current major epoch. Newly allocated young or post-snapshot mature objects
 * are already black by definition and are ignored without dereferencing.
 */
___HIDDEN void major_mark_obj
   ___P((___virtual_machine_state ___vms,
         ___processor_state ___ps,
         ___SCMOBJ obj),
        (___vms,
         ___ps,
         obj)
___virtual_machine_state ___vms;
___processor_state ___ps;
___SCMOBJ obj;)
{
  ___WORD *body;
  ___WORD *hdr_ptr;
  ___WORD head;
  int typ;

  if (!___MEM_ALLOCATED(obj))
    return;

  body = ___BODY0(obj);
  hdr_ptr = body - 1;

  {
    ___UWORD hdr_a = ___CAST(___UWORD, hdr_ptr);
    ___UWORD still_a = ___CAST(___UWORD, body - ___STILL_BODY);

    /* Address-only STW-frozen Dual Bloom pre-filter: rejects young nurseries,
     * post-snapshot allocations, and permanent objects strictly before radix
     * lookup or *hdr_ptr dereference. */
    if (___vms->mem.major_mature_span_ != 0 &&
        (hdr_a - ___vms->mem.major_mature_lo_) < ___vms->mem.major_mature_span_)
      {
        uint64_t mh = ___conc_mature_bloom_hash (
          ___conc_mature_bloom_block (___CAST(uint64_t, hdr_a)));
        if (___conc_bloom_may_contain (
              ___CAST(uint64_t, ___gc_atomic_u64_load_relaxed (
                &___vms->mem.major_mature_bloom_[___conc_bloom_word_idx (mh)])),
              ___conc_bloom_mask (mh)))
          {
            ___msection *sec = 0;
            ___BOOL have_head = 0;

            if (___vms->mem.custom_msection_alloc_ == 0)
              {
                head = (___vms->processor_count <= 1 || ___vms->mem.major_stw_single_worker_ != 0)
                  ? *hdr_ptr
                  : ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr));
                have_head = 1;
                if (___TESTTYPE(head, ___FORW))
                  return;
                typ = ___HD_TYP(head);
                if (typ == ___MOVABLE1)
                  sec = ___CAST(___msection*, hdr_a & ~___GC_MSECTION_ALIGN_MASK);
                else if (typ != ___STILL)
                  return;
              }
            else
              {
                sec = gc_radix_lookup_msection (___vms, hdr_ptr);
              }

            if (sec != 0)
              {
                ___WORD *half_base;
                ___SIZE_TS off;
                ___BOOL is_single =
                  (___vms->processor_count <= 1 || ___vms->mem.major_stw_single_worker_ != 0);

                if (sec->gc_gen != 1 || sec->major_mark_epoch != ___vms->mem.major_epoch_)
                  return;

                half_base = sec->base + sec->active_offset;
                if (hdr_ptr < half_base)
                  return;

                off = ___CAST(___SIZE_TS, hdr_ptr - half_base);
                if (off >= sec->major_snapshot_words)
                  return;

                if (is_single)
                  {
                    if (!gc_major_mark_bit_set_single (sec, off))
                      return;
                  }
                else
                  {
                    if (!gc_major_mark_bit_set_atomic (sec, off))
                      return;
                  }

                if (!have_head)
                  head = is_single
                    ? *hdr_ptr
                    : ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr));
                if (!___TESTTYPE(head, ___FORW) &&
                    ___HD_TYP(head) == ___MOVABLE1)
                  {
                    gc_major_mark_record_live_span (sec, off, head, is_single);
                    if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(head)))
                      major_local_push (___ps, obj);
                  }
                return;
              }
          }
      }

    if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_still_bloom_ready_) != 0)
      {
        if (___vms->mem.major_still_span_ == 0 ||
            (still_a - ___vms->mem.major_still_lo_) >= ___vms->mem.major_still_span_)
          return;

        {
          uint64_t sh = ___conc_still_bloom_hash (___CAST(uint64_t, still_a));
          if (!___conc_bloom_may_contain (
                major_still_bloom_load_relaxed (___vms, ___conc_bloom_word_idx (sh)),
                ___conc_bloom_mask (sh)))
            return;
        }
      }
  }

  head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr));
  if (___TESTTYPE(head, ___FORW))
    return;

  typ = ___HD_TYP(head);

  if (typ == ___STILL)
    {
      ___WORD *base = body - ___STILL_BODY;
      ___VOLATILE ___WORD *mp =
        ___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]);
      ___WORD cur = ___WORD_LOAD_ACQUIRE(mp);

      if ((cur & 3) == ___STILL_YOUNG_CLEAN ||
          (cur & ___STILL_MAJOR_MARK_BIT) != 0)
        return;

      if ((___WORD_FETCH_OR_RELEASE(mp, ___STILL_MAJOR_MARK_BIT) &
           ___STILL_MAJOR_MARK_BIT) == 0)
        {
          if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(head)))
            major_local_push (___ps, obj);
        }
    }
}

/*
 * Flush processor-local SATB buffer by marking each captured snapshotted
 * object's own mark bit via major_mark_obj before pushing grey pointer-bearing
 * objects onto the shared VM mark stack.
 */
___HIDDEN void major_flush_satb_buf
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___WORD n = ___WORD_LOAD_ACQUIRE(&___ps->mem.satb_idx_);
  ___WORD i;

  if (n <= 0)
    return;

  ___WORD_STORE_RELEASE(&___ps->mem.satb_idx_, 0);
  for (i = 0; i < n; i++)
    major_mark_obj (___vms, ___ps, ___ps->mem.satb_buf_[i]);
  major_flush_local_mark_buf (___ps);
}

/*
 * Safe slot reader for concurrent scanning: validates non-msection pointers
 * against the container's release-published shrink header so a concurrently
 * written leaf filler header is never dereferenced.
 */
static inline void major_record_evac_edge
   ___P((___virtual_machine_state ___vms,
         ___SCMOBJ val,
         ___msection *src_evac_sec,
         ___BOOL src_evac_still),
        (___vms,
         val,
         src_evac_sec,
         src_evac_still)
___virtual_machine_state ___vms;
___SCMOBJ val;
___msection *src_evac_sec;
___BOOL src_evac_still;)
{
  ___WORD *vb = ___BODY0(val);
  ___WORD vhead = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &vb[-1]));
  if (___HD_TYP(vhead) == ___MOVABLE1)
    {
      ___msection *dsec = ___CAST(___msection*,
        ___CAST(___UWORD, vb) & ~___GC_MSECTION_ALIGN_MASK);
      if (___EXPECT_FALSE(___U8_LOAD_ACQUIRE(&dsec->evac_tracked) != 0))
        {
          if (src_evac_sec != 0 && dsec != src_evac_sec)
            gc_record_evac_inbound_vmstate (___vms, src_evac_sec);
          else if (src_evac_still)
            ___WORD_STORE_RELEASE(&___vms->mem.evac_inbound_still_dirty_, 1);
        }
    }
}

static inline ___BOOL major_scan_slot
   ___P((___virtual_machine_state ___vms,
         ___processor_state ___ps,
         ___WORD *hdr_ptr,
         ___WORD *expected_head_io,
         ___SIZE_TS *words_io,
         ___WORD *slot_ptr,
         ___BOOL is_concurrent,
         ___BOOL track_evac,
         ___msection *src_evac_sec,
         ___BOOL src_evac_still),
        (___vms,
         ___ps,
         hdr_ptr,
         expected_head_io,
         words_io,
         slot_ptr,
         is_concurrent,
         track_evac,
         src_evac_sec,
         src_evac_still)
___virtual_machine_state ___vms;
___processor_state ___ps;
___WORD *hdr_ptr;
___WORD *expected_head_io;
___SIZE_TS *words_io;
___WORD *slot_ptr;
___BOOL is_concurrent;
___BOOL track_evac;
___msection *src_evac_sec;
___BOOL src_evac_still;)
{
  ___SCMOBJ val = is_concurrent
                  ? ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, slot_ptr))
                  : *slot_ptr;

  if (!___MEM_ALLOCATED(val))
    return 1;

  if (is_concurrent &&
      gc_radix_lookup_msection (___vms, ___BODY0(val) - 1) == 0)
    {
      ___WORD cur_head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr));
      if (cur_head != *expected_head_io)
        {
          ___SIZE_TS cur_words;
          ___SIZE_TS slot_off;
          if (___TESTTYPE(cur_head, ___FORW))
            return 0;
          cur_words = ___HD_WORDS(cur_head);
          slot_off = ___CAST(___SIZE_TS, slot_ptr - (hdr_ptr + 1));
          *expected_head_io = cur_head;
          if (words_io != 0 && cur_words < *words_io)
            *words_io = cur_words;
          /* Only abort when this slot lies in the shrunk-away tail (already
           * SATB-saved by ___gc_shrink_object_slow and possibly overwritten
           * with a leaf filler header). Surviving prefix slots [0..cur_words)
           * were NOT SATB-saved and MUST continue to be marked and scanned. */
          if (slot_off >= cur_words)
            return 0;
        }
    }

  if (___EXPECT_FALSE(track_evac))
    major_record_evac_edge (___vms, val, src_evac_sec, src_evac_still);
  major_mark_obj (___vms, ___ps, val);
  return 1;
}

/* Read-only STW walk of a captured raw-stack continuation chain (`cf` fixnum). */
static void major_scan_captured_stack_chain_stw
   ___P((___virtual_machine_state ___vms,
         ___processor_state ___ps,
         ___WORD cf),
        (___vms,
         ___ps,
         cf)
___virtual_machine_state ___vms;
___processor_state ___ps;
___WORD cf;)
{
  ___BOOL read_ra_from_fp = 1;
  ___WORD ra1 = 0;

  while (___FIXNUMP(cf) && cf != ___END_OF_CONT_MARKER)
    {
      ___WORD *fp = ___CAST(___WORD*, cf);
      int fs, link;
      ___WORD gcmap;
      ___WORD *nextgcmap = 0;
      ___WORD ra2;
      int idx = 1;

      if (read_ra_from_fp)
        ra1 = ___FP_STK(fp, -___FRAME_STACK_RA);

      if (ra1 == ___GSTATE->internal_return)
        {
          ___WORD actual_ra = ___FP_STK(fp, ___RETI_RA);
          ___RETI_GET_FS_LINK_GCMAP(actual_ra, fs, link, gcmap, nextgcmap)
        }
      else
        {
          ___RETN_GET_FS_LINK_GCMAP(ra1, fs, link, gcmap, nextgcmap)
        }

      ___FP_ADJFP(fp, -___FRAME_SPACE(fs))
      ra2 = ___FP_STK(fp, link + 1);

      if (___FIXNUMP(ra2))
        {
          major_mark_obj (___vms, ___ps, ___TAG(___UNTAG_AS(ra2, ___tFIXNUM), ___tSUBTYPED));
          return;
        }

      for (;;)
        {
          if (gcmap & 1)
            {
              ___SCMOBJ v = ___FP_STK(fp, idx);
              if (___MEM_ALLOCATED(v))
                major_mark_obj (___vms, ___ps, v);
            }
          if (idx == fs)
            break;
          if ((idx & (___WORD_WIDTH - 1)) == 0)
            gcmap = *nextgcmap++;
          else
            gcmap >>= 1;
          idx++;
        }

      if (ra2 == ___GSTATE->handler_break)
        {
          cf = ___FP_STK(fp, -___BREAK_FRAME_NEXT);
          read_ra_from_fp = 1;
        }
      else
        {
          cf = ___CAST(___WORD, fp);
          ra1 = ra2;
          read_ra_from_fp = 0;
        }
    }

  if (___MEM_ALLOCATED(cf))
    major_mark_obj (___vms, ___ps, cf);
}

/*
 * Lock-free chunked parallel scanning for giant pure-pointer arrays (>= 4,096
 * words) during both off-STW Concurrent SATB marking and STW Full Immix / Remark.
 * Eliminates single-mutator multi-hundred-millisecond freezes on 10M-100M node
 * vectors while letting all active SMP cores scan giant roots in parallel.
 *
 * Quiescence invariant:
 *   - Enqueue adds +n_chunks to major_mark_quiescence_ and +1 to major_giant_pending_
 *     strictly BEFORE publishing slot->state = 2 (RELEASE).
 *   - Each chunk flushes discovered children into major_mark_work_head_ (+k to
 *     major_mark_quiescence_) strictly BEFORE releasing its -1 chunk credit.
 *   - The last finishing chunk (prev_rem == 1) clears slot->state = 0 and decrements
 *     major_giant_pending_ strictly BEFORE releasing its -1 quiescence credit.
 */
static ___BOOL major_giant_try_enqueue
   ___P((___virtual_machine_state ___vms,
         ___SCMOBJ obj,
         ___WORD head,
         ___SIZE_TS words),
        (___vms,
         obj,
         head,
         words)
___virtual_machine_state ___vms;
___SCMOBJ obj;
___WORD head;
___SIZE_TS words;)
{
  int gi;
  ___WORD n_chunks;

  if (words < ___GC_MAJOR_GIANT_ARRAY_MIN_WORDS)
    return 0;

  n_chunks = ___CAST(___WORD, (words + ___GC_MAJOR_GIANT_ARRAY_CHUNK - 1) / ___GC_MAJOR_GIANT_ARRAY_CHUNK);
  for (gi = 0; gi < ___GC_MAJOR_GIANT_POOL_CAP; gi++)
    {
      ___gc_major_giant_slot *slot = &___vms->mem.major_giant_pool_[gi];
      if (___WORD_LOAD_RELAXED(&slot->state) != 0)
        continue;
#ifndef ___SINGLE_THREADED_VMS
      if (___COMPARE_AND_SWAP_WORD(&slot->state, 0, 1) != 0)
        continue;
#else
      slot->state = 1;
#endif
      slot->obj = obj;
      slot->head = head;
      slot->words = words;
      slot->total_chunks = n_chunks;
      slot->next_chunk = 0;
      slot->rem_chunks = n_chunks;
#ifndef ___SINGLE_THREADED_VMS
      ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_mark_quiescence_, n_chunks);
      ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_giant_pending_, 1);
#else
      ___vms->mem.major_mark_quiescence_ += n_chunks;
      ___vms->mem.major_giant_pending_++;
#endif
      ___WORD_STORE_RELEASE(&slot->state, 2);
      return 1;
    }
  return 0;
}


___HIDDEN ___BOOL major_giant_scan_one_chunk
   ___P((___virtual_machine_state ___vms,
         ___processor_state ___ps,
         ___BOOL is_concurrent),
        (___vms,
         ___ps,
         is_concurrent)
___virtual_machine_state ___vms;
___processor_state ___ps;
___BOOL is_concurrent;)
{
  int start_gi;
  int step;

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_giant_pending_) <= 0)
    return 0;

  start_gi = (___PROCESSOR_ID(___ps, ___vms) * 7) & (___GC_MAJOR_GIANT_POOL_CAP - 1);
  for (step = 0; step < ___GC_MAJOR_GIANT_POOL_CAP; step++)
    {
      int gi = (start_gi + step) & (___GC_MAJOR_GIANT_POOL_CAP - 1);
      ___gc_major_giant_slot *slot = &___vms->mem.major_giant_pool_[gi];
      ___WORD st;
      ___WORD total;
      ___WORD c;
      ___SCMOBJ obj;
      ___WORD head;
      ___SIZE_TS words;

      /* Slot state encoding:
       *   0      : FREE (producer CAS 0 -> 1)
       *   1      : INIT (exclusive to producer)
       *   2 + 4r : ACTIVE with r pinned readers (claimable iff (st & 3) == 2)
       *   3 + 4r : CLOSING with r pinned readers (last unpin prev_st == 7 -> 0)
       * Pinning via CAS st -> st + 4 prevents slot recycling & mid-init tear
       * between metadata load and next_chunk claim under SMP preemption. */
      st = ___WORD_LOAD_ACQUIRE(&slot->state);
      if ((st & 3) != 2)
        continue;
#ifndef ___SINGLE_THREADED_VMS
      for (;;)
        {
          if ((st & 3) != 2)
            break;
          {
            ___WORD prev = ___COMPARE_AND_SWAP_WORD(&slot->state, st, st + 4);
            if (prev == st)
              break;
            st = prev;
          }
        }
      if ((st & 3) != 2)
        continue;
#endif
      total = slot->total_chunks;
      obj = slot->obj;
      head = slot->head;
      words = slot->words;
      if (___WORD_LOAD_RELAXED(&slot->next_chunk) < total)
        {
#ifndef ___SINGLE_THREADED_VMS
          c = ___WORD_FETCH_ADD_ACQ_REL(&slot->next_chunk, 1);
#else
          c = slot->next_chunk++;
#endif
        }
      else
        {
          c = total;
        }
#ifndef ___SINGLE_THREADED_VMS
      {
        ___WORD prev_st = ___WORD_FETCH_ADD_ACQ_REL(&slot->state, -4);
        if (prev_st == 7)
          ___WORD_STORE_RELEASE(&slot->state, 0);
      }
#endif
      if (c >= total)
        continue;

      {
        ___WORD *body = ___BODY0(obj);
        ___WORD *hdr_ptr = body - 1;
        ___SIZE_TS lo = ___CAST(___SIZE_TS, c) * ___GC_MAJOR_GIANT_ARRAY_CHUNK;
        ___SIZE_TS hi = lo + ___GC_MAJOR_GIANT_ARRAY_CHUNK;
        ___BOOL track_evac =
          (___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0 &&
           ___vms->mem.custom_msection_alloc_ == 0);
        ___msection *src_evac_sec = 0;
        ___BOOL src_evac_still = 0;
        ___SIZE_TS i;
        ___WORD prev_rem;

        if (hi > words)
          hi = words;

        if (___EXPECT_FALSE(track_evac))
          {
            int src_typ = ___HD_TYP(head);
            if (src_typ == ___MOVABLE1)
              src_evac_sec = ___CAST(___msection*,
                ___CAST(___UWORD, hdr_ptr) & ~___GC_MSECTION_ALIGN_MASK);
            else if (src_typ == ___STILL)
              src_evac_still = 1;
            else
              track_evac = 0;
          }

        if (is_concurrent)
          {
            ___WORD cur_head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr));
            if (!___TESTTYPE(cur_head, ___FORW))
              {
                ___SIZE_TS cur_words = ___HD_WORDS(cur_head);
                if (cur_words < words)
                  words = cur_words;
                if (hi > words)
                  hi = words;
                head = cur_head;
                for (i = lo; i < hi; i++)
                  {
                    if (!major_scan_slot (___vms, ___ps, hdr_ptr, &head, &words, &body[i], 1,
                                          track_evac, src_evac_sec, src_evac_still))
                      break;
                    if (hi > words)
                      hi = words;
                  }
              }
          }
        else if (___EXPECT_FALSE(track_evac))
          {
            for (i = lo; i < hi; i++)
              {
                ___SCMOBJ val = body[i];
                if (___MEM_ALLOCATED(val))
                  {
                    major_record_evac_edge (___vms, val, src_evac_sec, src_evac_still);
                    major_mark_obj (___vms, ___ps, val);
                  }
              }
          }
        else
          {
            for (i = lo; i < hi; i++)
              {
                ___SCMOBJ val = body[i];
                if (___MEM_ALLOCATED(val))
                  major_mark_obj (___vms, ___ps, val);
              }
          }

        /* Flush all discovered children (+k to quiescence) strictly BEFORE
         * freeing slot / releasing our -1 chunk quiescence credit. */
        if (___ps->mem.major_mark_local_idx_ > 0)
          major_flush_local_mark_buf (___ps);

#ifndef ___SINGLE_THREADED_VMS
        prev_rem = ___WORD_FETCH_ADD_ACQ_REL(&slot->rem_chunks, -1);
        if (prev_rem == 1)
          {
            ___WORD prev_st;
            ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_giant_pending_, -1);
            prev_st = ___WORD_FETCH_ADD_ACQ_REL(&slot->state, 1);
            if (prev_st == 2)
              ___WORD_STORE_RELEASE(&slot->state, 0);
          }
        ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_mark_quiescence_, -1);
#else
        prev_rem = slot->rem_chunks--;
        if (prev_rem == 1)
          {
            ___vms->mem.major_giant_pending_--;
            slot->state = 0;
          }
        ___vms->mem.major_mark_quiescence_--;
#endif
      }
      return 1;
    }

  return 0;
}


/* Scan one marked mature object's strong pointer slots. */
___HIDDEN void major_scan_obj
   ___P((___virtual_machine_state ___vms,
         ___processor_state ___ps,
         ___SCMOBJ obj,
         ___BOOL is_concurrent),
        (___vms,
         ___ps,
         obj,
         is_concurrent)
___virtual_machine_state ___vms;
___processor_state ___ps;
___SCMOBJ obj;
___BOOL is_concurrent;)
{
  ___WORD *body = ___BODY0(obj);
  ___WORD *hdr_ptr = body - 1;
  ___WORD head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr));
  ___SIZE_TS words;
  int subtype;
  ___SIZE_TS i;

  if (___TESTTYPE(head, ___FORW))
    return;

  words = ___HD_WORDS(head);
  subtype = ___HD_SUBTYPE(head);

  if (!___subtype_has_scmobj_ptrs(subtype))
    return;

  {
    ___BOOL track_evac =
      (___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0 &&
       ___vms->mem.custom_msection_alloc_ == 0);
    ___msection *src_evac_sec = 0;
    ___BOOL src_evac_still = 0;
    if (___EXPECT_FALSE(track_evac))
      {
        int src_typ = ___HD_TYP(head);
        if (src_typ == ___MOVABLE1)
          src_evac_sec = ___CAST(___msection*,
            ___CAST(___UWORD, hdr_ptr) & ~___GC_MSECTION_ALIGN_MASK);
        else if (src_typ == ___STILL)
          src_evac_still = 1;
        else
          track_evac = 0;
      }

  switch (subtype)
    {
    case ___sPAIR:
      {
        /* Pairs are fixed 2-word objects and can never be shrunk. */
        ___SCMOBJ a = is_concurrent
          ? ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &body[0]))
          : body[0];
        ___SCMOBJ b = is_concurrent
          ? ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &body[1]))
          : body[1];
        if (___MEM_ALLOCATED(a))
          {
            if (___EXPECT_FALSE(track_evac))
              major_record_evac_edge (___vms, a, src_evac_sec, src_evac_still);
            major_mark_obj (___vms, ___ps, a);
          }
        if (___MEM_ALLOCATED(b))
          {
            if (___EXPECT_FALSE(track_evac))
              major_record_evac_edge (___vms, b, src_evac_sec, src_evac_still);
            major_mark_obj (___vms, ___ps, b);
          }
      }
      break;

    case ___sWEAK:
      /* Weak slots (will testator / weak hash keys/vals) may reference a live
       * tracked section; conservatively record any weak-bearing parent section. */
      if (___EXPECT_FALSE(track_evac))
        {
          if (src_evac_sec != 0)
            gc_record_evac_inbound_vmstate (___vms, src_evac_sec);
          else if (src_evac_still)
            ___WORD_STORE_RELEASE(&___vms->mem.evac_inbound_still_dirty_, 1);
        }
      if (words == ___WILL_SIZE)
        {
          /* Will: trace strong action slot only; testator is weak. */
          (void)major_scan_slot (___vms, ___ps, hdr_ptr, &head, 0,
                                 &body[___WILL_ACTION], is_concurrent,
                                 track_evac, src_evac_sec, src_evac_still);
        }
      else
        {
          /* GC hash table: pin CURSOR_UNIT during concurrent scan so an in-situ
           * rehash (which flips key MEM_ALLOCATED tag bits and swaps slots in
           * place) cannot run concurrently underneath major_scan_obj. */
          ___VOLATILE ___WORD *flags_ptr =
            ___CAST(___VOLATILE ___WORD*, &body[___GCHASHTABLE_FLAGS]);
          ___WORD flags_w;
          ___BOOL pinned = 0;
          int flags;
          int k;

#ifndef ___SINGLE_THREADED_VMS
          if (is_concurrent)
            {
              for (;;)
                {
                  flags_w = ___WORD_LOAD_ACQUIRE(flags_ptr);
                  if (!___FIXZEROP(___FIXAND(flags_w,
                                             ___FIX(___GCHASHTABLE_FLAG_REHASHING))))
                    {
                      ___CPU_RELAX();
                      continue;
                    }
                  if (___WORD_CAS_ACQUIRE(flags_ptr,
                                          flags_w,
                                          ___FIXADD(flags_w, ___FIX(___GCHASHTABLE_CURSOR_UNIT))))
                    {
                      pinned = 1;
                      break;
                    }
                }
            }
          else
#endif
            {
              flags_w = *flags_ptr;
            }

          flags = ___INT(flags_w);

          if ((flags & ___GCHASHTABLE_FLAG_WEAK_KEYS) == 0 &&
              (flags & ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS) != 0)
            {
              for (k = ___CAST(int, words) - 2; k >= ___GCHASHTABLE_KEY0; k -= 2)
                if (!major_scan_slot (___vms, ___ps, hdr_ptr, &head, 0, &body[k], is_concurrent,
                                      track_evac, src_evac_sec, src_evac_still))
                  break;
            }

          if ((flags & ___GCHASHTABLE_FLAG_WEAK_VALS) == 0)
            {
              for (k = ___CAST(int, words) - 1; k >= ___GCHASHTABLE_VAL0; k -= 2)
                if (!major_scan_slot (___vms, ___ps, hdr_ptr, &head, 0, &body[k], is_concurrent,
                                      track_evac, src_evac_sec, src_evac_still))
                  break;
            }

#ifndef ___SINGLE_THREADED_VMS
          if (pinned)
            ___WORD_FETCH_ADD_RELEASE(flags_ptr,
                                      -___FIX(___GCHASHTABLE_CURSOR_UNIT));
#else
          (void)pinned;
#endif
        }
      break;

    case ___sSYMBOL:
    case ___sKEYWORD:
      if (___EXPECT_FALSE(___vms->mem.gc_verify_heap_ >= 2))
        {
          ___SCMOBJ sname = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &body[0]));
          if (___MEM_ALLOCATED(sname))
            {
              ___WORD nh = ___WORD_LOAD_ACQUIRE(
                ___CAST(___VOLATILE ___WORD*, ___BODY0(sname) - 1));
              if (___TYP(sname) != ___tSUBTYPED ||
                  (!___TESTTYPE(nh, ___FORW) && ___HD_SUBTYPE(nh) != ___sSTRING))
                gc_verify_fail ("major_scan_symkey",
                                "corrupt_symkey_name",
                                ___CAST(___WORD, nh),
                                ___CAST(___WORD, is_concurrent));
            }
        }
      (void)major_scan_slot (___vms, ___ps, hdr_ptr, &head, 0, &body[0], is_concurrent,
                             track_evac, src_evac_sec, src_evac_still);
      break;

    case ___sCONTINUATION:
      {
        ___SCMOBJ cf = is_concurrent
          ? ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &body[___CONTINUATION_FRAME]))
          : body[___CONTINUATION_FRAME];
        if (___MEM_ALLOCATED(cf))
          {
            if (___EXPECT_FALSE(track_evac))
              major_record_evac_edge (___vms, cf, src_evac_sec, src_evac_still);
            major_mark_obj (___vms, ___ps, cf);
          }
        else if (___FIXNUMP(cf) && cf != ___END_OF_CONT_MARKER)
          {
            if (!is_concurrent)
              major_scan_captured_stack_chain_stw (___vms, ___ps, cf);
            else
              ___WORD_STORE_RELEASE(&___vms->mem.major_saw_stack_cont_, 1);
          }
        for (i = 1; i < words; i++)
          if (!major_scan_slot (___vms, ___ps, hdr_ptr, &head, &words, &body[i], is_concurrent,
                                track_evac, src_evac_sec, src_evac_still))
            return;
      }
      break;

    case ___sFRAME:
      {
        int fs, link;
        ___WORD *fp = body + ___FRAME_EXTRA_SLOTS;
        ___WORD ra = body[0];
        ___WORD gcmap;
        ___WORD *nextgcmap = 0;
        int idx = 1;

        if (ra == ___GSTATE->internal_return)
          {
            ___WORD actual_ra = body[___FRAME_RETI_RA];
            ___RETI_GET_FS_LINK_GCMAP(actual_ra, fs, link, gcmap, nextgcmap)
          }
        else
          {
            ___RETN_GET_FS_LINK_GCMAP(ra, fs, link, gcmap, nextgcmap)
          }

        fp += fs;
        /* Always trace the continuation frame chain link slot (link + 1) even
         * when its gcmap bit is 0, so Concurrent SATB never drops mature chains. */
        (void)major_scan_slot (___vms, ___ps, hdr_ptr, &head, 0,
                               &___FP_STK(fp, link + 1), is_concurrent,
                               track_evac, src_evac_sec, src_evac_still);
        for (;;)
          {
            if (gcmap & 1)
              (void)major_scan_slot (___vms, ___ps, hdr_ptr, &head, 0,
                                     &___FP_STK(fp, idx), is_concurrent,
                                     track_evac, src_evac_sec, src_evac_still);
            if (idx == fs)
              break;
            if ((idx & (___WORD_WIDTH - 1)) == 0)
              gcmap = *nextgcmap++;
            else
              gcmap >>= 1;
            idx++;
          }
        (void)major_scan_slot (___vms, ___ps, hdr_ptr, &head, 0, &body[0], is_concurrent,
                               track_evac, src_evac_sec, src_evac_still);
      }
      break;

    case ___sPROCEDURE:
      for (i = ___CLO_FREEVARS; i < words; i++)
        if (!major_scan_slot (___vms, ___ps, hdr_ptr, &head, &words, &body[i], is_concurrent,
                              track_evac, src_evac_sec, src_evac_still))
          return;
      break;

    default:
      if (___EXPECT_FALSE(words >= ___GC_MAJOR_GIANT_ARRAY_MIN_WORDS) &&
          (is_concurrent || ___vms->mem.major_stw_single_worker_ == 0) &&
          subtype_is_pure_pointer_array (subtype) &&
          major_giant_try_enqueue (___vms, obj, head, words))
        return;
      for (i = 0; i < words; i++)
        if (!major_scan_slot (___vms, ___ps, hdr_ptr, &head, &words, &body[i], is_concurrent,
                              track_evac, src_evac_sec, src_evac_still))
          return;
      break;
    }
  }
}

/* Cooperative / STW mark slice. Pass is_concurrent=0 during STW Full Immix
 * collection to bypass concurrent shrink validation. */
___HIDDEN unsigned int major_mark_step_ex
   ___P((___processor_state ___ps, unsigned int budget, ___BOOL is_concurrent),
        (___ps, budget, is_concurrent)
___processor_state ___ps; unsigned int budget; ___BOOL is_concurrent;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  unsigned int scanned = 0;
  ___BOOL active = 0;

  if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_CONCURRENT_MARK)
    return 0;

  if (___vms->mem.major_trigger_mature_sections_ > 0 &&
      ___vms->mem.nb_msections_mature_ >= ___vms->mem.major_trigger_mature_sections_)
    budget <<= 1;

  /* Only acquire active worker credit when this processor actually has local
   * work or pops a non-empty batch; idle probes never bump major_mark_quiescence_. */
  if (___WORD_LOAD_ACQUIRE(&___ps->mem.satb_idx_) > 0 || ___ps->mem.major_mark_local_idx_ > 0)
    {
      active = 1;
#ifndef ___SINGLE_THREADED_VMS
      ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_mark_quiescence_, 1);
#else
      ___vms->mem.major_mark_quiescence_++;
#endif
      if (___WORD_LOAD_ACQUIRE(&___ps->mem.satb_idx_) > 0)
        major_flush_satb_buf (___ps);
    }

  while (scanned < budget)
    {
      unsigned int n;

      if (___ps->mem.major_mark_local_idx_ == 0)
        {
          /* DFS mark-stack backpressure: claim the next 4K giant-array chunk
           * only when our local buffer is empty and global queued depth is
           * below 4,096 objects, keeping peak mark-stack RAM O(1) (~64 KiB)
           * and children hot in cache even on 100M-node graphs. */
          if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_giant_pending_) > 0 &&
              ___WORD_LOAD_RELAXED(&___vms->mem.major_mark_stack_len_atomic_) <
                ___CAST(___WORD, ___GC_MARK_SEG_CAP << 4) &&
              major_giant_scan_one_chunk (___vms, ___ps, is_concurrent))
            {
              scanned += 256u;
#ifndef ___SINGLE_THREADED_VMS
              if (is_concurrent &&
                  ___WORD_LOAD_RELAXED(&___ps->intr_flag[___INTR_SYNC_OP]) != ___FIX(0))
                break;
#endif
              continue;
            }

          n = major_mark_stack_pop_batch_ex (___vms,
                                             ___ps->mem.major_mark_local_buf_,
                                             ___GC_MARK_SEG_CAP,
                                             !active);
          if (n == 0)
            {
              if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_giant_pending_) > 0 &&
                  major_giant_scan_one_chunk (___vms, ___ps, is_concurrent))
                {
                  scanned += 256u;
#ifndef ___SINGLE_THREADED_VMS
                  if (is_concurrent &&
                      ___WORD_LOAD_RELAXED(&___ps->intr_flag[___INTR_SYNC_OP]) != ___FIX(0))
                    break;
#endif
                  continue;
                }
              break;
            }
          ___ps->mem.major_mark_local_idx_ = n;
          active = 1;
        }

      {
        ___SCMOBJ obj =
          ___ps->mem.major_mark_local_buf_[--___ps->mem.major_mark_local_idx_];
        major_scan_obj (___vms, ___ps, obj, is_concurrent);
        scanned++;
#ifndef ___SINGLE_THREADED_VMS
        if (is_concurrent && (scanned & 63u) == 0u &&
            ___WORD_LOAD_RELAXED(&___ps->intr_flag[___INTR_SYNC_OP]) != ___FIX(0))
          break;
#endif
      }
    }

  if (___ps->mem.major_mark_local_idx_ > 0)
    major_flush_local_mark_buf (___ps);

  if (active)
    {
#ifndef ___SINGLE_THREADED_VMS
      ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_mark_quiescence_, -1);
#else
      ___vms->mem.major_mark_quiescence_--;
#endif
    }

  return scanned;
}

___HIDDEN unsigned int major_mark_step
   ___P((___processor_state ___ps,
         unsigned int budget),
        (___ps,
         budget)
___processor_state ___ps;
unsigned int budget;)
{
  return major_mark_step_ex (___ps, budget, 1);
}

/* Read-only stack root seeding for Initial Mark and STW Remark. */
___HIDDEN void major_seed_continuation
   ___P((___virtual_machine_state ___vms,
         ___processor_state dst_ps,
         ___processor_state src_ps),
        (___vms,
         dst_ps,
         src_ps)
___virtual_machine_state ___vms;
___processor_state dst_ps;
___processor_state src_ps;)
{
  ___WORD *fp = src_ps->mem.alloc_stack_ptr_;
  ___WORD *stack_break = src_ps->stack_break;

  if (fp != stack_break)
    {
      ___WORD ra1 = ___FP_STK(fp, -___FRAME_STACK_RA);

      for (;;)
        {
          int fs, link;
          ___WORD gcmap;
          ___WORD *nextgcmap = 0;
          ___WORD ra2;
          int idx = 1;

          if (ra1 == ___GSTATE->internal_return)
            {
              ___WORD actual_ra = ___FP_STK(fp, ___RETI_RA);
              ___RETI_GET_FS_LINK_GCMAP(actual_ra, fs, link, gcmap, nextgcmap)
            }
          else
            {
              ___RETN_GET_FS_LINK_GCMAP(ra1, fs, link, gcmap, nextgcmap)
            }

          ___FP_ADJFP(fp, -___FRAME_SPACE(fs))
          ra2 = ___FP_STK(fp, link + 1);

          for (;;)
            {
              if (gcmap & 1)
                major_mark_obj (___vms, dst_ps, ___FP_STK(fp, idx));
              if (idx == fs)
                break;
              if ((idx & (___WORD_WIDTH - 1)) == 0)
                gcmap = *nextgcmap++;
              else
                gcmap >>= 1;
              idx++;
            }

          if (fp == stack_break)
            break;

          ra1 = ra2;
        }
    }

  {
    ___WORD next_frame = ___FP_STK(stack_break, -___BREAK_FRAME_NEXT);
    if (___MEM_ALLOCATED(next_frame))
      major_mark_obj (___vms, dst_ps, next_frame);
  }
}

static void major_seed_pstate_roots
   ___P((___virtual_machine_state ___vms,
         ___processor_state dst_ps,
         ___processor_state src_ps),
        (___vms,
         dst_ps,
         src_ps)
___virtual_machine_state ___vms;
___processor_state dst_ps;
___processor_state src_ps;)
{
  size_t i;

  for (i = 0; i < sizeof(src_ps->r) / sizeof(*src_ps->r); i++)
    major_mark_obj (___vms, dst_ps, src_ps->r[i]);

  for (i = 0; i < sizeof(src_ps->saved) / sizeof(*src_ps->saved); i++)
    major_mark_obj (___vms, dst_ps, src_ps->saved[i]);

  for (i = 0; i < sizeof(src_ps->type_cache) / sizeof(*src_ps->type_cache); i++)
    major_mark_obj (___vms, dst_ps, src_ps->type_cache[i]);

  {
    ___WORD *pbody = ___BODY0_AS(___PROCESSOR_SCMOBJ(src_ps), ___tSUBTYPED);
    for (i = 0; i < ___PROCESSOR_SIZE; i++)
      major_mark_obj (___vms, dst_ps, pbody[i]);
  }

  {
    ___rc_header *h = src_ps->mem.rc_head_.next;
    while (h != &src_ps->mem.rc_head_)
      {
        major_mark_obj (___vms, dst_ps, h->data);
        h = h->next;
      }
  }

  major_seed_continuation (___vms, dst_ps, src_ps);

  /* Seed already-executable wills as strong roots (testator + action).
   * Non-executable wills are intentionally NOT seeded in the strong mark phase
   * so that an unreachable will whose action closure references its testator
   * does not keep the testator alive; non-executable wills are classified and
   * marked in Remark Phase B. */
  {
    ___WORD curr = src_ps->mem.executable_wills_;
    while (___UNTAG(curr) != 0)
      {
        ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(curr));
        ___WORD *wb = ___BODY0_AS(will, ___tSUBTYPED);
        major_mark_obj (___vms, dst_ps, will);
        major_mark_obj (___vms, dst_ps, wb[___WILL_ACTION]);
        major_mark_obj (___vms, dst_ps, wb[___WILL_TESTATOR]);
        curr = wb[___WILL_NEXT];
      }
  }
}

/* Seed all processor-local and partitioned global roots into the major mark set. */
___HIDDEN void major_initial_mark_seed_static_dirty_parallel
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int id = ___PROCESSOR_ID(___ps, ___vms);
  int is_coord = (id == ___sync_coordinator_id(___vms));
  int active_n = ___sync_active_count(___vms);
  int active_rank = ___sync_active_rank(___vms, id);
  size_t i;

  major_seed_pstate_roots (___vms, ___ps, ___ps);

  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          major_seed_pstate_roots (___vms, ___ps, ___PSTATE_FROM_PROCESSOR_ID(k, ___vms));
    }

  if (active_n > 0 && active_rank >= 0)
    {
#ifdef ___SINGLE_VM
      int lo = (active_rank * ___GLO_SUBLIST_COUNT) / active_n;
      int hi = ((active_rank + 1) * ___GLO_SUBLIST_COUNT) / active_n;
      while (lo < hi)
        {
          ___glo_struct *glo = ___GSTATE->mem.glo_list.sublist[lo].head;
          while (glo != 0)
            {
              major_mark_obj (___vms, ___ps, ___GLOCELL(glo->val));
              glo = glo->next;
            }
          lo++;
        }
#else
      ___SIZE_T n = ___vms->mem.gc_glo_count_;
      ___SIZE_T lo = (___CAST(___SIZE_T, active_rank) * n) / ___CAST(___SIZE_T, active_n);
      ___SIZE_T hi = (___CAST(___SIZE_T, active_rank + 1) * n) / ___CAST(___SIZE_T, active_n);
#if defined(__ATOMIC_ACQUIRE)
      ___glo_table *table = __atomic_load_n (&___vms->glos, __ATOMIC_ACQUIRE);
#else
      ___glo_table *table = ___vms->glos;
#endif
      while (lo < hi && table != 0)
        {
          ___SIZE_T offset = lo & ___GLO_SEGMENT_MASK;
          ___SIZE_T length = ___GLO_SEGMENT_SIZE - offset;
#if defined(__ATOMIC_ACQUIRE)
          ___SCMOBJ *segment =
            __atomic_load_n (&table->segments[lo >> ___GLO_SEGMENT_SHIFT],
                             __ATOMIC_ACQUIRE);
#else
          ___SCMOBJ *segment = table->segments[lo >> ___GLO_SEGMENT_SHIFT];
#endif
          ___SIZE_T k;
          if (length > hi - lo)
            length = hi - lo;
          for (k = 0; k < length; k++)
            major_mark_obj (___vms, ___ps, segment[offset + k]);
          lo += length;
        }
#endif
    }

  if (is_coord)
    {
      ___WORD *vbody = ___BODY0_AS(___VM_SCMOBJ(___vms), ___tSUBTYPED);
      for (i = 0; i < ___VM_SIZE; i++)
        major_mark_obj (___vms, ___ps, vbody[i]);
      major_mark_obj (___vms, ___ps, ___GSTATE->symbol_table);
      major_mark_obj (___vms, ___ps, ___GSTATE->keyword_table);
    }

  major_flush_local_mark_buf (___ps);
}

/* STW Initial Mark coordinator: establish SATB snapshot boundary, Dual Bloom
 * pre-filters (mature-block + mature-still), and arm SATB. */
___HIDDEN void major_initial_mark_begin
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int np = ___vms->processor_count;
  int p;
  ___msection *s;
  int rem;
  ___UWORD mature_lo = ~___CAST(___UWORD, 0);
  ___UWORD mature_hi = 0;
  ___UWORD still_lo = ~___CAST(___UWORD, 0);
  ___UWORD still_hi = 0;

  {
    ___UWORD next_ep = ___CAST(___UWORD,
      ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &___vms->mem.major_epoch_))) + 1u;
    if (next_ep == 0)
      next_ep = 1u;
    ___WORD_STORE_RELAXED(___CAST(___VOLATILE ___WORD*, &___vms->mem.major_epoch_),
                          ___CAST(___WORD, next_ep));
  }

  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_INITIAL_MARK);
  major_mark_stack_reset (___vms);
  ___vms->mem.minor_young_words_since_major_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_quiescence_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_saw_stack_cont_, 0);
  ___vms->mem.major_remark_bounces_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_overflow_, 0);
  gc_compact_weak_sec_hints_vmstate (___vms);
  gc_reset_hole_sec_hints_vmstate (___vms);
  gc_arm_evac_tracked_cohort_vmstate (___vms);
  gc_reset_evac_cand_hints_vmstate (___vms);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_dead_secs_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_recycled_dead_, 0);
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_still_bloom_ready_, 0);
  ___vms->mem.major_still_lo_ = 0;
  ___vms->mem.major_still_span_ = 0;
  ___SHARED_MEMORY_BARRIER();
  ___gc_atomic_u64_zero_array (___vms->mem.major_mature_bloom_, 64);
  ___gc_atomic_u64_zero_array (___vms->mem.major_still_bloom_, 64);

  if (___vms->mem.the_msections_ != 0)
    {
      s = ___vms->mem.the_msections_->head;
      rem = ___vms->mem.nb_msections_mature_;
      while (rem > 0 && s != 0)
        {
          ___WORD_STORE_RELAXED(___CAST(___VOLATILE ___WORD*, &s->major_snapshot_words),
                                ___CAST(___WORD, s->mature_words));
          ___WORD_STORE_RELAXED(___CAST(___VOLATILE ___WORD*, &s->major_mark_epoch),
                                ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &___vms->mem.major_epoch_)));
          ___U8_STORE_RELEASE(&s->gc_role, 1);
          ___GC_SEC_FLAGS_CLEAR(s, ___GC_SEC_POST_SNAP_SCANNED);
          gc_immix_reset_section_holes (s);
          ___U8_STORE_RELAXED(&s->major_sweep_state, 0);
          ___U8_STORE_RELEASE(&s->hole_hinted, 0);
          ___U8_STORE_RELEASE(&s->evac_hinted, 0);
          if (s->major_snapshot_words > 0)
            {
              ___UWORD lo = ___CAST(___UWORD, s->base + s->active_offset);
              ___UWORD hi = ___CAST(___UWORD, s->base + s->active_offset + s->major_snapshot_words) - 1u;
              uint64_t b0 = ___conc_mature_bloom_block (___CAST(uint64_t, lo));
              uint64_t b1 = ___conc_mature_bloom_block (___CAST(uint64_t, hi));
              uint64_t b;
              if (lo < mature_lo) mature_lo = lo;
              if (hi > mature_hi) mature_hi = hi;
              for (b = b0; b <= b1; b++)
                {
                  uint64_t mh = ___conc_mature_bloom_hash (b);
                  ___gc_atomic_u64_fetch_or_release (
                    &___vms->mem.major_mature_bloom_[___conc_bloom_word_idx (mh)],
                    ___CAST(___U64, ___conc_bloom_mask (mh)));
                }
            }
          s = s->next;
          rem--;
        }
    }

  if (mature_lo <= mature_hi)
    {
      ___vms->mem.major_mature_lo_ = mature_lo;
      ___vms->mem.major_mature_span_ = (mature_hi - mature_lo) + 1u;
    }
  else
    {
      ___vms->mem.major_mature_lo_ = 0;
      ___vms->mem.major_mature_span_ = 0;
    }

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      ___WORD *base = ___CAST(___WORD*, ps->mem.still_objs_);
      ___BOOL clear_stale = (ps->mem.still_major_bits_clean_ == 0);
      ___WORD_STORE_RELEASE(&ps->mem.snap_still_head_, ps->mem.still_objs_);
      while (base != 0)
        {
          ___UWORD ba = ___CAST(___UWORD, base);
          uint64_t sh = ___conc_still_bloom_hash (___CAST(uint64_t, ba));
          if (clear_stale)
            base[___STILL_MARK] &= ~___CAST(___WORD, ___STILL_MAJOR_MARK_BIT);
          if (ba < still_lo) still_lo = ba;
          if (ba > still_hi) still_hi = ba;
          ___gc_atomic_u64_fetch_or_release (
            &___vms->mem.major_still_bloom_[___conc_bloom_word_idx (sh)],
            ___CAST(___U64, ___conc_bloom_mask (sh)));
          base = ___CAST(___WORD*, base[___STILL_LINK]);
        }
      ps->mem.still_major_bits_clean_ = 0;
      ___WORD_STORE_RELEASE(&ps->mem.satb_idx_, 0);
      ___WORD_STORE_RELEASE(&ps->mem.satb_overflow_, 0);
      ps->mem.satb_seen_epoch_ = 0;
      ps->mem.major_mark_local_idx_ = 0;
      ps->mem.satb_active_ = 1;
      ___GC_SYNC_WB_FLAGS (ps);
    }

  if (still_lo <= still_hi)
    {
      ___vms->mem.major_still_lo_ = still_lo;
      ___vms->mem.major_still_span_ = (still_hi - still_lo) + 1u;
    }
  else
    {
      ___vms->mem.major_still_lo_ = 0;
      ___vms->mem.major_still_span_ = 0;
    }
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_still_bloom_ready_, 1);
}


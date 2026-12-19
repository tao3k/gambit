/*---------------------------------------------------------------------------*/

/*
 * Unified pre-store write barrier, 64-word generational card table,
 * mature object-start table, mature in-place shrink, and SATB buffer support.
 */

/* Trailing per-section metadata accessors (placed after sec->base[MSECTION_SIZE]).
 * Note: sec->card_bytes[___GC_MSECTION_CARDS] lives inline inside ___msection at
 * a fixed compile-time offset for O(1) self-aligned barrier access. */

static inline ___U8 *section_card_starts
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
  return ___CAST(___U8*, sec) + ___sizeof_msection(___MSECTION_SIZE);
}


static inline ___WORD *section_major_mark_bits
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
  return ___CAST(___WORD*,
                 ___CAST(___U8*, sec)
                 + ___sizeof_msection(___MSECTION_SIZE)
                 + ___msection_card_start_bytes(___MSECTION_SIZE));
}


___HIDDEN void gc_section_reset_cards
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
  memset (___CAST(void*, sec->card_bytes), 0, ___GC_MSECTION_CARDS);
  ___WORD_STORE_RELEASE(&sec->card_dirty_any, 0);
}


___HIDDEN void gc_section_reset_card_starts
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
  memset (section_card_starts (sec),
          ___GC_CARD_NO_OBJ_START,
          ___GC_MSECTION_CARDS);
}


static inline ___SIZE_TS gc_section_cap_words
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
  return sec->gc_full_span ? ___MSECTION_SIZE : (___MSECTION_SIZE >> 1);
}


___HIDDEN void gc_section_init_metadata_ex
   ___P((___msection *sec,
         ___BOOL is_fresh_os_zero),
        (sec,
         is_fresh_os_zero)
___msection *sec;
___BOOL is_fresh_os_zero;)
{
  int h;
  sec->active_offset = 0;
  sec->mature_words = 0;
  sec->minor_scan_words = 0;
  sec->major_snapshot_words = 0;
  sec->major_hole_start = 0;
  sec->major_hole_end = 0;
  for (h = 0; h < ___GC_IMMIX_MAX_HOLES; h++)
    {
      sec->major_hole_starts[h] = 0;
      sec->major_hole_ends[h] = 0;
    }
  sec->card_dirty_any = 0;
  sec->major_mark_epoch = 0;
  sec->gc_gen = 0;
  sec->gc_role = 0;
  sec->gc_flags = ___GC_SEC_VIRGIN_EMPTY;
  sec->gc_full_span = 0;
  sec->major_hole_count = 0;
  sec->major_sweep_state = 0;
  sec->minor_scan_dirty = 0;
  sec->gc_pad1 = 0;
  if (!is_fresh_os_zero)
    {
      gc_section_reset_cards (sec);
      memset (section_major_mark_bits (sec),
              0,
              ___msection_major_mark_bytes(___MSECTION_SIZE));
    }
}


___HIDDEN void gc_section_init_metadata
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
  gc_section_init_metadata_ex (sec, 0);
  gc_section_reset_card_starts (sec);
}


/*
 * Record the lowest object header offset inside each 64-word card of a mature
 * section's active half. Must ONLY be called on real object headers, never on
 * ___FORW chunk separator words.
 */
static inline void record_mature_obj_start
   ___P((___msection *sec,
         ___WORD *hdr_ptr),
        (sec,
         hdr_ptr)
___msection *sec;
___WORD *hdr_ptr;)
{
  ___WORD *half_base = sec->base + sec->active_offset;
  ___SIZE_TS word_off = ___CAST(___SIZE_TS, hdr_ptr - half_base);

  if (___EXPECT_TRUE(word_off < gc_section_cap_words (sec)))
    {
      ___UWORD a = ___CAST(___UWORD, hdr_ptr);
      ___SIZE_TS cidx = (a & ___GC_MSECTION_ALIGN_MASK) >> (___GC_CARD_SHIFT_WORDS + ___LWS);
      ___U8 in_card = ___CAST(___U8, (a >> ___LWS) & (___GC_CARD_WORDS - 1));
      ___U8 *starts = section_card_starts (sec);

      if (starts[cidx] == ___GC_CARD_NO_OBJ_START || in_card < starts[cidx])
        starts[cidx] = in_card;
    }
}


___HIDDEN void gc_reset_wb_caches
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  memset (___ps->mem.wb_young_sec_cache_, 0, sizeof (___ps->mem.wb_young_sec_cache_));
  memset (___ps->mem.wb_card_cache_, 0, sizeof (___ps->mem.wb_card_cache_));
  ___ps->mem.wb_young_lo_ = 0;
  ___ps->mem.wb_young_span_ = 0;
  ___ps->mem.gc_card_hints_.count = 0;
  ___ps->mem.gc_card_hints_.overflow = 0;
  ___ps->mem.gc_still_hints_.count = 0;
  ___ps->mem.gc_still_hints_.overflow = (___ps->mem.still_surv_retained_ != 0) ? 1u : 0u;
}


___HIDDEN void gc_card_mark_in_section
   ___P((___processor_state ___ps,
         ___msection *sec,
         ___WORD *slot_ptr),
        (___ps,
         sec,
         slot_ptr)
___processor_state ___ps;
___msection *sec;
___WORD *slot_ptr;)
{
  ___WORD *half_base = sec->base + sec->active_offset;
  ___UWORD a;
  ___SIZE_TS cidx;
  ___VOLATILE ___U8 *cp;

  (void)___ps;

  if (slot_ptr < half_base || slot_ptr >= half_base + gc_section_cap_words (sec))
    return;

  a = ___CAST(___UWORD, slot_ptr);
  cidx = (a & ___GC_MSECTION_ALIGN_MASK) >> (___GC_CARD_SHIFT_WORDS + ___LWS);
  cp = &sec->card_bytes[cidx];

  if (___U8_LOAD_RELAXED(cp) == 0)
    {
      ___U8_STORE_RELEASE(cp, 1);
      if (___WORD_LOAD_RELAXED(&sec->card_dirty_any) == 0)
        ___WORD_STORE_RELEASE(&sec->card_dirty_any, 1);
    }
}


___HIDDEN void gc_still_mark_dirty
   ___P((___processor_state ___ps,
         ___WORD *base),
        (___ps,
         base)
___processor_state ___ps;
___WORD *base;)
{
  ___VOLATILE ___WORD *mark_ptr = ___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]);
  ___WORD cur = ___WORD_LOAD_RELAXED(mark_ptr);

  while ((cur & 3) == ___STILL_MATURE_CLEAN)
    {
      ___WORD next = (cur & ~___CAST(___WORD, 3)) | ___STILL_MATURE_DIRTY;
      ___BOOL won;
#ifndef ___SINGLE_THREADED_VMS
      ___WORD prev = ___COMPARE_AND_SWAP_WORD(mark_ptr, cur, next);
      won = (prev == cur);
      cur = prev;
#else
      *mark_ptr = next;
      won = 1;
#endif
      if (won)
        {
          ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
          if (___ps->mem.gc_still_hints_.count < ___GC_STILL_HINT_CAPACITY)
            ___ps->mem.gc_still_hints_.entries[___ps->mem.gc_still_hints_.count++] = base;
          else
            ___ps->mem.gc_still_hints_.overflow = 1;
          ___WORD_STORE_RELEASE(&___vms->mem.still_dirty_any_, 1);
          break;
        }
    }
}


/*---------------------------------------------------------------------------*/

/* Non-allocating pre-store SATB deletion barriers. */

___HIDDEN void major_flush_satb_buf ___P((___processor_state ___ps), ());

___EXP_FUNC(void,___gc_satb_barrier_val)
   ___P((___processor_state ___ps,
         ___SCMOBJ old_val),
        (___ps,
         old_val)
___processor_state ___ps;
___SCMOBJ old_val;)
{
  ___virtual_machine_state ___vms;
  ___UWORD cur_epoch;
  unsigned int seen_idx;
  ___WORD *body;
  ___WORD head;
  int typ;

  if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
    ___EXT(___zero_gc_region_trap) (___ps, ___ZERO_GC_VIOLATION_WRITE_BARRIER);

  if (!___MEM_ALLOCATED(old_val) || ___ps->mem.satb_active_ == 0)
    return;

  ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  cur_epoch = ___vms->mem.major_epoch_;
  seen_idx = ___CAST(unsigned int,
                     ((___CAST(___UWORD, old_val) >> 4) ^
                      (___CAST(___UWORD, old_val) >> 14)) &
                     (___GC_SATB_SEEN_SIZE - 1));

  /* Per-processor epoch-keyed dedup & negative memoization: settled objects
   * (already buffered, already black, post-snapshot, or non-mature) skip all
   * header/bitmap dereferences for the remainder of the STW major epoch. */
  if (___ps->mem.satb_seen_epoch_ == cur_epoch)
    {
      if (___ps->mem.satb_seen_[seen_idx] == old_val)
        return;
    }
  else
    {
      memset (___ps->mem.satb_seen_, 0, sizeof (___ps->mem.satb_seen_));
      ___ps->mem.satb_seen_epoch_ = cur_epoch;
    }

  body = ___BODY0(old_val);

  {
    ___WORD *hdr_ptr = body - 1;
    ___UWORD hdr_a = ___CAST(___UWORD, hdr_ptr);
    ___UWORD still_a = ___CAST(___UWORD, body - ___STILL_BODY);
    int mature_may = 0;
    int still_may = 0;

    /* Address-only STW-frozen Dual Bloom pre-filter: rejects young nursery,
     * post-snapshot, and permanent pointers in 1 L1 load with zero radix walk
     * and zero *hdr_ptr dereference. */
    if (___vms->mem.major_mature_span_ != 0 &&
        (hdr_a - ___vms->mem.major_mature_lo_) < ___vms->mem.major_mature_span_)
      {
        uint64_t mh = ___conc_mature_bloom_hash (
          ___conc_mature_bloom_block (___CAST(uint64_t, hdr_a)));
        mature_may = ___conc_bloom_may_contain (
          ___vms->mem.major_mature_bloom_[___conc_bloom_word_idx (mh)],
          ___conc_bloom_mask (mh));
      }

    if (mature_may)
      {
        ___msection *sec = gc_radix_lookup_msection (___vms, hdr_ptr);

        if (sec != 0)
          {
            ___WORD *half_base;
            ___SIZE_TS off;

            if (sec->gc_gen != 1 || sec->major_mark_epoch != cur_epoch)
              {
                ___ps->mem.satb_seen_[seen_idx] = old_val;
                return;
              }

            half_base = sec->base + sec->active_offset;
            if (hdr_ptr < half_base)
              {
                ___ps->mem.satb_seen_[seen_idx] = old_val;
                return;
              }

            off = ___CAST(___SIZE_TS, hdr_ptr - half_base);
            if (off >= sec->major_snapshot_words)
              {
                ___ps->mem.satb_seen_[seen_idx] = old_val;
                return;
              }
            else
              {
                ___WORD *bits = section_major_mark_bits (sec);
                ___SIZE_TS widx = off / ___WORD_WIDTH;
                ___WORD mask = ___CAST(___WORD, 1) << (off % ___WORD_WIDTH);
                if ((___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &bits[widx])) & mask) != 0)
                  {
                    ___ps->mem.satb_seen_[seen_idx] = old_val;
                    return;
                  }
              }

            goto satb_buffer_obj;
          }
      }

    if (___vms->mem.major_still_span_ != 0 &&
        (still_a - ___vms->mem.major_still_lo_) < ___vms->mem.major_still_span_)
      {
        uint64_t sh = ___conc_still_bloom_hash (___CAST(uint64_t, still_a));
        still_may = ___conc_bloom_may_contain (
          ___vms->mem.major_still_bloom_[___conc_bloom_word_idx (sh)],
          ___conc_bloom_mask (sh));
      }

    if (!still_may)
      {
        ___ps->mem.satb_seen_[seen_idx] = old_val;
        return;
      }

    head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr));
    typ = ___HD_TYP(head);

    if (typ != ___STILL)
      {
        ___ps->mem.satb_seen_[seen_idx] = old_val;
        return;
      }

    {
      ___WORD *base = body - ___STILL_BODY;
      ___WORD m = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]));
      if ((m & 3) == ___STILL_YOUNG_CLEAN || (m & ___STILL_MAJOR_MARK_BIT) != 0)
        {
          ___ps->mem.satb_seen_[seen_idx] = old_val;
          return;
        }
    }
  }

 satb_buffer_obj:

  {
    ___WORD satb_i = ___WORD_LOAD_RELAXED(&___ps->mem.satb_idx_);
    if (satb_i >= ___GC_SATB_BUF_SIZE)
      {
        major_flush_satb_buf (___ps);
        satb_i = ___WORD_LOAD_RELAXED(&___ps->mem.satb_idx_);
      }

    if (satb_i < ___GC_SATB_BUF_SIZE)
      {
        ___ps->mem.satb_buf_[satb_i] = old_val;
        ___WORD_STORE_RELEASE(&___ps->mem.satb_idx_, satb_i + 1);
        ___ps->mem.satb_seen_[seen_idx] = old_val;
      }
    else
      ___WORD_STORE_RELEASE(&___ps->mem.satb_overflow_, 1);
  }
}


___EXP_FUNC(void,___gc_satb_barrier_range)
   ___P((___processor_state ___ps,
         ___WORD *start_ptr,
         ___SIZE_TS words),
        (___ps,
         start_ptr,
         words)
___processor_state ___ps;
___WORD *start_ptr;
___SIZE_TS words;)
{
  ___SIZE_TS i;

  if (___ps->mem.satb_active_ == 0)
    return;

  for (i = 0; i < words; i++)
    {
      ___SCMOBJ old_val =
        ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, start_ptr + i));
      if (___MEM_ALLOCATED(old_val))
        ___gc_satb_barrier_val (___ps, old_val);
    }
}


/*---------------------------------------------------------------------------*/

/* Generational write-barrier slow paths and mature in-place shrink. */

___EXP_FUNC(void,___gc_write_barrier_slow)
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___WORD *slot_ptr),
        (___ps,
         obj,
         slot_ptr)
___processor_state ___ps;
___SCMOBJ obj;
___WORD *slot_ptr;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);

  if (___MEM_ALLOCATED(obj))
    {
      ___WORD *body = ___BODY0(obj);
      ___WORD head = ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &body[-1]));
      int typ = ___HD_TYP(head);

      if (typ == ___MOVABLE0)
        {
          ___msection *sec = gc_radix_lookup_msection (___vms, slot_ptr);
          if (sec != 0 && sec->gc_gen == 0)
            {
              ___ps->mem.wb_young_lo_ = ___CAST(___UWORD, sec->base);
              ___ps->mem.wb_young_span_ = ___CAST(___UWORD, ___MSECTION_SIZE) * ___WS;
            }
          return;
        }

      if (typ == ___STILL)
        {
          ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
          gc_still_mark_dirty (___ps, body - ___STILL_BODY);
          return;
        }

      if (typ == ___PERM)
        return;

      if (typ == ___MOVABLE1)
        {
          ___msection *sec = gc_radix_lookup_msection (___vms, slot_ptr);
          if (sec == 0 && ___vms->mem.custom_msection_alloc_ == 0)
            sec = ___CAST(___msection*, ___CAST(___UWORD, slot_ptr) & ~___GC_MSECTION_ALIGN_MASK);
          ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
          if (sec != 0 && sec->gc_gen == 1)
            gc_card_mark_in_section (___ps, sec, slot_ptr);
          return;
        }
    }

  {
    ___msection *sec = gc_radix_lookup_msection (___vms, slot_ptr);
    if (sec != 0 && sec->gc_gen == 1)
      gc_card_mark_in_section (___ps, sec, slot_ptr);
  }
}


___EXP_FUNC(void,___gc_write_barrier_slow_val)
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___WORD *slot_ptr,
         ___SCMOBJ val),
        (___ps,
         obj,
         slot_ptr,
         val)
___processor_state ___ps;
___SCMOBJ obj;
___WORD *slot_ptr;
___SCMOBJ val;)
{
  if (!___MEM_ALLOCATED(val))
    return;

  {
    ___WORD *vbody = ___BODY0(val);
    ___WORD vhead = ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &vbody[-1]));
    int vtyp = ___HD_TYP(vhead);

    /* Only young targets (___MOVABLE0 or young ___STILL) need remembered-set entries. */
    if (vtyp == ___PERM || vtyp == ___MOVABLE1)
      return;

    if (vtyp == ___STILL)
      {
        ___WORD *vbase = vbody - ___STILL_BODY;
        if ((___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &vbase[___STILL_MARK])) & 3)
            != ___STILL_YOUNG_CLEAN)
          return;
      }
  }

  ___gc_write_barrier_slow (___ps, obj, slot_ptr);
}


___EXP_FUNC(void,___gc_write_barrier_range)
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___WORD *start_ptr,
         ___SIZE_TS words),
        (___ps,
         obj,
         start_ptr,
         words)
___processor_state ___ps;
___SCMOBJ obj;
___WORD *start_ptr;
___SIZE_TS words;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);

  if (words <= 0 || !___MEM_ALLOCATED(obj))
    return;

  {
    ___WORD *body = ___BODY0(obj);
    ___WORD head = ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &body[-1]));
    int typ = ___HD_TYP(head);

    if (typ == ___MOVABLE0 || typ == ___PERM)
      return;

    if (typ == ___STILL)
      {
        ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
        gc_still_mark_dirty (___ps, body - ___STILL_BODY);
        return;
      }

    if (typ == ___MOVABLE1)
      {
        ___msection *sec = gc_radix_lookup_msection (___vms, start_ptr);
        if (sec == 0 && ___vms->mem.custom_msection_alloc_ == 0)
          sec = ___CAST(___msection*, ___CAST(___UWORD, start_ptr) & ~___GC_MSECTION_ALIGN_MASK);
        ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
        if (sec != 0 && sec->gc_gen == 1)
          {
            ___WORD *p = start_ptr;
            ___WORD *last = start_ptr + words - 1;
            while (p < last)
              {
                gc_card_mark_in_section (___ps, sec, p);
                p += ___GC_CARD_WORDS;
              }
            gc_card_mark_in_section (___ps, sec, last);
          }
      }
  }
}


___EXP_FUNC(void,___gc_shrink_object_slow)
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___WORD *hdr_ptr,
         ___WORD new_head),
        (___ps,
         obj,
         hdr_ptr,
         new_head)
___processor_state ___ps;
___SCMOBJ obj;
___WORD *hdr_ptr;
___WORD new_head;)
{
  ___WORD old_head = ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, hdr_ptr));
  ___SIZE_TS old_words = ___HD_WORDS(old_head);
  ___SIZE_TS new_words = ___HD_WORDS(new_head);
  int typ = ___HD_TYP(old_head);
  int subtype = ___HD_SUBTYPE(old_head);

  (void)obj;

  /* Preserve dropped pointer tail slots for concurrent SATB marking before shrinking. */
  if (___ps->mem.satb_active_ != 0 &&
      ___subtype_has_scmobj_ptrs(subtype) &&
      new_words < old_words)
    ___gc_satb_barrier_range (___ps, hdr_ptr + 1 + new_words, old_words - new_words);

  if (typ == ___MOVABLE1 && new_words < old_words)
    {
      ___SIZE_TS tail_words = old_words - new_words;
      ___WORD *tail_hdr = hdr_ptr + 1 + new_words;
      ___WORD filler_head =
        ___MAKE_HD((tail_words - 1) << ___LWS, ___sU8VECTOR, ___MOVABLE1);
      ___msection *sec =
        gc_radix_lookup_msection (___VMSTATE_FROM_PSTATE(___ps), tail_hdr);

      /* Publish shrunk container header BEFORE writing the leaf filler header:
       * concurrent SATB markers acquire-load slots and re-check hdr_ptr on
       * non-msection words, so observing filler_head guarantees seeing new_head
       * and aborting before any dereference. STW Minor GC only runs at safepoints
       * after both stores complete. */
      ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, hdr_ptr), new_head);
      ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, tail_hdr), filler_head);
      if (sec != 0 && sec->gc_gen == 1)
        record_mature_obj_start (sec, tail_hdr);
      return;
    }
  else if (typ == ___MOVABLE0 && new_words < old_words)
    {
      /* Keep both active young nurseries (gc_gen == 0) and survivor sections
       * (gc_gen == 2) strictly linearly walkable for IM_SYNC2 root scanning. */
      ___SIZE_TS tail_words = old_words - new_words;
      ___WORD *tail_hdr = hdr_ptr + 1 + new_words;
      ___WORD filler_head =
        ___MAKE_HD((tail_words - 1) << ___LWS, ___sU8VECTOR, ___MOVABLE0);
      ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, hdr_ptr), new_head);
      ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, tail_hdr), filler_head);
      return;
    }

  ___WORD_STORE_RELAXED(___CAST(___VOLATILE ___WORD*, hdr_ptr), new_head);
}

/*---------------------------------------------------------------------------*/

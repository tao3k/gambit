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
  if (___U8_LOAD_RELAXED(&sec->card_bytes_clean) != 0 &&
      ___WORD_LOAD_ACQUIRE(&sec->card_dirty_any) == 0 &&
      ___gc_atomic_u64_load_relaxed(&sec->card_dirty_chunks) == 0)
    return;
  memset (___CAST(void*, sec->card_bytes), 0, ___GC_MSECTION_CARDS);
  ___gc_atomic_u64_store_release (&sec->card_dirty_chunks, 0);
  sec->minor_scan_chunks = 0;
  ___WORD_STORE_RELEASE(&sec->card_dirty_any, 0);
  ___U8_STORE_RELAXED(&sec->card_bytes_clean, 1);
}


___HIDDEN void gc_section_reset_card_starts
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
  unsigned short lo = sec->card_starts_hw_lo;
  unsigned short hi = sec->card_starts_hw_hi;
  if (lo < hi && hi <= ___GC_MSECTION_CARDS)
    memset (section_card_starts (sec) + lo,
            ___GC_CARD_NO_OBJ_START,
            ___CAST(size_t, hi - lo));
  sec->card_starts_hw_lo = ___GC_MSECTION_CARDS;
  sec->card_starts_hw_hi = 0;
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
  sec->active_offset = 0;
  sec->mature_words = 0;
  sec->mature_obj_words = 0;
  sec->minor_scan_words = 0;
  sec->major_snapshot_words = 0;
  gc_immix_reset_section_holes (sec);
  sec->card_dirty_any = 0;
  sec->major_mark_epoch = 0;
  sec->gc_gen = 0;
  ___U8_STORE_RELEASE(&sec->gc_role, 0);
  ___GC_SEC_FLAGS_STORE(sec, ___GC_SEC_VIRGIN_EMPTY);
  sec->gc_full_span = 0;
  sec->immix_has_shrunk = 0;
  sec->immix_swept_valid = 0;
  ___U8_STORE_RELEASE(&sec->major_sweep_state, 0);
  sec->minor_scan_dirty = 0;
  ___U8_STORE_RELEASE(&sec->weak_hinted, 0);
  sec->major_mark_bits_clean = 1;
  ___U8_STORE_RELEASE(&sec->hole_hinted, 0);
  ___U8_STORE_RELEASE(&sec->evac_hinted, 0);
  ___U8_STORE_RELEASE(&sec->evac_tracked, 0);
  ___U8_STORE_RELAXED(&sec->card_bytes_clean, is_fresh_os_zero ? 1 : 0);
  sec->surv_age = 0;
  sec->card_starts_hw_lo = 0;
  sec->card_starts_hw_hi = ___GC_MSECTION_CARDS;
  sec->evac_inbound_hinted = 0;
  sec->immix_sweep_shrink_gate = 0;
  ___gc_atomic_u64_store_relaxed (&sec->card_dirty_chunks, 0);
  sec->minor_scan_chunks = 0;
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
  ___WORD *half_base;
  ___SIZE_TS word_off;
  if (___U8_LOAD_ACQUIRE(&sec->gc_role) == 0) return;
  half_base = sec->base + sec->active_offset;
  word_off = ___CAST(___SIZE_TS, hdr_ptr - half_base);

  if (___EXPECT_TRUE(word_off < gc_section_cap_words (sec)))
    {
      ___UWORD a = ___CAST(___UWORD, hdr_ptr);
      ___SIZE_TS cidx = (a & ___GC_MSECTION_ALIGN_MASK) >> (___GC_CARD_SHIFT_WORDS + ___LWS);
      ___U8 in_card = ___CAST(___U8, (a >> ___LWS) & (___GC_CARD_WORDS - 1));
      ___U8 *starts = section_card_starts (sec);

      if (in_card < ___U8_LOAD_RELAXED(&starts[cidx]))
        {
          ___gc_u8_cas_min_relaxed (&starts[cidx], in_card);
          ___gc_u16_cas_min_relaxed (&sec->card_starts_hw_lo,
                                     ___CAST(unsigned short, cidx));
          ___gc_u16_cas_max_relaxed (&sec->card_starts_hw_hi,
                                     ___CAST(unsigned short, cidx + 1u));
        }
    }
}


___HIDDEN void gc_reset_wb_caches
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___ps->mem.wb_last_glo_slot_ = 0;
  if (___ps->mem.glo_retained_overflow_ != 0u)
    {
      ___gc_u32_store_release (&___ps->mem.gc_glo_hints_.count, 0u);
      ___gc_u32_store_release (&___ps->mem.gc_glo_hints_.overflow, 1u);
    }
  else
    {
      unsigned int gk;
      unsigned int gn = ___ps->mem.glo_retained_count_;
      for (gk = 0u; gk < gn; gk++)
        ___ps->mem.gc_glo_hints_.entries[gk] = ___ps->mem.glo_retained_[gk];
      ___gc_u32_store_release (&___ps->mem.gc_glo_hints_.count, gn);
      ___gc_u32_store_release (&___ps->mem.gc_glo_hints_.overflow, 0u);
    }
  ___ps->mem.glo_retained_count_ = 0u;
  ___ps->mem.glo_retained_overflow_ = 0u;

  if (___ps->mem.wb_tier_silent_ != 0)
    return;
  memset (___ps->mem.wb_young_sec_cache_, 0, sizeof (___ps->mem.wb_young_sec_cache_));
  memset (___ps->mem.wb_card_cache_, 0, sizeof (___ps->mem.wb_card_cache_));
  ___GC_CLEAR_WB_HOT_CARDS (___ps);
  ___ps->mem.wb_young_lo_ = 0;
  ___ps->mem.wb_young_span_ = 0;
  ___ps->mem.gc_card_hints_.count = 0;
  ___ps->mem.gc_card_hints_.overflow = 0;
  if (___U8_LOAD_ACQUIRE(&___ps->mem.still_retained_overflow_) != 0u)
    {
      ___ps->mem.gc_still_hints_.count = 0;
      ___gc_u32_store_release (&___ps->mem.gc_still_hints_.overflow, 1u);
    }
  else
    {
      ___ps->mem.gc_still_hints_.count = ___ps->mem.still_retained_count_;
      ___gc_u32_store_release (&___ps->mem.gc_still_hints_.overflow, 0u);
    }
  ___ps->mem.still_retained_count_ = 0u;
  ___U8_STORE_RELEASE(&___ps->mem.still_retained_overflow_, 0u);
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

  if (slot_ptr < half_base || slot_ptr >= half_base + gc_section_cap_words (sec))
    return;

  a = ___CAST(___UWORD, slot_ptr);
  cidx = (a & ___GC_MSECTION_ALIGN_MASK) >> (___GC_CARD_SHIFT_WORDS + ___LWS);
  ___gc_dirty_card_fast (sec, cidx);
  ___U8_STORE_RELAXED(&sec->card_bytes_clean, 0);
  gc_mark_section_dirty_vmstate (___VMSTATE_FROM_PSTATE(___ps), sec);
}


/*---------------------------------------------------------------------------*/

/* Non-allocating pre-store SATB deletion barriers. */

___HIDDEN void major_flush_satb_buf ___P((___processor_state ___ps), ());

static inline uint64_t major_still_bloom_load_relaxed
   ___P((___virtual_machine_state ___vms,
         unsigned int word_idx),
        (___vms,
         word_idx)
___virtual_machine_state ___vms;
unsigned int word_idx;)
{
  return ___CAST(uint64_t,
    ___gc_atomic_u64_load_relaxed (&___vms->mem.major_still_bloom_[word_idx]));
}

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
    ___BOOL have_head = 0;

    /* Address-only STW-frozen Dual Bloom pre-filter: rejects young nursery,
     * post-snapshot, and permanent pointers in 1 L1 load with zero radix walk
     * and zero *hdr_ptr dereference. */
    if (___vms->mem.major_mature_span_ != 0 &&
        (hdr_a - ___vms->mem.major_mature_lo_) < ___vms->mem.major_mature_span_)
      {
        uint64_t mh = ___conc_mature_bloom_hash (
          ___conc_mature_bloom_block (___CAST(uint64_t, hdr_a)));
        mature_may = ___conc_bloom_may_contain (
          ___CAST(uint64_t, ___gc_atomic_u64_load_relaxed (
            &___vms->mem.major_mature_bloom_[___conc_bloom_word_idx (mh)])),
          ___conc_bloom_mask (mh));
      }

    if (mature_may)
      {
        ___msection *sec = 0;

        if (___vms->mem.custom_msection_alloc_ == 0)
          {
            head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr));
            have_head = 1;
            if (___TESTTYPE(head, ___FORW))
              {
                ___ps->mem.satb_seen_[seen_idx] = old_val;
                return;
              }
            typ = ___HD_TYP(head);
            if (typ == ___MOVABLE1)
              sec = ___CAST(___msection*, hdr_a & ~___GC_MSECTION_ALIGN_MASK);
            else if (typ != ___STILL)
              {
                ___ps->mem.satb_seen_[seen_idx] = old_val;
                return;
              }
          }
        else
          {
            sec = gc_radix_lookup_msection (___vms, hdr_ptr);
          }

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

    if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_still_bloom_ready_) == 0)
      still_may = 1;
    else if (___vms->mem.major_still_span_ != 0 &&
        (still_a - ___vms->mem.major_still_lo_) < ___vms->mem.major_still_span_)
      {
        uint64_t sh = ___conc_still_bloom_hash (___CAST(uint64_t, still_a));
        still_may = ___conc_bloom_may_contain (
          major_still_bloom_load_relaxed (___vms, ___conc_bloom_word_idx (sh)),
          ___conc_bloom_mask (sh));
      }

    if (!still_may)
      {
        ___ps->mem.satb_seen_[seen_idx] = old_val;
        return;
      }

    if (!have_head)
      {
        head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr));
        typ = ___HD_TYP(head);
      }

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
  if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
    {
      if (start_ptr < ___ps->zero_gc_arena_base_ ||
          start_ptr >= ___ps->zero_gc_arena_end_ ||
          words > ___CAST(___SIZE_TS, ___ps->zero_gc_arena_end_ - start_ptr))
        ___EXT(___zero_gc_region_trap) (___ps, ___ZERO_GC_VIOLATION_WRITE_BARRIER);
      return;
    }
  if (___ps->mem.satb_active_ == 0)
    return;
  for (i = 0; i < words; i++)
    {
      ___SCMOBJ old_val =
        ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, start_ptr + i));
      if (___MEM_ALLOCATED(old_val))
        ___gc_satb_barrier_val (___ps, old_val);
    }
}


/*---------------------------------------------------------------------------*/

/* Generational write-barrier slow paths and mature in-place shrink. */

static void gc_write_barrier_slow_ex
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___WORD *slot_ptr,
         int mark_local_escaped),
        (___ps,
         obj,
         slot_ptr,
         mark_local_escaped)
___processor_state ___ps;
___SCMOBJ obj;
___WORD *slot_ptr;
int mark_local_escaped;)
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
              if (mark_local_escaped && sec != ___ps->mem.heap_msection_)
                ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
              ___ps->mem.wb_young_lo_ = ___CAST(___UWORD, sec->base);
              ___ps->mem.wb_young_span_ = ___CAST(___UWORD, ___MSECTION_SIZE) * ___WS;
            }
          else if (sec != 0 && sec->gc_gen == 2)
            {
              if (mark_local_escaped)
                ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
              gc_card_mark_in_section (___ps, sec, slot_ptr);
            }
          return;
        }

      if (typ == ___STILL)
        {
          if (mark_local_escaped)
            ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
          gc_still_mark_dirty_range (___ps, body, slot_ptr, 1);
          if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0))
            ___WORD_STORE_RELEASE(&___vms->mem.evac_inbound_still_dirty_, 1);
          return;
        }

      if (typ == ___PERM)
        return;

      if (typ == ___MOVABLE1)
        {
          ___msection *sec = gc_radix_lookup_msection (___vms, slot_ptr);
          if (sec == 0 && ___vms->mem.custom_msection_alloc_ == 0)
            sec = ___CAST(___msection*, ___CAST(___UWORD, slot_ptr) & ~___GC_MSECTION_ALIGN_MASK);
          if (mark_local_escaped > 1 ||
              (mark_local_escaped == 1 &&
               !(___WORD_LOAD_RELAXED(&___ps->mem.local_young_escaped_) == 0 &&
                 ___gc_is_core_private_slot (___ps, obj, slot_ptr))))
            ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
          if (sec != 0 && sec->gc_gen == 1)
            {
              gc_card_mark_in_section (___ps, sec, slot_ptr);
              if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0))
                gc_record_evac_inbound_vmstate (___vms, sec);
            }
          return;
        }
    }

  {
    ___msection *sec = gc_radix_lookup_msection (___vms, slot_ptr);
    if (sec != 0 && (sec->gc_gen == 1 || sec->gc_gen == 2))
      gc_card_mark_in_section (___ps, sec, slot_ptr);
  }
}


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
  gc_write_barrier_slow_ex (___ps, obj, slot_ptr, 1);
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

    /* Record mature -> EVAC_TRACKED inbound edges for zero-read-barrier MINOR_EVAC. */
    if (vtyp == ___MOVABLE1)
      {
        ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
        if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0 &&
                            ___vms->mem.custom_msection_alloc_ == 0))
          {
            ___msection *dsec = ___CAST(___msection*,
              ___CAST(___UWORD, vbody) & ~___GC_MSECTION_ALIGN_MASK);
            if (___EXPECT_FALSE(___U8_LOAD_ACQUIRE(&dsec->evac_tracked) != 0) &&
                ___MEM_ALLOCATED(obj))
              {
                ___WORD *ob = ___BODY0(obj);
                int otyp = ___HD_TYP(___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &ob[-1])));
                if (otyp == ___MOVABLE1)
                  {
                    ___msection *ssec = ___CAST(___msection*,
                      ___CAST(___UWORD, slot_ptr) & ~___GC_MSECTION_ALIGN_MASK);
                    if (ssec != dsec)
                      gc_record_evac_inbound_vmstate (___vms, ssec);
                  }
                else if (otyp == ___STILL)
                  ___WORD_STORE_RELEASE(&___vms->mem.evac_inbound_still_dirty_, 1);
              }
          }
        return;
      }

    /* Only young targets (___MOVABLE0 or young ___STILL) need generational card entries. */
    if (vtyp == ___PERM)
      return;

    if (vtyp == ___STILL)
      {
        ___WORD *vbase = vbody - ___STILL_BODY;
        if ((___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &vbase[___STILL_MARK])) & 3)
            != ___STILL_YOUNG_CLEAN)
          return;
        /* A leaf young still never moves and holds zero nursery pointers: dirty
         * the mature card/still for Minor promotion WITHOUT tainting
         * local_young_escaped_! */
        if (!___subtype_has_scmobj_ptrs(___HD_SUBTYPE(vhead)))
          {
            gc_write_barrier_slow_ex (___ps, obj, slot_ptr, 0);
            return;
          }
        gc_write_barrier_slow_ex (___ps, obj, slot_ptr, 2);
        return;
      }
  }

  gc_write_barrier_slow_ex (___ps, obj, slot_ptr, 1);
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

  if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
    {
      if (start_ptr < ___ps->zero_gc_arena_base_ ||
          start_ptr >= ___ps->zero_gc_arena_end_ ||
          words > ___CAST(___SIZE_TS, ___ps->zero_gc_arena_end_ - start_ptr))
        ___EXT(___zero_gc_region_trap) (___ps, ___ZERO_GC_VIOLATION_WRITE_BARRIER);
      return;
    }

  if (words <= 0 || !___MEM_ALLOCATED(obj))
    return;

  if (___ps->mem.alloc_msection_base_ == 0 ||
      (___CAST(___UWORD, obj) & ~___GC_MSECTION_ALIGN_MASK) != ___ps->mem.alloc_msection_base_)
    ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);

  {
    ___WORD *body = ___BODY0(obj);
    ___WORD head = ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &body[-1]));
    int typ = ___HD_TYP(head);

    if (typ == ___PERM)
      return;

    if (typ == ___MOVABLE0)
      {
        ___msection *sec = gc_radix_lookup_msection (___vms, start_ptr);
        if (sec == 0 && ___vms->mem.custom_msection_alloc_ == 0)
          sec = ___CAST(___msection*, ___CAST(___UWORD, start_ptr) & ~___GC_MSECTION_ALIGN_MASK);
        if (sec != 0 && sec->gc_gen == 2)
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
        return;
      }

    if (typ == ___STILL)
      {
        gc_still_mark_dirty_range (___ps, body, start_ptr, words);
        if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0))
          ___WORD_STORE_RELEASE(&___vms->mem.evac_inbound_still_dirty_, 1);
        return;
      }

    if (typ == ___MOVABLE1)
      {
        ___msection *sec = gc_radix_lookup_msection (___vms, start_ptr);
        if (sec == 0 && ___vms->mem.custom_msection_alloc_ == 0)
          sec = ___CAST(___msection*, ___CAST(___UWORD, start_ptr) & ~___GC_MSECTION_ALIGN_MASK);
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
            if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0))
              gc_record_evac_inbound_vmstate (___vms, sec);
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
  int new_subtype = ___HD_SUBTYPE(new_head);
  ___BOOL subtype_changed = (new_subtype != subtype);

  (void)obj;

  /* Zero-GC enclave isolation: reject any shrink or subtype mutation targeting
   * an external managed object (leaf or pointer, same-word or smaller-word),
   * while keeping scratch hot_arena shrinks linearly walkable without touching
   * outer vmstate. */
  if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
    {
      if (hdr_ptr < ___ps->zero_gc_arena_base_ ||
          hdr_ptr >= ___ps->zero_gc_arena_end_ ||
          (1 + old_words) > ___CAST(___SIZE_TS, ___ps->zero_gc_arena_end_ - hdr_ptr))
        ___EXT(___zero_gc_region_trap) (___ps, ___ZERO_GC_VIOLATION_WRITE_BARRIER);
      if (new_words < old_words)
        {
          ___SIZE_TS tail_words = old_words - new_words;
          ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, hdr_ptr), new_head);
          ___WORD_STORE_RELEASE(
            ___CAST(___VOLATILE ___WORD*, hdr_ptr + 1 + new_words),
            ___MAKE_HD((tail_words - 1) << ___LWS, ___sU8VECTOR, ___MOVABLE0));
        }
      else
        ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, hdr_ptr), new_head);
      return;
    }

  /* Preserve dropped pointer slots for concurrent SATB marking BEFORE shrinking
   * or changing subtype away from pointer-bearing (or into weak). */
  if (___ps->mem.satb_active_ != 0 && ___subtype_has_scmobj_ptrs(subtype))
    {
      if (subtype_changed &&
          (!___subtype_has_scmobj_ptrs(new_subtype) || new_subtype == ___sWEAK))
        ___gc_satb_barrier_range (___ps, hdr_ptr + 1, old_words);
      else if (new_words < old_words)
        ___gc_satb_barrier_range (___ps, hdr_ptr + 1 + new_words, old_words - new_words);
    }

  if (typ == ___MOVABLE1 && new_words < old_words)
    {
      ___SIZE_TS tail_words = old_words - new_words;
      ___WORD *tail_hdr = hdr_ptr + 1 + new_words;
      ___WORD filler_head =
        ___MAKE_HD((tail_words - 1) << ___LWS, ___sU8VECTOR, ___MOVABLE1);
      ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
      ___msection *sec = gc_radix_lookup_msection (___vms, tail_hdr);
      ___BOOL gate_pinned = 0;

      /* Synchronize against Zero-STW concurrent Immix sweep (major_sweep_nm) on
       * `sec`: pin +2 while bit 0 (SWEEPING) is clear so the concurrent linear
       * walker never observes `new_head` before `filler_head` lands and never
       * clobbers `card_starts[]` or `immix_has_shrunk`. */
#ifndef ___SINGLE_THREADED_VMS
      if (sec != 0 && sec->gc_gen == 1)
        {
          for (;;)
            {
              ___WORD g = ___WORD_LOAD_ACQUIRE(&sec->immix_sweep_shrink_gate);
              if ((g & 1) != 0)
                {
                  ___CPU_RELAX();
                  continue;
                }
              if (___WORD_CAS_ACQUIRE(&sec->immix_sweep_shrink_gate, g, g + 2))
                {
                  gate_pinned = 1;
                  break;
                }
            }
        }
#endif

      /* Publish shrunk container header BEFORE writing the leaf filler header:
       * concurrent SATB markers acquire-load slots and re-check hdr_ptr on
       * non-msection words, stopping strictly at `cur_words` while continuing
       * to trace the surviving prefix `[0 .. cur_words)`. */
      ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, hdr_ptr), new_head);
      ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, tail_hdr), filler_head);
      if (sec != 0 && sec->gc_gen == 1)
        {
          ___U8_STORE_RELEASE(&sec->immix_has_shrunk, 1);
          record_mature_obj_start (sec, tail_hdr);
        }
#ifndef ___SINGLE_THREADED_VMS
      if (gate_pinned)
        ___WORD_FETCH_ADD_RELEASE(&sec->immix_sweep_shrink_gate, -2);
#else
      (void)gate_pinned;
#endif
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
      ___msection *sec =
        gc_radix_lookup_msection (___VMSTATE_FROM_PSTATE(___ps), tail_hdr);
      ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, hdr_ptr), new_head);
      ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, tail_hdr), filler_head);
      if (sec != 0 && sec->gc_gen == 2)
        record_mature_obj_start (sec, tail_hdr);
      return;
    }

  ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, hdr_ptr), new_head);

  if (subtype_changed)
    {
      ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
      ___BOOL became_weak = (new_subtype == ___sWEAK && subtype != ___sWEAK);
      ___BOOL became_ptrs = (___subtype_has_scmobj_ptrs(new_subtype) &&
                             !___subtype_has_scmobj_ptrs(subtype));
      if (new_subtype == ___sWEAK)
        ___ps->mem.young_weak_alloc_ = 1;
      if (typ == ___MOVABLE1)
        {
          ___msection *sec = gc_radix_lookup_msection (___vms, hdr_ptr);
          if (sec != 0 && sec->gc_gen == 1)
            {
              if (became_ptrs)
                ___GC_SEC_FLAGS_SET(sec, ___GC_SEC_HAS_PTRS);
              if (became_weak)
                gc_mark_section_has_weak_vmstate (___vms, sec);
              if (became_ptrs || became_weak || !___subtype_has_scmobj_ptrs(new_subtype))
                ___U8_STORE_RELEASE(&sec->immix_has_shrunk, 1);
            }
        }
      else if (typ == ___STILL)
        {
          if (became_ptrs)
            ___WORD_FETCH_ADD_RELEASE(&___ps->mem.still_ptr_count_, 1);
          if (became_weak)
            ___WORD_FETCH_ADD_RELEASE(&___ps->mem.still_weak_count_, 1);
        }
    }
}


/*---------------------------------------------------------------------------*/

/* Single-frame exported runtime write-barrier traps: eliminates
 * per-TU static duplication, extra function-pointer ABI args, and nested
 * noinline trap frames while updating ps->mem.wb_hot_card_ on settled
 * non-SATB, non-evac-tracked cards. */

static inline void gc_wb_maybe_cache_hot_card
   ___P((___processor_state ___ps,
         ___UWORD card),
        (___ps,
         card)
___processor_state ___ps;
___UWORD card;)
{
  if (card != 0 &&
      ___ps->mem.satb_active_ == 0 &&
      ___WORD_LOAD_RELAXED(&___ps->mem.local_young_escaped_) != 0 &&
      ___GC_ATOMIC_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.evac_tracked_state_) == 0)
    ___ps->mem.wb_hot_cards_[___GC_WB_HOT_CARD_IDX(card)] = card;
}


static inline void gc_satb_slot_direct
   ___P((___processor_state ___ps, ___WORD *slot_ptr, ___SCMOBJ new_val),
        (___ps, slot_ptr, new_val)
___processor_state ___ps; ___WORD *slot_ptr; ___SCMOBJ new_val;)
{
  if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
    {
      if (slot_ptr < ___ps->zero_gc_arena_base_ || slot_ptr >= ___ps->zero_gc_arena_end_)
        ___gc_satb_barrier_val (___ps, new_val);
      return;
    }
  {
    ___SCMOBJ old_val = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, slot_ptr));
    int mode = ___ps->mem.satb_active_;
    if (mode == 1 && old_val == new_val)
      return;
    if (___MEM_ALLOCATED(old_val))
      {
        ___UWORD ov_base = ___CAST(___UWORD, old_val) & ~___GC_MSECTION_ALIGN_MASK;
        if (___EXPECT_FALSE(ov_base != ___ps->mem.alloc_msection_base_))
          {
            ___UWORD sidx = (ov_base >> (___LWS + 17)) & (___GC_WB_YOUNG_SEC_CACHE_SIZE - 1);
            if (___EXPECT_FALSE(ov_base == 0 || ___ps->mem.wb_young_sec_cache_[sidx] != ov_base))
              ___gc_satb_barrier_val (___ps, old_val);
          }
      }
    if (___EXPECT_FALSE(mode > 1) && ___MEM_ALLOCATED(new_val))
      {
        ___UWORD nv_base = ___CAST(___UWORD, new_val) & ~___GC_MSECTION_ALIGN_MASK;
        if (___EXPECT_FALSE(nv_base != ___ps->mem.alloc_msection_base_))
          {
            ___UWORD sidx = (nv_base >> (___LWS + 17)) & (___GC_WB_YOUNG_SEC_CACHE_SIZE - 1);
            if (___EXPECT_FALSE(nv_base == 0 || ___ps->mem.wb_young_sec_cache_[sidx] != nv_base))
              ___gc_satb_barrier_val (___ps, new_val);
          }
      }
  }
}

___EXP_FUNC(void,___gc_satb_imm_trap)
   ___P((___processor_state ___ps, ___WORD *slot_ptr), (___ps, slot_ptr)
___processor_state ___ps; ___WORD *slot_ptr;)
{
  if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0))
    gc_satb_slot_direct (___ps, slot_ptr, ___FIX(0));
}

___HIDDEN void gc_wb_note_sticky_mature_card
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___WORD *slot_ptr,
         ___UWORD card,
         ___UWORD cidx,
         ___BOOL already_dirtied),
        ());

static inline void gc_wb_gen_cached_inline
   ___P((___processor_state ___ps, ___SCMOBJ obj, ___WORD *slot_ptr, ___SCMOBJ val),
        (___ps, obj, slot_ptr, val)
___processor_state ___ps; ___SCMOBJ obj; ___WORD *slot_ptr; ___SCMOBJ val;)
{
  ___UWORD a = ___CAST(___UWORD, slot_ptr);
  ___UWORD sec = a & ~___GC_MSECTION_ALIGN_MASK;
  ___UWORD card = a & ~___CAST(___UWORD, (___GC_CARD_WORDS * ___WS) - 1);
  ___UWORD cidx = ___GC_WB_CARD_CACHE_IDX(a);
  ___UWORD sidx;

  if (___EXPECT_TRUE(sec != 0 && sec == ___ps->mem.alloc_msection_base_))
    return;
  sidx = (sec >> (___LWS + 17)) & (___GC_WB_YOUNG_SEC_CACHE_SIZE - 1);
  if (___EXPECT_TRUE(___ps->mem.wb_young_sec_cache_[sidx] == sec))
    { gc_wb_maybe_cache_hot_card (___ps, card); return; }
  if (___EXPECT_TRUE(___ps->mem.wb_card_cache_[cidx] == card &&
                     ___GC_ATOMIC_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.evac_tracked_state_) == 0))
    { gc_wb_maybe_cache_hot_card (___ps, card); return; }
  ___gc_gen_barrier_cold (___ps, obj, slot_ptr, val, ___gc_write_barrier_slow_val);
  if (___ps->mem.wb_card_cache_[cidx] == card)
    {
      gc_wb_maybe_cache_hot_card (___ps, card);
      gc_wb_note_sticky_mature_card (___ps, obj, slot_ptr, card, cidx, 1);
    }
  else
    {
      if (___ps->mem.wb_young_sec_cache_[sidx] == sec)
        gc_wb_maybe_cache_hot_card (___ps, card);
      gc_wb_note_sticky_mature_card (___ps, obj, slot_ptr, card, cidx, 0);
    }
}

___EXP_FUNC(void,___gc_store_barrier_trap)
   ___P((___processor_state ___ps, ___SCMOBJ obj, ___WORD *slot_ptr, ___SCMOBJ val),
        (___ps, obj, slot_ptr, val)
___processor_state ___ps; ___SCMOBJ obj; ___WORD *slot_ptr; ___SCMOBJ val;)
{
  if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0))
    {
      if (___EXPECT_FALSE(___MEM_ALLOCATED(obj) && ___HD_SUBTYPE(___HEADER(obj)) == ___sWEAK))
        ___ps->mem.young_weak_alloc_ = 1;
      gc_satb_slot_direct (___ps, slot_ptr, val);
      if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
        return;
    }
  gc_wb_gen_cached_inline (___ps, obj, slot_ptr, val);
}

___EXP_FUNC(void,___gc_always_barrier_trap)
   ___P((___processor_state ___ps, ___SCMOBJ obj, ___WORD *slot_ptr, ___SCMOBJ val),
        (___ps, obj, slot_ptr, val)
___processor_state ___ps; ___SCMOBJ obj; ___WORD *slot_ptr; ___SCMOBJ val;)
{
  ___UWORD a = ___CAST(___UWORD, slot_ptr);
  ___UWORD sec = a & ~___GC_MSECTION_ALIGN_MASK;
  ___UWORD card = a & ~___CAST(___UWORD, (___GC_CARD_WORDS * ___WS) - 1);
  ___UWORD cidx = ___GC_WB_CARD_CACHE_IDX(a);
  ___UWORD sidx;

  if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0))
    {
      if (___EXPECT_FALSE(___MEM_ALLOCATED(obj) && ___HD_SUBTYPE(___HEADER(obj)) == ___sWEAK))
        ___ps->mem.young_weak_alloc_ = 1;
      gc_satb_slot_direct (___ps, slot_ptr, val);
      if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
        return;
    }
  if (___EXPECT_TRUE(sec != 0 && sec == ___ps->mem.alloc_msection_base_))
    return;
  sidx = (sec >> (___LWS + 17)) & (___GC_WB_YOUNG_SEC_CACHE_SIZE - 1);
  if (___EXPECT_TRUE(___ps->mem.wb_young_sec_cache_[sidx] == sec))
    { gc_wb_maybe_cache_hot_card (___ps, card); return; }
  if (___EXPECT_TRUE(___ps->mem.wb_card_cache_[cidx] == card &&
                     ___GC_ATOMIC_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.evac_tracked_state_) == 0))
    { gc_wb_maybe_cache_hot_card (___ps, card); return; }
  ___gc_always_barrier_cold (___ps, obj, slot_ptr, ___gc_write_barrier_slow);
  if (___ps->mem.wb_card_cache_[cidx] == card ||
      ___ps->mem.wb_young_sec_cache_[sidx] == sec)
    gc_wb_maybe_cache_hot_card (___ps, card);
}

___EXP_FUNC(void,___gc_store_same3_trap)
   ___P((___processor_state ___ps, ___SCMOBJ obj, ___WORD *s1, ___WORD *s2, ___WORD *s3, ___SCMOBJ val),
        (___ps, obj, s1, s2, s3, val)
___processor_state ___ps; ___SCMOBJ obj; ___WORD *s1; ___WORD *s2; ___WORD *s3; ___SCMOBJ val;)
{
  if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0))
    {
      gc_satb_slot_direct (___ps, s1, val);
      gc_satb_slot_direct (___ps, s2, val);
      gc_satb_slot_direct (___ps, s3, val);
      if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
        return;
    }
  if (___MEM_ALLOCATED(val))
    {
      gc_wb_gen_cached_inline (___ps, obj, s1, val);
      if (___EXPECT_FALSE(((___CAST(___UWORD, s1) ^ ___CAST(___UWORD, s3)) >> (___GC_CARD_SHIFT_WORDS + ___LWS)) != 0))
        gc_wb_gen_cached_inline (___ps, obj, s3, val);
    }
}
/*---------------------------------------------------------------------------*/

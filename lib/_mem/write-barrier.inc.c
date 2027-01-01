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
  if (sec->card_bytes_clean != 0 &&
      ___WORD_LOAD_ACQUIRE(&sec->card_dirty_any) == 0)
    return;
  memset (___CAST(void*, sec->card_bytes), 0, ___GC_MSECTION_CARDS);
  ___WORD_STORE_RELEASE(&sec->card_dirty_any, 0);
  sec->card_bytes_clean = 1;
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
  sec->gc_role = 0;
  sec->gc_flags = ___GC_SEC_VIRGIN_EMPTY;
  sec->gc_full_span = 0;
  sec->immix_has_shrunk = 0;
  sec->immix_swept_valid = 0;
  sec->major_sweep_state = 0;
  sec->minor_scan_dirty = 0;
  sec->weak_hinted = 0;
  sec->major_mark_bits_clean = 1;
  sec->hole_hinted = 0;
  sec->evac_hinted = 0;
  sec->evac_tracked = 0;
  sec->card_bytes_clean = is_fresh_os_zero ? 1 : 0;
  sec->surv_age = 0;
  sec->card_starts_hw_lo = 0;
  sec->card_starts_hw_hi = ___GC_MSECTION_CARDS;
  sec->evac_inbound_hinted = 0;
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
  if (sec->gc_role == 0) return;
  half_base = sec->base + sec->active_offset;
  word_off = ___CAST(___SIZE_TS, hdr_ptr - half_base);

  if (___EXPECT_TRUE(word_off < gc_section_cap_words (sec)))
    {
      ___UWORD a = ___CAST(___UWORD, hdr_ptr);
      ___SIZE_TS cidx = (a & ___GC_MSECTION_ALIGN_MASK) >> (___GC_CARD_SHIFT_WORDS + ___LWS);
      ___U8 in_card = ___CAST(___U8, (a >> ___LWS) & (___GC_CARD_WORDS - 1));
      ___U8 *starts = section_card_starts (sec);

      if (starts[cidx] == ___GC_CARD_NO_OBJ_START || in_card < starts[cidx])
        {
          starts[cidx] = in_card;
          if (cidx < sec->card_starts_hw_lo)
            sec->card_starts_hw_lo = ___CAST(unsigned short, cidx);
          if (cidx + 1u > sec->card_starts_hw_hi)
            sec->card_starts_hw_hi = ___CAST(unsigned short, cidx + 1u);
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
      ___ps->mem.gc_glo_hints_.count = 0u;
      ___ps->mem.gc_glo_hints_.overflow = 1u;
    }
  else
    {
      unsigned int gk;
      unsigned int gn = ___ps->mem.glo_retained_count_;
      for (gk = 0u; gk < gn; gk++)
        ___ps->mem.gc_glo_hints_.entries[gk] = ___ps->mem.glo_retained_[gk];
      ___ps->mem.gc_glo_hints_.count = gn;
      ___ps->mem.gc_glo_hints_.overflow = 0u;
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
  if (___ps->mem.gc_still_hints_.overflow != 0 ||
      ___ps->mem.still_retained_overflow_ != 0)
    {
      ___ps->mem.gc_still_hints_.count = 0;
      ___ps->mem.gc_still_hints_.overflow = 1u;
    }
  else
    {
      ___ps->mem.gc_still_hints_.count = ___ps->mem.still_retained_count_;
      ___ps->mem.gc_still_hints_.overflow = 0;
    }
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
  cp = &sec->card_bytes[cidx];

  if (___U8_LOAD_RELAXED(cp) == 0)
    ___U8_STORE_RELEASE(cp, 1);
  sec->card_bytes_clean = 0;
  gc_mark_section_dirty_vmstate (___VMSTATE_FROM_PSTATE(___ps), sec);
}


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


/*---------------------------------------------------------------------------*/

/* Generational write-barrier slow paths and mature in-place shrink. */

static void gc_write_barrier_slow_ex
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
          else if (sec != 0 && sec->gc_gen == 2)
            {
              gc_card_mark_in_section (___ps, sec, slot_ptr);
            }
          return;
        }

      if (typ == ___STILL)
        {
          ___WORD *sbase = body - ___STILL_BODY;
          gc_still_mark_dirty_range (___ps, body, slot_ptr, 1);
          if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0))
            ___WORD_STORE_RELEASE(&___vms->mem.evac_inbound_still_dirty_, 1);
          else if ((sbase[___STILL_MARK] & (3 | ___STILL_DIRTY_CARDS)) !=
                   (___STILL_MATURE_DIRTY | ___STILL_DIRTY_CARDS) &&
                   (sbase[___STILL_MARK] & 3) != ___STILL_MATURE_CLEAN)
            ___ps->mem.wb_hot_still_obj_ = obj;
          return;
        }

      if (typ == ___PERM)
        return;

      if (typ == ___MOVABLE1)
        {
          ___msection *sec = gc_radix_lookup_msection (___vms, slot_ptr);
          if (sec == 0 && ___vms->mem.custom_msection_alloc_ == 0)
            sec = ___CAST(___msection*, ___CAST(___UWORD, slot_ptr) & ~___GC_MSECTION_ALIGN_MASK);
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
  gc_write_barrier_slow_ex (___ps, obj, slot_ptr);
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
  if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
    {
      if (slot_ptr < ___ps->zero_gc_arena_base_ || slot_ptr >= ___ps->zero_gc_arena_end_)
        ___EXT(___zero_gc_region_trap) (___ps, ___ZERO_GC_VIOLATION_WRITE_BARRIER);
      return;
    }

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
      }
  }

  gc_write_barrier_slow_ex (___ps, obj, slot_ptr);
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

  if (typ == ___MOVABLE1 && new_words < old_words)
    {
      ___SIZE_TS tail_words = old_words - new_words;
      ___WORD *tail_hdr = hdr_ptr + 1 + new_words;
      ___WORD filler_head =
        ___MAKE_HD((tail_words - 1) << ___LWS, ___sU8VECTOR, ___MOVABLE1);
      ___msection *sec =
        gc_radix_lookup_msection (___VMSTATE_FROM_PSTATE(___ps), tail_hdr);

      ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, hdr_ptr), new_head);
      ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, tail_hdr), filler_head);
      if (sec != 0 && sec->gc_gen == 1)
        {
          sec->immix_has_shrunk = 1;
          record_mature_obj_start (sec, tail_hdr);
        }
      return;
    }
  else if (typ == ___MOVABLE0 && new_words < old_words)
    {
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
                sec->gc_flags |= ___GC_SEC_HAS_PTRS;
              if (became_weak)
                gc_mark_section_has_weak_vmstate (___vms, sec);
              if (became_ptrs || became_weak || !___subtype_has_scmobj_ptrs(new_subtype))
                sec->immix_has_shrunk = 1;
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

/* Single-frame exported runtime write-barrier traps */

static inline void gc_wb_maybe_cache_hot_card
   ___P((___processor_state ___ps,
         ___UWORD card),
        (___ps,
         card)
___processor_state ___ps;
___UWORD card;)
{
  if (card != 0 &&
      ___GC_ATOMIC_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.evac_tracked_state_) == 0)
    ___ps->mem.wb_hot_cards_[___GC_WB_HOT_CARD_IDX(card)] = card;
}

___HIDDEN void gc_wb_note_sticky_mature_card
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___WORD *slot_ptr,
         ___UWORD card,
         ___UWORD cidx,
         ___BOOL already_dirtied),
        ());

static inline void gc_wb_up_populate_fast_caches
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___UWORD a,
         ___UWORD sec,
         ___UWORD sidx,
         ___UWORD card,
         ___UWORD cidx),
        (___ps, obj, a, sec, sidx, card, cidx)
___processor_state ___ps;
___SCMOBJ obj;
___UWORD a;
___UWORD sec;
___UWORD sidx;
___UWORD card;
___UWORD cidx;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___WORD *ob;
  int ot;

  if (!___MEM_ALLOCATED(obj) || ___vms->mem.custom_msection_alloc_ != 0)
    return;

  ob = ___BODY0(obj);
  ot = ___HD_TYP(ob[-1]);
  if (ot == ___MOVABLE0)
    {
      if (___ps->mem.alloc_msection_base_ != 0 && sec != 0)
        {
          ___msection *msec = ___CAST(___msection*, sec);
          if (msec->gc_gen == 0)
            ___ps->mem.wb_young_sec_cache_[sidx] = sec;
          else if (msec->gc_gen == 2)
            {
              ___SIZE_TS off = (a & ___GC_MSECTION_ALIGN_MASK) >> (___GC_CARD_SHIFT_WORDS + ___LWS);
              if (msec->card_bytes[off] != 0 && msec->card_dirty_any != 0)
                ___ps->mem.wb_card_cache_[cidx] = card;
            }
        }
    }
  else if (ot == ___PERM &&
           (obj == ___PROCESSOR_SCMOBJ(___ps) ||
            obj == ___VM_SCMOBJ(___vms)))
    ___ps->mem.wb_card_cache_[cidx] = card;
  else if (ot == ___MOVABLE1 && sec != 0)
    {
      ___msection *msec = ___CAST(___msection*, sec);
      ___SIZE_TS off = (a & ___GC_MSECTION_ALIGN_MASK) >> (___GC_CARD_SHIFT_WORDS + ___LWS);
      if (msec->gc_gen == 1 && msec->card_bytes[off] != 0 && msec->card_dirty_any != 0)
        ___ps->mem.wb_card_cache_[cidx] = card;
    }
  else if (ot == ___STILL)
    {
      ___WORD mark = (ob - ___STILL_BODY)[___STILL_MARK];
      if ((mark & 3) != ___STILL_MATURE_CLEAN &&
          (mark & ___STILL_DIRTY_CARDS) == 0 &&
          ___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) == 0)
        ___ps->mem.wb_hot_still_obj_ = obj;
    }
}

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
  ___gc_write_barrier_slow_val (___ps, obj, slot_ptr, val);
  gc_wb_up_populate_fast_caches (___ps, obj, a, sec, sidx, card, cidx);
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
  if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
    {
      if (slot_ptr < ___ps->zero_gc_arena_base_ || slot_ptr >= ___ps->zero_gc_arena_end_)
        ___EXT(___zero_gc_region_trap) (___ps, ___ZERO_GC_VIOLATION_WRITE_BARRIER);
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

  (void)val;
  if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
    {
      if (slot_ptr < ___ps->zero_gc_arena_base_ || slot_ptr >= ___ps->zero_gc_arena_end_)
        ___EXT(___zero_gc_region_trap) (___ps, ___ZERO_GC_VIOLATION_WRITE_BARRIER);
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
  ___gc_write_barrier_slow (___ps, obj, slot_ptr);
  gc_wb_up_populate_fast_caches (___ps, obj, a, sec, sidx, card, cidx);
  if (___ps->mem.wb_card_cache_[cidx] == card ||
      ___ps->mem.wb_young_sec_cache_[sidx] == sec)
    gc_wb_maybe_cache_hot_card (___ps, card);
}

___EXP_FUNC(void,___gc_store_same3_trap)
   ___P((___processor_state ___ps, ___SCMOBJ obj, ___WORD *s1, ___WORD *s2, ___WORD *s3, ___SCMOBJ val),
        (___ps, obj, s1, s2, s3, val)
___processor_state ___ps; ___SCMOBJ obj; ___WORD *s1; ___WORD *s2; ___WORD *s3; ___SCMOBJ val;)
{
  (void)s2;
  if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
    {
      if (s1 < ___ps->zero_gc_arena_base_ || s1 >= ___ps->zero_gc_arena_end_ ||
          s2 < ___ps->zero_gc_arena_base_ || s2 >= ___ps->zero_gc_arena_end_ ||
          s3 < ___ps->zero_gc_arena_base_ || s3 >= ___ps->zero_gc_arena_end_)
        ___EXT(___zero_gc_region_trap) (___ps, ___ZERO_GC_VIOLATION_WRITE_BARRIER);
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

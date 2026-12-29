/*---------------------------------------------------------------------------*/

/*
 * Unified pre-store write barrier, 64-word generational card table,
 * mature object-start table, mature in-place shrink, and SATB buffer support.
 */

#ifdef ___GC_SCHED_PAGE_COUNT
/* One stop-the-world VM. Clear only after all matching pages were visited. */
___U8 ___gc_scheduler_pages[___GC_SCHED_PAGE_COUNT];
#endif

/* Refresh before running the mutator. The scheduler page shortcut has
 * no SATB pre-write and cannot track incoming evacuation references.
 * Reject incompatible modes here even when heap verification is off. */
static inline void gc_sync_mutator_barrier (___processor_state ps)
{
  ___GC_SYNC_WB_FLAGS (ps);
#ifdef ___GC_SCHED_PAGE_COUNT
  if (ps->mem.wb_skip_types_ == 0)
    {
      fprintf (stderr, "Incompatible GC mode for scheduler page barrier\n");
      abort ();
    }
#endif
}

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
#ifdef ___GC_SCHED_PAGE_COUNT
  memset (___gc_scheduler_pages, 0, ___GC_SCHED_PAGE_COUNT);
#endif
  if (___ps->mem.wb_tier_silent_ != 0)
    return;
  memset (___ps->mem.wb_young_sec_cache_, 0, sizeof (___ps->mem.wb_young_sec_cache_));
  memset (___ps->mem.wb_card_cache_, 0, sizeof (___ps->mem.wb_card_cache_));
  ___GC_CLEAR_WB_HOT_CARDS (___ps);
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

  if (slot_ptr < half_base || slot_ptr >= half_base + gc_section_cap_words (sec))
    return;

  a = ___CAST(___UWORD, slot_ptr);
  cidx = (a & ___GC_MSECTION_ALIGN_MASK) >> (___GC_CARD_SHIFT_WORDS + ___LWS);
  cp = &sec->card_bytes[cidx];

  if (___U8_LOAD_RELAXED(cp) == 0)
    ___U8_STORE_RELEASE(cp, 1);
  gc_mark_section_dirty_vmstate (___VMSTATE_FROM_PSTATE(___ps), sec);
}


/* Keep one bit per address-aligned card on large still vectors. Allow
 * a partial card at the start. Index backwards from the allocation end
 * so shrinking a vector never moves its bitmap or changes card numbers. */
#define GC_STILL_VECTOR_MIN_WORDS 1024
/* The low four bits are flags. Count distinct cards above them until
 * one eighth of the vector is dirty, then use the whole-object cache. */
#define GC_STILL_CARD_UNIT 16
#define GC_STILL_BITMAP_BITS (___GC_CARD_WORDS * ___WORD_WIDTH)

static inline ___SIZE_TS gc_still_bitmap_words (___SIZE_TS words)
{
  return (words + ___GC_CARD_WORDS - 1 + GC_STILL_BITMAP_BITS - 1)
         / GC_STILL_BITMAP_BITS;
}

static inline ___SIZE_TS gc_still_card_offset (___WORD *body)
{
  return (___CAST(___UWORD, body) >> ___LWS) & (___GC_CARD_WORDS - 1);
}

static inline ___UWORD *gc_still_bitmap_end (___WORD *base)
{
  return ___CAST(___UWORD*, base + base[___STILL_LENGTH]);
}

static void gc_still_mark_dirty (___processor_state ps, ___WORD *body,
                                 ___WORD *start, ___SIZE_TS count)
{
  ___WORD *base = body - ___STILL_BODY;
  ___WORD mark = base[___STILL_MARK];
  ___SIZE_TS words = ___HD_WORDS(body[-1]);

  if ((mark & 3) == ___STILL_MATURE_CLEAN)
    {
      ___gc_still_hint_log *log = &ps->mem.gc_still_hints_;
      ___virtual_machine_state vms = ___VMSTATE_FROM_PSTATE(ps);
      mark = (mark & ~___CAST(___WORD, 3)) | ___STILL_MATURE_DIRTY;
      if (words >= GC_STILL_VECTOR_MIN_WORDS && count < words / 8 &&
          ___HD_SUBTYPE(body[-1]) == ___sVECTOR)
        {
          ___SIZE_TS n = gc_still_bitmap_words (words);
          if (base[___STILL_LENGTH] >= ___STILL_BODY + words + n)
            {
              memset (gc_still_bitmap_end (base) - n, 0, n * ___WS);
              mark |= ___STILL_DIRTY_CARDS;
            }
        }
      base[___STILL_MARK] = mark;
      if (log->count < ___GC_STILL_HINT_CAPACITY)
        log->entries[log->count++] = base;
      else
        log->overflow = 1;
      ___WORD_STORE_RELEASE(&vms->mem.still_dirty_any_, 1);
    }

  if ((mark & (3 | ___STILL_DIRTY_CARDS)) ==
      (___STILL_MATURE_DIRTY | ___STILL_DIRTY_CARDS))
    {
      ___SIZE_TS offset = gc_still_card_offset (body);
      ___SIZE_TS first = (offset + (start - body)) >> ___GC_CARD_SHIFT_WORDS;
      ___SIZE_TS last = (offset + (start - body) + count - 1) >> ___GC_CARD_SHIFT_WORDS;
      ___UWORD *end = gc_still_bitmap_end (base);
      ___SIZE_TS i;
      for (i = first; i <= last; ++i)
        {
          ___UWORD *map = end - 1 - i / ___WORD_WIDTH;
          ___UWORD bit = ___CAST(___UWORD, 1) << (i % ___WORD_WIDTH);
          if (!(*map & bit))
            {
              *map |= bit;
              mark += GC_STILL_CARD_UNIT;
              if (mark / GC_STILL_CARD_UNIT >= words / (8 * ___GC_CARD_WORDS))
                {
                  base[___STILL_MARK] = (mark & ___STILL_MAJOR_MARK_BIT) | ___STILL_MATURE_DIRTY;
                  return;
                }
            }
        }
      base[___STILL_MARK] = mark;

      /* Only cache cards wholly inside this object. A partial boundary
       * card could contain a second still object with its own barrier. */
      if (first == last && first != 0 && (first + 1) * ___GC_CARD_WORDS <= offset + words &&
          !ps->mem.satb_active_ &&
          ___GC_ATOMIC_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(ps)->mem.evac_tracked_state_) == 0)
        {
          ___UWORD a = ___CAST(___UWORD, start);
          ps->mem.wb_card_cache_[(a >> (___GC_CARD_SHIFT_WORDS + ___LWS)) & (___GC_WB_CARD_CACHE_SIZE - 1)] =
            a & ~___CAST(___UWORD, (___GC_CARD_WORDS * ___WS) - 1);
        }
    }
}


/*---------------------------------------------------------------------------*/

/* Generational write-barrier slow paths and mature in-place shrink. */

static void gc_write_barrier_slow_ex
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___WORD *slot_ptr,
         ___BOOL mark_local_escaped),
        (___ps,
         obj,
         slot_ptr,
         mark_local_escaped)
___processor_state ___ps;
___SCMOBJ obj;
___WORD *slot_ptr;
___BOOL mark_local_escaped;)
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
          gc_still_mark_dirty (___ps, body, slot_ptr, 1);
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
          if (mark_local_escaped)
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
            ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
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
        ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
        gc_still_mark_dirty (___ps, body, start_ptr, words);
        if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0))
          ___WORD_STORE_RELEASE(&___vms->mem.evac_inbound_still_dirty_, 1);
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

  (void)obj;

  /* Preserve dropped pointer tail slots for concurrent SATB marking before shrinking. */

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
      ___msection *sec =
        gc_radix_lookup_msection (___VMSTATE_FROM_PSTATE(___ps), tail_hdr);
      ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, hdr_ptr), new_head);
      ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, tail_hdr), filler_head);
      if (sec != 0 && sec->gc_gen == 2)
        record_mature_obj_start (sec, tail_hdr);
      return;
    }

  ___WORD_STORE_RELAXED(___CAST(___VOLATILE ___WORD*, hdr_ptr), new_head);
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


static inline void gc_wb_gen_cached_inline
   ___P((___processor_state ___ps, ___SCMOBJ obj, ___WORD *slot_ptr, ___SCMOBJ val),
        (___ps, obj, slot_ptr, val)
___processor_state ___ps; ___SCMOBJ obj; ___WORD *slot_ptr; ___SCMOBJ val;)
{
  ___UWORD a = ___CAST(___UWORD, slot_ptr);
  ___UWORD sec = a & ~___GC_MSECTION_ALIGN_MASK;
  ___UWORD card = a & ~___CAST(___UWORD, (___GC_CARD_WORDS * ___WS) - 1);
  ___UWORD cidx = (a >> (___GC_CARD_SHIFT_WORDS + ___LWS)) & (___GC_WB_CARD_CACHE_SIZE - 1);

  if (___EXPECT_TRUE(sec != 0 && sec == ___ps->mem.alloc_msection_base_))
    return;
  {
    ___UWORD sidx = (sec >> (___LWS + 17)) & (___GC_WB_YOUNG_SEC_CACHE_SIZE - 1);
    if (___EXPECT_TRUE(___ps->mem.wb_young_sec_cache_[sidx] == sec))
      { gc_wb_maybe_cache_hot_card (___ps, card); return; }
  }
  if (___EXPECT_TRUE(___ps->mem.wb_card_cache_[cidx] == card))
    { gc_wb_maybe_cache_hot_card (___ps, card); return; }
  ___gc_gen_barrier_cold (___ps, obj, slot_ptr, val, ___gc_write_barrier_slow_val);
  if (___ps->mem.wb_card_cache_[cidx] == card)
    gc_wb_maybe_cache_hot_card (___ps, card);
}

___EXP_FUNC(void,___gc_store_barrier_trap)
   ___P((___processor_state ___ps, ___SCMOBJ obj, ___WORD *slot_ptr, ___SCMOBJ val),
        (___ps, obj, slot_ptr, val)
___processor_state ___ps; ___SCMOBJ obj; ___WORD *slot_ptr; ___SCMOBJ val;)
{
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
  ___UWORD cidx = (a >> (___GC_CARD_SHIFT_WORDS + ___LWS)) & (___GC_WB_CARD_CACHE_SIZE - 1);

  if (___EXPECT_TRUE(sec != 0 && sec == ___ps->mem.alloc_msection_base_))
    return;
  {
    ___UWORD sidx = (sec >> (___LWS + 17)) & (___GC_WB_YOUNG_SEC_CACHE_SIZE - 1);
    if (___EXPECT_TRUE(___ps->mem.wb_young_sec_cache_[sidx] == sec))
      { gc_wb_maybe_cache_hot_card (___ps, card); return; }
  }
  if (___EXPECT_TRUE(___ps->mem.wb_card_cache_[cidx] == card))
    { gc_wb_maybe_cache_hot_card (___ps, card); return; }
  ___gc_always_barrier_cold (___ps, obj, slot_ptr, ___gc_write_barrier_slow);
  if (___ps->mem.wb_card_cache_[cidx] == card)
    gc_wb_maybe_cache_hot_card (___ps, card);
}

___EXP_FUNC(void,___gc_store_same3_trap)
   ___P((___processor_state ___ps, ___SCMOBJ obj, ___WORD *s1, ___WORD *s2, ___WORD *s3, ___SCMOBJ val),
        (___ps, obj, s1, s2, s3, val)
___processor_state ___ps; ___SCMOBJ obj; ___WORD *s1; ___WORD *s2; ___WORD *s3; ___SCMOBJ val;)
{
  if (___MEM_ALLOCATED(val))
    {
      gc_wb_gen_cached_inline (___ps, obj, s1, val);
      if (___EXPECT_FALSE(((___CAST(___UWORD, s1) ^ ___CAST(___UWORD, s3)) >> (___GC_CARD_SHIFT_WORDS + ___LWS)) != 0))
        gc_wb_gen_cached_inline (___ps, obj, s3, val);
    }
}

/*---------------------------------------------------------------------------*/

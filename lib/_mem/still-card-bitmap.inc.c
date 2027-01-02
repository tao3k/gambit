/*---------------------------------------------------------------------------*/

/*
 * Tail-embedded 64-word dirty-card bitmap on large ___STILL vectors
 * (>= ___GC_STILL_BITMAP_MIN_WORDS = 1,024 words) and in-place survivor-retained
 * still-hint compaction (O(dirty_cards) Minor GC without overflow=1 fallback).
 */

static inline ___SIZE_TS gc_still_bitmap_words
   ___P((___SIZE_TS payload_words),
        (payload_words)
___SIZE_TS payload_words;)
{
  return (payload_words + ___GC_CARD_WORDS - 1 + ___GC_STILL_BITMAP_WORD_BITS - 1)
         / ___GC_STILL_BITMAP_WORD_BITS;
}


static inline ___SIZE_TS gc_still_card_offset
   ___P((___WORD *body),
        (body)
___WORD *body;)
{
  return ___CAST(___SIZE_TS,
                 (___CAST(___UWORD, body) >> ___LWS) & (___GC_CARD_WORDS - 1));
}


static inline ___UWORD *gc_still_bitmap_end
   ___P((___WORD *base),
        (base)
___WORD *base;)
{
  return ___CAST(___UWORD*, base + base[___STILL_LENGTH]);
}


static inline ___BOOL gc_still_subtype_supports_card_bitmap
   ___P((int subtype),
        (subtype)
int subtype;)
{
  return (subtype == ___sVECTOR || subtype == ___sWEAK);
}


static inline ___BOOL gc_still_has_tail_bitmap
   ___P((___WORD *base,
         int subtype,
         ___SIZE_TS payload_words),
        (base,
         subtype,
         payload_words)
___WORD *base;
int subtype;
___SIZE_TS payload_words;)
{
  if (!gc_still_subtype_supports_card_bitmap (subtype) ||
      payload_words < ___GC_STILL_BITMAP_MIN_WORDS)
    return 0;
  {
    ___SIZE_TS bm_words = gc_still_bitmap_words (payload_words);
    return (base[___STILL_LENGTH] >= ___STILL_BODY + payload_words + bm_words);
  }
}


static inline void gc_still_clear_tail_bitmap
   ___P((___WORD *base),
        (base)
___WORD *base;)
{
  ___WORD head = base[___STILL_HEADER];
  int subtype = ___HD_SUBTYPE(head);
  ___SIZE_TS words = ___HD_WORDS(head);
  if (gc_still_subtype_supports_card_bitmap (subtype) &&
      base[___STILL_LENGTH] > ___STILL_BODY + words)
    {
      ___SIZE_TS tail_words = base[___STILL_LENGTH] - (___STILL_BODY + words);
      ___SIZE_TS bm_words = gc_still_bitmap_words (words);
      if (bm_words > tail_words)
        bm_words = tail_words;
      if (bm_words > 0)
        memset (gc_still_bitmap_end (base) - bm_words, 0, bm_words * ___WS);
    }
}


static inline void gc_still_record_hint_on_clean_win
   ___P((___processor_state ___ps,
         ___WORD *base),
        (___ps,
         base)
___processor_state ___ps;
___WORD *base;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  if (___ps->mem.gc_still_hints_.count < ___GC_STILL_HINT_CAPACITY)
    ___ps->mem.gc_still_hints_.entries[___ps->mem.gc_still_hints_.count++] = base;
  else
    ___ps->mem.gc_still_hints_.overflow = 1u;
  ___WORD_STORE_RELEASE(&___vms->mem.still_dirty_any_, 1);
}


___HIDDEN void gc_record_retained_still_hint
   ___P((___processor_state ___ps,
         ___WORD *base),
        (___ps,
         base)
___processor_state ___ps;
___WORD *base;)
{
  unsigned int k;
  unsigned int n = ___ps->mem.still_retained_count_;
  ___ps->mem.still_surv_retained_ = 1;
  if (___ps->mem.still_retained_overflow_ != 0)
    return;
  for (k = 0; k < n; k++)
    if (___ps->mem.gc_still_hints_.entries[k] == base)
      return;
  if (n < ___GC_STILL_HINT_CAPACITY)
    ___ps->mem.gc_still_hints_.entries[___ps->mem.still_retained_count_++] = base;
  else
    ___ps->mem.still_retained_overflow_ = 1u;
}


___HIDDEN void gc_still_mark_dirty_range
   ___P((___processor_state ___ps,
         ___WORD *body,
         ___WORD *start,
         ___SIZE_TS count),
        (___ps,
         body,
         start,
         count)
___processor_state ___ps;
___WORD *body;
___WORD *start;
___SIZE_TS count;)
{
  ___WORD *base = body - ___STILL_BODY;
  ___WORD cur = base[___STILL_MARK];
  ___WORD head;
  int subtype;
  ___SIZE_TS words;
  ___SIZE_TS dense_slot_limit;
  ___SIZE_TS dense_card_limit;

  if (count <= 0)
    return;
  if ((cur & 3) == ___STILL_YOUNG_CLEAN ||
      (cur & (3 | ___STILL_DIRTY_CARDS)) == ___STILL_MATURE_DIRTY)
    return;

  head = body[-1];
  subtype = ___HD_SUBTYPE(head);
  words = ___HD_WORDS(head);
  dense_slot_limit = words >> ___GC_STILL_DENSE_SHIFT;
  dense_card_limit = words >> (___GC_STILL_DENSE_SHIFT + ___GC_CARD_SHIFT_WORDS);
  if (dense_card_limit < 1)
    dense_card_limit = 1;

  if (!gc_still_has_tail_bitmap (base, subtype, words) ||
      start < body ||
      start >= body + words ||
      count >= dense_slot_limit)
    {
      ___WORD state = cur & 3;
      base[___STILL_MARK] = (cur & ___STILL_MAJOR_MARK_BIT) | ___STILL_MATURE_DIRTY;
      if (state == ___STILL_MATURE_CLEAN)
        gc_still_record_hint_on_clean_win (___ps, base);
      return;
    }

  {
    ___SIZE_TS max_count = ___CAST(___SIZE_TS, (body + words) - start);
    ___SIZE_TS eff_count = (count < max_count) ? count : max_count;
    ___SIZE_TS offset = gc_still_card_offset (body);
    ___SIZE_TS rel_start = ___CAST(___SIZE_TS, start - body);
    ___SIZE_TS first = (offset + rel_start) >> ___GC_CARD_SHIFT_WORDS;
    ___SIZE_TS last = (offset + rel_start + eff_count - 1) >> ___GC_CARD_SHIFT_WORDS;
    ___UWORD *end = gc_still_bitmap_end (base);
    ___SIZE_TS c;
    ___SIZE_TS added = 0;
    ___WORD state = cur & 3;
    ___WORD next = cur;

    for (c = first; c <= last; c++)
      {
        ___UWORD *map = end - 1 - (c / ___WORD_WIDTH);
        ___UWORD bit = ___CAST(___UWORD, 1) << (c % ___WORD_WIDTH);
        if ((*map & bit) == 0)
          {
            *map |= bit;
            added++;
          }
      }

    if (state == ___STILL_MATURE_CLEAN)
      {
        if (added >= dense_card_limit)
          next = (cur & ___STILL_MAJOR_MARK_BIT) | ___STILL_MATURE_DIRTY;
        else
          next = (cur & ___STILL_MAJOR_MARK_BIT) |
                 ___STILL_MATURE_DIRTY |
                 ___STILL_DIRTY_CARDS |
                 (added * ___GC_STILL_CARD_COUNT_UNIT);
        base[___STILL_MARK] = next;
        gc_still_record_hint_on_clean_win (___ps, base);
      }
    else if (added > 0)
      {
        ___SIZE_TS prev_cards = ___CAST(___SIZE_TS, ___CAST(___UWORD, cur) / ___GC_STILL_CARD_COUNT_UNIT);
        ___SIZE_TS total_cards = prev_cards + added;
        if (total_cards >= dense_card_limit)
          next = (cur & ___STILL_MAJOR_MARK_BIT) | ___STILL_MATURE_DIRTY;
        else
          next = (cur & (___STILL_MAJOR_MARK_BIT | 3 | ___STILL_DIRTY_CARDS)) |
                 (total_cards * ___GC_STILL_CARD_COUNT_UNIT);
        base[___STILL_MARK] = next;
      }

    if ((next & (3 | ___STILL_DIRTY_CARDS)) == (___STILL_MATURE_DIRTY | ___STILL_DIRTY_CARDS) &&
        first == last &&
        first != 0 &&
        (first + 1) * ___GC_CARD_WORDS <= offset + words &&
        ___GC_ATOMIC_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.evac_tracked_state_) == 0)
      {
        ___UWORD a = ___CAST(___UWORD, start);
        ___ps->mem.wb_card_cache_[___GC_WB_CARD_CACHE_IDX(a)] =
          a & ~___CAST(___UWORD, (___GC_CARD_WORDS * ___WS) - 1);
      }
  }
}

/*---------------------------------------------------------------------------*/

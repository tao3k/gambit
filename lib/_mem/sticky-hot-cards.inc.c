/*---------------------------------------------------------------------------*/

/*
 * Per-processor Sticky Hot-Card Controller (pure-software card pinning without
 * OS page-protection faults or SMP TLB shootdowns).
 *
 * Design invariants:
 *   1. Intra-interval storm breaker: once a clean mature movable 64-word card
 *      accumulates `___GC_WB_STICKY_HIT_THRESHOLD` (4) slow-path barrier hits
 *      within a single GC interval (e.g. scheduler blocked-thread queue links
 *      and mailbox mutex/condvar slots), the card is conservatively marked
 *      dirty in `sec->card_bytes` + `dirty_sec_hints_` and cached into
 *      `wb_card_cache_` and `wb_hot_cards_` (marking `local_young_escaped_ = 1`
 *      on SMP before caching so core-private local nursery GC never misses a
 *      subsequent young write).
 *   2. Cross-Minor sticky lease: a mature card that reaches the hit threshold
 *      (or is dirtied by old-to-young stores) in `___GC_WB_STICKY_PIN_STREAK`
 *      (3) consecutive Minor GC intervals receives a lease of
 *      `___GC_WB_STICKY_LEASE_INTERVALS` (8) Minor GC intervals. Across leased
 *      Minor boundaries, the card remains marked dirty and pre-populated in
 *      `wb_card_cache_` / `wb_hot_cards_` (when SATB and EVAC_TRACKED are idle),
 *      then unpins at lease expiry (`lease == 0`) to re-observe hotness.
 *   3. Collection & evacuation coherence: Full Cheney compaction (`___GC_MODE_FULL`),
 *      Tier 1 Flat-Copy collapse, section evacuation/sweep (`gc_gen != 1`), or
 *      Immix hole reclamation immediately unpins affected entries at STW finalize.
 */

___HIDDEN void gc_wb_reset_sticky_cards
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  memset (___ps->mem.wb_sticky_card_, 0, sizeof (___ps->mem.wb_sticky_card_));
  memset (___ps->mem.wb_sticky_hits_, 0, sizeof (___ps->mem.wb_sticky_hits_));
  memset (___ps->mem.wb_sticky_streak_, 0, sizeof (___ps->mem.wb_sticky_streak_));
  memset (___ps->mem.wb_sticky_lease_, 0, sizeof (___ps->mem.wb_sticky_lease_));
}


___HIDDEN void gc_wb_note_sticky_mature_card
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___WORD *slot_ptr,
         ___UWORD card,
         ___UWORD cidx,
         ___BOOL already_dirtied),
        (___ps,
         obj,
         slot_ptr,
         card,
         cidx,
         already_dirtied)
___processor_state ___ps;
___SCMOBJ obj;
___WORD *slot_ptr;
___UWORD card;
___UWORD cidx;
___BOOL already_dirtied;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___WORD *ob;
  int ot;
  ___msection *sec;
  ___WORD *half_base;
  ___UWORD sidx;

  if (card == 0 ||
      ___vms->mem.custom_msection_alloc_ != 0 ||
      !___MEM_ALLOCATED(obj))
    return;

#ifndef ___SINGLE_THREADED_VMS
  if (___ps->mem.satb_active_ != 0)
    return;
#endif

  if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0))
    return;

  ob = ___BODY0(obj);
  ot = ___HD_TYP(___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &ob[-1])));
  if (ot != ___MOVABLE1)
    return;

  sec = ___CAST(___msection*, card & ~___GC_MSECTION_ALIGN_MASK);
  if (sec == 0 || sec->gc_gen != 1)
    return;

  half_base = sec->base + sec->active_offset;
  if (slot_ptr < half_base || slot_ptr >= half_base + gc_section_cap_words (sec))
    return;

  sidx = ___GC_WB_STICKY_CARD_IDX(card);

  if (___ps->mem.wb_sticky_card_[sidx] != card)
    {
      if (___ps->mem.wb_sticky_lease_[sidx] != 0)
        return;
      ___ps->mem.wb_sticky_card_[sidx] = card;
      ___ps->mem.wb_sticky_streak_[sidx] = 0;
      ___ps->mem.wb_sticky_hits_[sidx] =
        already_dirtied ? ___GC_WB_STICKY_HIT_THRESHOLD : 1u;
      return;
    }

  if (already_dirtied)
    {
      if (___ps->mem.wb_sticky_hits_[sidx] < ___GC_WB_STICKY_HIT_THRESHOLD)
        ___ps->mem.wb_sticky_hits_[sidx] = ___GC_WB_STICKY_HIT_THRESHOLD;
      return;
    }

  if (___ps->mem.wb_sticky_hits_[sidx] < 65535u)
    ___ps->mem.wb_sticky_hits_[sidx]++;

  if (___ps->mem.wb_sticky_hits_[sidx] >= ___GC_WB_STICKY_HIT_THRESHOLD)
    {
#ifndef ___SINGLE_THREADED_VMS
      /* On SMP, never poison a pure-local processor out of zero-STW local
       * nursery just to cache a mature->mature write barrier. */
      if (___vms->processor_count > 1 &&
          ___WORD_LOAD_RELAXED(&___ps->mem.local_young_escaped_) == 0)
        return;
#endif
      gc_card_mark_in_section (___ps, sec, slot_ptr);
      ___ps->mem.wb_card_cache_[cidx] = card;
      gc_wb_maybe_cache_hot_card (___ps, card);
    }
}


___HIDDEN void gc_wb_advance_sticky_cards_post_gc
   ___P((___virtual_machine_state ___vms,
         ___processor_state ___ps),
        (___vms,
         ___ps)
___virtual_machine_state ___vms;
___processor_state ___ps;)
{
  unsigned int sidx;
  ___BOOL allow_fast_cache;

  if (___vms->mem.gc_is_minor_ == ___GC_MODE_FULL ||
      ___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY ||
      ___vms->mem.custom_msection_alloc_ != 0 ||
      ___vms->mem.nb_msections_mature_ == 0)
    {
      gc_wb_reset_sticky_cards (___ps);
      return;
    }

  allow_fast_cache =
    (___ps->mem.wb_tier_silent_ == 0 &&
#ifndef ___SINGLE_THREADED_VMS
     ___ps->mem.satb_active_ == 0 &&
     ___WORD_LOAD_RELAXED(&___ps->mem.local_young_escaped_) != 0 &&
#endif
     ___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) == 0);

  for (sidx = 0; sidx < ___GC_WB_STICKY_CARDS_SIZE; sidx++)
    {
      ___UWORD card = ___ps->mem.wb_sticky_card_[sidx];
      ___WORD *card_ptr;
      ___msection *sec;
      ___WORD *half_base;
      unsigned char role;

      if (card == 0)
        continue;

      card_ptr = ___CAST(___WORD*, card);
      sec = gc_radix_lookup_msection (___vms, card_ptr);
      role = (sec != 0) ? ___U8_LOAD_ACQUIRE(&sec->gc_role) : 0;
      half_base = (sec != 0) ? (sec->base + sec->active_offset) : 0;

      if (sec == 0 ||
          sec != ___CAST(___msection*, card & ~___GC_MSECTION_ALIGN_MASK) ||
          sec->gc_gen != 1 ||
          (role != 1 && role != 2 && role != 3) ||
          card_ptr < half_base ||
          card_ptr >= half_base + sec->mature_words ||
          (sec->immix_hole_lines > 0 &&
           gc_immix_line_bit_test (
             sec,
             ___CAST(unsigned int, (card_ptr - half_base) >> ___GC_CARD_SHIFT_WORDS))) ||
          (role == 3 &&
           card_ptr >= half_base + sec->major_hole_start &&
           card_ptr + ___GC_CARD_WORDS <= half_base + sec->major_hole_end))
        {
          ___ps->mem.wb_sticky_card_[sidx] = 0;
          ___ps->mem.wb_sticky_hits_[sidx] = 0;
          ___ps->mem.wb_sticky_streak_[sidx] = 0;
          ___ps->mem.wb_sticky_lease_[sidx] = 0;
          continue;
        }

      if (___ps->mem.wb_sticky_lease_[sidx] > 0)
        {
          ___ps->mem.wb_sticky_lease_[sidx]--;
          ___ps->mem.wb_sticky_hits_[sidx] = 0;
          if (___ps->mem.wb_sticky_lease_[sidx] == 0)
            {
              ___ps->mem.wb_sticky_streak_[sidx] = 0;
              continue;
            }
        }
      else
        {
          if (___ps->mem.wb_sticky_hits_[sidx] >= ___GC_WB_STICKY_HIT_THRESHOLD)
            {
              ___ps->mem.wb_sticky_hits_[sidx] = 0;
              ___ps->mem.wb_sticky_streak_[sidx]++;
              if (___ps->mem.wb_sticky_streak_[sidx] >= ___GC_WB_STICKY_PIN_STREAK)
                {
                  ___ps->mem.wb_sticky_lease_[sidx] = ___GC_WB_STICKY_LEASE_INTERVALS;
                  ___ps->mem.wb_sticky_streak_[sidx] = 0;
                }
            }
          else
            {
              ___ps->mem.wb_sticky_hits_[sidx] = 0;
              ___ps->mem.wb_sticky_streak_[sidx] = 0;
            }
        }

      if (___ps->mem.wb_sticky_lease_[sidx] > 0)
        {
          ___UWORD cidx = ___GC_WB_CARD_CACHE_IDX(card);
          gc_card_mark_in_section (___ps, sec, card_ptr);
          if (allow_fast_cache)
            {
#ifndef ___SINGLE_THREADED_VMS
              ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
#endif
              ___ps->mem.wb_card_cache_[cidx] = card;
              ___ps->mem.wb_hot_cards_[___GC_WB_HOT_CARD_IDX(card)] = card;
            }
        }
    }
}

/*---------------------------------------------------------------------------*/

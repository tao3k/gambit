/*---------------------------------------------------------------------------*/

/* Parallel O(dirty) mature remembered-set scanning during Minor GC. */

static inline ___BOOL subtype_is_pure_pointer_array (int subtype)
{
  return subtype == ___sVECTOR ||
         subtype == ___sPAIR ||
         subtype == ___sRATNUM ||
         subtype == ___sCPXNUM ||
         subtype == ___sSTRUCTURE ||
         subtype == ___sBOXVALUES ||
         subtype == ___sPROMISE;
}


static void scan_one_dirty_mature_section
   ___P((___PSD
         ___virtual_machine_state ___vms,
         ___msection *sec),
        (___PSV
         ___vms,
         sec)
___PSDKR
___virtual_machine_state ___vms;
___msection *sec;)
{
  ___PSGET
  ___WORD *half_base;
  ___WORD *half_end;
  ___U8 *cbytes;
  ___U8 *starts;
  ___WORD *cursor;
  ___U8 pre_mask = gc_card_prescan_dirty_mask (___vms);
  ___U8 promo_bit = gc_card_promo_dirty_mask (___vms);
  uint64_t pre_mask64 = ___CAST(uint64_t, pre_mask) * 0x0101010101010101ULL;
  unsigned int cidx_base;
  unsigned int cidx_end;
  unsigned int cidx;
  unsigned int re_dirty_until_cidx = 0;
  ___U64 chunks;
  ___U64 keep_chunks = 0;
  ___BOOL bloom_ready =
    ((___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR ||
      ___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX ||
      ___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR_EVAC) &&
     ___vms->mem.minor_bloom_ready_ != 0);
  ___gc_atomic_u64_t *bloom = ___vms->mem.minor_young_bloom_;

  (void)pre_mask64;

  if (sec == 0 ||
      !(sec->gc_gen == 1 || (sec->gc_gen == 2 && ___U8_LOAD_ACQUIRE(&sec->gc_role) == 7)) ||
      sec->minor_scan_dirty == 0)
    return;

  chunks = sec->minor_scan_chunks;
  if (chunks == 0)
    return;

  half_base = sec->base + sec->active_offset;
  half_end = half_base + sec->minor_scan_words;
  if (half_end <= half_base)
    return;

  cbytes = ___CAST(___U8*, sec->card_bytes);
  starts = section_card_starts (sec);
  cursor = half_base;
  cidx_base = ___CAST(unsigned int,
                      (___CAST(___UWORD, half_base) & ___GC_MSECTION_ALIGN_MASK)
                      >> (___GC_CARD_SHIFT_WORDS + ___LWS));
  cidx_end = ___CAST(unsigned int,
                     ((___CAST(___UWORD, half_end - 1) & ___GC_MSECTION_ALIGN_MASK)
                      >> (___GC_CARD_SHIFT_WORDS + ___LWS)) + 1u);

  while (chunks != 0)
    {
      unsigned int chunk_bit = ___gc_ctz64 (chunks);
      unsigned int chunk_lo = chunk_bit << 5;
      unsigned int chunk_hi = chunk_lo + 32u;
      chunks &= (chunks - 1u);
      if (chunk_hi <= cidx_base)
        continue;
      if (chunk_lo >= cidx_end)
        break;
      if (chunk_lo < cidx_base)
        chunk_lo = cidx_base;
      if (chunk_hi > cidx_end)
        chunk_hi = cidx_end;

      for (cidx = chunk_lo; cidx < chunk_hi; )
        {
          /* Atomic 8-card fast skip over clean cards inside this 32-card chunk. */
          if ((cidx & 7u) == 0u && cidx + 8u <= chunk_hi)
            {
              ___U8 chunk8 = ___CAST(___U8,
                ___U8_LOAD_RELAXED(&cbytes[cidx + 0u]) |
                ___U8_LOAD_RELAXED(&cbytes[cidx + 1u]) |
                ___U8_LOAD_RELAXED(&cbytes[cidx + 2u]) |
                ___U8_LOAD_RELAXED(&cbytes[cidx + 3u]) |
                ___U8_LOAD_RELAXED(&cbytes[cidx + 4u]) |
                ___U8_LOAD_RELAXED(&cbytes[cidx + 5u]) |
                ___U8_LOAD_RELAXED(&cbytes[cidx + 6u]) |
                ___U8_LOAD_RELAXED(&cbytes[cidx + 7u]));
              if ((chunk8 & pre_mask) == 0)
                {
                  cidx += 8u;
                  continue;
                }
            }

          if ((___U8_LOAD_RELAXED(&cbytes[cidx]) & pre_mask) == 0)
            {
              cidx++;
              continue;
            }
          ___gc_u8_fetch_and_relaxed (&sec->card_bytes[cidx], ___CAST(___U8, ~pre_mask));
          ___ps->mem.gc_saw_surv_ = 0;

          {
            ___BOOL card_saw_surv = (cidx < re_dirty_until_cidx) ? 1 : 0;
            ___WORD *card_lo = ___CAST(___WORD*,
                                       ___CAST(___UWORD, sec)
                                       + (___CAST(___UWORD, cidx) << (___GC_CARD_SHIFT_WORDS + ___LWS)));
            ___WORD *card_hi = card_lo + ___GC_CARD_WORDS;
            ___WORD *p;

            if (card_lo < half_base)
              card_lo = half_base;
            if (card_hi > half_end)
              card_hi = half_end;
#if defined(__GNUC__) || defined(__clang__)
            /* Issue parallel write-intent prefetches for 8192-bit bloom-matching
             * young/evac targets in this dirty card to overlap DRAM miss latency
             * across MSHRs before Cheney forwarding reads body[-1].
             * Use integer untagging (never ___BODY0(pw) - 1) because raw non-pointer
             * words in mixed-payload cards may carry tag bits with zero high bits. */
            if (bloom_ready && (___GC_SEC_FLAGS_LOAD(sec) & ___GC_SEC_HAS_PTRS) != 0)
              {
                ___WORD *pf;
                for (pf = card_lo; pf < card_hi; pf++)
                  {
                    ___WORD pw = *pf;
                    if (___MEM_ALLOCATED(pw))
                      {
                        ___UWORD raw_addr =
                          ___CAST(___UWORD, pw) & ~___CAST(___UWORD, ___TMASK);
                        if (raw_addr >= ___CAST(___UWORD, 2 * ___WS))
                          {
                            ___UWORD paddr =
                              raw_addr
                              + ___CAST(___UWORD, (___REFERENCE_TO_BODY - 1) * ___WS);
                            if (gc_minor_bloom_may_contain (bloom, paddr))
                              __builtin_prefetch (___CAST(const void*, paddr), 1, 0);
                          }
                      }
                  }
              }
#endif
            if (cursor < card_hi)
              {
                /* Locate the first object covering or starting within [card_lo, card_hi). */
                if (starts[cidx] == 0)
                  {
                    p = card_lo;
                  }
                else
                  {
                    int k = ___CAST(int, cidx) - 1;
                    int k_min = ___CAST(int, cidx_base);
                    while (k >= k_min && starts[k] == ___GC_CARD_NO_OBJ_START)
                      k--;
                    if (k >= k_min)
                      p = ___CAST(___WORD*,
                                  ___CAST(___UWORD, sec)
                                  + (___CAST(___UWORD, k) << (___GC_CARD_SHIFT_WORDS + ___LWS)))
                          + starts[k];
                    else
                      p = half_base;
                    if (cursor > p)
                      p = cursor;
                  }

                /* Walk objects overlapping [card_lo, card_hi). */
                while (p < card_hi)
                  {
                    ___WORD head = *p;
                    ___SIZE_TS words;
                    ___WORD *obj_end;
                    int subtype;

                    if (___TESTTYPE(head, ___FORW))
                      {
                        p++;
                        if (p > cursor)
                          cursor = p;
                        continue;
                      }

                    words = ___HD_WORDS(head);
                    obj_end = p + 1 + words;

                    if (obj_end <= card_lo)
                      {
                        p = obj_end;
                        if (p > cursor)
                          cursor = p;
                        continue;
                      }

                    subtype = ___HD_SUBTYPE(head);

                    if (!___subtype_has_scmobj_ptrs(subtype))
                      {
                        p = obj_end;
                        if (obj_end > cursor)
                          cursor = obj_end;
                        continue;
                      }

                    if (subtype_is_pure_pointer_array (subtype))
                      {
                        /* Pure pointer array: scan ONLY the slice intersecting this dirty card.
                         * Keep `cursor` strictly on a valid object header boundary! */
                        ___WORD *body = p + 1;
                        ___WORD *scan_lo = (body > card_lo) ? body : card_lo;
                        ___WORD *scan_hi = (obj_end < card_hi) ? obj_end : card_hi;
                        if (scan_hi > scan_lo)
                          {
                            ___ps->mem.gc_saw_surv_ = 0;
                            mark_array (___PSP scan_lo, ___CAST(___WORD, scan_hi - scan_lo));
                            if (___ps->mem.gc_saw_surv_ != 0)
                              card_saw_surv = 1;
                          }
                        if (obj_end <= card_hi)
                          {
                            p = obj_end;
                            if (obj_end > cursor)
                              cursor = obj_end;
                          }
                        else
                          {
                            if (p > cursor)
                              cursor = p;
                            break;
                          }
                      }
                    else
                      {
                        /* Special layout (weak/frame/cont/closure/sym/key): scan whole object once,
                         * and if it retains any Survivor pointer, dirty ALL cards spanned by [p, obj_end)
                         * so subsequent cards covered by `cursor` are never cleared clean. */
                        ___ps->mem.gc_saw_surv_ = 0;
                        scan (___PSP p + 1, head, 0);
                        if ((___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0) &&
                            ___ps->mem.gc_saw_surv_ != 0)
                          {
                            unsigned int end_cidx = ___CAST(unsigned int,
                              ((___CAST(___UWORD, obj_end - 1) & ___GC_MSECTION_ALIGN_MASK)
                               >> (___GC_CARD_SHIFT_WORDS + ___LWS)) + 1u);
                            gc_dirty_mature_range (___vms, sec, p, obj_end);
                            card_saw_surv = 1;
                            if (end_cidx > re_dirty_until_cidx)
                              re_dirty_until_cidx = end_cidx;
                          }
                        p = obj_end;
                        if (obj_end > cursor)
                          cursor = obj_end;
                      }
                  }
              }
            if ((___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0) &&
                (card_saw_surv != 0 || ___ps->mem.gc_saw_surv_ != 0))
              {
                ___gc_u8_fetch_or_release (&sec->card_bytes[cidx], promo_bit);
                keep_chunks |= ___CAST(___U64, 1) << (cidx >> 5);
                gc_mark_section_dirty_vmstate (___vms, sec);
              }
          }
          cidx++;
        }
    }
  if (keep_chunks != 0 &&
      (___gc_atomic_u64_load_relaxed (&sec->card_dirty_chunks) & keep_chunks) != keep_chunks)
    ___gc_atomic_u64_fetch_or_release (&sec->card_dirty_chunks, keep_chunks);
  /* While an EVAC_TRACKED cohort is active, conservatively record any dirty
   * mature section whose cards are being cleared so a wb_card_cache_-elided
   * mature -> tracked write can never be lost before MINOR_EVAC. */
  if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0))
    gc_record_evac_inbound_vmstate (___vms, sec);
}


/*
 * Scan one surviving pinned mature section during MINOR_EVAC to rewrite all
 * pointers targeting evacuated sections (gc_role == 5).
 */
static void scan_one_evac_mature_section
   ___P((___PSD
         ___virtual_machine_state ___vms,
         ___msection *sec),
        (___PSV
         ___vms,
         sec)
___PSDKR
___virtual_machine_state ___vms;
___msection *sec;)
{
  ___PSGET
  ___WORD *half_base;
  ___WORD *half_end;
  ___WORD *p;
  if (sec == 0)
    return;
  if (sec->gc_gen == 1)
    {
      if (___U8_LOAD_ACQUIRE(&sec->gc_role) != 1 && ___U8_LOAD_ACQUIRE(&sec->gc_role) != 2 && ___U8_LOAD_ACQUIRE(&sec->gc_role) != 3)
        return;
      /* O(1) leaf-section skip: mature sections proven pointer-free at sweep
       * (and never hole-reopened since) cannot point into evacuated blocks. */
      if ((___GC_SEC_FLAGS_LOAD(sec) & ___GC_SEC_HAS_PTRS) == 0)
        return;
    }
  else if (sec->gc_gen == 2)
    {
      /* In-place Beltway Survivor cohorts survive MINOR_EVAC in place and must
       * also rewrite any pointers targeting evacuated mature sections. */
      if (___U8_LOAD_ACQUIRE(&sec->gc_role) != 7)
        return;
    }
  else
    return;

  half_base = sec->base + sec->active_offset;
  half_end = half_base + sec->minor_scan_words;
  p = half_base;
  while (p < half_end)
    {
      ___WORD head = *p;
      ___SIZE_TS words;
      if (___TESTTYPE(head, ___FORW))
        {
          p++;
          continue;
        }
      words = ___HD_WORDS(head);
      if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(head)))
        {
          ___ps->mem.gc_saw_surv_ = 0;
          scan (___PSP p + 1, head, 0);
          if ((___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0) && ___ps->mem.gc_saw_surv_ != 0)
            gc_dirty_mature_range (___vms, sec, p, p + 1 + words);
        }
      p += 1 + words;
    }
}


/*
 * Scan all dirty 64-word cards in mature sections owned by this processor.
 * Uses the O(dirty) CAS-deduplicated dirty_sec_scan_[] table during regular
 * Minor GC when non-overflowed (partitioned by k % active_n == active_rank),
 * avoiding O(M) linked-list pointer chasing over clean mature sections.
 */
___HIDDEN void scan_dirty_mature_cards
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int id = ___PROCESSOR_ID(___ps, ___vms);
  int active_n = ___sync_active_count(___vms);
  int active_rank = ___sync_active_rank(___vms, id);
  int mature_n = ___vms->mem.nb_msections_mature_;
  ___msection *sec;
  int sec_idx;

  if (___vms->mem.the_msections_ == 0 ||
      (mature_n + ___vms->mem.nb_msections_survivor_) <= 0 ||
      active_n <= 0 || active_rank < 0)
    return;

  if ((gc_is_minor == ___GC_MODE_MINOR || gc_is_minor == ___GC_MODE_FULL_IMMIX) &&
      ___vms->mem.dirty_sec_scan_overflow_ == 0)
    {
      ___WORD n = ___vms->mem.dirty_sec_scan_count_;
      if (active_n <= 1)
        {
          ___WORD k;
          for (k = 0; k < n; k++)
            scan_one_dirty_mature_section (___PSP ___vms, ___vms->mem.dirty_sec_scan_[k]);
        }
      else
        {
          for (;;)
            {
#ifndef ___SINGLE_THREADED_VMS
              ___WORD k = ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.dirty_sec_scan_cursor_, 1);
#else
              ___WORD k = ___vms->mem.dirty_sec_scan_cursor_++;
#endif
              if (k >= n)
                break;
              scan_one_dirty_mature_section (___PSP ___vms, ___vms->mem.dirty_sec_scan_[k]);
            }
        }
      return;
    }

  /* Bounded O(Inbound(E) + D) MINOR_EVAC fixup using the two-cycle EVAC_TRACKED
   * incoming RemSet unioned with current dirty mature sections (deduplicated). */
  if (gc_is_minor == ___GC_MODE_MINOR_EVAC &&
      ___vms->mem.evac_use_inbound_remset_ != 0 &&
      ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_inbound_overflow_) == 0 &&
      ___vms->mem.dirty_sec_scan_overflow_ == 0)
    {
      ___WORD k;
      ___WORD in_n = ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_inbound_count_);
      ___WORD dirty_n = ___vms->mem.dirty_sec_scan_count_;
      if (in_n > ___GC_EVAC_CAND_HINT_CAP)
        in_n = ___GC_EVAC_CAND_HINT_CAP;
      for (k = ___CAST(___WORD, active_rank); k < in_n; k += ___CAST(___WORD, active_n))
        {
          ___msection *in_sec = ___CAST(___msection*,
            ___WORD_LOAD_ACQUIRE(
              ___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_inbound_hints_[k])));
          scan_one_evac_mature_section (___PSP ___vms, in_sec);
        }
      for (k = ___CAST(___WORD, active_rank); k < dirty_n; k += ___CAST(___WORD, active_n))
        {
          ___msection *dsec = ___vms->mem.dirty_sec_scan_[k];
          if (dsec != 0 && ___WORD_LOAD_ACQUIRE(&dsec->evac_inbound_hinted) == 0)
            scan_one_evac_mature_section (___PSP ___vms, dsec);
        }
      if (___vms->mem.nb_msections_survivor_ > 0 && ___vms->mem.survivor_head_ != 0)
        {
          ___msection *ss = ___vms->mem.survivor_head_;
          int sidx;
          for (sidx = 0; sidx < ___vms->mem.nb_msections_survivor_ && ss != 0; sidx++, ss = ss->next)
            if ((sidx % active_n) == active_rank && ss->gc_gen == 2 && ___U8_LOAD_ACQUIRE(&ss->gc_role) == 7)
              scan_one_evac_mature_section (___PSP ___vms, ss);
        }
      return;
    }

  sec = ___vms->mem.the_msections_->head;

  {
    int scan_n = mature_n + ___vms->mem.nb_msections_survivor_;
    for (sec_idx = 0; sec_idx < scan_n && sec != 0; sec_idx++, sec = sec->next)
      {
        if ((sec_idx % active_n) != active_rank)
          continue;

        /* Fallback O(L_mature) selective evacuation scan when untracked/overflowed. */
        if (gc_is_minor == ___GC_MODE_MINOR_EVAC)
          {
            scan_one_evac_mature_section (___PSP ___vms, sec);
            continue;
          }

        scan_one_dirty_mature_section (___PSP ___vms, sec);
      }
  }
}


static inline ___BOOL gc_still_try_claim_dirty_mark
   ___P((___WORD *base,
         ___WORD *out_mark),
        (base,
         out_mark)
___WORD *base;
___WORD *out_mark;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___VOLATILE ___WORD *mp = ___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]);
  for (;;)
    {
      ___WORD cur = ___WORD_LOAD_ACQUIRE(mp);
      ___WORD next;
      if ((cur & 3) != ___STILL_MATURE_DIRTY)
        return 0;
      next = (cur & ___STILL_MAJOR_MARK_BIT) | ___STILL_MATURE_CLEAN;
      if (___WORD_CAS_ACQ_REL(mp, cur, next))
        {
          *out_mark = cur;
          return 1;
        }
    }
#else
  ___WORD cur = base[___STILL_MARK];
  if ((cur & 3) != ___STILL_MATURE_DIRTY)
    return 0;
  base[___STILL_MARK] = (cur & ___STILL_MAJOR_MARK_BIT) | ___STILL_MATURE_CLEAN;
  *out_mark = cur;
  return 1;
#endif
}


static inline ___WORD gc_still_claim_for_evac
   ___P((___WORD *base),
        (base)
___WORD *base;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___VOLATILE ___WORD *mp = ___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]);
  for (;;)
    {
      ___WORD cur = ___WORD_LOAD_ACQUIRE(mp);
      ___WORD next = (cur & ___STILL_MAJOR_MARK_BIT) | ___STILL_MATURE_CLEAN;
      if (cur == next || ___WORD_CAS_ACQ_REL(mp, cur, next))
        return cur;
    }
#else
  ___WORD cur = base[___STILL_MARK];
  base[___STILL_MARK] = (cur & ___STILL_MAJOR_MARK_BIT) | ___STILL_MATURE_CLEAN;
  return cur;
#endif
}


static inline void gc_still_mark_mature_dirty_flags_atomic
   ___P((___WORD *base,
         ___WORD dirty_flags),
        (base,
         dirty_flags)
___WORD *base;
___WORD dirty_flags;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___VOLATILE ___WORD *mp = ___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]);
  for (;;)
    {
      ___WORD cur = ___WORD_LOAD_RELAXED(mp);
      ___WORD next = (cur & ___STILL_MAJOR_MARK_BIT) | dirty_flags;
      if (cur == next || ___WORD_CAS_ACQ_REL(mp, cur, next))
        return;
    }
#else
  base[___STILL_MARK] = (base[___STILL_MARK] & ___STILL_MAJOR_MARK_BIT) | dirty_flags;
#endif
}


static inline ___BOOL gc_still_try_mark_mature_dirty_from_clean
   ___P((___WORD *base),
        (base)
___WORD *base;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___VOLATILE ___WORD *mp = ___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]);
  for (;;)
    {
      ___WORD cur = ___WORD_LOAD_ACQUIRE(mp);
      ___WORD next;
      if ((cur & 3) != ___STILL_MATURE_CLEAN)
        return 0;
      next = (cur & ___STILL_MAJOR_MARK_BIT) | ___STILL_MATURE_DIRTY;
      if (___WORD_CAS_ACQ_REL(mp, cur, next))
        return 1;
    }
#else
  ___WORD cur = base[___STILL_MARK];
  if ((cur & 3) != ___STILL_MATURE_CLEAN)
    return 0;
  base[___STILL_MARK] = (cur & ___STILL_MAJOR_MARK_BIT) | ___STILL_MATURE_DIRTY;
  return 1;
#endif
}


/*
 * Scan each dirty 64-word card recorded in a large still vector's tail bitmap,
 * clipping both ends to the current header length (safe across ##vector-shrink!)
 * and returning the exact number of cards that still point into Beltway survivor
 * space so retained cards count accurately toward the 1/8 dense threshold.
 */
___HIDDEN ___SIZE_TS gc_scan_still_vector_cards
   ___P((___PSD
         ___WORD *base),
        (___PSV
         base)
___PSDKR
___WORD *base;)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___BOOL track_surv =
    (___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0);
  ___WORD *body = base + ___STILL_BODY;
  ___SIZE_TS words = ___HD_WORDS(body[-1]);
  ___SIZE_TS offset = gc_still_card_offset (body);
  ___SIZE_TS n = gc_still_bitmap_words (words);
  ___UWORD *end = gc_still_bitmap_end (base);
  ___SIZE_TS i;
  ___SIZE_TS retained_cards = 0;

  if (base[___STILL_LENGTH] < ___STILL_BODY + words + n)
    n = (base[___STILL_LENGTH] > ___STILL_BODY + words)
        ? (base[___STILL_LENGTH] - (___STILL_BODY + words))
        : 0;

  for (i = 0; i < n; i++)
    {
      ___UWORD *map = end - 1 - i;
      ___UWORD bits = *map;
      ___UWORD keep = 0;
      if (bits == 0)
        continue;
      while (bits != 0)
        {
          unsigned int bit = ___gc_ctz64 (___CAST(___U64, bits));
          ___SIZE_TS card = i * ___WORD_WIDTH + ___CAST(___SIZE_TS, bit);
          ___SIZE_TS lo = (card != 0) ? (card * ___GC_CARD_WORDS - offset) : 0;
          ___SIZE_TS hi = (card + 1) * ___GC_CARD_WORDS - offset;
          bits &= (bits - 1u);
          if (lo >= words)
            break;
          if (hi > words)
            hi = words;
          ___ps->mem.gc_saw_surv_ = 0;
          mark_array (___PSP body + lo, hi - lo);
          if (track_surv && ___ps->mem.gc_saw_surv_ != 0)
            {
              keep |= ___CAST(___UWORD, 1) << bit;
              retained_cards++;
            }
        }
      *map = keep;
    }

  return retained_cards;
}


/*
 * Card-granularity Minor GC Phase-1 scan for large ___STILL ___sWEAK GC hash
 * tables (`words >= ___GC_STILL_BITMAP_MIN_WORDS`).
 *   - Strong tables (`!weak_k && !weak_v`): marks strong key/val slots on dirty
 *     cards in a single pass, updates `KEY_MOVED`, updates survivor-retaining
 *     card bits in place, and skips `reached_gc_hash_tables` completely!
 *   - Weak tables (`weak_k || weak_v`): marks strong slots on dirty cards,
 *     leaves the dirty card bitmap intact for Phase-2 weak-entry sweep in
 *     `process_gc_hash_tables`, tags `base[___STILL_MARK]` with
 *     `MATURE_CLEAN | ___STILL_DIRTY_CARDS`, and returns `*deferred_weak_out = 1`.
 */
___HIDDEN ___SIZE_TS gc_scan_still_gcht_cards
   ___P((___PSD
         ___WORD *base,
         int *deferred_weak_out),
        (___PSV
         base,
         deferred_weak_out)
___PSDKR
___WORD *base;
int *deferred_weak_out;)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___BOOL track_surv =
    (___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0);
  ___WORD *body = base + ___STILL_BODY;
  ___SIZE_TS words = ___HD_WORDS(body[-1]);
  int flags = ___INT(body[___GCHASHTABLE_FLAGS]);
  ___BOOL weak_k =
    ((flags & (___GCHASHTABLE_FLAG_WEAK_KEYS | ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS)) ==
     (___GCHASHTABLE_FLAG_WEAK_KEYS | ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS));
  ___BOOL weak_v = ((flags & ___GCHASHTABLE_FLAG_WEAK_VALS) != 0);
  ___BOOL strong_k = (!weak_k && (flags & ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS) != 0);
  ___BOOL strong_v = (!weak_v);
  ___SIZE_TS offset = gc_still_card_offset (body);
  ___SIZE_TS n = gc_still_bitmap_words (words);
  ___UWORD *end = gc_still_bitmap_end (base);
  ___SIZE_TS i;
  ___SIZE_TS retained_cards = 0;
  ___BOOL key_moved = 0;

  *deferred_weak_out = 0;
  if (base[___STILL_LENGTH] < ___STILL_BODY + words + n)
    n = (base[___STILL_LENGTH] > ___STILL_BODY + words)
        ? (base[___STILL_LENGTH] - (___STILL_BODY + words))
        : 0;

  for (i = 0; i < n; i++)
    {
      ___UWORD *map = end - 1 - i;
      ___UWORD bits = *map;
      ___UWORD keep = 0;
      if (bits == 0)
        continue;
      while (bits != 0)
        {
          unsigned int bit = ___gc_ctz64 (___CAST(___U64, bits));
          ___SIZE_TS card = i * ___WORD_WIDTH + ___CAST(___SIZE_TS, bit);
          ___SIZE_TS lo = (card != 0) ? (card * ___GC_CARD_WORDS - offset) : 0;
          ___SIZE_TS hi = (card + 1) * ___GC_CARD_WORDS - offset;
          ___SIZE_TS idx;
          bits &= (bits - 1u);
          if (lo >= words)
            break;
          if (lo < ___GCHASHTABLE_KEY0)
            lo = ___GCHASHTABLE_KEY0;
          if (hi > words)
            hi = words;
          ___ps->mem.gc_saw_surv_ = 0;
          for (idx = lo; idx < hi; idx++)
            {
              if (((idx - ___GCHASHTABLE_KEY0) & 1) == 0)
                {
                  if (strong_k)
                    {
                      ___SCMOBJ old_k = body[idx];
                      mark_array (___PSP body + idx, 1);
                      if (body[idx] != old_k)
                        key_moved = 1;
                    }
                }
              else if (strong_v)
                {
                  mark_array (___PSP body + idx, 1);
                }
            }
          if (!weak_k && !weak_v && track_surv && ___ps->mem.gc_saw_surv_ != 0)
            {
              keep |= ___CAST(___UWORD, 1) << bit;
              retained_cards++;
            }
        }
      if (!weak_k && !weak_v)
        *map = keep;
    }

  if (key_moved && (flags & ___GCHASHTABLE_FLAG_SCHEME_INDEX) == 0)
    body[___GCHASHTABLE_FLAGS] =
      ___FIXIOR(body[___GCHASHTABLE_FLAGS], ___FIX(___GCHASHTABLE_FLAG_KEY_MOVED));

  if (weak_k || weak_v)
    {
      gc_still_mark_mature_dirty_flags_atomic
        (base, ___STILL_MATURE_CLEAN | ___STILL_DIRTY_CARDS);
      enqueue_reached_gc_hash_table (___PSP body);
      *deferred_weak_out = 1;
      return 0;
    }

  return retained_cards;
}


___HIDDEN void gc_still_finalize_retained_cards
   ___P((___processor_state ___ps,
         ___WORD *base,
         ___SIZE_TS words,
         ___SIZE_TS retained_cards),
        (___ps,
         base,
         words,
         retained_cards)
___processor_state ___ps;
___WORD *base;
___SIZE_TS words;
___SIZE_TS retained_cards;)
{
  ___SIZE_TS dense_card_limit =
    words >> (___GC_STILL_DENSE_SHIFT + ___GC_CARD_SHIFT_WORDS);
  ___WORD dirty_flags;

  if (retained_cards == 0)
    return;
  if (dense_card_limit < 1)
    dense_card_limit = 1;
  if (retained_cards >= dense_card_limit)
    {
      gc_still_clear_tail_bitmap (base);
      dirty_flags = ___STILL_MATURE_DIRTY;
    }
  else
    {
      dirty_flags = ___STILL_MATURE_DIRTY |
                    ___STILL_DIRTY_CARDS |
                    (retained_cards * ___GC_STILL_CARD_COUNT_UNIT);
    }
  gc_still_mark_mature_dirty_flags_atomic (base, dirty_flags);
  gc_record_retained_still_hint (___ps, base);
}


/*
 * Scan a coarse-dirty large mature ___sVECTOR with an embedded tail card bitmap
 * card-by-card during Minor GC, re-specializing retained Beltway survivor
 * references into exact dirty card bits so sparse survivors never keep a
 * multi-megabyte still vector permanently coarse-dirty across Minor GCs.
 */
___HIDDEN ___SIZE_TS gc_scan_still_vector_coarse_cards
   ___P((___PSD
         ___WORD *base),
        (___PSV
         base)
___PSDKR
___WORD *base;)
{
  ___PSGET
  ___WORD *body = base + ___STILL_BODY;
  ___SIZE_TS words = ___HD_WORDS(body[-1]);
  ___SIZE_TS offset = gc_still_card_offset (body);
  ___SIZE_TS n = gc_still_bitmap_words (words);
  ___UWORD *end = gc_still_bitmap_end (base);
  ___SIZE_TS i;
  ___SIZE_TS retained_cards = 0;

  if (base[___STILL_LENGTH] < ___STILL_BODY + words + n)
    n = (base[___STILL_LENGTH] > ___STILL_BODY + words)
        ? (base[___STILL_LENGTH] - (___STILL_BODY + words))
        : 0;

  for (i = 0; i < n; i++)
    {
      ___UWORD *map = end - 1 - i;
      ___UWORD keep = 0;
      unsigned int bit;
      for (bit = 0; bit < ___WORD_WIDTH; bit++)
        {
          ___SIZE_TS card = i * ___WORD_WIDTH + ___CAST(___SIZE_TS, bit);
          ___SIZE_TS lo = (card != 0) ? (card * ___GC_CARD_WORDS - offset) : 0;
          ___SIZE_TS hi = (card + 1) * ___GC_CARD_WORDS - offset;
          if (lo >= words)
            break;
          if (hi > words)
            hi = words;
          ___ps->mem.gc_saw_surv_ = 0;
          mark_array (___PSP body + lo, hi - lo);
          if (___ps->mem.gc_saw_surv_ != 0)
            {
              keep |= ___CAST(___UWORD, 1) << bit;
              retained_cards++;
            }
        }
      *map = keep;
    }

  return retained_cards;
}


/*
 * Single-pass card-granularity scan of a coarse-dirty large strong mature
 * GC hash table with an embedded tail card bitmap during Minor GC. Rebuilds
 * exact dirty card bits for Beltway survivor references instead of leaving
 * the entire multi-megabyte hash table coarse-dirty on subsequent Minor GCs.
 * Weak-key or weak-value tables return *handled_out = 0 so the caller runs
 * the full weak-table scan and enqueue path unchanged.
 */
___HIDDEN ___SIZE_TS gc_scan_still_gcht_coarse_cards
   ___P((___PSD
         ___WORD *base,
         int *handled_out),
        (___PSV
         base,
         handled_out)
___PSDKR
___WORD *base;
int *handled_out;)
{
  ___PSGET
  ___WORD *body = base + ___STILL_BODY;
  ___SIZE_TS words = ___HD_WORDS(body[-1]);
  int flags = ___INT(body[___GCHASHTABLE_FLAGS]);
  ___BOOL weak_k =
    ((flags & (___GCHASHTABLE_FLAG_WEAK_KEYS | ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS)) ==
     (___GCHASHTABLE_FLAG_WEAK_KEYS | ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS));
  ___BOOL weak_v = ((flags & ___GCHASHTABLE_FLAG_WEAK_VALS) != 0);
  ___BOOL strong_k = (!weak_k && (flags & ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS) != 0);
  ___SIZE_TS offset;
  ___SIZE_TS n;
  ___UWORD *end;
  ___SIZE_TS i;
  ___SIZE_TS retained_cards = 0;
  ___BOOL key_moved = 0;

  if (weak_k || weak_v)
    {
      *handled_out = 0;
      return 0;
    }

  *handled_out = 1;
  offset = gc_still_card_offset (body);
  n = gc_still_bitmap_words (words);
  end = gc_still_bitmap_end (base);

  if (base[___STILL_LENGTH] < ___STILL_BODY + words + n)
    n = (base[___STILL_LENGTH] > ___STILL_BODY + words)
        ? (base[___STILL_LENGTH] - (___STILL_BODY + words))
        : 0;

  for (i = 0; i < n; i++)
    {
      ___UWORD *map = end - 1 - i;
      ___UWORD keep = 0;
      unsigned int bit;
      for (bit = 0; bit < ___WORD_WIDTH; bit++)
        {
          ___SIZE_TS card = i * ___WORD_WIDTH + ___CAST(___SIZE_TS, bit);
          ___SIZE_TS lo = (card != 0) ? (card * ___GC_CARD_WORDS - offset) : 0;
          ___SIZE_TS hi = (card + 1) * ___GC_CARD_WORDS - offset;
          ___SIZE_TS idx;
          if (lo >= words)
            break;
          if (lo < ___GCHASHTABLE_KEY0)
            lo = ___GCHASHTABLE_KEY0;
          if (hi > words)
            hi = words;
          if (lo >= hi)
            continue;
          ___ps->mem.gc_saw_surv_ = 0;
          for (idx = lo; idx < hi; idx++)
            {
              if (((idx - ___GCHASHTABLE_KEY0) & 1) == 0)
                {
                  if (strong_k)
                    {
                      ___SCMOBJ old_k = body[idx];
                      mark_array (___PSP body + idx, 1);
                      if (body[idx] != old_k)
                        key_moved = 1;
                    }
                }
              else
                {
                  mark_array (___PSP body + idx, 1);
                }
            }
          if (___ps->mem.gc_saw_surv_ != 0)
            {
              keep |= ___CAST(___UWORD, 1) << bit;
              retained_cards++;
            }
        }
      *map = keep;
    }

  if (key_moved && (flags & ___GCHASHTABLE_FLAG_SCHEME_INDEX) == 0)
    body[___GCHASHTABLE_FLAGS] =
      ___FIXIOR(body[___GCHASHTABLE_FLAGS], ___FIX(___GCHASHTABLE_FLAG_KEY_MOVED));

  return retained_cards;
}


___HIDDEN void gc_scan_mature_still
   ___P((___PSD
         ___WORD *base,
         int evacuating),
        (___PSV
         base,
         evacuating)
___PSDKR
___WORD *base;
int evacuating;)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___BOOL track_surv =
    (___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0);
  ___WORD mark = 0;
  ___WORD head;
  int subtype;
  ___SIZE_TS words;

  if (!evacuating)
    {
      if (!gc_still_try_claim_dirty_mark (base, &mark))
        return;
    }
  else
    {
      mark = gc_still_claim_for_evac (base);
    }

  head = base[___STILL_HEADER];
  subtype = ___HD_SUBTYPE(head);
  words = ___HD_WORDS(head);

  if (!evacuating &&
      (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR ||
       ___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX) &&
      (mark & ___STILL_DIRTY_CARDS) != 0 &&
      subtype == ___sVECTOR)
    {
      ___SIZE_TS retained_cards = gc_scan_still_vector_cards (___PSP base);
      gc_still_finalize_retained_cards (___ps, base, words, retained_cards);
      return;
    }

  if (!evacuating &&
      (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR ||
       ___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX) &&
      (mark & ___STILL_DIRTY_CARDS) != 0 &&
      subtype == ___sWEAK &&
      words != ___WILL_SIZE)
    {
      int deferred_weak = 0;
      ___SIZE_TS retained_cards =
        gc_scan_still_gcht_cards (___PSP base, &deferred_weak);
      if (!deferred_weak)
        gc_still_finalize_retained_cards (___ps, base, words, retained_cards);
      return;
    }

  if (!evacuating &&
      (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR ||
       ___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX) &&
      track_surv &&
      (mark & ___STILL_DIRTY_CARDS) == 0 &&
      gc_still_has_tail_bitmap (base, subtype, words))
    {
      if (subtype == ___sVECTOR)
        {
          ___SIZE_TS retained_cards = gc_scan_still_vector_coarse_cards (___PSP base);
          gc_still_finalize_retained_cards (___ps, base, words, retained_cards);
          return;
        }
      if (subtype == ___sWEAK && words != ___WILL_SIZE)
        {
          int handled = 0;
          ___SIZE_TS retained_cards =
            gc_scan_still_gcht_coarse_cards (___PSP base, &handled);
          if (handled)
            {
              gc_still_finalize_retained_cards (___ps, base, words, retained_cards);
              return;
            }
        }
    }

  /* Whole-object scan or MINOR_EVAC repair: re-zero any pre-existing tail
   * bitmap words so subsequent CLEAN -> DIRTY_CARDS transitions stay O(1). */
  if ((mark & 3) == ___STILL_MATURE_DIRTY)
    gc_still_clear_tail_bitmap (base);
  ___ps->mem.gc_saw_surv_ = 0;
  scan (___PSP base + ___STILL_BODY, head, 0);
  if (track_surv && ___ps->mem.gc_saw_surv_ != 0)
    {
      gc_still_mark_mature_dirty_flags_atomic (base, ___STILL_MATURE_DIRTY);
      gc_record_retained_still_hint (___ps, base);
    }
}


/*
 * Hoist giant dirty/evac mature ___sVECTOR stills (>= 8,192 words) into a
 * VM-wide worklist during STW setup so all active workers scan their cards or
 * slots in parallel via lock-free chunk stealing instead of serializing on the
 * single owning processor.
 */
static inline ___BOOL gc_is_hoisted_minor_giant_still
   ___P((___virtual_machine_state ___vms,
         ___WORD *base),
        (___vms,
         base)
___virtual_machine_state ___vms;
___WORD *base;)
{
  int k;
  int cnt = ___vms->mem.minor_giant_still_count_;
  for (k = 0; k < cnt; k++)
    if (___vms->mem.minor_giant_stills_[k].base == base)
      return 1;
  return 0;
}


static void gc_try_hoist_one_minor_giant_still
   ___P((___virtual_machine_state ___vms,
         ___WORD *base,
         ___BOOL evacuating,
         ___BOOL track_surv),
        (___vms,
         base,
         evacuating,
         track_surv)
___virtual_machine_state ___vms;
___WORD *base;
___BOOL evacuating;
___BOOL track_surv;)
{
  ___WORD head;
  int subtype;
  ___SIZE_TS words;
  ___WORD mark = 0;
  unsigned char mode = 0;
  ___SIZE_TS bm_words = 0;
  ___WORD total_chunks = 0;
  ___gc_minor_giant_still *slot;

  if (base == 0 || ___vms->mem.minor_giant_still_count_ >= ___GC_MINOR_GIANT_STILL_CAP)
    return;

  head = base[___STILL_HEADER];
  subtype = ___HD_SUBTYPE(head);
  if (subtype != ___sVECTOR)
    return;
  words = ___HD_WORDS(head);
  if (words < ___GC_MINOR_GIANT_STILL_MIN_WORDS)
    return;

  if (!evacuating)
    {
      if (!gc_still_try_claim_dirty_mark (base, &mark))
        return;
    }
  else
    {
      if (gc_is_hoisted_minor_giant_still (___vms, base))
        return;
      mark = gc_still_claim_for_evac (base);
    }

  if (!evacuating &&
      (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR ||
       ___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX) &&
      (mark & ___STILL_DIRTY_CARDS) != 0)
    {
      bm_words = gc_still_bitmap_words (words);
      if (base[___STILL_LENGTH] < ___STILL_BODY + words + bm_words)
        bm_words = (base[___STILL_LENGTH] > ___STILL_BODY + words)
                   ? (base[___STILL_LENGTH] - (___STILL_BODY + words))
                   : 0;
      if (bm_words > 0)
        {
          mode = 1;
          total_chunks = ___CAST(___WORD, (bm_words + 3) >> 2);
        }
      else
        {
          mode = 0;
          total_chunks = ___CAST(___WORD, (words + ___GC_MINOR_GIANT_STILL_CHUNK - 1) / ___GC_MINOR_GIANT_STILL_CHUNK);
        }
    }
  else if (!evacuating &&
           (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR ||
            ___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX) &&
           track_surv &&
           (mark & ___STILL_DIRTY_CARDS) == 0 &&
           gc_still_has_tail_bitmap (base, subtype, words))
    {
      bm_words = gc_still_bitmap_words (words);
      if (base[___STILL_LENGTH] < ___STILL_BODY + words + bm_words)
        bm_words = (base[___STILL_LENGTH] > ___STILL_BODY + words)
                   ? (base[___STILL_LENGTH] - (___STILL_BODY + words))
                   : 0;
      if (bm_words > 0)
        {
          mode = 2;
          total_chunks = ___CAST(___WORD, (bm_words + 3) >> 2);
        }
      else
        {
          mode = 0;
          total_chunks = ___CAST(___WORD, (words + ___GC_MINOR_GIANT_STILL_CHUNK - 1) / ___GC_MINOR_GIANT_STILL_CHUNK);
        }
    }
  else
    {
      if ((mark & 3) == ___STILL_MATURE_DIRTY)
        gc_still_clear_tail_bitmap (base);
      mode = 0;
      total_chunks = ___CAST(___WORD, (words + ___GC_MINOR_GIANT_STILL_CHUNK - 1) / ___GC_MINOR_GIANT_STILL_CHUNK);
    }

  slot = &___vms->mem.minor_giant_stills_[___vms->mem.minor_giant_still_count_++];
  slot->base = base;
  slot->mark = mark;
  slot->words = words;
  slot->bm_words = bm_words;
  slot->total_chunks = total_chunks;
  slot->next_chunk = 0;
  slot->rem_chunks = total_chunks;
  slot->retained_cards = 0;
  slot->saw_surv = 0;
  slot->scan_mode = mode;
  slot->evacuating = evacuating ? 1 : 0;
}


___HIDDEN void gc_prepare_minor_giant_stills_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int np = ___vms->processor_count;
  int p;
  ___BOOL evacuating;
  ___BOOL track_surv;

  ___vms->mem.minor_giant_still_count_ = 0;

  if (___vms->mem.gc_is_minor_ == ___GC_MODE_FULL ||
      ___sync_active_count (___vms) <= 1)
    return;

  evacuating = (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR_EVAC);
  track_surv =
    (___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0);

  if (evacuating)
    {
      if (___vms->mem.evac_use_inbound_remset_ != 0 &&
          ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_inbound_still_dirty_) == 0 &&
          ___WORD_LOAD_ACQUIRE(&___vms->mem.still_dirty_any_) == 0)
        return;
      for (p = 0; p < np; p++)
        {
          ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
          ___WORD *base;
          if (pps->mem.still_ptr_count_ == 0)
            continue;
          base = ___CAST(___WORD*, pps->mem.still_objs_);
          while (base != 0)
            {
              gc_try_hoist_one_minor_giant_still (___vms, base, 1, track_surv);
              base = ___CAST(___WORD*, base[___STILL_LINK]);
            }
        }
      return;
    }

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.still_dirty_any_) == 0)
    return;

  {
    ___BOOL any_overflow = 0;
    for (p = 0; p < np; p++)
      {
        if (___gc_u32_load_acquire (
              &___PSTATE_FROM_PROCESSOR_ID(p, ___vms)->mem.gc_still_hints_.overflow) != 0)
          {
            any_overflow = 1;
            break;
          }
      }
    for (p = 0; p < np; p++)
      {
        ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
        if (!any_overflow)
          {
            unsigned int i;
            unsigned int n = pps->mem.gc_still_hints_.count;
            for (i = 0; i < n; i++)
              gc_try_hoist_one_minor_giant_still (___vms, pps->mem.gc_still_hints_.entries[i], 0, track_surv);
          }
        else
          {
            ___WORD *base = ___CAST(___WORD*, pps->mem.still_objs_);
            while (base != 0)
              {
                gc_try_hoist_one_minor_giant_still (___vms, base, 0, track_surv);
                base = ___CAST(___WORD*, base[___STILL_LINK]);
              }
          }
      }
  }
}


static void scan_hoisted_minor_giant_stills
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int cnt = ___vms->mem.minor_giant_still_count_;
  int sidx;
  ___BOOL track_surv;

  if (cnt <= 0)
    return;

  track_surv =
    (___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0);

  for (sidx = 0; sidx < cnt; sidx++)
    {
      ___gc_minor_giant_still *slot = &___vms->mem.minor_giant_stills_[sidx];
      ___WORD *base = slot->base;
      ___WORD *body = base + ___STILL_BODY;
      ___SIZE_TS words = slot->words;
      ___WORD total = slot->total_chunks;
      unsigned char mode = slot->scan_mode;
      ___SIZE_TS offset = (mode != 0) ? gc_still_card_offset (body) : 0;
      ___UWORD *end = (mode != 0) ? gc_still_bitmap_end (base) : 0;

      for (;;)
        {
          ___WORD c;
          ___WORD prev_rem;
#ifndef ___SINGLE_THREADED_VMS
          c = ___WORD_FETCH_ADD_ACQ_REL(&slot->next_chunk, 1);
#else
          c = slot->next_chunk++;
#endif
          if (c >= total)
            break;

          if (mode == 0)
            {
              ___SIZE_TS lo = ___CAST(___SIZE_TS, c) * ___GC_MINOR_GIANT_STILL_CHUNK;
              ___SIZE_TS hi = lo + ___GC_MINOR_GIANT_STILL_CHUNK;
              if (hi > words)
                hi = words;
              ___ps->mem.gc_saw_surv_ = 0;
              if (hi > lo)
                mark_array (___PSP body + lo, hi - lo);
              if (track_surv && ___ps->mem.gc_saw_surv_ != 0)
                ___WORD_STORE_RELEASE(&slot->saw_surv, 1);
            }
          else
            {
              ___SIZE_TS i_lo = ___CAST(___SIZE_TS, c) << 2;
              ___SIZE_TS i_hi = i_lo + 4;
              ___SIZE_TS i;
              ___SIZE_TS local_ret = 0;
              if (i_hi > slot->bm_words)
                i_hi = slot->bm_words;
              for (i = i_lo; i < i_hi; i++)
                {
                  ___UWORD *map = end - 1 - i;
                  ___UWORD keep = 0;
                  if (mode == 1)
                    {
                      ___UWORD bits = *map;
                      if (bits == 0)
                        continue;
                      while (bits != 0)
                        {
                          unsigned int bit = ___gc_ctz64 (___CAST(___U64, bits));
                          ___SIZE_TS card = i * ___WORD_WIDTH + ___CAST(___SIZE_TS, bit);
                          ___SIZE_TS lo = (card != 0) ? (card * ___GC_CARD_WORDS - offset) : 0;
                          ___SIZE_TS hi = (card + 1) * ___GC_CARD_WORDS - offset;
                          bits &= (bits - 1u);
                          if (lo >= words)
                            break;
                          if (hi > words)
                            hi = words;
                          ___ps->mem.gc_saw_surv_ = 0;
                          mark_array (___PSP body + lo, hi - lo);
                          if (track_surv && ___ps->mem.gc_saw_surv_ != 0)
                            {
                              keep |= ___CAST(___UWORD, 1) << bit;
                              local_ret++;
                            }
                        }
                    }
                  else
                    {
                      unsigned int bit;
                      for (bit = 0; bit < ___WORD_WIDTH; bit++)
                        {
                          ___SIZE_TS card = i * ___WORD_WIDTH + ___CAST(___SIZE_TS, bit);
                          ___SIZE_TS lo = (card != 0) ? (card * ___GC_CARD_WORDS - offset) : 0;
                          ___SIZE_TS hi = (card + 1) * ___GC_CARD_WORDS - offset;
                          if (lo >= words)
                            break;
                          if (hi > words)
                            hi = words;
                          ___ps->mem.gc_saw_surv_ = 0;
                          mark_array (___PSP body + lo, hi - lo);
                          if (___ps->mem.gc_saw_surv_ != 0)
                            {
                              keep |= ___CAST(___UWORD, 1) << bit;
                              local_ret++;
                            }
                        }
                    }
                  *map = keep;
                }
              if (local_ret > 0)
                {
#ifndef ___SINGLE_THREADED_VMS
                  ___WORD_FETCH_ADD_ACQ_REL(&slot->retained_cards, ___CAST(___WORD, local_ret));
#else
                  slot->retained_cards += ___CAST(___WORD, local_ret);
#endif
                }
            }

#ifndef ___SINGLE_THREADED_VMS
          prev_rem = ___WORD_FETCH_ADD_ACQ_REL(&slot->rem_chunks, -1);
#else
          prev_rem = slot->rem_chunks--;
#endif
          if (prev_rem == 1)
            {
              if (mode != 0)
                {
                  ___WORD tot_ret = ___WORD_LOAD_ACQUIRE(&slot->retained_cards);
                  if (tot_ret > 0)
                    gc_still_finalize_retained_cards (___ps, base, words, ___CAST(___SIZE_TS, tot_ret));
                }
              else if (track_surv && ___WORD_LOAD_ACQUIRE(&slot->saw_surv) != 0)
                {
                  gc_still_mark_mature_dirty_flags_atomic (base, ___STILL_MATURE_DIRTY);
                  gc_record_retained_still_hint (___ps, base);
                }
            }
        }
    }
}


/*
 * Scan all dirty mature still objects during Minor GC.
 * When no processor overflowed its still hint log, each processor drains its
 * own pairwise-disjoint hint log in O(dirty); otherwise falls back to scanning
 * dirty entries in its own mature still_objs_ list.
 */
___HIDDEN void scan_dirty_mature_stills_from
   ___P((___PSD
         ___processor_state src_ps),
        (___PSV
         src_ps)
___PSDKR
___processor_state src_ps;)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int np = ___vms->processor_count;
  int p;
  ___BOOL any_overflow = 0;

  /* Selective evacuation requires scanning mature still objects unless the
   * two-cycle EVAC_TRACKED inbound RemSet proved zero mature stills point
   * into the tracked cohort (and no mature stills were dirtied since). */
  if (gc_is_minor == ___GC_MODE_MINOR_EVAC)
    {
      ___WORD *base;
      /* O(1) skip when no pointer-bearing stills exist or EVAC_TRACKED proved none point into E. */
      if (src_ps->mem.still_ptr_count_ == 0 ||
          (___vms->mem.evac_use_inbound_remset_ != 0 &&
           ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_inbound_still_dirty_) == 0 &&
           ___WORD_LOAD_ACQUIRE(&___vms->mem.still_dirty_any_) == 0))
        return;
      base = ___CAST(___WORD*, src_ps->mem.still_objs_);
      while (base != 0)
        {
          if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(base[___STILL_HEADER])) &&
              !gc_is_hoisted_minor_giant_still (___vms, base))
            gc_scan_mature_still (___PSP base, 1);
          base = ___CAST(___WORD*, base[___STILL_LINK]);
        }
      return;
    }

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.still_dirty_any_) == 0)
    return;

  if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0))
    ___WORD_STORE_RELEASE(&___vms->mem.evac_inbound_still_dirty_, 1);

  for (p = 0; p < np; p++)
    {
      if (___gc_u32_load_acquire (
            &___PSTATE_FROM_PROCESSOR_ID(p, ___vms)->mem.gc_still_hints_.overflow) != 0)
        {
          any_overflow = 1;
          break;
        }
    }

  if (!any_overflow)
    {
      unsigned int i;
      unsigned int n = src_ps->mem.gc_still_hints_.count;
      for (i = 0; i < n; i++)
        {
          ___WORD *base = src_ps->mem.gc_still_hints_.entries[i];
          if (base != 0)
            gc_scan_mature_still (___PSP base, 0);
        }
    }
  else
    {
      ___WORD *base = ___CAST(___WORD*, src_ps->mem.still_objs_);
      while (base != 0)
        {
          gc_scan_mature_still (___PSP base, 0);
          base = ___CAST(___WORD*, base[___STILL_LINK]);
        }
    }
}


___HIDDEN void scan_dirty_mature_stills
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  /* Drain own gc_still_hints_ in-place (write_cursor <= read_cursor) strictly
   * BEFORE hoisted giant stills append retained hints into entries[]. */
  scan_dirty_mature_stills_from (___PSP ___ps);
  scan_hoisted_minor_giant_stills (___PSPNC);
}

/*---------------------------------------------------------------------------*/

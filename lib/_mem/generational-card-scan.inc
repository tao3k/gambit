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
  unsigned int cidx_base;
  unsigned int cidx_end;
  unsigned int cidx;
  unsigned int re_dirty_until_cidx = 0;

  if (sec == 0 ||
      !(sec->gc_gen == 1 || (sec->gc_gen == 2 && sec->gc_role == 7)) ||
      sec->minor_scan_dirty == 0)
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

  for (cidx = cidx_base; cidx < cidx_end; )
    {
      /* SWAR 8-byte fast skip over clean byte cards. */
      if ((cidx & 7u) == 0u && cidx + 8u <= cidx_end)
        {
          uint64_t chunk;
          memcpy (&chunk, cbytes + cidx, sizeof (chunk));
          if (chunk == 0)
            {
              cidx += 8u;
              continue;
            }
        }

      if (cbytes[cidx] == 0)
        {
          cidx++;
          continue;
        }
      /* On SMP (np > 1), dirty sections only ever allow strictly card-aligned
       * disjoint tail holes (>= align64(minor_scan_words)), so [cidx_base..cidx_end)
       * never overlaps any claimed hole and avoids reading gc_role/major_hole_*. */
      if (___vms->processor_count == 1 && sec->gc_role == 3)
        {
          ___WORD *c_lo = ___CAST(___WORD*,
                                  ___CAST(___UWORD, sec)
                                  + (___CAST(___UWORD, cidx) << (___GC_CARD_SHIFT_WORDS + ___LWS)));
          ___WORD *c_hi = c_lo + ___GC_CARD_WORDS;
          ___WORD *h_lo = half_base + sec->major_hole_start;
          ___WORD *h_hi = half_base + sec->major_hole_end;
          if (c_lo < h_hi && c_hi > h_lo)
            {
              gc_mark_section_dirty_vmstate (___vms, sec);
              cidx++;
              continue;
            }
        }
      cbytes[cidx] = 0;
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
            ___U8_STORE_RELEASE(&cbytes[cidx], 1);
            gc_mark_section_dirty_vmstate (___vms, sec);
          }
      }
      cidx++;
    }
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
      if (sec->gc_role != 1 && sec->gc_role != 2 && sec->gc_role != 3)
        return;
      /* O(1) leaf-section skip: mature sections proven pointer-free at sweep
       * (and never hole-reopened since) cannot point into evacuated blocks. */
      if ((sec->gc_flags & ___GC_SEC_HAS_PTRS) == 0)
        return;
    }
  else if (sec->gc_gen == 2)
    {
      /* In-place Beltway Survivor cohorts survive MINOR_EVAC in place and must
       * also rewrite any pointers targeting evacuated mature sections. */
      if (sec->gc_role != 7)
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

  if (gc_is_minor == ___GC_MODE_MINOR && ___vms->mem.dirty_sec_scan_overflow_ == 0)
    {
      ___WORD k;
      ___WORD n = ___vms->mem.dirty_sec_scan_count_;
      for (k = ___CAST(___WORD, active_rank); k < n; k += ___CAST(___WORD, active_n))
        scan_one_dirty_mature_section (___PSP ___vms, ___vms->mem.dirty_sec_scan_[k]);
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
            if ((sidx % active_n) == active_rank && ss->gc_gen == 2 && ss->gc_role == 7)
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


static inline ___BOOL gc_still_try_claim_dirty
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
      if ((cur & 3) != ___STILL_MATURE_DIRTY)
        return 0;
      next = (cur & ~___CAST(___WORD, 3)) | ___STILL_MATURE_CLEAN;
      if (___WORD_CAS_ACQ_REL(mp, cur, next))
        return 1;
    }
#else
  if ((base[___STILL_MARK] & 3) != ___STILL_MATURE_DIRTY)
    return 0;
  base[___STILL_MARK] =
    (base[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_CLEAN;
  return 1;
#endif
}


static inline void gc_still_mark_mature_dirty_atomic
   ___P((___WORD *base),
        (base)
___WORD *base;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___VOLATILE ___WORD *mp = ___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]);
  for (;;)
    {
      ___WORD cur = ___WORD_LOAD_RELAXED(mp);
      ___WORD next = (cur & ~___CAST(___WORD, 3)) | ___STILL_MATURE_DIRTY;
      if (cur == next || ___WORD_CAS_ACQ_REL(mp, cur, next))
        return;
    }
#else
  base[___STILL_MARK] =
    (base[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_DIRTY;
#endif
}


/*
 * Scan all dirty mature still objects during Minor GC.
 * When no processor overflowed its still hint log, each processor drains its
 * own pairwise-disjoint hint log in O(dirty); otherwise falls back to scanning
 * dirty entries in its own mature still_objs_ list.
 */
___HIDDEN void scan_dirty_mature_stills
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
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
      if (___ps->mem.still_ptr_count_ == 0 ||
          (___vms->mem.evac_use_inbound_remset_ != 0 &&
           ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_inbound_still_dirty_) == 0 &&
           ___WORD_LOAD_ACQUIRE(&___vms->mem.still_dirty_any_) == 0))
        return;
      base = ___CAST(___WORD*, still_objs);
      while (base != 0)
        {
          (void)gc_still_try_claim_dirty (base);
          if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(base[___STILL_HEADER])))
            {
              ___ps->mem.gc_saw_surv_ = 0;
              scan (___PSP base + ___STILL_BODY, base[___STILL_HEADER], 0);
              if ((___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0) && ___ps->mem.gc_saw_surv_ != 0)
                {
                  gc_still_mark_mature_dirty_atomic (base);
                  ___ps->mem.still_surv_retained_ = 1;
                }
            }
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
      unsigned int n = ___ps->mem.gc_still_hints_.count;
      for (i = 0; i < n; i++)
        {
          ___WORD *base = ___ps->mem.gc_still_hints_.entries[i];
          if (base != 0 && gc_still_try_claim_dirty (base))
            {
              ___ps->mem.gc_saw_surv_ = 0;
              scan (___PSP base + ___STILL_BODY, base[___STILL_HEADER], 0);
              if ((___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0) && ___ps->mem.gc_saw_surv_ != 0)
                {
                  gc_still_mark_mature_dirty_atomic (base);
                  ___ps->mem.still_surv_retained_ = 1;
                }
            }
        }
    }
  else
    {
      ___WORD *base = ___CAST(___WORD*, still_objs);
      while (base != 0)
        {
          if (gc_still_try_claim_dirty (base))
            {
              ___ps->mem.gc_saw_surv_ = 0;
              scan (___PSP base + ___STILL_BODY, base[___STILL_HEADER], 0);
              if ((___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0) && ___ps->mem.gc_saw_surv_ != 0)
                {
                  gc_still_mark_mature_dirty_atomic (base);
                  ___ps->mem.still_surv_retained_ = 1;
                }
            }
          base = ___CAST(___WORD*, base[___STILL_LINK]);
        }
    }
}

/*---------------------------------------------------------------------------*/

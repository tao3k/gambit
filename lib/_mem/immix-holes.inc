/*---------------------------------------------------------------------------*/

/*
 * Non-moving Immix mature line/hole management, dead-object coalescing,
 * card-aligned hole-bump promotion, and O(M) dead mature section unlinking.
 * (Mark-bit helpers, trigger pacing, and address predicates live in
 * `_mem/immix-pacing.inc`.)
 */

/* Emit a valid leaf ___sU8VECTOR (___MOVABLE1) filler covering [start_off, end_off). */
static inline void gc_immix_emit_filler
   ___P((___msection *sec,
         ___WORD *half_base,
         ___SIZE_TS start_off,
         ___SIZE_TS end_off),
        (sec,
         half_base,
         start_off,
         end_off)
___msection *sec;
___WORD *half_base;
___SIZE_TS start_off;
___SIZE_TS end_off;)
{
  if (end_off > start_off)
    {
      ___SIZE_TS body_words = end_off - start_off - 1;
      ___WORD *hdr_ptr = half_base + start_off;
      *hdr_ptr = ___MAKE_HD(body_words << ___LWS, ___sU8VECTOR, ___MOVABLE1);
      record_mature_obj_start (sec, hdr_ptr);
    }
}


/* Record a card-aligned >= 512w hole into a section's bounded multi-hole list. */
static inline void gc_immix_push_hole
   ___P((___msection *sec,
         ___SIZE_TS hole_lo,
         ___SIZE_TS hole_hi),
        (sec,
         hole_lo,
         hole_hi)
___msection *sec;
___SIZE_TS hole_lo;
___SIZE_TS hole_hi;)
{
  ___SIZE_TS len;
  if (hole_hi <= hole_lo)
    return;
  len = hole_hi - hole_lo;
  if (len < ___GC_IMMIX_MIN_HOLE_WORDS)
    return;

  if (sec->major_hole_count < ___GC_IMMIX_MAX_HOLES)
    {
      unsigned char idx = sec->major_hole_count++;
      sec->major_hole_starts[idx] = hole_lo;
      sec->major_hole_ends[idx] = hole_hi;
    }
  else
    {
      /* Replace the smallest recorded hole if this hole is strictly larger. */
      int min_i = 0;
      ___SIZE_TS min_len = sec->major_hole_ends[0] - sec->major_hole_starts[0];
      int i;
      for (i = 1; i < ___GC_IMMIX_MAX_HOLES; i++)
        {
          ___SIZE_TS cur_len = sec->major_hole_ends[i] - sec->major_hole_starts[i];
          if (cur_len < min_len)
            {
              min_len = cur_len;
              min_i = i;
            }
        }
      if (len > min_len)
        {
          sec->major_hole_starts[min_i] = hole_lo;
          sec->major_hole_ends[min_i] = hole_hi;
        }
    }
}


/*
 * Coalesce a contiguous dead word run [run_start, run_end) into valid leaf
 * fillers, splitting on 64-word card boundaries when an aligned interior span
 * of >= 512 words is present so Minor GC can hole-bump directly into it.
 */
___HIDDEN void gc_immix_flush_dead_run
   ___P((___msection *sec,
         ___WORD *half_base,
         ___SIZE_TS run_start,
         ___SIZE_TS run_end,
         ___SIZE_TS *best_lo,
         ___SIZE_TS *best_hi),
        (sec,
         half_base,
         run_start,
         run_end,
         best_lo,
         best_hi)
___msection *sec;
___WORD *half_base;
___SIZE_TS run_start;
___SIZE_TS run_end;
___SIZE_TS *best_lo;
___SIZE_TS *best_hi;)
{
  ___SIZE_TS aligned_lo =
    (run_start + (___GC_CARD_WORDS - 1)) & ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
  ___SIZE_TS aligned_hi =
    run_end & ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);

  if (aligned_hi > aligned_lo &&
      (aligned_hi - aligned_lo) >= ___GC_IMMIX_MIN_HOLE_WORDS)
    {
      if (aligned_lo > run_start)
        gc_immix_emit_filler (sec, half_base, run_start, aligned_lo);
      gc_immix_emit_filler (sec, half_base, aligned_lo, aligned_hi);
      if (run_end > aligned_hi)
        gc_immix_emit_filler (sec, half_base, aligned_hi, run_end);

      if (best_lo != 0 && best_hi != 0)
        {
          if ((aligned_hi - aligned_lo) > (*best_hi - *best_lo))
            {
              *best_lo = aligned_lo;
              *best_hi = aligned_hi;
            }
        }
      else
        {
          gc_immix_push_hole (sec, aligned_lo, aligned_hi);
        }
    }
  else
    {
      gc_immix_emit_filler (sec, half_base, run_start, run_end);
    }
}


/*
 * Sweep a mature section non-movingly using its full-section major mark bitmap:
 *   - Rebuilds section_card_starts(sec) cleanly for every surviving object
 *     and every coalesced leaf filler.
 *   - Records up to ___GC_IMMIX_MAX_HOLES (8) >= 512w card-aligned holes plus
 *     any unused virgin tail up to gc_section_cap_words(sec) (full 128,000w).
 *   - Returns exact surviving live word count (0 => 100% dead section).
 */
___HIDDEN ___SIZE_TS gc_immix_coalesce_and_find_hole
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
  ___WORD *half_base = sec->base + sec->active_offset;
  ___SIZE_TS limit = sec->mature_words;
  ___SIZE_TS off = 0;
  ___SIZE_TS live_words = 0;
  ___SIZE_TS dead_start = 0;
  ___BOOL in_dead = 0;
  ___BOOL saw_ptrs = 0;
  ___BOOL saw_weak = 0;

  sec->major_hole_count = 0;
  sec->major_hole_start = 0;
  sec->major_hole_end = 0;

  /* O(bitmap) fast skip for 100%-dead mature sections (avoids touching 512 KiB
   * of dead object headers and card-start tables for sections about to unlink). */
  {
    ___WORD *bits = section_major_mark_bits (sec);
    ___SIZE_TS bm_words = (limit + (___WORD_WIDTH - 1)) / ___WORD_WIDTH;
    ___SIZE_TS bi;
    ___UWORD any_marked = 0;
    for (bi = 0; bi < bm_words; bi++)
      any_marked |= ___CAST(___UWORD, bits[bi]);
    if (any_marked == 0)
      return 0;
  }

  gc_section_reset_card_starts (sec);

  while (off < limit)
    {
      ___WORD head = half_base[off];

      if (___TESTTYPE(head, ___FORW))
        {
          if (!in_dead)
            {
              dead_start = off;
              in_dead = 1;
            }
          off++;
          continue;
        }

      {
        ___SIZE_TS obj_words = 1 + ___HD_WORDS(head);
        if (off + obj_words > limit)
          obj_words = limit - off;

        if (gc_major_mark_bit_test (sec, off))
          {
            if (in_dead)
              {
                gc_immix_flush_dead_run (sec, half_base, dead_start, off, 0, 0);
                in_dead = 0;
              }
            record_mature_obj_start (sec, half_base + off);
            {
              int sub = ___HD_SUBTYPE(head);
              if (___subtype_has_scmobj_ptrs(sub))
                saw_ptrs = 1;
              if (sub == ___sWEAK)
                saw_weak = 1;
            }
            live_words += obj_words;
          }
        else
          {
            if (!in_dead)
              {
                dead_start = off;
                in_dead = 1;
              }
          }

        off += obj_words;
      }
    }

  if (in_dead)
    gc_immix_flush_dead_run (sec, half_base, dead_start, limit, 0, 0);

  /* Also expose any unused virgin tail beyond `limit` up to full section capacity. */
  if (live_words > 0)
    {
      ___SIZE_TS cap_words = gc_section_cap_words (sec);
      ___SIZE_TS aligned_limit =
        (limit + (___GC_CARD_WORDS - 1)) & ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
      if (saw_ptrs)
        sec->gc_flags |= ___GC_SEC_HAS_PTRS;
      else
        sec->gc_flags &= ~___GC_SEC_HAS_PTRS;
      if (!saw_weak)
        sec->gc_flags &= ~___GC_SEC_HAS_WEAK;
      if (aligned_limit < cap_words &&
          (cap_words - aligned_limit) >= ___GC_IMMIX_MIN_HOLE_WORDS)
        {
          if (aligned_limit > limit)
            gc_immix_emit_filler (sec, half_base, limit, aligned_limit);
          sec->mature_words = aligned_limit;
          gc_immix_push_hole (sec, aligned_limit, cap_words);
        }
    }

  return live_words;
}


/*
 * Bounded zero-STW in-place hole recycling for 100%-dead mature sections during
 * CONCURRENT_SWEEP (when unbounded & active_offset == 0): converts `sec` into a
 * single clean full-capacity Immix hole so CONCURRENT_SWEEP -> IDLE finalizes
 * with 0 ms STW Phase D while keeping excess dead sections as gc_role==4 for RSS shrink.
 */
___HIDDEN ___BOOL gc_immix_try_recycle_dead_inplace
   ___P((___virtual_machine_state ___vms,
         ___msection *sec,
         ___SIZE_TS sec_cap),
        (___vms,
         sec,
         sec_cap)
___virtual_machine_state ___vms;
___msection *sec;
___SIZE_TS sec_cap;)
{
  ___WORD prev;
  if (___GSTATE->setup_params.max_heap != 0 ||
      sec->active_offset != 0 ||
      sec_cap < ___GC_IMMIX_MIN_HOLE_WORDS)
    return 0;

  prev =
#ifndef ___SINGLE_THREADED_VMS
    ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_sweep_recycled_dead_, 1);
#else
    ___vms->mem.major_sweep_recycled_dead_++;
#endif
  if (prev >= ___GC_MAX_INPLACE_RECYCLED_DEAD_SECS)
    return 0;

  sec->mature_words = 0;
  sec->gc_flags &= ~(___GC_SEC_HAS_WEAK | ___GC_SEC_HAS_PTRS);
  gc_section_reset_cards (sec);
  gc_section_reset_card_starts (sec);
  sec->major_hole_count = 1;
  sec->major_hole_starts[0] = 0;
  sec->major_hole_ends[0] = sec_cap & ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
  sec->major_hole_start = 0;
  sec->major_hole_end = 0;
  sec->gc_role = 1;
  return 1;
}


/* Non-moving Immix sweep of a single snapshotted mature section. */
___HIDDEN void major_sweep_nm
   ___P((___virtual_machine_state ___vms,
         ___msection *sec,
         ___BOOL allow_inplace_recycle),
        (___vms,
         sec,
         allow_inplace_recycle)
___virtual_machine_state ___vms;
___msection *sec;
___BOOL allow_inplace_recycle;)
{
  ___SIZE_TS live_words = gc_immix_coalesce_and_find_hole (sec);
  ___SIZE_TS sec_cap = gc_section_cap_words (sec);
  ___SIZE_TS hole_words = 0;
  unsigned char hi;

  for (hi = 0; hi < sec->major_hole_count; hi++)
    if (sec->major_hole_ends[hi] > sec->major_hole_starts[hi])
      hole_words += (sec->major_hole_ends[hi] - sec->major_hole_starts[hi]);

  sec->major_snapshot_words = live_words;

  if (live_words == 0)
    {
      if (!allow_inplace_recycle ||
          !gc_immix_try_recycle_dead_inplace (___vms, sec, sec_cap))
        sec->gc_role = 4; /* 100% dead: unlink in Phase D */
    }
  else if ((live_words * 4 < sec->mature_words) ||
           (live_words * 2 < sec->mature_words && sec->major_hole_count == 0) ||
           (live_words * 3 < sec_cap && (live_words + hole_words) * 4 < sec_cap * 3) ||
           (___GSTATE->setup_params.max_heap > 0 &&
            live_words * 4 < sec_cap * 3 &&
            (___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_survivor_ +
             (___vms->processor_count << 2)) >=
              gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                           gc_occupied_words_still_load (___vms))))
    {
      /* Fragmented or sparse mature section: mark for STW evacuation. */
      sec->gc_role = 2;
      sec->major_hole_count = 0;
      sec->major_hole_start = 0;
      sec->major_hole_end = 0;
    }
  else
    {
      sec->gc_role = 1;
    }
  /* Pre-clear the section mark bitmap in parallel right after sweep finishes
   * reading it (when live_words == 0 the O(bitmap) pre-scan already proved all
   * words are zero), eliminating sequential O(M * 16 KB) memset on Async IM. */
  if (live_words > 0)
    gc_major_mark_bits_clear (sec);
  sec->major_mark_bits_clean = 1;
  if (sec->gc_role == 1 && sec->major_hole_count > 0)
    gc_record_hole_sec_vmstate (___vms, sec);
  ___U8_STORE_RELEASE(&sec->major_sweep_state, 2);
}


/*
 * Try to claim an unclaimed mature section with an available >= 512-word
 * card-aligned Immix hole as a Minor GC hole-bump promotion destination.
 *   - IDLE: any mature section with major_hole_count > 0.
 *   - CONCURRENT_MARK: ONLY post-snapshot allocated-BLACK tail holes
 *     (major_mark_epoch != major_epoch_ && major_snapshot_words == 0).
 *   - CONCURRENT_SWEEP: post-snapshot sections OR already-SWEPT sections
 *     (major_sweep_state == 2); NEVER UNSWEPT/SWEEPING sections.
 */
___HIDDEN ___BOOL gc_immix_try_claim_hole_section
   ___P((___processor_state ___ps,
         ___SIZE_TS min_words),
        (___ps,
         min_words)
___processor_state ___ps;
___SIZE_TS min_words;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___msections *ms;
  ___SIZE_TS need = min_words + 4;
  ___WORD phase;
  ___msection *s;
  int rem;

  if (___PTR_LOAD_ACQUIRE(&___vms->mem.the_msections_) == 0 ||
      (___vms->mem.gc_is_minor_ != ___GC_MODE_MINOR &&
       ___vms->mem.gc_is_minor_ != ___GC_MODE_MINOR_EVAC &&
       ___vms->mem.gc_is_minor_ != ___GC_MODE_FULL_IMMIX))
    return 0;

  phase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
  if (phase != ___GC_MAJOR_IDLE &&
      phase != ___GC_MAJOR_CONCURRENT_MARK &&
      phase != ___GC_MAJOR_CONCURRENT_SWEEP)
    return 0;

  /* Lock-free O(1) fast exit when zero mature sections carry holes. */
  if (___WORD_LOAD_ACQUIRE(&___vms->mem.hole_sec_hint_overflow_) == 0 &&
      ___WORD_LOAD_ACQUIRE(&___vms->mem.hole_sec_hint_count_) == 0)
    return 0;

  ALLOC_MEM_LOCK();
  ms = ___vms->mem.the_msections_;
  if (ms == 0)
    {
      ALLOC_MEM_UNLOCK();
      return 0;
    }

  {
    ___BOOL use_hints =
      (___WORD_LOAD_ACQUIRE(&___vms->mem.hole_sec_hint_overflow_) == 0);
    ___WORD hint_cnt = use_hints
      ? ___WORD_LOAD_ACQUIRE(&___vms->mem.hole_sec_hint_count_)
      : 0;
    ___WORD hint_k = 0;

    if (hint_cnt > ___GC_HOLE_SEC_HINT_CAP)
      use_hints = 0;

    s = use_hints ? 0 : ms->head;
    rem = use_hints ? 0 : ___vms->mem.nb_msections_mature_;
    for (;;)
      {
        if (use_hints)
          {
            if (hint_k >= hint_cnt)
              break;
            s = ___CAST(___msection*,
              ___WORD_LOAD_ACQUIRE(
                ___CAST(___VOLATILE ___WORD*, &___vms->mem.hole_sec_hints_[hint_k++])));
            if (s == 0)
              continue;
          }
        else
          {
            if (rem <= 0 || s == 0)
              break;
          }

        {
          ___BOOL is_evac = (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR_EVAC);
          ___BOOL post_snapshot =
            (s->major_mark_epoch != ___vms->mem.major_epoch_ &&
             s->major_snapshot_words == 0);
          ___BOOL phase_ok =
            (phase == ___GC_MAJOR_IDLE) ||
            (phase == ___GC_MAJOR_CONCURRENT_MARK && post_snapshot) ||
            (phase == ___GC_MAJOR_CONCURRENT_SWEEP &&
             (post_snapshot || ___U8_LOAD_ACQUIRE(&s->major_sweep_state) == 2));
          if (phase_ok &&
              !is_evac &&
              s->gc_gen == 1 &&
              s->gc_role == 1 &&
              s->major_hole_count > 0)
            {
              ___SIZE_TS dirty_tail_lo =
                (s->minor_scan_words + (___GC_CARD_WORDS - 1)) &
                ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
              ___BOOL require_disjoint_tail =
                (s->minor_scan_dirty != 0 && ___vms->processor_count > 1);
              int hit = -1;
              int j;
              for (j = ___CAST(int, s->major_hole_count) - 1; j >= 0; j--)
                {
                  /* On any pre-GC dirty mature section, only claim strictly
                   * card-aligned tail holes (>= align64(minor_scan_words)) so
                   * parallel dirty-card scanning of [0..minor_scan_words) is
                   * 100% word- and card-disjoint from hole-bump promotion. */
                  if (s->minor_scan_dirty != 0 &&
                      s->major_hole_starts[j] < dirty_tail_lo)
                    continue;
                  if (require_disjoint_tail &&
                      s->major_hole_ends[j] <= s->mature_words)
                    continue;
                  if (s->major_hole_ends[j] > s->major_hole_starts[j] &&
                      (s->major_hole_ends[j] - s->major_hole_starts[j]) >= need)
                    {
                      hit = j;
                      break;
                    }
                }

              if (hit >= 0)
                {
                  unsigned char last = --s->major_hole_count;
                  ___SIZE_TS h_lo = s->major_hole_starts[hit];
                  ___SIZE_TS h_hi = s->major_hole_ends[hit];
                  ___WORD *half_base = s->base + s->active_offset;
                  ___SIZE_TS card_lo =
                    (___CAST(___UWORD, half_base + h_lo) & ___GC_MSECTION_ALIGN_MASK)
                    >> (___GC_CARD_SHIFT_WORDS + ___LWS);
                  ___SIZE_TS card_count = (h_hi - h_lo) >> ___GC_CARD_SHIFT_WORDS;
                  ___U8 *starts = section_card_starts (s);

                  if (___CAST(unsigned char, hit) != last)
                    {
                      s->major_hole_starts[hit] = s->major_hole_starts[last];
                      s->major_hole_ends[hit] = s->major_hole_ends[last];
                    }

                  s->major_hole_start = h_lo;
                  s->major_hole_end = h_hi;
                  ___U8_STORE_RELEASE(&s->gc_role, 3);
                  if ((s->gc_flags & ___GC_SEC_HAS_PTRS) == 0)
                    s->gc_flags |= ___GC_SEC_HAS_PTRS;
                  ALLOC_MEM_UNLOCK();

                  if (card_count > 0 && card_lo + card_count <= ___GC_MSECTION_CARDS)
                    memset (starts + card_lo, ___GC_CARD_NO_OBJ_START, card_count);

                  heap_msection = s;
                  ___GC_SET_ALLOC_MSECTION_BASE (___ps, 0);
                  alloc_heap_start = half_base + h_lo;
                  alloc_heap_limit = half_base + h_hi;
                  alloc_heap_ptr = alloc_heap_start;
                  return 1;
                }
            }
        }
        if (!use_hints)
          {
            s = s->next;
            rem--;
          }
      }
  }

  ALLOC_MEM_UNLOCK();
  return 0;
}


/*
 * Seal a mature Immix hole-bump promotion section: cover unused words with
 * valid leaf filler headers and preserve any remaining >= 512-word card-aligned
 * sub-hole (both for interior Major-sweep holes and tail holes of partially
 * filled promotion sections) so tiny Minor-GC promotions pack densely into
 * existing mature sections instead of consuming fresh 1 MiB sections.
 */
___HIDDEN void gc_immix_seal_hole_section
   ___P((___virtual_machine_state ___vms,
         ___msection *sec,
         ___WORD *used_end),
        (___vms,
         sec,
         used_end)
___virtual_machine_state ___vms;
___msection *sec;
___WORD *used_end;)
{
  ___WORD *half_base = sec->base + sec->active_offset;
  ___WORD *hole_start_ptr = half_base + sec->major_hole_start;
  if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0))
    gc_record_evac_inbound_vmstate (___vms, sec);
  ___WORD *hole_end_ptr = half_base + sec->major_hole_end;
  ___BOOL is_tail_hole = (sec->major_hole_end > sec->mature_words);
  ___SIZE_TS promoted = 0;
  ___SIZE_TS rem_lo = 0;
  ___SIZE_TS rem_hi = 0;

  if (is_tail_hole)
    {
      if (used_end > hole_start_ptr + 1)
        {
          ___SIZE_TS used_off = ___CAST(___SIZE_TS, used_end - half_base);
          ___SIZE_TS aligned_next =
            (used_off + (___GC_CARD_WORDS - 1)) & ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
          ___SIZE_TS old_mature = sec->mature_words;

          if (aligned_next < sec->major_hole_end &&
              (sec->major_hole_end - aligned_next) >= ___GC_IMMIX_MIN_HOLE_WORDS)
            {
              if (aligned_next > used_off)
                gc_immix_emit_filler (sec, half_base, used_off, aligned_next);
              sec->mature_words = aligned_next;
              rem_lo = aligned_next;
              rem_hi = sec->major_hole_end;
            }
          else
            {
              sec->mature_words = used_off;
            }

          if (sec->mature_words > old_mature)
            promoted = sec->mature_words - old_mature;
        }
      else
        {
          /* Zero objects promoted into this tail hole: preserve untouched tail. */
          rem_lo = sec->major_hole_start;
          rem_hi = sec->major_hole_end;
        }
    }
  else
    {
      if (used_end > hole_start_ptr + 1)
        {
          promoted = ___CAST(___SIZE_TS, used_end - (hole_start_ptr + 1));
          if (used_end < hole_end_ptr)
            {
              ___SIZE_TS start_off = ___CAST(___SIZE_TS, used_end - half_base);
              gc_immix_flush_dead_run (sec, half_base, start_off, sec->major_hole_end,
                                       &rem_lo, &rem_hi);
            }
        }
      else
        {
          /* Zero objects promoted; restore valid leaf filler over the hole. */
          gc_immix_emit_filler (sec, half_base, sec->major_hole_start, sec->major_hole_end);
          rem_lo = sec->major_hole_start;
          rem_hi = sec->major_hole_end;
        }
    }

#ifndef ___SINGLE_THREADED_VMS
  ___SPINLOCK_LOCK(___vms->mem.alloc_mem_lock_);
#endif
  ___vms->mem.occupied_words_mature_movable_ += promoted;
  if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_SWEEP)
    {
      if (sec->major_mark_epoch == ___vms->mem.major_epoch_)
        sec->major_snapshot_words += promoted;
      if (promoted > 0)
        {
#ifndef ___SINGLE_THREADED_VMS
          ___WORD_FETCH_ADD_RELEASE(&___vms->mem.major_sweep_live_words_,
                                    ___CAST(___WORD, promoted));
#else
          ___vms->mem.major_sweep_live_words_ += ___CAST(___WORD, promoted);
#endif
        }
    }
  ___SIZE_TS hole_start_off = sec->major_hole_start;
  ___SIZE_TS hole_end_off = sec->major_hole_end;
  sec->major_hole_start = 0;
  sec->major_hole_end = 0;
  if (rem_hi > rem_lo)
    gc_immix_push_hole (sec, rem_lo, rem_hi);
  if (sec->major_hole_count > 0)
    gc_record_hole_sec_vmstate (___vms, sec);
  if (___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0)
    {
      unsigned int c_lo = 0;
      unsigned int c_hi = ___GC_MSECTION_CARDS;
      unsigned int c;
      if (is_tail_hole && sec->minor_scan_dirty != 0 && ___vms->processor_count > 1)
        {
          c_lo = ___CAST(unsigned int,
                         (___CAST(___UWORD, half_base + hole_start_off) & ___GC_MSECTION_ALIGN_MASK)
                         >> (___GC_CARD_SHIFT_WORDS + ___LWS));
          c_hi = ___CAST(unsigned int,
                         ((___CAST(___UWORD, half_base + hole_end_off - 1) & ___GC_MSECTION_ALIGN_MASK)
                          >> (___GC_CARD_SHIFT_WORDS + ___LWS)) + 1u);
          if (c_hi > ___GC_MSECTION_CARDS)
            c_hi = ___GC_MSECTION_CARDS;
        }
      for (c = c_lo; c < c_hi; c++)
        if (___U8_LOAD_RELAXED(&sec->card_bytes[c]) != 0)
          {
            gc_mark_section_dirty_vmstate (___vms, sec);
            break;
          }
    }
  ___U8_STORE_RELEASE(&sec->gc_role, 1);
#ifndef ___SINGLE_THREADED_VMS
  ___SPINLOCK_UNLOCK(___vms->mem.alloc_mem_lock_);
#endif
}


/*
 * Unlink a dead mature section `s` from the mature prefix and append it to
 * the free young tail in O(1), decrementing nb_msections_mature_.
 */
___HIDDEN void gc_immix_unlink_dead_mature_section
   ___P((___virtual_machine_state ___vms,
         ___msection *s),
        (___vms,
         s)
___virtual_machine_state ___vms;
___msection *s;)
{
  ___msections *ms = ___vms->mem.the_msections_;

  if (s == 0 || ms == 0 || s->gc_gen != 1)
    return;

  if (s->prev != 0)
    s->prev->next = s->next;
  else
    ms->head = s->next;

  if (s->next != 0)
    s->next->prev = s->prev;
  else
    ms->tail = s->prev;

  /* Append as clean free young section at ms->tail. */
  s->prev = ms->tail;
  s->next = 0;
  if (ms->tail != 0)
    ms->tail->next = s;
  else
    ms->head = s;
  ms->tail = s;

  gc_msection_reset_to_virgin_young (s, 1);

  if (___vms->mem.nb_msections_mature_ > 0)
    ___vms->mem.nb_msections_mature_--;

  if (___vms->mem.young_head_ == 0)
    ___vms->mem.young_head_ = s;
}


/*
 * Post-Minor upgrade of a freshly promoted lower-half (active_offset == 0)
 * mature section to full 1 MiB span (gc_full_span = 1): once copying from the
 * dead upper half has completed, expose [aligned_next .. ___MSECTION_SIZE) as
 * a card-aligned Immix hole so mature sections achieve 100% space utilization.
 */
___HIDDEN void gc_upgrade_promoted_full_span
   ___P((___virtual_machine_state ___vms,
         ___msection *s),
        (___vms,
         s)
___virtual_machine_state ___vms;
___msection *s;)
{
  if (s->gc_full_span == 0 &&
      s->active_offset == 0 &&
      gc_policy_allow_full_span_mature (
        ___GSTATE->setup_params.max_heap,
        ___vms->mem.custom_msection_alloc_ != 0,
        gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                     gc_occupied_words_still_load (___vms)),
        ___vms->processor_count))
    {
      ___SIZE_TS aligned_next =
        (s->mature_words + (___GC_CARD_WORDS - 1)) &
        ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
      if (aligned_next < ___MSECTION_SIZE &&
          (___MSECTION_SIZE - aligned_next) >= ___GC_IMMIX_MIN_HOLE_WORDS)
        {
          if (aligned_next > s->mature_words)
            gc_immix_emit_filler (s, s->base, s->mature_words, aligned_next);
          s->mature_words = aligned_next;
          s->gc_full_span = 1;
          s->major_hole_count = 0;
          s->major_hole_start = 0;
          s->major_hole_end = 0;
          gc_immix_push_hole (s, aligned_next, ___MSECTION_SIZE);
          gc_record_hole_sec_vmstate (___vms, s);
        }
    }
}

/*---------------------------------------------------------------------------*/

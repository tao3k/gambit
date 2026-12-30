/*---------------------------------------------------------------------------*/

/*
 * Canonical Line-Bitmap Immix Multi-Hole Allocation, Sealing & Yield Evacuation:
 *   - Lock-free intra-section multi-hole cursor bump (`gc_immix_try_advance_hole_in_section`).
 *   - 3-bit epoch-parity `card_bytes` interior hole unlock across UP & SMP
 *     (`gc_immix_try_claim_hole_section`).
 *   - Single-lock multi-hole promotion sealing (`gc_immix_seal_hole_section`,
 *     `gc_immix_seal_fresh_promo_section`).
 *   - 16-bin live-density yield-ordered evacuation batch selector
 *     (`gc_immix_select_evac_batch_by_yield`).
 */

/*
 * Locally seal the currently active hole `[sec->major_hole_start, sec->major_hole_end)`
 * owned by a `gc_role == 3` processor at `used_end`:
 *   - Accumulates net promoted words into `sec->immix_promoted_acc` and exact
 *     object words into `sec->mature_obj_words`.
 *   - Emits valid leaf fillers over unused tail words and re-exposes any remaining
 *     `>= 1`-line aligned sub-hole directly in `sec->immix_line_bits[]`.
 */
static inline void gc_immix_seal_active_hole_span
   ___P((___msection *sec,
         ___WORD *used_end,
         ___SIZE_TS promo_chunk_words),
        (sec,
         used_end,
         promo_chunk_words)
___msection *sec;
___WORD *used_end;
___SIZE_TS promo_chunk_words;)
{
  ___WORD *half_base = sec->base + sec->active_offset;
  ___WORD *hole_start_ptr = half_base + sec->major_hole_start;
  ___WORD *hole_end_ptr = half_base + sec->major_hole_end;
  ___BOOL is_tail_hole = (sec->major_hole_end > sec->mature_words);
  ___SIZE_TS promoted = 0;
  ___SIZE_TS obj_added = 0;

  if (is_tail_hole)
    {
      ___SIZE_TS old_mature = sec->mature_words;

      if (used_end > hole_start_ptr + 1)
        {
          ___SIZE_TS used_off = ___CAST(___SIZE_TS, used_end - half_base);
          ___SIZE_TS span_used = ___CAST(___SIZE_TS, used_end - hole_start_ptr);
          ___SIZE_TS aligned_next =
            (used_off + (___GC_CARD_WORDS - 1)) & ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);

          obj_added = (span_used > promo_chunk_words) ? (span_used - promo_chunk_words) : 0;
          if (aligned_next < old_mature)
            {
              gc_immix_flush_dead_run (sec, half_base, used_off, old_mature, 1);
              if ((sec->major_hole_end - old_mature) >= ___GC_IMMIX_MIN_HOLE_WORDS)
                gc_immix_line_mark_avail_range (
                  sec,
                  half_base,
                  ___CAST(unsigned int, old_mature >> ___GC_CARD_SHIFT_WORDS),
                  ___CAST(unsigned int, sec->major_hole_end >> ___GC_CARD_SHIFT_WORDS));
              promoted = ___CAST(___SIZE_TS, used_end - (hole_start_ptr + 1));
            }
          else
            {
              if (aligned_next <= sec->major_hole_end)
                {
                  if (aligned_next > used_off)
                    gc_immix_emit_filler (sec, half_base, used_off, aligned_next);
                  sec->mature_words = aligned_next;
                  if ((sec->major_hole_end - aligned_next) >= ___GC_IMMIX_MIN_HOLE_WORDS)
                    gc_immix_line_mark_avail_range (
                      sec,
                      half_base,
                      ___CAST(unsigned int, aligned_next >> ___GC_CARD_SHIFT_WORDS),
                      ___CAST(unsigned int, sec->major_hole_end >> ___GC_CARD_SHIFT_WORDS));
                }
              else
                {
                  sec->mature_words = used_off;
                }

              if (sec->mature_words > old_mature)
                promoted = sec->mature_words - old_mature;
              if (old_mature > sec->major_hole_start)
                promoted += (old_mature - sec->major_hole_start);
            }
        }
      else
        {
          if (sec->major_hole_start < old_mature)
            gc_immix_emit_filler (sec, half_base, sec->major_hole_start, old_mature);
          gc_immix_line_mark_avail_range (
            sec,
            half_base,
            ___CAST(unsigned int, sec->major_hole_start >> ___GC_CARD_SHIFT_WORDS),
            ___CAST(unsigned int, sec->major_hole_end >> ___GC_CARD_SHIFT_WORDS));
        }
    }
  else
    {
      if (used_end > hole_start_ptr + 1)
        {
          ___SIZE_TS span_used = ___CAST(___SIZE_TS, used_end - hole_start_ptr);
          promoted = ___CAST(___SIZE_TS, used_end - (hole_start_ptr + 1));
          obj_added = (span_used > promo_chunk_words) ? (span_used - promo_chunk_words) : 0;
          if (used_end < hole_end_ptr)
            {
              ___SIZE_TS start_off = ___CAST(___SIZE_TS, used_end - half_base);
              gc_immix_flush_dead_run (sec, half_base, start_off, sec->major_hole_end, 1);
            }
        }
      else
        {
          gc_immix_emit_filler (sec, half_base, sec->major_hole_start, sec->major_hole_end);
          gc_immix_line_mark_avail_range (
            sec,
            half_base,
            ___CAST(unsigned int, sec->major_hole_start >> ___GC_CARD_SHIFT_WORDS),
            ___CAST(unsigned int, sec->major_hole_end >> ___GC_CARD_SHIFT_WORDS));
        }
    }

  sec->immix_promoted_acc += promoted;
  sec->mature_obj_words += obj_added;
}


/*
 * Lock-free intra-section multi-hole cursor advance:
 * While processor `___ps` exclusively owns `sec` (`gc_role == 3`), seals the
 * filled hole locally and advances `sec->immix_line_cursor` to the next hole
 * in the SAME 1 MiB section with ZERO `ALLOC_MEM_LOCK()` round-trips.
 */
___HIDDEN ___BOOL gc_immix_try_advance_hole_in_section
   ___P((___processor_state ___ps,
         ___msection *sec,
         ___WORD *used_end,
         ___SIZE_TS min_words),
        (___ps,
         sec,
         used_end,
         min_words)
___processor_state ___ps;
___msection *sec;
___WORD *used_end;
___SIZE_TS min_words;)
{
  ___SIZE_TS need = min_words + 4;
  unsigned int need_lines =
    ___CAST(unsigned int, (need + (___GC_CARD_WORDS - 1)) >> ___GC_CARD_SHIFT_WORDS);
  unsigned int l0 = 0u;
  unsigned int l1 = 0u;
  unsigned int first_avail = 0u;

  if (need_lines < ___GC_IMMIX_MIN_HOLE_LINES)
    need_lines = ___GC_IMMIX_MIN_HOLE_LINES;
  if (___gc_u16_load_relaxed (&sec->immix_hole_lines) < need_lines)
    return 0;

    if (!gc_immix_find_avail_hole_run (sec, sec->immix_line_cursor, need_lines,
                                       &l0, &l1, &first_avail))
      {
        if (sec->immix_line_cursor == 0u ||
            !gc_immix_find_avail_hole_run (sec, 0u, need_lines,
                                           &l0, &l1, &first_avail))
          return 0;
      }

  gc_immix_seal_active_hole_span (sec, used_end, ___ps->mem.promo_chunk_words_);
  gc_immix_line_consume_range (sec, l0, l1);
  sec->immix_line_cursor =
    ___CAST(unsigned short, (l0 == first_avail) ? l1 : first_avail);
  sec->major_hole_start = ___CAST(___SIZE_TS, l0) << ___GC_CARD_SHIFT_WORDS;
  sec->major_hole_end   = ___CAST(___SIZE_TS, l1) << ___GC_CARD_SHIFT_WORDS;

  {
    ___WORD *half_base = sec->base + sec->active_offset;
    unsigned int cidx_base = ___CAST(unsigned int,
      (___CAST(___UWORD, half_base) & ___GC_MSECTION_ALIGN_MASK)
      >> (___GC_CARD_SHIFT_WORDS + ___LWS));
    ___U8 *starts = section_card_starts (sec);
    if (l1 > l0 && cidx_base + l1 <= ___GC_MSECTION_CARDS)
      memset (starts + cidx_base + l0, ___GC_CARD_NO_OBJ_START, ___CAST(size_t, l1 - l0));
    alloc_heap_start = half_base + sec->major_hole_start;
    alloc_heap_limit = half_base + sec->major_hole_end;
    alloc_heap_ptr = alloc_heap_start;
    ___ps->mem.promo_chunk_words_ = 0;
  }
  return 1;
}


/*
 * Claim an unclaimed mature section with an available card-aligned Immix hole
 * (both interior and tail holes unlocked on clean AND dirty mature sections
 * via 3-bit epoch-parity `card_bytes`) as a Minor/Full-Immix bump destination.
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
  unsigned int need_lines =
    ___CAST(unsigned int, (need + (___GC_CARD_WORDS - 1)) >> ___GC_CARD_SHIFT_WORDS);
  unsigned int min_sec_lines;
  ___WORD phase;
  ___msection *s;
  int rem;

  if (need_lines < ___GC_IMMIX_MIN_HOLE_LINES)
    need_lines = ___GC_IMMIX_MIN_HOLE_LINES;
  min_sec_lines =
    (___GSTATE->setup_params.max_heap == 0 && need_lines < ___GC_IMMIX_MIN_CLAIM_LINES)
    ? ___GC_IMMIX_MIN_CLAIM_LINES
    : need_lines;

  if (___PTR_LOAD_ACQUIRE(&___vms->mem.the_msections_) == 0 ||
      (___vms->mem.gc_is_minor_ != ___GC_MODE_MINOR &&
       ___vms->mem.gc_is_minor_ != ___GC_MODE_FULL_IMMIX))
    return 0;

  phase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
  if (phase != ___GC_MAJOR_IDLE &&
      phase != ___GC_MAJOR_CONCURRENT_MARK &&
      phase != ___GC_MAJOR_CONCURRENT_SWEEP)
    return 0;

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
          ___BOOL post_snapshot = (phase == ___GC_MAJOR_IDLE) ? 1 :
            (___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &s->major_mark_epoch)) !=
               ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &___vms->mem.major_epoch_)) &&
             ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &s->major_snapshot_words)) == 0);
          ___BOOL phase_ok =
            (phase == ___GC_MAJOR_IDLE) ||
            (phase == ___GC_MAJOR_CONCURRENT_MARK && post_snapshot) ||
            (phase == ___GC_MAJOR_CONCURRENT_SWEEP &&
             (post_snapshot || ___U8_LOAD_ACQUIRE(&s->major_sweep_state) == 2));

          if (phase_ok &&
              ___U8_LOAD_RELAXED(&s->gc_gen) == 1 &&
              ___U8_LOAD_ACQUIRE(&s->gc_role) == 1 &&
              ___gc_u16_load_relaxed (&s->immix_hole_lines) >= min_sec_lines)
            {
              unsigned int l0 = 0u;
              unsigned int l1 = 0u;
              unsigned int first_avail = 0u;
              ___BOOL found_run =
                gc_immix_find_avail_hole_run (s, s->immix_line_cursor, need_lines,
                                              &l0, &l1, &first_avail);
              if (!found_run && s->immix_line_cursor > 0u)
                found_run =
                  gc_immix_find_avail_hole_run (s, 0u, need_lines,
                                                &l0, &l1, &first_avail);
              if (found_run)
                {
                  ___WORD *half_base = s->base + s->active_offset;
                  unsigned int cidx_base = ___CAST(unsigned int,
                    (___CAST(___UWORD, half_base) & ___GC_MSECTION_ALIGN_MASK)
                    >> (___GC_CARD_SHIFT_WORDS + ___LWS));
                  ___U8 *starts = section_card_starts (s);

                  gc_immix_line_consume_range (s, l0, l1);
                  s->immix_line_cursor =
                    ___CAST(unsigned short, (l0 == first_avail) ? l1 : first_avail);
                  s->major_hole_start = ___CAST(___SIZE_TS, l0) << ___GC_CARD_SHIFT_WORDS;
                  s->major_hole_end   = ___CAST(___SIZE_TS, l1) << ___GC_CARD_SHIFT_WORDS;
                  s->immix_promoted_acc = 0;
                  ___U8_STORE_RELEASE(&s->gc_role, 3);
                  if ((s->gc_flags & ___GC_SEC_HAS_PTRS) == 0)
                    s->gc_flags |= ___GC_SEC_HAS_PTRS;
                  ALLOC_MEM_UNLOCK();

                  if (l1 > l0 && cidx_base + l1 <= ___GC_MSECTION_CARDS)
                    memset (starts + cidx_base + l0, ___GC_CARD_NO_OBJ_START, ___CAST(size_t, l1 - l0));

                  heap_msection = s;
                  ___GC_SET_ALLOC_MSECTION_BASE (___ps, 0);
                  alloc_heap_start = half_base + s->major_hole_start;
                  alloc_heap_limit = half_base + s->major_hole_end;
                  alloc_heap_ptr = alloc_heap_start;
                  ___ps->mem.promo_chunk_words_ = 0;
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
 * Finalize a `gc_role == 3` Immix hole-bump section and flush accumulated
 * promoted words across all holes bumped within `sec` under a single lock trip.
 */
___HIDDEN void gc_immix_seal_hole_section
   ___P((___virtual_machine_state ___vms,
         ___msection *sec,
         ___WORD *used_end,
         ___SIZE_TS promo_chunk_words),
        (___vms,
         sec,
         used_end,
         promo_chunk_words)
___virtual_machine_state ___vms;
___msection *sec;
___WORD *used_end;
___SIZE_TS promo_chunk_words;)
{
  ___SIZE_TS promoted;
  if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0))
    gc_record_evac_inbound_vmstate (___vms, sec);

  gc_immix_seal_active_hole_span (sec, used_end, promo_chunk_words);
  promoted = sec->immix_promoted_acc;
  sec->immix_promoted_acc = 0;
  sec->major_hole_start = 0;
  sec->major_hole_end = 0;

#ifndef ___SINGLE_THREADED_VMS
  ___SPINLOCK_LOCK(___vms->mem.alloc_mem_lock_);
#endif
  ___vms->mem.occupied_words_mature_movable_ += promoted;
  if (promoted > 0)
    sec->gc_flags &= ~___GC_SEC_POST_SNAP_SCANNED;
  if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_SWEEP)
    {
      if (___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &sec->major_mark_epoch)) ==
          ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &___vms->mem.major_epoch_)))
        ___WORD_STORE_RELAXED(
          ___CAST(___VOLATILE ___WORD*, &sec->major_snapshot_words),
          ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &sec->major_snapshot_words)) +
          ___CAST(___WORD, promoted));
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
  if (___gc_u16_load_relaxed (&sec->immix_hole_lines) > 0)
    gc_record_hole_sec_vmstate (___vms, sec);
  if (___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0)
    {
      ___U8 promo_bit = gc_card_promo_dirty_mask (___vms);
      unsigned int c;
      for (c = 0; c < ___GC_MSECTION_CARDS; c += 8u)
        {
          ___U8 chunk8 = ___CAST(___U8,
            ___U8_LOAD_RELAXED(&sec->card_bytes[c + 0u]) |
            ___U8_LOAD_RELAXED(&sec->card_bytes[c + 1u]) |
            ___U8_LOAD_RELAXED(&sec->card_bytes[c + 2u]) |
            ___U8_LOAD_RELAXED(&sec->card_bytes[c + 3u]) |
            ___U8_LOAD_RELAXED(&sec->card_bytes[c + 4u]) |
            ___U8_LOAD_RELAXED(&sec->card_bytes[c + 5u]) |
            ___U8_LOAD_RELAXED(&sec->card_bytes[c + 6u]) |
            ___U8_LOAD_RELAXED(&sec->card_bytes[c + 7u]));
          if ((chunk8 & promo_bit) != 0)
            {
              gc_mark_section_dirty_vmstate (___vms, sec);
              break;
            }
        }
    }
  ___U8_STORE_RELEASE(&sec->gc_role, 1);
#ifndef ___SINGLE_THREADED_VMS
  ___SPINLOCK_UNLOCK(___vms->mem.alloc_mem_lock_);
#endif
}


/*
 * Seal a freshly promoted `gc_role == 1` section `hm`, recording exact
 * `mature_obj_words` and exposing any remaining `>= 1`-line aligned tail as a
 * recyclable Immix hole in `hm->immix_line_bits[]`.
 */
___HIDDEN void gc_immix_seal_fresh_promo_section
   ___P((___virtual_machine_state ___vms,
         ___msection *hm,
         ___WORD *start_ptr,
         ___WORD *used_ptr,
         ___SIZE_TS promo_chunk_words,
         ___BOOL record_hint_now),
        (___vms,
         hm,
         start_ptr,
         used_ptr,
         promo_chunk_words,
         record_hint_now)
___virtual_machine_state ___vms;
___msection *hm;
___WORD *start_ptr;
___WORD *used_ptr;
___SIZE_TS promo_chunk_words;
___BOOL record_hint_now;)
{
  ___SIZE_TS used_off = ___CAST(___SIZE_TS, used_ptr - start_ptr);
  ___SIZE_TS cap_words = gc_section_cap_words (hm);
  ___SIZE_TS aligned_next =
    (used_off + (___GC_CARD_WORDS - 1)) & ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);

  gc_immix_reset_section_holes (hm);
  hm->mature_obj_words =
    (used_off > promo_chunk_words) ? (used_off - promo_chunk_words) : 0;
  ___U8_STORE_RELAXED(&hm->immix_has_shrunk, 0);
#if ___WS == 8
  hm->immix_swept_valid = 2;
#else
  hm->immix_swept_valid = 0;
#endif

  if (aligned_next <= cap_words)
    {
      if (aligned_next > used_off)
        gc_immix_emit_filler (hm, start_ptr, used_off, aligned_next);
      hm->mature_words = aligned_next;
      if ((cap_words - aligned_next) >= ___GC_IMMIX_MIN_HOLE_WORDS)
        {
          gc_immix_line_mark_avail_range (
            hm,
            start_ptr,
            ___CAST(unsigned int, aligned_next >> ___GC_CARD_SHIFT_WORDS),
            ___CAST(unsigned int, cap_words >> ___GC_CARD_SHIFT_WORDS));
          if (record_hint_now)
            gc_record_hole_sec_vmstate (___vms, hm);
        }
    }
  else
    {
      hm->mature_words = used_off;
    }
  hm->gc_flags = (hm->gc_flags | ___GC_SEC_HAS_PTRS) & ~___GC_SEC_POST_SNAP_SCANNED;
  ___U8_STORE_RELEASE(&hm->gc_role, 1);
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
 * Bidirectional Post-Minor Full-Span Immix Upgrade (must run AFTER
 * `move_msection_to_mature_prefix` so `occupied_words_mature_movable_` counts
 * only live promoted words):
 *   - `active_offset == 0` (lower half promoted): exposes `[aligned_next .. 1 MiB)`
 *     as a recyclable tail hole.
 *   - `active_offset == half` (upper half promoted): shifts `active_offset` to `0`
 *     with zero object copying, emits a single 512 KiB filler over the dead lower
 *     from-space `[0 .. half)`, and exposes BOTH `[0 .. half)` and any unused
 *     upper tail `[half + aligned_upper .. 1 MiB)` in `s->immix_line_bits[]`.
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
      gc_policy_allow_full_span_mature (
        ___GSTATE->setup_params.max_heap,
        ___vms->mem.custom_msection_alloc_ != 0,
        gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                     gc_occupied_words_still_load (___vms)),
        ___vms->processor_count))
    {
      ___SIZE_TS half = ___MSECTION_SIZE >> 1;
      if (s->active_offset == 0)
        {
          ___SIZE_TS aligned_next =
            (s->mature_words + (___GC_CARD_WORDS - 1)) &
            ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
          if (aligned_next <= ___MSECTION_SIZE)
            {
              if (aligned_next > s->mature_words)
                gc_immix_emit_filler (s, s->base, s->mature_words, aligned_next);
              s->mature_words = aligned_next;
              s->gc_full_span = 1;
              gc_immix_reset_section_holes (s);
              if ((___MSECTION_SIZE - aligned_next) >= ___GC_IMMIX_MIN_HOLE_WORDS)
                {
                  gc_immix_line_mark_avail_range (
                    s,
                    s->base,
                    ___CAST(unsigned int, aligned_next >> ___GC_CARD_SHIFT_WORDS),
                    ___CAST(unsigned int, ___MSECTION_SIZE >> ___GC_CARD_SHIFT_WORDS));
                  gc_record_hole_sec_vmstate (___vms, s);
                }
            }
        }
      else if (s->active_offset == half && s->mature_words > 0 && s->mature_words <= half)
        {
          ___SIZE_TS aligned_upper =
            (s->mature_words + (___GC_CARD_WORDS - 1)) &
            ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
          unsigned int half_lines = ___CAST(unsigned int, half >> ___GC_CARD_SHIFT_WORDS);
          unsigned int cidx_base = ___CAST(unsigned int,
            (___CAST(___UWORD, s->base) & ___GC_MSECTION_ALIGN_MASK)
            >> (___GC_CARD_SHIFT_WORDS + ___LWS));
          ___U8 *starts = section_card_starts (s);
          if (aligned_upper > s->mature_words)
            gc_immix_emit_filler (s, s->base + half, s->mature_words, aligned_upper);
          if (cidx_base + half_lines <= ___GC_MSECTION_CARDS)
            {
              memset (starts + cidx_base, ___GC_CARD_NO_OBJ_START, ___CAST(size_t, half_lines));
              if (___U8_LOAD_RELAXED(&s->card_bytes_clean) == 0)
                memset (___CAST(void*, &s->card_bytes[cidx_base]), 0, ___CAST(size_t, half_lines));
            }
          if (cidx_base + half_lines < ___GC_MSECTION_CARDS)
            starts[cidx_base + half_lines] = 0;
          s->major_mark_bits_clean = 0;
          s->active_offset = 0;
          s->gc_full_span = 1;
          s->mature_words = half + aligned_upper;
          gc_immix_emit_filler (s, s->base, 0, half);
          gc_immix_reset_section_holes (s);
          gc_immix_line_mark_avail_range (s, s->base, 0u, half_lines);
          if ((___MSECTION_SIZE - s->mature_words) >= ___GC_IMMIX_MIN_HOLE_WORDS)
            gc_immix_line_mark_avail_range (
              s,
              s->base,
              ___CAST(unsigned int, s->mature_words >> ___GC_CARD_SHIFT_WORDS),
              ___CAST(unsigned int, ___MSECTION_SIZE >> ___GC_CARD_SHIFT_WORDS));
#if ___WS == 8
          s->immix_swept_valid = 2;
#else
          s->immix_swept_valid = 0;
#endif
          gc_record_hole_sec_vmstate (___vms, s);
        }
    }
}


/*
 * 16-Bin Live-Density Yield-Ordered Evacuation Batch Selector:
 * Buckets candidate `gc_role == 2` sections by live copy density `bin in [0..15]`
 * in a single linear pass and populates `evac_active_batch_[]` from lowest copy
 * density (highest freed words per copied word) to highest within `evac_word_budget`.
 */
___HIDDEN void gc_immix_select_evac_batch_by_yield
   ___P((___virtual_machine_state ___vms,
         int mature_sec,
         ___BOOL severe_sparse,
         ___BOOL use_evac_hints,
         ___WORD hint_cnt,
         int evac_limit,
         ___SIZE_TS evac_word_budget,
         int *out_evac_count,
         int *out_total_cand_count,
         ___SIZE_TS *out_evac_words,
         ___SIZE_TS *out_total_queued_reclaim),
        (___vms,
         mature_sec,
         severe_sparse,
         use_evac_hints,
         hint_cnt,
         evac_limit,
         evac_word_budget,
         out_evac_count,
         out_total_cand_count,
         out_evac_words,
         out_total_queued_reclaim)
___virtual_machine_state ___vms;
int mature_sec;
___BOOL severe_sparse;
___BOOL use_evac_hints;
___WORD hint_cnt;
int evac_limit;
___SIZE_TS evac_word_budget;
int *out_evac_count;
int *out_total_cand_count;
___SIZE_TS *out_evac_words;
___SIZE_TS *out_total_queued_reclaim;)
{
  ___msection *cands[___GC_EVAC_CAND_HINT_CAP];
  ___SIZE_TS cand_w[___GC_EVAC_CAND_HINT_CAP];
  int next_in_bin[___GC_EVAC_CAND_HINT_CAP];
  int bin_head[16];
  int bin_tail[16];
  int stored = 0;
  int total_cands = 0;
  ___SIZE_TS total_reclaim = 0;
  int b;

  for (b = 0; b < 16; b++)
    {
      bin_head[b] = -1;
      bin_tail[b] = -1;
    }

  if (use_evac_hints)
    {
      ___WORD hk;
      for (hk = 0; hk < hint_cnt; hk++)
        {
          ___msection *s = ___CAST(___msection*,
            ___WORD_LOAD_ACQUIRE(
              ___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_cand_hints_[hk])));
          if (s != 0 && s->gc_gen == 1 && ___U8_LOAD_ACQUIRE(&s->gc_role) == 2)
            {
              ___SIZE_TS w = (s->major_snapshot_words > 0) ? s->major_snapshot_words : s->mature_words;
              total_cands++;
              if (___MSECTION_SIZE > w)
                total_reclaim += (___MSECTION_SIZE - w);
              if (stored < ___GC_EVAC_CAND_HINT_CAP)
                {
                  int bin = ___CAST(int, (w * 16u) / ___MSECTION_SIZE);
                  if (bin > 15) bin = 15;
                  cands[stored] = s;
                  cand_w[stored] = w;
                  next_in_bin[stored] = -1;
                  if (bin_tail[bin] >= 0)
                    next_in_bin[bin_tail[bin]] = stored;
                  else
                    bin_head[bin] = stored;
                  bin_tail[bin] = stored;
                  stored++;
                }
            }
        }
    }
  else
    {
      ___msection *s = ___vms->mem.the_msections_->head;
      int rem = mature_sec;
      while (rem > 0 && s != 0)
        {
          ___BOOL is_cand = (___U8_LOAD_ACQUIRE(&s->gc_role) == 2) ||
            (severe_sparse && ___U8_LOAD_ACQUIRE(&s->gc_role) == 1 &&
             s->mature_words < (___MSECTION_SIZE >> 3));
          if (is_cand)
            {
              ___SIZE_TS w = (s->major_snapshot_words > 0) ? s->major_snapshot_words : s->mature_words;
              total_cands++;
              if (___MSECTION_SIZE > w)
                total_reclaim += (___MSECTION_SIZE - w);
              if (stored < ___GC_EVAC_CAND_HINT_CAP)
                {
                  int bin = ___CAST(int, (w * 16u) / ___MSECTION_SIZE);
                  if (bin > 15) bin = 15;
                  cands[stored] = s;
                  cand_w[stored] = w;
                  next_in_bin[stored] = -1;
                  if (bin_tail[bin] >= 0)
                    next_in_bin[bin_tail[bin]] = stored;
                  else
                    bin_head[bin] = stored;
                  bin_tail[bin] = stored;
                  stored++;
                }
            }
          s = s->next;
          rem--;
        }
    }

  {
    int sel_count = 0;
    ___SIZE_TS sel_words = 0;
    ___BOOL full = 0;
    for (b = 0; b < 16 && !full; b++)
      {
        int idx = bin_head[b];
        while (idx >= 0)
          {
            ___SIZE_TS w = cand_w[idx];
            if (sel_count > 0 && sel_words + w > evac_word_budget)
              {
                full = 1;
                break;
              }
            ___vms->mem.evac_active_batch_[sel_count++] = cands[idx];
            sel_words += w;
            if (sel_count >= evac_limit || sel_count >= ___GC_EVAC_CAND_HINT_CAP)
              {
                full = 1;
                break;
              }
            idx = next_in_bin[idx];
          }
      }
    if (total_cands > ___GC_EVAC_CAND_HINT_CAP && !full)
      ___vms->mem.evac_active_overflow_ = 1;
    *out_evac_count = sel_count;
    *out_total_cand_count = total_cands;
    *out_evac_words = sel_words;
    *out_total_queued_reclaim = total_reclaim;
  }
}

/*---------------------------------------------------------------------------*/

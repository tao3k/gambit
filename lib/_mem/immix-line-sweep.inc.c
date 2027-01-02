/*---------------------------------------------------------------------------*/

/*
 * Canonical Line-Bitmap Immix Non-Moving Sweep:
 *   - 2,048-line (`32 x uint64_t`) exact per-section line occupancy & hole bitmap.
 *   - 3-case Major Immix sweep:
 *       Case 1 (`marked_words == 0`): O(1) 100%-dead section skip.
 *       Case 2 (`marked_words == mature_obj_words && !immix_has_shrunk`):
 *         O(1) Zero-Touch Immortal Section skip (`0` payload loads across 1 MiB).
 *       Case 3 (`0 < marked_words < mature_obj_words`): O(live_lines) `0`-bit run
 *         jump sweep via `1`-bit run entry `card_starts` (`1`-Bit Run Entry Firewall).
 *   - Blackburn-McKinley stranded-waste defragmentation classification.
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


/*
 * Coalesce a contiguous dead word run `[run_start, run_end)` into valid leaf
 * fillers, splitting on 64-word line boundaries whenever an aligned span of
 * `>= ___GC_IMMIX_MIN_HOLE_LINES` (`1` line = `64` words) is present and
 * recording those aligned lines directly into `sec->immix_line_bits[]`.
 */
___HIDDEN void gc_immix_flush_dead_run
   ___P((___msection *sec,
         ___WORD *half_base,
         ___SIZE_TS run_start,
         ___SIZE_TS run_end,
         ___BOOL record_avail),
        (sec,
         half_base,
         run_start,
         run_end,
         record_avail)
___msection *sec;
___WORD *half_base;
___SIZE_TS run_start;
___SIZE_TS run_end;
___BOOL record_avail;)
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

      if (record_avail)
        gc_immix_line_mark_avail_range (
          sec,
          half_base,
          ___CAST(unsigned int, aligned_lo >> ___GC_CARD_SHIFT_WORDS),
          ___CAST(unsigned int, aligned_hi >> ___GC_CARD_SHIFT_WORDS));
    }
  else if (aligned_lo > run_start && aligned_lo < run_end)
    {
      gc_immix_emit_filler (sec, half_base, run_start, aligned_lo);
      gc_immix_emit_filler (sec, half_base, aligned_lo, run_end);
    }
  else
    {
      gc_immix_emit_filler (sec, half_base, run_start, run_end);
    }
}


/*
 * Sweep a mature section non-movingly using its line occupancy & word mark bitmaps:
 *   - Case 1 (`marked_words == 0`): O(1) instant return `0` (zero payload reads).
 *   - Case 2 (`marked_words == mature_obj_words && !immix_has_shrunk`): O(1)
 *     Zero-Touch Immortal Section fast path (skips reading all 128,000 heap words,
 *     keeps `card_starts[]` untouched, clears `major_mark_bits`, re-exposes holes).
 *   - Case 3 (`0 < marked_words < mature_obj_words`): O(live_lines) Line-Bitmap
 *     Jump Sweep skipping contiguous `0`-bit dead line runs in O(1) via pre-sweep
 *     `starts[cidx_base + M0]` (`1`-Bit Run Entry Firewall Theorem), rebuilding
 *     `card_starts[]` lazily and recording all `>= 1`-line holes in `immix_line_bits[]`.
 */
___HIDDEN ___SIZE_TS gc_immix_coalesce_and_find_hole
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
  ___WORD *half_base = sec->base + sec->active_offset;
  ___SIZE_TS limit = sec->mature_words;
  ___SIZE_TS cap_words = gc_section_cap_words (sec);
  unsigned int cap_lines = ___CAST(unsigned int, cap_words >> ___GC_CARD_SHIFT_WORDS);
  ___SIZE_TS marked_words =
    ___CAST(___SIZE_TS, ___GC_ATOMIC_LOAD_RELAXED(&sec->major_marked_words));
  ___U64 mark_lines[___GC_IMMIX_LINE_WORDS];
  ___U64 any_line = 0;
  ___SIZE_TS off = 0;
  ___SIZE_TS live_words = 0;
  ___SIZE_TS dead_start = 0;
  ___BOOL in_dead = 0;
  ___BOOL saw_ptrs = 0;
  ___BOOL saw_weak = 0;
  unsigned int w;

  for (w = 0; w < ___GC_IMMIX_LINE_WORDS; w++)
    {
      mark_lines[w] = ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w]);
      any_line |= mark_lines[w];
      ___gc_atomic_u64_store_relaxed (&sec->immix_line_bits[w], 0);
    }
  sec->major_hole_start = 0;
  sec->major_hole_end = 0;
  sec->immix_promoted_acc = 0;
  ___gc_u16_store_relaxed (&sec->immix_hole_lines, 0);
  sec->immix_line_cursor = ___CAST(unsigned short, cap_lines);
  ___GC_ATOMIC_STORE_RELAXED(&sec->major_marked_words, 0);

  /* Case 1: O(1) 100%-dead mature section skip. */
  if (limit == 0 || marked_words == 0 || any_line == 0)
    {
      if (any_line != 0)
        gc_major_mark_bits_clear_from_lines (sec, mark_lines);
      sec->major_mark_bits_clean = 1;
      sec->mature_obj_words = 0;
      ___U8_STORE_RELAXED(&sec->immix_has_shrunk, 0);
      sec->immix_swept_valid = 2;
      return 0;
    }

  /* Case 2: O(1) Zero-Touch Immortal Section Sweep. */
  if (sec->immix_swept_valid != 0 &&
      ___U8_LOAD_ACQUIRE(&sec->immix_has_shrunk) == 0 &&
      marked_words == sec->mature_obj_words)
    {
      ___SIZE_TS aligned_limit =
        (limit + (___GC_CARD_WORDS - 1)) & ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
      unsigned int limit_lines = ___CAST(unsigned int, limit >> ___GC_CARD_SHIFT_WORDS);
      ___BOOL all_prefix_marked = 1;

      if (sec->immix_swept_valid < 2)
        {
          unsigned int full_w = limit_lines >> 6;
          unsigned int rem_b = limit_lines & 63u;
          unsigned int kw;
          for (kw = 0; kw < full_w && kw < ___GC_IMMIX_LINE_WORDS; kw++)
            if (mark_lines[kw] != ~___CAST(___U64, 0))
              {
                all_prefix_marked = 0;
                break;
              }
          if (all_prefix_marked && rem_b > 0u && full_w < ___GC_IMMIX_LINE_WORDS)
            {
              ___U64 rmask = (___CAST(___U64, 1) << rem_b) - 1u;
              if ((mark_lines[full_w] & rmask) != rmask)
                all_prefix_marked = 0;
            }
          if (limit != aligned_limit &&
              (limit_lines >> 6) < ___GC_IMMIX_LINE_WORDS &&
              (mark_lines[limit_lines >> 6] & (___CAST(___U64, 1) << (limit_lines & 63u))) == 0)
            all_prefix_marked = 0;
        }

      if (sec->immix_swept_valid >= 2 || all_prefix_marked)
        {
          if (sec->immix_swept_valid >= 2)
            {
              unsigned int al_lines =
                ___CAST(unsigned int, aligned_limit >> ___GC_CARD_SHIFT_WORDS);
              unsigned int cidx_base = ___CAST(unsigned int,
                (___CAST(___UWORD, half_base) & ___GC_MSECTION_ALIGN_MASK)
                >> (___GC_CARD_SHIFT_WORDS + ___LWS));
              ___U8 *starts = section_card_starts (sec);
              unsigned int l = 0u;
              while (l < al_lines)
                {
                  if ((mark_lines[l >> 6] & (___CAST(___U64, 1) << (l & 63u))) != 0)
                    {
                      l++;
                    }
                  else
                    {
                      unsigned int r0 = l;
                      while (l < al_lines &&
                             (mark_lines[l >> 6] & (___CAST(___U64, 1) << (l & 63u))) == 0)
                        l++;
                      if (cidx_base + l <= ___GC_MSECTION_CARDS)
                        memset (starts + cidx_base + r0,
                                ___GC_CARD_NO_OBJ_START,
                                ___CAST(size_t, l - r0));
                      if (l == al_lines)
                        {
                          if (sec->card_starts_hw_hi > cidx_base + r0)
                            sec->card_starts_hw_hi = ___CAST(unsigned short, cidx_base + r0);
                          aligned_limit = ___CAST(___SIZE_TS, r0) << ___GC_CARD_SHIFT_WORDS;
                          break;
                        }
                      gc_immix_emit_filler (
                        sec,
                        half_base,
                        ___CAST(___SIZE_TS, r0) << ___GC_CARD_SHIFT_WORDS,
                        ___CAST(___SIZE_TS, l) << ___GC_CARD_SHIFT_WORDS);
                      gc_immix_line_mark_avail_range (sec, half_base, r0, l);
                    }
                }
            }
          if (aligned_limit <= cap_words)
            {
              if (aligned_limit > limit)
                gc_immix_emit_filler (sec, half_base, limit, aligned_limit);
              sec->mature_words = aligned_limit;
              if ((cap_words - aligned_limit) >= ___GC_IMMIX_MIN_HOLE_WORDS)
                gc_immix_line_mark_avail_range (
                  sec,
                  half_base,
                  ___CAST(unsigned int, aligned_limit >> ___GC_CARD_SHIFT_WORDS),
                  cap_lines);
            }
          gc_major_mark_bits_clear_from_lines (sec, mark_lines);
          sec->major_mark_bits_clean = 1;
          sec->immix_swept_valid = 2;
          return marked_words;
        }
    }

  /* Case 3: Line-Bitmap Jump Sweep with lazy `cleared_line_hi` card_starts rebuild. */
  {
    ___U8 *starts = section_card_starts (sec);
    unsigned int cidx_base = ___CAST(unsigned int,
      (___CAST(___UWORD, half_base) & ___GC_MSECTION_ALIGN_MASK)
      >> (___GC_CARD_SHIFT_WORDS + ___LWS));
    unsigned int limit_end_line =
      ___CAST(unsigned int, (limit - 1) >> ___GC_CARD_SHIFT_WORDS);
    unsigned int cleared_line_hi = 0u;
    unsigned short prev_hw_lo = sec->card_starts_hw_lo;
    unsigned short prev_hw_hi = sec->card_starts_hw_hi;

    sec->card_starts_hw_lo = ___GC_MSECTION_CARDS;
    sec->card_starts_hw_hi = 0;

    while (off < limit)
      {
        unsigned int cur_line = ___CAST(unsigned int, off >> ___GC_CARD_SHIFT_WORDS);
        ___BOOL line_marked =
          ((mark_lines[cur_line >> 6] & (___CAST(___U64, 1) << (cur_line & 63u))) != 0);

        if (!line_marked)
          {
            unsigned int m0 =
              gc_immix_find_next_marked_line (mark_lines, cur_line + 1u, limit_end_line);
            if (!in_dead)
              {
                dead_start = off;
                in_dead = 1;
              }
            if (m0 > limit_end_line)
              {
                off = limit;
                break;
              }
            if (cidx_base + m0 < ___GC_MSECTION_CARDS)
              {
                ___U8 entry_d = starts[cidx_base + m0];
                ___SIZE_TS jump_off =
                  (___CAST(___SIZE_TS, m0) << ___GC_CARD_SHIFT_WORDS) + entry_d;
                if (entry_d < ___GC_CARD_WORDS && jump_off < limit && jump_off > off)
                  {
                    off = jump_off;
                    continue;
                  }
              }
          }

        if (cleared_line_hi <= cur_line && cidx_base + cur_line < ___GC_MSECTION_CARDS)
          {
            memset (starts + cidx_base + cleared_line_hi,
                    ___GC_CARD_NO_OBJ_START,
                    ___CAST(size_t, (cur_line + 1u) - cleared_line_hi));
            cleared_line_hi = cur_line + 1u;
          }

        {
          ___WORD head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &half_base[off]));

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
                    unsigned int dead_end_line =
                      ___CAST(unsigned int, (off - 1) >> ___GC_CARD_SHIFT_WORDS);
                    if (cleared_line_hi <= dead_end_line &&
                        cidx_base + dead_end_line < ___GC_MSECTION_CARDS)
                      {
                        memset (starts + cidx_base + cleared_line_hi,
                                ___GC_CARD_NO_OBJ_START,
                                ___CAST(size_t, (dead_end_line + 1u) - cleared_line_hi));
                        cleared_line_hi = dead_end_line + 1u;
                      }
                    gc_immix_flush_dead_run (sec, half_base, dead_start, off, 1);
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
      }

    if (cleared_line_hi <= limit_end_line &&
        cidx_base + limit_end_line < ___GC_MSECTION_CARDS)
      {
        memset (starts + cidx_base + cleared_line_hi,
                ___GC_CARD_NO_OBJ_START,
                ___CAST(size_t, (limit_end_line + 1u) - cleared_line_hi));
        cleared_line_hi = limit_end_line + 1u;
      }
    if (prev_hw_lo < cidx_base && prev_hw_lo < prev_hw_hi)
      {
        unsigned int hi_pre = (prev_hw_hi < cidx_base) ? prev_hw_hi : cidx_base;
        if (prev_hw_lo < hi_pre && hi_pre <= ___GC_MSECTION_CARDS)
          memset (starts + prev_hw_lo, ___GC_CARD_NO_OBJ_START, ___CAST(size_t, hi_pre - prev_hw_lo));
      }
    if (prev_hw_hi > cidx_base + cleared_line_hi && prev_hw_hi <= ___GC_MSECTION_CARDS)
      {
        unsigned int lo_post =
          (prev_hw_lo > cidx_base + cleared_line_hi) ? prev_hw_lo : (cidx_base + cleared_line_hi);
        if (lo_post < prev_hw_hi)
          memset (starts + lo_post, ___GC_CARD_NO_OBJ_START, ___CAST(size_t, prev_hw_hi - lo_post));
      }

    if (in_dead && live_words > 0)
      {
        ___SIZE_TS aligned_end =
          (dead_start + (___GC_CARD_WORDS - 1)) & ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
        unsigned int end_line = ___CAST(unsigned int, aligned_end >> ___GC_CARD_SHIFT_WORDS);
        if (aligned_end > dead_start)
          gc_immix_emit_filler (sec, half_base, dead_start, aligned_end);
        if (cidx_base + end_line < cidx_base + cleared_line_hi &&
            cidx_base + cleared_line_hi <= ___GC_MSECTION_CARDS)
          memset (starts + cidx_base + end_line,
                  ___GC_CARD_NO_OBJ_START,
                  ___CAST(size_t, cleared_line_hi - end_line));
        if (sec->card_starts_hw_hi > cidx_base + end_line)
          sec->card_starts_hw_hi = ___CAST(unsigned short, cidx_base + end_line);
        limit = aligned_end;
        sec->mature_words = aligned_end;
      }
  }

  /* Align `sec->mature_words` to a 64-word line boundary and expose unused tail. */
  if (live_words > 0)
    {
      ___SIZE_TS aligned_limit =
        (limit + (___GC_CARD_WORDS - 1)) & ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
      if (saw_ptrs)
        ___GC_SEC_FLAGS_SET(sec, ___GC_SEC_HAS_PTRS);
      else
        ___GC_SEC_FLAGS_CLEAR(sec, ___GC_SEC_HAS_PTRS);
      if (!saw_weak)
        ___GC_SEC_FLAGS_CLEAR(sec, ___GC_SEC_HAS_WEAK);
      if (aligned_limit <= cap_words)
        {
          if (aligned_limit > limit)
            gc_immix_emit_filler (sec, half_base, limit, aligned_limit);
          sec->mature_words = aligned_limit;
          if ((cap_words - aligned_limit) >= ___GC_IMMIX_MIN_HOLE_WORDS)
            gc_immix_line_mark_avail_range (
              sec,
              half_base,
              ___CAST(unsigned int, aligned_limit >> ___GC_CARD_SHIFT_WORDS),
              cap_lines);
        }
    }

  gc_major_mark_bits_clear_from_lines (sec, mark_lines);
  sec->major_mark_bits_clean = 1;
  sec->mature_obj_words = live_words;
  ___U8_STORE_RELEASE(&sec->immix_has_shrunk, 0);
  sec->immix_swept_valid = 2;
  return live_words;
}


/*
 * Bounded zero-STW in-place hole recycling for 100%-dead mature sections during
 * CONCURRENT_SWEEP (when unbounded & active_offset == 0): converts `sec` into a
 * single clean full-capacity Immix line bitmap so CONCURRENT_SWEEP -> IDLE
 * finalizes with 0 ms STW Phase D while keeping excess dead sections as gc_role==4.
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
  unsigned int cap_lines = ___CAST(unsigned int, sec_cap >> ___GC_CARD_SHIFT_WORDS);
  if (___GSTATE->setup_params.max_heap != 0 ||
      sec->active_offset != 0 ||
      cap_lines < ___GC_IMMIX_MIN_HOLE_LINES ||
      ___U8_LOAD_ACQUIRE(&sec->evac_tracked) != 0 ||
      ___WORD_LOAD_ACQUIRE(&sec->card_dirty_any) != 0 ||
      ___U8_LOAD_ACQUIRE(&sec->weak_hinted) != 0)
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
  sec->mature_obj_words = 0;
  ___U8_STORE_RELAXED(&sec->immix_has_shrunk, 0);
  sec->immix_swept_valid = 2;
  ___GC_SEC_FLAGS_CLEAR(sec, (___GC_SEC_HAS_WEAK | ___GC_SEC_HAS_PTRS));
  gc_section_reset_cards (sec);
  gc_section_reset_card_starts (sec);
  gc_immix_reset_section_holes (sec);
  gc_immix_line_mark_avail_range (sec, sec->base, 0u, cap_lines);
  ___U8_STORE_RELEASE(&sec->gc_role, 1);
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
  ___SIZE_TS live_words;
  ___SIZE_TS sec_cap;
  ___SIZE_TS hole_words;

#ifndef ___SINGLE_THREADED_VMS
  if (allow_inplace_recycle)
    {
      /* Drain any active concurrent ___gc_shrink_object_slow on `sec` and
       * hold bit 0 (SWEEPING) for the duration of the non-moving walk so
       * `hdr_ptr`/`tail_hdr`/`card_starts`/`immix_has_shrunk` cannot race. */
      while (!___WORD_CAS_ACQUIRE(&sec->immix_sweep_shrink_gate, 0, 1))
        ___CPU_RELAX();
    }
#endif
  ___U8_STORE_RELEASE(&sec->major_sweep_state, 1);

  live_words = gc_immix_coalesce_and_find_hole (sec);
  sec_cap = gc_section_cap_words (sec);
  hole_words =
    ___CAST(___SIZE_TS, ___gc_u16_load_relaxed (&sec->immix_hole_lines)) << ___GC_CARD_SHIFT_WORDS;

  ___WORD_STORE_RELAXED(___CAST(___VOLATILE ___WORD*, &sec->major_snapshot_words),
                        ___CAST(___WORD, live_words));

  if (live_words == 0)
    {
      if (!allow_inplace_recycle ||
          !gc_immix_try_recycle_dead_inplace (___vms, sec, sec_cap))
        ___U8_STORE_RELEASE(&sec->gc_role, 4); /* 100% dead: unlink in Phase D */
    }
  else if (gc_policy_immix_should_evacuate_section (
             sec_cap,
             live_words,
             hole_words,
             ___GSTATE->setup_params.max_heap,
             ___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_survivor_,
             ___vms->mem.major_trigger_mature_sections_,
             gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                          gc_occupied_words_still_load (___vms)),
             ___vms->processor_count))
    {
      /* Stranded sub-line fragmentation or sparse contraction target: queue STW evacuation. */
      ___U8_STORE_RELEASE(&sec->gc_role, 2);
      gc_immix_reset_section_holes (sec);
    }
  else
    {
      ___U8_STORE_RELEASE(&sec->gc_role, 1);
    }

  if (___U8_LOAD_ACQUIRE(&sec->gc_role) == 1 && ___gc_u16_load_relaxed (&sec->immix_hole_lines) > 0)
    gc_record_hole_sec_vmstate (___vms, sec);
  ___U8_STORE_RELEASE(&sec->major_sweep_state, 2);
#ifndef ___SINGLE_THREADED_VMS
  if (allow_inplace_recycle)
    ___WORD_STORE_RELEASE(&sec->immix_sweep_shrink_gate, 0);
#endif
}

/*---------------------------------------------------------------------------*/

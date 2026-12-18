/*---------------------------------------------------------------------------*/

/*
 * Non-moving Immix mature line/hole management, dead-object coalescing,
 * card-aligned hole-bump promotion, sub-linear nursery cap, and O(M) dead
 * mature section unlinking.
 */

#define ___GC_IMMIX_MIN_HOLE_WORDS 512


/* Per-word major mark bit helpers for mature sections. */

static inline ___BOOL gc_major_mark_bit_test
   ___P((___msection *sec,
         ___SIZE_TS word_off),
        (sec,
         word_off)
___msection *sec;
___SIZE_TS word_off;)
{
  ___WORD *bits = section_major_mark_bits (sec);
  ___SIZE_TS widx = word_off / ___WORD_WIDTH;
  ___WORD mask = ___CAST(___WORD, 1) << (word_off % ___WORD_WIDTH);
  return (___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &bits[widx])) & mask) != 0;
}


static inline ___BOOL gc_major_mark_bit_set_atomic
   ___P((___msection *sec,
         ___SIZE_TS word_off),
        (sec,
         word_off)
___msection *sec;
___SIZE_TS word_off;)
{
  ___WORD *bits = section_major_mark_bits (sec);
  ___SIZE_TS widx = word_off / ___WORD_WIDTH;
  ___WORD mask = ___CAST(___WORD, 1) << (word_off % ___WORD_WIDTH);
  ___VOLATILE ___WORD *wp = ___CAST(___VOLATILE ___WORD*, &bits[widx]);

  if ((___WORD_LOAD_RELAXED(wp) & mask) != 0)
    return 0;

  return (___WORD_FETCH_OR_RELEASE(wp, mask) & mask) == 0;
}


static inline ___BOOL gc_major_mark_bit_set_single
   ___P((___msection *sec,
         ___SIZE_TS word_off),
        (sec,
         word_off)
___msection *sec;
___SIZE_TS word_off;)
{
  ___WORD *bits = section_major_mark_bits (sec);
  ___SIZE_TS widx = word_off / ___WORD_WIDTH;
  ___WORD mask = ___CAST(___WORD, 1) << (word_off % ___WORD_WIDTH);
  ___WORD cur = bits[widx];

  if ((cur & mask) != 0)
    return 0;

  bits[widx] = cur | mask;
  return 1;
}


___HIDDEN void gc_major_mark_bits_clear
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
  memset (section_major_mark_bits (sec),
          0,
          ___msection_major_mark_bytes(___MSECTION_SIZE));
}


/*
 * Sub-linear generational nursery cap: max(32, 4 * isqrt(mature_sections)).
 * Prevents 1:1 nursery bloat at large mature heap sizes while preserving a
 * 32-section floor for small heaps.
 */
___HIDDEN int gc_gen_nursery_cap_sections
   ___P((int mature_sections),
        (mature_sections)
int mature_sections;)
{
  int cap;
  if (mature_sections <= 0)
    return 32;
  cap = 4 * ___CAST(int, gc_isqrt_u32 (___CAST(uint32_t, mature_sections)));
  return (cap > 32) ? cap : 32;
}


/*
 * Closed-loop high-survival nursery cap (White ISMM'13 / MemBalancer OOPSLA'22):
 *   - streak == 0 (infant mortality): returns exact MemBalancer O(sqrt) cap.
 *   - streak >= 1 (>=50% promotion ramp): widens the nursery upper cap up to
 *     2x mature sections (capped at ___GC_HIGH_SURVIVAL_STRIDE_CAP_SECS = 256)
 *     so 100%-survival heap builds complete in O(log L) Minor GCs without
 *     forcing 32 MiB overshoots on small heaps.
 */
___HIDDEN int gc_high_survival_nursery_cap_sections
   ___P((int mature_sections,
         unsigned int high_survival_streak),
        (mature_sections,
         high_survival_streak)
int mature_sections;
unsigned int high_survival_streak;)
{
  int base = gc_gen_nursery_cap_sections (mature_sections);
  int stride;

  if (high_survival_streak == 0u || mature_sections <= 0)
    return base;

  stride = (high_survival_streak >= 2u)
           ? (mature_sections * 2)
           : mature_sections;
  if (stride < base)
    stride = base;
  if (stride > ___GC_HIGH_SURVIVAL_STRIDE_CAP_SECS)
    stride = ___GC_HIGH_SURVIVAL_STRIDE_CAP_SECS;
  return stride;
}


/*
 * Adaptive major GC trigger threshold (in mature sections):
 *   - Small heaps preserve 2x growth (floor 8 sections).
 *   - Large heaps tighten smoothly with eff_pct in [50, 80].
 *   - Under max_heap, preempts the cap by `runway` sections before hitting OOM.
 */
___HIDDEN int gc_adaptive_major_trigger_sections
   ___P((int mature_sections,
         int eff_pct,
         int cap_sections,
         int runway),
        (mature_sections,
         eff_pct,
         cap_sections,
         runway)
int mature_sections;
int eff_pct;
int cap_sections;
int runway;)
{
  int trigger;
  if (eff_pct < 50) eff_pct = 50;
  if (eff_pct > 80) eff_pct = 80;

  if (mature_sections < 16)
    trigger = mature_sections * 2;
  else
    trigger = (mature_sections * 100) / eff_pct;

  if (trigger < 8)
    trigger = 8;

  if (cap_sections > 0)
    {
      int capped = (cap_sections > runway) ? (cap_sections - runway) : 8;
      if (capped < 8)
        capped = 8;
      if (trigger > capped)
        trigger = capped;
    }

  return trigger;
}


/*
 * Compute and store the adaptive mature-section major trigger threshold on VM.
 */
___HIDDEN void gc_update_major_trigger_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___SIZE_TS live_words =
    ___vms->mem.occupied_words_movable_ + ___vms->mem.occupied_words_still_;
  int eff_pct = gc_adaptive_live_percent
    (___GSTATE->mem.live_percent_explicit,
     ___GSTATE->setup_params.live_percent,
     live_words,
     gc_os_phys_memory_bytes (),
     gc_os_cpu_count (),
     ___GSTATE->setup_params.max_heap);
  int cap_sec = 0;
  int runway = ___vms->processor_count + 4;

  if (___GSTATE->setup_params.max_heap > 0)
    {
      ___SIZE_TS max_w = ___GSTATE->setup_params.max_heap >> ___LWS;
      ___SIZE_TS still_w = ___vms->mem.occupied_words_still_;
      cap_sec = (max_w > still_w)
                ? ___CAST(int, (max_w - still_w) / ___MSECTION_SIZE)
                : 0;
    }

  {
    int live_mature_sec = ___vms->mem.nb_msections_mature_;
    if (live_mature_sec > 0)
      {
        ___SIZE_TS sec_w = (___MSECTION_SIZE >> 1);
        ___SIZE_TS est =
          (___vms->mem.occupied_words_mature_movable_ + sec_w - 1) / sec_w;
        if (est < 1)
          est = 1;
        if (___CAST(int, est) < live_mature_sec)
          live_mature_sec = ___CAST(int, est);
      }

    ___vms->mem.major_trigger_mature_sections_ =
      gc_adaptive_major_trigger_sections (live_mature_sec,
                                          eff_pct,
                                          cap_sec,
                                          runway);
  }
}


/* O(1) check whether an object header resides in an evacuating mature section. */
static inline ___BOOL gc_addr_in_evac_section
   ___P((___virtual_machine_state ___vms,
         ___WORD *hdr_ptr),
        (___vms,
         hdr_ptr)
___virtual_machine_state ___vms;
___WORD *hdr_ptr;)
{
  ___msection *sec =
    (___vms->mem.custom_msection_alloc_ == 0)
    ? ___CAST(___msection*, ___CAST(___UWORD, hdr_ptr) & ~___GC_MSECTION_ALIGN_MASK)
    : gc_radix_lookup_msection (___vms, hdr_ptr);
  return (sec != 0 && sec->gc_role == 5);
}


/* True iff `hdr_ptr` resides in the inactive (Fromspace) half of its msection
 * during ___GC_MODE_FULL, preventing re-copying freshly-allocated Tospace
 * ___MOVABLE1 objects (such as captured ___sFRAME chains) into the same half. */
static inline ___BOOL gc_addr_is_full_fromspace
   ___P((___virtual_machine_state ___vms,
         ___WORD *hdr_ptr),
        (___vms,
         hdr_ptr)
___virtual_machine_state ___vms;
___WORD *hdr_ptr;)
{
  ___msection *sec =
    (___vms->mem.custom_msection_alloc_ == 0)
    ? ___CAST(___msection*, ___CAST(___UWORD, hdr_ptr) & ~___GC_MSECTION_ALIGN_MASK)
    : gc_radix_lookup_msection (___vms, hdr_ptr);
  if (sec == 0)
    return 0;
  {
    ___WORD *half_base = sec->base + sec->active_offset;
    ___WORD *half_end = half_base + (___MSECTION_SIZE >> 1);
    return (hdr_ptr < half_base || hdr_ptr >= half_end);
  }
}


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
  ___msections *ms = ___vms->mem.the_msections_;
  ___SIZE_TS need = min_words + 4;
  ___WORD phase;
  ___msection *s;
  int rem;

  if (ms == 0 ||
      (___vms->mem.gc_is_minor_ != ___GC_MODE_MINOR &&
       ___vms->mem.gc_is_minor_ != ___GC_MODE_MINOR_EVAC &&
       ___vms->mem.gc_is_minor_ != ___GC_MODE_FULL_IMMIX))
    return 0;

  phase = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_);
  if (phase != ___GC_MAJOR_IDLE &&
      phase != ___GC_MAJOR_CONCURRENT_MARK &&
      phase != ___GC_MAJOR_CONCURRENT_SWEEP)
    return 0;

  ALLOC_MEM_LOCK();

  s = ms->head;
  rem = ___vms->mem.nb_msections_mature_;
  while (rem > 0 && s != 0)
    {
      ___BOOL is_evac = (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR_EVAC);
      ___BOOL post_snapshot =
        (s->major_mark_epoch != ___vms->mem.major_epoch_ &&
         s->major_snapshot_words == 0);
      ___BOOL phase_ok =
        (phase == ___GC_MAJOR_IDLE) ||
        (phase == ___GC_MAJOR_CONCURRENT_MARK && post_snapshot) ||
        (phase == ___GC_MAJOR_CONCURRENT_SWEEP &&
         (post_snapshot || s->major_sweep_state == 2));
      if (phase_ok &&
          s->gc_gen == 1 &&
          s->gc_role == 1 &&
          s->major_hole_count > 0)
        {
          int hit = -1;
          int j;
          for (j = ___CAST(int, s->major_hole_count) - 1; j >= 0; j--)
            {
              /* During MINOR_EVAC or on any pre-GC dirty mature section, only
               * claim disjoint card-aligned tail holes (>= minor_scan_words)
               * so parallel card/evac scanning of [0..minor_scan_words) never
               * races with concurrent hole-bump promotion or card_starts reset. */
              if ((is_evac || s->minor_scan_dirty != 0) &&
                  s->major_hole_starts[j] < s->minor_scan_words)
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
              s->gc_role = 3;
              ALLOC_MEM_UNLOCK();

              if (card_count > 0 && card_lo + card_count <= ___GC_MSECTION_CARDS)
                memset (starts + card_lo, ___GC_CARD_NO_OBJ_START, card_count);

              heap_msection = s;
              ___ps->mem.alloc_msection_base_ = 0;
              alloc_heap_start = half_base + h_lo;
              alloc_heap_limit = half_base + h_hi;
              alloc_heap_ptr = alloc_heap_start;
              return 1;
            }
        }
      s = s->next;
      rem--;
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
  if (sec->major_mark_epoch == ___vms->mem.major_epoch_ &&
      ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_SWEEP)
    sec->major_snapshot_words += promoted;
  sec->major_hole_start = 0;
  sec->major_hole_end = 0;
  if (rem_hi > rem_lo)
    gc_immix_push_hole (sec, rem_lo, rem_hi);
  if (___vms->mem.minor_surv_enabled_ != 0)
    {
      unsigned int c;
      for (c = 0; c < ___GC_MSECTION_CARDS; c++)
        if (___U8_LOAD_RELAXED(&sec->card_bytes[c]) != 0)
          {
            ___WORD_STORE_RELEASE(&sec->card_dirty_any, 1);
            break;
          }
    }
  sec->gc_role = 1;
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

  s->gc_gen = 0;
  s->gc_role = 0;
  s->gc_flags = ___GC_SEC_VIRGIN_EMPTY;
  s->gc_full_span = 0;
  s->mature_words = 0;
  s->major_snapshot_words = 0;
  s->major_hole_start = 0;
  s->major_hole_end = 0;
  s->major_hole_count = 0;
  s->major_sweep_state = 0;
  gc_section_reset_cards (s);
  gc_section_reset_card_starts (s);

  if (___vms->mem.nb_msections_mature_ > 0)
    ___vms->mem.nb_msections_mature_--;

  if (___vms->mem.young_head_ == 0)
    ___vms->mem.young_head_ = s;
}

/*---------------------------------------------------------------------------*/

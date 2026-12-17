/*---------------------------------------------------------------------------*/

/*
 * Generational Minor vs Full GC selection, section setup/sealing, and
 * parallel O(dirty) remembered-set scanning.
 */


/*
 * Select Minor GC vs Full GC at STW entry on Processor 0.
 *
 * Explicit (##gc), large still overflow, VM processor-count resize, custom
 * msection allocators, or high mature occupancy run Full GC; steady-state
 * allocation-triggered collections run O(Y + dirty) Minor GC.
 */
___HIDDEN int gc_select_minor_or_full
   ___P((___virtual_machine_state ___vms,
         ___SIZE_TS requested_words_still,
         ___BOOL force_contract),
        (___vms,
         requested_words_still,
         force_contract)
___virtual_machine_state ___vms;
___SIZE_TS requested_words_still;
___BOOL force_contract;)
{
  int np = ___vms->processor_count;
  int total_sec;
  int mature_sec;
  int young_sec;
  ___SIZE_TS total_young_words = 0;
  ___SIZE_TS evac_words = 0;
  int evac_count = 0;
  int max_promo_sections;
  int p;

  ___vms->mem.minor_surv_enabled_ = 0;

  if (___vms->mem.custom_msection_alloc_ != 0 ||
      ___vms->mem.the_msections_ == 0 ||
      (___vms->mem.nb_msections_mature_ == 0 && ___vms->mem.nb_msections_survivor_ == 0))
    return ___GC_MODE_FULL;

  total_sec = ___vms->mem.the_msections_->nb_sections;
  mature_sec = ___vms->mem.nb_msections_mature_;
  young_sec = total_sec - mature_sec - ___vms->mem.nb_msections_survivor_;

  if (force_contract ||
      requested_words_still > 0 ||
      ___vms->mem.target_processor_count_ != np)
    {
      /* Full non-moving Immix GC promotes all live Eden + Survivor into Mature
       * before sweeping Mature in-place. Reserve full worst-case copy headroom
       * for Eden + Survivor when unbounded so promotion can never overflow. */
      ___SIZE_TS fc_copy_w = ___vms->mem.occupied_words_survivor_;
      int fc_need_young;
      for (p = 0; p < np; p++)
        {
          ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
          ___SIZE_TS hw = (ps->mem.alloc_heap_ptr_ > ps->mem.alloc_heap_start_)
            ? ___CAST(___SIZE_TS, ps->mem.alloc_heap_ptr_ - ps->mem.alloc_heap_start_) : 0;
          ___SIZE_TS sw = (ps->mem.alloc_stack_start_ > ps->mem.alloc_stack_ptr_)
            ? ___CAST(___SIZE_TS, ps->mem.alloc_stack_start_ - ps->mem.alloc_stack_ptr_) : 0;
          fc_copy_w += ps->mem.words_prev_msections_ + hw + sw;
        }
      fc_copy_w += (fc_copy_w >> 3) + ___CAST(___SIZE_TS, 16 * np);
      fc_need_young =
        np + ___CAST(int, fc_copy_w / ((___MSECTION_SIZE >> 1) - 64)) + np + 4;
      if (fc_need_young < 2 * np + 4)
        fc_need_young = 2 * np + 4;
      if (___GSTATE->setup_params.max_heap == 0 && young_sec < fc_need_young)
        {
          int needed_total = mature_sec + ___vms->mem.nb_msections_survivor_ + fc_need_young;
          adjust_msections (&___vms->mem.the_msections_, needed_total);
          gc_refresh_young_head (___vms);
          gc_radix_rebuild (___vms);
          young_sec = ___vms->mem.the_msections_->nb_sections - mature_sec - ___vms->mem.nb_msections_survivor_;
        }
      if (young_sec < 2 * np)
        return ___GC_MODE_FULL;
      return ___GC_MODE_FULL_IMMIX;
    }

  /* Under max_heap, proactively run Full Immix GC before mature space crowds the cap. */
  if (___GSTATE->setup_params.max_heap > 0)
    {
      ___SIZE_TS max_w = ___GSTATE->setup_params.max_heap >> ___LWS;
      ___SIZE_TS still_w = ___vms->mem.occupied_words_still_;
      int cap_sec = (max_w > still_w)
                    ? ___CAST(int, (max_w - still_w) / ___MSECTION_SIZE)
                    : 0;
      if (cap_sec <= np + 2 || (mature_sec + ___vms->mem.nb_msections_survivor_) * 2 >= (cap_sec - np))
        return (young_sec < 2 * np) ? ___GC_MODE_FULL : ___GC_MODE_FULL_IMMIX;
    }

  /* Count bounded incremental evacuation batch (scaling smoothly with mature
   * heap size so fragmented sections drain before RSS ratchets).
   * When mature space is severely sparse (< 6.25% average occupancy across
   * >= 8 sections while IDLE), also include sparse gc_role == 1 sections so
   * MINOR_EVAC compacts them safely (even with gc_full_span == 1). */
  {
    int evac_limit = ___GC_MAX_EVAC_SECS_PER_MINOR;
    ___BOOL severe_sparse =
      (mature_sec >= 8 &&
       ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IDLE &&
       ___vms->mem.occupied_words_mature_movable_ * 16 <
         ___CAST(___SIZE_TS, mature_sec) * ___MSECTION_SIZE);
    if (severe_sparse)
      {
        evac_limit = mature_sec;
      }
    else if (mature_sec > 32)
      {
        int scaled = mature_sec >> 2;
        if (scaled > evac_limit)
          evac_limit = scaled;
        if (evac_limit > 64)
          evac_limit = 64;
      }

    if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IDLE)
      {
        ___msection *s = ___vms->mem.the_msections_->head;
        int rem = mature_sec;
        while (rem > 0 && s != 0 && evac_count < evac_limit)
          {
            ___BOOL cand = (s->gc_role == 2) ||
              (severe_sparse && s->gc_role == 1 &&
               s->mature_words < (___MSECTION_SIZE >> 3));
            if (cand)
              {
                evac_count++;
                evac_words += (s->major_snapshot_words > 0)
                              ? s->major_snapshot_words
                              : s->mature_words;
              }
            s = s->next;
            rem--;
          }
      }

    /* Crossing major_trigger_mature_sections_ starts Concurrent SATB Major GC
     * at Minor GC end; escalate to synchronous Full Immix GC at 2x backstop
     * only when no queued evacuations or active Concurrent Sweep are draining mature space. */
    if (evac_count == 0 &&
        ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_CONCURRENT_SWEEP &&
        ___vms->mem.major_trigger_mature_sections_ > 0 &&
        mature_sec >= ___vms->mem.major_trigger_mature_sections_ * 2)
      return (young_sec < 2 * np) ? ___GC_MODE_FULL : ___GC_MODE_FULL_IMMIX;

    if (young_sec < 2 * np + 2)
      return (young_sec < 2 * np) ? ___GC_MODE_FULL : ___GC_MODE_FULL_IMMIX;

    /* Compute strict upper bound on promotion sections needed at 100% survival. */
    for (p = 0; p < np; p++)
      {
        ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
        ___SIZE_TS heap_w =
          (ps->mem.alloc_heap_ptr_ > ps->mem.alloc_heap_start_)
          ? ___CAST(___SIZE_TS, ps->mem.alloc_heap_ptr_ - ps->mem.alloc_heap_start_)
          : 0;
        ___SIZE_TS stack_w =
          (ps->mem.alloc_stack_start_ > ps->mem.alloc_stack_ptr_)
          ? ___CAST(___SIZE_TS, ps->mem.alloc_stack_start_ - ps->mem.alloc_stack_ptr_)
          : 0;
        total_young_words += ps->mem.words_prev_msections_ + heap_w + stack_w;
      }

    ___vms->mem.minor_young_allocated_words_ = total_young_words;
    ___vms->mem.minor_pre_mature_words_ = ___vms->mem.occupied_words_mature_movable_;
    ___vms->mem.minor_prev_surv_words_ = ___vms->mem.occupied_words_survivor_;

    {
      ___BOOL want_surv =
        (___vms->mem.surv_demand_active_ != 0) &&
        (___vms->mem.perm_build_streak_ < 3u);
      ___SIZE_TS total_copy_words =
        total_young_words + ___vms->mem.occupied_words_survivor_ + evac_words;
      total_copy_words += (total_copy_words >> 3) + ___CAST(___SIZE_TS, 16 * np);
      max_promo_sections =
        ___CAST(int, total_copy_words / ((___MSECTION_SIZE >> 1) - 64)) +
        (want_surv ? (2 * np + 2) : (np + 1));

      if (young_sec - np < max_promo_sections)
        {
          /* Ensure zero stack/mature/survivor sharing: only pre-expand if unbounded, else Full Immix GC. */
          int needed_total =
            mature_sec + ___vms->mem.nb_msections_survivor_ + np + max_promo_sections;
          if (___GSTATE->setup_params.max_heap != 0)
            return (young_sec < 2 * np) ? ___GC_MODE_FULL : ___GC_MODE_FULL_IMMIX;

          adjust_msections (&___vms->mem.the_msections_, needed_total);
          if (___vms->mem.the_msections_->nb_sections < needed_total)
            return (young_sec < 2 * np) ? ___GC_MODE_FULL : ___GC_MODE_FULL_IMMIX;
          gc_refresh_young_head (___vms);
          gc_radix_rebuild (___vms);
        }
      ___vms->mem.minor_surv_enabled_ = want_surv ? 1 : 0;
    }

    /* Commit active evacuation batch (gc_role 2 -> 5, plus sparse gc_role 1 -> 5) strictly after admission succeeds. */
    if (evac_count > 0)
      {
        ___msection *s = ___vms->mem.the_msections_->head;
        int rem = mature_sec;
        int activated = 0;
        while (rem > 0 && s != 0 && activated < evac_limit)
          {
            ___BOOL cand = (s->gc_role == 2) ||
              (severe_sparse && s->gc_role == 1 &&
               s->mature_words < (___MSECTION_SIZE >> 3));
            if (cand)
              {
                s->gc_role = 5;
                activated++;
              }
            s = s->next;
            rem--;
          }
        return ___GC_MODE_MINOR_EVAC;
      }
  }

  return ___GC_MODE_MINOR;
}


/*
 * Setup stack and promotion heap msections for a Minor GC.
 * Mature prefix sections keep their existing active_offset untouched; every
 * young-tail section flips its active_offset to its guaranteed-empty opposite
 * half, and resets card_starts / card_bits before accepting promoted objects.
 */
___HIDDEN void setup_stack_heap_vmstate_minor
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var

  ___msection *s;
  ___msection *alloc;
  ___msection *old_alloc = alloc_msection;
  ___msection *last_stack = 0;
  ___BOOL past_old_alloc = 0;
  int np = ___vms->processor_count;
  int i;

  /* Mark existing Survivor band (gc_gen == 2) as from-space (gc_role = 6)
   * without flipping or touching its payload during copying. */
  if (___vms->mem.nb_msections_survivor_ > 0 && ___vms->mem.survivor_head_ != 0)
    {
      int srem = ___vms->mem.nb_msections_survivor_;
      ___msection *ss = ___vms->mem.survivor_head_;
      while (srem > 0 && ss != 0)
        {
          ss->gc_role = 6;
          ss = ss->next;
          srem--;
        }
    }

  /* Flip only young-tail sections; mature prefix stays untouched in place.
   * Sections strictly after old_alloc were never assigned to mutators in the
   * just-ended round so BOTH halves are guaranteed virgin-empty (eligible for
   * 100% full 128,000-word Immix mature promotion). */
  for (s = young_head; s != 0; s = s->next)
    {
      s->active_offset = (___MSECTION_SIZE >> 1) - s->active_offset;
      s->gc_gen = 0;
      s->gc_role = 0;
      s->gc_full_span = 0;
      s->mature_words = 0;
      s->major_hole_count = 0;
      s->major_sweep_state = 0;
      if (past_old_alloc)
        s->gc_flags = ___GC_SEC_VIRGIN_EMPTY;
      else
        s->gc_flags &= ~(___GC_SEC_VIRGIN_EMPTY | ___GC_SEC_HAS_WEAK);
      if (s == old_alloc)
        past_old_alloc = 1;
    }

  ___WORD_STORE_RELAXED(&___vms->mem.surv_claim_epoch_,
                        ___WORD_LOAD_RELAXED(&___vms->mem.surv_claim_epoch_) + 1);
  alloc = young_head;

  /* Assign contiguous stack sections [0..np-1] right at young_head_. */
  for (i = 0; i < np; i++)
    {
      ___processor_state ___ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);

      msection_free_list = 0;
      words_prev_msections = 0;
      stack_msection = 0;
      heap_msection = 0;
      surv_msection = 0;
      surv_heap_start = 0;
      surv_heap_ptr = 0;
      surv_heap_limit = 0;
      surv_heap_chunk_start = 0;
      surv_heap_chunk_limit = 0;
      ___ps->mem.gc_saw_surv_ = 0;
      ___ps->mem.still_surv_retained_ = 0;
      ___ps->mem.gc_wm_cut_fp_ = 0;
      ___ps->mem.gc_wm_cut_link_ = 0;
      ___ps->mem.gc_wm_cold_cf_ = ___FIX(0);

      alloc_msection = alloc;
      alloc->gc_role = 0;
      alloc->gc_flags &= ~___GC_SEC_VIRGIN_EMPTY;
      set_stack_msection (___ps, alloc);
      last_stack = alloc;
      alloc = alloc->next;
    }

  /* Verify old_alloc actually lies in the post-stack tail before O(1) rotation. */
  {
    ___BOOL old_alloc_in_tail = 0;
    if (last_stack != 0 &&
        old_alloc != 0 &&
        old_alloc->next != 0 &&
        alloc != 0 &&
        alloc != old_alloc->next)
      {
        ___msection *chk;
        for (chk = alloc; chk != 0; chk = chk->next)
          if (chk == old_alloc)
            {
              old_alloc_in_tail = 1;
              break;
            }
      }
    if (old_alloc_in_tail)
      {
        ___msections *ms = the_msections;
        ___msection *v_head = old_alloc->next;
        ___msection *v_tail = ms->tail;
        ___msection *y_head = alloc;
        ___msection *y_tail = old_alloc;

        /* Splice: last_stack <-> v_head..v_tail <-> y_head..y_tail -> 0 */
        last_stack->next = v_head;
        v_head->prev = last_stack;
        v_tail->next = y_head;
        y_head->prev = v_tail;
        y_tail->next = 0;
        ms->tail = y_tail;
        alloc = v_head;
      }
  }

  nb_msections_assigned = nb_msections_mature + nb_msections_survivor + np;
  nb_msections_stacks   = np;

  /* Assign initial promotion destinations: claim mature Immix holes first,
   * falling back to virgin-empty full-1MiB promotion sections after stacks. */
  for (i = 0; i < np; i++)
    {
      ___processor_state ___ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);

      if (!gc_immix_try_claim_hole_section (___ps, 0))
        {
          if (alloc != 0)
            {
              alloc_msection = alloc;
              alloc->gc_role = 1;
              set_promo_heap_msection (___ps, alloc);
              alloc = alloc->next;
              nb_msections_assigned++;
            }
          else
            {
              gc_section_reset_cards (stack_msection);
              gc_section_reset_card_starts (stack_msection);
              set_heap_msection_possibly_sharing_with_stack (___ps, stack_msection);
            }
        }

      prepare_heap_msection (___ps);
      scan_ptr = alloc_heap_chunk_start;

      heap_chunks_to_scan = NULL_CHUNK_LINK;
      heap_chunks_to_scan_head = &heap_chunks_to_scan;
      heap_chunks_to_scan_tail = &heap_chunks_to_scan;
    }

#ifndef ___SINGLE_THREADED_VMS
  ___WORD_STORE_RELEASE(&scan_workers_count[0], ___sync_active_count(___vms));
  ___WORD_STORE_RELEASE(&scan_workers_count[1], ___sync_active_count(___vms));
#endif

#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}


/*
 * Seal every active promotion section from this GC (both Minor and Full),
 * splice non-empty promotion sections into the mature prefix, and release
 * empty promotion sections back to the free young tail before resize_heap.
 */
___HIDDEN void gc_seal_and_promote_sections_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int np = ___vms->processor_count;
  int p;
  ___msection *s;
  ___SIZE_TS evac_removed_words = 0;

  /* 1. Seal each processor's current promotion heap_msection. */
  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      ___msection *hm = ps->mem.heap_msection_;

      if (hm != 0 && hm != ps->mem.stack_msection_)
        {
          if (hm->gc_role == 3)
            {
              gc_immix_seal_hole_section (___vms, hm, ps->mem.alloc_heap_ptr_);
            }
          else if (ps->mem.alloc_heap_ptr_ > ps->mem.alloc_heap_start_ + 1)
            {
              ___SIZE_TS used_off;
              ___SIZE_TS cap_words = gc_section_cap_words (hm);
              ___SIZE_TS aligned_next;
              *ps->mem.alloc_heap_ptr_++ = NULL_CHUNK_LINK;
              used_off =
                ___CAST(___SIZE_TS, ps->mem.alloc_heap_ptr_ - ps->mem.alloc_heap_start_);
              aligned_next =
                (used_off + (___GC_CARD_WORDS - 1)) & ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
              hm->major_hole_count = 0;
              hm->major_hole_start = 0;
              hm->major_hole_end = 0;
              if (aligned_next < cap_words &&
                  (cap_words - aligned_next) >= ___GC_IMMIX_MIN_HOLE_WORDS)
                {
                  if (aligned_next > used_off)
                    gc_immix_emit_filler (hm, ps->mem.alloc_heap_start_, used_off, aligned_next);
                  hm->mature_words = aligned_next;
                  gc_immix_push_hole (hm, aligned_next, cap_words);
                }
              else
                {
                  hm->mature_words = used_off;
                }
              hm->gc_role = 1;
            }
          else
            {
              hm->mature_words = 0;
              hm->gc_role = 0;
              hm->gc_full_span = 0;
            }
        }

      seal_surv_msection_pstate (ps);
      ps->mem.words_prev_msections_ = 0;
    }

  /* 1a-surv. Unlink dying old Survivor sections (gc_gen == 2, gc_role == 6) back
   * to the free young tail as 100% virgin-empty before splicing new Survivor sections. */
  if (___vms->mem.nb_msections_survivor_ > 0 && ___vms->mem.survivor_head_ != 0)
    {
      ___msection *ss = ___vms->mem.survivor_head_;
      int srem = ___vms->mem.nb_msections_survivor_;
      while (srem > 0 && ss != 0)
        {
          ___msection *next = ss->next;
          if (ss->gc_gen == 2 && ss->gc_role == 6)
            gc_unlink_dying_survivor_section (___vms, ss);
          ss = next;
          srem--;
        }
      ___vms->mem.occupied_words_survivor_ = 0;
      gc_refresh_young_head (___vms);
    }

  /* 1b. Unlink active evacuated mature sections (gc_role == 5) and subtract exact
   * swept live words (never full mature_words) from occupied_words_mature_movable_. */
  if (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR_EVAC &&
      ___vms->mem.the_msections_ != 0)
    {
      ___msection *ms = ___vms->mem.the_msections_->head;
      int rem = ___vms->mem.nb_msections_mature_;
      while (rem > 0 && ms != 0)
        {
          ___msection *next = ms->next;
          if (ms->gc_role == 5)
            {
              ___SIZE_TS evac_live_w =
                (ms->major_snapshot_words > 0)
                ? ms->major_snapshot_words
                : ms->mature_words;
              evac_removed_words += evac_live_w;
              if (___vms->mem.occupied_words_mature_movable_ >= evac_live_w)
                ___vms->mem.occupied_words_mature_movable_ -= evac_live_w;
              else
                ___vms->mem.occupied_words_mature_movable_ = 0;
              ms->major_snapshot_words = 0;
              gc_immix_unlink_dead_mature_section (___vms, ms);
            }
          ms = next;
          rem--;
        }
      gc_refresh_young_head (___vms);
    }

  /* 2. Splice every non-empty promotion section (gc_role == 1) into mature prefix
   * (disabled only when a user-supplied custom_msection_alloc may not honor
   * 1 MiB self-alignment). */
  if (___vms->mem.custom_msection_alloc_ == 0)
    {
      s = ___vms->mem.young_head_;
      while (s != 0)
        {
          ___msection *next = s->next;
          if (s->gc_role == 1 && s->mature_words > 0)
            {
              gc_upgrade_promoted_full_span (___vms, s);
              move_msection_to_mature_prefix (___vms, s);
            }
          else if (s->gc_role == 7 && s->mature_words > 0)
            {
              move_msection_to_survivor_band (___vms, s);
            }
          else
            {
              s->gc_role = 0;
              s->mature_words = 0;
            }
          s = next;
        }
    }

  ___vms->mem.nb_msections_assigned_ =
    ___vms->mem.nb_msections_mature_ +
    ___vms->mem.nb_msections_survivor_ +
    ___vms->mem.nb_msections_stacks_;
  ___vms->mem.card_overflow_any_ = 0;
  {
    int sp;
    ___WORD keep_still_dirty = 0;
    for (sp = 0; sp < np; sp++)
      {
        ___processor_state sps = ___PSTATE_FROM_PROCESSOR_ID(sp, ___vms);
        if (sps->mem.still_surv_retained_ != 0)
          keep_still_dirty = 1;
      }
    ___vms->mem.still_dirty_any_ = keep_still_dirty;
  }

  gc_update_survivor_feedback_vmstate (___vms, evac_removed_words);

  if (___vms->mem.gc_is_minor_ == ___GC_MODE_FULL)
    {
      ___vms->mem.minor_young_words_since_major_ = 0;
      gc_update_major_trigger_vmstate (___vms);
    }
}


/*
 * Assign a fresh empty YOUNG heap_msection (gc_gen == 0) to every processor
 * right after resize_heap so mutators strictly allocate ___MOVABLE0 objects in
 * young sections, preserving 100% mature-section purity.
 */
___HIDDEN void gc_assign_post_gc_young_heaps_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int np = ___vms->processor_count;
  ___msection *alloc = ___vms->mem.young_head_;
  int i;

  /* Skip the `np` contiguous stack sections at young_head_. */
  for (i = 0; i < np && alloc != 0; i++)
    {
      ___vms->mem.alloc_msection_ = alloc;
      alloc = alloc->next;
    }

  for (i = 0; i < np; i++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);

      if (alloc != 0)
        {
          alloc->active_offset = (___MSECTION_SIZE >> 1);
          alloc->gc_gen = 0;
          alloc->gc_role = 0;
          alloc->gc_full_span = 0;
          alloc->gc_flags &= ~___GC_SEC_VIRGIN_EMPTY;
          alloc->mature_words = 0;
          ___vms->mem.alloc_msection_ = alloc;
          ___vms->mem.nb_msections_assigned_++;
          set_heap_msection (ps, alloc);
          alloc = alloc->next;
        }
      else
        {
          /* Extreme tight-max_heap fallback: share with processor's stack section. */
          set_heap_msection_possibly_sharing_with_stack (ps, ps->mem.stack_msection_);
        }

      ps->mem.words_prev_msections_ = 0;
      memset (ps->mem.wb_card_cache_, 0, sizeof (ps->mem.wb_card_cache_));
      ___WORD_STORE_RELAXED(&ps->mem.local_young_escaped_, 0);
      ps->mem.gc_local_eligible_ = 0;
      ps->mem.satb_seen_epoch_ = 0;
    }

  /* Every remaining unassigned young tail section is now guaranteed 100% virgin-empty. */
  while (alloc != 0)
    {
      alloc->active_offset = (___MSECTION_SIZE >> 1);
      alloc->gc_gen = 0;
      alloc->gc_role = 0;
      alloc->gc_full_span = 0;
      alloc->gc_flags = ___GC_SEC_VIRGIN_EMPTY;
      alloc = alloc->next;
    }
}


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


/*
 * Scan all dirty 64-word cards in mature sections owned by this processor
 * (partitioned by sec_idx % np == id, guaranteeing zero cross-core races on
 * multi-card objects such as GC hash tables, wills, or large vectors).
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

  if (___vms->mem.the_msections_ == 0 || mature_n <= 0 || active_n <= 0 || active_rank < 0)
    return;

  sec = ___vms->mem.the_msections_->head;

  for (sec_idx = 0; sec_idx < mature_n && sec != 0; sec_idx++, sec = sec->next)
    {
      ___WORD *half_base;
      ___WORD *half_end;
      ___U8 *cbytes;
      ___U8 *starts;
      ___WORD *cursor;
      unsigned int cidx_base;
      unsigned int cidx_end;
      unsigned int cidx;

      if ((sec_idx % active_n) != active_rank)
        continue;

      /* Selective evacuation must scan every surviving pinned mature section
       * completely so all authoritative references to evacuated sections are
       * rewritten (enforcing full pinned-section relocation closure).
       * Sections with gc_role == 3 during MINOR_EVAC only hold disjoint tail
       * holes starting at >= mature_words, so scanning [0..mature_words) is
       * race-free; preserve their card table so concurrent tail-hole writers
       * never lose Mature->Survivor dirty marks. */
      if (gc_is_minor == ___GC_MODE_MINOR_EVAC)
        {
          ___WORD *p;
          if (sec->gc_role != 1 && sec->gc_role != 2 && sec->gc_role != 3)
            continue;

          if (sec->gc_role != 3)
            gc_section_reset_cards (sec);

          half_base = sec->base + sec->active_offset;
          half_end = half_base + sec->mature_words;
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
                  if (___vms->mem.minor_surv_enabled_ != 0 && ___ps->mem.gc_saw_surv_ != 0)
                    gc_dirty_mature_range (sec, p, p + 1 + words);
                }
              p += 1 + words;
            }
          continue;
        }

      if (___WORD_LOAD_ACQUIRE(&sec->card_dirty_any) == 0)
        continue;

      ___WORD_STORE_RELEASE(&sec->card_dirty_any, 0);

      half_base = sec->base + sec->active_offset;
      half_end = half_base + sec->mature_words;
      if (half_end <= half_base)
        continue;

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
          if (sec->gc_role == 3)
            {
              ___WORD *c_lo = ___CAST(___WORD*,
                                      ___CAST(___UWORD, sec)
                                      + (___CAST(___UWORD, cidx) << (___GC_CARD_SHIFT_WORDS + ___LWS)));
              ___WORD *c_hi = c_lo + ___GC_CARD_WORDS;
              ___WORD *h_lo = half_base + sec->major_hole_start;
              ___WORD *h_hi = half_base + sec->major_hole_end;
              if (c_lo < h_hi && c_hi > h_lo)
                {
                  ___WORD_STORE_RELEASE(&sec->card_dirty_any, 1);
                  cidx++;
                  continue;
                }
            }
          cbytes[cidx] = 0;
          ___ps->mem.gc_saw_surv_ = 0;

          {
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
                          mark_array (___PSP scan_lo, ___CAST(___WORD, scan_hi - scan_lo));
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
                        /* Special layout (weak/frame/cont/closure/sym/key): scan whole object once. */
                        scan (___PSP p + 1, head, 0);
                        p = obj_end;
                        if (obj_end > cursor)
                          cursor = obj_end;
                      }
                  }
              }
          }
          if (___vms->mem.minor_surv_enabled_ != 0 && ___ps->mem.gc_saw_surv_ != 0)
            {
              ___U8_STORE_RELEASE(&cbytes[cidx], 1);
              ___WORD_STORE_RELEASE(&sec->card_dirty_any, 1);
            }
          cidx++;
        }
    }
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

  /* Selective evacuation requires scanning every mature still object so
   * pointers into evacuating sections are rewritten regardless of card dirtiness. */
  if (gc_is_minor == ___GC_MODE_MINOR_EVAC)
    {
      ___WORD *base = ___CAST(___WORD*, still_objs);
      while (base != 0)
        {
          if ((base[___STILL_MARK] & 3) == ___STILL_MATURE_DIRTY)
            base[___STILL_MARK] =
              (base[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_CLEAN;
          if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(base[___STILL_HEADER])))
            {
              ___ps->mem.gc_saw_surv_ = 0;
              scan (___PSP base + ___STILL_BODY, base[___STILL_HEADER], 0);
              if (___vms->mem.minor_surv_enabled_ != 0 && ___ps->mem.gc_saw_surv_ != 0)
                {
                  base[___STILL_MARK] =
                    (base[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_DIRTY;
                  ___ps->mem.still_surv_retained_ = 1;
                }
            }
          base = ___CAST(___WORD*, base[___STILL_LINK]);
        }
      return;
    }

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.still_dirty_any_) == 0)
    return;

  for (p = 0; p < np; p++)
    {
      if (___PSTATE_FROM_PROCESSOR_ID(p, ___vms)->mem.gc_still_hints_.overflow != 0)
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
          if (base != 0 && (base[___STILL_MARK] & 3) == ___STILL_MATURE_DIRTY)
            {
              base[___STILL_MARK] =
                (base[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_CLEAN;
              ___ps->mem.gc_saw_surv_ = 0;
              scan (___PSP base + ___STILL_BODY, base[___STILL_HEADER], 0);
              if (___vms->mem.minor_surv_enabled_ != 0 && ___ps->mem.gc_saw_surv_ != 0)
                {
                  base[___STILL_MARK] =
                    (base[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_DIRTY;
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
          if ((base[___STILL_MARK] & 3) == ___STILL_MATURE_DIRTY)
            {
              base[___STILL_MARK] =
                (base[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_CLEAN;
              ___ps->mem.gc_saw_surv_ = 0;
              scan (___PSP base + ___STILL_BODY, base[___STILL_HEADER], 0);
              if (___vms->mem.minor_surv_enabled_ != 0 && ___ps->mem.gc_saw_surv_ != 0)
                {
                  base[___STILL_MARK] =
                    (base[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_DIRTY;
                  ___ps->mem.still_surv_retained_ = 1;
                }
            }
          base = ___CAST(___WORD*, base[___STILL_LINK]);
        }
    }
}

/*---------------------------------------------------------------------------*/

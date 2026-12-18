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

  {
    int used_full_eden = 0;
    int virgin_secs = 0;
    {
      ___msection *ys = ___vms->mem.young_head_;
      ___msection *old_alloc = ___vms->mem.alloc_msection_;
      ___BOOL past_alloc = (old_alloc == 0 || old_alloc->gc_gen != 0);
      while (ys != 0)
        {
          if (past_alloc)
            virgin_secs++;
          else if (ys->gc_full_span != 0)
            used_full_eden++;
          if (ys == old_alloc)
            past_alloc = 1;
          ys = ys->next;
        }
    }

  if (force_contract ||
      requested_words_still > 0 ||
      ___vms->mem.target_processor_count_ != np)
    {
    admit_full_immix:
      {
      /* Full non-moving Immix GC promotes all live Eden + Survivor into Mature
       * before sweeping Mature in-place. Reserve full worst-case copy headroom
       * for Eden + Survivor when unbounded so promotion can never overflow. */
      ___SIZE_TS fc_copy_w = ___vms->mem.occupied_words_survivor_;
      ___SIZE_TS fc_sec_cap =
        (___GSTATE->setup_params.max_heap == 0 && ___vms->mem.custom_msection_alloc_ == 0)
        ? (___MSECTION_SIZE - 64)
        : ((___MSECTION_SIZE >> 1) - 64);
      int fc_need_dest;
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
      fc_need_dest = ___CAST(int, fc_copy_w / fc_sec_cap) + np + 4;
      fc_need_young = np + fc_need_dest;
      if (fc_need_young < 2 * np + 4)
        fc_need_young = 2 * np + 4;
      if (___GSTATE->setup_params.max_heap == 0 &&
          (young_sec - used_full_eden < fc_need_young || virgin_secs < fc_need_dest))
        {
          int add_for_young =
            (young_sec - used_full_eden < fc_need_young)
            ? (fc_need_young - (young_sec - used_full_eden))
            : 0;
          int add_for_virgin =
            (virgin_secs < fc_need_dest)
            ? (fc_need_dest - virgin_secs)
            : 0;
          int add_secs = (add_for_young > add_for_virgin) ? add_for_young : add_for_virgin;
          int needed_total = total_sec + add_secs;
          adjust_msections (&___vms->mem.the_msections_, needed_total);
          gc_refresh_young_head (___vms);
          gc_radix_rebuild (___vms);
          young_sec = ___vms->mem.the_msections_->nb_sections - mature_sec - ___vms->mem.nb_msections_survivor_;
        }
      if (young_sec - used_full_eden < 2 * np)
        return ___GC_MODE_FULL;
      return ___GC_MODE_FULL_IMMIX;
      }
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
        return (young_sec - used_full_eden < 2 * np) ? ___GC_MODE_FULL : ___GC_MODE_FULL_IMMIX;
    }

  /* Word-budgeted incremental evacuation: bound copied live words per STW Minor
   * GC (2 MiB non-sparse / 4 MiB severe-sparse, always >= 1 section) so dense
   * mature heaps keep sub-millisecond pauses while sparse heaps collapse fast. */
  {
    int evac_limit = ___GC_MAX_EVAC_SECS_PER_MINOR;
    ___BOOL severe_sparse =
      (mature_sec >= 8 &&
       ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IDLE &&
       ___vms->mem.occupied_words_mature_movable_ * 16 <
         ___CAST(___SIZE_TS, mature_sec) * ___MSECTION_SIZE);
    ___SIZE_TS evac_word_budget =
      severe_sparse
      ? (___CAST(___SIZE_TS, 4) * ___MSECTION_SIZE)
      : (___CAST(___SIZE_TS, 2) * ___MSECTION_SIZE);
    if (severe_sparse)
      {
        evac_limit = mature_sec;
      }
    else if (mature_sec > 32)
      {
        int scaled = mature_sec >> 3;
        if (scaled > evac_limit)
          evac_limit = scaled;
        if (evac_limit > 16)
          evac_limit = 16;
      }

    ___SIZE_TS total_queued_reclaim = 0;
    int total_cand_count = 0;
    ___BOOL batch_full = 0;

    if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IDLE)
      {
        ___msection *s = ___vms->mem.the_msections_->head;
        int rem = mature_sec;
        while (rem > 0 && s != 0)
          {
            ___BOOL cand = (s->gc_role == 2) ||
              (severe_sparse && s->gc_role == 1 &&
               s->mature_words < (___MSECTION_SIZE >> 3));
            if (cand)
              {
                ___SIZE_TS w = (s->major_snapshot_words > 0)
                               ? s->major_snapshot_words
                               : s->mature_words;
                total_cand_count++;
                if (___MSECTION_SIZE > w)
                  total_queued_reclaim += (___MSECTION_SIZE - w);
                if (!batch_full)
                  {
                    if (evac_count > 0 && evac_words + w > evac_word_budget)
                      batch_full = 1;
                    else
                      {
                        evac_count++;
                        evac_words += w;
                        if (evac_count >= evac_limit)
                          batch_full = 1;
                      }
                  }
              }
            s = s->next;
            rem--;
          }
      }

    /* Amortize the O(L) mature pointer-fixup scan required by MINOR_EVAC:
     * compare TOTAL queued reclaimable waste against 12.5% of live mature
     * words (while bounding each GC's copied live words by evac_word_budget). */
    if (evac_count > 0 && !severe_sparse && ___GSTATE->setup_params.max_heap == 0)
      {
        ___SIZE_TS min_reclaim = ___vms->mem.occupied_words_mature_movable_ >> 3;
        ___SIZE_TS max_min_reclaim = ___CAST(___SIZE_TS, 32) * ___MSECTION_SIZE;
        if (min_reclaim > max_min_reclaim)
          min_reclaim = max_min_reclaim;
        if (total_queued_reclaim < min_reclaim)
          {
            evac_count = 0;
            evac_words = 0;
            ___vms->mem.major_evac_pending_ = 0;
          }
      }
    if (evac_count == 0 || evac_count >= total_cand_count)
      ___vms->mem.major_evac_pending_ = 0;

    /* Crossing major_trigger_mature_sections_ starts Concurrent SATB Major GC
     * at Minor GC end; escalate to synchronous Full Immix GC at 2x backstop
     * only when no queued evacuations or active Concurrent Sweep are draining mature space. */
    if (evac_count == 0 &&
        ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_CONCURRENT_SWEEP &&
        ___vms->mem.major_trigger_mature_sections_ > 0 &&
        mature_sec >= ___vms->mem.major_trigger_mature_sections_ * 2)
      goto admit_full_immix;

    if (___GSTATE->setup_params.max_heap != 0 &&
        young_sec - used_full_eden < 2 * np + 2)
      goto admit_full_immix;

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
      ___BOOL full_dest =
        (___GSTATE->setup_params.max_heap == 0 && ___vms->mem.custom_msection_alloc_ == 0);
      ___SIZE_TS dest_cap = full_dest ? (___MSECTION_SIZE - 64) : ((___MSECTION_SIZE >> 1) - 64);
      ___SIZE_TS total_copy_words =
        total_young_words + ___vms->mem.occupied_words_survivor_ + evac_words;
      total_copy_words += (total_copy_words >> 3) + ___CAST(___SIZE_TS, 16 * np);
      max_promo_sections =
        ___CAST(int, total_copy_words / dest_cap) +
        (want_surv ? (2 * np + 2) : (np + 1));

      if (young_sec - used_full_eden - np < max_promo_sections ||
          (full_dest && virgin_secs < max_promo_sections))
        {
          /* Ensure zero stack/mature/survivor/full-eden overlap: pre-expand if unbounded, else Full Immix GC. */
          int add_for_young =
            (young_sec - used_full_eden - np < max_promo_sections)
            ? (max_promo_sections - (young_sec - used_full_eden - np))
            : 0;
          int add_for_virgin =
            (full_dest && virgin_secs < max_promo_sections)
            ? (max_promo_sections - virgin_secs)
            : 0;
          int add_secs = (add_for_young > add_for_virgin) ? add_for_young : add_for_virgin;
          int needed_total = total_sec + add_secs;
          if (___GSTATE->setup_params.max_heap != 0)
            return (young_sec - used_full_eden < 2 * np) ? ___GC_MODE_FULL : ___GC_MODE_FULL_IMMIX;

          adjust_msections (&___vms->mem.the_msections_, needed_total);
          if (___vms->mem.the_msections_->nb_sections < needed_total)
            return (young_sec - used_full_eden < 2 * np) ? ___GC_MODE_FULL : ___GC_MODE_FULL_IMMIX;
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
        while (rem > 0 && s != 0 && activated < evac_count)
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
  ___BOOL past_old_alloc = (old_alloc == 0 || old_alloc->gc_gen != 0);
  int np = ___vms->processor_count;
  int i;

  /* Snapshot pre-GC mature_words and card_dirty_any into immutable per-section
   * scan bounds for ALL non-FULL modes (MINOR, MINOR_EVAC, and FULL_IMMIX)
   * BEFORE the setup BARRIER() and parallel mark/card-scan. Clearing
   * card_dirty_any (and resetting MINOR_EVAC card_bytes) here guarantees that
   * concurrent tail-hole Mature->Survivor dirty marks written during parallel
   * mark are never wiped by scan_dirty_mature_cards and never race with it. */
  if (___vms->mem.the_msections_ != 0 && ___vms->mem.nb_msections_mature_ > 0)
    {
      ___BOOL is_evac = (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR_EVAC);
      int rem = ___vms->mem.nb_msections_mature_;
      s = ___vms->mem.the_msections_->head;
      while (rem > 0 && s != 0)
        {
          s->minor_scan_words = s->mature_words;
          s->minor_scan_dirty =
            (___WORD_LOAD_RELAXED(&s->card_dirty_any) != 0) ? 1 : 0;
          ___WORD_STORE_RELEASE(&s->card_dirty_any, 0);
          if (is_evac && (s->gc_role == 1 || s->gc_role == 2))
            memset (___CAST(void*, s->card_bytes), 0, sizeof (s->card_bytes));
          s = s->next;
          rem--;
        }
    }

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
      if (!past_old_alloc && s->gc_full_span != 0)
        {
          /* Full-span 1 MiB Eden from-space: BOTH halves hold live objects
           * until copying finishes. Keep active_offset = 0 and tag gc_role = 8
           * so it is quarantined at the tail and never overwritten. */
          s->gc_gen = 0;
          s->gc_role = 8;
          s->gc_flags = 0;
          s->mature_words = 0;
          s->major_hole_count = 0;
          s->major_sweep_state = 0;
        }
      else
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
        }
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
      ___ps->mem.alloc_msection_base_ = 0;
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

  /* Quarantine all gc_role == 8 full-span Eden from-space sections contiguously
   * at the very tail of the_msections_ so next_msection_without_locking stops
   * cleanly at the first gc_role == 8 without skipping usable gc_role == 0. */
  if (last_stack != 0 && alloc != 0)
    {
      ___msections *ms = the_msections;
      ___msection *keep_head = 0, *keep_tail = 0;
      ___msection *quar_head = 0, *quar_tail = 0;
      ___msection *cur = alloc;
      while (cur != 0)
        {
          ___msection *nxt = cur->next;
          cur->prev = 0;
          cur->next = 0;
          if (cur->gc_role == 8)
            {
              if (quar_tail != 0) { quar_tail->next = cur; cur->prev = quar_tail; }
              else quar_head = cur;
              quar_tail = cur;
            }
          else
            {
              if (keep_tail != 0) { keep_tail->next = cur; cur->prev = keep_tail; }
              else keep_head = cur;
              keep_tail = cur;
            }
          cur = nxt;
        }
      if (keep_head != 0)
        {
          last_stack->next = keep_head;
          keep_head->prev = last_stack;
          if (quar_head != 0)
            {
              keep_tail->next = quar_head;
              quar_head->prev = keep_tail;
              ms->tail = quar_tail;
            }
          else
            ms->tail = keep_tail;
          alloc = keep_head;
        }
      else if (quar_head != 0)
        {
          last_stack->next = quar_head;
          quar_head->prev = last_stack;
          ms->tail = quar_tail;
          alloc = 0;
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
      memset (ps->mem.wb_young_sec_cache_, 0, sizeof (ps->mem.wb_young_sec_cache_));
      memset (ps->mem.wb_card_cache_, 0, sizeof (ps->mem.wb_card_cache_));
      /* On single-processor VMs (np == 1), core-private local nursery GC is
       * unused; keep local_young_escaped_ = 1 so wb_card_cache_ and
       * wb_young_sec_cache_ populate immediately at full hit rate. */
      ___WORD_STORE_RELAXED(&ps->mem.local_young_escaped_, (np > 1) ? 0 : 1);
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



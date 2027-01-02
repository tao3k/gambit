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
          if (___U8_LOAD_ACQUIRE(&hm->gc_role) == 3)
            {
              gc_immix_seal_hole_section (___vms, hm, ps->mem.alloc_heap_ptr_,
                                          ps->mem.promo_chunk_words_);
            }
          else if (ps->mem.alloc_heap_ptr_ > ps->mem.alloc_heap_start_ + 1)
            {
              *ps->mem.alloc_heap_ptr_++ = NULL_CHUNK_LINK;
              ps->mem.promo_chunk_words_++;
              gc_immix_seal_fresh_promo_section (___vms,
                                                 hm,
                                                 ps->mem.alloc_heap_start_,
                                                 ps->mem.alloc_heap_ptr_,
                                                 ps->mem.promo_chunk_words_,
                                                 1);
            }
          else
            {
              hm->mature_words = 0;
              ___U8_STORE_RELEASE(&hm->gc_role, 0);
              hm->gc_full_span = 0;
            }
        }

      seal_surv_msection_pstate (ps);
      ps->mem.words_prev_msections_ = 0;
    }

  /* 1a-surv. Unlink dying oldest Survivor sections (gc_gen == 2, gc_role == 6)
   * back to the free young tail as 100% virgin-empty, preserving younger
   * in-place Beltway Survivor cohorts (gc_role == 7) and their live word count. */
  if (___vms->mem.nb_msections_survivor_ > 0 && ___vms->mem.survivor_head_ != 0)
    {
      ___msection *ss = ___vms->mem.survivor_head_;
      int srem = ___vms->mem.nb_msections_survivor_;
      while (srem > 0 && ss != 0)
        {
          ___msection *next = ss->next;
          if (ss->gc_gen == 2 && ___U8_LOAD_ACQUIRE(&ss->gc_role) == 6)
            {
              ___SIZE_TS dead_w = ss->mature_words;
              if (___vms->mem.occupied_words_survivor_ >= dead_w)
                ___vms->mem.occupied_words_survivor_ -= dead_w;
              else
                ___vms->mem.occupied_words_survivor_ = 0;
              gc_unlink_dying_survivor_section (___vms, ss);
            }
          ss = next;
          srem--;
        }
      if (___vms->mem.nb_msections_survivor_ == 0)
        ___vms->mem.occupied_words_survivor_ = 0;
      gc_refresh_young_head (___vms);
    }

  /* 1b. Unlink active evacuated mature sections (gc_role == 5) in O(evac_count)
   * when tracked in evac_active_batch_[], falling back to O(M) only on overflow. */
  if (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR_EVAC &&
      ___vms->mem.the_msections_ != 0)
    {
      if (___vms->mem.evac_active_overflow_ == 0)
        {
          int ek;
          for (ek = 0; ek < ___vms->mem.evac_active_count_; ek++)
            {
              ___msection *ms = ___vms->mem.evac_active_batch_[ek];
              if (ms != 0 && ___U8_LOAD_ACQUIRE(&ms->gc_role) == 5)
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
            }
        }
      else
        {
          ___msection *ms = ___vms->mem.the_msections_->head;
          int rem = ___vms->mem.nb_msections_mature_;
          while (rem > 0 && ms != 0)
            {
              ___msection *next = ms->next;
              if (___U8_LOAD_ACQUIRE(&ms->gc_role) == 5)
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
        }
      ___vms->mem.evac_active_count_ = 0;
      ___vms->mem.evac_active_overflow_ = 0;
      gc_reset_evac_tracked_vmstate (___vms);
      gc_compact_evac_cand_hints_vmstate (___vms);
      gc_refresh_young_head (___vms);
    }

  /* 2. Splice every non-empty promotion section (gc_role == 1 or 7) into mature/survivor
   * stopping at end_alloc in O(Y_used), then clear any quarantined full-span tail. */
  if (___vms->mem.custom_msection_alloc_ == 0)
    {
      ___msection *end_alloc = ___vms->mem.alloc_msection_;
      ___BOOL bound_end =
        (end_alloc != 0 && end_alloc->gc_gen == 0 && ___U8_LOAD_ACQUIRE(&end_alloc->gc_role) != 8);
      s = ___vms->mem.young_head_;
      while (s != 0)
        {
          ___msection *next = s->next;
          ___BOOL reached_end = (bound_end && s == end_alloc);
          if (___U8_LOAD_ACQUIRE(&s->gc_role) == 1 && s->mature_words > 0)
            {
              move_msection_to_mature_prefix (___vms, s);
              gc_upgrade_promoted_full_span (___vms, s);
              if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0))
                gc_record_evac_inbound_vmstate (___vms, s);
            }
          else if (___U8_LOAD_ACQUIRE(&s->gc_role) == 7 && s->mature_words > 0)
            {
              move_msection_to_survivor_band (___vms, s);
            }
          else
            {
              ___U8_STORE_RELEASE(&s->gc_role, 0);
              s->mature_words = 0;
            }
          if (reached_end)
            break;
          s = next;
        }
      if (___vms->mem.young_quar_head_ != 0)
        {
          s = ___vms->mem.young_quar_head_;
          while (s != 0)
            {
              if (s->gc_gen == 0 && ___U8_LOAD_ACQUIRE(&s->gc_role) == 8)
                gc_msection_reset_to_virgin_young (s, 0);
              s = s->next;
            }
          ___vms->mem.young_quar_head_ = 0;
        }
      if (___vms->mem.full_compact_radix_dirty_ != 0)
        {
          ___vms->mem.full_compact_radix_dirty_ = 0u;
          gc_refresh_young_head (___vms);
          gc_radix_rebuild (___vms);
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

  if (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR ||
      ___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR_EVAC)
    {
      if (___vms->mem.high_survival_streak_ == 0u &&
          ___vms->mem.minor_promoted_words_ * 16 <=
            ___vms->mem.minor_young_allocated_words_)
        {
          if (___vms->mem.quiet_minor_streak_ < 255u)
            ___vms->mem.quiet_minor_streak_++;
        }
      else
        {
          ___vms->mem.quiet_minor_streak_ = 0u;
        }
    }
  else
    {
      ___vms->mem.quiet_minor_streak_ = 0u;
    }

  /* Reset minor_scan_dirty strictly after parallel card-scan & hole-claim finish
   * so clean sections remain minor_scan_dirty == 0 on subsequent O(dirty) rounds. */
  if (___vms->mem.dirty_sec_scan_overflow_ == 0)
    {
      ___WORD k;
      for (k = 0; k < ___vms->mem.dirty_sec_scan_count_; k++)
        if (___vms->mem.dirty_sec_scan_[k] != 0)
          ___vms->mem.dirty_sec_scan_[k]->minor_scan_dirty = 0;
      ___vms->mem.dirty_sec_scan_count_ = 0;
    }
  else if (___vms->mem.the_msections_ != 0 &&
           (___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_survivor_) > 0)
    {
      int rem = ___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_survivor_;
      ___msection *ms = ___vms->mem.the_msections_->head;
      while (rem > 0 && ms != 0)
        {
          ms->minor_scan_dirty = 0;
          ms = ms->next;
          rem--;
        }
      ___vms->mem.dirty_sec_scan_overflow_ = 0;
    }

  if (___vms->mem.gc_is_minor_ == ___GC_MODE_FULL)
    {
      ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_count_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_overflow_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_count_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_overflow_, 0);
      ___vms->mem.minor_young_words_since_major_ = 0;
      gc_update_major_trigger_vmstate (___vms);
    }

  /* Always prune any dead/unlinked sections from all mature hint tables even
   * when resize_heap does not contract, preventing stale gc_gen == 0 entries. */
  gc_compact_all_mature_hint_tables_vmstate (___vms);
  free_deferred_old_msections_vmstate (___vms);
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

  {
    int rem_free =
      (___vms->mem.the_msections_ != 0)
      ? (___vms->mem.the_msections_->nb_sections - ___vms->mem.nb_msections_assigned_)
      : np;
    int res_secs = compute_nb_msections_needed (___vms->mem.normal_overflow_reserve_);
    ___BOOL tight_idle_share =
      (___GSTATE->setup_params.max_heap > 0 && np > 1 &&
       rem_free < (np << 1) + res_secs);

    for (i = 0; i < np; i++)
      {
        ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);
        ___BOOL has_thread =
          (___PROCESSOR_CURRENT_THREAD_FIELD(___PROCESSOR_SCMOBJ(ps)) != ___FAL);
#ifndef ___SINGLE_THREADED_VMS
        ___BOOL is_parked_idle =
          (np > 1 && !has_thread && ___AW_LOAD_RELAXED(&ps->idle_parked_) != 0);
#else
        ___BOOL is_parked_idle = 0;
#endif
        ___BOOL is_idle_proc = is_parked_idle || (tight_idle_share && !has_thread);

        if (alloc != 0 && !is_idle_proc)
          {
            alloc->active_offset = 0;
            alloc->gc_gen = 0;
            ___U8_STORE_RELEASE(&alloc->gc_role, 0);
            alloc->gc_full_span = 0;
            ___GC_SEC_FLAGS_CLEAR(alloc, ___GC_SEC_VIRGIN_EMPTY);
            alloc->mature_words = 0;
            ___vms->mem.alloc_msection_ = alloc;
            ___vms->mem.nb_msections_assigned_++;
            set_heap_msection (ps, alloc);
            alloc = alloc->next;
          }
        else
          {
            /* Tight-max_heap fallback: idle processors (or extreme cap pressure)
             * share their stack section so overflow_reserve remains unallocated. */
            set_heap_msection_possibly_sharing_with_stack (ps, ps->mem.stack_msection_);
          }

      ps->mem.words_prev_msections_ = 0;
      ps->mem.local_window_high_surv_ = 0;
      ps->mem.wb_tier_silent_ = 0;
      gc_reset_wb_caches (ps);
      /* On single-processor VMs (np == 1) or when tight max_heap disables
       * core-private PLABs, keep local_young_escaped_ = 1 so mutators allocate
       * directly across the multi-section young nursery and promote directly
       * into Mature Immix holes on STW Minor GC instead of half-flipping one
       * 500 KiB local section at 80% survival. */
      {
        int cap_post = gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                                    gc_occupied_words_still_load (___vms));
        ___BOOL allow_local =
          (np > 1) &&
          gc_policy_allow_local_nursery_plab (
            ___GSTATE->setup_params.max_heap,
            ___vms->mem.custom_msection_alloc_ != 0,
            ___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_survivor_,
            (___vms->mem.the_msections_ != 0) ? ___vms->mem.the_msections_->nb_sections : 0,
            cap_post,
            np);
        ___WORD_STORE_RELAXED(&ps->mem.local_young_escaped_, allow_local ? 0 : 1);
      }
      ps->mem.local_private_dirty_ = 0;
      ps->mem.local_private_tc_ = 0;
      ps->mem.gc_local_eligible_ = 0;
      ps->mem.satb_seen_epoch_ = 0;
      ps->mem.young_weak_alloc_ = 0;
      ___GC_SYNC_WB_FLAGS (ps);
      gc_wb_advance_sticky_cards_post_gc (___vms, ps);
    }
  }

  /* Every remaining unassigned young tail section is now guaranteed 100% virgin-empty. */
  while (alloc != 0)
    {
      gc_msection_reset_to_virgin_young (alloc, 0);
      alloc = alloc->next;
    }
}


/*
 * Finalize a Tier 1 Flat-Copy STW round before resize_heap:
 *   - Undo prepare_heap_msection's `-2` end-of-chunk reservation so mutators
 *     resume allocating directly from `alloc_heap_ptr_` (zero split-Eden bloat).
 *   - Reset any quarantined full-span tail sections (e.g. from a Tier 2 -> Tier 1
 *     collapse) back to clean young sections so resize_heap can unmap them.
 */
___HIDDEN void gc_finalize_flat_copy_pre_resize_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int np = ___vms->processor_count;
  int p;
  ___msection *qs;

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      if (ps->mem.heap_msection_ != 0)
        {
          ps->mem.alloc_heap_limit_ += 2;
          ps->mem.heap_msection_->gc_gen = 0;
          ___U8_STORE_RELEASE(&ps->mem.heap_msection_->gc_role, 0);
          ps->mem.heap_msection_->gc_full_span = 0;
          ps->mem.heap_msection_->mature_words = 0;
        }
    }

  qs = ___vms->mem.young_quar_head_;
  while (qs != 0)
    {
      ___msection *next = qs->next;
      gc_msection_reset_to_virgin_young (qs, 0);
      qs = next;
    }
  ___vms->mem.young_quar_head_ = 0;

  ___vms->mem.nb_msections_mature_ = 0;
  ___vms->mem.nb_msections_survivor_ = 0;
  ___vms->mem.survivor_head_ = 0;
  ___vms->mem.occupied_words_mature_movable_ = 0;
  ___vms->mem.occupied_words_survivor_ = 0;
  if (___vms->mem.minor_pre_mature_words_ > 0)
    {
      ___vms->mem.major_sweep_collapsed_ = 1;
      ___vms->mem.major_confirmed_live_words_ = 0;
      ___vms->mem.major_backoff_anchor_words_ = 0;
      ___vms->mem.major_idle_backoff_ = 0;
      ___vms->mem.minor_pre_mature_words_ = 0;
    }
  ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_overflow_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_overflow_, 0);
  ___vms->mem.minor_young_words_since_major_ = 0;
  gc_compact_all_mature_hint_tables_vmstate (___vms);
  free_deferred_old_msections_vmstate (___vms);
}


/*
 * Post-resize preparation for Tier 1 Flat-Copy:
 *   - Keeps mutators allocating directly in their copied young/dual-end section.
 *   - Arms wb_tier_silent_ = 1 (wb_fast_mask_ = 0) across all processors since
 *     nb_msections_mature_ == 0 && nb_msections_survivor_ == 0 && satb_active_ == 0.
 *   - Resets trailing unassigned sections to virgin-empty.
 */
___HIDDEN void gc_finalize_flat_copy_post_resize_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int np = ___vms->processor_count;
  int i;
  ___msection *tail;

  for (i = 0; i < np; i++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);
      ps->mem.words_prev_msections_ = 0;
      ps->mem.local_window_high_surv_ = 0;
      ps->mem.wb_tier_silent_ = 0;
      gc_reset_wb_caches (ps);
      ___WORD_STORE_RELAXED(&ps->mem.local_young_escaped_, 1);
      ps->mem.gc_local_eligible_ = 0;
      ps->mem.satb_seen_epoch_ = 0;
      ps->mem.young_weak_alloc_ = 0;
      ps->mem.wb_tier_silent_ = (ps->mem.satb_active_ == 0) ? 1 : 0;
      ___GC_SYNC_WB_FLAGS (ps);
      gc_wb_reset_sticky_cards (ps);
    }

  tail = (___vms->mem.alloc_msection_ != 0) ? ___vms->mem.alloc_msection_->next : 0;
  while (tail != 0)
    {
      gc_msection_reset_to_virgin_young (tail, 0);
      tail = tail->next;
    }
}



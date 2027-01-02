/*---------------------------------------------------------------------------*/

/*
 * Piggyback concurrent SATB Initial Mark, STW Remark -> NO-STW Concurrent
 * Sweep, or Synchronous Full Non-Moving Immix GC onto Minor GC end.
 */
___HIDDEN ___BOOL major_gc_prepare_piggyback_coord
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___WORD next_phase;
  if (!___vms->mem.gc_is_minor_)
    return 0;
  if (___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX)
    return 1;

  {
      ___WORD cur = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
      ___vms->mem.major_sync_immix_pending_ = 0;
      if (cur == ___GC_MAJOR_IDLE)
        {
          ___BOOL start_major = 0;
          if (___vms->mem.nb_msections_mature_ > 0 && ___vms->mem.the_msections_ != 0)
            {
              ___SIZE_TS young_alloc = ___vms->mem.minor_young_allocated_words_;
              if (young_alloc == 0)
                {
                  int young_secs = ___vms->mem.the_msections_->nb_sections
                    - ___vms->mem.nb_msections_mature_
                    - ___vms->mem.nb_msections_survivor_
                    - ___vms->mem.nb_msections_stacks_;
                  if (young_secs > 0)
                    young_alloc = ___CAST(___SIZE_TS, young_secs) * (___MSECTION_SIZE >> 1);
                }
              if (young_alloc > 0)
                ___WORD_STORE_RELEASE(
                  &___vms->mem.minor_young_words_since_major_,
                  ___WORD_LOAD_RELAXED(&___vms->mem.minor_young_words_since_major_) +
                  ___CAST(___WORD, young_alloc));
            }
          if (___vms->mem.major_trigger_mature_sections_ > 0 &&
              gc_immix_effective_mature_sections_vmstate (___vms) >=
                ___vms->mem.major_trigger_mature_sections_)
            {
              start_major = 1;
            }
          else if (___vms->mem.nb_msections_mature_ > 0 &&
                   ___vms->mem.occupied_words_mature_movable_ > 0)
            {
              ___BOOL has_wills = 0;
              ___UWORD wills_sig = 0;
              int wp;
              int wnp = ___vms->processor_count;
              for (wp = 0; wp < wnp; wp++)
                {
                  ___WORD *wh = ___UNTAG(___PSTATE_FROM_PROCESSOR_ID(wp, ___vms)->mem.nonexecutable_wills_);
                  if (wh != 0)
                    {
                      has_wills = 1;
                      wills_sig ^= ___CAST(___UWORD, wh) + (___CAST(___UWORD, wp + 1) * 0x9e3779b9u);
                    }
                }
              {
                int l2_secs = (___vms->mem.l2_sections_ > 0) ? ___vms->mem.l2_sections_ : 1;
                int eff_mat = gc_immix_effective_mature_sections_vmstate (___vms);
                ___BOOL has_still_pressure =
                  (gc_occupied_words_still_load (___vms) >= (___MSECTION_SIZE >> 1));
                ___BOOL has_mature_pacing =
                  gc_policy_has_mature_pacing_work (eff_mat,
                                                    ___vms->mem.occupied_words_mature_movable_,
                                                    gc_occupied_words_still_load (___vms),
                                                    l2_secs);
                ___BOOL has_pacing_work = has_wills || has_mature_pacing;
                if (has_wills && wills_sig != ___vms->mem.major_wills_last_sig_)
                  {
                    ___vms->mem.major_wills_last_sig_ = wills_sig;
                    ___vms->mem.major_wills_idle_streak_ = 0;
                  }
                if (has_pacing_work)
                  {
                    ___SIZE_TS total_mature_words =
                      ___vms->mem.occupied_words_mature_movable_ +
                      gc_occupied_words_still_load (___vms);
                    unsigned int idle_backoff = gc_policy_effective_major_backoff
                      (___vms->mem.occupied_words_mature_movable_,
                       gc_occupied_words_still_load (___vms),
                       ___vms->mem.major_confirmed_live_words_,
                       ___vms->mem.major_confirmed_still_words_,
                       ___vms->mem.major_idle_backoff_,
                       has_wills);
                    ___SIZE_TS pacing_thresh = (total_mature_words << 2) << idle_backoff;
                    ___SIZE_TS min_pacing =
                      has_still_pressure
                      ? (gc_policy_major_min_pacing_words (l2_secs, 1) << idle_backoff)
                      : (has_wills && !has_mature_pacing)
                        ? (gc_policy_major_min_pacing_words (l2_secs, 1) << ___vms->mem.major_wills_idle_streak_)
                        : (gc_policy_major_min_pacing_words (l2_secs, 0) << idle_backoff);
                    if (pacing_thresh < min_pacing)
                      pacing_thresh = min_pacing;
                    if (___CAST(___SIZE_TS, ___WORD_LOAD_RELAXED(&___vms->mem.minor_young_words_since_major_))
                        >= pacing_thresh)
                      {
                        start_major = 1;
                        if (has_wills && !has_mature_pacing &&
                            ___vms->mem.major_wills_idle_streak_ < 6)
                          ___vms->mem.major_wills_idle_streak_++;
                      }
                  }
                  if (!start_major &&
                      gc_policy_should_probe_post_spike_immix
                        (___vms->mem.nb_msections_mature_,
                         ___vms->mem.soft_cap_sections_,
                         l2_secs,
                         ___vms->mem.major_idle_backoff_,
                         ___vms->mem.quiet_minor_streak_))
                    {
                      start_major = 1;
                      ___vms->mem.quiet_minor_streak_ = 0u;
                      if (___vms->mem.low_water_streak_ < ___GC_HYSTERESIS_COOLDOWN_K - 1u)
                        ___vms->mem.low_water_streak_ = ___GC_HYSTERESIS_COOLDOWN_K - 1u;
                    }
              }
            }
          if (start_major && ___vms->mem.major_evac_pending_ != 0)
            start_major = 0;
          if (start_major)
            {
              /* Zero-waste single-core concurrency contract:
               * when processor_count <= 1 there is no sibling core to overlap
               * concurrent SATB marking with, so never arm satb_active_=1.
               * Small/moderate unbounded p1 heaps defer to single-pass FULL_COMPACT;
               * bounded heaps, tiny wills-paced heaps, and large dense mature graphs
               * (mperm / post-spike earley probe) run in-place FULL_IMMIX synchronously. */
              if (!gc_policy_allow_concurrent_satb (___vms->processor_count,
                                                    ___sync_active_mutator_count (___vms)) &&
                  !(___vms->processor_count > 1 &&
                    ___vms->mem.dirty_sec_scan_count_ == 0 &&
                    ___vms->mem.dirty_sec_scan_overflow_ == 0 &&
                    ___vms->mem.nb_msections_mature_ >=
                      gc_policy_satb_min_mature_sections (___vms->mem.l2_sections_)))
                {
                  /* Never return early on is_coord before the lockstep entry BARRIER:
                   * publish major_sync_immix_pending_ so all enlisted STW workers
                   * execute identical BARRIER()s in lockstep. */
                  {
                    int np = ___vms->processor_count;
                    int cap_sec = gc_policy_heap_cap_sections (
                      ___GSTATE->setup_params.max_heap,
                      gc_occupied_words_still_load (___vms));
                    int mat_s = ___vms->mem.nb_msections_mature_;
                    int total_s = (___vms->mem.the_msections_ != 0)
                                  ? ___vms->mem.the_msections_->nb_sections
                                  : mat_s;
                    int h_secs = 0;
                    int v_secs = 0;
                    ___BOOL full_dest = gc_policy_allow_full_span_mature (
                      ___GSTATE->setup_params.max_heap,
                      ___vms->mem.custom_msection_alloc_ != 0,
                      cap_sec,
                      np);
                    ___SIZE_TS half_cap = (___MSECTION_SIZE >> 1) - 64;
                    ___SIZE_TS full_cap = ___MSECTION_SIZE - 64;
                    ___SIZE_TS dest_cap = full_dest ? full_cap : half_cap;
                    ___SIZE_TS live_w =
                      ___vms->mem.occupied_words_mature_movable_ +
                      ___vms->mem.occupied_words_survivor_;
                    ___SIZE_TS req_w =
                      live_w + (live_w >> 3) +
                      ___CAST(___SIZE_TS, np) * dest_cap;
                    if (___GSTATE->setup_params.max_heap > 0 &&
                        ___vms->mem.the_msections_ != 0)
                      {
                        ___msection *qs;
                        for (qs = ___vms->mem.the_msections_->head; qs != 0; qs = qs->next)
                          if (qs->gc_full_span == 0)
                            {
                              if (qs->gc_gen == 0 && (___GC_SEC_FLAGS_LOAD(qs) & ___GC_SEC_VIRGIN_EMPTY) != 0)
                                v_secs++;
                              else
                                h_secs++;
                            }
                      }
                    ___BOOL can_defer_fc = gc_policy_bounded_full_compact_safe (
                      ___GSTATE->setup_params.max_heap,
                      ___vms->mem.custom_msection_alloc_ != 0,
                      cap_sec,
                      total_s,
                      h_secs,
                      v_secs,
                      full_dest,
                      half_cap,
                      full_cap,
                      req_w,
                      np);
                    if (!can_defer_fc ||
                        mat_s <= gc_policy_satb_min_mature_sections (___vms->mem.l2_sections_) ||
                        gc_policy_should_prefer_inplace_immix_major
                          (mat_s,
                           ___vms->mem.occupied_words_mature_movable_,
                           dest_cap,
                           ___vms->mem.soft_cap_sections_,
                           ___vms->mem.l2_sections_,
                           0))
                      ___vms->mem.major_sync_immix_pending_ = 1;
                    else
                      ___vms->mem.major_deferred_compact_pending_ = 1;
                  }
                }
              else
                {
                  major_initial_mark_begin (___vms);
                }
            }
        }
      else if (cur == ___GC_MAJOR_IM_SYNC1 || cur == ___GC_MAJOR_IM_SYNC2)
        {
          /* An STW Minor GC landed mid-handshake: converge all processors into
           * satb_active_=1 and finish root seeding directly in STW. */
          int np = ___vms->processor_count;
          int p;
          for (p = 0; p < np; p++)
            {
              ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
              ps->mem.satb_active_ = 1;
              ___GC_SYNC_WB_FLAGS (ps);
              ps->mem.major_hs_need_regs_ = 0;
            }
          ___WORD_STORE_RELEASE(&___vms->mem.major_hs_lock_, 0);
          ___WORD_STORE_RELEASE(&___vms->mem.major_hs_rm1_ready_, 0);
        }
      else if (cur == ___GC_MAJOR_RM_SYNC1)
        {
          int trig = ___vms->mem.major_trigger_mature_sections_;
          int margin = (trig >> 2) > 8 ? (trig >> 2) : 8;
          ___BOOL overdue =
            (trig > 0 && ___vms->mem.nb_msections_mature_ >= trig + margin);
          if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_hs_rm1_ready_) != 0 || overdue)
            {
              ___WORD_STORE_RELEASE(&___vms->mem.major_hs_lock_, 0);
              ___WORD_STORE_RELEASE(&___vms->mem.major_hs_rm1_ready_, 0);
              ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_REMARK);
            }
        }
      else if (cur == ___GC_MAJOR_RM_SYNC2)
        {
          int np = ___vms->processor_count;
          int p;
          for (p = 0; p < np; p++)
            {
              ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
              ps->mem.satb_active_ = 0;
              ___GC_CLEAR_WB_HOT_CARDS (ps);
              ___GC_SYNC_WB_FLAGS (ps);
              ps->mem.satb_seen_epoch_ = 0;
              ___WORD_STORE_RELEASE(&ps->mem.snap_still_head_, 0);
              ps->mem.major_hs_need_regs_ = 0;
            }
          ___WORD_STORE_RELEASE(&___vms->mem.major_hs_lock_, 0);
          ___WORD_STORE_RELEASE(&___vms->mem.major_hs_rm1_ready_, 0);
        }
      else if (cur == ___GC_MAJOR_CONCURRENT_MARK)
        {
          ___BOOL stack_empty =
            (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) == 0);
          int trig = ___vms->mem.major_trigger_mature_sections_;
          int margin = (trig >> 2) > 8 ? (trig >> 2) : 8;
          ___BOOL overdue =
            (trig > 0 && ___vms->mem.nb_msections_mature_ >= trig + margin);
          if (stack_empty || overdue)
            ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_REMARK);
        }
      else if (cur == ___GC_MAJOR_CONCURRENT_SWEEP)
        {
          ___BOOL sweep_done = major_sweep_is_complete (___vms);
          int trig = ___vms->mem.major_trigger_mature_sections_;
          int margin = (trig >> 2) > 8 ? (trig >> 2) : 8;
          ___BOOL overdue =
            (trig > 0 && ___vms->mem.nb_msections_mature_ >= trig + margin);
          if (sweep_done || overdue)
            ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_SWEEP_FINALIZE);
        }
    }

  if (___vms->mem.major_sync_immix_pending_ != 0)
    return 1;
  next_phase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
  if (next_phase == ___GC_MAJOR_INITIAL_MARK ||
      next_phase == ___GC_MAJOR_IM_SYNC1 ||
      next_phase == ___GC_MAJOR_IM_SYNC2 ||
      next_phase == ___GC_MAJOR_RM_SYNC2 ||
      next_phase == ___GC_MAJOR_REMARK ||
      next_phase == ___GC_MAJOR_SWEEP_FINALIZE)
    return 1;
  if (next_phase == ___GC_MAJOR_CONCURRENT_MARK &&
      ___WORD_LOAD_ACQUIRE(&___vms->mem.major_hs_saw_prev_young_) != 0)
    return 1;
  return 0;
}


___HIDDEN void major_gc_piggyback_at_minor_end
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int is_coord = (___PROCESSOR_ID(___ps, ___vms) == ___sync_coordinator_id(___vms));
  ___WORD phase;

  if (___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX)
    {
      major_sync_full_immix_collect (___PSPNC);
      return;
    }

  if (___vms->mem.major_sync_immix_pending_ != 0)
    {
      major_sync_full_immix_collect (___PSPNC);
      BARRIER();
      if (is_coord)
        ___vms->mem.major_sync_immix_pending_ = 0;
      return;
    }

  phase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);

  if (phase == ___GC_MAJOR_INITIAL_MARK)
    {
      major_initial_mark_clear_parallel (___PSPNC);
      BARRIER();

      major_initial_mark_seed_static_dirty_parallel (___PSPNC);
      major_scan_survivor_sections_parallel (___PSPNC);
      BARRIER();

      if (is_coord)
        ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_,
                              ___GC_MAJOR_CONCURRENT_MARK);
      BARRIER();
    }
  else if (phase == ___GC_MAJOR_IM_SYNC1 || phase == ___GC_MAJOR_IM_SYNC2)
    {
      /* Bitmaps and Dual Bloom pre-filters were initialized in IM_SYNC1; finish
       * parallel still Bloom publication if interrupted before IM_SYNC2, then
       * idempotently finish refcnt-still, root, and survivor seeding. */
      if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_still_bloom_ready_) == 0)
        {
          major_im_publish_still_bloom_parallel (___PSPNC);
          BARRIER();
          if (is_coord)
            major_im_finalize_still_bloom_coord (___vms);
          BARRIER();
        }
      major_seed_refcnt_stills_parallel (___PSPNC);
      major_initial_mark_seed_static_dirty_parallel (___PSPNC);
      major_scan_survivor_sections_parallel (___PSPNC);
      BARRIER();

      if (is_coord)
        ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_,
                              ___GC_MAJOR_CONCURRENT_MARK);
      BARRIER();
    }
  else if (phase == ___GC_MAJOR_RM_SYNC2)
    {
      ___BOOL off_stw_sweep = 0;
      if (is_coord)
        {
          if (major_concurrent_sweep_prepare_coord (___vms, 1) &&
              (___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_) > 0 ||
               ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_still_limit_) > 0))
            ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_,
                                  ___GC_MAJOR_CONCURRENT_SWEEP);
        }
      BARRIER();

      off_stw_sweep =
        (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_SWEEP);

      if (!off_stw_sweep)
        {
          major_remark_phase_c_parallel (___PSPNC);
          BARRIER();

          if (is_coord)
            major_remark_phase_d_coord (___vms);
          BARRIER();
        }
    }
  else if (phase == ___GC_MAJOR_CONCURRENT_MARK)
    {
      /* Catch-up seed: if IM_SYNC2 skipped overflow young sections (prev_young),
       * this Minor GC just promoted their live survivors into post-snapshot mature
       * sections/survivors. Seed those small post-snapshot sections now in STW
       * (in O(post_snapshot) via post_snap_sec_hints_[] when non-overflowed) so
       * CONCURRENT_MARK traces their entire mature subgraph off-STW. */
      if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_hs_saw_prev_young_) != 0)
        {
          int id = ___PROCESSOR_ID(___ps, ___vms);
          int active_n = ___sync_active_count(___vms);
          int active_rank = ___sync_active_rank(___vms, id);
          ___WORD ps_cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.post_snap_sec_hint_count_);
          ___BOOL use_ps_hints =
            (___WORD_LOAD_ACQUIRE(&___vms->mem.post_snap_sec_hint_overflow_) == 0 &&
             ps_cnt <= ___GC_POST_SNAP_HINT_CAP);

          if (___vms->mem.the_msections_ != 0 && active_n > 0 && active_rank >= 0)
            {
              if (use_ps_hints)
                {
                  ___WORD k;
                  for (k = 0; k < ps_cnt; k++)
                    {
                      ___msection *sec = ___vms->mem.post_snap_sec_hints_[k];
                      if ((k % active_n) != active_rank)
                        continue;
                      if (sec == 0 || sec->gc_gen != 1 ||
                          sec->major_mark_epoch == ___vms->mem.major_epoch_)
                        continue;
                      {
                        ___WORD *p = sec->base + sec->active_offset;
                        ___WORD *end = p + sec->mature_words;
                        while (p < end)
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
                              major_scan_obj (___vms, ___ps,
                                              ___TAG(p + 1 - ___REFERENCE_TO_BODY, ___tSUBTYPED),
                                              0);
                            p += 1 + words;
                          }
                      }
                    }
                }
              else
                {
                  int mature_n = ___vms->mem.nb_msections_mature_;
                  ___msection *sec = ___vms->mem.the_msections_->head;
                  int sec_idx;
                  for (sec_idx = 0; sec_idx < mature_n && sec != 0; sec_idx++, sec = sec->next)
                    {
                      if ((sec_idx % active_n) != active_rank)
                        continue;
                      if (sec->major_mark_epoch == ___vms->mem.major_epoch_)
                        continue;
                      {
                        ___WORD *p = sec->base + sec->active_offset;
                        ___WORD *end = p + sec->mature_words;
                        while (p < end)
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
                              major_scan_obj (___vms, ___ps,
                                              ___TAG(p + 1 - ___REFERENCE_TO_BODY, ___tSUBTYPED),
                                              0);
                            p += 1 + words;
                          }
                      }
                    }
                }
            }
          major_scan_survivor_sections_parallel (___PSPNC);
          major_flush_local_mark_buf (___ps);
          BARRIER();
          if (is_coord)
            ___WORD_STORE_RELEASE(&___vms->mem.major_hs_saw_prev_young_, 0);
          BARRIER();
        }
    }
  else if (phase == ___GC_MAJOR_REMARK)
    {
      int trig = ___vms->mem.major_trigger_mature_sections_;
      int margin = (trig >> 2) > 8 ? (trig >> 2) : 8;
      ___BOOL hard_overdue =
        (trig > 0 &&
         ((___GSTATE->setup_params.max_heap > 0 &&
           ___vms->mem.nb_msections_mature_ >= trig + margin) ||
          ___vms->mem.nb_msections_mature_ >= (trig << 1)));
      unsigned int max_bounces = (___GSTATE->setup_params.max_heap > 0) ? 2u : 4u;
      unsigned int drain_budget =
        (___vms->processor_count <= 1 || hard_overdue ||
         ___vms->mem.major_remark_bounces_ >= max_bounces)
        ? 0u
        : 1024u;

      major_remark_phase_a_parallel (___PSP drain_budget);
      BARRIER();

      /* Single-owner coordinator decision before BARRIER(): prevents non-coord
       * cores from reading major_mark_quiescence_ concurrently with Phase B will
       * shading and diverging on the post-Remark BARRIER() count. */
      if (is_coord)
        {
          if (drain_budget > 0u &&
              ___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) > 0)
            {
              /* Bounded-budget Remark bounce: keep satb_active_=1 armed and leave
               * weak tables / wills untouched; resume CONCURRENT_MARK off-STW. */
              ___vms->mem.major_remark_bounces_++;
              ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_,
                                    ___GC_MAJOR_CONCURRENT_MARK);
            }
          else
            {
              major_remark_phase_b_coord (___PSPNC);
              if (major_concurrent_sweep_prepare_coord (___vms, 0) &&
                  ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_) > 0)
                ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_,
                                      ___GC_MAJOR_CONCURRENT_SWEEP);
            }
        }
      BARRIER();

      {
        ___WORD post_phase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
        if (post_phase == ___GC_MAJOR_CONCURRENT_MARK)
          {
            /* Bounced back to off-STW CONCURRENT_MARK: all cores exit in lockstep. */
          }
        else if (post_phase == ___GC_MAJOR_CONCURRENT_SWEEP)
          {
            /* Parallel weak clear + still sweep strictly before NO-STW CONCURRENT_SWEEP! */
            major_remark_clear_weak_parallel (___PSPNC);
            BARRIER();
            major_remark_sweep_stills_parallel (___PSPNC);
            BARRIER();
          }
        else
          {
            /* Zero snapshotted sections or OOM fallback: finish inline cleanly. */
            major_remark_clear_weak_parallel (___PSPNC);
            BARRIER();
            major_remark_phase_c_parallel (___PSPNC);
            BARRIER();

            if (is_coord)
              major_remark_phase_d_coord (___vms);
            BARRIER();
          }
      }
    }
  else if (phase == ___GC_MAJOR_SWEEP_FINALIZE)
    {
      /* Lockstep unconditional BARRIER sequence across active processors: finish
       * any straggling unswept sections and queued concurrent still lists in
       * parallel (strictly once via major_sweep_still_cursor_), then Phase D. */
      ___WORD total_work =
        ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_) +
        ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_still_limit_);
      if (total_work > 0)
        major_sweep_step (___ps, ___CAST(int, total_work));
      BARRIER();

      if (is_coord)
        major_remark_phase_d_coord (___vms);
      BARRIER();
    }
}

/*---------------------------------------------------------------------------*/

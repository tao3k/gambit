/*---------------------------------------------------------------------------*/
/* Generational Minor vs Full GC selection (`gc_admit_full_*` live in
 * `generational-minor-order.inc`), section setup/sealing, and O(dirty) scan. */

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

  ___vms->mem.minor_pre_mature_words_ = ___vms->mem.occupied_words_mature_movable_;
  ___vms->mem.minor_surv_enabled_ = 0;
  ___vms->mem.pre_gc_nb_sections_ =
    (___vms->mem.the_msections_ != 0) ? ___vms->mem.the_msections_->nb_sections : 0;

  if (___vms->mem.custom_msection_alloc_ != 0 ||
      ___vms->mem.the_msections_ == 0)
    return ___GC_MODE_FULL;

  total_sec = ___vms->mem.the_msections_->nb_sections;
  mature_sec = ___vms->mem.nb_msections_mature_;
  young_sec = total_sec - mature_sec - ___vms->mem.nb_msections_survivor_;

  int cap_sec = gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                             gc_occupied_words_still_load (___vms));
  ___BOOL full_dest = gc_policy_allow_full_span_mature (
    ___GSTATE->setup_params.max_heap,
    ___vms->mem.custom_msection_alloc_ != 0,
    cap_sec,
    np);
  ___SIZE_TS half_cap = (___MSECTION_SIZE >> 1) - 64;
  ___SIZE_TS full_cap = ___MSECTION_SIZE - 64;
  ___SIZE_TS dest_cap = full_dest ? full_cap : half_cap;
  int half_secs = 0;
  int virgin_secs = 0;
  ___BOOL bounded_fc_safe = 1;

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

  if (___GSTATE->setup_params.max_heap > 0)
    {
      ___msection *qs;
      ___SIZE_TS all_live_w =
        ___vms->mem.occupied_words_mature_movable_ +
        ___vms->mem.occupied_words_survivor_ +
        total_young_words;
      ___SIZE_TS required_w =
        all_live_w + (all_live_w >> 3) + ___CAST(___SIZE_TS, 16 * np) +
        ___CAST(___SIZE_TS, np) * dest_cap;
      for (qs = ___vms->mem.the_msections_->head; qs != 0; qs = qs->next)
        {
          if (qs->gc_full_span == 0)
            {
              if (qs->gc_gen == 0 && (___GC_SEC_FLAGS_LOAD(qs) & ___GC_SEC_VIRGIN_EMPTY) != 0)
                virgin_secs++;
              else
                half_secs++;
            }
        }
      bounded_fc_safe = gc_policy_bounded_full_compact_safe (
        ___GSTATE->setup_params.max_heap,
        ___vms->mem.custom_msection_alloc_ != 0,
        cap_sec,
        total_sec,
        half_secs,
        virgin_secs,
        full_dest,
        half_cap,
        full_cap,
        required_w,
        np);
    }

  if (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY && np > 1)
    {
      /* Multi-core VM resize (1 -> P > 1): switch immediately to Tier 2 so
       * Zero-STW Core-Private Local Nursery GC and write-barrier escape tracking stay active. */
      ___vms->mem.gc_tier_ = ___GC_TIER_GEN_CONCURRENT;
    }

  if (___vms->mem.gc_tier_ == ___GC_TIER_FLAT_COPY)
    {
      if (___GSTATE->setup_params.max_heap == 0 &&
          ___vms->mem.custom_msection_alloc_ == 0)
        {
          ___BOOL all_fit = 1;
          int need_clean;
          int clean_secs = 0;
          ___msection *cs;
          for (p = 0; p < np; p++)
            {
              if (!gc_tier1_stack_fits_shared (___PSTATE_FROM_PROCESSOR_ID(p, ___vms)))
                {
                  all_fit = 0;
                  break;
                }
            }
          need_clean = (np == 1 && all_fit) ? np : (2 * np);
          for (cs = ___vms->mem.the_msections_->head; cs != 0; cs = cs->next)
            {
              if (cs->gc_full_span == 0)
                clean_secs++;
            }
          if (clean_secs < need_clean)
            {
              int needed_total = total_sec + (need_clean - clean_secs);
              adjust_msections (___vms, &___vms->mem.the_msections_, needed_total);
              gc_refresh_young_head (___vms);
              gc_radix_rebuild (___vms);
            }
        }
      return ___GC_MODE_FULL;
    }

  if (mature_sec == 0 && ___vms->mem.nb_msections_survivor_ == 0)
    {
      /* Even on initial Tier 2 GC #1, ensure at least 2*np clean sections under
       * unbounded heaps so setup_stack_heap_vmstate never shares stack & heap. */
      if (___GSTATE->setup_params.max_heap == 0 && total_sec < 2 * np)
        {
          adjust_msections (___vms, &___vms->mem.the_msections_, 2 * np);
          gc_refresh_young_head (___vms);
          gc_radix_rebuild (___vms);
        }
      return ___GC_MODE_FULL;
    }

  {
    int used_full_eden = 0;
    int virgin_secs = young_sec;
    {
      ___msection *old_alloc = ___vms->mem.alloc_msection_;
      if (old_alloc != 0 && old_alloc->gc_gen == 0)
        {
          ___msection *ys = ___vms->mem.young_head_;
          int used_young = 0;
          while (ys != 0)
            {
              used_young++;
              if (ys->gc_full_span != 0)
                used_full_eden++;
              if (ys == old_alloc)
                break;
              ys = ys->next;
            }
          virgin_secs = (young_sec > used_young) ? (young_sec - used_young) : 0;
        }
    }

  {
    ___BOOL still_needs_full = 0;
    if (requested_words_still > 0)
      {
        ___SIZE_TS mat_still_w = 0;
        for (p = 0; p < np; p++)
          mat_still_w += __atomic_load_n(
            &___PSTATE_FROM_PROCESSOR_ID(p, ___vms)->mem.words_mature_still_objs_,
            __ATOMIC_RELAXED);
        if (mat_still_w >= (___MSECTION_SIZE >> 2) &&
            (___vms->mem.major_idle_backoff_ == 0u ||
             mat_still_w > ___vms->mem.major_confirmed_still_words_ +
                           (___vms->mem.major_confirmed_still_words_ >> 2)))
          still_needs_full = 1;
        else if (___GSTATE->setup_params.max_heap > 0)
          {
            int still_cap_sec = gc_policy_heap_cap_sections (
              ___GSTATE->setup_params.max_heap,
              gc_occupied_words_still_load (___vms) + requested_words_still);
            int min_still_young =
              (np << 1) + compute_nb_msections_needed (___vms->mem.normal_overflow_reserve_);
            if (mature_sec + ___vms->mem.nb_msections_survivor_ + min_still_young > still_cap_sec)
              still_needs_full = 1;
          }
      }
    if (force_contract || still_needs_full || ___vms->mem.target_processor_count_ != np)
      {
        if (!still_needs_full &&
            requested_words_still == 0 &&
            ___vms->mem.target_processor_count_ == np &&
            gc_policy_should_use_full_compact (___sync_active_mutator_count (___vms),
                                               mature_sec,
                                               ___vms->mem.nb_msections_survivor_,
                                               ___vms->mem.major_trigger_mature_sections_,
                                               0,
                                               ___vms->mem.high_survival_streak_,
                                               bounded_fc_safe,
                                               ___vms->mem.custom_msection_alloc_ != 0,
                                               force_contract,
                                               0))
          return gc_admit_full_compact (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
        return gc_admit_full_immix (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
      }
  }

  /* Under max_heap, proactively reclaim only when mature+survivor sections crowd the cap. */
  {
    int active_p = ___sync_active_mutator_count (___vms);
    int eff_young_p = (active_p > 0 && active_p < np) ? active_p : np;
    int min_post_minor_young =
      np + eff_young_p + compute_nb_msections_needed (___vms->mem.normal_overflow_reserve_);
    int eff_mat_bounded = gc_immix_effective_mature_sections_vmstate (___vms);
    if (___GSTATE->setup_params.max_heap > 0 &&
        (cap_sec <= min_post_minor_young ||
         (mature_sec + ___vms->mem.nb_msections_survivor_ + min_post_minor_young > cap_sec &&
          ___vms->mem.major_evac_pending_ == 0 &&
          gc_immix_available_hole_words_vmstate (___vms) < ___MSECTION_SIZE) ||
         (___vms->mem.major_evac_pending_ == 0 &&
          ___WORD_LOAD_RELAXED(&___vms->mem.minor_young_words_since_major_) >= ___CAST(___WORD, ___MSECTION_SIZE) &&
          compute_nb_msections_needed (___vms->mem.occupied_words_mature_movable_ +
                                       ___vms->mem.occupied_words_survivor_) * 2 >= (cap_sec - np) &&
          ___vms->mem.major_trigger_mature_sections_ > 0 &&
          eff_mat_bounded >= ___vms->mem.major_trigger_mature_sections_)))
      {
        if (bounded_fc_safe && active_p <= 1)
          return gc_admit_full_compact (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
        return gc_admit_full_immix (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
      }
  }

  /* Word-budgeted incremental evacuation scaled by per-core L2 capacity. */
  {
    int l2_secs = (___vms->mem.l2_sections_ > 0) ? ___vms->mem.l2_sections_ : 1;
    int satb_floor = gc_policy_satb_min_mature_sections (l2_secs);
    int evac_limit = ___GC_MAX_EVAC_SECS_PER_MINOR;
    int evac_normal_secs = (l2_secs > 1) ? (l2_secs >> 1) : 1;
    ___BOOL severe_sparse =
      (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IDLE &&
       gc_policy_severe_sparse_mature (mature_sec,
                                       ___vms->mem.occupied_words_mature_movable_,
                                       l2_secs,
                                       np));
    ___SIZE_TS evac_word_budget =
      severe_sparse
      ? (___CAST(___SIZE_TS, l2_secs) * ___MSECTION_SIZE)
      : (___CAST(___SIZE_TS, evac_normal_secs) * ___MSECTION_SIZE);
    if (___vms->mem.gc_pause_budget_us_ > 0 &&
        ___vms->mem.gc_copy_rate_wpus_ewma_ > 0)
      {
        ___SIZE_TS sla_max_copy = gc_policy_pause_sla_max_copy_words
          (___vms->mem.gc_pause_budget_us_,
           ___vms->mem.gc_root_overhead_us_ewma_,
           ___vms->mem.gc_copy_rate_wpus_ewma_);
        if (sla_max_copy < ___MSECTION_SIZE)
          sla_max_copy = ___MSECTION_SIZE;
        if (evac_word_budget > sla_max_copy)
          evac_word_budget = sla_max_copy;
      }
    if (severe_sparse)
      {
        evac_limit = mature_sec;
      }
    else if (mature_sec > (satb_floor << 2))
      {
        int scaled = mature_sec >> 3;
        int max_evac = satb_floor << 1;
        if (scaled > evac_limit)
          evac_limit = scaled;
        if (evac_limit > max_evac)
          evac_limit = max_evac;
      }

    ___SIZE_TS total_queued_reclaim = 0;
    int total_cand_count = 0;
    ___BOOL batch_full = 0;

    ___vms->mem.evac_active_count_ = 0;
    ___vms->mem.evac_active_overflow_ = 0;
    ___vms->mem.evac_use_inbound_remset_ = 0;

    if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IDLE &&
        (___vms->mem.major_evac_pending_ != 0 || severe_sparse))
      {
        /* Zero-read-barrier two-cycle EVAC_TRACKED fast path: when a tracked
         * sparse cohort completed Mark+Sweep with non-overflowed inbound and
         * dirty hint sets, evacuate ONLY that cohort in O(Inbound(E) + D) STW. */
        ___BOOL use_tracked_remset =
          ((!severe_sparse || ___GSTATE->setup_params.max_heap == 0) &&
           ___vms->mem.custom_msection_alloc_ == 0 &&
           ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.evac_tracked_state_) == 2 &&
           ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_inbound_overflow_) == 0 &&
           ___WORD_LOAD_ACQUIRE(&___vms->mem.dirty_sec_hint_overflow_) == 0 &&
           ___WORD_LOAD_ACQUIRE(&___vms->mem.dirty_sec_hint_count_) <= ___vms->mem.dirty_sec_hint_cap_ &&
           ___vms->mem.evac_tracked_count_ > 0);
        ___BOOL use_evac_hints =
          (!use_tracked_remset &&
           !severe_sparse &&
           ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_cand_hint_overflow_) == 0);
        ___WORD hint_cnt = use_evac_hints
          ? ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_cand_hint_count_)
          : 0;
        if (hint_cnt > ___GC_EVAC_CAND_HINT_CAP)
          use_evac_hints = 0;

        if (use_tracked_remset)
          {
            int tk;
            for (tk = 0; tk < ___vms->mem.evac_tracked_count_; tk++)
              {
                ___msection *s = ___vms->mem.evac_tracked_secs_[tk];
                if (s != 0 && s->gc_gen == 1 && ___U8_LOAD_ACQUIRE(&s->gc_role) == 2 &&
                    ___U8_LOAD_ACQUIRE(&s->evac_tracked) != 0)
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
                            ___vms->mem.evac_active_batch_[evac_count] = s;
                            evac_count++;
                            evac_words += w;
                            if (evac_count >= evac_limit)
                              batch_full = 1;
                          }
                      }
                  }
              }
            if (evac_count > 0)
              ___vms->mem.evac_use_inbound_remset_ = 1;
          }
        else
          {
            gc_immix_select_evac_batch_by_yield (
              ___vms,
              mature_sec,
              severe_sparse,
              use_evac_hints,
              hint_cnt,
              evac_limit,
              evac_word_budget,
              &evac_count,
              &total_cand_count,
              &evac_words,
              &total_queued_reclaim);
          }
      }

    /* Defer MINOR_EVAC while abundant clean Immix holes remain open under max_heap. */
    if (evac_count > 0 && !severe_sparse &&
        ___GSTATE->setup_params.max_heap > 0 &&
        gc_immix_available_hole_words_vmstate (___vms) >=
          (___CAST(___SIZE_TS, np) * ___MSECTION_SIZE))
      {
        evac_count = 0;
        evac_words = 0;
      }

    /* Amortize the O(L) mature pointer-fixup scan required by fallback MINOR_EVAC;
     * when evac_use_inbound_remset_ is active, STW fixup is already O(Inbound(E)+D). */
    if (evac_count > 0 && !severe_sparse &&
        ___vms->mem.evac_use_inbound_remset_ == 0 &&
        ___GSTATE->setup_params.max_heap == 0)
      {
        ___SIZE_TS min_reclaim = ___vms->mem.occupied_words_mature_movable_ >> 3;
        ___SIZE_TS max_min_reclaim =
          ___CAST(___SIZE_TS, satb_floor << 2) * ___MSECTION_SIZE;
        if (min_reclaim > max_min_reclaim)
          min_reclaim = max_min_reclaim;
        if (total_queued_reclaim < min_reclaim)
          {
            evac_count = 0;
            evac_words = 0;
            ___vms->mem.major_evac_pending_ = 0;
          }
      }
    if ((evac_count == 0 && total_cand_count == 0) ||
        (evac_count > 0 && evac_count >= total_cand_count))
      ___vms->mem.major_evac_pending_ = 0;

    /* Single-active crossover trigger or multi-active 2x mature backstop. */
    {
      int active_muts = ___sync_active_mutator_count (___vms);
      int eff_mature_sec = gc_immix_effective_mature_sections_vmstate (___vms);
      ___SIZE_TS pred_eden_surv_w =
        (total_young_words >> 8) * ___CAST(___SIZE_TS, ___vms->mem.minor_surv_rate_ema_);
      int pred_eden_surv_secs =
        ___CAST(int, pred_eden_surv_w / (___MSECTION_SIZE - 64));
      int predicted_post_minor =
        eff_mature_sec + ___vms->mem.nb_msections_survivor_ + pred_eden_surv_secs;
      ___BOOL mature_backstop =
        (evac_count == 0 &&
         ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_CONCURRENT_SWEEP &&
         ___vms->mem.major_trigger_mature_sections_ > 0 &&
         eff_mature_sec >= ___vms->mem.major_trigger_mature_sections_ * 2);
      ___BOOL allow_sla_compact = 1;
      if (___vms->mem.gc_pause_budget_us_ > 0 &&
          ___vms->mem.gc_copy_rate_wpus_ewma_ > 0)
        {
          ___SIZE_TS sla_max_copy = gc_policy_pause_sla_max_copy_words
            (___vms->mem.gc_pause_budget_us_,
             ___vms->mem.gc_root_overhead_us_ewma_,
             ___vms->mem.gc_copy_rate_wpus_ewma_);
          allow_sla_compact = gc_policy_pause_sla_allow_full_compact
            (___vms->mem.gc_pause_budget_us_,
             ___vms->mem.occupied_words_mature_movable_,
             sla_max_copy);
        }
      int up_immix_floor = gc_policy_satb_min_mature_sections (___vms->mem.l2_sections_) << 2;
      if (___vms->mem.soft_cap_sections_ > up_immix_floor)
        up_immix_floor = ___vms->mem.soft_cap_sections_;
      ___BOOL prefer_inplace_immix =
        (___vms->processor_count > 1 ||
         ___vms->mem.gc_pause_budget_us_ > 0 ||
         (___vms->mem.high_survival_streak_ == 0u && mature_sec >= up_immix_floor)) &&
        gc_policy_should_prefer_inplace_immix_major
          (mature_sec,
           ___vms->mem.occupied_words_mature_movable_,
           dest_cap,
           ___vms->mem.soft_cap_sections_,
           ___vms->mem.l2_sections_,
           0);
      if (evac_count == 0 &&
          allow_sla_compact &&
          ___vms->mem.major_deferred_compact_pending_ != 0 &&
          bounded_fc_safe &&
          ___vms->mem.custom_msection_alloc_ == 0)
        {
          if (prefer_inplace_immix)
            {
              ___vms->mem.major_deferred_compact_pending_ = 0;
              return gc_admit_full_immix (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
            }
          return gc_admit_full_compact (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
        }
      if (evac_count == 0 &&
          allow_sla_compact &&
          gc_policy_should_use_full_compact (active_muts,
                                             eff_mature_sec,
                                             ___vms->mem.nb_msections_survivor_,
                                             ___vms->mem.major_trigger_mature_sections_,
                                             predicted_post_minor,
                                             ___vms->mem.high_survival_streak_,
                                             bounded_fc_safe,
                                             ___vms->mem.custom_msection_alloc_ != 0,
                                             0,
                                             mature_backstop))
        {
          if (prefer_inplace_immix)
            return gc_admit_full_immix (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
          return gc_admit_full_compact (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
        }
      if (evac_count == 0 &&
          allow_sla_compact &&
          ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IDLE &&
          gc_policy_small_heap_nepotism_compact (
            mature_sec,
            ___vms->mem.occupied_words_mature_movable_,
            ___vms->mem.major_confirmed_live_words_,
            ___vms->mem.major_trigger_mature_sections_,
            ___vms->mem.high_survival_streak_,
            ___CAST(___SIZE_TS, ___WORD_LOAD_ACQUIRE(&___vms->mem.minor_young_words_since_major_)),
            bounded_fc_safe,
            ___vms->mem.custom_msection_alloc_ != 0))
        return gc_admit_full_compact (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
      if (mature_backstop)
        return gc_admit_full_immix (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
    }

    ___vms->mem.minor_young_allocated_words_ = total_young_words;
    ___vms->mem.minor_prev_surv_words_ = ___vms->mem.occupied_words_survivor_;

    {
      int active_p = ___sync_active_mutator_count (___vms);
      int promo_workers =
        (___GSTATE->setup_params.max_heap != 0 && active_p > 0 && active_p < np)
        ? active_p
        : np;
      int reserve_secs =
        compute_nb_msections_needed (___vms->mem.normal_overflow_reserve_);
      int bounded_avail_clean =
        (young_sec - used_full_eden) +
        ((___GSTATE->setup_params.max_heap > 0 && cap_sec > total_sec) ? (cap_sec - total_sec) : 0);
      ___BOOL bounded_surv_tight =
        (___GSTATE->setup_params.max_heap != 0 &&
         (mature_sec + ___vms->mem.nb_msections_survivor_ +
            np + promo_workers + reserve_secs) * 2 >= cap_sec);
      ___BOOL want_surv =
        !bounded_surv_tight &&
        gc_policy_allow_survivor_ring (mature_sec + ___vms->mem.nb_msections_survivor_,
                                       ___vms->mem.l2_sections_,
                                       ___vms->mem.surv_demand_active_ != 0,
                                       ___vms->mem.perm_build_streak_);
      unsigned char beltway_age =
        gc_policy_beltway_promote_age (want_surv,
                                       (evac_count > 0) ? ___GC_MODE_MINOR_EVAC : ___GC_MODE_MINOR);
      ___SIZE_TS surv_copy_words = 0;
      if (___vms->mem.nb_msections_survivor_ > 0 && ___vms->mem.survivor_head_ != 0)
        {
          ___msection *ss = ___vms->mem.survivor_head_;
          int srem = ___vms->mem.nb_msections_survivor_;
          while (srem > 0 && ss != 0)
            {
              if (ss->surv_age >= beltway_age || ss->surv_age == 0)
                surv_copy_words += ss->mature_words;
              ss = ss->next;
              srem--;
            }
        }
      {
        ___SIZE_TS raw_copy_words =
          total_young_words + surv_copy_words + evac_words;
        int raw_max_promo;
        raw_copy_words += (raw_copy_words >> 3) + ___CAST(___SIZE_TS, 16 * promo_workers);
        raw_max_promo =
          ___CAST(int, raw_copy_words / dest_cap) +
          (want_surv ? (2 * promo_workers + 2) : (promo_workers + 1));

        if (___GSTATE->setup_params.max_heap != 0 && want_surv &&
            bounded_avail_clean - np - reserve_secs < raw_max_promo)
          want_surv = 0;

        {
          ___SIZE_TS hole_credit =
            (!want_surv && evac_count == 0 &&
             (___GSTATE->setup_params.max_heap == 0 ||
              bounded_avail_clean >= (np + promo_workers + reserve_secs)))
            ? ((gc_immix_available_hole_words_vmstate (___vms) * 3) >> 2)
            : 0;
          ___SIZE_TS total_copy_words =
            total_young_words +
            (want_surv ? surv_copy_words : ___vms->mem.occupied_words_survivor_) +
            evac_words;
          ___SIZE_TS net_copy_words;
          total_copy_words += (total_copy_words >> 3) + ___CAST(___SIZE_TS, 16 * promo_workers);
          net_copy_words =
            (total_copy_words > hole_credit) ? (total_copy_words - hole_credit) : 0;
          max_promo_sections =
            ___CAST(int, net_copy_words / dest_cap) +
            (want_surv ? (2 * promo_workers + 2) : promo_workers);
        }
      }

      if (___GSTATE->setup_params.max_heap != 0 &&
          bounded_avail_clean - np < max_promo_sections)
        {
          if (bounded_fc_safe && active_p <= 1)
            return gc_admit_full_compact (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
          return gc_admit_full_immix (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
        }

      if (___vms->mem.custom_msection_alloc_ == 0)
        {
          /* Unified On-Demand To-Space for both unbounded and bounded Minor/Minor-Evac:
           * ensure initial stack + active promo/survivor destination slots upfront
           * (capped at `cap_sec` when bounded); additional promo sections splice on demand. */
          int min_clean = want_surv ? (np + 2 * promo_workers) : (np + promo_workers);
          if (young_sec - used_full_eden < min_clean)
            {
              int add_secs = min_clean - (young_sec - used_full_eden);
              int needed_total = total_sec + add_secs;
              if (___GSTATE->setup_params.max_heap > 0 && needed_total > cap_sec)
                return gc_admit_full_immix (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
              adjust_msections (___vms, &___vms->mem.the_msections_, needed_total);
              if (___vms->mem.the_msections_->nb_sections < needed_total)
                return gc_admit_full_immix (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
              gc_refresh_young_head (___vms);
              gc_radix_rebuild (___vms);
            }
        }
      else if (young_sec - used_full_eden - np < max_promo_sections ||
               (full_dest && virgin_secs < max_promo_sections))
        {
          return gc_admit_full_immix (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, bounded_fc_safe);
        }
      ___vms->mem.minor_surv_enabled_ = want_surv ? 1 : 0;
    }

    /* Commit active evacuation batch (gc_role 2/1 -> 5) in O(evac_count) when
     * captured in evac_active_batch_[], falling back to O(M) only on overflow. */
    if (evac_count > 0)
      {
        ___vms->mem.evac_active_count_ = evac_count;
        if (___vms->mem.evac_active_overflow_ == 0)
          {
            int ek;
            for (ek = 0; ek < evac_count; ek++)
              ___U8_STORE_RELEASE(&___vms->mem.evac_active_batch_[ek]->gc_role, 5);
          }
        else
          {
            ___msection *s = ___vms->mem.the_msections_->head;
            int rem = mature_sec;
            int activated = 0;
            while (rem > 0 && s != 0 && activated < evac_count)
              {
                ___BOOL cand = (___U8_LOAD_ACQUIRE(&s->gc_role) == 2) ||
                  (severe_sparse && ___U8_LOAD_ACQUIRE(&s->gc_role) == 1 &&
                   s->mature_words < (___MSECTION_SIZE >> 3));
                if (cand)
                  {
                    ___U8_STORE_RELEASE(&s->gc_role, 5);
                    activated++;
                  }
                s = s->next;
                rem--;
              }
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
  ___BOOL old_alloc_valid = (old_alloc != 0 && old_alloc->gc_gen == 0);
  ___BOOL past_old_alloc = 0;
  int np = ___vms->processor_count;
  int i;
  int quar_count = 0;

  /* Reset and build the 8192-bit (1 KiB) L1-resident Young/Survivor/YoungStill/Evac
   * Bloom filter for Minor, Full-Immix prefix, and Minor-Evac (skipping pinned
   * mature/perm/mature-still DRAM header loads). */
  ___vms->mem.minor_bloom_ready_ = 0;
  ___BOOL build_minor_bloom =
    ((___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR ||
      ___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX ||
      ___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR_EVAC) &&
     ___vms->mem.custom_msection_alloc_ == 0);
  if (build_minor_bloom)
    {
      ___gc_atomic_u64_zero_array (___vms->mem.minor_young_bloom_, ___GC_MINOR_BLOOM_WORDS);
      if (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR_EVAC)
        {
          if (___vms->mem.evac_active_overflow_ == 0)
            {
              int ek;
              for (ek = 0; ek < ___vms->mem.evac_active_count_; ek++)
                if (___vms->mem.evac_active_batch_[ek] != 0)
                  gc_minor_bloom_insert (___vms, ___CAST(___UWORD, ___vms->mem.evac_active_batch_[ek]));
            }
          else if (___vms->mem.the_msections_ != 0)
            {
              int rem = ___vms->mem.nb_msections_mature_;
              ___msection *es = ___vms->mem.the_msections_->head;
              while (rem > 0 && es != 0)
                {
                  if (___U8_LOAD_ACQUIRE(&es->gc_role) == 5)
                    gc_minor_bloom_insert (___vms, ___CAST(___UWORD, es));
                  es = es->next;
                  rem--;
                }
            }
        }
      {
        int ys_cnt = 0;
        for (i = 0; i < np; i++)
          {
            ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);
            ___WORD *ys = ___CAST(___WORD*, pps->mem.young_still_objs_);
            if (pps->mem.stack_msection_ != 0)
              gc_minor_bloom_insert (___vms, ___CAST(___UWORD, pps->mem.stack_msection_));
            if (pps->mem.heap_msection_ != 0)
              gc_minor_bloom_insert (___vms, ___CAST(___UWORD, pps->mem.heap_msection_));
            if (pps->mem.plab_msection_ != 0)
              gc_minor_bloom_insert (___vms, ___CAST(___UWORD, pps->mem.plab_msection_));
            {
              unsigned char ri;
              for (ri = 0; ri < pps->mem.plab_retired_count_; ri++)
                if (pps->mem.plab_retired_[ri] != 0)
                  gc_minor_bloom_insert (___vms, ___CAST(___UWORD, pps->mem.plab_retired_[ri]));
            }
            while (ys != 0)
              {
                if (++ys_cnt > 256)
                  {
                    build_minor_bloom = 0;
                    break;
                  }
                gc_minor_bloom_insert (___vms, ___CAST(___UWORD, &ys[___STILL_HEADER]));
                ys = ___CAST(___WORD*, ys[___STILL_LINK]);
              }
            if (!build_minor_bloom)
              break;
          }
      }
    }

  /* Partition existing Survivor band (gc_gen == 2) by Beltway FIFO age BEFORE
   * snapshotting dirty_sec_hints_[]:
   *   - surv_age >= promote_age: gc_role = 6 (oldest cohort -> from-space,
   *     promote live survivors to Mature, unlink dead in O(1)).
   *   - surv_age < promote_age:  gc_role = 7 (younger cohort -> stays in-place
   *     with zero re-copy; dirty cards scanned alongside Mature!). */
  ___vms->mem.minor_card_parity_ ^= 1u;
  ___vms->mem.minor_inplace_surv_words_ = 0;
  ___vms->mem.minor_prev_surv_words_ = 0;
  if (___vms->mem.nb_msections_survivor_ > 0 && ___vms->mem.survivor_head_ != 0)
    {
      unsigned char promote_age =
        gc_policy_beltway_promote_age (___vms->mem.minor_surv_enabled_ != 0,
                                       ___vms->mem.gc_is_minor_);
      int srem = ___vms->mem.nb_msections_survivor_;
      ___msection *ss = ___vms->mem.survivor_head_;
      ___SIZE_TS inplace_w = 0;
      ___SIZE_TS collect_w = 0;
      while (srem > 0 && ss != 0)
        {
          if (build_minor_bloom)
            gc_minor_bloom_insert (___vms, ___CAST(___UWORD, ss));
          if (ss->surv_age >= promote_age || ss->surv_age == 0)
            {
              ___U8_STORE_RELEASE(&ss->gc_role, 6);
              ss->minor_scan_dirty = 0;
              ___U8_STORE_RELAXED(&ss->card_bytes_clean, 0);
              ___gc_atomic_u64_store_release (&ss->card_dirty_chunks, 0);
              ss->minor_scan_chunks = 0;
              ___WORD_STORE_RELEASE(&ss->card_dirty_any, 0);
              collect_w += ss->mature_words;
            }
          else
            {
              ___U8_STORE_RELEASE(&ss->gc_role, 7);
              ss->surv_age++;
              inplace_w += ss->mature_words;
            }
          ss = ss->next;
          srem--;
        }
      ___vms->mem.minor_inplace_surv_words_ = inplace_w;
      ___vms->mem.minor_prev_surv_words_ = collect_w;
    }

  /* Snapshot pre-GC mature_words and card_dirty_any into immutable per-section
   * scan bounds BEFORE the setup BARRIER() and parallel mark/card-scan.
   * Includes both Mature (gc_gen == 1) and in-place Beltway Survivor sections
   * (gc_gen == 2 && gc_role == 7). */
  if (___vms->mem.the_msections_ != 0 &&
      (___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_survivor_) > 0)
    {
      ___BOOL is_evac = (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR_EVAC);
      ___BOOL is_tracked_evac =
        (is_evac && ___vms->mem.evac_use_inbound_remset_ != 0 &&
         ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_inbound_overflow_) == 0);
      ___BOOL use_hints =
        (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR ||
         ___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX ||
         is_tracked_evac) &&
        (___WORD_LOAD_ACQUIRE(&___vms->mem.dirty_sec_hint_overflow_) == 0);
      ___WORD raw_cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.dirty_sec_hint_count_);
      if (raw_cnt > ___vms->mem.dirty_sec_hint_cap_ ||
          ___vms->mem.dirty_sec_hints_ == 0 ||
          ___vms->mem.dirty_sec_scan_ == 0)
        use_hints = 0;
      if (is_evac && !use_hints)
        ___vms->mem.evac_use_inbound_remset_ = 0;

      ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_count_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_overflow_, 0);

      if (use_hints)
        {
          ___WORD k;
          ___WORD out_n = 0;
          for (k = 0; k < raw_cnt; k++)
            {
              s = ___CAST(___msection*,
                ___WORD_LOAD_ACQUIRE(
                  ___CAST(___VOLATILE ___WORD*, &___vms->mem.dirty_sec_hints_[k])));
              if (s != 0 &&
                  (s->gc_gen == 1 || (s->gc_gen == 2 && ___U8_LOAD_ACQUIRE(&s->gc_role) == 7)) &&
                  s->minor_scan_dirty == 0)
                {
                  s->minor_scan_words = s->mature_words;
                  s->minor_scan_dirty = 1;
                  s->minor_scan_chunks = ___gc_atomic_u64_load_acquire (&s->card_dirty_chunks);
                  ___gc_atomic_u64_store_release (&s->card_dirty_chunks, 0);
                  ___U8_STORE_RELAXED(&s->card_bytes_clean, 0);
                  ___WORD_STORE_RELEASE(&s->card_dirty_any, 0);
                  ___vms->mem.dirty_sec_scan_[out_n++] = s;
                }
            }
          ___vms->mem.dirty_sec_scan_count_ = out_n;
          ___vms->mem.dirty_sec_scan_overflow_ = 0;
          ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_scan_cursor_, 0);
          if (is_tracked_evac)
            gc_prepare_tracked_evac_scan_bounds_vmstate (___vms);
        }
      else
        {
          int rem = ___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_survivor_;
          s = ___vms->mem.the_msections_->head;
          while (rem > 0 && s != 0)
            {
              if (s->gc_gen == 1 || (s->gc_gen == 2 && ___U8_LOAD_ACQUIRE(&s->gc_role) == 7))
                {
                  s->minor_scan_words = s->mature_words;
                  s->minor_scan_dirty =
                    (___WORD_LOAD_RELAXED(&s->card_dirty_any) != 0) ? 1 : 0;
                  if (s->minor_scan_dirty != 0)
                    {
                      s->minor_scan_chunks = ___gc_atomic_u64_load_acquire (&s->card_dirty_chunks);
                      ___gc_atomic_u64_store_release (&s->card_dirty_chunks, 0);
                      ___U8_STORE_RELAXED(&s->card_bytes_clean, 0);
                    }
                  else
                    {
                      s->minor_scan_chunks = 0;
                    }
                  ___WORD_STORE_RELEASE(&s->card_dirty_any, 0);
                  if (is_evac &&
                      ((s->gc_gen == 1 && (___U8_LOAD_ACQUIRE(&s->gc_role) == 1 || ___U8_LOAD_ACQUIRE(&s->gc_role) == 2)) ||
                       (s->gc_gen == 2 && ___U8_LOAD_ACQUIRE(&s->gc_role) == 7)))
                    {
                      if (___U8_LOAD_RELAXED(&s->card_bytes_clean) == 0)
                        {
                          memset (___CAST(void*, s->card_bytes), 0, sizeof (s->card_bytes));
                          ___gc_atomic_u64_store_release (&s->card_dirty_chunks, 0);
                          ___U8_STORE_RELAXED(&s->card_bytes_clean, 1);
                        }
                    }
                }
              s = s->next;
              rem--;
            }
          ___vms->mem.dirty_sec_scan_count_ = 0;
          ___vms->mem.dirty_sec_scan_overflow_ = 1;
          ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_scan_cursor_, 0);
        }
    }
  else
    {
      ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_count_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_overflow_, 0);
      ___vms->mem.dirty_sec_scan_count_ = 0;
      ___vms->mem.dirty_sec_scan_overflow_ = 0;
      ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_scan_cursor_, 0);
    }

  /* Flip only young-tail sections; mature prefix stays untouched in place.
   * When young_tail_needs_virgin_sweep_ == 0, sections strictly after old_alloc
   * already carry clean virgin-empty metadata so the flip stops at old_alloc
   * in O(Y_used) instead of traversing the entire unused free tail. */
  {
    ___BOOL sweep_virgin_tail =
      (___vms->mem.young_tail_needs_virgin_sweep_ != 0 || !old_alloc_valid);
    for (s = young_head; s != 0; s = s->next)
      {
        if (past_old_alloc && !sweep_virgin_tail)
          break;
        if (!past_old_alloc && build_minor_bloom)
          gc_minor_bloom_insert (___vms, ___CAST(___UWORD, s));
        if (!past_old_alloc && s->gc_full_span != 0)
          {
            /* Full-span 1 MiB Eden from-space: BOTH halves hold live objects
             * until copying finishes. Keep active_offset = 0 and tag gc_role = 8
             * so it is quarantined at the tail and never overwritten. */
            s->gc_gen = 0;
            ___U8_STORE_RELEASE(&s->gc_role, 8);
            ___GC_SEC_FLAGS_STORE(s, 0);
            s->mature_words = 0;
            s->mature_obj_words = 0;
            s->minor_scan_words = 0;
            s->minor_scan_dirty = 0;
            ___U8_STORE_RELAXED(&s->immix_has_shrunk, 0);
            s->immix_swept_valid = 0;
            gc_immix_reset_section_holes (s);
            ___U8_STORE_RELEASE(&s->major_sweep_state, 0);
            quar_count++;
          }
        else
          {
            s->gc_gen = 0;
            ___U8_STORE_RELEASE(&s->gc_role, 0);
            s->gc_full_span = 0;
            s->mature_words = 0;
            s->mature_obj_words = 0;
            s->minor_scan_words = 0;
            s->minor_scan_dirty = 0;
            ___U8_STORE_RELAXED(&s->immix_has_shrunk, 0);
            s->immix_swept_valid = 0;
            gc_immix_reset_section_holes (s);
            ___U8_STORE_RELEASE(&s->major_sweep_state, 0);
            if (past_old_alloc)
              {
                s->active_offset = 0;
                ___GC_SEC_FLAGS_STORE(s, ___GC_SEC_VIRGIN_EMPTY);
              }
            else
              {
                s->active_offset = (___MSECTION_SIZE >> 1) - s->active_offset;
                ___GC_SEC_FLAGS_CLEAR(s, (___GC_SEC_VIRGIN_EMPTY | ___GC_SEC_HAS_WEAK | ___GC_SEC_SHARED_STACK_HEAP | ___GC_SEC_POST_SNAP_SCANNED));
              }
          }
        if (old_alloc_valid && s == old_alloc)
          past_old_alloc = 1;
      }
    ___vms->mem.young_tail_needs_virgin_sweep_ = 0;
    ___vms->mem.young_quar_head_ = 0;
  }

  ___WORD_STORE_RELEASE(&___vms->mem.surv_claim_epoch_,
                        ___WORD_LOAD_RELAXED(&___vms->mem.surv_claim_epoch_) + 1);

  /* Reorder the young tail STRICTLY BEFORE assigning stack_msection[0..np-1]
   * so stack tospace NEVER overwrites a live full-span Eden from-space section
   * (gc_role == 8) even when young_head itself was full-span Eden! */
  young_head = gc_reorder_young_tail_before_stacks (
    the_msections,
    young_head,
    old_alloc,
    quar_count,
    &___vms->mem.young_tail_needs_virgin_sweep_,
    &___vms->mem.young_quar_head_);

  alloc = young_head;

  /* Assign contiguous stack sections [0..np-1] right at clean young_head_. */
  for (i = 0; i < np; i++)
    {
      ___processor_state ___ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);

      msection_free_list = 0;
      words_prev_msections = 0;
      stack_msection = 0;
      heap_msection = 0;
      ___GC_SET_ALLOC_MSECTION_BASE (___ps, 0);
      surv_msection = 0;
      surv_heap_start = 0;
      surv_heap_ptr = 0;
      surv_heap_limit = 0;
      surv_heap_chunk_start = 0;
      surv_heap_chunk_limit = 0;
      ___ps->mem.gc_saw_surv_ = 0;
      ___ps->mem.gc_saw_old_surv_ = 0;
      ___ps->mem.still_surv_retained_ = 0;
      ___ps->mem.still_retained_count_ = 0;
      ___ps->mem.still_retained_overflow_ = 0u;
      ___ps->mem.glo_retained_count_ = 0u;
      ___ps->mem.glo_retained_overflow_ = 0u;
      ___ps->mem.gc_wm_cut_fp_ = 0;
      ___ps->mem.gc_wm_cut_link_ = 0;
      ___ps->mem.gc_wm_cold_cf_ = ___FIX(0);
      ___ps->mem.promo_last_card_key_ = ~___CAST(___UWORD, 0);
      ___ps->mem.surv_last_card_key_ = ~___CAST(___UWORD, 0);

      alloc_msection = alloc;
      if (build_minor_bloom && alloc != 0)
        gc_minor_bloom_insert (___vms, ___CAST(___UWORD, alloc));
      ___U8_STORE_RELEASE(&alloc->gc_role, 0);
      ___GC_SEC_FLAGS_CLEAR(alloc, ___GC_SEC_VIRGIN_EMPTY);
      set_stack_msection (___ps, alloc);
      alloc = alloc->next;
    }

  nb_msections_assigned = nb_msections_mature + nb_msections_survivor + np;
  nb_msections_stacks   = np;

  /* Assign initial promotion destinations from mature Immix holes or young tail. */
  for (i = 0; i < np; i++)
    {
      ___processor_state ___ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);
      ___BOOL lazy_idle_promo =
        (___GSTATE->setup_params.max_heap != 0 &&
         ___PROCESSOR_CURRENT_THREAD_FIELD(___PROCESSOR_SCMOBJ(___ps)) == ___FAL &&
         ___ps->mem.words_prev_msections_ == 0 &&
         ___ps->mem.alloc_heap_ptr_ <= ___ps->mem.alloc_heap_start_);

      if (lazy_idle_promo)
        {
          alloc_heap_start = 0;
          alloc_heap_ptr = 0;
          alloc_heap_limit = 0;
          alloc_heap_chunk_start = 0;
          alloc_heap_chunk_limit = 0;
          ___ps->mem.promo_chunk_words_ = 0;
          scan_ptr = 0;
          heap_chunks_to_scan = NULL_CHUNK_LINK;
          heap_chunks_to_scan_head = &heap_chunks_to_scan;
          heap_chunks_to_scan_tail = &heap_chunks_to_scan;
          continue;
        }

      if (!gc_immix_try_claim_hole_section (___ps, 0))
        {
          if (alloc != 0 && ___U8_LOAD_ACQUIRE(&alloc->gc_role) != 8 && ___U8_LOAD_ACQUIRE(&alloc->gc_role) != 9)
            {
              alloc_msection = alloc;
              ___U8_STORE_RELEASE(&alloc->gc_role, 1);
              set_promo_heap_msection (___ps, alloc);
              alloc = alloc->next;
              nb_msections_assigned++;
            }
          else
            {
              ___msection *fresh = 0;
              if (gc_policy_allow_ondemand_copy_tospace (
                    ___GSTATE->setup_params.max_heap,
                    ___vms->mem.custom_msection_alloc_ != 0,
                    ___vms->mem.gc_is_minor_,
                    (the_msections != 0) ? the_msections->nb_sections : 0,
                    gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                                 gc_occupied_words_still_load (___vms))))
                fresh = splice_fresh_msection_after_without_locking (___vms, &the_msections, alloc_msection);
              if (fresh == 0)
                fatal_heap_overflow ();
              alloc_msection = fresh;
              ___U8_STORE_RELEASE(&fresh->gc_role, 1);
              set_promo_heap_msection (___ps, fresh);
              nb_msections_assigned++;
              ___vms->mem.full_compact_radix_dirty_ = 1u;
            }
        }

      prepare_heap_msection (___ps);
      scan_ptr = alloc_heap_chunk_start;
      heap_chunks_to_scan = NULL_CHUNK_LINK;
      heap_chunks_to_scan_head = &heap_chunks_to_scan;
      heap_chunks_to_scan_tail = &heap_chunks_to_scan;
    }
  if (build_minor_bloom)
    ___vms->mem.minor_bloom_ready_ = 1;
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_STORE_RELEASE(&scan_workers_count[0], ___sync_active_count(___vms));
  ___WORD_STORE_RELEASE(&scan_workers_count[1], ___sync_active_count(___vms));
  ___WORD_STORE_RELEASE(&___vms->mem.scan_chunks_published_[0], 0);
  ___WORD_STORE_RELEASE(&___vms->mem.scan_chunks_published_[1], 0);
#endif
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}
/*---------------------------------------------------------------------------*/

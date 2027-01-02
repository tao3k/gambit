/*---------------------------------------------------------------------------*/

/*
 * Synchronous STW Major Immix trigger at Minor GC completion.
 * Runs non-moving mark-in-place + Immix hole/evacuation classification
 * synchronously when ___GC_MODE_FULL_IMMIX was selected or mature occupancy
 * reaches the adaptive major pacing trigger.
 */
___HIDDEN ___BOOL major_gc_prepare_piggyback_coord
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  if (!___vms->mem.gc_is_minor_)
    return 0;
  if (___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX)
    return 1;

  {
    ___BOOL start_major = 0;
    ___vms->mem.major_sync_immix_pending_ = 0;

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
                ___SIZE_TS min_pacing =
                  gc_policy_major_min_pacing_words (l2_secs, has_still_pressure);
                ___SIZE_TS pacing_thresh = total_mature_words * 4;
                if (pacing_thresh < min_pacing)
                  pacing_thresh = min_pacing;
                if (has_wills)
                  {
                    ___SIZE_TS will_thresh = min_pacing;
                    if (___vms->mem.major_wills_idle_streak_ > 0)
                      {
                        unsigned int sh = (___vms->mem.major_wills_idle_streak_ > 4)
                                          ? 4u
                                          : ___vms->mem.major_wills_idle_streak_;
                        will_thresh <<= sh;
                      }
                    if (will_thresh < pacing_thresh)
                      pacing_thresh = will_thresh;
                  }
                else
                  {
                    unsigned int idle_sh = gc_policy_effective_major_backoff (
                      ___vms->mem.occupied_words_mature_movable_,
                      gc_occupied_words_still_load (___vms),
                      ___vms->mem.major_confirmed_live_words_,
                      ___vms->mem.major_confirmed_still_words_,
                      ___vms->mem.major_idle_backoff_,
                      0);
                    if (idle_sh > 0u)
                      pacing_thresh <<= idle_sh;
                  }
                if (___CAST(___SIZE_TS, ___WORD_LOAD_RELAXED(&___vms->mem.minor_young_words_since_major_)) >=
                    pacing_thresh)
                  {
                    if (has_wills && ___vms->mem.major_wills_idle_streak_ < 4)
                      ___vms->mem.major_wills_idle_streak_++;
                    start_major = 1;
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
        }

      if (start_major && ___vms->mem.major_evac_pending_ != 0)
        start_major = 0;

      if (start_major)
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
          {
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
            int up_immix_floor =
              gc_policy_satb_min_mature_sections (___vms->mem.l2_sections_) << 2;
            if (___vms->mem.soft_cap_sections_ > up_immix_floor)
              up_immix_floor = ___vms->mem.soft_cap_sections_;
            if (!can_defer_fc ||
                mat_s <= gc_policy_satb_min_mature_sections (___vms->mem.l2_sections_) ||
                ((___vms->processor_count > 1 ||
                  ___vms->mem.gc_pause_budget_us_ > 0 ||
                  (___vms->mem.high_survival_streak_ == 0u && mat_s >= up_immix_floor)) &&
                 gc_policy_should_prefer_inplace_immix_major
                   (mat_s,
                    ___vms->mem.occupied_words_mature_movable_,
                    dest_cap,
                    ___vms->mem.soft_cap_sections_,
                    ___vms->mem.l2_sections_,
                    0)))
              ___vms->mem.major_sync_immix_pending_ = 1;
            else
              ___vms->mem.major_deferred_compact_pending_ = 1;
          }
        }
    return (___vms->mem.major_sync_immix_pending_ != 0);
  }
}


___HIDDEN void major_gc_piggyback_at_minor_end
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int is_coord = (___PROCESSOR_ID(___ps, ___vms) == ___sync_coordinator_id(___vms));

  if (___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX)
    {
      major_sync_full_immix_collect (___PSPNC);
      return;
    }

  if (___vms->mem.major_sync_immix_pending_ != 0)
    {
      if (is_coord)
        {
          ___vms->mem.major_sync_immix_pending_ = 0;
          if (___EXPECT_FALSE(___vms->mem.gc_trace_ != 0))
            fprintf (stderr, "gc full survivor=%d mature=%d forced=0\n",
                     (int)___vms->mem.nb_msections_survivor_,
                     (int)___vms->mem.nb_msections_mature_);
        }
      BARRIER();
      major_sync_full_immix_collect (___PSPNC);
    }
}

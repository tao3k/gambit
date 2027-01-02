/*---------------------------------------------------------------------------*/

/*
 * Asynchronous Two-Handshake Concurrent SATB Major GC Protocol
 * (Doligez-Leroy-Gonthier POPL '94 / Yuasa '90 / JEP 312).
 *
 * Eliminates simultaneous global Stop-The-World (on_all_processors) barriers
 * at Initial Mark and Remark pre-flush boundaries:
 *   1. IM_SYNC1: Each processor independently arms dual insertion+deletion
 *      shading (satb_active_ = 2, wb_flags_ |= 1) with a full memory fence
 *      before acknowledging. Parked FFI processors adopt the active SATB mode
 *      via Dekker SeqCst acquire reload in ___leave_blocking_ffi.
 *   2. IM_SYNC2: Once all processors acknowledge IM_SYNC1, each processor
 *      independently scans its own registers, stack, active young nursery,
 *      and core-private PLAB (parked FFI processors are proxied safely under
 *      ___sync_try_lock_parked_proxy). After all processors acknowledge
 *      IM_SYNC2, global roots and Survivor sections are seeded and the VM
 *      enters CONCURRENT_MARK with zero global STW pause.
 *   3. RM_SYNC1: When concurrent mark quiescence reaches 0, each processor
 *      independently flushes its local SATB and mark buffers without stopping
 *      siblings. If new grey objects emerge, the VM loops directly back to
 *      CONCURRENT_MARK.
 *   4. RM_SYNC2: When quiescence remains 0 with all SATB buffers empty and no
 *      weak tables, wills, mature stills, or unscanned multi-section young
 *      nurseries require atomic STW finalization, each processor independently
 *      disarms SATB and transitions directly to NO-STW CONCURRENT_SWEEP.
 */

static inline ___BOOL major_hs_try_lock (___virtual_machine_state ___vms)
{
#ifndef ___SINGLE_THREADED_VMS
  return ___WORD_CAS_ACQ_REL(&___vms->mem.major_hs_lock_, 0, 1);
#else
  if (___vms->mem.major_hs_lock_ == 0)
    {
      ___vms->mem.major_hs_lock_ = 1;
      return 1;
    }
  return 0;
#endif
}

static inline void major_hs_unlock (___virtual_machine_state ___vms)
{
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_lock_, 0);
}


static inline ___WORD major_hs_make_token (___UWORD epoch, ___WORD tag)
{
  return ___CAST(___WORD, ((epoch << 3) | ___CAST(___UWORD, tag & 7)));
}


static inline ___WORD major_hs_phase_expected_tag (___WORD phase)
{
  if (phase == ___GC_MAJOR_IM_SYNC1) return 1;
  if (phase == ___GC_MAJOR_IM_SYNC2) return 2;
  if (phase == ___GC_MAJOR_RM_SYNC1) return 3;
  if (phase == ___GC_MAJOR_RM_SYNC2) return 4;
  return 0;
}


/* Nudge non-parked sibling processors to poll their stack_trip cleanly. */
___HIDDEN void major_hs_trip_siblings
   ___P((___virtual_machine_state ___vms,
         int my_id),
        (___vms,
         my_id)
___virtual_machine_state ___vms;
int my_id;)
{
#ifndef ___SINGLE_THREADED_VMS
  int np = ___vms->processor_count;
  int k;
  for (k = 0; k < np; k++)
    {
      if (k == my_id)
        continue;
      if (___sync_processor_parked (___vms, k))
        continue;
      {
        ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
        ___WORD *ss = ___PTR_LOAD_ACQUIRE(&pps->stack_start);
        if (ss != 0)
          ___PTR_STORE_RELEASE(&pps->stack_trip, ss);
      }
    }
#else
  (void)___vms;
  (void)my_id;
#endif
}


/* Root seeding & read-only young-graph tracing live in concurrent-satb-roots.inc. */


/* Evaluate whether an asynchronous Major GC cycle should start (caller holds
 * `major_hs_lock_` or invokes via the unlocked `major_async_should_start_im_ex`
 * pre-check). Must NOT test `major_hs_lock_ != 0` so post-lock re-validation in
 * `major_async_try_initiate_im_ex` cannot self-reject while holding the lock. */
___HIDDEN ___BOOL major_async_should_start_im_locked
   ___P((___virtual_machine_state ___vms,
         ___BOOL allow_single_local),
        (___vms,
         allow_single_local)
___virtual_machine_state ___vms;
___BOOL allow_single_local;)
{
  if (allow_single_local
      ? (___vms->processor_count <= 1)
      : !gc_policy_allow_concurrent_satb (___vms->processor_count,
                                          ___sync_active_mutator_count (___vms)))
    return 0;
  if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_IDLE)
    return 0;
  if (___vms->mem.major_evac_pending_ != 0)
    return 0;
  if (___vms->mem.the_msections_ == 0 ||
      ___vms->mem.nb_msections_mature_ <= 0 ||
      ___vms->mem.occupied_words_mature_movable_ == 0)
    return 0;

  if (___vms->mem.major_trigger_mature_sections_ > 0 &&
      gc_immix_effective_mature_sections_vmstate (___vms) >=
        ___vms->mem.major_trigger_mature_sections_)
    return 1;

  {
    int l2_secs = (___vms->mem.l2_sections_ > 0) ? ___vms->mem.l2_sections_ : 1;
    int eff_mat = gc_immix_effective_mature_sections_vmstate (___vms);
    ___SIZE_TS still_words = gc_occupied_words_still_load (___vms);
    if (!gc_policy_has_mature_pacing_work (eff_mat,
                                           ___vms->mem.occupied_words_mature_movable_,
                                           still_words,
                                           l2_secs))
      return 0;

    {
      ___SIZE_TS total_mature =
        ___vms->mem.occupied_words_mature_movable_ + still_words;
      unsigned int idle_backoff = gc_policy_effective_major_backoff
        (___vms->mem.occupied_words_mature_movable_,
         still_words,
         ___vms->mem.major_confirmed_live_words_,
         ___vms->mem.major_confirmed_still_words_,
         ___vms->mem.major_idle_backoff_,
         0);
      ___SIZE_TS pacing_thresh = (total_mature << 2) << idle_backoff;
      ___BOOL has_still_pressure =
        (still_words >= (___MSECTION_SIZE >> 1));
      ___SIZE_TS min_pacing =
        gc_policy_major_min_pacing_words (l2_secs, has_still_pressure) << idle_backoff;
      if (pacing_thresh < min_pacing)
        pacing_thresh = min_pacing;
      if (___CAST(___SIZE_TS, ___WORD_LOAD_ACQUIRE(&___vms->mem.minor_young_words_since_major_))
          >= pacing_thresh)
        return 1;
    }
  }

  return 0;
}


/* Unlocked pre-check for asynchronous Major GC initiation (SMP only). */
___HIDDEN ___BOOL major_async_should_start_im_ex
   ___P((___virtual_machine_state ___vms,
         ___BOOL allow_single_local),
        (___vms,
         allow_single_local)
___virtual_machine_state ___vms;
___BOOL allow_single_local;)
{
  if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_hs_lock_) != 0)
    return 0;
  return major_async_should_start_im_locked (___vms, allow_single_local);
}


/* True iff RM_SYNC1 -> RM_SYNC2 -> CONCURRENT_SWEEP can complete with zero STW. */
___HIDDEN ___BOOL major_async_can_skip_stw_remark
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int np = ___vms->processor_count;
  int p;

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_hs_saw_prev_young_) != 0 ||
      ___WORD_LOAD_ACQUIRE(&___vms->mem.major_saw_stack_cont_) != 0)
    return 0;

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      if (___WORD_LOAD_ACQUIRE(&ps->mem.satb_overflow_) != 0 ||
          ps->mem.plab_msection_ != 0 ||
          ps->mem.plab_retired_count_ != 0 ||
          ps->mem.young_weak_alloc_ != 0 ||
          ps->mem.young_still_objs_ != 0 ||
          ps->mem.still_weak_count_ != 0 ||
          ___UNTAG(ps->mem.nonexecutable_wills_) != 0 ||
          ___UNTAG(ps->mem.executable_wills_) != 0)
        return 0;
    }

  if (___vms->mem.the_msections_ != 0)
    {
      ___WORD wk_cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.weak_sec_hint_count_);
      if (___WORD_LOAD_ACQUIRE(&___vms->mem.weak_sec_hint_overflow_) == 0 &&
          wk_cnt <= ___GC_WEAK_SEC_HINT_CAP)
        {
          ___WORD k;
          for (k = 0; k < wk_cnt; k++)
            {
              ___msection *sec = ___vms->mem.weak_sec_hints_[k];
              if (sec != 0 && sec->gc_gen == 1 && (___GC_SEC_FLAGS_LOAD(sec) & ___GC_SEC_HAS_WEAK) != 0)
                return 0;
            }
        }
      else
        {
          ___msection *sec = ___vms->mem.the_msections_->head;
          int rem = ___vms->mem.nb_msections_mature_;
          while (rem > 0 && sec != 0)
            {
              if ((___GC_SEC_FLAGS_LOAD(sec) & ___GC_SEC_HAS_WEAK) != 0)
                return 0;
              sec = sec->next;
              rem--;
            }
        }
    }

  return 1;
}


/* Non-blocking initiation of asynchronous Initial Mark (IDLE -> IM_SYNC1). */
___HIDDEN ___BOOL major_async_should_start_im
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  return major_async_should_start_im_ex (___vms, 0);
}


___HIDDEN ___BOOL major_async_try_initiate_im_ex
   ___P((___processor_state ___ps,
         int regs_flushed,
         ___BOOL allow_single_local),
        (___ps,
         regs_flushed,
         allow_single_local)
___processor_state ___ps;
int regs_flushed;
___BOOL allow_single_local;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int np;
  int p;
  ___msection *s;
  int rem;
  ___UWORD mature_lo = ~___CAST(___UWORD, 0);
  ___UWORD mature_hi = 0;
  ___WORD tok;

  if (!major_async_should_start_im_ex (___vms, allow_single_local))
    return 0;

  ___vm_revoke_solo_lease_self (___ps);

  if (!major_hs_try_lock (___vms))
    return 0;

  if (!major_async_should_start_im_locked (___vms, allow_single_local))
    {
      major_hs_unlock (___vms);
      return 0;
    }

  if (___vms->mem.major_evac_pending_ != 0)
    {
      major_hs_unlock (___vms);
      return 0;
    }

  {
    ___UWORD next_ep = ___CAST(___UWORD,
      ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &___vms->mem.major_epoch_))) + 1u;
    if (next_ep == 0)
      next_ep = 1u;
    ___WORD_STORE_RELAXED(___CAST(___VOLATILE ___WORD*, &___vms->mem.major_epoch_),
                          ___CAST(___WORD, next_ep));
  }
  ___vms->mem.major_hs_epoch_++;
  if (___vms->mem.major_hs_epoch_ == 0)
    ___vms->mem.major_hs_epoch_ = 1;

  major_mark_stack_reset (___vms);
  ___WORD_STORE_RELEASE(&___vms->mem.minor_young_words_since_major_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_quiescence_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_saw_prev_young_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_rm1_ready_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_saw_stack_cont_, 0);
  ___vms->mem.major_remark_bounces_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_overflow_, 0);
  gc_compact_weak_sec_hints_vmstate (___vms);
  gc_reset_hole_sec_hints_vmstate (___vms);
  gc_arm_evac_tracked_cohort_vmstate_ex (___vms, 0);
  gc_reset_evac_cand_hints_vmstate (___vms);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_dead_secs_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_recycled_dead_, 0);
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_still_bloom_ready_, 0);
  ___vms->mem.major_still_lo_ = 0;
  ___vms->mem.major_still_span_ = 0;
  ___SHARED_MEMORY_BARRIER();
  ___gc_atomic_u64_zero_array (___vms->mem.major_mature_bloom_, 64);
  ___gc_atomic_u64_zero_array (___vms->mem.major_still_bloom_, 64);

  s = ___vms->mem.the_msections_->head;
  rem = ___vms->mem.nb_msections_mature_;
  while (rem > 0 && s != 0)
    {
      if (s->major_mark_bits_clean == 0)
        gc_major_mark_bits_clear (s);
      s->major_mark_bits_clean = 0;
      ___WORD_STORE_RELAXED(___CAST(___VOLATILE ___WORD*, &s->major_snapshot_words),
                            ___CAST(___WORD, s->mature_words));
      ___WORD_STORE_RELAXED(___CAST(___VOLATILE ___WORD*, &s->major_mark_epoch),
                            ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &___vms->mem.major_epoch_)));
      ___U8_STORE_RELEASE(&s->gc_role, 1);
      ___GC_SEC_FLAGS_CLEAR(s, ___GC_SEC_POST_SNAP_SCANNED);
      gc_immix_reset_section_holes (s);
      ___U8_STORE_RELAXED(&s->major_sweep_state, 0);
      ___U8_STORE_RELEASE(&s->hole_hinted, 0);
      ___U8_STORE_RELEASE(&s->evac_hinted, 0);
      if (s->major_snapshot_words > 0)
        {
          ___UWORD lo = ___CAST(___UWORD, s->base + s->active_offset);
          ___UWORD hi = ___CAST(___UWORD, s->base + s->active_offset + s->major_snapshot_words) - 1u;
          uint64_t b0 = ___conc_mature_bloom_block (___CAST(uint64_t, lo));
          uint64_t b1 = ___conc_mature_bloom_block (___CAST(uint64_t, hi));
          uint64_t b;
          if (lo < mature_lo) mature_lo = lo;
          if (hi > mature_hi) mature_hi = hi;
          for (b = b0; b <= b1; b++)
            {
              uint64_t mh = ___conc_mature_bloom_hash (b);
              ___gc_atomic_u64_fetch_or_release (
                &___vms->mem.major_mature_bloom_[___conc_bloom_word_idx (mh)],
                ___CAST(___U64, ___conc_bloom_mask (mh)));
            }
        }
      s = s->next;
      rem--;
    }

  if (mature_lo <= mature_hi)
    {
      ___vms->mem.major_mature_lo_ = mature_lo;
      ___vms->mem.major_mature_span_ = (mature_hi - mature_lo) + 1u;
    }
  else
    {
      ___vms->mem.major_mature_lo_ = 0;
      ___vms->mem.major_mature_span_ = 0;
    }

  np = ___vms->processor_count;
  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      ___WORD_STORE_RELEASE(
        &ps->mem.snap_still_head_,
        ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &ps->mem.still_objs_)));
      if (___U8_LOAD_ACQUIRE(&ps->mem.still_major_bits_clean_) == 0)
        {
          ___WORD *base = ___CAST(___WORD*,
            ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &ps->mem.still_objs_)));
          while (base != 0)
            {
#ifndef ___SINGLE_THREADED_VMS
              ___VOLATILE ___WORD *mp =
                ___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]);
              ___WORD cur = ___WORD_LOAD_RELAXED(mp);
              while ((cur & ___STILL_MAJOR_MARK_BIT) != 0)
                {
                  ___WORD next = cur & ~___CAST(___WORD, ___STILL_MAJOR_MARK_BIT);
                  ___WORD prev = ___COMPARE_AND_SWAP_WORD(mp, cur, next);
                  if (prev == cur)
                    break;
                  cur = prev;
                }
#else
              base[___STILL_MARK] &= ~___CAST(___WORD, ___STILL_MAJOR_MARK_BIT);
#endif
              base = ___CAST(___WORD*, base[___STILL_LINK]);
            }
        }
      ___U8_STORE_RELEASE(&ps->mem.still_major_bits_clean_, 0);
      ps->mem.still_bloom_lo_ = ~___CAST(___UWORD, 0);
      ps->mem.still_bloom_hi_ = 0;
      ___WORD_STORE_RELEASE(&ps->mem.major_hs_ack_, 0);
    }

  major_flush_local_mark_buf (___ps);

  tok = major_hs_make_token (___vms->mem.major_hs_epoch_, 1);
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_hs_target_, tok);
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_IM_SYNC1);
  ___SHARED_MEMORY_BARRIER();
  major_hs_unlock (___vms);

  major_hs_trip_siblings (___vms, ___PROCESSOR_ID(___ps, ___vms));
  ___gc_poll_async_major_handshake (___ps, regs_flushed);
  return 1;
}


___HIDDEN ___BOOL major_async_try_initiate_im
   ___P((___processor_state ___ps,
         int regs_flushed),
        (___ps,
         regs_flushed)
___processor_state ___ps;
int regs_flushed;)
{
  return major_async_try_initiate_im_ex (___ps, regs_flushed, 0);
}


/* Non-blocking initiation of asynchronous Remark pre-flush (MARK -> RM_SYNC1). */
___HIDDEN ___BOOL major_async_try_initiate_rm
   ___P((___processor_state ___ps,
         int regs_flushed),
        (___ps,
         regs_flushed)
___processor_state ___ps;
int regs_flushed;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int np;
  int p;
  ___WORD tok;

  if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_CONCURRENT_MARK ||
      ___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) != 0)
    return 0;

  if (!major_hs_try_lock (___vms))
    return 0;

  if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_CONCURRENT_MARK ||
      ___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) != 0)
    {
      major_hs_unlock (___vms);
      return 0;
    }

  ___vms->mem.major_hs_epoch_++;
  if (___vms->mem.major_hs_epoch_ == 0)
    ___vms->mem.major_hs_epoch_ = 1;

  np = ___vms->processor_count;
  for (p = 0; p < np; p++)
    ___WORD_STORE_RELEASE(&___PSTATE_FROM_PROCESSOR_ID(p, ___vms)->mem.major_hs_ack_, 0);

  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_rm1_ready_, 0);
  tok = major_hs_make_token (___vms->mem.major_hs_epoch_, 3);
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_hs_target_, tok);
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_RM_SYNC1);
  ___SHARED_MEMORY_BARRIER();
  major_hs_unlock (___vms);

  major_hs_trip_siblings (___vms, ___PROCESSOR_ID(___ps, ___vms));
  ___gc_poll_async_major_handshake (___ps, regs_flushed);
  return 1;
}


/* Non-blocking coordinator step: proxies parked FFI cores and advances phases. */
___HIDDEN void major_async_try_advance
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___WORD phase;
  ___WORD target;
  int np;
  int k;
  ___BOOL all_acked = 1;
  ___BOOL need_parked_proxy = 0;
  ___BOOL should_trip = 0;

  if (!major_hs_try_lock (___vms))
    return;

  phase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
  target = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_hs_target_);
  np = ___vms->processor_count;

  if (phase == ___GC_MAJOR_IM_SYNC1 || phase == ___GC_MAJOR_RM_SYNC2)
    {
      /* Parked FFI cores satisfy IM_SYNC1 and RM_SYNC2 via Dekker SeqCst fence
       * paired with ___leave_blocking_ffi's acquire reload of major_phase_.
       * For IM_SYNC1, parked cores carrying mature still_objs_ are proxied for
       * parallel still Bloom publication before finalizing major_still_bloom_ready_. */
      for (k = 0; k < np; k++)
        {
          ___processor_state pk = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
          if (___WORD_LOAD_ACQUIRE(&pk->mem.major_hs_ack_) == target)
            continue;
          if (___sync_processor_parked (___vms, k))
            {
              /* Every parked core in IM_SYNC1 must be proxied and stamped with
               * major_hs_ack_ = target under parked_proxy_lock before
               * major_still_bloom_ready_ becomes 1, so a waking core can never
               * execute a stale IM_SYNC1 Bloom publication concurrently with
               * mutator readers. */
              if (phase == ___GC_MAJOR_IM_SYNC1)
                need_parked_proxy = 1;
              continue;
            }
          all_acked = 0;
        }

      if (need_parked_proxy)
        {
          if (___sync_try_lock_parked_proxy (___vms))
            {
              for (k = 0; k < np; k++)
                {
                  ___processor_state pk = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
                  if (___WORD_LOAD_ACQUIRE(&pk->mem.major_hs_ack_) == target)
                    continue;
                  if (!___sync_processor_parked (___vms, k))
                    {
                      all_acked = 0;
                      continue;
                    }
                  if (pk->mem.still_objs_ != 0)
                    major_im_publish_still_bloom_for_ps (___vms, pk);
                  ___SHARED_MEMORY_BARRIER();
                  ___WORD_STORE_RELEASE(&pk->mem.major_hs_ack_, target);
                }
              ___sync_unlock_parked_proxy (___vms);
            }
          else
            {
              all_acked = 0;
            }
        }

      if (all_acked)
        {
          if (phase == ___GC_MAJOR_IM_SYNC1)
            {
              ___WORD next_tok = major_hs_make_token (___vms->mem.major_hs_epoch_, 2);
              major_im_finalize_still_bloom_coord (___vms);
              ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_hs_target_, next_tok);
              ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_IM_SYNC2);
              ___SHARED_MEMORY_BARRIER();
              should_trip = 1;
            }
          else
            {
              /* RM_SYNC2 complete: every mutator has disarmed SATB. */
              if (major_concurrent_sweep_prepare_coord (___vms, 1) &&
                  (___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_) > 0 ||
                   ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_still_limit_) > 0))
                {
                  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_,
                                        ___GC_MAJOR_CONCURRENT_SWEEP);
                }
              else
                {
                  /* Zero snapshotted mature sections/stills or OOM: yield cleanly to STW. */
                  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_rm1_ready_, 1);
                  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_,
                                        ___GC_MAJOR_RM_SYNC1);
                }
            }
        }
      else
        {
          should_trip = 1;
        }
    }
  else if (phase == ___GC_MAJOR_IM_SYNC2 || phase == ___GC_MAJOR_RM_SYNC1)
    {
      for (k = 0; k < np; k++)
        {
          ___processor_state pk = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
          if (___WORD_LOAD_ACQUIRE(&pk->mem.major_hs_ack_) == target)
            continue;
          if (___sync_processor_parked (___vms, k))
            need_parked_proxy = 1;
          else
            all_acked = 0;
        }

      if (need_parked_proxy && ___sync_try_lock_parked_proxy (___vms))
        {
          for (k = 0; k < np; k++)
            {
              ___processor_state pk = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
              if (___WORD_LOAD_ACQUIRE(&pk->mem.major_hs_ack_) == target)
                continue;
              if (!___sync_processor_parked (___vms, k))
                {
                  all_acked = 0;
                  continue;
                }
              if (phase == ___GC_MAJOR_IM_SYNC2)
                {
                  major_hs_seed_pstate_roots (___vms, ___ps, pk);
                  ___SHARED_MEMORY_BARRIER();
                  ___WORD_STORE_RELEASE(&pk->mem.major_hs_ack_, target);
                }
              else
                {
                  /* RM_SYNC1 proxy flush for parked processor pk. */
                  ___WORD i;
                  ___WORD n = ___WORD_LOAD_ACQUIRE(&pk->mem.satb_idx_);
                  ___WORD_STORE_RELEASE(&pk->mem.satb_idx_, 0);
                  for (i = 0; i < n; i++)
                    major_mark_obj (___vms, ___ps, pk->mem.satb_buf_[i]);
                  if (pk->mem.major_mark_local_idx_ > 0)
                    {
                      unsigned int ln = pk->mem.major_mark_local_idx_;
                      pk->mem.major_mark_local_idx_ = 0;
                      major_mark_stack_push_batch (___vms, ___ps,
                                                   pk->mem.major_mark_local_buf_, ln);
                    }
                  major_flush_local_mark_buf (___ps);
                  if (___UNTAG(pk->mem.nonexecutable_wills_) != 0 ||
                      pk->mem.still_weak_count_ != 0 ||
                      pk->mem.young_weak_alloc_ != 0 ||
                      pk->mem.young_still_objs_ != 0 ||
                      pk->mem.words_prev_msections_ != 0)
                    ___WORD_STORE_RELEASE(&___vms->mem.major_hs_saw_prev_young_, 1);
                  ___SHARED_MEMORY_BARRIER();
                  ___WORD_STORE_RELEASE(&pk->mem.major_hs_ack_, target);
                }
            }
          ___sync_unlock_parked_proxy (___vms);
        }
      else if (need_parked_proxy)
        {
          all_acked = 0;
        }

      if (all_acked)
        {
          if (phase == ___GC_MAJOR_IM_SYNC2)
            {
              major_hs_seed_global_roots (___vms, ___ps);
              ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_,
                                    ___GC_MAJOR_CONCURRENT_MARK);
            }
          else
            {
              /* RM_SYNC1 complete: verify quiescence and empty SATB buffers. */
              ___BOOL any_satb_pending = 0;
              for (k = 0; k < np; k++)
                if (___WORD_LOAD_ACQUIRE(&___PSTATE_FROM_PROCESSOR_ID(k, ___vms)->mem.satb_idx_) > 0)
                  {
                    any_satb_pending = 1;
                    break;
                  }

              if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) > 0)
                {
                  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_rm1_ready_, 0);
                  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_,
                                        ___GC_MAJOR_CONCURRENT_MARK);
                }
              else if (any_satb_pending)
                {
                  /* One processor refilled its SATB buffer while waiting: run another
                   * non-blocking RM_SYNC1 wave to drain it completely. */
                  ___WORD next_tok;
                  ___vms->mem.major_hs_epoch_++;
                  if (___vms->mem.major_hs_epoch_ == 0)
                    ___vms->mem.major_hs_epoch_ = 1;
                  next_tok = major_hs_make_token (___vms->mem.major_hs_epoch_, 3);
                  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_hs_target_, next_tok);
                  ___SHARED_MEMORY_BARRIER();
                  should_trip = 1;
                }
              else if (major_async_can_skip_stw_remark (___vms))
                {
                  ___WORD next_tok = major_hs_make_token (___vms->mem.major_hs_epoch_, 4);
                  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_hs_target_, next_tok);
                  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_RM_SYNC2);
                  ___SHARED_MEMORY_BARRIER();
                  should_trip = 1;
                }
              else
                {
                  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_rm1_ready_, 1);
                }
            }
        }
      else
        {
          should_trip = 1;
        }
    }

  major_hs_unlock (___vms);

  if (should_trip)
    major_hs_trip_siblings (___vms, ___PROCESSOR_ID(___ps, ___vms));
}


/*
 * Per-processor asynchronous handshake poll hook (invoked from
 * ___service_interrupts_pstate, ___stack_limit, ___heap_limit,
 * ___gc_try_local_nursery_collect, ___enter_blocking_ffi, ___leave_blocking_ffi,
 * and ___gc_idle_cooperative_step).
 */
void ___gc_poll_async_major_handshake
   ___P((___processor_state ___ps,
         int regs_flushed),
        (___ps,
         regs_flushed)
___processor_state ___ps;
int regs_flushed;)
{
  ___virtual_machine_state ___vms;
  ___WORD phase;
  ___WORD target;

  if (___ps == 0)
    return;

  ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  phase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);

  if (___EXPECT_TRUE(phase <= ___GC_MAJOR_SWEEP_FINALIZE))
    {
      if (___EXPECT_FALSE(___ps->mem.satb_active_ > 1 &&
                          phase == ___GC_MAJOR_CONCURRENT_MARK))
        {
          ___ps->mem.satb_active_ = 1;
          ___GC_SYNC_WB_FLAGS (___ps);
        }
      else if (___EXPECT_FALSE(phase == ___GC_MAJOR_IDLE &&
                               ___ps->mem.satb_active_ == 0 &&
                               ___ps->mem.wb_fast_base_ <= 1u &&
                               ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.evac_tracked_state_) == 0))
        {
          ___GC_SYNC_WB_FLAGS (___ps);
        }
      if (___EXPECT_FALSE(___ps->mem.major_hs_need_regs_ != 0 && regs_flushed))
        {
          ___ps->stack_limit = ___ps->mem.major_hs_saved_stack_limit_;
          ___ps->mem.major_hs_need_regs_ = 0;
        }
      return;
    }

  if (___ps->mem.major_hs_need_regs_ != 0 && regs_flushed)
    {
      ___ps->stack_limit = ___ps->mem.major_hs_saved_stack_limit_;
      ___ps->mem.major_hs_need_regs_ = 0;
    }

  target = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_hs_target_);

  /* Guard against torn (phase, target) observation across phase transitions
   * (major_async_try_advance publishes next_tok to major_hs_target_ before
   * advancing major_phase_). Never execute a handshake body with a mismatched
   * token tag (which would run IM_SYNC1 Bloom publication after IM_SYNC1 ends
   * or falsely stamp IM_SYNC2's token without seeding roots). */
  if ((target & 7) != major_hs_phase_expected_tag (phase) ||
      ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) != phase)
    {
      phase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
      if (phase <= ___GC_MAJOR_SWEEP_FINALIZE)
        return;
      target = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_hs_target_);
      if ((target & 7) != major_hs_phase_expected_tag (phase) ||
          ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) != phase)
        return;
    }

  if (phase == ___GC_MAJOR_IM_SYNC1)
    {
      if (___WORD_LOAD_ACQUIRE(&___ps->mem.major_hs_ack_) != target)
        {
          ___WORD_STORE_RELEASE(&___ps->mem.satb_idx_, 0);
          ___WORD_STORE_RELEASE(&___ps->mem.satb_overflow_, 0);
          ___ps->mem.satb_seen_epoch_ = 0;
          ___ps->mem.major_mark_local_idx_ = 0;
          ___ps->mem.satb_active_ = 2;
          if (___ps->mem.local_private_dirty_ != 0)
            ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
          if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.evac_tracked_state_) != 0)
            memset (___ps->mem.wb_card_cache_, 0, sizeof (___ps->mem.wb_card_cache_));
          ___GC_SYNC_WB_FLAGS (___ps);
          if (___ps->mem.still_objs_ != 0 &&
              ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IM_SYNC1)
            major_im_publish_still_bloom_for_ps (___vms, ___ps);
          ___SHARED_MEMORY_BARRIER();
          ___WORD_STORE_RELEASE(&___ps->mem.major_hs_ack_, target);
        }
      major_async_try_advance (___ps);
      /* If IM_SYNC1 just transitioned to IM_SYNC2, immediately service IM_SYNC2
       * (or escalate stack_limit when called with unframed stack). */
      if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IM_SYNC2)
        ___gc_poll_async_major_handshake (___ps, regs_flushed);
    }
  else if (phase == ___GC_MAJOR_IM_SYNC2)
    {
      if (___WORD_LOAD_ACQUIRE(&___ps->mem.major_hs_ack_) != target)
        {
          if (___ps->mem.satb_active_ < 2)
            {
              ___ps->mem.satb_active_ = 2;
              if (___ps->mem.local_private_dirty_ != 0)
                ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
              ___GC_SYNC_WB_FLAGS (___ps);
              ___SHARED_MEMORY_BARRIER();
            }
          if (!regs_flushed)
            {
              /* Escalate to ___stack_limit on the next ___POLL so ___W_ALL
               * flushes GVM registers and ___fp cleanly without STW. */
              if (___ps->mem.major_hs_need_regs_ == 0)
                {
                  ___ps->mem.major_hs_saved_stack_limit_ = ___ps->stack_limit;
                  ___ps->mem.major_hs_need_regs_ = 1;
                }
              ___ps->stack_limit = ___ps->stack_start;
              ___STACK_TRIP_ON();
              return;
            }
          major_hs_seed_pstate_roots (___vms, ___ps, ___ps);
          ___SHARED_MEMORY_BARRIER();
          ___WORD_STORE_RELEASE(&___ps->mem.major_hs_ack_, target);
        }
      major_async_try_advance (___ps);
    }
  else if (phase == ___GC_MAJOR_RM_SYNC1)
    {
      if (___WORD_LOAD_ACQUIRE(&___ps->mem.major_hs_ack_) != target)
        {
          if (___WORD_LOAD_ACQUIRE(&___ps->mem.satb_idx_) > 0)
            major_flush_satb_buf (___ps);
          if (___ps->mem.major_mark_local_idx_ > 0)
            major_flush_local_mark_buf (___ps);
          if (___UNTAG(___ps->mem.nonexecutable_wills_) != 0 ||
              ___ps->mem.still_weak_count_ != 0 ||
              ___ps->mem.young_weak_alloc_ != 0 ||
              ___ps->mem.young_still_objs_ != 0 ||
              ___ps->mem.words_prev_msections_ != 0)
            ___WORD_STORE_RELEASE(&___vms->mem.major_hs_saw_prev_young_, 1);
          ___SHARED_MEMORY_BARRIER();
          ___WORD_STORE_RELEASE(&___ps->mem.major_hs_ack_, target);
        }
      major_async_try_advance (___ps);
      if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_RM_SYNC2)
        ___gc_poll_async_major_handshake (___ps, regs_flushed);
    }
  else if (phase == ___GC_MAJOR_RM_SYNC2)
    {
      if (___WORD_LOAD_ACQUIRE(&___ps->mem.major_hs_ack_) != target)
        {
          if (___WORD_LOAD_ACQUIRE(&___ps->mem.satb_idx_) > 0)
            major_flush_satb_buf (___ps);
          if (___ps->mem.major_mark_local_idx_ > 0)
            major_flush_local_mark_buf (___ps);
          ___ps->mem.satb_active_ = 0;
          ___GC_CLEAR_WB_HOT_CARDS (___ps);
          ___GC_SYNC_WB_FLAGS (___ps);
          ___ps->mem.satb_seen_epoch_ = 0;
          ___WORD_STORE_RELEASE(&___ps->mem.snap_still_head_, 0);
          ___SHARED_MEMORY_BARRIER();
          ___WORD_STORE_RELEASE(&___ps->mem.major_hs_ack_, target);
        }
      major_async_try_advance (___ps);
    }
}

/*---------------------------------------------------------------------------*/

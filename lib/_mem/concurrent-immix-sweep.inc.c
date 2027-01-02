/*---------------------------------------------------------------------------*/

/*
 * Parallel non-moving Immix line/hole sweep, NO-STW concurrent sweep,
 * synchronous Full Immix GC, and Minor-GC piggyback state machine.
 */


static void major_sweep_stills_for_ps_ex
   ___P((___processor_state pps,
         ___BOOL is_concurrent,
         ___SIZE_TS *freed_words_out),
        (pps,
         is_concurrent,
         freed_words_out)
___processor_state pps;
___BOOL is_concurrent;
___SIZE_TS *freed_words_out;)
{
  ___WORD *last = &pps->mem.still_objs_;
  ___WORD *base = ___CAST(___WORD*, *last);
  ___SIZE_TS live_words_still = 0;
  ___SIZE_TS freed_words_still = 0;
  ___WORD ptr_cnt = 0;
  ___WORD weak_cnt = 0;
  ___BOOL freed_any = 0;

  while (base != 0)
    {
      ___WORD link = base[___STILL_LINK];
      ___WORD refcnt =
#ifndef ___SINGLE_THREADED_VMS
        ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &base[___STILL_REFCOUNT]));
#else
        base[___STILL_REFCOUNT];
#endif
      ___WORD mark =
        is_concurrent
        ? ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]))
        : base[___STILL_MARK];
      if ((mark & ___STILL_MAJOR_MARK_BIT) == 0 && refcnt == 0)
        {
          ___WORD head = base[___STILL_BODY - 1];
          freed_any = 1;
          freed_words_still += base[___STILL_LENGTH];
          /* Unlink strictly BEFORE freeing so pps->mem.still_objs_ never
           * holds a transient dangling link, and force overflow fallback on
           * gc_still_hints_ after loop so Minor GC never dereferences freed
           * or unmapped mature still addresses recorded before Zero-STW sweep. */
          if (is_concurrent)
            ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, last), link);
          else
            *last = link;
          {
            /* Invalidate any processor's wb_hot_still_obj_ matching this dead
             * still BEFORE free_mem_aligned_heap() can return its address to
             * malloc (eliminates cross-processor ABA write-barrier elision). */
            ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(pps);
            ___SCMOBJ dead_obj =
              ___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY, ___tSUBTYPED);
            int np_k = (___vms->processor_count > 0) ? ___vms->processor_count : 1;
            int pk_i;
            for (pk_i = 0; pk_i < np_k; pk_i++)
              {
                ___processor_state pk = ___PSTATE_FROM_PROCESSOR_ID(pk_i, ___vms);
                if (___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &pk->mem.wb_hot_still_obj_)) == dead_obj)
                  ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, &pk->mem.wb_hot_still_obj_), ___FAL);
              }
          }
          if (___HD_SUBTYPE(head) == ___sFOREIGN)
            ___release_foreign
              (___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY, ___tSUBTYPED));
          free_mem_aligned_heap (base);
        }
      else
        {
          int ssub = ___HD_SUBTYPE(base[___STILL_HEADER]);
          if (___subtype_has_scmobj_ptrs(ssub))
            {
              ptr_cnt++;
              if (ssub == ___sWEAK)
                weak_cnt++;
            }
          if (is_concurrent)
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
            }
          else
            {
              base[___STILL_MARK] &= ~___CAST(___WORD, ___STILL_MAJOR_MARK_BIT);
            }
          live_words_still += base[___STILL_LENGTH];
          last = base + ___STILL_LINK;
        }
      base = ___CAST(___WORD*, link);
    }

  if (freed_any)
    {
      ___U8_STORE_RELEASE(&pps->mem.still_retained_overflow_, 1u);
      if (!is_concurrent)
        {
          ___WORD_STORE_RELEASE(
            ___CAST(___VOLATILE ___WORD*, &pps->mem.wb_hot_still_obj_),
            ___FAL);
          pps->mem.still_retained_count_ = 0;
          pps->mem.gc_still_hints_.count = 0;
        }
      ___gc_u32_store_release (&pps->mem.gc_still_hints_.overflow, 1u);
    }

  if (is_concurrent)
    {
      ___WORD_STORE_RELEASE(
        ___CAST(___VOLATILE ___WORD*, &pps->mem.words_mature_still_objs_),
        ___CAST(___WORD, live_words_still));
      ___WORD_STORE_RELEASE(
        ___CAST(___VOLATILE ___WORD*, &pps->mem.still_ptr_count_),
        ptr_cnt);
      ___WORD_STORE_RELEASE(
        ___CAST(___VOLATILE ___WORD*, &pps->mem.still_weak_count_),
        weak_cnt);
      ___U8_STORE_RELEASE(&pps->mem.still_major_bits_clean_, 1);
    }
  else
    {
      pps->mem.words_mature_still_objs_ = live_words_still;
      pps->mem.still_ptr_count_ = ptr_cnt;
      pps->mem.still_weak_count_ = weak_cnt;
      pps->mem.still_major_bits_clean_ = 1;
    }
  if (freed_words_out != 0)
    *freed_words_out = freed_words_still;
}


static void major_sweep_stills_for_ps (___processor_state pps)
{
  major_sweep_stills_for_ps_ex (pps, 0, 0);
}


static inline ___BOOL major_sweep_is_complete (___virtual_machine_state ___vms)
{
  ___WORD lim = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_);
  ___WORD slim = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_still_limit_);
  return (lim > 0 || slim > 0) &&
         ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_done_) >= lim &&
         ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_still_done_) >= slim;
}


/* Sweep mature still_objs_ lists (runs in parallel at Remark; coord proxies parked FFI cores). */
___HIDDEN void major_remark_sweep_stills_parallel
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  major_sweep_stills_for_ps (___ps);
  if (___PROCESSOR_ID(___ps, ___vms) == ___sync_coordinator_id(___vms))
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          major_sweep_stills_for_ps (___PSTATE_FROM_PROCESSOR_ID(k, ___vms));
    }
}


/* Prepare flat snapshot array of snapshotted mature sections (and optional
 * lock-free per-processor mature still sweep queue) for NO-STW concurrent sweep. */
___HIDDEN ___BOOL major_concurrent_sweep_prepare_coord
   ___P((___virtual_machine_state ___vms,
         ___BOOL include_stills),
        (___vms,
         include_stills)
___virtual_machine_state ___vms;
___BOOL include_stills;)
{
  int mature_n = ___vms->mem.nb_msections_mature_;
  ___SIZE_TS count = 0;
  ___SIZE_TS post_snap_words = 0;
  ___msection *sec;
  int rem;
  ___WORD still_lim = 0;

  if (include_stills)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        {
          ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
          if (pps->mem.still_objs_ != 0 || pps->mem.still_major_bits_clean_ == 0)
            {
              still_lim = ___CAST(___WORD, np);
              break;
            }
        }
    }

  if (___vms->mem.the_msections_ == 0 || mature_n <= 0)
    {
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_limit_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_cursor_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_done_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_live_words_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_queued_reclaim_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_dead_secs_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_recycled_dead_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_limit_, still_lim);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_cursor_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_done_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_freed_words_, 0);
      return 1;
    }

  if (___CAST(___SIZE_TS, mature_n) > ___vms->mem.major_sweep_cap_)
    {
      ___SIZE_TS new_cap = (___vms->mem.major_sweep_cap_ == 0) ? 64 : (___vms->mem.major_sweep_cap_ * 2);
      ___msection **arr;
      while (new_cap < ___CAST(___SIZE_TS, mature_n))
        new_cap *= 2;
      arr = ___CAST(___msection**, ___ALLOC_MEM(new_cap * sizeof (___msection*)));
      if (arr == 0)
        return 0;
      if (___vms->mem.major_sweep_secs_ != 0)
        ___FREE_MEM(___vms->mem.major_sweep_secs_);
      ___vms->mem.major_sweep_secs_ = arr;
      ___vms->mem.major_sweep_cap_ = new_cap;
    }

  sec = ___vms->mem.the_msections_->head;
  rem = mature_n;
  while (rem > 0 && sec != 0)
    {
      if (sec->major_mark_epoch == ___vms->mem.major_epoch_)
        {
          ___U8_STORE_RELEASE(&sec->major_sweep_state, 0);
          ___vms->mem.major_sweep_secs_[count++] = sec;
        }
      else
        {
          post_snap_words += sec->mature_words;
        }
      sec = sec->next;
      rem--;
    }

  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_limit_, ___CAST(___WORD, count));
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_cursor_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_live_words_, ___CAST(___WORD, post_snap_words));
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_queued_reclaim_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_dead_secs_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_recycled_dead_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_limit_, still_lim);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_cursor_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_freed_words_, 0);
  return 1;
}


/*
 * Zero-STW CONCURRENT_SWEEP -> IDLE finalization strictly when all snapshotted
 * mature sections have finished sweeping AND zero 100%-dead sections (gc_role==4)
 * require structural unlinking from the_msections_.
 */
___HIDDEN ___BOOL major_async_try_finalize_sweep
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___SIZE_TS total_live_mature = 0;
  ___SIZE_TS queued_reclaim = 0;

  if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_CONCURRENT_SWEEP)
    return 0;
  if (!major_sweep_is_complete (___vms) ||
      ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_sweep_active_) != 0)
    return 0;
  ___SHARED_MEMORY_BARRIER();
  if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_dead_secs_) != 0)
    return 0;

#ifndef ___SINGLE_THREADED_VMS
  if (!___WORD_CAS_ACQ_REL(&___vms->mem.major_hs_lock_, 0, 1))
    return 0;
#else
  if (___vms->mem.major_hs_lock_ != 0)
    return 0;
  ___vms->mem.major_hs_lock_ = 1;
#endif

  if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_CONCURRENT_SWEEP ||
      !major_sweep_is_complete (___vms) ||
      ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_sweep_active_) != 0)
    {
      ___WORD_STORE_RELEASE(&___vms->mem.major_hs_lock_, 0);
      return 0;
    }

  ___SHARED_MEMORY_BARRIER();
  if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_dead_secs_) != 0 ||
      ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_sweep_active_) != 0)
    {
      ___WORD_STORE_RELEASE(&___vms->mem.major_hs_lock_, 0);
      return 0;
    }

  /* Dekker teardown gate: zero both limits and fence BEFORE draining any
   * racing major_sweep_step worker (which increments major_sweep_active_ and
   * fences before reading limit). Because major_sweep_is_complete() is already
   * true with dead_secs == 0, every index was swept and no rollback is needed;
   * waiting until major_sweep_active_ == 0 guarantees zero workers can observe
   * a zeroed cursor against a stale non-zero limit. */
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_limit_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_limit_, 0);
  ___SHARED_MEMORY_BARRIER();
  while (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_sweep_active_) != 0)
    {
#ifndef ___SINGLE_THREADED_VMS
      ___CPU_RELAX();
#else
      break;
#endif
    }

  if (___vms->mem.the_msections_ != 0)
    {
      /* True O(1) Zero-STW finalization: major_sweep_live_words_ holds the exact
       * sum of pre-sweep post-snapshot mature words + swept live words + any
       * Minor GC promotions during CONCURRENT_SWEEP; major_sweep_queued_reclaim_
       * holds exact reclaimable words across gc_role == 2 sections. */
      int satb_floor = gc_policy_satb_min_mature_sections (___vms->mem.l2_sections_);
      ___SIZE_TS max_min_reclaim =
        ___CAST(___SIZE_TS, satb_floor << 2) * ___MSECTION_SIZE;
      total_live_mature = ___CAST(___SIZE_TS,
        ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_live_words_));
      queued_reclaim = ___CAST(___SIZE_TS,
        ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_queued_reclaim_));
      if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.evac_tracked_state_) == 1)
        {
          int tk;
          int ready_cnt = 0;
          for (tk = 0; tk < ___vms->mem.evac_tracked_count_; tk++)
            {
              ___msection *ts = ___vms->mem.evac_tracked_secs_[tk];
              if (ts != 0 && ts->gc_gen == 1 && ___U8_LOAD_ACQUIRE(&ts->gc_role) == 2 &&
                  ___U8_LOAD_ACQUIRE(&ts->evac_tracked) != 0)
                ready_cnt++;
            }
          if (ready_cnt > 0)
            ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.evac_tracked_state_, 2);
          else
            {
              gc_reset_evac_tracked_vmstate_ex (___vms, 0);
              ___GC_SYNC_WB_FLAGS (___ps);
            }
        }
      {
        int cap_secs = gc_policy_heap_cap_sections (
          ___GSTATE->setup_params.max_heap,
          gc_occupied_words_still_load (___vms));
        int total_secs = (___vms->mem.the_msections_ != 0)
                         ? ___vms->mem.the_msections_->nb_sections
                         : ___vms->mem.nb_msections_mature_;
        ___BOOL tracked_ready =
          (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.evac_tracked_state_) == 2);
        ___vms->mem.major_evac_pending_ = gc_policy_should_schedule_major_evac (
          tracked_ready,
          queued_reclaim,
          total_live_mature,
          max_min_reclaim,
          ___vms->mem.nb_msections_mature_,
          ___vms->mem.nb_msections_survivor_,
          total_secs,
          ___GSTATE->setup_params.max_heap,
          cap_secs,
          ___vms->mem.custom_msection_alloc_ != 0,
          ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_cand_hint_overflow_) != 0,
          ___vms->processor_count);
      }
    }

  ___vms->mem.nb_gcs_ = ___vms->mem.nb_gcs_ + 1.0;
  ___vms->mem.occupied_words_mature_movable_ = total_live_mature;
  {
    ___SIZE_TS freed_still = ___CAST(___SIZE_TS,
      ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_still_freed_words_));
    if (freed_still > 0)
      {
        ALLOC_MEM_LOCK();
        {
          ___SIZE_TS cur_still = gc_occupied_words_still_load (___vms);
          ___SIZE_TS dec = (cur_still >= freed_still) ? freed_still : cur_still;
          gc_occupied_words_still_store (___vms, cur_still - dec);
          /* Synchronize heap_size_ under ALLOC_MEM_LOCK so off-STW still frees
           * never fabricate phantom unassigned msections in the_msections. */
          if (___vms->mem.heap_size_ > dec)
            ___vms->mem.heap_size_ -= dec;
        }
        ALLOC_MEM_UNLOCK();
      }
  }
  major_mark_stack_reset (___vms);
  ___WORD_STORE_RELEASE(&___vms->mem.minor_young_words_since_major_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_limit_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_limit_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_freed_words_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_live_words_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_queued_reclaim_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_dead_secs_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_recycled_dead_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_quiescence_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_overflow_, 0);
  ___vms->mem.major_remark_bounces_ = 0;
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_still_bloom_ready_, 0);
  gc_policy_record_major_confirmed_live
    (___vms->mem.occupied_words_mature_movable_,
     gc_occupied_words_still_load (___vms),
     0,
     &___vms->mem.major_confirmed_live_words_,
     &___vms->mem.major_confirmed_still_words_,
     &___vms->mem.major_backoff_anchor_words_,
     &___vms->mem.major_idle_backoff_);
  gc_update_major_trigger_vmstate (___vms);
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_IDLE);
  ___SHARED_MEMORY_BARRIER();
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_cursor_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_cursor_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_lock_, 0);
  return 1;
}


/*
 * Lock-free NO-STW concurrent sweep slice:
 * claims up to `max_sections` unswept mature sections via atomic cursor and
 * completes each 1 MiB section strictly outside safepoints before returning.
 */
___HIDDEN ___BOOL major_sweep_step
   ___P((___processor_state ___ps,
         int max_sections),
        (___ps,
         max_sections)
___processor_state ___ps;
int max_sections;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___WORD limit;
  int swept = 0;

  ___WORD phase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);

  if (phase != ___GC_MAJOR_CONCURRENT_SWEEP &&
      phase != ___GC_MAJOR_SWEEP_FINALIZE)
    return 0;

#ifndef ___SINGLE_THREADED_VMS
  ___GC_ATOMIC_FETCH_ADD_ACQ_REL(&___vms->mem.major_sweep_active_, 1);
#else
  ___GC_ATOMIC_STORE_RELAXED(
    &___vms->mem.major_sweep_active_,
    ___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.major_sweep_active_) + 1);
#endif
  ___SHARED_MEMORY_BARRIER();
  phase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
  if (phase != ___GC_MAJOR_CONCURRENT_SWEEP &&
      phase != ___GC_MAJOR_SWEEP_FINALIZE)
    {
#ifndef ___SINGLE_THREADED_VMS
      ___GC_ATOMIC_FETCH_ADD_ACQ_REL(&___vms->mem.major_sweep_active_, -1);
#else
      ___GC_ATOMIC_STORE_RELAXED(
        &___vms->mem.major_sweep_active_,
        ___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.major_sweep_active_) - 1);
#endif
      return 0;
    }

  limit = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_);
  while (swept < max_sections)
    {
      ___WORD idx =
#ifndef ___SINGLE_THREADED_VMS
        ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_sweep_cursor_, 1);
#else
        ___vms->mem.major_sweep_cursor_++;
#endif
      ___msection *sec;
      if (idx >= limit)
        break;
      sec = ___vms->mem.major_sweep_secs_[idx];
      if (sec != 0 && ___U8_LOAD_ACQUIRE(&sec->major_sweep_state) == 0)
        {
          major_sweep_nm (___vms, sec, phase == ___GC_MAJOR_CONCURRENT_SWEEP);
          if (___U8_LOAD_ACQUIRE(&sec->gc_role) == 4)
            {
#ifndef ___SINGLE_THREADED_VMS
              ___WORD_FETCH_ADD_RELEASE(&___vms->mem.major_sweep_dead_secs_, 1);
#else
              ___vms->mem.major_sweep_dead_secs_++;
#endif
              ___SHARED_MEMORY_BARRIER();
            }
          else if (___U8_LOAD_ACQUIRE(&sec->gc_role) == 2)
            {
              ___SIZE_TS lw = (sec->major_snapshot_words > 0)
                              ? sec->major_snapshot_words
                              : sec->mature_words;
              gc_record_evac_cand_vmstate (___vms, sec);
              if (___MSECTION_SIZE > lw)
                {
                  ___SIZE_TS rec = ___MSECTION_SIZE - lw;
#ifndef ___SINGLE_THREADED_VMS
                  ___WORD_FETCH_ADD_RELEASE(&___vms->mem.major_sweep_queued_reclaim_,
                                            ___CAST(___WORD, rec));
#else
                  ___vms->mem.major_sweep_queued_reclaim_ += ___CAST(___WORD, rec);
#endif
                }
            }
#ifndef ___SINGLE_THREADED_VMS
          ___WORD_FETCH_ADD_RELEASE(&___vms->mem.major_sweep_live_words_,
                                    ___CAST(___WORD, sec->major_snapshot_words));
          ___WORD_FETCH_ADD_RELEASE(&___vms->mem.major_sweep_done_, 1);
#else
          ___vms->mem.major_sweep_live_words_ += ___CAST(___WORD, sec->major_snapshot_words);
          ___vms->mem.major_sweep_done_++;
#endif
        }
      swept++;
    }

  {
    ___WORD slim = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_still_limit_);
    while (swept < max_sections && slim > 0)
      {
        ___WORD sidx =
#ifndef ___SINGLE_THREADED_VMS
          ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_sweep_still_cursor_, 1);
#else
          ___vms->mem.major_sweep_still_cursor_++;
#endif
        ___SIZE_TS freed_w = 0;
        if (sidx >= slim)
          break;
        {
          ___processor_state pps =
            ___PSTATE_FROM_PROCESSOR_ID(___CAST(int, sidx), ___vms);
          if (pps->mem.still_objs_ != 0 ||
              ___U8_LOAD_ACQUIRE(&pps->mem.still_major_bits_clean_) == 0)
            major_sweep_stills_for_ps_ex (pps, phase == ___GC_MAJOR_CONCURRENT_SWEEP, &freed_w);
          else
            ___U8_STORE_RELEASE(&pps->mem.still_major_bits_clean_, 1);
        }
        if (freed_w > 0)
          {
#ifndef ___SINGLE_THREADED_VMS
            ___WORD_FETCH_ADD_RELEASE(&___vms->mem.major_sweep_still_freed_words_,
                                      ___CAST(___WORD, freed_w));
#else
            ___vms->mem.major_sweep_still_freed_words_ += ___CAST(___WORD, freed_w);
#endif
          }
#ifndef ___SINGLE_THREADED_VMS
        ___WORD_FETCH_ADD_RELEASE(&___vms->mem.major_sweep_still_done_, 1);
#else
        ___vms->mem.major_sweep_still_done_++;
#endif
        swept++;
      }
  }

  ___SHARED_MEMORY_BARRIER();
#ifndef ___SINGLE_THREADED_VMS
  ___GC_ATOMIC_FETCH_ADD_ACQ_REL(&___vms->mem.major_sweep_active_, -1);
#else
  ___GC_ATOMIC_STORE_RELAXED(
    &___vms->mem.major_sweep_active_,
    ___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.major_sweep_active_) - 1);
#endif

  if (swept > 0 &&
      ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_SWEEP &&
      major_sweep_is_complete (___vms))
    (void)major_async_try_finalize_sweep (___ps);

  return swept > 0;
}


/*
 * Idle-core cooperative concurrent GC hook (invoked right before an idle SMP
 * processor commits to futex sleep in ___vm_work_park_wait_if_unchanged).
 */
___BOOL ___gc_idle_cooperative_step
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___WORD phase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);

  if (phase >= ___GC_MAJOR_IM_SYNC1)
    {
      ___gc_poll_async_major_handshake (___ps, 1);
      return 0;
    }

  if (phase == ___GC_MAJOR_CONCURRENT_MARK)
    {
      /* Only wake an idle helper when poppable stack items or local items exist,
       * and return 1 strictly when work was scanned so idle cores sleep via futex
       * instead of spinning on major_mark_lock_ while a sibling scans. */
      if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_stack_len_atomic_) > 0 ||
          ___WORD_LOAD_ACQUIRE(&___vms->mem.major_giant_pending_) > 0 ||
          ___ps->mem.major_mark_local_idx_ > 0)
        return (major_mark_step (___ps, ___GC_MAJOR_CONCURRENT_BUDGET << 1) > 0);
    }
  else if (phase == ___GC_MAJOR_CONCURRENT_SWEEP)
    {
      ___WORD lim = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_);
      ___WORD slim = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_still_limit_);
      if (lim > 0 || slim > 0)
        {
          if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_cursor_) < lim ||
              ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_still_cursor_) < slim)
            return major_sweep_step (___ps, 2);
          if (major_sweep_is_complete (___vms))
            (void)major_async_try_finalize_sweep (___ps);
        }
    }

  return 0;
}


/*
 * STW Remark Phase C (parallel): finishes any remaining unswept snapshotted
 * mature sections (used by synchronous Full Immix GC or overdue fallback).
 */
___HIDDEN void major_remark_phase_c_parallel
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

  if (___vms->mem.the_msections_ != 0 && active_n > 0 && active_rank >= 0)
    {
      sec = ___vms->mem.the_msections_->head;
      for (sec_idx = 0; sec_idx < mature_n && sec != 0; sec_idx++, sec = sec->next)
        {
          if ((sec_idx % active_n) != active_rank)
            continue;
          if (sec->major_mark_epoch != ___vms->mem.major_epoch_)
            continue;
          if (___U8_LOAD_ACQUIRE(&sec->major_sweep_state) == 2)
            continue;

          major_sweep_nm (___vms, sec, 0);
        }
    }

  major_remark_sweep_stills_parallel (___PSPNC);
}


/* Forward declaration for synchronous Full Immix GC. */
___HIDDEN void major_remark_phase_d_coord
   ___P((___virtual_machine_state ___vms), ());


/*
 * Synchronous Parallel Full Non-Moving Immix GC (___GC_MODE_FULL_IMMIX):
 * reclaims dead mature sections, weak tables, wills, and mature stills in-place
 * without requiring a 2x semispace copy reserve for mature space.
 */
___HIDDEN void major_sync_full_immix_collect
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int is_coord = (___PROCESSOR_ID(___ps, ___vms) == ___sync_coordinator_id(___vms));

  if (is_coord)
    {
      ___vms->mem.major_stw_single_worker_ = (___sync_active_count (___vms) <= 1) ? 1u : 0u;
      major_initial_mark_begin (___vms);
    }
  BARRIER();

  major_initial_mark_clear_parallel (___PSPNC);
  BARRIER();

  major_initial_mark_seed_static_dirty_parallel (___PSPNC);
  BARRIER();

  if (is_coord)
    ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_CONCURRENT_MARK);
  BARRIER();

  /* Parallel STW mark drain across all active processors until quiescence reaches 0. */
  while (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) > 0 ||
         ___ps->mem.major_mark_local_idx_ > 0)
    {
      if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_stack_len_atomic_) > 0 ||
          ___WORD_LOAD_ACQUIRE(&___vms->mem.major_giant_pending_) > 0 ||
          ___ps->mem.major_mark_local_idx_ > 0)
        (void)major_mark_step_ex (___ps, ___GC_MAJOR_CONCURRENT_BUDGET << 5, 0);
      else
        {
          ___CPU_RELAX();
        }
    }
  BARRIER();

  major_remark_phase_a_parallel (___PSP 0);
  BARRIER();

  if (is_coord)
    major_remark_phase_b_coord (___PSPNC);
  BARRIER();
  major_remark_clear_weak_parallel (___PSPNC);
  BARRIER();
  major_remark_phase_c_parallel (___PSPNC);
  BARRIER();

  if (is_coord)
    {
      major_remark_phase_d_coord (___vms);
      ___vms->mem.major_stw_single_worker_ = 0u;
    }
  BARRIER();
}


/*
 * STW Remark Phase D (coordinator): O(M) unlink of 100%-dead mature sections,
 * update exact live mature word count, return to IDLE, and refresh trigger.
 */
___HIDDEN void major_remark_phase_d_coord
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___SIZE_TS total_live_mature = 0;
  ___SIZE_TS queued_reclaim = 0;
  int dead_unlinked = 0;

  if (___vms->mem.the_msections_ != 0)
    {
      ___msection *s = ___vms->mem.the_msections_->head;
      int rem = ___vms->mem.nb_msections_mature_;
      while (rem > 0 && s != 0)
        {
          ___msection *next = s->next;
          if (___U8_LOAD_ACQUIRE(&s->gc_role) == 4)
            {
              gc_immix_unlink_dead_mature_section (___vms, s);
              dead_unlinked++;
            }
          else
            {
              if (s->major_mark_epoch == ___vms->mem.major_epoch_)
                total_live_mature += s->major_snapshot_words;
              else
                total_live_mature += s->mature_words;
              /* Retain exact swept live words on gc_role==2 queued-evac sections
               * so MINOR_EVAC subtracts exact live words instead of full span. */
              if (___U8_LOAD_ACQUIRE(&s->gc_role) == 2)
                {
                  ___SIZE_TS lw = (s->major_snapshot_words > 0)
                                  ? s->major_snapshot_words
                                  : s->mature_words;
                  gc_record_evac_cand_vmstate (___vms, s);
                  if (___MSECTION_SIZE > lw)
                    queued_reclaim += (___MSECTION_SIZE - lw);
                }
              else
                s->major_snapshot_words = 0;
            }
          s = next;
          rem--;
        }
      gc_refresh_young_head (___vms);
    }

  ___vms->mem.occupied_words_mature_movable_ = total_live_mature;
  if (dead_unlinked > 0)
    gc_compact_weak_sec_hints_vmstate (___vms);
  {
    int l2_secs = (___vms->mem.l2_sections_ > 0) ? ___vms->mem.l2_sections_ : 1;
    int satb_floor = gc_policy_satb_min_mature_sections (l2_secs);
    if (dead_unlinked >= (satb_floor << 2) &&
        (___vms->mem.nb_msections_mature_ <= l2_secs ||
         dead_unlinked >= ___vms->mem.nb_msections_mature_ * 3))
      ___vms->mem.major_sweep_collapsed_ = 1;
  }
  /* Promote tracked EVAC cohort from TRACKING(1) -> READY(2) once sweep completes
   * cleanly and at least one tracked section remains sparse (gc_role == 2). */
  if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.evac_tracked_state_) == 1)
    {
      int tk;
      int ready_cnt = 0;
      for (tk = 0; tk < ___vms->mem.evac_tracked_count_; tk++)
        {
          ___msection *ts = ___vms->mem.evac_tracked_secs_[tk];
          if (ts != 0 && ts->gc_gen == 1 && ___U8_LOAD_ACQUIRE(&ts->gc_role) == 2 &&
              ___U8_LOAD_ACQUIRE(&ts->evac_tracked) != 0)
            ready_cnt++;
        }
      if (ready_cnt > 0)
        ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.evac_tracked_state_, 2);
      else
        gc_reset_evac_tracked_vmstate (___vms);
    }
  {
    int cap_secs = gc_policy_heap_cap_sections (
      ___GSTATE->setup_params.max_heap,
      gc_occupied_words_still_load (___vms));
    int total_secs = (___vms->mem.the_msections_ != 0)
                     ? ___vms->mem.the_msections_->nb_sections
                     : ___vms->mem.nb_msections_mature_;
    ___BOOL tracked_ready =
      (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.evac_tracked_state_) == 2);
    ___vms->mem.major_evac_pending_ = gc_policy_should_schedule_major_evac (
      tracked_ready,
      queued_reclaim,
      total_live_mature,
      0,
      ___vms->mem.nb_msections_mature_,
      ___vms->mem.nb_msections_survivor_,
      total_secs,
      ___GSTATE->setup_params.max_heap,
      cap_secs,
      ___vms->mem.custom_msection_alloc_ != 0,
      ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_cand_hint_overflow_) != 0,
      ___vms->processor_count);
  }
  ___vms->mem.nb_msections_assigned_ =
    ___vms->mem.nb_msections_mature_ +
    ___vms->mem.nb_msections_survivor_ +
    ___vms->mem.nb_msections_stacks_;
  major_mark_stack_reset (___vms);
  ___WORD_STORE_RELEASE(&___vms->mem.minor_young_words_since_major_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_limit_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_cursor_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_limit_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_cursor_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_freed_words_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_live_words_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_queued_reclaim_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_dead_secs_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_recycled_dead_, 0);
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_sweep_active_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_quiescence_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_overflow_, 0);
  ___vms->mem.major_remark_bounces_ = 0;
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_still_bloom_ready_, 0);
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_IDLE);
  gc_refresh_occupied_words_still_vmstate (___vms);
  gc_policy_record_major_confirmed_live
    (___vms->mem.occupied_words_mature_movable_,
     gc_occupied_words_still_load (___vms),
     0,
     &___vms->mem.major_confirmed_live_words_,
     &___vms->mem.major_confirmed_still_words_,
     &___vms->mem.major_backoff_anchor_words_,
     &___vms->mem.major_idle_backoff_);
  gc_update_major_trigger_vmstate (___vms);
}


/* Abort any active concurrent SATB major cycle when a Full GC takes over. */
___HIDDEN void major_abort_on_full_gc_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int np = ___vms->processor_count;
  int p;

  if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IDLE)
    return;

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      ps->mem.satb_active_ = 0;
      ___GC_SYNC_WB_FLAGS (ps);
      ___WORD_STORE_RELEASE(&ps->mem.satb_idx_, 0);
      ___WORD_STORE_RELEASE(&ps->mem.satb_overflow_, 0);
      ps->mem.satb_seen_epoch_ = 0;
      ___WORD_STORE_RELEASE(&ps->mem.snap_still_head_, 0);
      ps->mem.major_mark_local_idx_ = 0;
      ___WORD_STORE_RELEASE(&ps->mem.major_hs_ack_, 0);
      ps->mem.major_hs_need_regs_ = 0;
      ps->mem.still_major_bits_clean_ = 0;
    }

  major_mark_stack_reset (___vms);
  ___WORD_STORE_RELEASE(&___vms->mem.minor_young_words_since_major_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_limit_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_cursor_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_limit_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_cursor_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_still_freed_words_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_live_words_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_queued_reclaim_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_dead_secs_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_recycled_dead_, 0);
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_sweep_active_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_quiescence_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_overflow_, 0);
  ___vms->mem.major_remark_bounces_ = 0;
  ___vms->mem.major_evac_pending_ = 0;
  gc_reset_evac_cand_hints_vmstate (___vms);
  gc_reset_evac_tracked_vmstate (___vms);
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_lock_, 0);
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_hs_target_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_saw_prev_young_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_rm1_ready_, 0);
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_still_bloom_ready_, 0);
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_IDLE);
}

/*---------------------------------------------------------------------------*/

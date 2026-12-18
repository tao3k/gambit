/*---------------------------------------------------------------------------*/

/*
 * Parallel non-moving Immix line/hole sweep, NO-STW concurrent sweep,
 * synchronous Full Immix GC, and Minor-GC piggyback state machine.
 */

/* Non-moving Immix sweep of a single snapshotted mature section. */
___HIDDEN void major_sweep_nm
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
  ___SIZE_TS live_words = gc_immix_coalesce_and_find_hole (sec);
  ___SIZE_TS sec_cap = gc_section_cap_words (sec);
  ___SIZE_TS hole_words = 0;
  unsigned char hi;

  for (hi = 0; hi < sec->major_hole_count; hi++)
    if (sec->major_hole_ends[hi] > sec->major_hole_starts[hi])
      hole_words += (sec->major_hole_ends[hi] - sec->major_hole_starts[hi]);

  sec->major_snapshot_words = live_words;

  if (live_words == 0)
    {
      sec->gc_role = 4; /* 100% dead: unlink in Phase D */
    }
  else if ((live_words * 4 < sec->mature_words) ||
           (live_words * 2 < sec->mature_words && sec->major_hole_count == 0) ||
           (live_words * 3 < sec_cap && (live_words + hole_words) * 4 < sec_cap * 3))
    {
      /* Fragmented or sparse mature section: mark for STW evacuation. */
      sec->gc_role = 2;
      sec->major_hole_count = 0;
      sec->major_hole_start = 0;
      sec->major_hole_end = 0;
    }
  else
    {
      sec->gc_role = 1;
    }
  ___U8_STORE_RELEASE(&sec->major_sweep_state, 2);
}


static void major_sweep_stills_for_ps (___processor_state pps)
{
  ___WORD *last = &pps->mem.still_objs_;
  ___WORD *base = ___CAST(___WORD*, *last);
  ___SIZE_TS live_words_still = 0;

  while (base != 0)
    {
      ___WORD link = base[___STILL_LINK];
      ___WORD refcnt =
#ifndef ___SINGLE_THREADED_VMS
        ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &base[___STILL_REFCOUNT]));
#else
        base[___STILL_REFCOUNT];
#endif
      if ((base[___STILL_MARK] & ___STILL_MAJOR_MARK_BIT) == 0 && refcnt == 0)
        {
          ___WORD head = base[___STILL_BODY - 1];
          if (___HD_SUBTYPE(head) == ___sFOREIGN)
            ___release_foreign
              (___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY, ___tSUBTYPED));
          free_mem_aligned_heap (base);
        }
      else
        {
          base[___STILL_MARK] &= ~___CAST(___WORD, ___STILL_MAJOR_MARK_BIT);
          live_words_still += base[___STILL_LENGTH];
          *last = ___CAST(___WORD, base);
          last = base + ___STILL_LINK;
        }
      base = ___CAST(___WORD*, link);
    }

  *last = 0;
  pps->mem.words_still_objs_ = live_words_still;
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


/* Prepare flat snapshot array of snapshotted mature sections for lock-free
 * NO-STW concurrent sweep (returns 1 if concurrent sweep array is ready). */
___HIDDEN ___BOOL major_concurrent_sweep_prepare_coord
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int mature_n = ___vms->mem.nb_msections_mature_;
  ___SIZE_TS count = 0;
  ___msection *sec;
  int rem;

  if (___vms->mem.the_msections_ == 0 || mature_n <= 0)
    {
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_limit_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_cursor_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_done_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_live_words_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_dead_secs_, 0);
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
          sec->major_sweep_state = 0;
          ___vms->mem.major_sweep_secs_[count++] = sec;
        }
      sec = sec->next;
      rem--;
    }

  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_limit_, ___CAST(___WORD, count));
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_cursor_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_live_words_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_dead_secs_, 0);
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
  ___msection *s;
  int rem;

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_CONCURRENT_SWEEP)
    return 0;
  {
    ___WORD lim = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_);
    if (lim <= 0 ||
        ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_done_) < lim ||
        ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_active_) != 0)
      return 0;
  }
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

  {
    ___WORD lim = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_);
    if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_CONCURRENT_SWEEP ||
        lim <= 0 ||
        ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_done_) < lim ||
        ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_active_) != 0)
      {
        ___WORD_STORE_RELEASE(&___vms->mem.major_hs_lock_, 0);
        return 0;
      }
  }

  ___SHARED_MEMORY_BARRIER();
  if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_dead_secs_) != 0 ||
      ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_active_) != 0)
    {
      ___WORD_STORE_RELEASE(&___vms->mem.major_hs_lock_, 0);
      return 0;
    }

  if (___vms->mem.the_msections_ != 0)
    {
      s = ___vms->mem.the_msections_->head;
      rem = ___vms->mem.nb_msections_mature_;
      while (rem > 0 && s != 0)
        {
          if (s->gc_role == 4)
            {
              ___WORD_STORE_RELEASE(&___vms->mem.major_hs_lock_, 0);
              return 0;
            }
          s = s->next;
          rem--;
        }

      ___SIZE_TS queued_reclaim = 0;
      s = ___vms->mem.the_msections_->head;
      rem = ___vms->mem.nb_msections_mature_;
      while (rem > 0 && s != 0)
        {
          if (s->major_mark_epoch == ___vms->mem.major_epoch_)
            total_live_mature += s->major_snapshot_words;
          else
            total_live_mature += s->mature_words;
          if (s->gc_role == 2)
            {
              ___SIZE_TS lw = (s->major_snapshot_words > 0)
                              ? s->major_snapshot_words
                              : s->mature_words;
              if (___MSECTION_SIZE > lw)
                queued_reclaim += (___MSECTION_SIZE - lw);
            }
          else
            s->major_snapshot_words = 0;
          s = s->next;
          rem--;
        }
      {
        ___SIZE_TS min_reclaim =
          (___GSTATE->setup_params.max_heap != 0)
          ? 1u
          : (total_live_mature >> 3);
        ___SIZE_TS max_min_reclaim = ___CAST(___SIZE_TS, 32) * ___MSECTION_SIZE;
        if (min_reclaim > max_min_reclaim)
          min_reclaim = max_min_reclaim;
        ___vms->mem.major_evac_pending_ =
          (queued_reclaim > 0 && queued_reclaim >= min_reclaim) ? 1 : 0;
      }
    }

  ___vms->mem.occupied_words_mature_movable_ = total_live_mature;
  ___vms->mem.major_mark_stack_len_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_stack_len_atomic_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.minor_young_words_since_major_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_limit_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_live_words_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_dead_secs_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_quiescence_, 0);
  ___vms->mem.major_remark_bounces_ = 0;
  gc_update_major_trigger_vmstate (___vms);
  ___WORD_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_IDLE);
  ___SHARED_MEMORY_BARRIER();
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_cursor_, 0);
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

  ___WORD phase = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_);

  if (phase != ___GC_MAJOR_CONCURRENT_SWEEP &&
      phase != ___GC_MAJOR_SWEEP_FINALIZE)
    return 0;

#ifndef ___SINGLE_THREADED_VMS
  ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_sweep_active_, 1);
#else
  ___vms->mem.major_sweep_active_++;
#endif
  ___SHARED_MEMORY_BARRIER();
  phase = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_);
  if (phase != ___GC_MAJOR_CONCURRENT_SWEEP &&
      phase != ___GC_MAJOR_SWEEP_FINALIZE)
    {
#ifndef ___SINGLE_THREADED_VMS
      ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_sweep_active_, -1);
#else
      ___vms->mem.major_sweep_active_--;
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
      if (sec != 0 && sec->major_sweep_state == 0)
        {
          major_sweep_nm (sec);
          if (sec->gc_role == 4)
            {
#ifndef ___SINGLE_THREADED_VMS
              ___WORD_FETCH_ADD_RELEASE(&___vms->mem.major_sweep_dead_secs_, 1);
#else
              ___vms->mem.major_sweep_dead_secs_++;
#endif
              ___SHARED_MEMORY_BARRIER();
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

  ___SHARED_MEMORY_BARRIER();
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_sweep_active_, -1);
#else
  ___vms->mem.major_sweep_active_--;
#endif

  {
    ___WORD lim = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_);
    if (swept > 0 && lim > 0 &&
        ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_SWEEP &&
        ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_done_) >= lim)
      (void)major_async_try_finalize_sweep (___ps);
  }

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
  ___WORD phase = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_);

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
          ___ps->mem.major_mark_local_idx_ > 0)
        return (major_mark_step (___ps, ___GC_MAJOR_CONCURRENT_BUDGET << 1) > 0);
    }
  else if (phase == ___GC_MAJOR_CONCURRENT_SWEEP)
    {
      ___WORD lim = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_);
      if (lim > 0)
        {
          if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_cursor_) < lim)
            return major_sweep_step (___ps, 2);
          if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_done_) >= lim)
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
          if (sec->major_sweep_state == 2)
            continue;

          major_sweep_nm (sec);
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
    major_initial_mark_begin (___vms);
  BARRIER();

  major_initial_mark_clear_parallel (___PSPNC);
  BARRIER();

  major_initial_mark_seed_static_dirty_parallel (___PSPNC);
  BARRIER();

  if (is_coord)
    ___WORD_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_CONCURRENT_MARK);
  BARRIER();

  /* Parallel STW mark drain across all active processors until quiescence reaches 0. */
  while (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) > 0 ||
         ___ps->mem.major_mark_local_idx_ > 0)
    {
      if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_stack_len_atomic_) > 0 ||
          ___ps->mem.major_mark_local_idx_ > 0)
        (void)major_mark_step_ex (___ps, ___GC_MAJOR_CONCURRENT_BUDGET << 5, 0);
      else
        ___CPU_RELAX();
    }
  BARRIER();

  major_remark_phase_a_parallel (___PSP 0);
  BARRIER();

  if (is_coord)
    major_remark_phase_b_coord (___PSPNC);
  BARRIER();

  major_remark_phase_c_parallel (___PSPNC);
  BARRIER();

  if (is_coord)
    major_remark_phase_d_coord (___vms);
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

  if (___vms->mem.the_msections_ != 0)
    {
      ___msection *s = ___vms->mem.the_msections_->head;
      int rem = ___vms->mem.nb_msections_mature_;
      while (rem > 0 && s != 0)
        {
          ___msection *next = s->next;
          if (s->gc_role == 4)
            {
              gc_immix_unlink_dead_mature_section (___vms, s);
            }
          else
            {
              if (s->major_mark_epoch == ___vms->mem.major_epoch_)
                total_live_mature += s->major_snapshot_words;
              else
                total_live_mature += s->mature_words;
              /* Retain exact swept live words on gc_role==2 queued-evac sections
               * so MINOR_EVAC subtracts exact live words instead of full span. */
              if (s->gc_role == 2)
                {
                  ___SIZE_TS lw = (s->major_snapshot_words > 0)
                                  ? s->major_snapshot_words
                                  : s->mature_words;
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
  {
    ___SIZE_TS min_reclaim =
      (___GSTATE->setup_params.max_heap != 0)
      ? 1u
      : (total_live_mature >> 3);
    ___vms->mem.major_evac_pending_ =
      (queued_reclaim > 0 && queued_reclaim >= min_reclaim) ? 1 : 0;
  }
  ___vms->mem.nb_msections_assigned_ =
    ___vms->mem.nb_msections_mature_ +
    ___vms->mem.nb_msections_survivor_ +
    ___vms->mem.nb_msections_stacks_;
  ___vms->mem.major_mark_stack_len_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_stack_len_atomic_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.minor_young_words_since_major_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_limit_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_cursor_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_live_words_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_dead_secs_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_active_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_quiescence_, 0);
  ___vms->mem.major_remark_bounces_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_IDLE);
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

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IDLE)
    return;

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      ps->mem.satb_active_ = 0;
      ___GC_SYNC_WB_FLAGS (ps);
      ___WORD_STORE_RELEASE(&ps->mem.satb_idx_, 0);
      ___WORD_STORE_RELEASE(&ps->mem.satb_overflow_, 0);
      ps->mem.satb_seen_epoch_ = 0;
      ps->mem.major_mark_local_idx_ = 0;
      ___WORD_STORE_RELEASE(&ps->mem.major_hs_ack_, 0);
      ps->mem.major_hs_need_regs_ = 0;
    }

  ___vms->mem.major_mark_stack_len_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_stack_len_atomic_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.minor_young_words_since_major_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_limit_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_cursor_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_live_words_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_dead_secs_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_active_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_quiescence_, 0);
  ___vms->mem.major_remark_bounces_ = 0;
  ___vms->mem.major_evac_pending_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_lock_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_target_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_saw_prev_young_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_rm1_ready_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_IDLE);
}


/*
 * Piggyback concurrent SATB Initial Mark, STW Remark -> NO-STW Concurrent
 * Sweep, or Synchronous Full Non-Moving Immix GC onto Minor GC end.
 */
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

  /* Dynamic coordinator alone decides any phase transition BEFORE the entry
   * BARRIER so every active processor executes identical lockstep BARRIERs. */
  if (is_coord)
    {
      ___WORD cur = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_);
      if (cur == ___GC_MAJOR_IDLE)
        {
          ___BOOL start_major = 0;
          if (___vms->mem.nb_msections_mature_ > 0 && ___vms->mem.the_msections_ != 0)
            {
              int young_secs = ___vms->mem.the_msections_->nb_sections
                - ___vms->mem.nb_msections_mature_
                - ___vms->mem.nb_msections_survivor_
                - ___vms->mem.nb_msections_stacks_;
              if (young_secs > 0)
                ___WORD_STORE_RELEASE(
                  &___vms->mem.minor_young_words_since_major_,
                  ___WORD_LOAD_RELAXED(&___vms->mem.minor_young_words_since_major_) +
                  ___CAST(___WORD, ___CAST(___SIZE_TS, young_secs) * (___MSECTION_SIZE >> 1)));
            }
          if (___vms->mem.major_trigger_mature_sections_ > 0 &&
              ___vms->mem.nb_msections_mature_ >= ___vms->mem.major_trigger_mature_sections_)
            {
              start_major = 1;
            }
          else if (___vms->mem.nb_msections_mature_ > 0 &&
                   ___vms->mem.occupied_words_mature_movable_ > 0)
            {
              ___BOOL has_wills = 0;
              int wp;
              int wnp = ___vms->processor_count;
              for (wp = 0; wp < wnp; wp++)
                if (___UNTAG(___PSTATE_FROM_PROCESSOR_ID(wp, ___vms)->mem.nonexecutable_wills_) != 0)
                  {
                    has_wills = 1;
                    break;
                  }
              {
                ___BOOL has_still_pressure =
                  (___vms->mem.occupied_words_still_ >= (___MSECTION_SIZE >> 1));
                ___BOOL has_pacing_work =
                  has_wills ||
                  has_still_pressure ||
                  (___vms->mem.nb_msections_mature_ >= 4 &&
                   ___vms->mem.occupied_words_mature_movable_ >= (___CAST(___SIZE_TS, 4) * ___MSECTION_SIZE)) ||
                  (___vms->mem.nb_msections_mature_ >= 8);
                if (has_pacing_work)
                  {
                    ___SIZE_TS total_mature_words =
                      ___vms->mem.occupied_words_mature_movable_ +
                      ___vms->mem.occupied_words_still_;
                    ___SIZE_TS pacing_thresh = total_mature_words << 2;
                    ___SIZE_TS min_pacing =
                      (has_wills || has_still_pressure)
                      ? (___CAST(___SIZE_TS, 8) * ___MSECTION_SIZE)
                      : (___CAST(___SIZE_TS, 16) * ___MSECTION_SIZE);
                    if (pacing_thresh < min_pacing)
                      pacing_thresh = min_pacing;
                    if (___CAST(___SIZE_TS, ___WORD_LOAD_RELAXED(&___vms->mem.minor_young_words_since_major_))
                        >= pacing_thresh)
                      start_major = 1;
                  }
              }
            }
          if (start_major && ___vms->mem.major_evac_pending_ != 0)
            start_major = 0;
          if (start_major)
            major_initial_mark_begin (___vms);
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
              ___WORD_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_REMARK);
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
              ___GC_SYNC_WB_FLAGS (ps);
              ps->mem.satb_seen_epoch_ = 0;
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
            ___WORD_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_REMARK);
        }
      else if (cur == ___GC_MAJOR_CONCURRENT_SWEEP)
        {
          ___BOOL sweep_done =
            (___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_done_) >=
             ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_));
          int trig = ___vms->mem.major_trigger_mature_sections_;
          int margin = (trig >> 2) > 8 ? (trig >> 2) : 8;
          ___BOOL overdue =
            (trig > 0 && ___vms->mem.nb_msections_mature_ >= trig + margin);
          if (sweep_done || overdue)
            ___WORD_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_SWEEP_FINALIZE);
        }
    }

  BARRIER();

  phase = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_);

  if (phase == ___GC_MAJOR_INITIAL_MARK)
    {
      major_initial_mark_clear_parallel (___PSPNC);
      BARRIER();

      major_initial_mark_seed_static_dirty_parallel (___PSPNC);
      major_scan_survivor_sections_parallel (___PSPNC);
      BARRIER();

      if (is_coord)
        ___WORD_STORE_RELEASE(&___vms->mem.major_phase_,
                              ___GC_MAJOR_CONCURRENT_MARK);
      BARRIER();
    }
  else if (phase == ___GC_MAJOR_IM_SYNC1 || phase == ___GC_MAJOR_IM_SYNC2)
    {
      /* Bitmaps and Dual Bloom pre-filters were already initialized in IM_SYNC1;
       * idempotently finish root + survivor seeding and enter CONCURRENT_MARK. */
      major_initial_mark_seed_static_dirty_parallel (___PSPNC);
      major_scan_survivor_sections_parallel (___PSPNC);
      BARRIER();

      if (is_coord)
        ___WORD_STORE_RELEASE(&___vms->mem.major_phase_,
                              ___GC_MAJOR_CONCURRENT_MARK);
      BARRIER();
    }
  else if (phase == ___GC_MAJOR_RM_SYNC2)
    {
      ___BOOL off_stw_sweep = 0;
      if (is_coord)
        {
          if (major_concurrent_sweep_prepare_coord (___vms) &&
              ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_) > 0)
            ___WORD_STORE_RELEASE(&___vms->mem.major_phase_,
                                  ___GC_MAJOR_CONCURRENT_SWEEP);
        }
      BARRIER();

      off_stw_sweep =
        (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_SWEEP);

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
       * sections/survivors. Seed those small post-snapshot sections now in STW so
       * CONCURRENT_MARK traces their entire mature subgraph off-STW! */
      if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_hs_saw_prev_young_) != 0)
        {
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
      ___BOOL overdue =
        (trig > 0 && ___vms->mem.nb_msections_mature_ >= trig + margin);
      unsigned int drain_budget =
        (___vms->processor_count <= 1 || overdue || ___vms->mem.major_remark_bounces_ >= 2)
        ? 0u
        : 512u;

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
              ___WORD_STORE_RELEASE(&___vms->mem.major_phase_,
                                    ___GC_MAJOR_CONCURRENT_MARK);
            }
          else
            {
              major_remark_phase_b_coord (___PSPNC);
              if (major_concurrent_sweep_prepare_coord (___vms) &&
                  ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_) > 0)
                ___WORD_STORE_RELEASE(&___vms->mem.major_phase_,
                                      ___GC_MAJOR_CONCURRENT_SWEEP);
            }
        }
      BARRIER();

      {
        ___WORD post_phase = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_);
        if (post_phase == ___GC_MAJOR_CONCURRENT_MARK)
          {
            /* Bounced back to off-STW CONCURRENT_MARK: all cores exit in lockstep. */
          }
        else if (post_phase == ___GC_MAJOR_CONCURRENT_SWEEP)
          {
            /* Release mutators into NO-STW CONCURRENT_SWEEP after parallel still sweep! */
            major_remark_sweep_stills_parallel (___PSPNC);
            BARRIER();
          }
        else
          {
            /* Zero snapshotted sections or OOM fallback: finish inline cleanly. */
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
       * any straggling unswept sections in parallel, then coordinator runs Phase D. */
      major_sweep_step (___ps, ___CAST(int, ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_limit_)));
      BARRIER();

      if (is_coord)
        major_remark_phase_d_coord (___vms);
      BARRIER();
    }
}

/*---------------------------------------------------------------------------*/

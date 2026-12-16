/*---------------------------------------------------------------------------*/

/*
 * Concurrent Yuasa SATB STW Remark (4-barrier drain, overflow recovery,
 * mature wills, atomic weak-table clearing, and parallel Immix sweep).
 */

/* Drain all pending mark work on the VM mark stack during STW Remark. */
___HIDDEN void major_stw_drain_mark_stack
   ___P((___virtual_machine_state ___vms,
         ___processor_state ___ps),
        (___vms,
         ___ps)
___virtual_machine_state ___vms;
___processor_state ___ps;)
{
  ___SCMOBJ work[64];

  for (;;)
    {
      unsigned int n;
      unsigned int i;

      while (___ps->mem.major_mark_local_idx_ > 0)
        {
          ___SCMOBJ obj =
            ___ps->mem.major_mark_local_buf_[--___ps->mem.major_mark_local_idx_];
          major_scan_obj (___vms, ___ps, obj, 0);
        }

      n = major_mark_stack_pop_batch (___vms, work, 64);
      if (n == 0)
        break;

      for (i = 0; i < n; i++)
        major_scan_obj (___vms, ___ps, work[i], 0);
    }
}


/* True iff `obj` is a snapshotted mature object that remained unmarked at Remark. */
___HIDDEN ___BOOL major_obj_is_dead
   ___P((___virtual_machine_state ___vms,
         ___SCMOBJ obj),
        (___vms,
         obj)
___virtual_machine_state ___vms;
___SCMOBJ obj;)
{
  ___WORD *body;
  ___WORD *hdr_ptr;
  ___msection *sec;

  if (!___MEM_ALLOCATED(obj))
    return 0;

  body = ___BODY0(obj);
  hdr_ptr = body - 1;
  sec = gc_radix_lookup_msection (___vms, hdr_ptr);

  if (sec != 0)
    {
      ___WORD *half_base;
      ___SIZE_TS off;

      if (sec->gc_gen != 1 || sec->major_mark_epoch != ___vms->mem.major_epoch_)
        return 0;

      half_base = sec->base + sec->active_offset;
      if (hdr_ptr < half_base)
        return 0;

      off = ___CAST(___SIZE_TS, hdr_ptr - half_base);
      if (off >= sec->major_snapshot_words)
        return 0;

      return !gc_major_mark_bit_test (sec, off);
    }

  {
    ___WORD head = *hdr_ptr;
    if (___HD_TYP(head) == ___STILL)
      {
        ___WORD *base = body - ___STILL_BODY;
        if ((base[___STILL_MARK] & 3) == ___STILL_YOUNG_CLEAN)
          return 0;
        return (base[___STILL_MARK] & ___STILL_MAJOR_MARK_BIT) == 0;
      }
  }

  return 0;
}


/* Atomically clear dead weak entries from one live GC hash table before sweep. */
___HIDDEN void major_clear_weak_table_body
   ___P((___virtual_machine_state ___vms,
         ___WORD *body,
         ___SIZE_TS words),
        (___vms,
         body,
         words)
___virtual_machine_state ___vms;
___WORD *body;
___SIZE_TS words;)
{
  int flags = ___INT(body[___GCHASHTABLE_FLAGS]);
  ___BOOL weak_k =
    ((flags & (___GCHASHTABLE_FLAG_WEAK_KEYS | ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS)) ==
     (___GCHASHTABLE_FLAG_WEAK_KEYS | ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS));
  ___BOOL weak_v = ((flags & ___GCHASHTABLE_FLAG_WEAK_VALS) != 0);
  int i;

  if (!weak_k && !weak_v)
    return;

  for (i = ___CAST(int, words) - 2; i >= ___GCHASHTABLE_KEY0; i -= 2)
    {
      ___WORD key = body[i];
      ___WORD val = body[i + 1];
      ___BOOL dead = 0;

      if (key == ___UNUSED || key == ___DELETED)
        continue;

      if (weak_k && major_obj_is_dead (___vms, key))
        dead = 1;
      else if (weak_v && major_obj_is_dead (___vms, val))
        dead = 1;

      if (dead)
        {
          body[i] = ___DELETED;
          body[i + 1] = ___UNUSED;
          body[___GCHASHTABLE_COUNT] =
            ___FIXSUB(body[___GCHASHTABLE_COUNT], ___FIX(1));
          flags |= ___GCHASHTABLE_FLAG_ENTRY_DELETED;
        }
    }

  body[___GCHASHTABLE_FLAGS] = ___FIX(flags);
}


/*
 * STW Remark Phase A (parallel): flush SATB & local mark buffers, re-seed all
 * live roots and post-snapshot mature sections/stills, and drain mark stack.
 */
___HIDDEN void major_remark_phase_a_parallel
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int np = ___vms->processor_count;
  int id = ___PROCESSOR_ID(___ps, ___vms);
  int mature_n = ___vms->mem.nb_msections_mature_;
  ___msection *sec;
  int sec_idx;

  /* 1. Drain own SATB buffer by marking every captured snapshotted target. */
  {
    unsigned int i;
    unsigned int n = ___ps->mem.satb_idx_;
    ___ps->mem.satb_idx_ = 0;
    for (i = 0; i < n; i++)
      major_mark_obj (___vms, ___ps, ___ps->mem.satb_buf_[i]);
  }

  /* 2. Re-seed current roots (catches any post-snapshot stack/global edges). */
  major_initial_mark_seed_static_dirty_parallel (___PSPNC);

  /* 3. Scan post-snapshot mature sections (allocated black after Initial Mark)
   *    so any references stored into them pointing to snapshotted objects survive. */
  if (___vms->mem.the_msections_ != 0)
    {
      sec = ___vms->mem.the_msections_->head;
      for (sec_idx = 0; sec_idx < mature_n && sec != 0; sec_idx++, sec = sec->next)
        {
          if ((sec_idx % np) != id)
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

  /* 4. Scan externally-refcounted or newly-promoted black mature stills. */
  {
    ___WORD *base = ___CAST(___WORD*, ___ps->mem.still_objs_);
    while (base != 0)
      {
        if ((base[___STILL_MARK] & ___STILL_MAJOR_MARK_BIT) != 0 &&
            ___subtype_has_scmobj_ptrs(___HD_SUBTYPE(base[___STILL_HEADER])))
          major_scan_obj (___vms, ___ps,
                          ___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY, ___tSUBTYPED),
                          0);
        base = ___CAST(___WORD*, base[___STILL_LINK]);
      }
  }

  /* 5. Parallel drain of the shared VM mark stack. */
  major_stw_drain_mark_stack (___vms, ___ps);
}


/*
 * STW Remark Phase B (coordinator): recover from any SATB buffer overflow,
 * finalize mature wills, disarm SATB, and atomically clear all live weak
 * hash tables STRICTLY BEFORE non-moving sweep begins in Phase C.
 */
___HIDDEN void major_remark_phase_b_coord
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int np = ___vms->processor_count;
  int p;
  ___BOOL any_overflow = 0;

  /* Drain any residual mark items pushed at the end of parallel Phase A. */
  major_stw_drain_mark_stack (___vms, ___ps);

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      if (___WORD_LOAD_ACQUIRE(&ps->mem.satb_overflow_) != 0)
        {
          any_overflow = 1;
          ___WORD_STORE_RELEASE(&ps->mem.satb_overflow_, 0);
        }
    }

  /* Complete overflow recovery: scan all marked mature objects to fixpoint. */
  if (any_overflow && ___vms->mem.the_msections_ != 0)
    {
      ___msection *sec = ___vms->mem.the_msections_->head;
      int rem = ___vms->mem.nb_msections_mature_;
      while (rem > 0 && sec != 0)
        {
          if (sec->major_mark_epoch == ___vms->mem.major_epoch_)
            {
              ___WORD *half_base = sec->base + sec->active_offset;
              ___SIZE_TS off = 0;
              ___SIZE_TS limit = sec->major_snapshot_words;
              while (off < limit)
                {
                  ___WORD head = half_base[off];
                  ___SIZE_TS words;
                  if (___TESTTYPE(head, ___FORW))
                    {
                      off++;
                      continue;
                    }
                  words = ___HD_WORDS(head);
                  if (gc_major_mark_bit_test (sec, off) &&
                      ___subtype_has_scmobj_ptrs(___HD_SUBTYPE(head)))
                    major_scan_obj (___vms, ___ps,
                                    ___TAG(half_base + off + 1 - ___REFERENCE_TO_BODY,
                                           ___tSUBTYPED),
                                    0);
                  off += 1 + words;
                }
            }
          sec = sec->next;
          rem--;
        }
      major_stw_drain_mark_stack (___vms, ___ps);
    }

  /* Two-pass mature will processing (matching Gambit's determine_will_executability
   * + process_wills):
   *   Pass 1: classify every non-executable will strictly against strong reachability
   *           without marking any will/action first, moving dead-testator wills to
   *           executable_wills_.
   *   Pass 2: mark all executable and remaining non-executable wills (will, action,
   *           and testator) and drain transitively before weak-table clearing & sweep. */
  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      ___WORD *tail_nonexec = &ps->mem.nonexecutable_wills_;
      ___WORD curr = *tail_nonexec;

      while (___UNTAG(curr) != 0)
        {
          ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(curr));
          ___WORD *wb = ___BODY0_AS(will, ___tSUBTYPED);
          ___WORD next = wb[___WILL_NEXT];
          ___WORD testator = wb[___WILL_TESTATOR];

          if (___MEM_ALLOCATED(testator) && major_obj_is_dead (___vms, testator))
            {
              /* Unlink from nonexecutable_wills_ and prepend to executable_wills_. */
              *tail_nonexec = ___TAG(___UNTAG(next), 0);
              wb[___WILL_NEXT] = ps->mem.executable_wills_ | ___EXECUTABLE_WILL;
              ps->mem.executable_wills_ = ___TAG(___SUBTYPED_TO_START(will), ___EXECUTABLE_WILL);
            }
          else
            {
              tail_nonexec = &wb[___WILL_NEXT];
            }
          curr = next;
        }
    }

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      ___WORD curr = ps->mem.executable_wills_;
      while (___UNTAG(curr) != 0)
        {
          ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(curr));
          ___WORD *wb = ___BODY0_AS(will, ___tSUBTYPED);
          major_mark_obj (___vms, ___ps, will);
          major_mark_obj (___vms, ___ps, wb[___WILL_ACTION]);
          major_mark_obj (___vms, ___ps, wb[___WILL_TESTATOR]);
          curr = wb[___WILL_NEXT];
        }

      curr = ps->mem.nonexecutable_wills_;
      while (___UNTAG(curr) != 0)
        {
          ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(curr));
          ___WORD *wb = ___BODY0_AS(will, ___tSUBTYPED);
          major_mark_obj (___vms, ___ps, will);
          major_mark_obj (___vms, ___ps, wb[___WILL_ACTION]);
          major_mark_obj (___vms, ___ps, wb[___WILL_TESTATOR]);
          curr = wb[___WILL_NEXT];
        }
    }

  major_stw_drain_mark_stack (___vms, ___ps);

  /* Disarm SATB on all processors and invalidate epoch-keyed SATB seen caches. */
  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      ps->mem.satb_active_ = 0;
      ps->mem.satb_seen_epoch_ = 0;
    }

  /* Atomically clear all live weak GC hash tables STRICTLY BEFORE sweep.
   * Only mature sections flagged ___GC_SEC_HAS_WEAK are walked (O(weak_sections)). */
  if (___vms->mem.the_msections_ != 0)
    {
      ___msection *sec = ___vms->mem.the_msections_->head;
      int rem = ___vms->mem.nb_msections_mature_;
      while (rem > 0 && sec != 0)
        {
          if ((sec->gc_flags & ___GC_SEC_HAS_WEAK) != 0)
            {
              ___BOOL snapshotted = (sec->major_mark_epoch == ___vms->mem.major_epoch_);
              ___WORD *half_base = sec->base + sec->active_offset;
              ___SIZE_TS limit = snapshotted ? sec->major_snapshot_words : sec->mature_words;
              ___SIZE_TS off = 0;

              while (off < limit)
                {
                  ___WORD head = half_base[off];
                  ___SIZE_TS words;
                  if (___TESTTYPE(head, ___FORW))
                    {
                      off++;
                      continue;
                    }
                  words = ___HD_WORDS(head);
                  if (___HD_SUBTYPE(head) == ___sWEAK &&
                      words != ___WILL_SIZE &&
                      (!snapshotted || gc_major_mark_bit_test (sec, off)))
                    major_clear_weak_table_body (___vms, half_base + off + 1, words);
                  off += 1 + words;
                }
            }
          sec = sec->next;
          rem--;
        }
    }

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      ___WORD *base = ___CAST(___WORD*, ps->mem.still_objs_);
      while (base != 0)
        {
          if ((base[___STILL_MARK] & ___STILL_MAJOR_MARK_BIT) != 0)
            {
              ___WORD head = base[___STILL_HEADER];
              ___SIZE_TS words = ___HD_WORDS(head);
              if (___HD_SUBTYPE(head) == ___sWEAK && words != ___WILL_SIZE)
                major_clear_weak_table_body (___vms, base + ___STILL_BODY, words);
            }
          base = ___CAST(___WORD*, base[___STILL_LINK]);
        }
    }
}


/* Non-moving Immix sweep of a single snapshotted mature section. */
___HIDDEN void major_sweep_nm
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
  ___SIZE_TS live_words = gc_immix_coalesce_and_find_hole (sec);
  sec->major_snapshot_words = live_words;

  if (live_words == 0)
    {
      sec->gc_role = 4; /* 100% dead: unlink in Phase D */
    }
  else if ((live_words * 4 < sec->mature_words) ||
           (live_words * 2 < sec->mature_words && sec->major_hole_count == 0))
    {
      /* Fragmented mature section: mark for opportunistic STW evacuation. */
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


/* Sweep a processor's own mature still_objs_ list (runs in parallel at Remark). */
___HIDDEN void major_remark_sweep_stills_parallel
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___WORD *last = &___ps->mem.still_objs_;
  ___WORD *base = ___CAST(___WORD*, *last);
  ___SIZE_TS live_words_still = 0;

  while (base != 0)
    {
      ___WORD link = base[___STILL_LINK];
      if ((base[___STILL_MARK] & ___STILL_MAJOR_MARK_BIT) == 0)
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
  ___ps->mem.words_still_objs_ = live_words_still;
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
      ___vms->mem.major_sweep_limit_ = 0;
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_cursor_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_done_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_live_words_, 0);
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

  ___vms->mem.major_sweep_limit_ = ___CAST(___WORD, count);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_cursor_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_live_words_, 0);
  return 1;
}


/*
 * Lock-free NO-STW concurrent sweep slice (VCGC ISMM '98 / OCaml 5 ICFP '20):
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

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_CONCURRENT_SWEEP &&
      ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_SWEEP_FINALIZE)
    return 0;

  limit = ___vms->mem.major_sweep_limit_;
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
      if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_cursor_) < ___vms->mem.major_sweep_limit_)
        return major_sweep_step (___ps, 2);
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
  int np = ___vms->processor_count;
  int id = ___PROCESSOR_ID(___ps, ___vms);
  int mature_n = ___vms->mem.nb_msections_mature_;
  ___msection *sec;
  int sec_idx;

  if (___vms->mem.the_msections_ != 0)
    {
      sec = ___vms->mem.the_msections_->head;
      for (sec_idx = 0; sec_idx < mature_n && sec != 0; sec_idx++, sec = sec->next)
        {
          if ((sec_idx % np) != id)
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
  int id = ___PROCESSOR_ID(___ps, ___vms);

  if (id == 0)
    major_initial_mark_begin (___vms);
  BARRIER();

  major_initial_mark_clear_parallel (___PSPNC);
  BARRIER();

  major_initial_mark_seed_static_dirty_parallel (___PSPNC);
  BARRIER();

  if (id == 0)
    ___WORD_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_CONCURRENT_MARK);
  BARRIER();

  /* Parallel mark drain across all np processors until single-word quiescence reaches 0. */
  while (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) > 0 ||
         ___ps->mem.major_mark_local_idx_ > 0)
    {
      if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_stack_len_atomic_) > 0 ||
          ___ps->mem.major_mark_local_idx_ > 0)
        (void)major_mark_step (___ps, ___GC_MAJOR_CONCURRENT_BUDGET << 2);
      else
        ___CPU_RELAX();
    }
  BARRIER();

  major_remark_phase_a_parallel (___PSPNC);
  BARRIER();

  if (id == 0)
    major_remark_phase_b_coord (___PSPNC);
  BARRIER();

  major_remark_phase_c_parallel (___PSPNC);
  BARRIER();

  if (id == 0)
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
              if (s->gc_role != 2)
                s->major_snapshot_words = 0;
            }
          s = next;
          rem--;
        }
      gc_refresh_young_head (___vms);
    }

  ___vms->mem.occupied_words_mature_movable_ = total_live_mature;
  ___vms->mem.nb_msections_assigned_ =
    ___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_stacks_;
  ___vms->mem.major_mark_stack_len_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_stack_len_atomic_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.minor_young_words_since_major_, 0);
  ___vms->mem.major_sweep_limit_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_cursor_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_live_words_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_quiescence_, 0);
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
      ps->mem.satb_idx_ = 0;
      ___WORD_STORE_RELEASE(&ps->mem.satb_overflow_, 0);
      ps->mem.satb_seen_epoch_ = 0;
      ps->mem.major_mark_local_idx_ = 0;
    }

  ___vms->mem.major_mark_stack_len_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_stack_len_atomic_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.minor_young_words_since_major_, 0);
  ___vms->mem.major_sweep_limit_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_cursor_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_done_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_live_words_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_quiescence_, 0);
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
  int id = ___PROCESSOR_ID(___ps, ___vms);
  ___WORD phase;

  if (___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX)
    {
      major_sync_full_immix_collect (___PSPNC);
      return;
    }

  /* Coordinator P0 alone decides any phase transition BEFORE the entry BARRIER
   * so every processor observes the identical phase and executes identical
   * lockstep BARRIER() sequences. */
  if (id == 0)
    {
      ___WORD cur = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_);
      if (cur == ___GC_MAJOR_IDLE)
        {
          ___BOOL start_major = 0;
          if (___vms->mem.nb_msections_mature_ > 0 && ___vms->mem.the_msections_ != 0)
            {
              int young_secs = ___vms->mem.the_msections_->nb_sections
                - ___vms->mem.nb_msections_mature_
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
              ___SIZE_TS total_mature_words =
                ___vms->mem.occupied_words_mature_movable_ +
                ___vms->mem.occupied_words_still_;
              ___SIZE_TS pacing_thresh = total_mature_words << 2;
              ___SIZE_TS min_pacing = ___CAST(___SIZE_TS, 8) * ___MSECTION_SIZE;
              if (pacing_thresh < min_pacing)
                pacing_thresh = min_pacing;
              if (___CAST(___SIZE_TS, ___WORD_LOAD_RELAXED(&___vms->mem.minor_young_words_since_major_))
                  >= pacing_thresh)
                start_major = 1;
            }
          if (start_major)
            major_initial_mark_begin (___vms);
        }
      else if (cur == ___GC_MAJOR_CONCURRENT_MARK)
        {
          ___BOOL stack_empty =
            (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) == 0);
          ___BOOL overdue =
            (___vms->mem.major_trigger_mature_sections_ > 0 &&
             ___vms->mem.nb_msections_mature_ >=
               (___vms->mem.major_trigger_mature_sections_ +
                (___vms->mem.major_trigger_mature_sections_ >> 1)));
          if (stack_empty || overdue)
            ___WORD_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_REMARK);
        }
      else if (cur == ___GC_MAJOR_CONCURRENT_SWEEP)
        {
          ___BOOL sweep_done =
            (___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_done_) >= ___vms->mem.major_sweep_limit_);
          ___BOOL overdue =
            (___vms->mem.major_trigger_mature_sections_ > 0 &&
             ___vms->mem.nb_msections_mature_ >=
               (___vms->mem.major_trigger_mature_sections_ +
                (___vms->mem.major_trigger_mature_sections_ >> 1)));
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
      BARRIER();

      if (id == 0)
        ___WORD_STORE_RELEASE(&___vms->mem.major_phase_,
                              ___GC_MAJOR_CONCURRENT_MARK);
      BARRIER();
    }
  else if (phase == ___GC_MAJOR_REMARK)
    {
      ___BOOL off_stw_sweep = 0;

      major_remark_phase_a_parallel (___PSPNC);
      BARRIER();

      if (id == 0)
        {
          major_remark_phase_b_coord (___PSPNC);
          if (major_concurrent_sweep_prepare_coord (___vms) &&
              ___vms->mem.major_sweep_limit_ > 0)
            ___WORD_STORE_RELEASE(&___vms->mem.major_phase_,
                                  ___GC_MAJOR_CONCURRENT_SWEEP);
        }
      BARRIER();

      off_stw_sweep =
        (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_SWEEP);

      if (off_stw_sweep)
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

          if (id == 0)
            major_remark_phase_d_coord (___vms);
          BARRIER();
        }
    }
  else if (phase == ___GC_MAJOR_SWEEP_FINALIZE)
    {
      /* Lockstep unconditional BARRIER sequence across all processors: finish
       * any straggling unswept sections in parallel, then P0 runs Phase D. */
      major_sweep_step (___ps, ___CAST(int, ___vms->mem.major_sweep_limit_));
      BARRIER();

      if (id == 0)
        major_remark_phase_d_coord (___vms);
      BARRIER();
    }
}

/*---------------------------------------------------------------------------*/

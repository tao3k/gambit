/*---------------------------------------------------------------------------*/

/*
 * Concurrent Yuasa SATB STW Remark (4-barrier drain, overflow recovery,
 * mature wills, atomic weak-table clearing, and parallel Immix sweep).
 */

/* Bounded or full mark-stack drain during STW Remark. When max_objs > 0, stops
 * after scanning max_objs items and flushes remaining local items back to the
 * shared VM mark stack so quiescence reflects remaining work accurately. */
___HIDDEN void major_stw_drain_mark_stack_bounded
   ___P((___virtual_machine_state ___vms,
         ___processor_state ___ps,
         unsigned int max_objs),
        (___vms,
         ___ps,
         max_objs)
___virtual_machine_state ___vms;
___processor_state ___ps;
unsigned int max_objs;)
{
  ___SCMOBJ work[64];
  unsigned int scanned = 0;

  for (;;)
    {
      unsigned int n;
      unsigned int i;
      unsigned int want = 64;

      while (___ps->mem.major_mark_local_idx_ > 0)
        {
          ___SCMOBJ obj;
          if (max_objs > 0 && scanned >= max_objs)
            {
              major_flush_local_mark_buf (___ps);
              return;
            }
          obj = ___ps->mem.major_mark_local_buf_[--___ps->mem.major_mark_local_idx_];
          major_scan_obj (___vms, ___ps, obj, 0);
          scanned++;
        }

      if (max_objs > 0 && scanned >= max_objs)
        return;

      if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_giant_pending_) > 0 &&
          ___WORD_LOAD_RELAXED(&___vms->mem.major_mark_stack_len_atomic_) <
            ___CAST(___WORD, ___GC_MARK_SEG_CAP << 4) &&
          major_giant_scan_one_chunk (___vms, ___ps, 0))
        {
          scanned += 256u;
          continue;
        }

      if (max_objs > 0)
        {
          if (scanned >= max_objs)
            return;
          if (max_objs - scanned < want)
            want = max_objs - scanned;
        }

      n = major_mark_stack_pop_batch (___vms, work, want);
      if (n == 0)
        {
          if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_giant_pending_) > 0)
            {
              if (major_giant_scan_one_chunk (___vms, ___ps, 0))
                {
                  scanned += 256u;
                  continue;
                }
              if (max_objs == 0)
                {
                  ___CPU_RELAX();
                  continue;
                }
            }
          break;
        }

      for (i = 0; i < n; i++)
        {
          major_scan_obj (___vms, ___ps, work[i], 0);
          scanned++;
        }
    }
}


/* Drain all pending mark work on the VM mark stack during STW Remark. */
___HIDDEN void major_stw_drain_mark_stack
   ___P((___virtual_machine_state ___vms,
         ___processor_state ___ps),
        (___vms,
         ___ps)
___virtual_machine_state ___vms;
___processor_state ___ps;)
{
  major_stw_drain_mark_stack_bounded (___vms, ___ps, 0);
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
 * Parallel linear scan of live Survivor sections (gc_gen == 2, ___MOVABLE0)
 * as Major GC roots during STW Initial Mark and STW Remark so every Mature
 * (___MOVABLE1) and Still target reachable from Survivor stays live.
 */
___HIDDEN void major_scan_survivor_sections_parallel
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int id = ___PROCESSOR_ID(___ps, ___vms);
  int active_n = ___sync_active_count(___vms);
  int active_rank = ___sync_active_rank(___vms, id);
  int surv_n = ___vms->mem.nb_msections_survivor_;
  ___msection *sec;
  int sec_idx;

  if (___vms->mem.the_msections_ == 0 ||
      surv_n <= 0 ||
      ___vms->mem.survivor_head_ == 0 ||
      active_n <= 0 ||
      active_rank < 0)
    return;

  sec = ___vms->mem.survivor_head_;
  for (sec_idx = 0; sec_idx < surv_n && sec != 0; sec_idx++, sec = sec->next)
    {
      if ((sec_idx % active_n) != active_rank)
        continue;
      if (sec->gc_gen != 2 || sec->mature_words == 0)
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

  major_flush_local_mark_buf (___ps);
}


/*
 * Scan post-snapshot promoted mature stills (`still_objs_ .. snap_still_head_`),
 * stills newly pinned via `___still_obj_refcount_inc` (`0 -> MAJOR_MARK_BIT`),
 * deferred raw-stack continuation stills, or all marked stills on SATB overflow.
 * Already-marked snapshotted stills were pushed to the mark stack on first mark
 * and are skipped in O(1) without rescanning large mature still vectors in STW.
 */
static void major_remark_scan_stills_for_ps
   ___P((___virtual_machine_state ___vms,
         ___processor_state dst_ps,
         ___processor_state src_ps,
         ___BOOL any_overflow),
        (___vms,
         dst_ps,
         src_ps,
         any_overflow)
___virtual_machine_state ___vms;
___processor_state dst_ps;
___processor_state src_ps;
___BOOL any_overflow;)
{
  ___WORD *base;
  ___WORD snap_head;
  ___BOOL in_post_snap = 1;
  ___BOOL saw_stack_cont;

  if (src_ps->mem.still_ptr_count_ == 0)
    return;

  saw_stack_cont =
    (___WORD_LOAD_ACQUIRE(&___vms->mem.major_saw_stack_cont_) != 0);
  snap_head = ___WORD_LOAD_ACQUIRE(&src_ps->mem.snap_still_head_);
  base = ___CAST(___WORD*, src_ps->mem.still_objs_);
  while (base != 0)
    {
      ___WORD refcnt;
      ___VOLATILE ___WORD *mp;
      ___WORD cur;
      ___BOOL newly_marked = 0;

      if (___CAST(___WORD, base) == snap_head)
        in_post_snap = 0;

      refcnt =
#ifndef ___SINGLE_THREADED_VMS
        ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &base[___STILL_REFCOUNT]));
#else
        base[___STILL_REFCOUNT];
#endif
      mp = ___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]);
      cur = ___WORD_LOAD_ACQUIRE(mp);
      if (refcnt > 0 && (cur & ___STILL_MAJOR_MARK_BIT) == 0)
        {
          newly_marked =
            ((___WORD_FETCH_OR_RELEASE(mp, ___STILL_MAJOR_MARK_BIT) &
              ___STILL_MAJOR_MARK_BIT) == 0);
          cur |= ___STILL_MAJOR_MARK_BIT;
        }
      if ((cur & ___STILL_MAJOR_MARK_BIT) != 0)
        {
          int ssub = ___HD_SUBTYPE(base[___STILL_HEADER]);
          if (___subtype_has_scmobj_ptrs(ssub) &&
              (in_post_snap || newly_marked || any_overflow ||
               (saw_stack_cont && ssub == ___sCONTINUATION)))
            major_scan_obj (___vms, dst_ps,
                            ___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY,
                                   ___tSUBTYPED),
                            0);
        }
      base = ___CAST(___WORD*, base[___STILL_LINK]);
    }
}


/*
 * STW Remark Phase A (parallel): flush SATB & local mark buffers, re-seed all
 * live roots and post-snapshot mature sections/stills, and drain mark stack
 * up to `drain_budget` items per processor (0 = full drain).
 */
___HIDDEN void major_remark_phase_a_parallel
   ___P((___PSD
         unsigned int drain_budget),
        (___PSV
         drain_budget)
___PSDKR
unsigned int drain_budget;)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int id = ___PROCESSOR_ID(___ps, ___vms);
  int is_coord = (id == ___sync_coordinator_id(___vms));
  int active_n = ___sync_active_count(___vms);
  int active_rank = ___sync_active_rank(___vms, id);
  int mature_n = ___vms->mem.nb_msections_mature_;
  ___msection *sec;
  int sec_idx;

  /* 1. Drain own SATB buffer (and parked FFI processors' SATB buffers on coord). */
  {
    ___WORD i;
    ___WORD n = ___WORD_LOAD_ACQUIRE(&___ps->mem.satb_idx_);
    ___WORD_STORE_RELEASE(&___ps->mem.satb_idx_, 0);
    for (i = 0; i < n; i++)
      major_mark_obj (___vms, ___ps, ___ps->mem.satb_buf_[i]);
  }
  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          {
            ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
            ___WORD i;
            ___WORD n = ___WORD_LOAD_ACQUIRE(&pps->mem.satb_idx_);
            ___WORD_STORE_RELEASE(&pps->mem.satb_idx_, 0);
            for (i = 0; i < n; i++)
              major_mark_obj (___vms, ___ps, pps->mem.satb_buf_[i]);
          }
    }

  /* 2. Re-seed current roots (catches any post-snapshot stack/global edges). */
  major_initial_mark_seed_static_dirty_parallel (___PSPNC);

  /* 3. Scan post-snapshot mature sections (allocated black after Initial Mark)
   *    in O(post_snapshot) via post_snap_sec_hints_[] when non-overflowed,
   *    falling back to full mature-prefix walk on overflow. */
  if (___vms->mem.the_msections_ != 0 && active_n > 0 && active_rank >= 0)
    {
      int ok;
      int onp = ___vms->processor_count;
      ___WORD ps_cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.post_snap_sec_hint_count_);
      ___BOOL use_ps_hints =
        (___WORD_LOAD_ACQUIRE(&___vms->mem.post_snap_sec_hint_overflow_) == 0) &&
        (ps_cnt <= ___GC_POST_SNAP_HINT_CAP);
      ___BOOL rescan_all_post_snap =
        (___WORD_LOAD_ACQUIRE(&___vms->mem.major_saw_stack_cont_) != 0);
      if (!rescan_all_post_snap)
        for (ok = 0; ok < onp; ok++)
          if (___WORD_LOAD_ACQUIRE(&___PSTATE_FROM_PROCESSOR_ID(ok, ___vms)->mem.satb_overflow_) != 0)
            {
              rescan_all_post_snap = 1;
              break;
            }
      if (use_ps_hints)
        {
          ___WORD k;
          for (k = ___CAST(___WORD, active_rank); k < ps_cnt; k += ___CAST(___WORD, active_n))
            {
              sec = ___vms->mem.post_snap_sec_hints_[k];
              if (sec == 0 || sec->gc_gen != 1 ||
                  sec->major_mark_epoch == ___vms->mem.major_epoch_ ||
                  (!rescan_all_post_snap &&
                   (___GC_SEC_FLAGS_LOAD(sec) & ___GC_SEC_POST_SNAP_SCANNED) != 0))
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
                if (!rescan_all_post_snap)
                  ___GC_SEC_FLAGS_SET(sec, ___GC_SEC_POST_SNAP_SCANNED);
              }
            }
        }
      else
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

      /* 3b. If concurrent mark deferred any raw-stack ___sCONTINUATION chains,
       *     trace their stack frames now under STW (100% DRF-0 and sound). */
      if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_saw_stack_cont_) != 0)
        {
          sec = ___vms->mem.the_msections_->head;
          for (sec_idx = 0; sec_idx < mature_n && sec != 0; sec_idx++, sec = sec->next)
            {
              if ((sec_idx % active_n) != active_rank)
                continue;
              if (sec->major_mark_epoch != ___vms->mem.major_epoch_)
                continue;
              {
                ___WORD *p = sec->base + sec->active_offset;
                ___WORD *end = p + sec->major_snapshot_words;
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
                    if (___HD_SUBTYPE(head) == ___sCONTINUATION)
                      {
                        ___WORD cf = p[1 + ___CONTINUATION_FRAME];
                        if (___MEM_ALLOCATED(cf))
                          major_mark_obj (___vms, ___ps, cf);
                        else if (___FIXNUMP(cf) && cf != ___END_OF_CONT_MARKER)
                          major_scan_captured_stack_chain_stw (___vms, ___ps, cf);
                      }
                    p += 1 + words;
                  }
              }
            }
        }
    }

  /* 3b. Scan live Survivor sections (gc_gen == 2) as Major roots. */
  major_scan_survivor_sections_parallel (___PSPNC);

  /* 4. Mark and scan post-snapshot or newly-pinned mature stills; 4b. parallel
   *    SATB overflow recovery across active cores (with O(1) leaf-section skip). */
  {
    int k;
    int np = ___vms->processor_count;
    ___BOOL any_overflow = 0;
    for (k = 0; k < np; k++)
      if (___WORD_LOAD_ACQUIRE(&___PSTATE_FROM_PROCESSOR_ID(k, ___vms)->mem.satb_overflow_) != 0)
        {
          any_overflow = 1;
          break;
        }

    major_remark_scan_stills_for_ps (___vms, ___ps, ___ps, any_overflow);
    if (is_coord)
      {
        for (k = 0; k < np; k++)
          if (!___sync_processor_active(___vms, k))
            major_remark_scan_stills_for_ps (___vms, ___ps,
                                             ___PSTATE_FROM_PROCESSOR_ID(k, ___vms),
                                             any_overflow);
      }

    if (any_overflow)
      {
        if (___vms->mem.the_msections_ != 0 && active_n > 0 && active_rank >= 0)
          {
            sec = ___vms->mem.the_msections_->head;
            for (sec_idx = 0; sec_idx < mature_n && sec != 0; sec_idx++, sec = sec->next)
              {
                if ((sec_idx % active_n) != active_rank)
                  continue;
                if (sec->major_mark_epoch == ___vms->mem.major_epoch_ &&
                    (___GC_SEC_FLAGS_LOAD(sec) & ___GC_SEC_HAS_PTRS) != 0)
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
              }
          }
        drain_budget = 0u; /* Complete full parallel drain before clearing satb_overflow_. */
      }
  }

  /* 5. Parallel drain of the shared VM mark stack (bounded or full). */
  major_stw_drain_mark_stack_bounded (___vms, ___ps, drain_budget);
  if (___ps->mem.major_mark_local_idx_ > 0)
    major_flush_local_mark_buf (___ps);
}


/*
 * STW Remark Phase B (coordinator): clear recovered SATB overflow flags,
 * finalize mature wills, and disarm SATB STRICTLY BEFORE parallel weak-table
 * clearing and non-moving sweep.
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

  /* Drain any residual mark items pushed at the end of parallel Phase A. */
  major_stw_drain_mark_stack (___vms, ___ps);

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      if (___WORD_LOAD_ACQUIRE(&ps->mem.satb_overflow_) != 0)
        ___WORD_STORE_RELEASE(&ps->mem.satb_overflow_, 0);
    }

  /* Two-pass mature will processing (matching Gambit's determine_will_executability
   * + process_wills):
   *   Pass 1: classify every non-executable will strictly against strong reachability
   *           without marking any will/action first, moving dead-testator wills to
   *           executable_wills_.
   *   Pass 2: mark all executable and remaining non-executable wills (will, action,
   *           and testator) and drain transitively before weak-table clearing & sweep. */
  /* Fast O(1) check: skip two-pass will scan and second drain when no wills exist. */
  {
    ___BOOL any_wills = 0;
    for (p = 0; p < np; p++)
      {
        ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
        if (___UNTAG(ps->mem.nonexecutable_wills_) != 0 ||
            ___UNTAG(ps->mem.executable_wills_) != 0)
          {
            any_wills = 1;
            break;
          }
      }

    if (any_wills)
      {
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
      }
  }

  /* Disarm SATB on all processors and invalidate epoch-keyed SATB seen caches. */
  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      ps->mem.satb_active_ = 0;
      ___GC_SYNC_WB_FLAGS (ps);
      ps->mem.satb_seen_epoch_ = 0;
      ___WORD_STORE_RELEASE(&ps->mem.snap_still_head_, 0);
    }
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_overflow_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_saw_stack_cont_, 0);
}


static void major_clear_weak_stills_for_ps
   ___P((___virtual_machine_state ___vms,
         ___processor_state pps),
        (___vms,
         pps)
___virtual_machine_state ___vms;
___processor_state pps;)
{
  ___WORD *base;
  if (pps->mem.still_weak_count_ == 0)
    return;
  base = ___CAST(___WORD*, pps->mem.still_objs_);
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


/*
 * STW Remark Phase B2 (parallel): atomically clear all live weak GC hash tables
 * across active processors STRICTLY BEFORE non-moving sweep or mutator exit.
 * Mature sections flagged ___GC_SEC_HAS_WEAK are partitioned by
 * `sec_idx % active_n == active_rank`; each active core clears its own
 * `still_objs_` list and the coordinator proxies parked FFI/enclave cores.
 */
___HIDDEN void major_remark_clear_weak_parallel
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int id = ___PROCESSOR_ID(___ps, ___vms);
  int active_n = ___sync_active_count(___vms);
  int active_rank = ___sync_active_rank(___vms, id);

  if (___vms->mem.the_msections_ != 0 && active_n > 0 && active_rank >= 0)
    {
      ___WORD wk_cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.weak_sec_hint_count_);
      ___BOOL use_wk_hints =
        (___WORD_LOAD_ACQUIRE(&___vms->mem.weak_sec_hint_overflow_) == 0) &&
        (wk_cnt <= ___GC_WEAK_SEC_HINT_CAP);
      if (use_wk_hints)
        {
          ___WORD k;
          for (k = ___CAST(___WORD, active_rank); k < wk_cnt; k += ___CAST(___WORD, active_n))
            {
              ___msection *sec = ___vms->mem.weak_sec_hints_[k];
              if (sec != 0 && sec->gc_gen == 1 && (___GC_SEC_FLAGS_LOAD(sec) & ___GC_SEC_HAS_WEAK) != 0)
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
            }
        }
      else
        {
          ___msection *sec = ___vms->mem.the_msections_->head;
          int rem = ___vms->mem.nb_msections_mature_;
          int sec_idx = 0;
          while (sec_idx < rem && sec != 0)
            {
              if ((sec_idx % active_n) == active_rank &&
                  (___GC_SEC_FLAGS_LOAD(sec) & ___GC_SEC_HAS_WEAK) != 0)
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
              sec_idx++;
            }
        }
    }

  major_clear_weak_stills_for_ps (___vms, ___ps);
  if (id == ___sync_coordinator_id(___vms))
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          major_clear_weak_stills_for_ps (___vms, ___PSTATE_FROM_PROCESSOR_ID(k, ___vms));
    }
}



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


/* Read-only stack root seeding outside STW using live flushed src_ps->fp. */
___HIDDEN void major_hs_seed_continuation
   ___P((___virtual_machine_state ___vms,
         ___processor_state dst_ps,
         ___processor_state src_ps),
        (___vms,
         dst_ps,
         src_ps)
___virtual_machine_state ___vms;
___processor_state dst_ps;
___processor_state src_ps;)
{
  ___WORD *fp = src_ps->fp;
  ___WORD *stack_break = src_ps->stack_break;

  if (fp != 0 && stack_break != 0 && fp != stack_break)
    {
      ___WORD ra1 = ___FP_STK(fp, -___FRAME_STACK_RA);

      for (;;)
        {
          int fs, link;
          ___WORD gcmap;
          ___WORD *nextgcmap = 0;
          ___WORD ra2;
          int idx = 1;

          if (ra1 == ___GSTATE->internal_return)
            {
              ___WORD actual_ra = ___FP_STK(fp, ___RETI_RA);
              ___RETI_GET_FS_LINK_GCMAP(actual_ra, fs, link, gcmap, nextgcmap)
            }
          else
            {
              ___RETN_GET_FS_LINK_GCMAP(ra1, fs, link, gcmap, nextgcmap)
            }

          ___FP_ADJFP(fp, -___FRAME_SPACE(fs))
          ra2 = ___FP_STK(fp, link + 1);

          for (;;)
            {
              if (gcmap & 1)
                major_mark_obj (___vms, dst_ps, ___FP_STK(fp, idx));
              if (idx == fs)
                break;
              if ((idx & (___WORD_WIDTH - 1)) == 0)
                gcmap = *nextgcmap++;
              else
                gcmap >>= 1;
              idx++;
            }

          if (fp == stack_break)
            break;

          ra1 = ra2;
        }
    }

  if (stack_break != 0)
    {
      ___WORD next_frame = ___FP_STK(stack_break, -___BREAK_FRAME_NEXT);
      if (___MEM_ALLOCATED(next_frame))
        major_mark_obj (___vms, dst_ps, next_frame);
    }
}


/* Linearly scan a contiguous owned msection span [lo, hi) for mature edges. */
___HIDDEN void major_hs_scan_msection_span
   ___P((___virtual_machine_state ___vms,
         ___processor_state dst_ps,
         ___WORD *lo,
         ___WORD *hi),
        (___vms,
         dst_ps,
         lo,
         hi)
___virtual_machine_state ___vms;
___processor_state dst_ps;
___WORD *lo;
___WORD *hi;)
{
  ___WORD *p = lo;
  while (p < hi)
    {
      ___WORD head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, p));
      ___SIZE_TS words;
      if (___TESTTYPE(head, ___FORW))
        {
          p++;
          continue;
        }
      words = ___HD_WORDS(head);
      if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(head)))
        major_scan_obj (___vms, dst_ps,
                        ___TAG(p + 1 - ___REFERENCE_TO_BODY, ___tSUBTYPED),
                        1);
      p += 1 + words;
    }
}


/* Seed all roots, active young nursery, and core-private PLAB of src_ps. */
___HIDDEN void major_hs_seed_pstate_roots
   ___P((___virtual_machine_state ___vms,
         ___processor_state dst_ps,
         ___processor_state src_ps),
        (___vms,
         dst_ps,
         src_ps)
___virtual_machine_state ___vms;
___processor_state dst_ps;
___processor_state src_ps;)
{
  size_t i;

  for (i = 0; i < sizeof(src_ps->r) / sizeof(*src_ps->r); i++)
    major_mark_obj (___vms, dst_ps, src_ps->r[i]);

  for (i = 0; i < sizeof(src_ps->saved) / sizeof(*src_ps->saved); i++)
    major_mark_obj (___vms, dst_ps, src_ps->saved[i]);

  for (i = 0; i < sizeof(src_ps->type_cache) / sizeof(*src_ps->type_cache); i++)
    major_mark_obj (___vms, dst_ps, src_ps->type_cache[i]);

  {
    ___WORD *pbody = ___BODY0_AS(___PROCESSOR_SCMOBJ(src_ps), ___tSUBTYPED);
    for (i = 0; i < ___PROCESSOR_SIZE; i++)
      major_mark_obj (___vms, dst_ps,
                      ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &pbody[i])));
  }

  {
    ___rc_header *h = src_ps->mem.rc_head_.next;
    while (h != &src_ps->mem.rc_head_)
      {
        major_mark_obj (___vms, dst_ps, h->data);
        h = h->next;
      }
  }

  major_hs_seed_continuation (___vms, dst_ps, src_ps);

  {
    ___WORD curr = src_ps->mem.executable_wills_;
    while (___UNTAG(curr) != 0)
      {
        ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(curr));
        ___WORD *wb = ___BODY0_AS(will, ___tSUBTYPED);
        major_mark_obj (___vms, dst_ps, will);
        major_mark_obj (___vms, dst_ps, wb[___WILL_ACTION]);
        major_mark_obj (___vms, dst_ps, wb[___WILL_TESTATOR]);
        curr = wb[___WILL_NEXT];
      }
  }

  /* Scan owned active young nursery so Young -> Snapshotted Mature edges are live. */
  if (src_ps->mem.heap_msection_ != 0 &&
      src_ps->mem.alloc_heap_start_ != 0 &&
      src_ps->hp > src_ps->mem.alloc_heap_start_ &&
      src_ps->hp <= src_ps->mem.alloc_heap_limit_)
    {
      major_hs_scan_msection_span (___vms, dst_ps,
                                   src_ps->mem.alloc_heap_start_,
                                   src_ps->hp);
    }

  /* Scan owned young still objects. */
  {
    ___WORD *base = ___CAST(___WORD*, src_ps->mem.young_still_objs_);
    while (base != 0)
      {
        if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(base[___STILL_HEADER])))
          major_scan_obj (___vms, dst_ps,
                          ___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY,
                                 ___tSUBTYPED),
                          1);
        base = ___CAST(___WORD*, base[___STILL_LINK]);
      }
  }

  /* Scan owned core-private Mature PLAB if active. */
  if (src_ps->mem.plab_msection_ != 0)
    {
      ___WORD *plab_lo =
        src_ps->mem.plab_msection_->base + src_ps->mem.plab_msection_->active_offset;
      ___WORD *plab_hi = src_ps->mem.plab_ptr_;
      if (plab_hi > plab_lo)
        major_hs_scan_msection_span (___vms, dst_ps, plab_lo, plab_hi);
    }

  if (src_ps->mem.words_prev_msections_ != 0)
    ___WORD_STORE_RELEASE(&___vms->mem.major_hs_saw_prev_young_, 1);

  major_flush_local_mark_buf (dst_ps);
}


/* Seed global VM roots, global variables, and immutable Survivor sections. */
___HIDDEN void major_hs_seed_global_roots
   ___P((___virtual_machine_state ___vms,
         ___processor_state ___ps),
        (___vms,
         ___ps)
___virtual_machine_state ___vms;
___processor_state ___ps;)
{
  size_t i;
  ___WORD *vbody = ___BODY0_AS(___VM_SCMOBJ(___vms), ___tSUBTYPED);

  for (i = 0; i < ___VM_SIZE; i++)
    major_mark_obj (___vms, ___ps,
                    ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &vbody[i])));

  major_mark_obj (___vms, ___ps,
                  ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___GSTATE->symbol_table)));
  major_mark_obj (___vms, ___ps,
                  ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___GSTATE->keyword_table)));

#ifdef ___SINGLE_VM
  {
    int lo;
    for (lo = 0; lo < ___GLO_SUBLIST_COUNT; lo++)
      {
        ___glo_struct *glo =
          ___PTR_LOAD_ACQUIRE(&___GSTATE->mem.glo_list.sublist[lo].head);
        while (glo != 0)
          {
            major_mark_obj (___vms, ___ps,
                            ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*,
                                                         &___GLOCELL(glo->val))));
            glo = ___PTR_LOAD_ACQUIRE(&glo->next);
          }
      }
  }
#else
  {
    int n = ___vms->mem.gc_glo_count_;
    int g;
    for (g = 0; g < n; g++)
      major_mark_obj (___vms, ___ps,
                      ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___vms->glos[g])));
  }
#endif

  /* Scan live Survivor sections (structurally immutable outside STW). */
  if (___vms->mem.the_msections_ != 0 &&
      ___vms->mem.nb_msections_survivor_ > 0 &&
      ___vms->mem.survivor_head_ != 0)
    {
      ___msection *sec = ___vms->mem.survivor_head_;
      int rem = ___vms->mem.nb_msections_survivor_;
      while (rem > 0 && sec != 0)
        {
          if (sec->gc_gen == 2 && sec->mature_words > 0)
            {
              ___WORD *lo = sec->base + sec->active_offset;
              major_hs_scan_msection_span (___vms, ___ps, lo, lo + sec->mature_words);
            }
          sec = sec->next;
          rem--;
        }
    }

  major_flush_local_mark_buf (___ps);
}


/* Evaluate whether an asynchronous Major GC cycle should start (SMP only). */
___HIDDEN ___BOOL major_async_should_start_im
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  if (___vms->processor_count <= 1)
    return 0;
  if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_IDLE)
    return 0;
  if (___vms->mem.the_msections_ == 0 ||
      ___vms->mem.nb_msections_mature_ <= 0 ||
      ___vms->mem.occupied_words_mature_movable_ == 0)
    return 0;

  if (___vms->mem.major_trigger_mature_sections_ > 0 &&
      ___vms->mem.nb_msections_mature_ >= ___vms->mem.major_trigger_mature_sections_)
    return 1;

  if (___vms->mem.nb_msections_mature_ < 4 &&
      ___vms->mem.occupied_words_still_ < (___MSECTION_SIZE >> 1))
    return 0;

  {
    ___SIZE_TS total_mature =
      ___vms->mem.occupied_words_mature_movable_ + ___vms->mem.occupied_words_still_;
    ___SIZE_TS pacing_thresh = total_mature << 2;
    ___BOOL has_still_pressure =
      (___vms->mem.occupied_words_still_ >= (___MSECTION_SIZE >> 1));
    ___SIZE_TS min_pacing =
      has_still_pressure
      ? (___CAST(___SIZE_TS, 8) * ___MSECTION_SIZE)
      : (___CAST(___SIZE_TS, 16) * ___MSECTION_SIZE);
    if (pacing_thresh < min_pacing)
      pacing_thresh = min_pacing;
    if (___CAST(___SIZE_TS, ___WORD_LOAD_ACQUIRE(&___vms->mem.minor_young_words_since_major_))
        >= pacing_thresh)
      return 1;
  }

  return 0;
}


/* True iff RM_SYNC1 -> RM_SYNC2 -> CONCURRENT_SWEEP can complete with zero STW. */
___HIDDEN ___BOOL major_async_can_skip_stw_remark
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int np = ___vms->processor_count;
  int p;

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_hs_saw_prev_young_) != 0)
    return 0;

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      if (___WORD_LOAD_ACQUIRE(&ps->mem.satb_overflow_) != 0 ||
          ___UNTAG(ps->mem.nonexecutable_wills_) != 0 ||
          ps->mem.still_objs_ != 0 ||
          ps->mem.words_prev_msections_ != 0)
        return 0;
    }

  if (___vms->mem.the_msections_ != 0)
    {
      ___msection *sec = ___vms->mem.the_msections_->head;
      int rem = ___vms->mem.nb_msections_mature_;
      while (rem > 0 && sec != 0)
        {
          if ((sec->gc_flags & ___GC_SEC_HAS_WEAK) != 0)
            return 0;
          sec = sec->next;
          rem--;
        }
    }

  return 1;
}


/* Non-blocking initiation of asynchronous Initial Mark (IDLE -> IM_SYNC1). */
___HIDDEN ___BOOL major_async_try_initiate_im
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
  ___msection *s;
  int rem;
  ___UWORD mature_lo = ~___CAST(___UWORD, 0);
  ___UWORD mature_hi = 0;
  ___UWORD still_lo = ~___CAST(___UWORD, 0);
  ___UWORD still_hi = 0;
  ___WORD tok;

  if (!major_async_should_start_im (___vms))
    return 0;

  if (!major_hs_try_lock (___vms))
    return 0;

  if (!major_async_should_start_im (___vms))
    {
      major_hs_unlock (___vms);
      return 0;
    }

  /* Defer while queued evacuations (gc_role == 2) remain so MINOR_EVAC runs first. */
  s = ___vms->mem.the_msections_->head;
  rem = ___vms->mem.nb_msections_mature_;
  while (rem > 0 && s != 0)
    {
      if (s->gc_role == 2)
        {
          major_hs_unlock (___vms);
          return 0;
        }
      s = s->next;
      rem--;
    }

  ___vms->mem.major_epoch_++;
  if (___vms->mem.major_epoch_ == 0)
    ___vms->mem.major_epoch_ = 1;
  ___vms->mem.major_hs_epoch_++;
  if (___vms->mem.major_hs_epoch_ == 0)
    ___vms->mem.major_hs_epoch_ = 1;

  ___vms->mem.major_mark_stack_len_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_stack_len_atomic_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.minor_young_words_since_major_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_quiescence_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_saw_prev_young_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_rm1_ready_, 0);
  memset (___vms->mem.major_mature_bloom_, 0, sizeof (___vms->mem.major_mature_bloom_));
  memset (___vms->mem.major_still_bloom_, 0, sizeof (___vms->mem.major_still_bloom_));

  s = ___vms->mem.the_msections_->head;
  rem = ___vms->mem.nb_msections_mature_;
  while (rem > 0 && s != 0)
    {
      gc_major_mark_bits_clear (s);
      s->major_snapshot_words = s->mature_words;
      s->major_mark_epoch = ___vms->mem.major_epoch_;
      s->gc_role = 1;
      s->major_hole_start = 0;
      s->major_hole_end = 0;
      s->major_hole_count = 0;
      s->major_sweep_state = 0;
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
              ___vms->mem.major_mature_bloom_[___conc_bloom_word_idx (mh)] |=
                ___conc_bloom_mask (mh);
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
      ___WORD *base = ___CAST(___WORD*, ps->mem.still_objs_);
      while (base != 0)
        {
          ___UWORD ba = ___CAST(___UWORD, base);
          uint64_t sh = ___conc_still_bloom_hash (___CAST(uint64_t, ba));
          ___WORD refcnt =
#ifndef ___SINGLE_THREADED_VMS
            ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &base[___STILL_REFCOUNT]));
#else
            base[___STILL_REFCOUNT];
#endif
          if (ba < still_lo) still_lo = ba;
          if (ba > still_hi) still_hi = ba;
          ___vms->mem.major_still_bloom_[___conc_bloom_word_idx (sh)] |=
            ___conc_bloom_mask (sh);
          base[___STILL_MARK] &= ~___CAST(___WORD, ___STILL_MAJOR_MARK_BIT);
          if (refcnt > 0)
            {
              base[___STILL_MARK] |= ___STILL_MAJOR_MARK_BIT;
              if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(base[___STILL_HEADER])))
                major_local_push (___ps,
                                  ___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY,
                                         ___tSUBTYPED));
            }
          base = ___CAST(___WORD*, base[___STILL_LINK]);
        }
      ___WORD_STORE_RELEASE(&ps->mem.major_hs_ack_, 0);
    }

  if (still_lo <= still_hi)
    {
      ___vms->mem.major_still_lo_ = still_lo;
      ___vms->mem.major_still_span_ = (still_hi - still_lo) + 1u;
    }
  else
    {
      ___vms->mem.major_still_lo_ = 0;
      ___vms->mem.major_still_span_ = 0;
    }

  major_flush_local_mark_buf (___ps);

  tok = major_hs_make_token (___vms->mem.major_hs_epoch_, 1);
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_target_, tok);
  ___WORD_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_IM_SYNC1);
  ___SHARED_MEMORY_BARRIER();
  major_hs_unlock (___vms);

  major_hs_trip_siblings (___vms, ___PROCESSOR_ID(___ps, ___vms));
  ___gc_poll_async_major_handshake (___ps, regs_flushed);
  return 1;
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

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_CONCURRENT_MARK ||
      ___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) != 0)
    return 0;

  if (!major_hs_try_lock (___vms))
    return 0;

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_CONCURRENT_MARK ||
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
  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_target_, tok);
  ___WORD_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_RM_SYNC1);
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

  phase = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_);
  target = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_hs_target_);
  np = ___vms->processor_count;

  if (phase == ___GC_MAJOR_IM_SYNC1 || phase == ___GC_MAJOR_RM_SYNC2)
    {
      /* Parked FFI cores satisfy IM_SYNC1 and RM_SYNC2 via Dekker SeqCst fence
       * paired with ___leave_blocking_ffi's acquire reload of major_phase_. */
      for (k = 0; k < np; k++)
        {
          ___processor_state pk = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
          if (___WORD_LOAD_ACQUIRE(&pk->mem.major_hs_ack_) == target)
            continue;
          if (___sync_processor_parked (___vms, k))
            continue;
          all_acked = 0;
          break;
        }

      if (all_acked)
        {
          if (phase == ___GC_MAJOR_IM_SYNC1)
            {
              ___WORD next_tok = major_hs_make_token (___vms->mem.major_hs_epoch_, 2);
              ___WORD_STORE_RELEASE(&___vms->mem.major_hs_target_, next_tok);
              ___WORD_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_IM_SYNC2);
              ___SHARED_MEMORY_BARRIER();
              should_trip = 1;
            }
          else
            {
              /* RM_SYNC2 complete: every mutator has disarmed SATB. */
              if (major_concurrent_sweep_prepare_coord (___vms) &&
                  ___vms->mem.major_sweep_limit_ > 0)
                {
                  ___WORD_STORE_RELEASE(&___vms->mem.major_phase_,
                                        ___GC_MAJOR_CONCURRENT_SWEEP);
                }
              else
                {
                  /* Zero snapshotted mature sections or OOM: yield cleanly to STW. */
                  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_rm1_ready_, 1);
                  ___WORD_STORE_RELEASE(&___vms->mem.major_phase_,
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
                  unsigned int i;
                  unsigned int n = pk->mem.satb_idx_;
                  pk->mem.satb_idx_ = 0;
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
              ___WORD_STORE_RELEASE(&___vms->mem.major_phase_,
                                    ___GC_MAJOR_CONCURRENT_MARK);
            }
          else
            {
              /* RM_SYNC1 complete: verify quiescence and empty SATB buffers. */
              ___BOOL any_satb_pending = 0;
              for (k = 0; k < np; k++)
                if (___PSTATE_FROM_PROCESSOR_ID(k, ___vms)->mem.satb_idx_ > 0)
                  {
                    any_satb_pending = 1;
                    break;
                  }

              if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) > 0)
                {
                  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_rm1_ready_, 0);
                  ___WORD_STORE_RELEASE(&___vms->mem.major_phase_,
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
                  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_target_, next_tok);
                  ___SHARED_MEMORY_BARRIER();
                  should_trip = 1;
                }
              else if (major_async_can_skip_stw_remark (___vms))
                {
                  ___WORD next_tok = major_hs_make_token (___vms->mem.major_hs_epoch_, 4);
                  ___WORD_STORE_RELEASE(&___vms->mem.major_hs_target_, next_tok);
                  ___WORD_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_RM_SYNC2);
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
  phase = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_);

  if (___EXPECT_TRUE(phase <= ___GC_MAJOR_SWEEP_FINALIZE))
    {
      if (___EXPECT_FALSE(___ps->mem.satb_active_ > 1 &&
                          phase == ___GC_MAJOR_CONCURRENT_MARK))
        ___ps->mem.satb_active_ = 1;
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

  target = ___WORD_LOAD_ACQUIRE(&___vms->mem.major_hs_target_);

  if (phase == ___GC_MAJOR_IM_SYNC1)
    {
      if (___WORD_LOAD_ACQUIRE(&___ps->mem.major_hs_ack_) != target)
        {
          ___ps->mem.satb_idx_ = 0;
          ___WORD_STORE_RELEASE(&___ps->mem.satb_overflow_, 0);
          ___ps->mem.satb_seen_epoch_ = 0;
          ___ps->mem.major_mark_local_idx_ = 0;
          ___ps->mem.satb_active_ = 2;
          ___GC_SYNC_WB_FLAGS (___ps);
          ___SHARED_MEMORY_BARRIER();
          ___WORD_STORE_RELEASE(&___ps->mem.major_hs_ack_, target);
        }
      major_async_try_advance (___ps);
      /* If IM_SYNC1 just transitioned to IM_SYNC2, immediately service IM_SYNC2
       * (or escalate stack_limit when called with unframed stack). */
      if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IM_SYNC2)
        ___gc_poll_async_major_handshake (___ps, regs_flushed);
    }
  else if (phase == ___GC_MAJOR_IM_SYNC2)
    {
      if (___WORD_LOAD_ACQUIRE(&___ps->mem.major_hs_ack_) != target)
        {
          if (___ps->mem.satb_active_ < 2)
            {
              ___ps->mem.satb_active_ = 2;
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
          if (___ps->mem.satb_idx_ > 0)
            major_flush_satb_buf (___ps);
          if (___ps->mem.major_mark_local_idx_ > 0)
            major_flush_local_mark_buf (___ps);
          ___SHARED_MEMORY_BARRIER();
          ___WORD_STORE_RELEASE(&___ps->mem.major_hs_ack_, target);
        }
      major_async_try_advance (___ps);
      if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_RM_SYNC2)
        ___gc_poll_async_major_handshake (___ps, regs_flushed);
    }
  else if (phase == ___GC_MAJOR_RM_SYNC2)
    {
      if (___WORD_LOAD_ACQUIRE(&___ps->mem.major_hs_ack_) != target)
        {
          if (___ps->mem.satb_idx_ > 0)
            major_flush_satb_buf (___ps);
          if (___ps->mem.major_mark_local_idx_ > 0)
            major_flush_local_mark_buf (___ps);
          ___ps->mem.satb_active_ = 0;
          ___GC_SYNC_WB_FLAGS (___ps);
          ___ps->mem.satb_seen_epoch_ = 0;
          ___SHARED_MEMORY_BARRIER();
          ___WORD_STORE_RELEASE(&___ps->mem.major_hs_ack_, target);
        }
      major_async_try_advance (___ps);
    }
}

/*---------------------------------------------------------------------------*/

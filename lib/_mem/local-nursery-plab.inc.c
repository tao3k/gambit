/*---------------------------------------------------------------------------*/

/*
 * Core-Private Zero-Global-STW Mature PLAB Promotion (`gc_role == 9`):
 *   Grounded in Doligez & Leroy (POPL '93), Domani-Kolodner-Petrank (ISMM '00),
 *   and Marlow & Peyton Jones (ISMM '11).
 *
 * When a multi-processor VM's zero-STW local nursery encounters high survival
 * (>25% of the local half) while `NoSharedToLocal` holds (`local_young_escaped_
 * == 0`), this module promotes 100% of the processor's live local survivors
 * directly into a core-private full-span Immix Mature PLAB (`gc_role == 9`,
 * `___MOVABLE1`) WITHOUT stopping sibling processors:
 *   1. Updates all core-private roots (`r[]`, `saved[]`, `type_cache[]`, stack)
 *      and cyclic internal edges via forwarding pointers -> zero split-brain eq?.
 *   2. Active-SATB GREY publication: PLAB sections carry `major_mark_epoch = 0`
 *      (allocate-black for any active SATB cycle), and every mature/still child
 *      pointer inside promoted objects is shaded via `___gc_satb_barrier_val`
 *      BEFORE `___FULL_BARRIER()` release publication.
 *   3. PLAB sections remain in the young tail (outside `[0..nb_msections_mature_)`)
 *      until the next STW GC, when `gc_commit_plab_sections_stw` splices them
 *      into the Mature prefix before `gc_select_minor_or_full` and dirty-card scan.
 */

___HIDDEN ___BOOL gc_acquire_local_plab_section
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___msection *cand = 0;

  if (___ps->mem.plab_acquired_this_round_ >= ___GC_MAX_LOCAL_PLABS_PER_ROUND ||
      ___vms->mem.the_msections_ == 0 ||
      !gc_policy_allow_local_nursery_plab (
        ___GSTATE->setup_params.max_heap,
        ___vms->mem.custom_msection_alloc_ != 0,
        ___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_survivor_,
        ___vms->mem.the_msections_->nb_sections,
        gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                     gc_occupied_words_still_load (___vms)),
        ___vms->processor_count))
    return 0;

  ALLOC_MEM_LOCK();
  {
    int reserve_secs = compute_nb_msections_needed (normal_overflow_reserve);
    int bounded_plab_ok = 1;
    if (___GSTATE->setup_params.max_heap > 0)
      {
        int cap_s = gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                                 gc_occupied_words_still_load (___vms));
        if (gc_int_load_relaxed (&nb_msections_assigned) + 1 +
              (___vms->processor_count << 1) + reserve_secs > cap_s)
          bounded_plab_ok = 0;
      }
    if (bounded_plab_ok &&
        compute_free_msection_pool_words() >= (___CAST(___SIZE_TS, ___MSECTION_SIZE) << 1) &&
        compute_free_heap_space_approximately() >= (___CAST(___SIZE_TS, ___MSECTION_SIZE) << 1))
    {
      ___msection *next_s =
        (gc_int_load_relaxed (&nb_msections_assigned) == nb_msections_mature + nb_msections_survivor)
        ? young_head
        : (alloc_msection != 0 ? alloc_msection->next : 0);

      if (next_s != 0 &&
          next_s != stack_msection &&
          next_s != heap_msection &&
          next_s->gc_gen == 0 &&
          ___U8_LOAD_ACQUIRE(&next_s->gc_role) == 0 &&
          (___GC_SEC_FLAGS_LOAD(next_s) & ___GC_SEC_VIRGIN_EMPTY) != 0)
        {
          alloc_msection = next_s;
          gc_int_store_relaxed (&nb_msections_assigned,
                                gc_int_load_relaxed (&nb_msections_assigned) + 1);
          cand = next_s;
        }
      else if (the_msections != 0)
        {
          /* Fallback to virgin-empty sections unlinked to `the_msections->tail`
           * by concurrent Immix sweep (`gc_immix_unlink_dead_mature_section`),
           * keeping PLABs strictly inside the young tail outside Mature prefix. */
          ___msection *stop_s =
            (gc_int_load_relaxed (&nb_msections_assigned) == nb_msections_mature + nb_msections_survivor)
            ? ((young_head != 0) ? young_head->prev : 0)
            : alloc_msection;
          ___msection *ts = the_msections->tail;
          int scan_cap = (___vms->processor_count << 2) + 8;
          while (ts != 0 && ts != stop_s && scan_cap > 0)
            {
              if (ts != stack_msection &&
                  ts != heap_msection &&
                  ts->gc_gen == 0 &&
                  ___U8_LOAD_ACQUIRE(&ts->gc_role) == 0 &&
                  (___GC_SEC_FLAGS_LOAD(ts) & ___GC_SEC_VIRGIN_EMPTY) != 0)
                {
                  gc_int_store_relaxed (&nb_msections_assigned,
                                        gc_int_load_relaxed (&nb_msections_assigned) + 1);
                  cand = ts;
                  break;
                }
              ts = ts->prev;
              scan_cap--;
            }
        }
      if (cand != 0)
        {
          /* Claim and initialize all PLAB metadata strictly inside ALLOC_MEM_LOCK()
           * before publishing gc_role == 9 (release), so no sibling core can
           * double-claim the same tail virgin-empty section or observe partial metadata. */
          gc_msection_reset_ephemeral_metadata (cand);
          cand->active_offset = 0;
          cand->gc_gen = 1;
          cand->gc_full_span = 1;
          ___GC_SEC_FLAGS_UPDATE(cand,
                                 ___GC_SEC_VIRGIN_EMPTY | ___GC_SEC_HAS_WEAK | ___GC_SEC_POST_SNAP_SCANNED,
                                 ___GC_SEC_HAS_PTRS);
          cand->major_mark_epoch = 0;
          gc_section_reset_cards (cand);
          gc_section_reset_card_starts (cand);
          ___U8_STORE_RELEASE(&cand->gc_role, ___GC_ROLE_PLAB);
        }
    }
  }
  ALLOC_MEM_UNLOCK();

  if (cand == 0)
    return 0;

  /* Seal any outgoing full PLAB section before switching to the fresh one. */
  if (___ps->mem.plab_msection_ != 0)
    {
      ___msection *prev_plab = ___ps->mem.plab_msection_;
      ___SHARED_MEMORY_BARRIER();
      prev_plab->mature_words =
        ___CAST(___SIZE_TS, ___ps->mem.plab_ptr_ - prev_plab->base);
      prev_plab->mature_obj_words = prev_plab->mature_words;
      ___U8_STORE_RELAXED(&prev_plab->immix_has_shrunk, 0);
#if ___WS == 8
      prev_plab->immix_swept_valid = 1;
#else
      prev_plab->immix_swept_valid = 0;
#endif
      if (___ps->mem.plab_retired_count_ < ___GC_MAX_LOCAL_PLABS_PER_ROUND)
        ___ps->mem.plab_retired_[___ps->mem.plab_retired_count_++] = prev_plab;
      else
        ___WORD_STORE_RELEASE(&___vms->mem.major_hs_saw_prev_young_, 1);
    }

  ___ps->mem.plab_msection_ = cand;
  ___ps->mem.plab_ptr_ = cand->base;
  ___ps->mem.plab_limit_ = cand->base + ___MSECTION_SIZE;
  ___ps->mem.plab_acquired_this_round_++;
  return 1;
}


static inline void local_plab_copy_slot
   ___P((___processor_state ___ps,
         ___msection *plab_sec,
         ___WORD *cell,
         ___WORD *src_lo,
         ___WORD *src_hi,
         ___WORD **plab_ptr_p,
         ___BOOL satb_on,
         ___BOOL in_plab_body),
        (___ps,
         plab_sec,
         cell,
         src_lo,
         src_hi,
         plab_ptr_p,
         satb_on,
         in_plab_body)
___processor_state ___ps;
___msection *plab_sec;
___WORD *cell;
___WORD *src_lo;
___WORD *src_hi;
___WORD **plab_ptr_p;
___BOOL satb_on;
___BOOL in_plab_body;)
{
  ___WORD obj = *cell;
  ___WORD *body;
  ___WORD *hdr_ptr;
  ___WORD head;
  int typ;
  ___SIZE_TS words;
  ___WORD *alloc;

  if (!___MEM_ALLOCATED(obj))
    return;

  body = ___BODY0(obj);
  hdr_ptr = body - 1;

  if (hdr_ptr < src_lo || hdr_ptr >= src_hi)
    {
      /* Promoting a local object to ___MOVABLE1 inside plab_sec can create a
       * Mature -> Young/Survivor edge if it references an external ___MOVABLE0
       * or young ___STILL object; dirty the owning PLAB card so the next Minor
       * GC scans and updates this slot! */
      if (in_plab_body)
        {
          int ext_typ = ___HD_TYP(___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, hdr_ptr)));
          if (ext_typ == ___MOVABLE0 ||
              (ext_typ == ___STILL &&
               (___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &body[___GC_STILL_MARK_BODY_OFFSET])) & 3)
                 == ___STILL_YOUNG_CLEAN))
            gc_card_mark_in_section (___ps, plab_sec, cell);
        }
      /* Active-SATB GREY publication: shade mature/still children of newly
       * promoted allocate-black objects before release publication. */
      if (___EXPECT_FALSE(satb_on))
        ___gc_satb_barrier_val (___ps, obj);
      return;
    }

  head = *hdr_ptr;
  typ = ___HD_TYP(head);

  if (___TESTTYPE(typ, ___FORW))
    {
      *cell = ___TAG(___UNTAG_AS(head, ___FORW), ___TYP(obj));
      return;
    }

  if (typ != ___MOVABLE0)
    return;

  words = ___HD_WORDS(head);
  alloc = *plab_ptr_p;

#if ___WS != 8
  {
    int subtype = ___HD_SUBTYPE(head);
    if (subtype >= ___sS64VECTOR && (___CAST(___WORD, alloc) & (8 - 1)) == 0)
      *alloc++ = ___MAKE_HD(0, ___sVECTOR, ___MOVABLE1);
  }
#endif

  record_mature_obj_start (plab_sec, alloc);
  *alloc++ = (head & ~___TMASK) | ___MOVABLE1;
  *hdr_ptr = ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW);
  *cell = ___TAG(alloc - ___REFERENCE_TO_BODY, ___TYP(obj));

  while (words > 0)
    {
      *alloc++ = *body++;
      words--;
    }

  *plab_ptr_p = alloc;
}


static inline void local_plab_scan_range
   ___P((___processor_state ___ps,
         ___msection *plab_sec,
         ___WORD *start,
         ___SIZE_TS count,
         ___WORD *src_lo,
         ___WORD *src_hi,
         ___WORD **plab_ptr_p,
         ___BOOL satb_on,
         ___BOOL in_plab_body),
        (___ps,
         plab_sec,
         start,
         count,
         src_lo,
         src_hi,
         plab_ptr_p,
         satb_on,
         in_plab_body)
___processor_state ___ps;
___msection *plab_sec;
___WORD *start;
___SIZE_TS count;
___WORD *src_lo;
___WORD *src_hi;
___WORD **plab_ptr_p;
___BOOL satb_on;
___BOOL in_plab_body;)
{
  ___SIZE_TS i;
  for (i = 0; i < count; i++)
    local_plab_copy_slot (___ps, plab_sec, start + i, src_lo, src_hi, plab_ptr_p, satb_on, in_plab_body);
}


___HIDDEN void local_plab_scan_stack
   ___P((___processor_state ___ps,
         ___msection *plab_sec,
         ___WORD *src_lo,
         ___WORD *src_hi,
         ___WORD **plab_ptr_p),
        (___ps,
         plab_sec,
         src_lo,
         src_hi,
         plab_ptr_p)
___processor_state ___ps;
___msection *plab_sec;
___WORD *src_lo;
___WORD *src_hi;
___WORD **plab_ptr_p;)
{
  ___WORD *fp = ___ps->fp;
  ___WORD *stack_break = ___ps->stack_break;

  if (fp == stack_break)
    return;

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
              local_plab_copy_slot (___ps, plab_sec, &___FP_STK(fp, idx),
                                    src_lo, src_hi, plab_ptr_p, 0, 0);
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
}


___HIDDEN void local_plab_cheney_drain
   ___P((___processor_state ___ps,
         ___msection *plab_sec,
         ___WORD *scan,
         ___WORD *src_lo,
         ___WORD *src_hi,
         ___WORD **plab_ptr_p,
         ___BOOL satb_on),
        (___ps,
         plab_sec,
         scan,
         src_lo,
         src_hi,
         plab_ptr_p,
         satb_on)
___processor_state ___ps;
___msection *plab_sec;
___WORD *scan;
___WORD *src_lo;
___WORD *src_hi;
___WORD **plab_ptr_p;
___BOOL satb_on;)
{
  while (scan < *plab_ptr_p)
    {
      ___WORD head = *scan;
      ___SIZE_TS words = ___HD_WORDS(head);
      int subtype = ___HD_SUBTYPE(head);
      ___WORD *body = scan + 1;

      if (!___subtype_has_scmobj_ptrs(subtype))
        {
          scan = body + words;
          continue;
        }

      switch (subtype)
        {
        case ___sPROCEDURE:
#ifdef ___SUPPORT_LOWLEVEL_EXEC
          ___CLO_LOWLEVEL_TRAMPOLINE_SETUP(body, body[___LABEL_ENTRY_OR_DESCR]);
#endif
          if (words > ___CLO_FREEVARS)
            local_plab_scan_range (___ps, plab_sec,
                                   body + ___CLO_FREEVARS,
                                   words - ___CLO_FREEVARS,
                                   src_lo, src_hi, plab_ptr_p, satb_on, 1);
          break;

        case ___sSYMBOL:
        case ___sKEYWORD:
          if (words > 0)
            local_plab_copy_slot (___ps, plab_sec, body,
                                  src_lo, src_hi, plab_ptr_p, satb_on, 1);
          break;

        default:
          local_plab_scan_range (___ps, plab_sec, body, words,
                                 src_lo, src_hi, plab_ptr_p, satb_on, 1);
          break;
        }

      scan = body + words;
    }
}


static inline ___BOOL local_nursery_stack_chain_valid
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___WORD *cur_sb = ___ps->stack_break;
  for (;;)
    {
      ___WORD next_frame = ___FP_STK(cur_sb, -___BREAK_FRAME_NEXT);
      if (next_frame == ___END_OF_CONT_MARKER || ___MEM_ALLOCATED(next_frame))
        return 1;
      {
        ___WORD *fp = ___CAST(___WORD*, next_frame);
        ___WORD ra1;
        if (fp < alloc_stack_limit || fp > alloc_stack_start)
          return 0;
        ra1 = ___FP_STK(fp, -___FRAME_STACK_RA);
        for (;;)
          {
            int fs, link;
            ___WORD gcmap;
            ___WORD *nextgcmap = 0;
            ___WORD ra2;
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
            if (fp < alloc_stack_limit || fp > alloc_stack_start)
              return 0;
            ra2 = ___FP_STK(fp, link + 1);
            if (ra2 == ___ps->handler_break)
              {
                cur_sb = fp;
                break;
              }
            ra1 = ra2;
          }
      }
    }
}

static inline ___BOOL local_nursery_private_roots_valid
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  if (___ps->mem.local_private_dirty_ == 0)
    return 1;
  if (___ps->mem.satb_active_ != 0 ||
      ___GC_ATOMIC_LOAD_ACQUIRE(&___VMSTATE_FROM_PSTATE(___ps)->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_MARK)
    return 0;
  if (___ps->mem.local_private_tc_ != 0)
    {
      ___virtual_machine_state vms = ___VMSTATE_FROM_PSTATE(___ps);
      ___WORD cs_slot = ___WORD_LOAD_ACQUIRE(&vms->mem.thread_control_state_slot_);
      ___SCMOBJ cur = ___CURRENTTHREAD;
      if (cs_slot <= 0 || !___MEM_ALLOCATED(cur) ||
          ___CAST(___SIZE_TS, cs_slot) >= ___HD_WORDS(___HEADER(cur)))
        return 0;
      if (___WORD_LOAD_ACQUIRE(
            ___CAST(___VOLATILE ___WORD*, &___FIELD(STRUCTURE, cur, cs_slot))) !=
          ___ps->mem.local_private_tc_)
        return 0;
    }
  return 1;
}

static inline void local_plab_scan_private_roots
   ___P((___processor_state ___ps,
         ___msection *plab_sec,
         ___WORD *src_lo,
         ___WORD *src_hi,
         ___WORD **plab_ptr_p),
        (___ps, plab_sec, src_lo, src_hi, plab_ptr_p)
___processor_state ___ps;
___msection *plab_sec;
___WORD *src_lo;
___WORD *src_hi;
___WORD **plab_ptr_p;)
{
  ___SCMOBJ cur;
  ___SCMOBJ tc;
  if (___ps->mem.local_private_dirty_ == 0)
    return;
  cur = ___CURRENTTHREAD;
  if (___MEM_ALLOCATED(cur) && ___HD_TYP(___HEADER(cur)) == ___MOVABLE1)
    local_plab_scan_range (___ps, plab_sec, &___THREAD_DENV_FIELD(cur),
                           ___THREAD_DENV_CACHE3 - ___THREAD_DENV + 1,
                           src_lo, src_hi, plab_ptr_p, 0, 0);
  tc = ___ps->mem.local_private_tc_;
  if (tc != 0 && ___MEM_ALLOCATED(tc))
    {
      ___WORD tch = ___HEADER(tc);
      if (___HD_TYP(tch) == ___MOVABLE1 &&
          ___HD_SUBTYPE(tch) == ___sSTRUCTURE)
        {
          ___virtual_machine_state vms = ___VMSTATE_FROM_PSTATE(___ps);
          ___SIZE_TS tc_words = ___HD_WORDS(tch);
          ___WORD nslots = ___WORD_LOAD_ACQUIRE(&vms->mem.tc_private_vec_slot_count_);
          ___WORD k;
          if (tc_words > 1)
            local_plab_scan_range (___ps, plab_sec, &___FIELD(STRUCTURE, tc, 1),
                                   tc_words - 1,
                                   src_lo, src_hi, plab_ptr_p, 0, 0);
          for (k = 0; k < nslots; k++)
            {
              ___WORD vslot = vms->mem.tc_private_vec_slots_[k];
              if (vslot > 0 && ___CAST(___SIZE_TS, vslot) < tc_words)
                {
                  ___SCMOBJ child = ___FIELD(STRUCTURE, tc, vslot);
                  if (___MEM_ALLOCATED(child) &&
                      ___HD_TYP(___HEADER(child)) == ___MOVABLE1 &&
                      ___HD_SUBTYPE(___HEADER(child)) == ___sVECTOR)
                    local_plab_scan_range (___ps, plab_sec, ___BODY_AS(child, ___tVECTOR),
                                           ___HD_WORDS(___HEADER(child)),
                                           src_lo, src_hi, plab_ptr_p, 0, 0);
                }
            }
        }
    }
}


/*
 * Promote all live local nursery survivors in `[src_lo, src_hi)` directly into
 * core P's private Mature PLAB (`gc_role == 9`, `___MOVABLE1`) with ZERO global
 * STW. Caller guarantees `local_young_escaped_ == 0` (so no weak/cont/frame
 * objects or external pointers exist in `[src_lo, src_hi)`).
 */
___HIDDEN ___BOOL local_nursery_try_promote_to_plab
   ___P((___processor_state ___ps,
         ___WORD *src_lo,
         ___WORD *src_hi,
         ___SIZE_TS surv_words),
        (___ps,
         src_lo,
         src_hi,
         surv_words)
___processor_state ___ps;
___WORD *src_lo;
___WORD *src_hi;
___SIZE_TS surv_words;)
{
  ___msection *plab_sec = ___ps->mem.plab_msection_;
  ___WORD *plab_start;
  ___WORD *plab_ptr;
  ___SIZE_TS need = surv_words + 64;
  ___BOOL satb_on = (___ps->mem.satb_active_ != 0);

  {
    ___virtual_machine_state plab_vms = ___VMSTATE_FROM_PSTATE(___ps);
    int plab_total = (plab_vms->mem.the_msections_ != 0) ? plab_vms->mem.the_msections_->nb_sections : 0;
    if (surv_words == 0 ||
        ___WORD_LOAD_RELAXED(&___ps->mem.local_young_escaped_) != 0 ||
        !gc_policy_allow_local_nursery_plab (
          ___GSTATE->setup_params.max_heap,
          plab_vms->mem.custom_msection_alloc_ != 0,
          plab_vms->mem.nb_msections_mature_ + plab_vms->mem.nb_msections_survivor_,
          plab_total,
          gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                       gc_occupied_words_still_load (plab_vms)),
          plab_vms->processor_count))
      return 0;
  }

  if (plab_sec == 0 ||
      ___CAST(___SIZE_TS, ___ps->mem.plab_limit_ - ___ps->mem.plab_ptr_) < need)
    {
      if (!gc_acquire_local_plab_section (___ps))
        return 0;
      plab_sec = ___ps->mem.plab_msection_;
      if (___CAST(___SIZE_TS, ___ps->mem.plab_limit_ - ___ps->mem.plab_ptr_) < need)
        return 0;
    }

  plab_start = ___ps->mem.plab_ptr_;
  plab_ptr = plab_start;

  /* Update 100% of core-private roots & stack BEFORE releasing promoted pointers. */
  local_plab_scan_range (___ps, plab_sec, ___ps->r,
                         sizeof(___ps->r) / sizeof(*___ps->r),
                         src_lo, src_hi, &plab_ptr, 0, 0);
  local_plab_scan_range (___ps, plab_sec, ___ps->saved,
                         sizeof(___ps->saved) / sizeof(*___ps->saved),
                         src_lo, src_hi, &plab_ptr, 0, 0);
  local_plab_scan_range (___ps, plab_sec, ___ps->type_cache,
                         sizeof(___ps->type_cache) / sizeof(*___ps->type_cache),
                         src_lo, src_hi, &plab_ptr, 0, 0);
  local_plab_scan_private_roots (___ps, plab_sec, src_lo, src_hi, &plab_ptr);
  local_plab_scan_stack (___ps, plab_sec, src_lo, src_hi, &plab_ptr);
  local_plab_cheney_drain (___ps, plab_sec, plab_start, src_lo, src_hi, &plab_ptr, satb_on);

  /* Release fence guarantees all promoted ___MOVABLE1 headers, cycle links,
   * card starts, and SATB child shades are visible before any shared publish. */
  ___SHARED_MEMORY_BARRIER();
  ___ps->mem.local_private_dirty_ = 0;
  ___ps->mem.local_private_tc_ = 0;
  ___ps->mem.plab_ptr_ = plab_ptr;
  plab_sec->mature_words = ___CAST(___SIZE_TS, plab_ptr - plab_sec->base);
  plab_sec->mature_obj_words = plab_sec->mature_words;
  ___U8_STORE_RELAXED(&plab_sec->immix_has_shrunk, 0);
#if ___WS == 8
  plab_sec->immix_swept_valid = 1;
#else
  plab_sec->immix_swept_valid = 0;
#endif
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_FETCH_ADD_RELEASE(&___VMSTATE_FROM_PSTATE(___ps)->mem.minor_young_words_since_major_,
                            ___CAST(___WORD, surv_words));
#else
  ___VMSTATE_FROM_PSTATE(___ps)->mem.minor_young_words_since_major_ += ___CAST(___WORD, surv_words);
#endif
  return 1;
}


/*
 * STW commit hook: splice every core-private Mature PLAB section (`gc_role == 9`)
 * into the Mature prefix before `gc_select_minor_or_full` and dirty-card scanning.
 */
___HIDDEN void gc_commit_plab_sections_stw
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int np = ___vms->processor_count;
  int p;
  ___msection *s;

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      if (ps->mem.plab_msection_ != 0)
        {
          ps->mem.plab_msection_->mature_words =
            ___CAST(___SIZE_TS, ps->mem.plab_ptr_ - ps->mem.plab_msection_->base);
          ps->mem.plab_msection_->mature_obj_words = ps->mem.plab_msection_->mature_words;
          ___U8_STORE_RELAXED(&ps->mem.plab_msection_->immix_has_shrunk, 0);
#if ___WS == 8
          ps->mem.plab_msection_->immix_swept_valid = 2;
#else
          ps->mem.plab_msection_->immix_swept_valid = 0;
#endif
          ps->mem.plab_msection_ = 0;
          ps->mem.plab_ptr_ = 0;
          ps->mem.plab_limit_ = 0;
        }
      ps->mem.plab_acquired_this_round_ = 0;
      ps->mem.plab_retired_count_ = 0;
      ps->mem.local_high_surv_streak_ = 0;
      ps->mem.local_private_dirty_ = 0;
      ps->mem.local_private_tc_ = 0;
    }

  if (___vms->mem.the_msections_ == 0)
    return;

  s = ___vms->mem.young_head_;
  while (s != 0)
    {
      ___msection *next = s->next;
      if (___U8_LOAD_ACQUIRE(&s->gc_role) == ___GC_ROLE_PLAB)
        {
          if (s->mature_words > 0)
            {
              ___SIZE_TS used_off = s->mature_words;
              ___SIZE_TS cap_words = gc_section_cap_words (s);
              ___SIZE_TS aligned_next =
                (used_off + (___GC_CARD_WORDS - 1)) & ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
              if (s == ___vms->mem.alloc_msection_)
                ___vms->mem.alloc_msection_ = (s == ___vms->mem.young_head_) ? 0 : s->prev;
              gc_immix_reset_section_holes (s);
              if (aligned_next <= cap_words)
                {
                  if (aligned_next > used_off)
                    gc_immix_emit_filler (s, s->base, used_off, aligned_next);
                  s->mature_words = aligned_next;
                  if ((cap_words - aligned_next) >= ___GC_IMMIX_MIN_HOLE_WORDS)
                    gc_immix_line_mark_avail_range (
                      s,
                      s->base,
                      ___CAST(unsigned int, aligned_next >> ___GC_CARD_SHIFT_WORDS),
                      ___CAST(unsigned int, cap_words >> ___GC_CARD_SHIFT_WORDS));
                }
              move_msection_to_mature_prefix (___vms, s);
              if (___gc_u16_load_relaxed (&s->immix_hole_lines) > 0)
                gc_record_hole_sec_vmstate (___vms, s);
            }
          else
            {
              s->gc_gen = 0;
              ___U8_STORE_RELEASE(&s->gc_role, 0);
              s->gc_full_span = 0;
              ___GC_SEC_FLAGS_SET(s, ___GC_SEC_VIRGIN_EMPTY);
            }
        }
      s = next;
    }
}

/*---------------------------------------------------------------------------*/

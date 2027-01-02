/*---------------------------------------------------------------------------*/

/*
 * NO-GLOBAL-STW Per-Core Local Nursery Collection (DLG POPL '93 /
 * Marlow & Peyton Jones ISMM '11).
 *
 * When a processor fills its single private young heap_msection without any
 * off-nursery escape (local_young_escaped_ == 0, words_prev_msections_ == 0,
 * young_still_objs_ == 0), ___gc_try_local_nursery_collect reclaims dead local
 * allocations in-place by flipping the section's two 64,000-word halves inside
 * ___garbage_collect strictly BEFORE on_all_processors — zero locks, zero
 * cross-core barriers, and 0.00 ms STW pause on sibling processors.
 *
 * Reclaimed local young words feed minor_young_words_since_major_ so zero-STW
 * local recycling never starves concurrent SATB reclamation of dropped mature
 * bursts. High-survival local collections (>25% surviving words) mark escaped
 * so surviving objects promote into non-moving Immix mature space next cycle.
 */

typedef struct {
  ___WORD *stack_lo;
  ___WORD *stack_hi;
  ___BOOL bitmap_init;
  ___BOOL saw_special;
  ___WORD pending[256];
  int pending_top;
  ___UWORD visited[((___MSECTION_SIZE + 1) + ___WORD_WIDTH - 1) / ___WORD_WIDTH];
} local_nursery_cont_ctx;

___HIDDEN void local_nursery_scan_captured_stack_chain
   ___P((___processor_state ___ps,
         ___WORD cf,
         ___WORD *old_lo,
         ___WORD *old_hi,
         ___WORD **to_ptr_p,
         local_nursery_cont_ctx *ctx),
        ());

static inline ___BOOL local_nursery_mark_stack_word
   ___P((local_nursery_cont_ctx *ctx,
         ___WORD *ptr),
        (ctx,
         ptr)
local_nursery_cont_ctx *ctx;
___WORD *ptr;)
{
  ___SIZE_TS idx;
  ___SIZE_TS wi;
  ___UWORD bit;

  if (ptr < ctx->stack_lo || ptr > ctx->stack_hi)
    return 0;
  idx = ___CAST(___SIZE_TS, ptr - ctx->stack_lo);
  if (idx > ___MSECTION_SIZE)
    return 0;
  if (!ctx->bitmap_init)
    {
      memset (ctx->visited, 0, sizeof (ctx->visited));
      ctx->bitmap_init = 1;
    }
  wi = idx / ___WORD_WIDTH;
  bit = ___CAST(___UWORD, 1) << (idx & (___WORD_WIDTH - 1));
  if ((ctx->visited[wi] & bit) != 0)
    return 0;
  ctx->visited[wi] |= bit;
  return 1;
}

static inline void local_nursery_queue_captured_cf
   ___P((___processor_state ___ps,
         ___WORD cf,
         ___WORD *old_lo,
         ___WORD *old_hi,
         ___WORD **to_ptr_p,
         local_nursery_cont_ctx *ctx),
        (___ps,
         cf,
         old_lo,
         old_hi,
         to_ptr_p,
         ctx)
___processor_state ___ps;
___WORD cf;
___WORD *old_lo;
___WORD *old_hi;
___WORD **to_ptr_p;
local_nursery_cont_ctx *ctx;)
{
  if (___FIXNUMP(cf) && cf != ___END_OF_CONT_MARKER)
    {
      ctx->saw_special = 1;
      if (ctx->pending_top < 256)
        ctx->pending[ctx->pending_top++] = cf;
      else
        local_nursery_scan_captured_stack_chain (___ps, cf, old_lo, old_hi, to_ptr_p, ctx);
    }
}

static inline void local_nursery_copy_slot
   ___P((___processor_state ___ps,
         ___WORD *cell,
         ___WORD *old_lo,
         ___WORD *old_hi,
         ___WORD **to_ptr_p,
         local_nursery_cont_ctx *ctx),
        (___ps,
         cell,
         old_lo,
         old_hi,
         to_ptr_p,
         ctx)
___processor_state ___ps;
___WORD *cell;
___WORD *old_lo;
___WORD *old_hi;
___WORD **to_ptr_p;
local_nursery_cont_ctx *ctx;)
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

  /* Only copy objects residing strictly inside this processor's old nursery half.
   * Stack-resident ___sCONTINUATION objects on stack_msection_ do not move during
   * a local half-flip, but their denv/frame fields AND any raw-stack captured
   * frame chain off the active stack_break may point into [old_lo, old_hi) and
   * must be forwarded in place (deduplicated via ctx->visited).
   * When concurrent SATB marking is active, shade any external Mature/Still target
   * retained by a live local object so local half-flips never hide snapshot edges. */
  if (hdr_ptr < old_lo || hdr_ptr >= old_hi)
    {
      if (hdr_ptr >= alloc_stack_limit && hdr_ptr < alloc_stack_start &&
          ___HD_SUBTYPE(*hdr_ptr) == ___sCONTINUATION)
        {
          ctx->saw_special = 1;
          if (local_nursery_mark_stack_word (ctx, hdr_ptr))
            {
              ___SCMOBJ c_denv = ___CONTINUATION_DENV_FIELD(obj);
              ___SCMOBJ c_frame = ___CONTINUATION_FRAME_FIELD(obj);
              if (___MEM_ALLOCATED(c_denv))
                {
                  ___WORD *dh = ___BODY0(c_denv) - 1;
                  if (dh >= old_lo && dh < old_hi)
                    local_nursery_copy_slot (___ps, &___CONTINUATION_DENV_FIELD(obj),
                                             old_lo, old_hi, to_ptr_p, ctx);
                  else if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0))
                    ___gc_satb_barrier_val (___ps, c_denv);
                }
              if (___MEM_ALLOCATED(c_frame))
                {
                  ___WORD *fh = ___BODY0(c_frame) - 1;
                  if (fh >= old_lo && fh < old_hi)
                    local_nursery_copy_slot (___ps, &___CONTINUATION_FRAME_FIELD(obj),
                                             old_lo, old_hi, to_ptr_p, ctx);
                  else if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0))
                    ___gc_satb_barrier_val (___ps, c_frame);
                }
              else
                local_nursery_queue_captured_cf (___ps, c_frame, old_lo, old_hi, to_ptr_p, ctx);
            }
          return;
        }
      if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0))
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
  alloc = *to_ptr_p;

#if ___WS != 8
  {
    int subtype = ___HD_SUBTYPE(head);
    if (subtype >= ___sS64VECTOR && (___CAST(___WORD, alloc) & (8 - 1)) == 0)
      *alloc++ = ___MAKE_HD(0, ___sVECTOR, ___MOVABLE0);
  }
#endif

  *alloc++ = head;
  *hdr_ptr = ___TAG(alloc - ___REFERENCE_TO_BODY, ___FORW);
  *cell = ___TAG(alloc - ___REFERENCE_TO_BODY, ___TYP(obj));

  while (words > 0)
    {
      *alloc++ = *body++;
      words--;
    }

  *to_ptr_p = alloc;
}


static inline void local_nursery_scan_range
   ___P((___processor_state ___ps,
         ___WORD *start,
         ___SIZE_TS count,
         ___WORD *old_lo,
         ___WORD *old_hi,
         ___WORD **to_ptr_p,
         local_nursery_cont_ctx *ctx),
        (___ps,
         start,
         count,
         old_lo,
         old_hi,
         to_ptr_p,
         ctx)
___processor_state ___ps;
___WORD *start;
___SIZE_TS count;
___WORD *old_lo;
___WORD *old_hi;
___WORD **to_ptr_p;
local_nursery_cont_ctx *ctx;)
{
  ___SIZE_TS i;
  for (i = 0; i < count; i++)
    local_nursery_copy_slot (___ps, start + i, old_lo, old_hi, to_ptr_p, ctx);
}


___HIDDEN void local_nursery_scan_captured_stack_chain
   ___P((___processor_state ___ps,
         ___WORD cf,
         ___WORD *old_lo,
         ___WORD *old_hi,
         ___WORD **to_ptr_p,
         local_nursery_cont_ctx *ctx),
        (___ps,
         cf,
         old_lo,
         old_hi,
         to_ptr_p,
         ctx)
___processor_state ___ps;
___WORD cf;
___WORD *old_lo;
___WORD *old_hi;
___WORD **to_ptr_p;
local_nursery_cont_ctx *ctx;)
{
  ___BOOL read_ra_from_fp = 1;
  ___WORD ra1 = 0;

  while (___FIXNUMP(cf) && cf != ___END_OF_CONT_MARKER)
    {
      ___WORD *fp = ___CAST(___WORD*, cf);
      int fs, link;
      ___WORD gcmap;
      ___WORD *nextgcmap = 0;
      ___WORD ra2;
      int idx = 1;

      if (fp < ctx->stack_lo || fp > ctx->stack_hi)
        break;

      if (!local_nursery_mark_stack_word (ctx, fp))
        break;

      if (read_ra_from_fp)
        ra1 = ___FP_STK(fp, -___FRAME_STACK_RA);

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
      if (fp < ctx->stack_lo || fp > ctx->stack_hi)
        break;

      ra2 = ___FP_STK(fp, link + 1);
      if (___FIXNUMP(ra2))
        break;

      for (;;)
        {
          if (gcmap & 1)
            local_nursery_copy_slot (___ps, &___FP_STK(fp, idx), old_lo, old_hi, to_ptr_p, ctx);
          if (idx == fs)
            break;
          if ((idx & (___WORD_WIDTH - 1)) == 0)
            gcmap = *nextgcmap++;
          else
            gcmap >>= 1;
          idx++;
        }

      if (ra2 == ___ps->handler_break)
        {
          ___WORD next_cf = ___FP_STK(fp, -___BREAK_FRAME_NEXT);
          if (___MEM_ALLOCATED(next_cf))
            {
              local_nursery_copy_slot (___ps, &___FP_STK(fp, -___BREAK_FRAME_NEXT),
                                       old_lo, old_hi, to_ptr_p, ctx);
              break;
            }
          cf = next_cf;
          read_ra_from_fp = 1;
        }
      else
        {
          cf = ___CAST(___WORD, fp);
          ra1 = ra2;
          read_ra_from_fp = 0;
        }
    }
}


___HIDDEN void local_nursery_scan_stack
   ___P((___processor_state ___ps,
         ___WORD *old_lo,
         ___WORD *old_hi,
         ___WORD **to_ptr_p,
         local_nursery_cont_ctx *ctx),
        (___ps,
         old_lo,
         old_hi,
         to_ptr_p,
         ctx)
___processor_state ___ps;
___WORD *old_lo;
___WORD *old_hi;
___WORD **to_ptr_p;
local_nursery_cont_ctx *ctx;)
{
  ___WORD *fp = ___ps->fp;
  ___WORD *cur_sb = ___ps->stack_break;

  if (fp != cur_sb)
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
                local_nursery_copy_slot (___ps, &___FP_STK(fp, idx), old_lo, old_hi, to_ptr_p, ctx);
              if (idx == fs)
                break;
              if ((idx & (___WORD_WIDTH - 1)) == 0)
                gcmap = *nextgcmap++;
              else
                gcmap >>= 1;
              idx++;
            }

          if (fp == cur_sb)
            break;

          ra1 = ra2;
        }
    }

  /* Walk any captured stack-frame chain below stack_break inside stack_msection_. */
  for (;;)
    {
      ___WORD next_frame = ___FP_STK(cur_sb, -___BREAK_FRAME_NEXT);
      if (next_frame == ___END_OF_CONT_MARKER)
        break;
      if (___MEM_ALLOCATED(next_frame))
        {
          local_nursery_copy_slot (___ps,
                                   &___FP_STK(cur_sb, -___BREAK_FRAME_NEXT),
                                   old_lo, old_hi, to_ptr_p, ctx);
          break;
        }
      fp = ___CAST(___WORD*, next_frame);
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
                  local_nursery_copy_slot (___ps, &___FP_STK(fp, idx), old_lo, old_hi, to_ptr_p, ctx);
                if (idx == fs)
                  break;
                if ((idx & (___WORD_WIDTH - 1)) == 0)
                  gcmap = *nextgcmap++;
                else
                  gcmap >>= 1;
                idx++;
              }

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


___HIDDEN void local_nursery_cheney_drain
   ___P((___processor_state ___ps,
         ___WORD **scan_p,
         ___WORD *old_lo,
         ___WORD *old_hi,
         ___WORD **to_ptr_p,
         ___BOOL *saw_special_p,
         local_nursery_cont_ctx *ctx),
        (___ps,
         scan_p,
         old_lo,
         old_hi,
         to_ptr_p,
         saw_special_p,
         ctx)
___processor_state ___ps;
___WORD **scan_p;
___WORD *old_lo;
___WORD *old_hi;
___WORD **to_ptr_p;
___BOOL *saw_special_p;
local_nursery_cont_ctx *ctx;)
{
  ___WORD *scan = *scan_p;
  while (scan < *to_ptr_p)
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
            local_nursery_scan_range (___ps,
                                      body + ___CLO_FREEVARS,
                                      words - ___CLO_FREEVARS,
                                      old_lo, old_hi, to_ptr_p, ctx);
          break;

        case ___sSYMBOL:
        case ___sKEYWORD:
          if (words > 0)
            local_nursery_copy_slot (___ps, body, old_lo, old_hi, to_ptr_p, ctx);
          break;

        case ___sWEAK:
          /* Conservatively preserve all local weak slots and force promotion next GC. */
          *saw_special_p = 1;
          ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
          if (words == ___WILL_SIZE)
            {
              local_nursery_scan_range (___ps, body + 1, 2, old_lo, old_hi, to_ptr_p, ctx);
            }
          else
            {
              int flags = ___INT(body[___GCHASHTABLE_FLAGS]);
              ___BOOL track_moved =
                ((flags & ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS) != 0) &&
                ((flags & ___GCHASHTABLE_FLAG_SCHEME_INDEX) == 0);
              int i;
              for (i = ___CAST(int, words) - 2; i >= ___GCHASHTABLE_KEY0; i -= 2)
                {
                  ___SCMOBJ k = body[i];
                  local_nursery_copy_slot (___ps, body + i, old_lo, old_hi, to_ptr_p, ctx);
                  if (track_moved && body[i] != k)
                    body[___GCHASHTABLE_FLAGS] =
                      ___FIXIOR(body[___GCHASHTABLE_FLAGS],
                                ___FIX(___GCHASHTABLE_FLAG_KEY_MOVED));
                }
              for (i = ___CAST(int, words) - 1; i >= ___GCHASHTABLE_VAL0; i -= 2)
                local_nursery_copy_slot (___ps, body + i, old_lo, old_hi, to_ptr_p, ctx);
            }
          break;

        case ___sCONTINUATION:
          /* Pure-local SRFI-226 continuations stay eligible for zero-STW local
           * recycling; only mark saw_special so PLAB promotion skips them. */
          *saw_special_p = 1;
          {
            ___SCMOBJ cf = body[___CONTINUATION_FRAME];
            if (___MEM_ALLOCATED(cf))
              local_nursery_copy_slot (___ps, body + ___CONTINUATION_FRAME, old_lo, old_hi, to_ptr_p, ctx);
            else
              local_nursery_queue_captured_cf (___ps, cf, old_lo, old_hi, to_ptr_p, ctx);
          }
          if (words > 1)
            local_nursery_scan_range (___ps, body + 1, words - 1, old_lo, old_hi, to_ptr_p, ctx);
          break;

        case ___sFRAME:
          {
            int fs, link;
            ___WORD *fp = body + ___FRAME_EXTRA_SLOTS;
            ___WORD ra = body[0];
            ___WORD gcmap;
            ___WORD *nextgcmap = 0;
            int idx = 1;

            *saw_special_p = 1;
            if (ra == ___GSTATE->internal_return)
              {
                ___WORD actual_ra = body[___FRAME_RETI_RA];
                ___RETI_GET_FS_LINK_GCMAP(actual_ra, fs, link, gcmap, nextgcmap)
              }
            else
              {
                ___RETN_GET_FS_LINK_GCMAP(ra, fs, link, gcmap, nextgcmap)
              }

            fp += fs;
            local_nursery_copy_slot (___ps, &___FP_STK(fp, link + 1), old_lo, old_hi, to_ptr_p, ctx);
            for (;;)
              {
                if (gcmap & 1)
                  local_nursery_copy_slot (___ps, &___FP_STK(fp, idx), old_lo, old_hi, to_ptr_p, ctx);
                if (idx == fs)
                  break;
                if ((idx & (___WORD_WIDTH - 1)) == 0)
                  gcmap = *nextgcmap++;
                else
                  gcmap >>= 1;
                idx++;
              }
          }
          break;

        default:
          local_nursery_scan_range (___ps, body, words, old_lo, old_hi, to_ptr_p, ctx);
          break;
        }

      scan = body + words;
    }
  *scan_p = scan;
}


/*
 * Check whether global Major GC phase progression or allocation-paced SATB
 * anti-starvation requires a global STW cut instead of staying purely local.
 */
___HIDDEN ___BOOL local_nursery_must_yield_for_major
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___WORD phase;

  ___gc_poll_async_major_handshake (___ps, 1);
  phase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);

  if (phase == ___GC_MAJOR_IM_SYNC1 ||
      phase == ___GC_MAJOR_IM_SYNC2 ||
      phase == ___GC_MAJOR_RM_SYNC2)
    return 0;

  if (phase == ___GC_MAJOR_RM_SYNC1)
    return (___WORD_LOAD_ACQUIRE(&___vms->mem.major_hs_rm1_ready_) != 0);

  if (phase == ___GC_MAJOR_CONCURRENT_MARK)
    {
      major_mark_step (___ps, major_mutator_mark_budget (___vms));
      if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) == 0)
        (void)major_async_try_initiate_rm (___ps, 1);
      return 0;
    }

  if (phase == ___GC_MAJOR_CONCURRENT_SWEEP)
    {
      major_sweep_step (___ps, 2);
      if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_SWEEP &&
          major_sweep_is_complete (___vms) &&
          !major_async_try_finalize_sweep (___ps))
        return 1;
      return 0;
    }

  if (phase == ___GC_MAJOR_IDLE && ___vms->mem.major_deferred_compact_pending_ != 0)
    return 1;

  /* Periodically flush local zero-STW reclaimed words into minor_young_words_since_major_
   * BEFORE checking major_async_should_start_im_ex so multi-threaded local runs start
   * off-STW Concurrent SATB while workers are active instead of deferring a synchronous
   * Major pause onto the last unparked thread, while preserving `did_two_section_flush`
   * for the idle-heap contraction & K-step cooldown gate below. */
  {
    ___BOOL did_two_section_flush = 0;
    if (phase == ___GC_MAJOR_IDLE &&
        ___ps->mem.local_young_reclaimed_words_ >= (___CAST(___SIZE_TS, ___MSECTION_SIZE) << 1))
      {
        ___SIZE_TS flush_w = ___ps->mem.local_young_reclaimed_words_;
        ___ps->mem.local_young_reclaimed_words_ = 0;
        did_two_section_flush = 1;
        if (___vms->mem.nb_msections_mature_ > 0)
          {
#ifndef ___SINGLE_THREADED_VMS
            ___WORD_FETCH_ADD_RELEASE(&___vms->mem.minor_young_words_since_major_,
                                      ___CAST(___WORD, flush_w));
#else
            ___vms->mem.minor_young_words_since_major_ += ___CAST(___WORD, flush_w);
#endif
          }
      }

    {
      int l2_secs = (___vms->mem.l2_sections_ > 0) ? ___vms->mem.l2_sections_ : 1;
      int satb_floor = gc_policy_satb_min_mature_sections (l2_secs);
      int cap_secs = gc_policy_heap_cap_sections (
        ___GSTATE->setup_params.max_heap,
        gc_occupied_words_still_load (___vms));
      int total_secs = (___vms->mem.the_msections_ != 0)
                       ? ___vms->mem.the_msections_->nb_sections
                       : ___vms->mem.nb_msections_mature_;
      ___BOOL evac_tight = gc_policy_bounded_evac_tight_pressure (
        ___GSTATE->setup_params.max_heap,
        cap_secs,
        total_secs,
        ___vms->mem.nb_msections_mature_,
        ___vms->mem.nb_msections_survivor_,
        ___vms->processor_count);
      ___BOOL allow_single_async =
        (___vms->processor_count > 1 && !evac_tight);

      /* Idle-heap contraction & cooldown anti-starvation: evaluate BEFORE
       * major_async_should_start_im_ex so small-L2 platforms (l2_secs == 1,
       * min_pacing == 2 sections) never preempt K-step resize_heap contraction
       * with non-shrinking asynchronous SATB cycles. */
      if (phase == ___GC_MAJOR_IDLE &&
          !___GSTATE->mem.min_heap_explicit &&
          ___vms->mem.the_msections_ != 0 &&
          (did_two_section_flush ||
           ___ps->mem.local_young_reclaimed_words_ >= (___CAST(___SIZE_TS, ___MSECTION_SIZE) << 1)))
        {
          int active_secs =
            ___vms->mem.nb_msections_mature_ +
            ___vms->mem.nb_msections_survivor_ +
            gc_int_load_relaxed (&___vms->mem.nb_msections_assigned_) +
            gc_smp_nursery_headroom (___vms->processor_count);
          if (gc_policy_local_nursery_must_yield_contraction
                (___vms->mem.the_msections_->nb_sections,
                 active_secs,
                 l2_secs,
                 ___vms->mem.nb_msections_mature_,
                 ___vms->mem.low_water_streak_,
                 ___vms->mem.high_survival_streak_,
                 ___vms->mem.major_sweep_collapsed_ != 0))
            {
              ___SIZE_TS flush_w = ___ps->mem.local_young_reclaimed_words_;
              if (flush_w > 0)
                {
                  ___ps->mem.local_young_reclaimed_words_ = 0;
#ifndef ___SINGLE_THREADED_VMS
                  ___WORD_FETCH_ADD_RELEASE(&___vms->mem.minor_young_words_since_major_,
                                            ___CAST(___WORD, flush_w));
#else
                  ___vms->mem.minor_young_words_since_major_ += ___CAST(___WORD, flush_w);
#endif
                }
              return 1;
            }
        }

      if (phase == ___GC_MAJOR_IDLE &&
          major_async_should_start_im_ex (___vms, allow_single_async))
        {
          if (___ps->mem.local_young_reclaimed_words_ > 0)
            {
              ___SIZE_TS flush_w = ___ps->mem.local_young_reclaimed_words_;
              ___ps->mem.local_young_reclaimed_words_ = 0;
#ifndef ___SINGLE_THREADED_VMS
              ___WORD_FETCH_ADD_RELEASE(&___vms->mem.minor_young_words_since_major_,
                                        ___CAST(___WORD, flush_w));
#else
              ___vms->mem.minor_young_words_since_major_ += ___CAST(___WORD, flush_w);
#endif
            }
          if (major_async_try_initiate_im_ex (___ps, 1, allow_single_async))
            return 0;
        }

      /* Single-active fallback pacing (respecting immortal-heap backoff and unified
       * non-moving Immix / compaction selection in major_gc_piggyback_at_minor_end). */
      if (phase == ___GC_MAJOR_IDLE &&
          ___vms->mem.major_evac_pending_ == 0 &&
          !gc_policy_allow_concurrent_satb (___vms->processor_count,
                                            ___sync_active_mutator_count (___vms)))
        {
          ___SIZE_TS still_w = gc_occupied_words_still_load (___vms);
          int eff_mat = gc_immix_effective_mature_sections_vmstate (___vms);
          ___BOOL has_mature_pacing =
            gc_policy_has_mature_pacing_work (eff_mat,
                                              ___vms->mem.occupied_words_mature_movable_,
                                              still_w,
                                              l2_secs);
          if (has_mature_pacing)
            {
              ___SIZE_TS total_mature =
                ___vms->mem.occupied_words_mature_movable_ + still_w;
              ___BOOL has_wills = 0;
              int wp;
              for (wp = 0; wp < ___vms->processor_count; wp++)
                {
                  ___processor_state wps = ___PSTATE_FROM_PROCESSOR_ID(wp, ___vms);
                  if (___UNTAG(wps->mem.nonexecutable_wills_) != 0 ||
                      ___UNTAG(wps->mem.executable_wills_) != 0)
                    {
                      has_wills = 1;
                      break;
                    }
                }
              {
                unsigned int idle_bk = gc_policy_effective_major_backoff
                  (___vms->mem.occupied_words_mature_movable_,
                   still_w,
                   ___vms->mem.major_confirmed_live_words_,
                   ___vms->mem.major_confirmed_still_words_,
                   ___vms->mem.major_idle_backoff_,
                   has_wills);
                ___SIZE_TS pacing_thresh = (total_mature << 2) << idle_bk;
                ___SIZE_TS min_pacing =
                  gc_policy_major_min_pacing_words (l2_secs, 0) << idle_bk;
                ___SIZE_TS total_churn =
                  ___CAST(___SIZE_TS, ___WORD_LOAD_ACQUIRE(&___vms->mem.minor_young_words_since_major_)) +
                  ___ps->mem.local_young_reclaimed_words_;
                if (pacing_thresh < min_pacing)
                  pacing_thresh = min_pacing;
                if (total_churn >= pacing_thresh)
                  {
                    ___SIZE_TS flush_w = ___ps->mem.local_young_reclaimed_words_;
                    ___ps->mem.local_young_reclaimed_words_ = 0;
#ifndef ___SINGLE_THREADED_VMS
                    ___WORD_FETCH_ADD_RELEASE(&___vms->mem.minor_young_words_since_major_,
                                              ___CAST(___WORD, flush_w));
#else
                    ___vms->mem.minor_young_words_since_major_ += ___CAST(___WORD, flush_w);
#endif
                    return 1;
                  }
              }
            }
        }
    }
  }

  return 0;
}


static inline ___BOOL gc_contraction_or_major_cut_due
   ___P((___virtual_machine_state ___vms), ());

static inline ___BOOL gc_multi_mutator_young_budget_reached
   ___P((___virtual_machine_state ___vms), ());

/*
 * Spill a core whose private half-section declined zero-STW local collection
 * onto the VM's remaining young Eden budget before falling back to a global
 * STW Minor GC. Eliminates 299 KiB global STW micro-GC storms while strictly
 * preserving multi-mutator L2 nursery caps and bounded-heap headroom.
 */
___HIDDEN ___BOOL local_nursery_try_spill_to_eden
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);

  if (words_still_objs_deferred > (___MSECTION_SIZE >> 1) ||
      heap_msection == 0 ||
      heap_msection == stack_msection ||
      heap_msection->gc_gen != 0 ||
      heap_msection->gc_full_span != 0)
    return 0;

  alloc_heap_ptr = ___ps->hp;
  alloc_stack_ptr = ___ps->fp;

  if (alloc_heap_ptr <= alloc_heap_limit - ___MSECTION_FUDGE)
    return 0;

  if (gc_contraction_or_major_cut_due (___vms) ||
      (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_SWEEP &&
       major_sweep_is_complete (___vms)))
    return 0;

  {
    ___msection *ms = msection_free_list;
    if (stack_msection != heap_msection && ms != NULL)
      {
        msection_free_list = ___CAST(___msection*, ms->base[0]);
        set_heap_msection (___ps, ms);
        ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
        gc_bool_store_relaxed (&gc_triggered_by_limit, 0);
        prepare_mem_pstate (___ps);
        return 1;
      }
  }

  ALLOC_MEM_LOCK();
  if (!gc_multi_mutator_young_budget_reached (___vms) &&
      compute_free_msection_pool_words() >= ___MSECTION_SIZE &&
      compute_free_heap_space_approximately() >= ___MSECTION_SIZE)
    {
      next_heap_msection_without_locking (___ps);
      ALLOC_MEM_UNLOCK();
      ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
      gc_bool_store_relaxed (&gc_triggered_by_limit, 0);
      prepare_mem_pstate (___ps);
      return 1;
    }
  ALLOC_MEM_UNLOCK();
  return 0;
}


/*
 * Attempt a NO-GLOBAL-STW per-core local nursery collection inside
 * ___garbage_collect strictly BEFORE on_all_processors.
 * Returns 1 if local collection succeeded (caller skips global STW entirely);
 * returns 0 to fall through to global STW Minor/Full GC.
 */
___BOOL ___gc_try_local_nursery_collect
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___msection *sec = heap_msection;
  ___WORD *old_lo;
  ___WORD *old_hi;
  ___SIZE_TS new_offset;
  ___WORD *new_lo;
  ___WORD *new_hi;
  ___WORD *to_ptr;
  ___SIZE_TS before_words;
  ___SIZE_TS surv_words;
  ___SIZE_TS reclaimed_words;
  ___BOOL saw_special = 0;

  if (!___ps->mem.gc_local_eligible_)
    {
      /* When multi-mutator L2 nursery budgeting triggers Minor GC directly from
       * ___heap_limit before its post-refill slice, advance one cooperative
       * off-STW handshake / concurrent mark or sweep slice here with registers
       * already flushed and zero sibling processors paused. */
      if (___vms->processor_count > 1 &&
          gc_bool_load_relaxed (&gc_triggered_by_limit) != 0)
        {
          ___WORD mphase;
          ___gc_poll_async_major_handshake (___ps, 1);
          mphase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
          if (mphase == ___GC_MAJOR_CONCURRENT_MARK)
            {
              major_mark_step (___ps, major_mutator_mark_budget (___vms));
              if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_mark_quiescence_) == 0)
                (void)major_async_try_initiate_rm (___ps, 1);
            }
          else if (mphase == ___GC_MAJOR_CONCURRENT_SWEEP)
            {
              major_sweep_step (___ps, 4);
              if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_SWEEP &&
                  major_sweep_is_complete (___vms))
                (void)major_async_try_finalize_sweep (___ps);
            }
        }
      return 0;
    }

  ___ps->mem.gc_local_eligible_ = 0;

  if (___WORD_LOAD_RELAXED(&___ps->mem.local_young_escaped_) != 0 ||
      ___ps->mem.young_still_has_ptrs_ != 0 ||
      words_still_objs_deferred > (___MSECTION_SIZE >> 1) ||
      sec == 0 ||
      sec == stack_msection ||
      sec->gc_gen != 0 ||
      sec->gc_full_span != 0)
    return local_nursery_try_spill_to_eden (___ps);

  if (!local_nursery_private_roots_valid (___ps))
    {
      ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
      return local_nursery_try_spill_to_eden (___ps);
    }

  /* Reject if local nursery bounds are invalid, if any will head sits inside
   * [old_lo, old_hi), or if break frame next link is an uncopied raw stack
   * pointer (below stack_break). Heap-allocated ___sFRAME break links inside
   * [old_lo, old_hi) are copied and updated safely in place below. */
  old_lo = alloc_heap_start;
  old_hi = ___ps->hp;
  if (old_hi <= old_lo || old_hi > old_lo + (___MSECTION_SIZE >> 1))
    return local_nursery_try_spill_to_eden (___ps);

  if ((___UNTAG(nonexecutable_wills) != 0 &&
       ___UNTAG(nonexecutable_wills) >= old_lo &&
       ___UNTAG(nonexecutable_wills) < old_hi) ||
      (___UNTAG(executable_wills) != 0 &&
       ___UNTAG(executable_wills) >= old_lo &&
       ___UNTAG(executable_wills) < old_hi))
    return local_nursery_try_spill_to_eden (___ps);

  if (!local_nursery_stack_chain_valid (___ps))
    return local_nursery_try_spill_to_eden (___ps);

  /* Yield for a single global cut whenever Major GC pacing or phase completion is due. */
  if (local_nursery_must_yield_for_major (___ps))
    return 0;

  /* Re-verify after ___gc_poll_async_major_handshake inside must_yield_for_major:
   * an async IM_SYNC1/IM_SYNC2 transition may have just armed SATB and escaped
   * dirty core-private roots! */
  if (___WORD_LOAD_RELAXED(&___ps->mem.local_young_escaped_) != 0 ||
      !local_nursery_private_roots_valid (___ps))
    {
      ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
      return local_nursery_try_spill_to_eden (___ps);
    }

  /* Execute lock-free, core-private half-flip Cheney collection! */
  before_words = ___CAST(___SIZE_TS, old_hi - old_lo);
  new_offset = (___MSECTION_SIZE >> 1) - sec->active_offset;
  new_lo = sec->base + new_offset;
  new_hi = new_lo + (___MSECTION_SIZE >> 1);
  to_ptr = new_lo;

  {
    local_nursery_cont_ctx cont_ctx;
    ___WORD *cheney_scan = new_lo;
    cont_ctx.stack_lo = alloc_stack_limit;
    cont_ctx.stack_hi = alloc_stack_start;
    cont_ctx.bitmap_init = 0;
    cont_ctx.saw_special = 0;
    cont_ctx.pending_top = 0;

    local_nursery_scan_range (___ps, ___ps->r,
                              sizeof(___ps->r) / sizeof(*___ps->r),
                              old_lo, old_hi, &to_ptr, &cont_ctx);
    local_nursery_scan_range (___ps, ___ps->saved,
                              sizeof(___ps->saved) / sizeof(*___ps->saved),
                              old_lo, old_hi, &to_ptr, &cont_ctx);
    local_nursery_scan_range (___ps, ___ps->type_cache,
                              sizeof(___ps->type_cache) / sizeof(*___ps->type_cache),
                              old_lo, old_hi, &to_ptr, &cont_ctx);
    /* Do not scan ___PROCESSOR_SCMOBJ(___ps) here: sibling SMP processors may
     * concurrently mutate its queue/lock/interrupt slots, and local_young_escaped_==0
     * guarantees no pointer to [old_lo, old_hi) was published into any off-nursery
     * or processor root slot (including ___CURRENTTHREADSET and ___GLOBALVARSET).
     * Core-private execution slots on ___CURRENTTHREAD (denv/cache1..3) and its
     * pinned mature SRFI-226 control-state (tc, win_slots, mark_slots) are scanned
     * explicitly below when local_private_dirty_ != 0. */
    if (___ps->stack_break != alloc_stack_start - ___FIRST_BREAK_FRAME_SPACE)
      saw_special = 1;

    if (___ps->mem.local_private_dirty_ != 0)
      {
        ___SCMOBJ cur = ___CURRENTTHREAD;
        ___SCMOBJ tc = ___ps->mem.local_private_tc_;
        if (___MEM_ALLOCATED(cur) && ___HD_TYP(___HEADER(cur)) == ___MOVABLE1)
          local_nursery_scan_range (___ps, &___THREAD_DENV_FIELD(cur),
                                    ___THREAD_DENV_CACHE3 - ___THREAD_DENV + 1,
                                    old_lo, old_hi, &to_ptr, &cont_ctx);
        if (tc != 0 && ___MEM_ALLOCATED(tc))
          {
            ___WORD tch = ___HEADER(tc);
            if (___HD_TYP(tch) == ___MOVABLE1 &&
                ___HD_SUBTYPE(tch) == ___sSTRUCTURE)
              {
                ___SIZE_TS tc_words = ___HD_WORDS(tch);
                ___WORD nslots = ___WORD_LOAD_ACQUIRE(&___vms->mem.tc_private_vec_slot_count_);
                ___WORD k;
                if (tc_words > 1)
                  local_nursery_scan_range (___ps, &___FIELD(STRUCTURE, tc, 1),
                                            tc_words - 1,
                                            old_lo, old_hi, &to_ptr, &cont_ctx);
                for (k = 0; k < nslots; k++)
                  {
                    ___WORD vslot = ___vms->mem.tc_private_vec_slots_[k];
                    if (vslot > 0 && ___CAST(___SIZE_TS, vslot) < tc_words)
                      {
                        ___SCMOBJ child = ___FIELD(STRUCTURE, tc, vslot);
                        if (___MEM_ALLOCATED(child) &&
                            ___HD_TYP(___HEADER(child)) == ___MOVABLE1 &&
                            ___HD_SUBTYPE(___HEADER(child)) == ___sVECTOR)
                          local_nursery_scan_range (___ps, ___BODY_AS(child, ___tVECTOR),
                                                    ___HD_WORDS(___HEADER(child)),
                                                    old_lo, old_hi, &to_ptr, &cont_ctx);
                      }
                  }
              }
          }
      }
    local_nursery_scan_stack (___ps, old_lo, old_hi, &to_ptr, &cont_ctx);
    for (;;)
      {
        local_nursery_cheney_drain (___ps, &cheney_scan, old_lo, old_hi, &to_ptr, &saw_special, &cont_ctx);
        if (cont_ctx.pending_top == 0)
          break;
        while (cont_ctx.pending_top > 0)
          {
            ___WORD cf = cont_ctx.pending[--cont_ctx.pending_top];
            local_nursery_scan_captured_stack_chain (___ps, cf, old_lo, old_hi, &to_ptr, &cont_ctx);
          }
      }
    if (cont_ctx.saw_special)
      saw_special = 1;
  }

  surv_words = ___CAST(___SIZE_TS, to_ptr - new_lo);
  reclaimed_words = (before_words > surv_words) ? (before_words - surv_words) : 0;

  /* Commit flipped half as active local nursery. */
  sec->active_offset = new_offset;
  alloc_heap_start = new_lo;
  alloc_heap_ptr = to_ptr;
  alloc_heap_limit = new_hi;
  alloc_stack_ptr = ___ps->fp;

  /* Account allocated bytes accurately and propagate reclaimed churn to Major pacing. */
  bytes_allocated_minus_occupied += ___CAST(___F64, reclaimed_words) * ___WS * 2.0;
  ___gc_atomic_u64_fetch_add_relaxed (
    &___vms->mem.vm_local_alloc_since_gc_bytes_,
    ___CAST(___U64, reclaimed_words) * ___WS * 2u);
  ___ps->mem.local_young_reclaimed_words_ += reclaimed_words;
  if (___ps->mem.local_young_reclaimed_words_ >= (___CAST(___SIZE_TS, ___MSECTION_SIZE) << 2))
    {
      ___SIZE_TS flush_w = ___ps->mem.local_young_reclaimed_words_;
      ___ps->mem.local_young_reclaimed_words_ = 0;
#ifndef ___SINGLE_THREADED_VMS
      ___WORD_FETCH_ADD_RELEASE(&___vms->mem.minor_young_words_since_major_,
                                ___CAST(___WORD, flush_w));
#else
      ___vms->mem.minor_young_words_since_major_ += ___CAST(___WORD, flush_w);
#endif
    }

  /* Two-step infant-mortality filter + Core-Private Mature PLAB promotion:
   *   - Low survival (<=25%): reset streak and stay purely in local nursery.
   *   - First moderate survival (25%..50%, headroom intact): stay in local
   *     nursery for one more cycle (`local_high_surv_streak_++`) so short-lived
   *     working sets die for free without prematurely tenuring into Mature.
   *   - Persistent survival (streak >= 1) or >50% / fudge-tight: promote directly
   *     into core P's bounded 1-section Mature PLAB (zero global STW!). When PLAB
   *     is disabled (e.g. tight max_heap > 50% full), spill to the multi-section
   *     young nursery and trigger STW Minor GC once the nursery budget fills. */
  if (surv_words > (___MSECTION_SIZE >> 3) ||
      to_ptr > new_hi - 2 * ___MSECTION_FUDGE)
    {
      ___BOOL must_promote =
        (___ps->mem.local_high_surv_streak_ >= 1u) ||
        (surv_words > (___MSECTION_SIZE >> 2)) ||
        (to_ptr > new_hi - 2 * ___MSECTION_FUDGE);

      if (must_promote)
        {
          if (!saw_special &&
              words_prev_msections == 0 &&
              ___WORD_LOAD_RELAXED(&___ps->mem.local_young_escaped_) == 0 &&
              local_nursery_try_promote_to_plab (___ps, new_lo, to_ptr, surv_words))
            {
              ___ps->mem.local_high_surv_streak_ = 0;
              alloc_heap_ptr = new_lo;
              ___ps->hp = new_lo;
              ___ps->heap_limit = new_hi - ___MSECTION_FUDGE;
              gc_bool_store_relaxed (&gc_triggered_by_limit, 0);
              return 1;
            }
          ___ps->mem.local_window_high_surv_ = 1;
          ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
        }
      else
        {
          ___ps->mem.local_high_surv_streak_++;
        }
    }
  else
    {
      ___ps->mem.local_high_surv_streak_ = 0;
    }

  gc_bool_store_relaxed (&gc_triggered_by_limit, 0);

  /* Restore GVM heap pointer & limit with guaranteed fudge headroom (0 locks!). */
  ___ps->hp = alloc_heap_ptr;
  ___ps->heap_limit = alloc_heap_limit - ___MSECTION_FUDGE;
  if (___ps->hp >= ___ps->heap_limit)
    {
      ___ps->mem.local_window_high_surv_ = 1;
      ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
      /* Spill to a fresh young section if VM nursery budget remains, avoiding
       * a premature 500 KiB global STW GC when building medium-lived trees. */
      return local_nursery_try_spill_to_eden (___ps);
    }

  return 1;
}

/*---------------------------------------------------------------------------*/

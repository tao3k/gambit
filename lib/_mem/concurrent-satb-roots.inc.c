/*---------------------------------------------------------------------------*/

/*
 * Asynchronous Handshake Root Seeding & Read-Only Young-Graph Tracing
 *
 * Replaces linear young-nursery walking (which is unsafe across Gambit's
 * speculative `___hp += words` bump holes in `##bignum.make` and wastes time
 * scanning dead young garbage) with a bounded, read-only root-graph DFS over
 * reachable young objects (`sec->gc_gen == 0`). If the bounded worklist or
 * visited table overflows, `major_hs_saw_prev_young_` is latched fail-closed
 * so the next Minor GC / Remark Phase A seeds promoted post-snapshot objects.
 */

#define ___GC_HS_YOUNG_STACK_CAP 512u
#define ___GC_HS_YOUNG_VIS_CAP   2048u /* power of 2 */
#define ___GC_HS_YOUNG_VIS_MASK  (___GC_HS_YOUNG_VIS_CAP - 1u)

typedef struct major_hs_young_ctx_struct
  {
    ___virtual_machine_state vms;
    ___processor_state dst_ps;
    ___SCMOBJ stack[___GC_HS_YOUNG_STACK_CAP];
    unsigned int sp;
    ___UWORD visited[___GC_HS_YOUNG_VIS_CAP];
    ___BOOL overflow;
  } major_hs_young_ctx;


static inline void major_hs_visit_obj
   ___P((major_hs_young_ctx *ctx,
         ___SCMOBJ obj),
        (ctx,
         obj)
major_hs_young_ctx *ctx;
___SCMOBJ obj;)
{
  ___WORD *hdr_ptr;
  ___msection *sec;
  ___UWORD key;
  unsigned int slot;
  unsigned int probe;

  if (!___MEM_ALLOCATED(obj))
    return;

  /* Mark snapshotted mature movable & mature still targets directly. */
  major_mark_obj (ctx->vms, ctx->dst_ps, obj);

  hdr_ptr = ___BODY0(obj) - 1;
  sec = gc_radix_lookup_msection (ctx->vms, hdr_ptr);
  if (sec == 0 || sec->gc_gen != 0)
    return;

  key = ___CAST(___UWORD, hdr_ptr);
  slot = ___CAST(unsigned int, ((key >> 3) * 11400714819323198485ULL) >> 53)
         & ___GC_HS_YOUNG_VIS_MASK;
  for (probe = 0; probe < 16u; probe++)
    {
      unsigned int idx = (slot + probe) & ___GC_HS_YOUNG_VIS_MASK;
      ___UWORD cur = ctx->visited[idx];
      if (cur == key)
        return;
      if (cur == 0)
        {
          if (ctx->sp >= ___GC_HS_YOUNG_STACK_CAP)
            {
              ctx->overflow = 1;
              return;
            }
          ctx->visited[idx] = key;
          ctx->stack[ctx->sp++] = obj;
          return;
        }
    }

  ctx->overflow = 1;
}


static inline ___BOOL major_hs_trace_slot
   ___P((major_hs_young_ctx *ctx,
         ___WORD *hdr_ptr,
         ___WORD *orig_head_io,
         ___SIZE_TS *words_io,
         ___WORD *slot_ptr),
        (ctx,
         hdr_ptr,
         orig_head_io,
         words_io,
         slot_ptr)
major_hs_young_ctx *ctx;
___WORD *hdr_ptr;
___WORD *orig_head_io;
___SIZE_TS *words_io;
___WORD *slot_ptr;)
{
  ___SCMOBJ val = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, slot_ptr));
  if (___MEM_ALLOCATED(val))
    {
      ___WORD cur_head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr));
      if (cur_head != *orig_head_io)
        {
          ___SIZE_TS cur_words;
          ___SIZE_TS slot_off;
          if (___TESTTYPE(cur_head, ___FORW))
            return 0;
          cur_words = ___HD_WORDS(cur_head);
          slot_off = ___CAST(___SIZE_TS, slot_ptr - (hdr_ptr + 1));
          *orig_head_io = cur_head;
          if (words_io != 0 && cur_words < *words_io)
            *words_io = cur_words;
          if (slot_off >= cur_words)
            return 0;
        }
      major_hs_visit_obj (ctx, val);
    }
  return 1;
}


___HIDDEN void major_hs_scan_obj_fields
   ___P((major_hs_young_ctx *ctx,
         ___SCMOBJ obj),
        (ctx,
         obj)
major_hs_young_ctx *ctx;
___SCMOBJ obj;)
{
  ___WORD *body = ___BODY0(obj);
  ___WORD *hdr_ptr = body - 1;
  ___WORD head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr));
  ___SIZE_TS words;
  int subtype;
  ___SIZE_TS i;

  if (___TESTTYPE(head, ___FORW))
    return;

  words = ___HD_WORDS(head);
  subtype = ___HD_SUBTYPE(head);
  if (!___subtype_has_scmobj_ptrs(subtype))
    return;

  switch (subtype)
    {
    case ___sPAIR:
      major_hs_visit_obj (ctx, ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &body[0])));
      major_hs_visit_obj (ctx, ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &body[1])));
      break;

    case ___sWEAK:
      /* Any reachable young weak table or will forbids zero-STW Remark skip. */
      ___WORD_STORE_RELEASE(&ctx->vms->mem.major_hs_saw_prev_young_, 1);
      if (words == ___WILL_SIZE)
        {
          (void)major_hs_trace_slot (ctx, hdr_ptr, &head, 0, &body[___WILL_ACTION]);
        }
      else
        {
          ___VOLATILE ___WORD *flags_ptr =
            ___CAST(___VOLATILE ___WORD*, &body[___GCHASHTABLE_FLAGS]);
          ___WORD flags_w;
          ___BOOL pinned = 0;
          int flags;
          int k;

#ifndef ___SINGLE_THREADED_VMS
          for (;;)
            {
              flags_w = ___WORD_LOAD_ACQUIRE(flags_ptr);
              if (!___FIXZEROP(___FIXAND(flags_w,
                                         ___FIX(___GCHASHTABLE_FLAG_REHASHING))))
                {
                  ___CPU_RELAX();
                  continue;
                }
              if (___WORD_CAS_ACQUIRE(flags_ptr,
                                      flags_w,
                                      ___FIXADD(flags_w, ___FIX(___GCHASHTABLE_CURSOR_UNIT))))
                {
                  pinned = 1;
                  break;
                }
            }
#else
          flags_w = *flags_ptr;
#endif
          flags = ___INT(flags_w);
          if ((flags & ___GCHASHTABLE_FLAG_WEAK_KEYS) == 0 &&
              (flags & ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS) != 0)
            {
              for (k = ___CAST(int, words) - 2; k >= ___GCHASHTABLE_KEY0; k -= 2)
                if (!major_hs_trace_slot (ctx, hdr_ptr, &head, 0, &body[k]))
                  break;
            }
          if ((flags & ___GCHASHTABLE_FLAG_WEAK_VALS) == 0)
            {
              for (k = ___CAST(int, words) - 1; k >= ___GCHASHTABLE_VAL0; k -= 2)
                if (!major_hs_trace_slot (ctx, hdr_ptr, &head, 0, &body[k]))
                  break;
            }
#ifndef ___SINGLE_THREADED_VMS
          if (pinned)
            ___WORD_FETCH_ADD_RELEASE(flags_ptr,
                                      -___FIX(___GCHASHTABLE_CURSOR_UNIT));
#else
          (void)pinned;
#endif
        }
      break;

    case ___sSYMBOL:
    case ___sKEYWORD:
      (void)major_hs_trace_slot (ctx, hdr_ptr, &head, 0, &body[0]);
      break;

    case ___sCONTINUATION:
      {
        ___SCMOBJ cf = ___WORD_LOAD_ACQUIRE(
          ___CAST(___VOLATILE ___WORD*, &body[___CONTINUATION_FRAME]));
        if (___MEM_ALLOCATED(cf))
          (void)major_hs_trace_slot (ctx, hdr_ptr, &head, 0, &body[___CONTINUATION_FRAME]);
        else if (___FIXNUMP(cf) && cf != ___END_OF_CONT_MARKER)
          {
            ___WORD_STORE_RELEASE(&ctx->vms->mem.major_saw_stack_cont_, 1);
            ___WORD_STORE_RELEASE(&ctx->vms->mem.major_hs_saw_prev_young_, 1);
          }
        for (i = 1; i < words; i++)
          if (!major_hs_trace_slot (ctx, hdr_ptr, &head, &words, &body[i]))
            break;
      }
      break;

    case ___sFRAME:
      {
        int fs, link;
        ___WORD *fp = body + ___FRAME_EXTRA_SLOTS;
        ___WORD ra = body[0];
        ___WORD gcmap;
        ___WORD *nextgcmap = 0;
        int idx = 1;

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
        (void)major_hs_trace_slot (ctx, hdr_ptr, &head, 0, &___FP_STK(fp, link + 1));
        for (;;)
          {
            if (gcmap & 1)
              (void)major_hs_trace_slot (ctx, hdr_ptr, &head, 0, &___FP_STK(fp, idx));
            if (idx == fs)
              break;
            if ((idx & (___WORD_WIDTH - 1)) == 0)
              gcmap = *nextgcmap++;
            else
              gcmap >>= 1;
            idx++;
          }
        (void)major_hs_trace_slot (ctx, hdr_ptr, &head, 0, &body[0]);
      }
      break;

    case ___sPROCEDURE:
      for (i = ___CLO_FREEVARS; i < words; i++)
        if (!major_hs_trace_slot (ctx, hdr_ptr, &head, &words, &body[i]))
          break;
      break;

    default:
      for (i = 0; i < words; i++)
        if (!major_hs_trace_slot (ctx, hdr_ptr, &head, &words, &body[i]))
          break;
      break;
    }
}


___HIDDEN void major_hs_drain_young_ctx
   ___P((major_hs_young_ctx *ctx),
        (ctx)
major_hs_young_ctx *ctx;)
{
  while (ctx->sp > 0)
    major_hs_scan_obj_fields (ctx, ctx->stack[--ctx->sp]);

  if (ctx->overflow)
    ___WORD_STORE_RELEASE(&ctx->vms->mem.major_hs_saw_prev_young_, 1);
}


/* Linearly scan a tightly packed copy-built span (PLAB or Survivor) for mature & young edges. */
___HIDDEN void major_hs_scan_msection_span
   ___P((major_hs_young_ctx *ctx,
         ___WORD *lo,
         ___WORD *hi),
        (ctx,
         lo,
         hi)
major_hs_young_ctx *ctx;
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
        major_hs_scan_obj_fields (ctx,
                                  ___TAG(p + 1 - ___REFERENCE_TO_BODY, ___tSUBTYPED));
      p += 1 + words;
    }
}


/* Read-only stack root seeding outside STW using live flushed src_ps->fp. */
___HIDDEN void major_hs_seed_continuation
   ___P((major_hs_young_ctx *ctx,
         ___processor_state src_ps),
        (ctx,
         src_ps)
major_hs_young_ctx *ctx;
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
                major_hs_visit_obj (ctx, ___FP_STK(fp, idx));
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
      ___WORD cf = ___FP_STK(stack_break, -___BREAK_FRAME_NEXT);
      ___BOOL read_ra_from_fp = 1;
      ___WORD ra1 = 0;
      while (___FIXNUMP(cf) && cf != ___END_OF_CONT_MARKER)
        {
          ___WORD *sfp = ___CAST(___WORD*, cf);
          int fs, link;
          ___WORD gcmap;
          ___WORD *nextgcmap = 0;
          ___WORD ra2;
          int idx = 1;

          if (read_ra_from_fp)
            ra1 = ___FP_STK(sfp, -___FRAME_STACK_RA);

          if (ra1 == ___GSTATE->internal_return)
            {
              ___WORD actual_ra = ___FP_STK(sfp, ___RETI_RA);
              ___RETI_GET_FS_LINK_GCMAP(actual_ra, fs, link, gcmap, nextgcmap)
            }
          else
            {
              ___RETN_GET_FS_LINK_GCMAP(ra1, fs, link, gcmap, nextgcmap)
            }

          ___FP_ADJFP(sfp, -___FRAME_SPACE(fs))
          ra2 = ___FP_STK(sfp, link + 1);

          if (___FIXNUMP(ra2))
            {
              major_hs_visit_obj (ctx, ___TAG(___UNTAG_AS(ra2, ___tFIXNUM), ___tSUBTYPED));
              cf = ___END_OF_CONT_MARKER;
              break;
            }

          for (;;)
            {
              if (gcmap & 1)
                major_hs_visit_obj (ctx, ___FP_STK(sfp, idx));
              if (idx == fs)
                break;
              if ((idx & (___WORD_WIDTH - 1)) == 0)
                gcmap = *nextgcmap++;
              else
                gcmap >>= 1;
              idx++;
            }

          if (ra2 == ___GSTATE->handler_break)
            {
              cf = ___FP_STK(sfp, -___BREAK_FRAME_NEXT);
              read_ra_from_fp = 1;
            }
          else
            {
              cf = ___CAST(___WORD, sfp);
              ra1 = ra2;
              read_ra_from_fp = 0;
            }
        }
      if (___MEM_ALLOCATED(cf))
        major_hs_visit_obj (ctx, cf);
    }
}


/* Seed all roots, reachable young graph, and core-private PLAB of src_ps. */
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
  major_hs_young_ctx ctx;
  size_t i;

  ctx.vms = ___vms;
  ctx.dst_ps = dst_ps;
  ctx.sp = 0;
  ctx.overflow = 0;
  memset (ctx.visited, 0, sizeof (ctx.visited));

  for (i = 0; i < sizeof(src_ps->r) / sizeof(*src_ps->r); i++)
    major_hs_visit_obj (&ctx, src_ps->r[i]);

  for (i = 0; i < sizeof(src_ps->saved) / sizeof(*src_ps->saved); i++)
    major_hs_visit_obj (&ctx, src_ps->saved[i]);

  for (i = 0; i < sizeof(src_ps->type_cache) / sizeof(*src_ps->type_cache); i++)
    major_hs_visit_obj (&ctx, src_ps->type_cache[i]);

  {
    ___WORD *pbody = ___BODY0_AS(___PROCESSOR_SCMOBJ(src_ps), ___tSUBTYPED);
    for (i = 0; i < ___PROCESSOR_SIZE; i++)
      major_hs_visit_obj (&ctx,
                          ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &pbody[i])));
  }

  {
    ___rc_header *h = src_ps->mem.rc_head_.next;
    while (h != &src_ps->mem.rc_head_)
      {
        major_hs_visit_obj (&ctx, h->data);
        h = h->next;
      }
  }

  major_hs_seed_continuation (&ctx, src_ps);

  {
    ___WORD curr = src_ps->mem.executable_wills_;
    while (___UNTAG(curr) != 0)
      {
        ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(curr));
        ___WORD *wb = ___BODY0_AS(will, ___tSUBTYPED);
        major_hs_visit_obj (&ctx, will);
        major_hs_visit_obj (&ctx, wb[___WILL_ACTION]);
        major_hs_visit_obj (&ctx, wb[___WILL_TESTATOR]);
        curr = wb[___WILL_NEXT];
      }
  }

  /* Parallel per-processor seeding of externally refcounted mature stills (offloaded from IM_SYNC1). */
  if (src_ps->mem.still_objs_ != 0)
    major_seed_refcnt_stills_for_ps (dst_ps, src_ps);

  /* Scan owned young still objects (may point to young or snapshotted mature). */
  {
    ___WORD *base = ___CAST(___WORD*, src_ps->mem.young_still_objs_);
    while (base != 0)
      {
        if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(base[___STILL_HEADER])))
          major_hs_scan_obj_fields (&ctx,
                                    ___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY,
                                           ___tSUBTYPED));
        base = ___CAST(___WORD*, base[___STILL_LINK]);
      }
  }

  /* Scan owned core-private Mature PLABs (active + retired pre-commit PLABs). */
  if (src_ps->mem.plab_msection_ != 0)
    {
      ___WORD *plab_lo =
        src_ps->mem.plab_msection_->base + src_ps->mem.plab_msection_->active_offset;
      ___WORD *plab_hi = src_ps->mem.plab_ptr_;
      if (plab_hi > plab_lo)
        major_hs_scan_msection_span (&ctx, plab_lo, plab_hi);
    }
  {
    unsigned char ri;
    for (ri = 0; ri < src_ps->mem.plab_retired_count_; ri++)
      {
        ___msection *rp = src_ps->mem.plab_retired_[ri];
        if (rp != 0 && rp->mature_words > 0)
          {
            ___WORD *rlo = rp->base + rp->active_offset;
            major_hs_scan_msection_span (&ctx, rlo, rlo + rp->mature_words);
          }
      }
  }

  /* Drain reachable young objects (zero linear walking of raw nursery holes!). */
  major_hs_drain_young_ctx (&ctx);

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
  major_hs_young_ctx ctx;
  size_t i;
  ___WORD *vbody = ___BODY0_AS(___VM_SCMOBJ(___vms), ___tSUBTYPED);

  ctx.vms = ___vms;
  ctx.dst_ps = ___ps;
  ctx.sp = 0;
  ctx.overflow = 0;
  memset (ctx.visited, 0, sizeof (ctx.visited));

  for (i = 0; i < ___VM_SIZE; i++)
    major_hs_visit_obj (&ctx,
                        ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &vbody[i])));

  major_hs_visit_obj (&ctx,
                      ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___GSTATE->symbol_table)));
  major_hs_visit_obj (&ctx,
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
            major_hs_visit_obj (&ctx,
                                ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*,
                                                             &___GLOCELL(glo->val))));
            glo = ___PTR_LOAD_ACQUIRE(&glo->next);
          }
      }
  }
#else
  {
    ___SIZE_T n = ___vms->mem.gc_glo_count_;
    ___SIZE_T g = 0;
#if defined(__ATOMIC_ACQUIRE)
    ___glo_table *table = __atomic_load_n (&___vms->glos, __ATOMIC_ACQUIRE);
#else
    ___glo_table *table = ___vms->glos;
#endif
    while (g < n && table != 0)
      {
        ___SIZE_T offset = g & ___GLO_SEGMENT_MASK;
        ___SIZE_T length = ___GLO_SEGMENT_SIZE - offset;
#if defined(__ATOMIC_ACQUIRE)
        ___SCMOBJ *segment =
          __atomic_load_n (&table->segments[g >> ___GLO_SEGMENT_SHIFT],
                           __ATOMIC_ACQUIRE);
#else
        ___SCMOBJ *segment = table->segments[g >> ___GLO_SEGMENT_SHIFT];
#endif
        ___SIZE_T k;
        if (length > n - g)
          length = n - g;
        for (k = 0; k < length; k++)
          major_hs_visit_obj (&ctx,
                              ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*,
                                                           &segment[offset + k])));
        g += length;
      }
  }
#endif

  /* Scan live Survivor sections (copy-packed & structurally immutable outside STW). */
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
              major_hs_scan_msection_span (&ctx, lo, lo + sec->mature_words);
            }
          sec = sec->next;
          rem--;
        }
    }

  major_hs_drain_young_ctx (&ctx);

  major_flush_local_mark_buf (___ps);
}

/*---------------------------------------------------------------------------*/

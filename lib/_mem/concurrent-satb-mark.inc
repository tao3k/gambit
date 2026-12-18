/*---------------------------------------------------------------------------*/

/*
 * Concurrent Yuasa SATB Major GC with 4-barrier STW Remark, weak-table/will
 * atomic clearing before sweep, and parallel non-moving Immix line/hole sweep.
 */

#ifdef ___SINGLE_THREADED_VMS
#define MAJOR_MARK_LOCK(vms)
#define MAJOR_MARK_UNLOCK(vms)
#else
#define MAJOR_MARK_LOCK(vms)   ___SPINLOCK_LOCK((vms)->mem.major_mark_lock_)
#define MAJOR_MARK_UNLOCK(vms) ___SPINLOCK_UNLOCK((vms)->mem.major_mark_lock_)
#endif

#define ___GC_MAJOR_CONCURRENT_BUDGET 32768


/* Push a batch of snapshotted mature objects onto the VM mark stack. */
___HIDDEN void major_mark_stack_push_batch
   ___P((___virtual_machine_state ___vms, ___processor_state ___ps,
         const ___SCMOBJ *buf, unsigned int count),
        (___vms, ___ps, buf, count)
___virtual_machine_state ___vms; ___processor_state ___ps;
const ___SCMOBJ *buf; unsigned int count;)
{
  ___SIZE_TS needed;

  if (count == 0)
    return;

  MAJOR_MARK_LOCK(___vms);

  needed = ___vms->mem.major_mark_stack_len_ + count;
  if (needed > ___vms->mem.major_mark_stack_cap_)
    {
      ___SIZE_TS new_cap =
        (___vms->mem.major_mark_stack_cap_ == 0)
        ? 1024
        : (___vms->mem.major_mark_stack_cap_ * 2);
      ___SCMOBJ *new_stack;

      while (new_cap < needed)
        new_cap *= 2;

      new_stack = ___CAST(___SCMOBJ*,
                          ___ALLOC_MEM(new_cap * sizeof (___SCMOBJ)));
      if (new_stack == 0)
        {
          /* Fail-closed: record sticky overflow so STW Remark recovers fully. */
          ___WORD_STORE_RELEASE(&___ps->mem.satb_overflow_, 1);
          MAJOR_MARK_UNLOCK(___vms);
          return;
        }

      if (___vms->mem.major_mark_stack_ != 0)
        {
          if (___vms->mem.major_mark_stack_len_ > 0)
            memcpy (new_stack,
                    ___vms->mem.major_mark_stack_,
                    ___vms->mem.major_mark_stack_len_ * sizeof (___SCMOBJ));
          ___FREE_MEM(___vms->mem.major_mark_stack_);
        }

      ___vms->mem.major_mark_stack_ = new_stack;
      ___vms->mem.major_mark_stack_cap_ = new_cap;
    }

  memcpy (___vms->mem.major_mark_stack_ + ___vms->mem.major_mark_stack_len_,
          buf,
          count * sizeof (___SCMOBJ));
  ___vms->mem.major_mark_stack_len_ += count;
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_stack_len_atomic_,
                        ___CAST(___WORD, ___vms->mem.major_mark_stack_len_));
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_mark_quiescence_, ___CAST(___WORD, count));
#else
  ___vms->mem.major_mark_quiescence_ += ___CAST(___WORD, count);
#endif

  MAJOR_MARK_UNLOCK(___vms);
}


/* Pop up to max_count objects from the shared VM mark stack.
 * When claim_active is non-zero and take > 0, atomically exchanges `take`
 * queued stack items for +1 active worker credit (`1 - take`) in ONE atomic
 * update so quiescence never dips to 0 and idle poppers never bump quiescence. */
___HIDDEN unsigned int major_mark_stack_pop_batch_ex
   ___P((___virtual_machine_state ___vms,
         ___SCMOBJ *out,
         unsigned int max_count,
         ___BOOL claim_active),
        (___vms,
         out,
         max_count,
         claim_active)
___virtual_machine_state ___vms;
___SCMOBJ *out;
unsigned int max_count;
___BOOL claim_active;)
{
  unsigned int take = 0;

  MAJOR_MARK_LOCK(___vms);

  if (___vms->mem.major_mark_stack_len_ > 0)
    {
      ___SIZE_TS avail = ___vms->mem.major_mark_stack_len_;
      ___WORD delta;
      take = (avail < max_count) ? ___CAST(unsigned int, avail) : max_count;
      ___vms->mem.major_mark_stack_len_ -= take;
      ___WORD_STORE_RELEASE(&___vms->mem.major_mark_stack_len_atomic_,
                            ___CAST(___WORD, ___vms->mem.major_mark_stack_len_));
      memcpy (out,
              ___vms->mem.major_mark_stack_ + ___vms->mem.major_mark_stack_len_,
              take * sizeof (___SCMOBJ));
      delta = claim_active ? (___CAST(___WORD, 1) - ___CAST(___WORD, take))
                           : -___CAST(___WORD, take);
      if (delta != 0)
        {
#ifndef ___SINGLE_THREADED_VMS
          ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_mark_quiescence_, delta);
#else
          ___vms->mem.major_mark_quiescence_ += delta;
#endif
        }
    }

  MAJOR_MARK_UNLOCK(___vms);
  return take;
}


___HIDDEN unsigned int major_mark_stack_pop_batch
   ___P((___virtual_machine_state ___vms,
         ___SCMOBJ *out,
         unsigned int max_count),
        (___vms,
         out,
         max_count)
___virtual_machine_state ___vms;
___SCMOBJ *out;
unsigned int max_count;)
{
  return major_mark_stack_pop_batch_ex (___vms, out, max_count, 0);
}


/* Flush processor-local mark buffer to the shared VM mark stack. */
___HIDDEN void major_flush_local_mark_buf
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  unsigned int n = ___ps->mem.major_mark_local_idx_;
  if (n == 0)
    return;
  ___ps->mem.major_mark_local_idx_ = 0;
  major_mark_stack_push_batch (___VMSTATE_FROM_PSTATE(___ps),
                               ___ps,
                               ___ps->mem.major_mark_local_buf_,
                               n);
}


static inline void major_local_push
   ___P((___processor_state ___ps,
         ___SCMOBJ obj),
        (___ps,
         obj)
___processor_state ___ps;
___SCMOBJ obj;)
{
  if (___ps->mem.major_mark_local_idx_ >= ___GC_LOCAL_MARK_BUF_SIZE)
    major_flush_local_mark_buf (___ps);
  ___ps->mem.major_mark_local_buf_[___ps->mem.major_mark_local_idx_++] = obj;
}


/*
 * Mark a single snapshotted mature movable or mature still object live in the
 * current major epoch. Newly allocated young or post-snapshot mature objects
 * are already black by definition and are ignored without dereferencing.
 */
___HIDDEN void major_mark_obj
   ___P((___virtual_machine_state ___vms,
         ___processor_state ___ps,
         ___SCMOBJ obj),
        (___vms,
         ___ps,
         obj)
___virtual_machine_state ___vms;
___processor_state ___ps;
___SCMOBJ obj;)
{
  ___WORD *body;
  ___WORD *hdr_ptr;
  ___WORD head;
  int typ;

  if (!___MEM_ALLOCATED(obj))
    return;

  body = ___BODY0(obj);
  hdr_ptr = body - 1;

  {
    ___UWORD hdr_a = ___CAST(___UWORD, hdr_ptr);
    ___UWORD still_a = ___CAST(___UWORD, body - ___STILL_BODY);

    /* Address-only STW-frozen Dual Bloom pre-filter: rejects young nurseries,
     * post-snapshot allocations, and permanent objects strictly before radix
     * lookup or *hdr_ptr dereference. */
    if (___vms->mem.major_mature_span_ != 0 &&
        (hdr_a - ___vms->mem.major_mature_lo_) < ___vms->mem.major_mature_span_)
      {
        uint64_t mh = ___conc_mature_bloom_hash (
          ___conc_mature_bloom_block (___CAST(uint64_t, hdr_a)));
        if (___conc_bloom_may_contain (
              ___vms->mem.major_mature_bloom_[___conc_bloom_word_idx (mh)],
              ___conc_bloom_mask (mh)))
          {
            ___msection *sec = 0;
            ___BOOL have_head = 0;

            if (___vms->mem.custom_msection_alloc_ == 0)
              {
                head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr));
                have_head = 1;
                if (___TESTTYPE(head, ___FORW))
                  return;
                typ = ___HD_TYP(head);
                if (typ == ___MOVABLE1)
                  sec = ___CAST(___msection*, hdr_a & ~___GC_MSECTION_ALIGN_MASK);
                else if (typ != ___STILL)
                  return;
              }
            else
              {
                sec = gc_radix_lookup_msection (___vms, hdr_ptr);
              }

            if (sec != 0)
              {
                ___WORD *half_base;
                ___SIZE_TS off;

                if (sec->gc_gen != 1 || sec->major_mark_epoch != ___vms->mem.major_epoch_)
                  return;

                half_base = sec->base + sec->active_offset;
                if (hdr_ptr < half_base)
                  return;

                off = ___CAST(___SIZE_TS, hdr_ptr - half_base);
                if (off >= sec->major_snapshot_words)
                  return;

                if (___vms->processor_count <= 1)
                  {
                    if (!gc_major_mark_bit_set_single (sec, off))
                      return;
                  }
                else
                  {
                    if (!gc_major_mark_bit_set_atomic (sec, off))
                      return;
                  }

                if (!have_head)
                  head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr));
                if (!___TESTTYPE(head, ___FORW) &&
                    ___HD_TYP(head) == ___MOVABLE1 &&
                    ___subtype_has_scmobj_ptrs(___HD_SUBTYPE(head)))
                  major_local_push (___ps, obj);
                return;
              }
          }
      }

    if (___vms->mem.major_still_span_ == 0 ||
        (still_a - ___vms->mem.major_still_lo_) >= ___vms->mem.major_still_span_)
      return;

    {
      uint64_t sh = ___conc_still_bloom_hash (___CAST(uint64_t, still_a));
      if (!___conc_bloom_may_contain (
            ___vms->mem.major_still_bloom_[___conc_bloom_word_idx (sh)],
            ___conc_bloom_mask (sh)))
        return;
    }
  }

  head = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr));
  if (___TESTTYPE(head, ___FORW))
    return;

  typ = ___HD_TYP(head);

  if (typ == ___STILL)
    {
      ___WORD *base = body - ___STILL_BODY;
      ___VOLATILE ___WORD *mp =
        ___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]);
      ___WORD cur = ___WORD_LOAD_ACQUIRE(mp);

      if ((cur & 3) == ___STILL_YOUNG_CLEAN ||
          (cur & ___STILL_MAJOR_MARK_BIT) != 0)
        return;

      if ((___WORD_FETCH_OR_RELEASE(mp, ___STILL_MAJOR_MARK_BIT) &
           ___STILL_MAJOR_MARK_BIT) == 0)
        {
          if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(head)))
            major_local_push (___ps, obj);
        }
    }
}


/*
 * Flush processor-local SATB buffer by marking each captured snapshotted
 * object's own mark bit via major_mark_obj before pushing grey pointer-bearing
 * objects onto the shared VM mark stack.
 */
___HIDDEN void major_flush_satb_buf
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___WORD n = ___WORD_LOAD_ACQUIRE(&___ps->mem.satb_idx_);
  ___WORD i;

  if (n <= 0)
    return;

  ___WORD_STORE_RELEASE(&___ps->mem.satb_idx_, 0);
  for (i = 0; i < n; i++)
    major_mark_obj (___vms, ___ps, ___ps->mem.satb_buf_[i]);
  major_flush_local_mark_buf (___ps);
}


/*
 * Safe slot reader for concurrent scanning: validates non-msection pointers
 * against the container's release-published shrink header so a concurrently
 * written leaf filler header is never dereferenced.
 */
static inline ___BOOL major_scan_slot
   ___P((___virtual_machine_state ___vms,
         ___processor_state ___ps,
         ___WORD *hdr_ptr,
         ___WORD expected_head,
         ___WORD *slot_ptr,
         ___BOOL is_concurrent),
        (___vms,
         ___ps,
         hdr_ptr,
         expected_head,
         slot_ptr,
         is_concurrent)
___virtual_machine_state ___vms;
___processor_state ___ps;
___WORD *hdr_ptr;
___WORD expected_head;
___WORD *slot_ptr;
___BOOL is_concurrent;)
{
  ___SCMOBJ val = is_concurrent
                  ? ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, slot_ptr))
                  : *slot_ptr;

  if (!___MEM_ALLOCATED(val))
    return 1;

  if (is_concurrent &&
      gc_radix_lookup_msection (___vms, ___BODY0(val) - 1) == 0)
    {
      if (___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, hdr_ptr)) != expected_head)
        return 0; /* Container was shrunk concurrently; dropped tail saved by SATB. */
    }

  major_mark_obj (___vms, ___ps, val);
  return 1;
}


/* Scan one marked mature object's strong pointer slots. */
___HIDDEN void major_scan_obj
   ___P((___virtual_machine_state ___vms,
         ___processor_state ___ps,
         ___SCMOBJ obj,
         ___BOOL is_concurrent),
        (___vms,
         ___ps,
         obj,
         is_concurrent)
___virtual_machine_state ___vms;
___processor_state ___ps;
___SCMOBJ obj;
___BOOL is_concurrent;)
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
      {
        /* Pairs are fixed 2-word objects and can never be shrunk. */
        ___SCMOBJ a = is_concurrent
          ? ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &body[0]))
          : body[0];
        ___SCMOBJ b = is_concurrent
          ? ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &body[1]))
          : body[1];
        if (___MEM_ALLOCATED(a))
          major_mark_obj (___vms, ___ps, a);
        if (___MEM_ALLOCATED(b))
          major_mark_obj (___vms, ___ps, b);
      }
      break;

    case ___sWEAK:
      if (words == ___WILL_SIZE)
        {
          /* Will: trace strong action slot only; testator is weak. */
          (void)major_scan_slot (___vms, ___ps, hdr_ptr, head,
                                 &body[___WILL_ACTION], is_concurrent);
        }
      else
        {
          /* GC hash table: trace only non-weak keys and non-weak values. */
          ___WORD flags_w = is_concurrent
            ? ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &body[___GCHASHTABLE_FLAGS]))
            : body[___GCHASHTABLE_FLAGS];
          int flags = ___INT(flags_w);
          int k;

          if ((flags & ___GCHASHTABLE_FLAG_WEAK_KEYS) == 0 &&
              (flags & ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS) != 0)
            {
              for (k = ___CAST(int, words) - 2; k >= ___GCHASHTABLE_KEY0; k -= 2)
                if (!major_scan_slot (___vms, ___ps, hdr_ptr, head, &body[k], is_concurrent))
                  return;
            }

          if ((flags & ___GCHASHTABLE_FLAG_WEAK_VALS) == 0)
            {
              for (k = ___CAST(int, words) - 1; k >= ___GCHASHTABLE_VAL0; k -= 2)
                if (!major_scan_slot (___vms, ___ps, hdr_ptr, head, &body[k], is_concurrent))
                  return;
            }
        }
      break;

    case ___sSYMBOL:
    case ___sKEYWORD:
      (void)major_scan_slot (___vms, ___ps, hdr_ptr, head, &body[0], is_concurrent);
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
        /* Always trace the continuation frame chain link slot (link + 1) even
         * when its gcmap bit is 0, so Concurrent SATB never drops mature chains. */
        (void)major_scan_slot (___vms, ___ps, hdr_ptr, head,
                               &___FP_STK(fp, link + 1), is_concurrent);
        for (;;)
          {
            if (gcmap & 1)
              (void)major_scan_slot (___vms, ___ps, hdr_ptr, head,
                                     &___FP_STK(fp, idx), is_concurrent);
            if (idx == fs)
              break;
            if ((idx & (___WORD_WIDTH - 1)) == 0)
              gcmap = *nextgcmap++;
            else
              gcmap >>= 1;
            idx++;
          }
        (void)major_scan_slot (___vms, ___ps, hdr_ptr, head, &body[0], is_concurrent);
      }
      break;

    case ___sPROCEDURE:
      for (i = ___CLO_FREEVARS; i < words; i++)
        if (!major_scan_slot (___vms, ___ps, hdr_ptr, head, &body[i], is_concurrent))
          return;
      break;

    default:
      for (i = 0; i < words; i++)
        if (!major_scan_slot (___vms, ___ps, hdr_ptr, head, &body[i], is_concurrent))
          return;
      break;
    }
}


/* Cooperative / STW mark slice. Pass is_concurrent=0 during STW Full Immix
 * collection to bypass concurrent shrink validation. */
___HIDDEN unsigned int major_mark_step_ex
   ___P((___processor_state ___ps, unsigned int budget, ___BOOL is_concurrent),
        (___ps, budget, is_concurrent)
___processor_state ___ps; unsigned int budget; ___BOOL is_concurrent;)
{
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___SCMOBJ work[64];
  unsigned int scanned = 0;
  ___BOOL active = 0;

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_CONCURRENT_MARK)
    return 0;

  if (___vms->mem.major_trigger_mature_sections_ > 0 &&
      ___vms->mem.nb_msections_mature_ >= ___vms->mem.major_trigger_mature_sections_)
    budget <<= 1;

  /* Only acquire active worker credit when this processor actually has local
   * work or pops a non-empty batch; idle probes never bump major_mark_quiescence_. */
  if (___WORD_LOAD_ACQUIRE(&___ps->mem.satb_idx_) > 0 || ___ps->mem.major_mark_local_idx_ > 0)
    {
      active = 1;
#ifndef ___SINGLE_THREADED_VMS
      ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_mark_quiescence_, 1);
#else
      ___vms->mem.major_mark_quiescence_++;
#endif
      if (___WORD_LOAD_ACQUIRE(&___ps->mem.satb_idx_) > 0)
        major_flush_satb_buf (___ps);
    }

  while (scanned < budget)
    {
      unsigned int n;
      unsigned int i;

      if (___ps->mem.major_mark_local_idx_ > 0)
        {
          ___SCMOBJ obj =
            ___ps->mem.major_mark_local_buf_[--___ps->mem.major_mark_local_idx_];
          major_scan_obj (___vms, ___ps, obj, is_concurrent);
          scanned++;
          continue;
        }

      n = major_mark_stack_pop_batch_ex (___vms, work, 64, !active);
      if (n == 0)
        break;
      active = 1;

      for (i = 0; i < n; i++)
        {
          major_scan_obj (___vms, ___ps, work[i], is_concurrent);
          scanned++;
        }
    }

  if (___ps->mem.major_mark_local_idx_ > 0)
    major_flush_local_mark_buf (___ps);

  if (active)
    {
#ifndef ___SINGLE_THREADED_VMS
      ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_mark_quiescence_, -1);
#else
      ___vms->mem.major_mark_quiescence_--;
#endif
    }

  return scanned;
}


___HIDDEN unsigned int major_mark_step
   ___P((___processor_state ___ps,
         unsigned int budget),
        (___ps,
         budget)
___processor_state ___ps;
unsigned int budget;)
{
  return major_mark_step_ex (___ps, budget, 1);
}


/* Read-only stack root seeding for Initial Mark and STW Remark. */
___HIDDEN void major_seed_continuation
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
  ___WORD *fp = src_ps->mem.alloc_stack_ptr_;
  ___WORD *stack_break = src_ps->stack_break;

  if (fp != stack_break)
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

  {
    ___WORD next_frame = ___FP_STK(stack_break, -___BREAK_FRAME_NEXT);
    if (___MEM_ALLOCATED(next_frame))
      major_mark_obj (___vms, dst_ps, next_frame);
  }
}


static void major_seed_pstate_roots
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
      major_mark_obj (___vms, dst_ps, pbody[i]);
  }

  {
    ___rc_header *h = src_ps->mem.rc_head_.next;
    while (h != &src_ps->mem.rc_head_)
      {
        major_mark_obj (___vms, dst_ps, h->data);
        h = h->next;
      }
  }

  major_seed_continuation (___vms, dst_ps, src_ps);

  /* Seed already-executable wills as strong roots (testator + action).
   * Non-executable wills are intentionally NOT seeded in the strong mark phase
   * so that an unreachable will whose action closure references its testator
   * does not keep the testator alive; non-executable wills are classified and
   * marked in Remark Phase B. */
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
}


/* Seed all processor-local and partitioned global roots into the major mark set. */
___HIDDEN void major_initial_mark_seed_static_dirty_parallel
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int id = ___PROCESSOR_ID(___ps, ___vms);
  int is_coord = (id == ___sync_coordinator_id(___vms));
  int active_n = ___sync_active_count(___vms);
  int active_rank = ___sync_active_rank(___vms, id);
  size_t i;

  major_seed_pstate_roots (___vms, ___ps, ___ps);

  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          major_seed_pstate_roots (___vms, ___ps, ___PSTATE_FROM_PROCESSOR_ID(k, ___vms));
    }

  if (active_n > 0 && active_rank >= 0)
    {
#ifdef ___SINGLE_VM
      int lo = (active_rank * ___GLO_SUBLIST_COUNT) / active_n;
      int hi = ((active_rank + 1) * ___GLO_SUBLIST_COUNT) / active_n;
      while (lo < hi)
        {
          ___glo_struct *glo = ___GSTATE->mem.glo_list.sublist[lo].head;
          while (glo != 0)
            {
              major_mark_obj (___vms, ___ps, ___GLOCELL(glo->val));
              glo = glo->next;
            }
          lo++;
        }
#else
      int n = ___vms->mem.gc_glo_count_;
      int lo = (active_rank * n) / active_n;
      int hi = ((active_rank + 1) * n) / active_n;
      int g;
      for (g = lo; g < hi; g++)
        major_mark_obj (___vms, ___ps, ___vms->glos[g]);
#endif
    }

  if (is_coord)
    {
      ___WORD *vbody = ___BODY0_AS(___VM_SCMOBJ(___vms), ___tSUBTYPED);
      for (i = 0; i < ___VM_SIZE; i++)
        major_mark_obj (___vms, ___ps, vbody[i]);
      major_mark_obj (___vms, ___ps, ___GSTATE->symbol_table);
      major_mark_obj (___vms, ___ps, ___GSTATE->keyword_table);
    }

  major_flush_local_mark_buf (___ps);
}


/* STW Initial Mark coordinator: establish SATB snapshot boundary, Dual Bloom
 * pre-filters (mature-block + mature-still), and arm SATB. */
___HIDDEN void major_initial_mark_begin
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int np = ___vms->processor_count;
  int p;
  ___msection *s;
  int rem;
  ___UWORD mature_lo = ~___CAST(___UWORD, 0);
  ___UWORD mature_hi = 0;
  ___UWORD still_lo = ~___CAST(___UWORD, 0);
  ___UWORD still_hi = 0;

  ___vms->mem.major_epoch_++;
  if (___vms->mem.major_epoch_ == 0)
    ___vms->mem.major_epoch_ = 1;

  ___WORD_STORE_RELEASE(&___vms->mem.major_phase_, ___GC_MAJOR_INITIAL_MARK);
  ___vms->mem.major_mark_stack_len_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_stack_len_atomic_, 0);
  ___vms->mem.minor_young_words_since_major_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_quiescence_, 0);
  ___vms->mem.major_remark_bounces_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.major_sweep_dead_secs_, 0);
  memset (___vms->mem.major_mature_bloom_, 0, sizeof (___vms->mem.major_mature_bloom_));
  memset (___vms->mem.major_still_bloom_, 0, sizeof (___vms->mem.major_still_bloom_));

  if (___vms->mem.the_msections_ != 0)
    {
      s = ___vms->mem.the_msections_->head;
      rem = ___vms->mem.nb_msections_mature_;
      while (rem > 0 && s != 0)
        {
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

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      ___WORD *base = ___CAST(___WORD*, ps->mem.still_objs_);
      while (base != 0)
        {
          ___UWORD ba = ___CAST(___UWORD, base);
          uint64_t sh = ___conc_still_bloom_hash (___CAST(uint64_t, ba));
          if (ba < still_lo) still_lo = ba;
          if (ba > still_hi) still_hi = ba;
          ___vms->mem.major_still_bloom_[___conc_bloom_word_idx (sh)] |=
            ___conc_bloom_mask (sh);
          base = ___CAST(___WORD*, base[___STILL_LINK]);
        }
      ___WORD_STORE_RELEASE(&ps->mem.satb_idx_, 0);
      ___WORD_STORE_RELEASE(&ps->mem.satb_overflow_, 0);
      ps->mem.satb_seen_epoch_ = 0;
      ps->mem.major_mark_local_idx_ = 0;
      ps->mem.satb_active_ = 1;
      ___GC_SYNC_WB_FLAGS (ps);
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
}


static void major_clear_stills_for_ps
   ___P((___processor_state dst_ps, ___processor_state src_ps),
        (dst_ps, src_ps)
___processor_state dst_ps; ___processor_state src_ps;)
{
  ___WORD *base = ___CAST(___WORD*, src_ps->mem.still_objs_);
  while (base != 0)
    {
      ___WORD refcnt =
#ifndef ___SINGLE_THREADED_VMS
        ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &base[___STILL_REFCOUNT]));
#else
        base[___STILL_REFCOUNT];
#endif
      base[___STILL_MARK] &= ~___CAST(___WORD, ___STILL_MAJOR_MARK_BIT);
      if (refcnt > 0)
        {
          base[___STILL_MARK] |= ___STILL_MAJOR_MARK_BIT;
          if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(base[___STILL_HEADER])))
            major_local_push (dst_ps,
                              ___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY,
                                     ___tSUBTYPED));
        }
      base = ___CAST(___WORD*, base[___STILL_LINK]);
    }
}


/* Parallel Initial Mark bitmap clear + externally-refcounted mature still seeding. */
___HIDDEN void major_initial_mark_clear_parallel
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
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

  if (___vms->mem.the_msections_ != 0 && active_n > 0 && active_rank >= 0)
    {
      sec = ___vms->mem.the_msections_->head;
      for (sec_idx = 0; sec_idx < mature_n && sec != 0; sec_idx++, sec = sec->next)
        {
          if ((sec_idx % active_n) == active_rank)
            gc_major_mark_bits_clear (sec);
        }
    }

  /* Clear major mark bits on mature stills; immediately seed refcount > 0 stills. */
  major_clear_stills_for_ps (___ps, ___ps);

  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          major_clear_stills_for_ps (___ps, ___PSTATE_FROM_PROCESSOR_ID(k, ___vms));
    }

  major_flush_local_mark_buf (___ps);
}



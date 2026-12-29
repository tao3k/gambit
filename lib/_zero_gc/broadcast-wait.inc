/*---------------------------------------------------------------------------*/

/*
 * Batched SPMC Broadcast Transfer, Framed u8 Transfer & Multi-Waiter WAKE_ALL.
 *
 * Modular companion to `zero-gc-broadcast.inc` providing:
 *   - Batched `f64`/`s64` seqlock publish & drain across wraparound.
 *   - Variable-length framed `u8` seqlock publish & non-dropping short-dst read.
 *   - Multi-waiter epoch+count Dekker `WAKE_ALL` off-heap futex wait/wake
 *     (direct off-heap futex in `##with-zero-gc-region` enclaves; `___STILL`-pinned
 *     cooperative `___enter_blocking_ffi` / `___leave_blocking_ffi` park for
 *     normal GC-managed mutators via 3-arg `___zero_gc_broadcast_wait_park`).
 */

___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_publish_words_batch)
   ___P((___SCMOBJ ring,
         ___SCMOBJ src_vec,
         ___SCMOBJ idx_obj,
         ___SCMOBJ frame_count_obj,
         int subtype),
        (ring,
         src_vec,
         idx_obj,
         frame_count_obj,
         subtype)
___SCMOBJ ring;
___SCMOBJ src_vec;
___SCMOBJ idx_obj;
___SCMOBJ frame_count_obj;
int subtype;)
{
  unsigned char *slots;
  ___zero_gc_bcast_hdr_struct *hdr;
  ___SIZE_TS vec_bytes;
  unsigned char *src_raw;
  ___WORD idx_w;
  ___WORD fc_w;
  ___UWORD sb;
  ___UWORD mask;
  ___UWORD stride;
  ___UWORD pos;
  ___UWORD j;
  ___UWORD fc;

  if (!___FIXNUMP(idx_obj) || !___FIXNUMP(frame_count_obj))
    return ___FAL;

  idx_w = ___INT(idx_obj);
  fc_w = ___INT(frame_count_obj);
  if (idx_w < 0 || fc_w < 0)
    return ___FAL;

  hdr = zero_gc_bcast_resolve (ring, &slots);
  if (hdr == NULL)
    return ___FAL;

  sb = hdr->line0.m.slot_bytes;
  if ((sb & 7) != 0)
    return ___FAL;

  fc = ___CAST(___UWORD, fc_w);
  src_raw = zero_gc_ring_leaf_vec_bytes (src_vec, subtype, 0, &vec_bytes);
  if (src_raw == NULL ||
      ___CAST(___SIZE_TS, idx_w) > (vec_bytes / 8u) ||
      fc > ___CAST(___UWORD, (vec_bytes - (___CAST(___SIZE_TS, idx_w) * 8u))) / sb)
    return ___FAL;

  if (fc == 0)
    return ___FIX(0);

  mask = hdr->line0.m.mask;
  stride = hdr->line0.m.slot_stride;
  pos = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line1.p.write_seq_));

  for (j = 0; j < fc; ++j)
    {
      ___UWORD cur_pos = pos + j;
      unsigned char *slot_base = slots + ((cur_pos & mask) * stride);
      ___atomic_word_box *ver_box = ___CAST(___atomic_word_box*, slot_base);
      const unsigned char *frame_src =
        src_raw + (___CAST(___SIZE_TS, idx_w) * 8) + (j * sb);

      ___AW_STORE_RELAXED(ver_box, ___CAST(___WORD, (2 * cur_pos) + 1));
      ___conc_release_fence ();
      ___AW_STORE_RELAXED(ver_box + 1, ___CAST(___WORD, sb));
      zero_gc_bcast_write_payload_relaxed (slot_base + ___ZERO_GC_BCAST_META_BYTES, frame_src, sb);
      ___AW_STORE_RELEASE(ver_box, ___CAST(___WORD, 2 * (cur_pos + 1)));
    }

  ___AW_STORE_RELEASE(&hdr->line1.p.write_seq_, ___CAST(___WORD, pos + fc));
  return ___FIX(___CAST(___WORD, fc));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_try_read_words_batch)
   ___P((___SCMOBJ ring,
         ___SCMOBJ cursor_obj,
         ___SCMOBJ dst_vec,
         ___SCMOBJ idx_obj,
         ___SCMOBJ max_frames_obj,
         int subtype),
        (ring,
         cursor_obj,
         dst_vec,
         idx_obj,
         max_frames_obj,
         subtype)
___SCMOBJ ring;
___SCMOBJ cursor_obj;
___SCMOBJ dst_vec;
___SCMOBJ idx_obj;
___SCMOBJ max_frames_obj;
int subtype;)
{
  unsigned char *slots;
  ___zero_gc_bcast_hdr_struct *hdr;
  ___S64 *cursor;
  ___SIZE_TS vec_bytes;
  unsigned char *dst_raw;
  ___WORD idx_w;
  ___WORD mf_w;
  ___UWORD sb;
  ___UWORD sc;
  ___UWORD mask;
  ___UWORD stride;
  ___UWORD cur;
  ___UWORD wseq;
  ___UWORD avail;
  ___UWORD want;
  ___UWORD drained = 0;

  if (!___FIXNUMP(idx_obj) || !___FIXNUMP(max_frames_obj))
    return ___FIX(-1);

  idx_w = ___INT(idx_obj);
  mf_w = ___INT(max_frames_obj);
  if (idx_w < 0 || mf_w < 0)
    return ___FIX(-1);

  hdr = zero_gc_bcast_resolve (ring, &slots);
  cursor = zero_gc_bcast_resolve_cursor (cursor_obj, 1);
  if (hdr == NULL || cursor == NULL || cursor[0] < 0)
    return ___FIX(-1);

  sb = hdr->line0.m.slot_bytes;
  if ((sb & 7) != 0)
    return ___FIX(-1);

  dst_raw = zero_gc_ring_leaf_vec_bytes (dst_vec, subtype, 1, &vec_bytes);
  if (dst_raw == NULL ||
      ___CAST(___SIZE_TS, idx_w) > (vec_bytes / 8u) ||
      ___CAST(___UWORD, mf_w) > ___CAST(___UWORD, (vec_bytes - (___CAST(___SIZE_TS, idx_w) * 8u))) / sb)
    return ___FIX(-1);

  if (mf_w == 0)
    return ___FIX(0);

  cur = ___CAST(___UWORD, cursor[0]);
  wseq = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.write_seq_));
  if (cur >= wseq)
    return ___FIX(0);

  sc = hdr->line0.m.slot_count;
  if (wseq - cur > sc)
    {
      zero_gc_bcast_record_overrun (hdr, cursor, cur);
      return ___FIX(-2);
    }

  avail = wseq - cur;
  want = (___CAST(___UWORD, mf_w) < avail) ? ___CAST(___UWORD, mf_w) : avail;
  mask = hdr->line0.m.mask;
  stride = hdr->line0.m.slot_stride;

  while (drained < want)
    {
      ___UWORD p = cur + drained;
      unsigned char *slot_base = slots + ((p & mask) * stride);
      ___atomic_word_box *ver_box = ___CAST(___atomic_word_box*, slot_base);
      ___UWORD v1 = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(ver_box));
      ___UWORD v2;

      if (v1 != 2 * (p + 1))
        {
          if (drained == 0)
            {
              zero_gc_bcast_record_overrun (hdr, cursor, cur);
              return ___FIX(-2);
            }
          break;
        }

      zero_gc_bcast_read_payload_relaxed (
        dst_raw + (___CAST(___SIZE_TS, idx_w) * 8) + (drained * sb),
        slot_base + ___ZERO_GC_BCAST_META_BYTES,
        sb);
      ___conc_acquire_fence ();
      v2 = ___CAST(___UWORD, ___AW_LOAD_RELAXED(ver_box));
      if (v2 != v1)
        {
          if (drained == 0)
            {
              zero_gc_bcast_record_overrun (hdr, cursor, cur);
              return ___FIX(-2);
            }
          break;
        }

      drained++;
    }

  cursor[0] = ___CAST(___S64, cur + drained);
  return ___FIX(___CAST(___WORD, drained));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_publish_u8)
   ___P((___SCMOBJ ring,
         ___SCMOBJ src_u8,
         ___SCMOBJ len_obj),
        (ring,
         src_u8,
         len_obj)
___SCMOBJ ring;
___SCMOBJ src_u8;
___SCMOBJ len_obj;)
{
  unsigned char *slots;
  ___zero_gc_bcast_hdr_struct *hdr;
  ___SIZE_TS vec_bytes;
  unsigned char *src_raw;
  ___WORD len_w;
  ___UWORD pos;
  unsigned char *slot_base;
  ___atomic_word_box *ver_box;

  if (!___FIXNUMP(len_obj))
    return ___FAL;

  len_w = ___INT(len_obj);
  if (len_w < 0)
    return ___FAL;

  hdr = zero_gc_bcast_resolve (ring, &slots);
  if (hdr == NULL || ___CAST(___UWORD, len_w) > hdr->line0.m.slot_bytes)
    return ___FAL;

  src_raw = zero_gc_ring_leaf_vec_bytes (src_u8, ___sU8VECTOR, 0, &vec_bytes);
  if (src_raw == NULL || ___CAST(___SIZE_TS, len_w) > vec_bytes)
    return ___FAL;

  pos = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line1.p.write_seq_));
  slot_base = slots + ((pos & hdr->line0.m.mask) * hdr->line0.m.slot_stride);
  ver_box = ___CAST(___atomic_word_box*, slot_base);

  ___AW_STORE_RELAXED(ver_box, ___CAST(___WORD, (2 * pos) + 1));
  ___conc_release_fence ();
  ___AW_STORE_RELAXED(ver_box + 1, len_w);
  if (len_w > 0)
    zero_gc_bcast_write_payload_relaxed (slot_base + ___ZERO_GC_BCAST_META_BYTES,
                                       src_raw,
                                       ___CAST(___UWORD, len_w));
  ___AW_STORE_RELEASE(ver_box, ___CAST(___WORD, 2 * (pos + 1)));
  ___AW_STORE_RELEASE(&hdr->line1.p.write_seq_, ___CAST(___WORD, pos + 1));

  return ___FIX(___CAST(___WORD, pos & ___CAST(___UWORD, ___MAX_FIX)));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_try_read_u8)
   ___P((___SCMOBJ ring,
         ___SCMOBJ cursor_obj,
         ___SCMOBJ dst_u8),
        (ring,
         cursor_obj,
         dst_u8)
___SCMOBJ ring;
___SCMOBJ cursor_obj;
___SCMOBJ dst_u8;)
{
  unsigned char *slots;
  ___zero_gc_bcast_hdr_struct *hdr;
  ___S64 *cursor;
  ___SIZE_TS vec_bytes;
  unsigned char *dst_raw;
  ___UWORD cur;
  ___UWORD wseq;
  ___UWORD sc;
  unsigned char *slot_base;
  ___atomic_word_box *ver_box;
  ___UWORD v1;
  ___UWORD len_u;
  ___UWORD v2;

  hdr = zero_gc_bcast_resolve (ring, &slots);
  cursor = zero_gc_bcast_resolve_cursor (cursor_obj, 1);
  if (hdr == NULL || cursor == NULL || cursor[0] < 0)
    return ___FIX(-3);

  dst_raw = zero_gc_ring_leaf_vec_bytes (dst_u8, ___sU8VECTOR, 1, &vec_bytes);
  if (dst_raw == NULL)
    return ___FIX(-3);

  cur = ___CAST(___UWORD, cursor[0]);
  wseq = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.write_seq_));
  if (cur >= wseq)
    return ___FIX(-1);

  sc = hdr->line0.m.slot_count;
  if (wseq - cur > sc)
    {
      zero_gc_bcast_record_overrun (hdr, cursor, cur);
      return ___FIX(-4);
    }

  slot_base = slots + ((cur & hdr->line0.m.mask) * hdr->line0.m.slot_stride);
  ver_box = ___CAST(___atomic_word_box*, slot_base);
  v1 = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(ver_box));
  if (v1 != 2 * (cur + 1))
    {
      zero_gc_bcast_record_overrun (hdr, cursor, cur);
      return ___FIX(-4);
    }

  len_u = ___CAST(___UWORD, ___AW_LOAD_RELAXED(ver_box + 1));
  if (len_u > hdr->line0.m.slot_bytes || ___CAST(___SIZE_TS, len_u) > vec_bytes)
    {
      ___conc_acquire_fence ();
      v2 = ___CAST(___UWORD, ___AW_LOAD_RELAXED(ver_box));
      if (v2 != v1)
        {
          zero_gc_bcast_record_overrun (hdr, cursor, cur);
          return ___FIX(-4);
        }
      return (len_u > hdr->line0.m.slot_bytes) ? ___FIX(-3) : ___FIX(-2);
    }

  if (len_u > 0)
    zero_gc_bcast_read_payload_relaxed (dst_raw,
                                      slot_base + ___ZERO_GC_BCAST_META_BYTES,
                                      len_u);
  ___conc_acquire_fence ();
  v2 = ___CAST(___UWORD, ___AW_LOAD_RELAXED(ver_box));
  if (v2 != v1)
    {
      zero_gc_bcast_record_overrun (hdr, cursor, cur);
      return ___FIX(-4);
    }

  cursor[0] = ___CAST(___S64, cur + 1);
  return ___FIX(___CAST(___WORD, len_u));
}


/*
 * Multi-waiter Dekker WAKE_ALL wakeup on isolated Line-2 `wait_word_`:
 *   bits 31..16: monotonic publication epoch
 *   bits 15..0:  active sleeping/parking subscriber count
 * Zero atomic RMW and zero syscall on the producer busy path when `waiters == 0`.
 */
___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_wake_all)
   ___P((___SCMOBJ ring),
        (ring)
___SCMOBJ ring;)
{
  ___zero_gc_bcast_hdr_struct *hdr = zero_gc_bcast_resolve (ring, NULL);
  if (hdr == NULL)
    return ___FAL;

#if defined(___CONC_HAVE_U32_ATOMICS)
  {
    ___CONC_VOLATILE uint32_t *wp =
      ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR(&hdr->line2.w.wait_word_));
    uint32_t w;

    ___conc_full_fence ();
    w = ___CONC_U32_LOAD_ACQUIRE(wp);
    if (___CONC_UNLIKELY((w & 0xffffu) != 0u))
      {
        (void)___CONC_U32_FETCH_ADD_SEQ_CST(wp, 0x10000u);
        ___CONC_FUTEX_WAKE_ALL_U32(wp);
        return ___TRU;
      }
  }
#endif
  return ___FAL;
}


/*
 * Fast-path validation + spin check (3 Scheme args, leaf C call, no blocking).
 * Returns:
 *   `___TRU`        if `write_seq_ > cursor[0]` (ready now)
 *   `___FIX(-1)`    on invalid ring, cursor, or negative `spin_iters`
 *   `___FIX(cur)`   (>= 0) if still empty after spinning (passes `cur` to park)
 */
___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_wait_check)
   ___P((___SCMOBJ ring,
         ___SCMOBJ cursor_obj,
         ___SCMOBJ spin_iters_obj),
        (ring,
         cursor_obj,
         spin_iters_obj)
___SCMOBJ ring;
___SCMOBJ cursor_obj;
___SCMOBJ spin_iters_obj;)
{
  ___zero_gc_bcast_hdr_struct *hdr;
  ___S64 *cursor;
  ___UWORD cur;
  ___WORD spin_w;
  ___WORD s;

  if (!___FIXNUMP(spin_iters_obj))
    return ___FIX(-1);

  spin_w = ___INT(spin_iters_obj);
  if (spin_w < 0)
    return ___FIX(-1);

  hdr = zero_gc_bcast_resolve (ring, NULL);
  cursor = zero_gc_bcast_resolve_cursor (cursor_obj, 0);
  if (hdr == NULL || cursor == NULL || cursor[0] < 0)
    return ___FIX(-1);

  cur = ___CAST(___UWORD, cursor[0]);

  for (s = 0; s <= spin_w; ++s)
    {
      if (___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.write_seq_)) > cur)
        return ___TRU;
      if (s < spin_w)
        ___CONC_CPU_RELAX();
    }

  return ___FIX(___CAST(___WORD, cur & ___CAST(___UWORD, ___MAX_FIX)));
}


/*
 * Multi-waiter Dekker off-heap futex park (strictly 3 Scheme args <= ___NB_ARG_REGS
 * so caller's GVM frame has zero stack-pushed arguments before ___FRAME_STORE_RA).
 * Uses direct off-heap OS futex inside `##with-zero-gc-region` enclaves, and
 * `___STILL`-pinned cooperative `___enter_blocking_ffi` / `___leave_blocking_ffi`
 * parking for normal GC-managed mutators so concurrent STW GC never deadlocks.
 */
___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_wait_park)
   ___P((___processor_state ___ps,
         ___SCMOBJ ring,
         ___SCMOBJ cur_pos_obj,
         ___SCMOBJ timeout_us_obj),
        (___ps,
         ring,
         cur_pos_obj,
         timeout_us_obj)
___processor_state ___ps;
___SCMOBJ ring;
___SCMOBJ cur_pos_obj;
___SCMOBJ timeout_us_obj;)
{
  ___zero_gc_bcast_hdr_struct *hdr;
  ___WORD cur_w;
  ___UWORD cur;
  ___WORD timeout_w;
  int in_enclave;

  if (!___FIXNUMP(cur_pos_obj) || !___FIXNUMP(timeout_us_obj))
    return ___FIX(-1);

  cur_w = ___INT(cur_pos_obj);
  timeout_w = ___INT(timeout_us_obj);
  if (cur_w < 0)
    return ___FIX(-1);

  hdr = zero_gc_bcast_resolve (ring, NULL);
  if (hdr == NULL)
    return ___FIX(-1);

  cur = ___CAST(___UWORD, cur_w);

  if (___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.write_seq_)) > cur)
    return ___TRU;

  if (timeout_w == 0)
    return ___FAL;

#if defined(___CONC_HAVE_U32_ATOMICS)
  {
    ___CONC_VOLATILE uint32_t *wp =
      ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR(&hdr->line2.w.wait_word_));
    uint32_t snap = ___CONC_U32_FETCH_ADD_SEQ_CST(wp, 1u) + 1u;
    uint32_t snap_epoch = snap >> 16;

    if (___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.write_seq_)) > cur)
      {
        (void)___CONC_U32_FETCH_SUB_SEQ_CST(wp, 1u);
        return ___TRU;
      }

    {
      uint32_t cur_w32 = ___CONC_U32_LOAD_ACQUIRE(wp);
      if ((cur_w32 >> 16) == snap_epoch &&
          ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.write_seq_)) <= cur)
        {
          uint64_t timeout_us = (timeout_w < 0)
            ? 0ULL
            : ___CAST(uint64_t, timeout_w);
          in_enclave = (___ps->zero_gc_region_active_ != 0 ||
                        ___ps->zero_gc_region_depth_ > 0);
          if (in_enclave)
            {
              if (timeout_w < 0)
                ___CONC_FUTEX_WAIT_U32(wp, cur_w32);
              else
                ___CONC_FUTEX_WAIT_TIMEOUT_U32(wp, cur_w32, timeout_us);
              (void)___CONC_U32_FETCH_SUB_SEQ_CST(wp, 1u);
            }
          else
            {
              ___still_obj_refcount_inc (ring);
              ___enter_blocking_ffi (___ps);
              if (timeout_w < 0)
                ___CONC_FUTEX_WAIT_U32(wp, cur_w32);
              else
                ___CONC_FUTEX_WAIT_TIMEOUT_U32(wp, cur_w32, timeout_us);
              (void)___CONC_U32_FETCH_SUB_SEQ_CST(wp, 1u);
              ___leave_blocking_ffi (___ps);
              ___still_obj_refcount_dec (ring);
            }
        }
      else
        {
          (void)___CONC_U32_FETCH_SUB_SEQ_CST(wp, 1u);
        }
    }
  }
#else
  (void)___ps;
  (void)in_enclave;
#endif

  return (___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.write_seq_)) > cur)
    ? ___TRU
    : ___FAL;
}

/*---------------------------------------------------------------------------*/

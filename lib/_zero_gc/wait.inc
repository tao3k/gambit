/*---------------------------------------------------------------------------*/

/*
 * Batched Lock-Free MPSC Fan-In & Generation-Tagged Off-Heap Futex Wait/Wake.
 *
 * Modular companion to `zero-gc-ring.inc` and `zero-gc-mpsc.inc` providing:
 *   1. Batched MPSC multi-producer slot reservation (`___zero_gc_mpsc_try_push_words_batch`)
 *      and wait-free batched single-consumer drain (`___zero_gc_mpsc_try_pop_words_batch`):
 *      - Uses O(1) FIFO Recycle Monotonicity probing (`seq[pos & mask] == pos` and
 *        `seq[(pos + k - 1) & mask] == pos + k - 1`, `1 <= k <= slot_count`) to
 *        reserve `k` contiguous slots in a single atomic CAS on `enqueue_pos_`,
 *        amortizing cross-core CAS contention by `k`x while preserving full
 *        composability with single-item MPSC operations.
 *      - Batched consumer drains up to `max_count` consecutive committed frames,
 *        release-advances `dequeue_pos_` strictly BEFORE recycling per-slot
 *        `seq_` turnstiles in strict ascending FIFO order (`j = 0 .. drained - 1`),
 *        preserving `dequeue_pos_ <= enqueue_pos_ <= dequeue_pos_ + slot_count`
 *        at every atomic step.
 *   2. Generation-Tagged Off-Heap Zero-GC Adaptive Spin-Then-Futex Wait/Wake:
 *      - Operates exclusively on the isolated Line-3 `wait_word_` inside the
 *        immovable pinned leaf `___STILL` ring header (`wait_word_ = (gen << 1) | sleeping`).
 *      - Zero Gambit scheduler locks, zero GC heap accesses, and zero unpark
 *        of the enclave's outer `blocking_ffi` gate: an isolated enclave core
 *        can sleep at 0% CPU during quiet ticks while background GC rounds run
 *        unimpeded, and wake in microseconds with Dekker SeqCst zero-lost-wakeup
 *        and stale-generation ABA immunity.
 *
 * Weak-Memory Ordering & Formal Proofs
 * (`verification/gambit-smp-formal/modern-design/asymmetric-gc-handshake/`):
 *   - `zero_gc_batch_and_futex_wait.qnt` (ultra-aggressive overlay, 6/6 mutants killed)
 *   - `zero_gc_batch_and_futex_wait_pso.c` (cbmc --mm pso, 3-thread, 7/7 mutants killed)
 *   - `ZeroGcBatchAndFutexRefinement.lean` (unbounded inductive + 4/4 BackwardSearch)
 */


/*
 * Lock-free multi-producer batched reservation of `1 <= k <= min(req, slot_count)`
 * contiguous slots `[pos, pos + k)` with a single atomic CAS on `enqueue_pos_`.
 * Returns the number of reserved slots (`0` if ring is full).
 */
static ___UWORD zero_gc_mpsc_claim_write_batch
   ___P((___processor_state ___ps,
         ___zero_gc_mpsc_hdr_struct *hdr,
         unsigned char *slots,
         ___UWORD req_count,
         ___UWORD *pos_out),
        (___ps,
         hdr,
         slots,
         req_count,
         pos_out)
___processor_state ___ps;
___zero_gc_mpsc_hdr_struct *hdr;
unsigned char *slots;
___UWORD req_count;
___UWORD *pos_out;)
{
  ___UWORD sc = hdr->line0.m.slot_count;
  ___UWORD mask = hdr->line0.m.mask;
  ___UWORD stride = hdr->line0.m.slot_stride;
  ___UWORD cap_req = (req_count > sc) ? sc : req_count;
  ___UWORD pos;

  if (cap_req == 0)
    return 0;

  pos = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line1.p.enqueue_pos_));

  for (;;)
    {
      unsigned char *slot0 = slots + ((pos & mask) * stride);
      ___UWORD seq0 = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(___CAST(___atomic_word_box*, slot0)));
      ___WORD diff0 = ___CAST(___WORD, seq0 - pos);

      if (diff0 == 0)
        {
          ___UWORD k = cap_req;

          if (k > 1)
            {
              ___UWORD last_pos = pos + k - 1;
              unsigned char *slot_last = slots + ((last_pos & mask) * stride);
              ___UWORD seq_last = ___CAST(___UWORD,
                ___AW_LOAD_ACQUIRE(___CAST(___atomic_word_box*, slot_last)));

              if (seq_last != last_pos)
                {
                  ___UWORD head = ___CAST(___UWORD,
                    ___AW_LOAD_ACQUIRE(&hdr->line2.c.dequeue_pos_));
                  ___UWORD occ = pos - head;
                  if (occ < sc)
                    {
                      ___UWORD free_est = sc - occ;
                      if (free_est < k)
                        k = free_est;
                      if (k > 1)
                        {
                          ___UWORD try_last = pos + k - 1;
                          unsigned char *try_slot = slots + ((try_last & mask) * stride);
                          ___UWORD try_seq = ___CAST(___UWORD,
                            ___AW_LOAD_ACQUIRE(___CAST(___atomic_word_box*, try_slot)));
                          if (try_seq != try_last)
                            k = 1;
                        }
                    }
                  else
                    {
                      k = 1;
                    }
                }
            }

          if (___AW_CAS(&hdr->line1.p.enqueue_pos_,
                        ___CAST(___WORD, pos),
                        ___CAST(___WORD, pos + k)) == ___CAST(___WORD, pos))
            {
              *pos_out = pos;
              return k;
            }

          ___CONC_CPU_RELAX();
          pos = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line1.p.enqueue_pos_));
        }
      else if (diff0 < 0)
        {
          return 0;
        }
      else
        {
          ___CONC_CPU_RELAX();
          pos = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line1.p.enqueue_pos_));
        }
    }
}


___EXP_FUNC(___SCMOBJ,___zero_gc_mpsc_try_push_words_batch)
   ___P((___processor_state ___ps,
         ___SCMOBJ ring,
         ___SCMOBJ src_vec,
         ___SCMOBJ src_idx_obj,
         ___SCMOBJ count_obj,
         int expected_subtype),
        (___ps,
         ring,
         src_vec,
         src_idx_obj,
         count_obj,
         expected_subtype)
___processor_state ___ps;
___SCMOBJ ring;
___SCMOBJ src_vec;
___SCMOBJ src_idx_obj;
___SCMOBJ count_obj;
int expected_subtype;)
{
  unsigned char *slots;
  ___zero_gc_mpsc_hdr_struct *hdr;
  unsigned char *src_bytes;
  ___SIZE_TS vec_bytes;
  ___WORD idx_w;
  ___WORD count_w;
  ___UWORD sb;
  ___UWORD mask;
  ___UWORD stride;
  ___SIZE_TS start_off;
  ___SIZE_TS total_copy_bytes;
  ___UWORD pos;
  ___UWORD claimed;
  ___UWORD j;

  if (!___FIXNUMP(src_idx_obj) || !___FIXNUMP(count_obj))
    return ___FIX(-1);

  idx_w = ___INT(src_idx_obj);
  count_w = ___INT(count_obj);
  if (idx_w < 0 || count_w < 0)
    return ___FIX(-1);

  hdr = zero_gc_mpsc_resolve (ring, &slots);
  if (hdr == NULL)
    return ___FIX(-1);

  src_bytes = zero_gc_ring_leaf_vec_bytes (src_vec, expected_subtype, 0, &vec_bytes);
  if (src_bytes == NULL)
    return ___FIX(-1);

  sb = hdr->line0.m.slot_bytes;
  if (___CAST(___SIZE_TS, idx_w) > (vec_bytes / 8))
    return ___FIX(-1);

  start_off = ___CAST(___SIZE_TS, idx_w) * 8;
  if (___CAST(___SIZE_TS, count_w) > ((vec_bytes - start_off) / ___CAST(___SIZE_TS, sb)))
    return ___FIX(-1);

  if (count_w == 0)
    return ___FIX(0);

  total_copy_bytes = ___CAST(___SIZE_TS, count_w) * ___CAST(___SIZE_TS, sb);
  if (start_off + total_copy_bytes > vec_bytes)
    return ___FIX(-1);

  claimed = zero_gc_mpsc_claim_write_batch (___ps, hdr, slots, ___CAST(___UWORD, count_w), &pos);
  if (claimed == 0)
    return ___FIX(0);

  mask = hdr->line0.m.mask;
  stride = hdr->line0.m.slot_stride;

  for (j = 0; j < claimed; ++j)
    {
      ___UWORD cur_pos = pos + j;
      unsigned char *slot_base = slots + ((cur_pos & mask) * stride);
      memcpy (slot_base + ___ZERO_GC_MPSC_SEQ_BYTES,
              src_bytes + start_off + (___CAST(___SIZE_TS, j) * ___CAST(___SIZE_TS, sb)),
              ___CAST(___SIZE_TS, sb));
      ___AW_STORE_RELEASE(___CAST(___atomic_word_box*, slot_base),
                          ___CAST(___WORD, cur_pos + 1));
    }

  return ___FIX(___CAST(___WORD, claimed));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_mpsc_try_pop_words_batch)
   ___P((___SCMOBJ ring,
         ___SCMOBJ dst_vec,
         ___SCMOBJ dst_idx_obj,
         ___SCMOBJ max_count_obj,
         int expected_subtype),
        (ring,
         dst_vec,
         dst_idx_obj,
         max_count_obj,
         expected_subtype)
___SCMOBJ ring;
___SCMOBJ dst_vec;
___SCMOBJ dst_idx_obj;
___SCMOBJ max_count_obj;
int expected_subtype;)
{
  unsigned char *slots;
  ___zero_gc_mpsc_hdr_struct *hdr;
  unsigned char *dst_bytes;
  ___SIZE_TS vec_bytes;
  ___WORD idx_w;
  ___WORD max_w;
  ___UWORD sc;
  ___UWORD sb;
  ___UWORD mask;
  ___UWORD stride;
  ___SIZE_TS start_off;
  ___UWORD limit;
  ___UWORD pos;
  ___UWORD drained;
  ___UWORD j;

  if (!___FIXNUMP(dst_idx_obj) || !___FIXNUMP(max_count_obj))
    return ___FIX(-1);

  idx_w = ___INT(dst_idx_obj);
  max_w = ___INT(max_count_obj);
  if (idx_w < 0 || max_w < 0)
    return ___FIX(-1);

  hdr = zero_gc_mpsc_resolve (ring, &slots);
  if (hdr == NULL)
    return ___FIX(-1);

  dst_bytes = zero_gc_ring_leaf_vec_bytes (dst_vec, expected_subtype, 1, &vec_bytes);
  if (dst_bytes == NULL)
    return ___FIX(-1);

  sc = hdr->line0.m.slot_count;
  sb = hdr->line0.m.slot_bytes;
  if (___CAST(___SIZE_TS, idx_w) > (vec_bytes / 8))
    return ___FIX(-1);

  start_off = ___CAST(___SIZE_TS, idx_w) * 8;
  if (___CAST(___SIZE_TS, max_w) > ((vec_bytes - start_off) / ___CAST(___SIZE_TS, sb)))
    return ___FIX(-1);

  if (max_w == 0)
    return ___FIX(0);

  limit = (___CAST(___UWORD, max_w) > sc) ? sc : ___CAST(___UWORD, max_w);
  mask = hdr->line0.m.mask;
  stride = hdr->line0.m.slot_stride;
  pos = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line2.c.dequeue_pos_));
  drained = 0;

  while (drained < limit)
    {
      ___UWORD cur_pos = pos + drained;
      unsigned char *slot_base = slots + ((cur_pos & mask) * stride);
      ___UWORD seq = ___CAST(___UWORD,
        ___AW_LOAD_ACQUIRE(___CAST(___atomic_word_box*, slot_base)));
      if (seq != cur_pos + 1)
        break;
      memcpy (dst_bytes + start_off + (___CAST(___SIZE_TS, drained) * ___CAST(___SIZE_TS, sb)),
              slot_base + ___ZERO_GC_MPSC_SEQ_BYTES,
              ___CAST(___SIZE_TS, sb));
      drained++;
    }

  if (drained == 0)
    return ___FIX(0);

  /*
   * Advance `dequeue_pos_` strictly BEFORE recycling per-slot turnstiles in
   * ascending FIFO order so `dequeue_pos_ <= enqueue_pos_ <= dequeue_pos_ + sc`
   * holds at every atomic step and FIFO Recycle Monotonicity is preserved.
   */
  ___AW_STORE_RELEASE(&hdr->line2.c.dequeue_pos_, ___CAST(___WORD, pos + drained));

  for (j = 0; j < drained; ++j)
    {
      ___UWORD cur_pos = pos + j;
      unsigned char *slot_base = slots + ((cur_pos & mask) * stride);
      ___AW_STORE_RELEASE(___CAST(___atomic_word_box*, slot_base),
                          ___CAST(___WORD, cur_pos + sc));
    }

  return ___FIX(___CAST(___WORD, drained));
}


/*
 * Generation-tagged off-heap Dekker wakeup:
 *   1. SeqCst fence orders prior ring publication before reading `wait_word_`.
 *   2. Fast path: if `(w & 1u) == 0u` (consumer awake), return `___FAL` with
 *      zero atomic RMW and zero syscall.
 *   3. Slow path: clear bit 0 ONLY for the matching generation via CAS
 *      (immune to stale-generation ABA) and issue `___CONC_FUTEX_WAKE_ONE_U32`.
 */
static ___SCMOBJ zero_gc_wait_word_wake
   ___P((___atomic_u32_box *wait_box),
        (wait_box)
___atomic_u32_box *wait_box;)
{
#if defined(___CONC_HAVE_U32_ATOMICS)
  ___CONC_VOLATILE uint32_t *wp =
    ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR(wait_box));
  uint32_t w;

  ___conc_full_fence();
  w = ___CONC_U32_LOAD_ACQUIRE(wp);
  if (___CONC_UNLIKELY((w & 1u) != 0u))
    {
      uint32_t expected = w;
      (void)___CONC_U32_CAS_ACQ_REL(wp, &expected, w & ~1u);
      ___CONC_FUTEX_WAKE_ONE_U32(wp);
      return ___TRU;
    }
  return ___FAL;
#else
  (void)wait_box;
  return ___FAL;
#endif
}


static int zero_gc_ring_is_nonempty
   ___P((___zero_gc_ring_hdr_struct *hdr),
        (hdr)
___zero_gc_ring_hdr_struct *hdr;)
{
  ___UWORD head = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line2.c.head_));
  ___UWORD tail = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.tail_));
  hdr->line2.c.cached_tail_ = tail;
  return (tail != head) ? 1 : 0;
}


static int zero_gc_mpsc_is_nonempty
   ___P((___zero_gc_mpsc_hdr_struct *hdr,
         unsigned char *slots),
        (hdr,
         slots)
___zero_gc_mpsc_hdr_struct *hdr;
unsigned char *slots;)
{
  ___UWORD pos = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line2.c.dequeue_pos_));
  unsigned char *slot_base = slots + ((pos & hdr->line0.m.mask) * hdr->line0.m.slot_stride);
  ___UWORD seq = ___CAST(___UWORD,
    ___AW_LOAD_ACQUIRE(___CAST(___atomic_word_box*, slot_base)));
  return (seq == pos + 1) ? 1 : 0;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_ring_wait_nonempty)
   ___P((___processor_state ___ps,
         ___SCMOBJ ring,
         ___SCMOBJ spin_iters_obj,
         ___SCMOBJ timeout_us_obj),
        (___ps,
         ring,
         spin_iters_obj,
         timeout_us_obj)
___processor_state ___ps;
___SCMOBJ ring;
___SCMOBJ spin_iters_obj;
___SCMOBJ timeout_us_obj;)
{
  ___zero_gc_ring_hdr_struct *hdr;
  ___WORD spin_w;
  ___WORD timeout_w;
  ___WORD s;
  int in_enclave;

  if (!___FIXNUMP(spin_iters_obj) || !___FIXNUMP(timeout_us_obj))
    return ___FIX(-1);

  spin_w = ___INT(spin_iters_obj);
  timeout_w = ___INT(timeout_us_obj);
  if (spin_w < 0)
    return ___FIX(-1);

  hdr = zero_gc_ring_resolve (ring, NULL);
  if (hdr == NULL)
    return ___FIX(-1);

  if (zero_gc_ring_is_nonempty (hdr))
    return ___TRU;

  for (s = 0; s < spin_w; ++s)
    {
      ___CONC_CPU_RELAX();
      if (zero_gc_ring_is_nonempty (hdr))
        return ___TRU;
    }

  if (timeout_w == 0)
    return ___FAL;

#if defined(___CONC_HAVE_U32_ATOMICS)
  {
    ___CONC_VOLATILE uint32_t *wp =
      ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR(&hdr->line3.w.wait_word_));
    uint32_t cur = ___CONC_U32_LOAD_RELAXED(wp);
    uint32_t sleep_val = ((cur & ~1u) + 2u) | 1u;

    ___CONC_U32_STORE_RELEASE(wp, sleep_val);
    ___conc_full_fence();

    if (zero_gc_ring_is_nonempty (hdr))
      {
        ___CONC_U32_STORE_RELEASE(wp, sleep_val & ~1u);
        return ___TRU;
      }

    in_enclave = (___ps->zero_gc_region_active_ != 0 || ___ps->zero_gc_region_depth_ > 0);
    if (!in_enclave)
      {
        /* Normal mutator MUST pin ring and cooperatively park before OS futex
         * sleep so concurrent GC safepoints cannot deadlock waiting on it. */
        ___still_obj_refcount_inc (ring);
        ___enter_blocking_ffi (___ps);
      }

    if (timeout_w < 0)
      ___CONC_FUTEX_WAIT_U32(wp, sleep_val);
    else
      ___CONC_FUTEX_WAIT_TIMEOUT_U32(wp, sleep_val, ___CAST(uint64_t, timeout_w));

    ___CONC_U32_STORE_RELEASE(wp, sleep_val & ~1u);

    if (!in_enclave)
      {
        ___leave_blocking_ffi (___ps);
        ___still_obj_refcount_dec (ring);
      }

    return zero_gc_ring_is_nonempty (hdr) ? ___TRU : ___FAL;
  }
#else
  (void)___ps;
  (void)in_enclave;
  return zero_gc_ring_is_nonempty (hdr) ? ___TRU : ___FAL;
#endif
}


___EXP_FUNC(___SCMOBJ,___zero_gc_ring_wake)
   ___P((___SCMOBJ ring),
        (ring)
___SCMOBJ ring;)
{
  ___zero_gc_ring_hdr_struct *hdr = zero_gc_ring_resolve (ring, NULL);
  if (hdr == NULL)
    return ___FIX(-1);
  return zero_gc_wait_word_wake (&hdr->line3.w.wait_word_);
}


___EXP_FUNC(___SCMOBJ,___zero_gc_mpsc_wait_nonempty)
   ___P((___processor_state ___ps,
         ___SCMOBJ ring,
         ___SCMOBJ spin_iters_obj,
         ___SCMOBJ timeout_us_obj),
        (___ps,
         ring,
         spin_iters_obj,
         timeout_us_obj)
___processor_state ___ps;
___SCMOBJ ring;
___SCMOBJ spin_iters_obj;
___SCMOBJ timeout_us_obj;)
{
  unsigned char *slots;
  ___zero_gc_mpsc_hdr_struct *hdr;
  ___WORD spin_w;
  ___WORD timeout_w;
  ___WORD s;
  int in_enclave;

  if (!___FIXNUMP(spin_iters_obj) || !___FIXNUMP(timeout_us_obj))
    return ___FIX(-1);

  spin_w = ___INT(spin_iters_obj);
  timeout_w = ___INT(timeout_us_obj);
  if (spin_w < 0)
    return ___FIX(-1);

  hdr = zero_gc_mpsc_resolve (ring, &slots);
  if (hdr == NULL)
    return ___FIX(-1);

  if (zero_gc_mpsc_is_nonempty (hdr, slots))
    return ___TRU;

  for (s = 0; s < spin_w; ++s)
    {
      ___CONC_CPU_RELAX();
      if (zero_gc_mpsc_is_nonempty (hdr, slots))
        return ___TRU;
    }

  if (timeout_w == 0)
    return ___FAL;

#if defined(___CONC_HAVE_U32_ATOMICS)
  {
    ___CONC_VOLATILE uint32_t *wp =
      ___CAST(___CONC_VOLATILE uint32_t*, ___AU32_PTR(&hdr->line3.w.wait_word_));
    uint32_t cur = ___CONC_U32_LOAD_RELAXED(wp);
    uint32_t sleep_val = ((cur & ~1u) + 2u) | 1u;

    ___CONC_U32_STORE_RELEASE(wp, sleep_val);
    ___conc_full_fence();

    if (zero_gc_mpsc_is_nonempty (hdr, slots))
      {
        ___CONC_U32_STORE_RELEASE(wp, sleep_val & ~1u);
        return ___TRU;
      }

    in_enclave = (___ps->zero_gc_region_active_ != 0 || ___ps->zero_gc_region_depth_ > 0);
    if (!in_enclave)
      {
        /* Normal mutator MUST pin ring and cooperatively park before OS futex
         * sleep so concurrent GC safepoints cannot deadlock waiting on it. */
        ___still_obj_refcount_inc (ring);
        ___enter_blocking_ffi (___ps);
      }

    if (timeout_w < 0)
      ___CONC_FUTEX_WAIT_U32(wp, sleep_val);
    else
      ___CONC_FUTEX_WAIT_TIMEOUT_U32(wp, sleep_val, ___CAST(uint64_t, timeout_w));

    ___CONC_U32_STORE_RELEASE(wp, sleep_val & ~1u);

    if (!in_enclave)
      {
        ___leave_blocking_ffi (___ps);
        ___still_obj_refcount_dec (ring);
      }

    return zero_gc_mpsc_is_nonempty (hdr, slots) ? ___TRU : ___FAL;
  }
#else
  (void)___ps;
  (void)in_enclave;
  return zero_gc_mpsc_is_nonempty (hdr, slots) ? ___TRU : ___FAL;
#endif
}


___EXP_FUNC(___SCMOBJ,___zero_gc_mpsc_wake)
   ___P((___SCMOBJ ring),
        (ring)
___SCMOBJ ring;)
{
  ___zero_gc_mpsc_hdr_struct *hdr = zero_gc_mpsc_resolve (ring, NULL);
  if (hdr == NULL)
    return ___FIX(-1);
  return zero_gc_wait_word_wake (&hdr->line3.w.wait_word_);
}

/*---------------------------------------------------------------------------*/

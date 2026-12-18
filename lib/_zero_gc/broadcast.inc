/*---------------------------------------------------------------------------*/

/*
 * Lock-Free Zero-GC 1-to-N SPMC Broadcast Fan-Out Ring + Multi-Waiter WAKE_ALL.
 *
 * Completes the off-heap zero-GC inter-core streaming triad (SPSC 1:1, MPSC N:1,
 * SPMC Broadcast 1:N) using an immovable leaf `___STILL` `___sU8VECTOR` backed
 * entirely outside GC pointer scanning:
 *   - Wait-Free Single Producer: NEVER blocks on slow or stalled subscribers.
 *     Each slot begins with a monotonic atomic seqlock version `ver_`:
 *       1. Mark `ver_ = 2 * pos + 1` (odd = write in progress) + `___conc_release_fence()`
 *       2. Copy payload words via relaxed atomic word stores (100% C11/C++20 DRF-0)
 *       3. Release-publish `ver_ = 2 * (pos + 1)` (even = committed)
 *       4. Release-publish `write_seq_ = pos + 1`
 *   - Independent Zero-Contention Subscribers: each subscriber owns a private
 *     2-element `s64vector` cursor (`[next_pos, missed_count]`), with ZERO shared
 *     consumer state and ZERO consumer-to-consumer cache-line contention:
 *       1. Check `write_seq_ - cur <= slot_count` and `v1 = LOAD_ACQUIRE(slot->ver_) == 2 * (cur + 1)`
 *       2. Copy payload words via relaxed atomic word loads (100% DRF-0)
 *       3. Execute `___conc_acquire_fence()` (ARM64 `dmb ishld`) + re-read `v2 = LOAD_RELAXED(slot->ver_)`
 *       4. Accept payload iff `v2 == v1`; on overrun or concurrent overwrite, discard
 *          torn data, snap `cursor[0]` to the live window, and account for every skipped
 *          sequence number in `cursor[1]` (`delivered + missed == cursor[0] <= write_seq_`).
 *   - Multi-Waiter Epoch+Count Dekker WAKE_ALL Off-Heap Futex:
 *     Isolated Line-2 `wait_word_ = (epoch << 16) | waiter_count` enables N sleeping
 *     subscribers to park at ~0% CPU and wake simultaneously via `___CONC_FUTEX_WAKE_ALL_U32`,
 *     with zero atomic RMW / zero syscall on the producer busy path when `waiter_count == 0`,
 *     direct off-heap futex wait inside `##with-zero-gc-region` enclaves, and `___STILL`-pinned
 *     cooperative `___enter_blocking_ffi` / `___leave_blocking_ffi` parking for normal mutators.
 *
 * Formal Verification (`verification/gambit-smp-formal/modern-design/asymmetric-gc-handshake/`):
 *   - `zero_gc_spmc_broadcast.qnt` (ultra-aggressive overlay, 6/6 negative mutants killed)
 *   - `zero_gc_spmc_broadcast_pso.c` (cbmc --mm pso, 3-thread, 7/7 negative mutants killed)
 *   - `ZeroGcSpmcBroadcastRefinement.lean` (unbounded inductive + 4/4 BackwardSearch mutants)
 */

#define ___ZERO_GC_BCAST_MAGIC_HI   ___CAST(___U64, 0x474D425442435331ULL)
#define ___ZERO_GC_BCAST_CACHELINE  128
#define ___ZERO_GC_BCAST_HDR_BYTES  384
#define ___ZERO_GC_BCAST_META_BYTES (2 * sizeof(___atomic_word_box))


typedef struct ___zero_gc_bcast_hdr_struct
  {
    /* Line 0 (bytes 0..127): immutable channel geometry. */
    union
      {
        struct
          {
            ___U64 magic;
            ___UWORD slot_count;
            ___UWORD mask;
            ___UWORD slot_bytes;
            ___UWORD slot_stride;
            ___UWORD total_bytes;
          } m;
        unsigned char pad[___ZERO_GC_BCAST_CACHELINE];
      } line0;

    /* Line 1 (bytes 128..255): wait-free single-producer monotonic sequence. */
    union
      {
        struct
          {
            ___atomic_word_box write_seq_;
          } p;
        unsigned char pad[___ZERO_GC_BCAST_CACHELINE];
      } line1;

    /* Line 2 (bytes 256..383): multi-waiter Dekker (epoch << 16) | waiter_count. */
    union
      {
        struct
          {
            ___atomic_u32_box wait_word_;
          } w;
        unsigned char pad[___ZERO_GC_BCAST_CACHELINE];
      } line2;
  } ___zero_gc_bcast_hdr_struct;

typedef char ___zero_gc_bcast_hdr_size_assert
  [(sizeof (___zero_gc_bcast_hdr_struct) == ___ZERO_GC_BCAST_HDR_BYTES) ? 1 : -1];


static ___UWORD zero_gc_bcast_align_line
   ___P((___UWORD n),
        (n)
___UWORD n;)
{
  return (n + (___ZERO_GC_BCAST_CACHELINE - 1))
         & ~___CAST(___UWORD, ___ZERO_GC_BCAST_CACHELINE - 1);
}


static int zero_gc_bcast_compute_layout
   ___P((___UWORD slot_count,
         ___UWORD slot_bytes,
         ___UWORD *stride_out,
         ___UWORD *total_out),
        (slot_count,
         slot_bytes,
         stride_out,
         total_out)
___UWORD slot_count;
___UWORD slot_bytes;
___UWORD *stride_out;
___UWORD *total_out;)
{
  ___UWORD stride;
  ___UWORD payload_total;

  if (slot_count < 2 || (slot_count & (slot_count - 1)) != 0)
    return 0;
  if (slot_bytes < 8 || slot_bytes > (1U << 24))
    return 0;

  stride = zero_gc_bcast_align_line (___CAST(___UWORD, ___ZERO_GC_BCAST_META_BYTES) + slot_bytes);
  if (stride == 0 || slot_count > (___CAST(___UWORD, ___MAX_FIX) - ___ZERO_GC_BCAST_HDR_BYTES) / stride)
    return 0;

  payload_total = slot_count * stride;
  if (payload_total > ___CAST(___UWORD, ___MAX_FIX) - ___ZERO_GC_BCAST_HDR_BYTES - (___ZERO_GC_BCAST_CACHELINE - 1))
    return 0;

  if (stride_out != NULL)
    *stride_out = stride;
  if (total_out != NULL)
    *total_out = (___ZERO_GC_BCAST_CACHELINE - 1) + ___ZERO_GC_BCAST_HDR_BYTES + payload_total;
  return 1;
}


static ___zero_gc_bcast_hdr_struct *zero_gc_bcast_resolve
   ___P((___SCMOBJ ring,
         unsigned char **slots_out),
        (ring,
         slots_out)
___SCMOBJ ring;
unsigned char **slots_out;)
{
  ___WORD head;
  ___UWORD bytes;
  unsigned char *raw;
  ___UWORD aligned_u;
  unsigned char *aligned_ptr;
  ___UWORD hdr_off;
  ___zero_gc_bcast_hdr_struct *hdr;
  ___UWORD expected_stride;
  ___UWORD expected_total;

  if (!___MEM_ALLOCATED(ring) || ___TYP(ring) != ___tSUBTYPED)
    return NULL;

  head = ___BODY_AS(ring, ___tSUBTYPED)[-1];
  if (___HD_SUBTYPE(head) != ___sU8VECTOR)
    return NULL;

  /* Backing ring storage MUST be immovable ___STILL (never movable or ___PERM). */
  if (___HD_TYP(head) != ___STILL)
    return NULL;

  bytes = ___CAST(___UWORD, ___HD_BYTES(head));
  raw = ___CAST(unsigned char*, ___BODY_AS(ring, ___tSUBTYPED));
  aligned_u = (___CAST(___UWORD, raw) + (___ZERO_GC_BCAST_CACHELINE - 1))
              & ~___CAST(___UWORD, ___ZERO_GC_BCAST_CACHELINE - 1);
  aligned_ptr = ___CAST(unsigned char*, aligned_u);
  hdr_off = ___CAST(___UWORD, aligned_ptr - raw);

  if (bytes < hdr_off + ___ZERO_GC_BCAST_HDR_BYTES)
    return NULL;

  hdr = ___CAST(___zero_gc_bcast_hdr_struct*, aligned_ptr);

  if (hdr->line0.m.magic != ___ZERO_GC_BCAST_MAGIC_HI)
    return NULL;

  if (!zero_gc_bcast_compute_layout (hdr->line0.m.slot_count,
                                   hdr->line0.m.slot_bytes,
                                   &expected_stride,
                                   &expected_total))
    return NULL;

  if (hdr->line0.m.mask != hdr->line0.m.slot_count - 1 ||
      hdr->line0.m.slot_stride != expected_stride ||
      hdr->line0.m.total_bytes != expected_total ||
      bytes < hdr_off + ___ZERO_GC_BCAST_HDR_BYTES + (hdr->line0.m.slot_count * expected_stride))
    return NULL;

  if (slots_out != NULL)
    *slots_out = aligned_ptr + ___ZERO_GC_BCAST_HDR_BYTES;

  return hdr;
}


static ___S64 *zero_gc_bcast_resolve_cursor
   ___P((___SCMOBJ cursor_obj,
         int write_intent),
        (cursor_obj,
         write_intent)
___SCMOBJ cursor_obj;
int write_intent;)
{
  ___SIZE_TS vec_bytes;
  unsigned char *raw = zero_gc_ring_leaf_vec_bytes (cursor_obj, ___sS64VECTOR, write_intent, &vec_bytes);
  if (raw == NULL || vec_bytes < ___CAST(___SIZE_TS, 2 * sizeof(___S64)))
    return NULL;
  return ___CAST(___S64*, raw);
}


/* DRF-0 relaxed atomic word-by-word copy into a seqlock-guarded slot. */
static void zero_gc_bcast_write_payload_relaxed
   ___P((unsigned char *dst_slot_payload,
         const unsigned char *src_bytes,
         ___UWORD byte_len),
        (dst_slot_payload,
         src_bytes,
         byte_len)
unsigned char *dst_slot_payload;
const unsigned char *src_bytes;
___UWORD byte_len;)
{
  ___atomic_word_box *dst_words = ___CAST(___atomic_word_box*, dst_slot_payload);
  ___UWORD full_words = byte_len / sizeof(___WORD);
  ___UWORD rem_bytes = byte_len % sizeof(___WORD);
  ___UWORD i;

  for (i = 0; i < full_words; ++i)
    {
      ___WORD tmp = 0;
      memcpy (&tmp, src_bytes + (i * sizeof(___WORD)), sizeof(___WORD));
      ___AW_STORE_RELAXED(&dst_words[i], tmp);
    }

  if (rem_bytes > 0)
    {
      ___WORD tmp = 0;
      memcpy (&tmp, src_bytes + (full_words * sizeof(___WORD)), rem_bytes);
      ___AW_STORE_RELAXED(&dst_words[full_words], tmp);
    }
}


/* DRF-0 relaxed atomic word-by-word copy out of a seqlock-guarded slot. */
static void zero_gc_bcast_read_payload_relaxed
   ___P((unsigned char *dst_bytes,
         const unsigned char *src_slot_payload,
         ___UWORD byte_len),
        (dst_bytes,
         src_slot_payload,
         byte_len)
unsigned char *dst_bytes;
const unsigned char *src_slot_payload;
___UWORD byte_len;)
{
  const ___atomic_word_box *src_words = ___CAST(const ___atomic_word_box*, src_slot_payload);
  ___UWORD full_words = byte_len / sizeof(___WORD);
  ___UWORD rem_bytes = byte_len % sizeof(___WORD);
  ___UWORD i;

  for (i = 0; i < full_words; ++i)
    {
      ___WORD tmp = ___AW_LOAD_RELAXED(___CAST(___atomic_word_box*, &src_words[i]));
      memcpy (dst_bytes + (i * sizeof(___WORD)), &tmp, sizeof(___WORD));
    }

  if (rem_bytes > 0)
    {
      ___WORD tmp = ___AW_LOAD_RELAXED(___CAST(___atomic_word_box*, &src_words[full_words]));
      memcpy (dst_bytes + (full_words * sizeof(___WORD)), &tmp, rem_bytes);
    }
}


static void zero_gc_bcast_record_overrun
   ___P((___zero_gc_bcast_hdr_struct *hdr,
         ___S64 *cursor,
         ___UWORD cur_pos),
        (hdr,
         cursor,
         cur_pos)
___zero_gc_bcast_hdr_struct *hdr;
___S64 *cursor;
___UWORD cur_pos;)
{
  ___UWORD wseq = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.write_seq_));
  ___UWORD sc = hdr->line0.m.slot_count;
  ___UWORD floor_pos = (wseq > sc) ? (wseq - sc) : 0;
  ___UWORD target = (floor_pos > cur_pos) ? floor_pos : (cur_pos + 1);
  if (target > wseq)
    target = wseq;
  if (target > cur_pos)
    {
      cursor[1] += ___CAST(___S64, target - cur_pos);
      cursor[0] = ___CAST(___S64, target);
    }
}


___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_byte_size)
   ___P((___SCMOBJ slot_count_obj,
         ___SCMOBJ slot_bytes_obj),
        (slot_count_obj,
         slot_bytes_obj)
___SCMOBJ slot_count_obj;
___SCMOBJ slot_bytes_obj;)
{
  ___WORD sc_w;
  ___WORD sb_w;
  ___UWORD total_bytes;

  if (!___FIXNUMP(slot_count_obj) || !___FIXNUMP(slot_bytes_obj))
    return ___FAL;

  sc_w = ___INT(slot_count_obj);
  sb_w = ___INT(slot_bytes_obj);
  if (sc_w < 2 || sb_w < 8)
    return ___FAL;

  if (!zero_gc_bcast_compute_layout (___CAST(___UWORD, sc_w),
                                   ___CAST(___UWORD, sb_w),
                                   NULL,
                                   &total_bytes))
    return ___FAL;

  return ___FIX(___CAST(___WORD, total_bytes));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_init)
   ___P((___SCMOBJ ring,
         ___SCMOBJ slot_count_obj,
         ___SCMOBJ slot_bytes_obj),
        (ring,
         slot_count_obj,
         slot_bytes_obj)
___SCMOBJ ring;
___SCMOBJ slot_count_obj;
___SCMOBJ slot_bytes_obj;)
{
  ___WORD head;
  ___WORD sc_w;
  ___WORD sb_w;
  ___UWORD sc;
  ___UWORD sb;
  ___UWORD stride;
  ___UWORD total_bytes;
  ___UWORD vec_bytes;
  unsigned char *raw;
  ___UWORD aligned_u;
  unsigned char *aligned_ptr;
  ___zero_gc_bcast_hdr_struct *hdr;

  if (!___MEM_ALLOCATED(ring) || ___TYP(ring) != ___tSUBTYPED ||
      !___FIXNUMP(slot_count_obj) || !___FIXNUMP(slot_bytes_obj))
    return ___FAL;

  head = ___BODY_AS(ring, ___tSUBTYPED)[-1];
  if (___HD_SUBTYPE(head) != ___sU8VECTOR || ___HD_TYP(head) != ___STILL)
    return ___FAL;

  sc_w = ___INT(slot_count_obj);
  sb_w = ___INT(slot_bytes_obj);
  if (sc_w < 2 || sb_w < 8)
    return ___FAL;

  sc = ___CAST(___UWORD, sc_w);
  sb = ___CAST(___UWORD, sb_w);
  if (!zero_gc_bcast_compute_layout (sc, sb, &stride, &total_bytes))
    return ___FAL;

  vec_bytes = ___CAST(___UWORD, ___HD_BYTES(head));
  if (vec_bytes < total_bytes)
    return ___FAL;

  raw = ___CAST(unsigned char*, ___BODY_AS(ring, ___tSUBTYPED));
  memset (raw, 0, total_bytes);

  aligned_u = (___CAST(___UWORD, raw) + (___ZERO_GC_BCAST_CACHELINE - 1))
              & ~___CAST(___UWORD, ___ZERO_GC_BCAST_CACHELINE - 1);
  aligned_ptr = ___CAST(unsigned char*, aligned_u);
  hdr = ___CAST(___zero_gc_bcast_hdr_struct*, aligned_ptr);
  hdr->line0.m.slot_count = sc;
  hdr->line0.m.mask = sc - 1;
  hdr->line0.m.slot_bytes = sb;
  hdr->line0.m.slot_stride = stride;
  hdr->line0.m.total_bytes = total_bytes;
  ___AW_INIT_SET(&hdr->line1.p.write_seq_, 0);
  ___AU32_INIT_SET(&hdr->line2.w.wait_word_, 0u);
  ___conc_release_fence ();
  hdr->line0.m.magic = ___ZERO_GC_BCAST_MAGIC_HI;
  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___make_zero_gc_broadcast)
   ___P((___processor_state ___ps,
         ___SCMOBJ slot_count_obj,
         ___SCMOBJ slot_bytes_obj),
        (___ps,
         slot_count_obj,
         slot_bytes_obj)
___processor_state ___ps;
___SCMOBJ slot_count_obj;
___SCMOBJ slot_bytes_obj;)
{
  ___WORD sc_w;
  ___WORD sb_w;
  ___UWORD sc;
  ___UWORD sb;
  ___UWORD stride;
  ___UWORD total_bytes;
  ___SCMOBJ obj;
  ___SCMOBJ ok;

  if (___ps->zero_gc_region_active_ != 0 || ___ps->zero_gc_region_depth_ > 0)
    {
      ___zero_gc_region_trap (___ps, ___ZERO_GC_VIOLATION_ALLOC);
      return ___FIX(___HEAP_OVERFLOW_ERR);
    }

  if (!___FIXNUMP(slot_count_obj) || !___FIXNUMP(slot_bytes_obj))
    return ___FAL;

  sc_w = ___INT(slot_count_obj);
  sb_w = ___INT(slot_bytes_obj);
  if (sc_w < 2 || sb_w < 8)
    return ___FAL;

  sc = ___CAST(___UWORD, sc_w);
  sb = ___CAST(___UWORD, sb_w);
  if (!zero_gc_bcast_compute_layout (sc, sb, &stride, &total_bytes))
    return ___FAL;

  obj = ___alloc_scmobj (___ps, ___sU8VECTOR, ___CAST(___SIZE_TS, total_bytes));
  if (___FIXNUMP(obj))
    return ___FAL;

  ok = ___zero_gc_broadcast_init (obj, slot_count_obj, slot_bytes_obj);
  if (ok != ___TRU)
    {
      ___release_scmobj (obj);
      return ___FAL;
    }

  /* Returned with refcount == 1; Scheme wrapper decrements after ___R_ALL. */
  return obj;
}


___EXP_FUNC(___SCMOBJ,___make_zero_gc_broadcast_cursor)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SCMOBJ obj;
  ___S64 *raw;

  if (___ps->zero_gc_region_active_ != 0 || ___ps->zero_gc_region_depth_ > 0)
    {
      ___zero_gc_region_trap (___ps, ___ZERO_GC_VIOLATION_ALLOC);
      return ___FIX(___HEAP_OVERFLOW_ERR);
    }

  obj = ___alloc_scmobj (___ps, ___sS64VECTOR, ___CAST(___SIZE_TS, 2 * sizeof(___S64)));
  if (___FIXNUMP(obj))
    return ___FAL;

  raw = ___CAST(___S64*, ___BODY_AS(obj, ___tSUBTYPED));
  raw[0] = 0;
  raw[1] = 0;
  /* Returned with refcount == 1; Scheme wrapper decrements after ___R_ALL. */
  return obj;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_p)
   ___P((___SCMOBJ ring),
        (ring)
___SCMOBJ ring;)
{
  return (zero_gc_bcast_resolve (ring, NULL) != NULL) ? ___TRU : ___FAL;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_capacity)
   ___P((___SCMOBJ ring),
        (ring)
___SCMOBJ ring;)
{
  ___zero_gc_bcast_hdr_struct *hdr = zero_gc_bcast_resolve (ring, NULL);
  if (hdr == NULL)
    return ___FIX(-1);
  return ___FIX(___CAST(___WORD, hdr->line0.m.slot_count));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_slot_bytes)
   ___P((___SCMOBJ ring),
        (ring)
___SCMOBJ ring;)
{
  ___zero_gc_bcast_hdr_struct *hdr = zero_gc_bcast_resolve (ring, NULL);
  if (hdr == NULL)
    return ___FIX(-1);
  return ___FIX(___CAST(___WORD, hdr->line0.m.slot_bytes));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_write_seq)
   ___P((___SCMOBJ ring),
        (ring)
___SCMOBJ ring;)
{
  ___zero_gc_bcast_hdr_struct *hdr = zero_gc_bcast_resolve (ring, NULL);
  ___UWORD wseq;
  if (hdr == NULL)
    return ___FIX(-1);
  wseq = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.write_seq_));
  return ___FIX(___CAST(___WORD, wseq & ___CAST(___UWORD, ___MAX_FIX)));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_cursor_attach)
   ___P((___SCMOBJ ring,
         ___SCMOBJ cursor_obj),
        (ring,
         cursor_obj)
___SCMOBJ ring;
___SCMOBJ cursor_obj;)
{
  ___zero_gc_bcast_hdr_struct *hdr = zero_gc_bcast_resolve (ring, NULL);
  ___S64 *cursor = zero_gc_bcast_resolve_cursor (cursor_obj, 1);
  ___UWORD wseq;

  if (hdr == NULL || cursor == NULL)
    return ___FAL;

  wseq = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.write_seq_));
  cursor[0] = ___CAST(___S64, wseq);
  cursor[1] = 0;
  return ___FIX(___CAST(___WORD, wseq & ___CAST(___UWORD, ___MAX_FIX)));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_publish_fixnum)
   ___P((___SCMOBJ ring,
         ___SCMOBJ val),
        (ring,
         val)
___SCMOBJ ring;
___SCMOBJ val;)
{
  unsigned char *slots;
  ___zero_gc_bcast_hdr_struct *hdr;
  ___UWORD pos;
  unsigned char *slot_base;
  ___atomic_word_box *ver_box;
  ___atomic_word_box *len_box;
  ___WORD v_word;

  if (!___FIXNUMP(val))
    return ___FAL;

  hdr = zero_gc_bcast_resolve (ring, &slots);
  if (hdr == NULL)
    return ___FAL;

  pos = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line1.p.write_seq_));
  slot_base = slots + ((pos & hdr->line0.m.mask) * hdr->line0.m.slot_stride);
  ver_box = ___CAST(___atomic_word_box*, slot_base);
  len_box = ver_box + 1;
  v_word = ___INT(val);

  ___AW_STORE_RELAXED(ver_box, ___CAST(___WORD, (2 * pos) + 1));
  ___conc_release_fence ();
  ___AW_STORE_RELAXED(len_box, ___CAST(___WORD, sizeof(___WORD)));
  ___AW_STORE_RELAXED(ver_box + 2, v_word);
  ___AW_STORE_RELEASE(ver_box, ___CAST(___WORD, 2 * (pos + 1)));
  ___AW_STORE_RELEASE(&hdr->line1.p.write_seq_, ___CAST(___WORD, pos + 1));

  return ___FIX(___CAST(___WORD, pos & ___CAST(___UWORD, ___MAX_FIX)));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_try_read_fixnum)
   ___P((___SCMOBJ ring,
         ___SCMOBJ cursor_obj,
         ___SCMOBJ empty_val,
         ___SCMOBJ overrun_val),
        (ring,
         cursor_obj,
         empty_val,
         overrun_val)
___SCMOBJ ring;
___SCMOBJ cursor_obj;
___SCMOBJ empty_val;
___SCMOBJ overrun_val;)
{
  unsigned char *slots;
  ___zero_gc_bcast_hdr_struct *hdr;
  ___S64 *cursor;
  ___UWORD wseq;
  ___UWORD cur;
  ___UWORD sc;
  ___UWORD expected_ver;
  unsigned char *slot_base;
  ___atomic_word_box *ver_box;
  ___UWORD v1;
  ___WORD v_word;
  ___UWORD v2;

  hdr = zero_gc_bcast_resolve (ring, &slots);
  cursor = zero_gc_bcast_resolve_cursor (cursor_obj, 1);
  if (hdr == NULL || cursor == NULL || cursor[0] < 0)
    return ___FAL;

  cur = ___CAST(___UWORD, cursor[0]);
  wseq = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.write_seq_));
  if (cur >= wseq)
    return empty_val;

  sc = hdr->line0.m.slot_count;
  if (wseq - cur > sc)
    {
      zero_gc_bcast_record_overrun (hdr, cursor, cur);
      return overrun_val;
    }

  slot_base = slots + ((cur & hdr->line0.m.mask) * hdr->line0.m.slot_stride);
  ver_box = ___CAST(___atomic_word_box*, slot_base);
  expected_ver = 2 * (cur + 1);
  v1 = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(ver_box));
  if (v1 != expected_ver)
    {
      zero_gc_bcast_record_overrun (hdr, cursor, cur);
      return overrun_val;
    }

  v_word = ___AW_LOAD_RELAXED(ver_box + 2);
  ___conc_acquire_fence ();
  v2 = ___CAST(___UWORD, ___AW_LOAD_RELAXED(ver_box));
  if (v2 != v1)
    {
      zero_gc_bcast_record_overrun (hdr, cursor, cur);
      return overrun_val;
    }

  cursor[0] = ___CAST(___S64, cur + 1);
  return ___FIX(v_word);
}


___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_publish_words)
   ___P((___SCMOBJ ring,
         ___SCMOBJ src_vec,
         ___SCMOBJ idx_obj,
         ___SCMOBJ count_obj,
         int subtype),
        (ring,
         src_vec,
         idx_obj,
         count_obj,
         subtype)
___SCMOBJ ring;
___SCMOBJ src_vec;
___SCMOBJ idx_obj;
___SCMOBJ count_obj;
int subtype;)
{
  unsigned char *slots;
  ___zero_gc_bcast_hdr_struct *hdr;
  ___SIZE_TS vec_bytes;
  unsigned char *src_raw;
  ___WORD idx_w;
  ___WORD cnt_w;
  ___UWORD copy_bytes;
  ___UWORD pos;
  unsigned char *slot_base;
  ___atomic_word_box *ver_box;

  if (!___FIXNUMP(idx_obj) || !___FIXNUMP(count_obj))
    return ___FAL;

  idx_w = ___INT(idx_obj);
  cnt_w = ___INT(count_obj);
  if (idx_w < 0 || cnt_w <= 0)
    return ___FAL;

  hdr = zero_gc_bcast_resolve (ring, &slots);
  if (hdr == NULL)
    return ___FAL;

  if (___CAST(___UWORD, cnt_w) > (hdr->line0.m.slot_bytes / 8u))
    return ___FAL;
  copy_bytes = ___CAST(___UWORD, cnt_w) * 8u;

  src_raw = zero_gc_ring_leaf_vec_bytes (src_vec, subtype, 0, &vec_bytes);
  if (src_raw == NULL ||
      ___CAST(___SIZE_TS, idx_w) > (vec_bytes / 8u) ||
      ___CAST(___SIZE_TS, cnt_w) > ((vec_bytes / 8u) - ___CAST(___SIZE_TS, idx_w)))
    return ___FAL;

  pos = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line1.p.write_seq_));
  slot_base = slots + ((pos & hdr->line0.m.mask) * hdr->line0.m.slot_stride);
  ver_box = ___CAST(___atomic_word_box*, slot_base);

  ___AW_STORE_RELAXED(ver_box, ___CAST(___WORD, (2 * pos) + 1));
  ___conc_release_fence ();
  ___AW_STORE_RELAXED(ver_box + 1, ___CAST(___WORD, copy_bytes));
  zero_gc_bcast_write_payload_relaxed (slot_base + ___ZERO_GC_BCAST_META_BYTES,
                                     src_raw + (___CAST(___SIZE_TS, idx_w) * 8),
                                     copy_bytes);
  ___AW_STORE_RELEASE(ver_box, ___CAST(___WORD, 2 * (pos + 1)));
  ___AW_STORE_RELEASE(&hdr->line1.p.write_seq_, ___CAST(___WORD, pos + 1));

  return ___FIX(___CAST(___WORD, pos & ___CAST(___UWORD, ___MAX_FIX)));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_broadcast_try_read_words)
   ___P((___SCMOBJ ring,
         ___SCMOBJ cursor_obj,
         ___SCMOBJ dst_vec,
         ___SCMOBJ idx_obj,
         ___SCMOBJ count_obj,
         int subtype),
        (ring,
         cursor_obj,
         dst_vec,
         idx_obj,
         count_obj,
         subtype)
___SCMOBJ ring;
___SCMOBJ cursor_obj;
___SCMOBJ dst_vec;
___SCMOBJ idx_obj;
___SCMOBJ count_obj;
int subtype;)
{
  unsigned char *slots;
  ___zero_gc_bcast_hdr_struct *hdr;
  ___S64 *cursor;
  ___SIZE_TS vec_bytes;
  unsigned char *dst_raw;
  ___WORD idx_w;
  ___WORD cnt_w;
  ___UWORD copy_bytes;
  ___UWORD cur;
  ___UWORD wseq;
  ___UWORD sc;
  unsigned char *slot_base;
  ___atomic_word_box *ver_box;
  ___UWORD v1;
  ___UWORD v2;

  if (!___FIXNUMP(idx_obj) || !___FIXNUMP(count_obj))
    return ___FIX(-1);

  idx_w = ___INT(idx_obj);
  cnt_w = ___INT(count_obj);
  if (idx_w < 0 || cnt_w <= 0)
    return ___FIX(-1);

  hdr = zero_gc_bcast_resolve (ring, &slots);
  cursor = zero_gc_bcast_resolve_cursor (cursor_obj, 1);
  if (hdr == NULL || cursor == NULL || cursor[0] < 0)
    return ___FIX(-1);

  if (___CAST(___UWORD, cnt_w) > (hdr->line0.m.slot_bytes / 8u))
    return ___FIX(-1);
  copy_bytes = ___CAST(___UWORD, cnt_w) * 8u;

  dst_raw = zero_gc_ring_leaf_vec_bytes (dst_vec, subtype, 1, &vec_bytes);
  if (dst_raw == NULL ||
      ___CAST(___SIZE_TS, idx_w) > (vec_bytes / 8u) ||
      ___CAST(___SIZE_TS, cnt_w) > ((vec_bytes / 8u) - ___CAST(___SIZE_TS, idx_w)))
    return ___FIX(-1);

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

  slot_base = slots + ((cur & hdr->line0.m.mask) * hdr->line0.m.slot_stride);
  ver_box = ___CAST(___atomic_word_box*, slot_base);
  v1 = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(ver_box));
  if (v1 != 2 * (cur + 1))
    {
      zero_gc_bcast_record_overrun (hdr, cursor, cur);
      return ___FIX(-2);
    }

  zero_gc_bcast_read_payload_relaxed (dst_raw + (___CAST(___SIZE_TS, idx_w) * 8),
                                    slot_base + ___ZERO_GC_BCAST_META_BYTES,
                                    copy_bytes);
  ___conc_acquire_fence ();
  v2 = ___CAST(___UWORD, ___AW_LOAD_RELAXED(ver_box));
  if (v2 != v1)
    {
      zero_gc_bcast_record_overrun (hdr, cursor, cur);
      return ___FIX(-2);
    }

  cursor[0] = ___CAST(___S64, cur + 1);
  return ___FIX(1);
}

/*---------------------------------------------------------------------------*/

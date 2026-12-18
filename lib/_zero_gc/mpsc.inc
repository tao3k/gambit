/*---------------------------------------------------------------------------*/

/*
 * Bounded Sequence-Stamped Lock-Free MPSC Fan-In Ring Channel for Zero-GC Isolation.
 *
 * Enables multiple concurrent producers (GC-managed I/O/network cores or
 * Zero-GC enclaves) to fan-in structured frames into a single wait-free
 * consumer core (e.g., an isolated matching engine inside `##with-zero-gc-region`)
 * with zero locks, zero heap allocations, and zero GC write barriers.
 *
 * Memory Custody & Cache-Line Architecture:
 *   - Backed directly by an immovable leaf `___STILL` `___sU8VECTOR` so it
 *     introduces zero new GC object types, requires zero GC pointer scanning,
 *     and passes straight through `##with-zero-gc-region` leaf-still validation
 *     and refcount pinning strictly prior to outer park.
 *   - Header is placed at the first 128-byte-aligned address inside the still
 *     body (constant for the lifetime of the immovable still object) to
 *     eliminate false sharing on both 64-byte x86-64 and 128-byte ARM64
 *     cache lines:
 *       Line 0 (bytes   0..127): immutable geometry (`magic`, `slot_count`,
 *                                `mask`, `slot_bytes`, `slot_stride`,
 *                                `total_payload_bytes`).
 *       Line 1 (bytes 128..255): shared multi-producer CAS cursor `enqueue_pos_`.
 *       Line 2 (bytes 256..383): single-consumer cursor `dequeue_pos_`.
 *       Line 3 (bytes 384..511): generation-tagged off-heap futex `wait_word_`
 *                                isolated on its own cache line (zero false
 *                                sharing with producer/consumer cursors).
 *       Bytes  512+            : `slot_count` 128-byte-aligned slots, each
 *                                beginning with an atomic `seq_` turnstile
 *                                (initialized to `0..slot_count-1`) followed
 *                                by `slot_bytes` of payload storage.
 *
 * Weak-Memory Ordering & Formal Proofs
 * (`verification/gambit-smp-formal/modern-design/asymmetric-gc-handshake/`):
 *   - `zero_gc_mpsc_ring.qnt` (ultra-aggressive overlay, 6/6 mutants killed)
 *   - `zero_gc_mpsc_ring_pso.c` (cbmc --mm pso, 3-thread, 7/7 mutants killed)
 *   - `ZeroGcMpscRingRefinement.lean` (unbounded inductive + 4/4 BackwardSearch)
 */

#define ___ZERO_GC_MPSC_MAGIC          ___CAST(___U64, 0x474D42544D505331ULL)
#define ___ZERO_GC_MPSC_CACHELINE      128
#define ___ZERO_GC_MPSC_HDR_BYTES      512
#define ___ZERO_GC_MPSC_MIN_SLOTS      2
#define ___ZERO_GC_MPSC_MAX_SLOTS      1048576
#define ___ZERO_GC_MPSC_MIN_SLOT_BYTES 8
#define ___ZERO_GC_MPSC_MAX_SLOT_BYTES 65536
#define ___ZERO_GC_MPSC_SEQ_BYTES      8

typedef struct ___zero_gc_mpsc_meta_struct
  {
    ___U64 magic;
    ___UWORD slot_count;
    ___UWORD mask;
    ___UWORD slot_bytes;
    ___UWORD slot_stride;
    ___UWORD total_payload_bytes;
  } ___zero_gc_mpsc_meta_struct;

typedef struct ___zero_gc_mpsc_prod_struct
  {
    ___atomic_word_box enqueue_pos_;
  } ___zero_gc_mpsc_prod_struct;

typedef struct ___zero_gc_mpsc_cons_struct
  {
    ___atomic_word_box dequeue_pos_;
  } ___zero_gc_mpsc_cons_struct;

typedef struct ___zero_gc_mpsc_wait_struct
  {
    ___atomic_u32_box wait_word_;
  } ___zero_gc_mpsc_wait_struct;

typedef struct ___zero_gc_mpsc_hdr_struct
  {
    union
      {
        ___zero_gc_mpsc_meta_struct m;
        unsigned char pad[___ZERO_GC_MPSC_CACHELINE];
      } line0;
    union
      {
        ___zero_gc_mpsc_prod_struct p;
        unsigned char pad[___ZERO_GC_MPSC_CACHELINE];
      } line1;
    union
      {
        ___zero_gc_mpsc_cons_struct c;
        unsigned char pad[___ZERO_GC_MPSC_CACHELINE];
      } line2;
    union
      {
        ___zero_gc_mpsc_wait_struct w;
        unsigned char pad[___ZERO_GC_MPSC_CACHELINE];
      } line3;
  } ___zero_gc_mpsc_hdr_struct;

typedef char ___zero_gc_mpsc_hdr_size_assert
  [(sizeof (___zero_gc_mpsc_hdr_struct) == ___ZERO_GC_MPSC_HDR_BYTES) ? 1 : -1];

typedef char ___zero_gc_mpsc_seq_size_assert
  [(sizeof (___atomic_word_box) <= ___ZERO_GC_MPSC_SEQ_BYTES) ? 1 : -1];


static ___zero_gc_mpsc_hdr_struct *zero_gc_mpsc_resolve
   ___P((___SCMOBJ ring,
         unsigned char **slots_out),
        (ring,
         slots_out)
___SCMOBJ ring;
unsigned char **slots_out;)
{
  ___WORD hd;
  ___SIZE_TS byte_len;
  unsigned char *raw;
  ___UWORD aligned_u;
  unsigned char *aligned_ptr;
  ___SIZE_TS hdr_off;
  ___zero_gc_mpsc_hdr_struct *hdr;
  ___UWORD sc;
  ___UWORD sb;
  ___UWORD stride;

  if (!___MEM_ALLOCATED(ring) || ___TYP(ring) != ___tSUBTYPED)
    return NULL;

  hd = ___BODY_AS(ring, ___tSUBTYPED)[-1];

  /* Ring storage MUST be an immovable leaf ___STILL u8vector. */
  if (___HD_TYP(hd) != ___STILL || ___HD_SUBTYPE(hd) != ___sU8VECTOR)
    return NULL;

  byte_len = ___CAST(___SIZE_TS, ___HD_BYTES(hd));
  raw = ___CAST(unsigned char*, ___BODY_AS(ring, ___tSUBTYPED));
  aligned_u = (___CAST(___UWORD, raw) + (___ZERO_GC_MPSC_CACHELINE - 1))
              & ~___CAST(___UWORD, ___ZERO_GC_MPSC_CACHELINE - 1);
  aligned_ptr = ___CAST(unsigned char*, aligned_u);
  hdr_off = ___CAST(___SIZE_TS, aligned_ptr - raw);

  if (byte_len < hdr_off + ___ZERO_GC_MPSC_HDR_BYTES)
    return NULL;

  hdr = ___CAST(___zero_gc_mpsc_hdr_struct*, aligned_ptr);
  if (hdr->line0.m.magic != ___ZERO_GC_MPSC_MAGIC)
    return NULL;

  sc = hdr->line0.m.slot_count;
  sb = hdr->line0.m.slot_bytes;
  stride = hdr->line0.m.slot_stride;

  if (sc < ___ZERO_GC_MPSC_MIN_SLOTS || sc > ___ZERO_GC_MPSC_MAX_SLOTS ||
      (sc & (sc - 1)) != 0 || hdr->line0.m.mask != sc - 1 ||
      sb < ___ZERO_GC_MPSC_MIN_SLOT_BYTES || sb > ___ZERO_GC_MPSC_MAX_SLOT_BYTES ||
      (sb & 7) != 0 ||
      stride < ___ZERO_GC_MPSC_SEQ_BYTES + sb ||
      (stride & (___ZERO_GC_MPSC_CACHELINE - 1)) != 0 ||
      hdr->line0.m.total_payload_bytes != sc * stride ||
      byte_len < hdr_off + ___ZERO_GC_MPSC_HDR_BYTES +
                 ___CAST(___SIZE_TS, hdr->line0.m.total_payload_bytes))
    return NULL;

  if (slots_out != NULL)
    *slots_out = aligned_ptr + ___ZERO_GC_MPSC_HDR_BYTES;

  return hdr;
}


/*
 * Lock-free multi-producer slot claim:
 *   1. Read `pos = enqueue_pos_` (relaxed) and inspect `slot->seq_` (acquire).
 *   2. If `diff == seq - pos == 0`, attempt CAS(`enqueue_pos_`, pos -> pos + 1).
 *      On CAS success, caller owns slot `pos` exclusively until it publishes
 *      `slot->seq_ = pos + 1` (release).
 *   3. If `diff < 0`, ring is full (slot still occupied or uncommitted) -> fail.
 *   4. If `diff > 0`, another producer claimed `pos`; reload `enqueue_pos_`.
 */
static int zero_gc_mpsc_claim_write_slot
   ___P((___processor_state ___ps,
         ___zero_gc_mpsc_hdr_struct *hdr,
         unsigned char *slots,
         ___UWORD *pos_out,
         unsigned char **slot_base_out),
        (___ps,
         hdr,
         slots,
         pos_out,
         slot_base_out)
___processor_state ___ps;
___zero_gc_mpsc_hdr_struct *hdr;
unsigned char *slots;
___UWORD *pos_out;
unsigned char **slot_base_out;)
{
  ___UWORD mask = hdr->line0.m.mask;
  ___UWORD stride = hdr->line0.m.slot_stride;
  ___UWORD pos = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line1.p.enqueue_pos_));

  (void)___ps;

  for (;;)
    {
      unsigned char *slot_base = slots + ((pos & mask) * stride);
      ___atomic_word_box *seq_box = ___CAST(___atomic_word_box*, slot_base);
      ___UWORD seq = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(seq_box));
      ___WORD diff = ___CAST(___WORD, seq - pos);

      if (diff == 0)
        {
          ___WORD prev = ___AW_CAS(&hdr->line1.p.enqueue_pos_,
                                   ___CAST(___WORD, pos),
                                   ___CAST(___WORD, pos + 1));
          if (___CAST(___UWORD, prev) == pos)
            {
              *pos_out = pos;
              *slot_base_out = slot_base;
              return 1;
            }
          pos = ___CAST(___UWORD, prev);
        }
      else if (diff < 0)
        {
          return 0;
        }
      else
        {
          pos = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line1.p.enqueue_pos_));
        }
    }
}


/*
 * Wait-free single-consumer slot probe:
 *   Reads `pos = dequeue_pos_` and acquires `slot->seq_`. If `seq < pos + 1`
 *   (ring empty OR producer still writing its claimed slot), returns 0
 *   immediately without waiting on any producer.
 */
static int zero_gc_mpsc_acquire_read_slot
   ___P((___zero_gc_mpsc_hdr_struct *hdr,
         unsigned char *slots,
         ___UWORD *pos_out,
         unsigned char **slot_base_out),
        (hdr,
         slots,
         pos_out,
         slot_base_out)
___zero_gc_mpsc_hdr_struct *hdr;
unsigned char *slots;
___UWORD *pos_out;
unsigned char **slot_base_out;)
{
  ___UWORD pos = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line2.c.dequeue_pos_));
  unsigned char *slot_base = slots + ((pos & hdr->line0.m.mask) * hdr->line0.m.slot_stride);
  ___atomic_word_box *seq_box = ___CAST(___atomic_word_box*, slot_base);
  ___UWORD seq = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(seq_box));
  ___WORD diff = ___CAST(___WORD, seq - (pos + 1));

  if (diff < 0)
    return 0;

  *pos_out = pos;
  *slot_base_out = slot_base;
  return 1;
}


___EXP_FUNC(___SCMOBJ,___make_zero_gc_mpsc)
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
  ___UWORD payload_bytes;
  ___SIZE_TS total_bytes;
  ___SCMOBJ obj;
  unsigned char *raw;
  ___UWORD aligned_u;
  unsigned char *aligned_ptr;
  ___zero_gc_mpsc_hdr_struct *hdr;
  unsigned char *slots;
  ___UWORD i;

  if (___ps->zero_gc_region_active_ != 0 || ___ps->zero_gc_region_depth_ > 0)
    {
      ___zero_gc_region_trap (___ps, ___ZERO_GC_VIOLATION_ALLOC);
      return ___FIX(___HEAP_OVERFLOW_ERR);
    }

  if (!___FIXNUMP(slot_count_obj) || !___FIXNUMP(slot_bytes_obj))
    return ___FIX(___UNKNOWN_ERR);

  sc_w = ___INT(slot_count_obj);
  sb_w = ___INT(slot_bytes_obj);

  if (sc_w < ___ZERO_GC_MPSC_MIN_SLOTS || sc_w > ___ZERO_GC_MPSC_MAX_SLOTS ||
      sb_w < ___ZERO_GC_MPSC_MIN_SLOT_BYTES || sb_w > ___ZERO_GC_MPSC_MAX_SLOT_BYTES)
    return ___FIX(___UNKNOWN_ERR);

  sc = ___CAST(___UWORD, sc_w);
  sb = ___CAST(___UWORD, sb_w);

  if ((sc & (sc - 1)) != 0 || (sb & 7) != 0)
    return ___FIX(___UNKNOWN_ERR);

  stride = (___ZERO_GC_MPSC_SEQ_BYTES + sb + (___ZERO_GC_MPSC_CACHELINE - 1))
           & ~___CAST(___UWORD, ___ZERO_GC_MPSC_CACHELINE - 1);

  if (sc > (___CAST(___UWORD, ___MAX_FIX) / stride))
    return ___FIX(___HEAP_OVERFLOW_ERR);

  payload_bytes = sc * stride;
  if (payload_bytes > ___CAST(___UWORD, ___MAX_FIX) -
                      (___ZERO_GC_MPSC_CACHELINE + ___ZERO_GC_MPSC_HDR_BYTES))
    return ___FIX(___HEAP_OVERFLOW_ERR);

  total_bytes = ___CAST(___SIZE_TS,
                        ___ZERO_GC_MPSC_CACHELINE + ___ZERO_GC_MPSC_HDR_BYTES + payload_bytes);

  obj = ___alloc_scmobj (___ps, ___sU8VECTOR, total_bytes);
  if (___FIXNUMP(obj))
    return obj;

  raw = ___CAST(unsigned char*, ___BODY_AS(obj, ___tSUBTYPED));
  memset (raw, 0, total_bytes);

  aligned_u = (___CAST(___UWORD, raw) + (___ZERO_GC_MPSC_CACHELINE - 1))
              & ~___CAST(___UWORD, ___ZERO_GC_MPSC_CACHELINE - 1);
  aligned_ptr = ___CAST(unsigned char*, aligned_u);
  hdr = ___CAST(___zero_gc_mpsc_hdr_struct*, aligned_ptr);

  hdr->line0.m.magic = ___ZERO_GC_MPSC_MAGIC;
  hdr->line0.m.slot_count = sc;
  hdr->line0.m.mask = sc - 1;
  hdr->line0.m.slot_bytes = sb;
  hdr->line0.m.slot_stride = stride;
  hdr->line0.m.total_payload_bytes = payload_bytes;

  ___AW_INIT_SET(&hdr->line1.p.enqueue_pos_, 0);
  ___AW_INIT_SET(&hdr->line2.c.dequeue_pos_, 0);
  ___AU32_INIT_SET(&hdr->line3.w.wait_word_, 0u);

  slots = aligned_ptr + ___ZERO_GC_MPSC_HDR_BYTES;
  for (i = 0; i < sc; ++i)
    {
      ___atomic_word_box *seq_box =
        ___CAST(___atomic_word_box*, slots + (i * stride));
      ___AW_INIT_SET(seq_box, ___CAST(___WORD, i));
    }

  /* Release-publish initialized geometry and turnstiles before cross-core sharing. */
  ___AW_STORE_RELEASE(&hdr->line1.p.enqueue_pos_, 0);

  return obj;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_mpsc_try_push_fixnum)
   ___P((___processor_state ___ps,
         ___SCMOBJ ring,
         ___SCMOBJ val),
        (___ps,
         ring,
         val)
___processor_state ___ps;
___SCMOBJ ring;
___SCMOBJ val;)
{
  unsigned char *slots;
  ___zero_gc_mpsc_hdr_struct *hdr;
  ___UWORD pos;
  unsigned char *slot_base;
  ___WORD raw_val;

  if (!___FIXNUMP(val))
    return ___FIX(-1);

  hdr = zero_gc_mpsc_resolve (ring, &slots);
  if (hdr == NULL || hdr->line0.m.slot_bytes < sizeof (___WORD))
    return ___FIX(-1);

  if (!zero_gc_mpsc_claim_write_slot (___ps, hdr, slots, &pos, &slot_base))
    return ___FAL;

  raw_val = val;
  memcpy (slot_base + ___ZERO_GC_MPSC_SEQ_BYTES, &raw_val, sizeof (___WORD));

  ___AW_STORE_RELEASE(___CAST(___atomic_word_box*, slot_base),
                      ___CAST(___WORD, pos + 1));
  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_mpsc_try_pop_fixnum)
   ___P((___SCMOBJ ring),
        (ring)
___SCMOBJ ring;)
{
  unsigned char *slots;
  ___zero_gc_mpsc_hdr_struct *hdr;
  ___UWORD pos;
  unsigned char *slot_base;
  ___WORD raw_val;

  hdr = zero_gc_mpsc_resolve (ring, &slots);
  if (hdr == NULL || hdr->line0.m.slot_bytes < sizeof (___WORD))
    return ___VOID;

  if (!zero_gc_mpsc_acquire_read_slot (hdr, slots, &pos, &slot_base))
    return ___FAL;

  memcpy (&raw_val, slot_base + ___ZERO_GC_MPSC_SEQ_BYTES, sizeof (___WORD));

  ___AW_STORE_RELAXED(&hdr->line2.c.dequeue_pos_, ___CAST(___WORD, pos + 1));
  ___AW_STORE_RELEASE(___CAST(___atomic_word_box*, slot_base),
                      ___CAST(___WORD, pos + hdr->line0.m.slot_count));

  if (!___FIXNUMP(raw_val))
    return ___VOID;

  return raw_val;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_mpsc_try_push_words)
   ___P((___processor_state ___ps,
         ___SCMOBJ ring,
         ___SCMOBJ src_vec,
         ___SCMOBJ src_idx_obj,
         int expected_subtype),
        (___ps,
         ring,
         src_vec,
         src_idx_obj,
         expected_subtype)
___processor_state ___ps;
___SCMOBJ ring;
___SCMOBJ src_vec;
___SCMOBJ src_idx_obj;
int expected_subtype;)
{
  unsigned char *slots;
  ___zero_gc_mpsc_hdr_struct *hdr;
  ___SIZE_TS vec_bytes;
  unsigned char *src_raw;
  ___WORD idx;
  ___SIZE_TS byte_off;
  ___UWORD sb;
  ___UWORD pos;
  unsigned char *slot_base;

  if (!___FIXNUMP(src_idx_obj))
    return ___FIX(-1);

  idx = ___INT(src_idx_obj);
  if (idx < 0)
    return ___FIX(-1);

  hdr = zero_gc_mpsc_resolve (ring, &slots);
  if (hdr == NULL)
    return ___FIX(-1);

  src_raw = zero_gc_ring_leaf_vec_bytes (src_vec, expected_subtype, 0, &vec_bytes);
  if (src_raw == NULL)
    return ___FIX(-1);

  sb = hdr->line0.m.slot_bytes;
  if (___CAST(___SIZE_TS, idx) > (vec_bytes >> 3))
    return ___FIX(-1);

  byte_off = ___CAST(___SIZE_TS, idx) << 3;
  if (byte_off > vec_bytes || ___CAST(___SIZE_TS, sb) > vec_bytes - byte_off)
    return ___FIX(-1);

  if (!zero_gc_mpsc_claim_write_slot (___ps, hdr, slots, &pos, &slot_base))
    return ___FAL;

  memcpy (slot_base + ___ZERO_GC_MPSC_SEQ_BYTES,
          src_raw + byte_off,
          ___CAST(___SIZE_TS, sb));

  ___AW_STORE_RELEASE(___CAST(___atomic_word_box*, slot_base),
                      ___CAST(___WORD, pos + 1));
  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_mpsc_try_pop_words)
   ___P((___SCMOBJ ring,
         ___SCMOBJ dst_vec,
         ___SCMOBJ dst_idx_obj,
         int expected_subtype),
        (ring,
         dst_vec,
         dst_idx_obj,
         expected_subtype)
___SCMOBJ ring;
___SCMOBJ dst_vec;
___SCMOBJ dst_idx_obj;
int expected_subtype;)
{
  unsigned char *slots;
  ___zero_gc_mpsc_hdr_struct *hdr;
  ___SIZE_TS vec_bytes;
  unsigned char *dst_raw;
  ___WORD idx;
  ___SIZE_TS byte_off;
  ___UWORD sb;
  ___UWORD pos;
  unsigned char *slot_base;

  if (!___FIXNUMP(dst_idx_obj))
    return ___FIX(-1);

  idx = ___INT(dst_idx_obj);
  if (idx < 0)
    return ___FIX(-1);

  hdr = zero_gc_mpsc_resolve (ring, &slots);
  if (hdr == NULL)
    return ___FIX(-1);

  dst_raw = zero_gc_ring_leaf_vec_bytes (dst_vec, expected_subtype, 1, &vec_bytes);
  if (dst_raw == NULL)
    return ___FIX(-1);

  sb = hdr->line0.m.slot_bytes;
  if (___CAST(___SIZE_TS, idx) > (vec_bytes >> 3))
    return ___FIX(-1);

  byte_off = ___CAST(___SIZE_TS, idx) << 3;
  if (byte_off > vec_bytes || ___CAST(___SIZE_TS, sb) > vec_bytes - byte_off)
    return ___FIX(-1);

  if (!zero_gc_mpsc_acquire_read_slot (hdr, slots, &pos, &slot_base))
    return ___FAL;

  memcpy (dst_raw + byte_off,
          slot_base + ___ZERO_GC_MPSC_SEQ_BYTES,
          ___CAST(___SIZE_TS, sb));

  ___AW_STORE_RELAXED(&hdr->line2.c.dequeue_pos_, ___CAST(___WORD, pos + 1));
  ___AW_STORE_RELEASE(___CAST(___atomic_word_box*, slot_base),
                      ___CAST(___WORD, pos + hdr->line0.m.slot_count));
  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_mpsc_try_push_u8)
   ___P((___processor_state ___ps,
         ___SCMOBJ ring,
         ___SCMOBJ src_u8,
         ___SCMOBJ len_obj),
        (___ps,
         ring,
         src_u8,
         len_obj)
___processor_state ___ps;
___SCMOBJ ring;
___SCMOBJ src_u8;
___SCMOBJ len_obj;)
{
  unsigned char *slots;
  ___zero_gc_mpsc_hdr_struct *hdr;
  ___SIZE_TS vec_bytes;
  unsigned char *src_raw;
  ___WORD len_w;
  ___U64 len_u64;
  ___UWORD max_payload;
  ___UWORD pos;
  unsigned char *slot_base;
  unsigned char *payload;

  if (!___FIXNUMP(len_obj))
    return ___FIX(-1);

  len_w = ___INT(len_obj);
  if (len_w < 0)
    return ___FIX(-1);

  hdr = zero_gc_mpsc_resolve (ring, &slots);
  if (hdr == NULL || hdr->line0.m.slot_bytes < 16)
    return ___FIX(-1);

  max_payload = hdr->line0.m.slot_bytes - 8;
  if (___CAST(___UWORD, len_w) > max_payload)
    return ___FIX(-1);

  src_raw = zero_gc_ring_leaf_vec_bytes (src_u8, ___sU8VECTOR, 0, &vec_bytes);
  if (src_raw == NULL || ___CAST(___SIZE_TS, len_w) > vec_bytes)
    return ___FIX(-1);

  if (!zero_gc_mpsc_claim_write_slot (___ps, hdr, slots, &pos, &slot_base))
    return ___FAL;

  payload = slot_base + ___ZERO_GC_MPSC_SEQ_BYTES;
  len_u64 = ___CAST(___U64, len_w);
  memcpy (payload, &len_u64, sizeof (___U64));
  if (len_w > 0)
    memcpy (payload + 8, src_raw, ___CAST(___SIZE_TS, len_w));

  ___AW_STORE_RELEASE(___CAST(___atomic_word_box*, slot_base),
                      ___CAST(___WORD, pos + 1));
  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_mpsc_try_pop_u8)
   ___P((___SCMOBJ ring,
         ___SCMOBJ dst_u8),
        (ring,
         dst_u8)
___SCMOBJ ring;
___SCMOBJ dst_u8;)
{
  unsigned char *slots;
  ___zero_gc_mpsc_hdr_struct *hdr;
  ___SIZE_TS vec_bytes;
  unsigned char *dst_raw;
  ___UWORD pos;
  unsigned char *slot_base;
  unsigned char *payload;
  ___U64 len_u64;
  ___UWORD max_payload;

  hdr = zero_gc_mpsc_resolve (ring, &slots);
  if (hdr == NULL || hdr->line0.m.slot_bytes < 16)
    return ___FIX(-3);

  dst_raw = zero_gc_ring_leaf_vec_bytes (dst_u8, ___sU8VECTOR, 1, &vec_bytes);
  if (dst_raw == NULL)
    return ___FIX(-3);

  if (!zero_gc_mpsc_acquire_read_slot (hdr, slots, &pos, &slot_base))
    return ___FIX(-1);

  payload = slot_base + ___ZERO_GC_MPSC_SEQ_BYTES;
  memcpy (&len_u64, payload, sizeof (___U64));

  max_payload = hdr->line0.m.slot_bytes - 8;
  if (len_u64 > max_payload)
    return ___FIX(-3);

  /* Preserve frame (do not advance dequeue_pos_ or recycle seq_) on short dst. */
  if (___CAST(___SIZE_TS, len_u64) > vec_bytes)
    return ___FIX(-2);

  if (len_u64 > 0)
    memcpy (dst_raw, payload + 8, ___CAST(___SIZE_TS, len_u64));

  ___AW_STORE_RELAXED(&hdr->line2.c.dequeue_pos_, ___CAST(___WORD, pos + 1));
  ___AW_STORE_RELEASE(___CAST(___atomic_word_box*, slot_base),
                      ___CAST(___WORD, pos + hdr->line0.m.slot_count));
  return ___FIX(___CAST(___WORD, len_u64));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_mpsc_count)
   ___P((___SCMOBJ ring),
        (ring)
___SCMOBJ ring;)
{
  ___zero_gc_mpsc_hdr_struct *hdr = zero_gc_mpsc_resolve (ring, NULL);
  ___UWORD deq;
  ___UWORD enq;

  if (hdr == NULL)
    return ___FIX(-1);

  deq = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line2.c.dequeue_pos_));
  enq = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.enqueue_pos_));
  if (enq < deq)
    return ___FIX(0);

  if ((enq - deq) > hdr->line0.m.slot_count)
    return ___FIX(___CAST(___WORD, hdr->line0.m.slot_count));

  return ___FIX(___CAST(___WORD, enq - deq));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_mpsc_capacity)
   ___P((___SCMOBJ ring),
        (ring)
___SCMOBJ ring;)
{
  ___zero_gc_mpsc_hdr_struct *hdr = zero_gc_mpsc_resolve (ring, NULL);
  if (hdr == NULL)
    return ___FIX(-1);

  return ___FIX(___CAST(___WORD, hdr->line0.m.slot_count));
}

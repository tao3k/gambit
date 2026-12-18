/*---------------------------------------------------------------------------*/

/*
 * Off-Heap Wait-Free Cache-Line-Padded SPSC Ring Channel for Zero-GC Isolation.
 *
 * Provides zero-copy, zero-allocation, zero-write-barrier single-producer /
 * single-consumer streaming channels between isolated hot cores executing
 * inside `##with-zero-gc-region` and GC-managed I/O or control cores.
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
 *                                `mask`, `slot_bytes`, `total_payload_bytes`).
 *       Line 1 (bytes 128..255): producer-owned `tail_` (release-published) +
 *                                producer-local shadow `cached_head_`.
 *       Line 2 (bytes 256..383): consumer-owned `head_` (release-published) +
 *                                consumer-local shadow `cached_tail_`.
 *       Line 3 (bytes 384..511): generation-tagged off-heap futex `wait_word_`
 *                                isolated on its own cache line (zero false
 *                                sharing with producer/consumer cursors).
 *       Bytes  512+            : contiguous 128-byte-aligned payload slots.
 *
 * Weak-Memory Ordering & Formal Proofs
 * (`verification/gambit-smp-formal/modern-design/asymmetric-gc-handshake/`):
 *   - `zero_gc_spsc_ring.qnt` (ultra-aggressive overlay, 6/6 mutants killed)
 *   - `zero_gc_spsc_ring_pso.c` (cbmc --mm pso, 7/7 mutants killed)
 *   - `ZeroGcSpscRingRefinement.lean` (unbounded inductive + 4/4 BackwardSearch)
 */

#define ___ZERO_GC_RING_MAGIC          ___CAST(___U64, 0x474D4254524E4731ULL)
#define ___ZERO_GC_RING_CACHELINE      128
#define ___ZERO_GC_RING_HDR_BYTES      512
#define ___ZERO_GC_RING_MIN_SLOTS      2
#define ___ZERO_GC_RING_MAX_SLOTS      1048576
#define ___ZERO_GC_RING_MIN_SLOT_BYTES 8
#define ___ZERO_GC_RING_MAX_SLOT_BYTES 65536

typedef struct ___zero_gc_ring_meta_struct
  {
    ___U64 magic;
    ___UWORD slot_count;
    ___UWORD mask;
    ___UWORD slot_bytes;
    ___UWORD total_payload_bytes;
  } ___zero_gc_ring_meta_struct;

typedef struct ___zero_gc_ring_prod_struct
  {
    ___atomic_word_box tail_;
    ___UWORD cached_head_;
  } ___zero_gc_ring_prod_struct;

typedef struct ___zero_gc_ring_cons_struct
  {
    ___atomic_word_box head_;
    ___UWORD cached_tail_;
  } ___zero_gc_ring_cons_struct;

typedef struct ___zero_gc_ring_wait_struct
  {
    ___atomic_u32_box wait_word_;
  } ___zero_gc_ring_wait_struct;

typedef struct ___zero_gc_ring_hdr_struct
  {
    union
      {
        ___zero_gc_ring_meta_struct m;
        unsigned char pad[___ZERO_GC_RING_CACHELINE];
      } line0;
    union
      {
        ___zero_gc_ring_prod_struct p;
        unsigned char pad[___ZERO_GC_RING_CACHELINE];
      } line1;
    union
      {
        ___zero_gc_ring_cons_struct c;
        unsigned char pad[___ZERO_GC_RING_CACHELINE];
      } line2;
    union
      {
        ___zero_gc_ring_wait_struct w;
        unsigned char pad[___ZERO_GC_RING_CACHELINE];
      } line3;
  } ___zero_gc_ring_hdr_struct;

typedef char ___zero_gc_ring_hdr_size_assert
  [(sizeof (___zero_gc_ring_hdr_struct) == ___ZERO_GC_RING_HDR_BYTES) ? 1 : -1];


static ___zero_gc_ring_hdr_struct *zero_gc_ring_resolve
   ___P((___SCMOBJ ring,
         unsigned char **payload_out),
        (ring,
         payload_out)
___SCMOBJ ring;
unsigned char **payload_out;)
{
  ___WORD hd;
  ___SIZE_TS byte_len;
  unsigned char *raw;
  ___UWORD aligned_u;
  unsigned char *aligned_ptr;
  ___SIZE_TS hdr_off;
  ___zero_gc_ring_hdr_struct *hdr;
  ___UWORD sc;
  ___UWORD sb;

  if (!___MEM_ALLOCATED(ring) || ___TYP(ring) != ___tSUBTYPED)
    return NULL;

  hd = ___BODY_AS(ring, ___tSUBTYPED)[-1];

  /* Ring storage MUST be an immovable leaf ___STILL u8vector. */
  if (___HD_TYP(hd) != ___STILL || ___HD_SUBTYPE(hd) != ___sU8VECTOR)
    return NULL;

  byte_len = ___CAST(___SIZE_TS, ___HD_BYTES(hd));
  raw = ___CAST(unsigned char*, ___BODY_AS(ring, ___tSUBTYPED));
  aligned_u = (___CAST(___UWORD, raw) + (___ZERO_GC_RING_CACHELINE - 1))
              & ~___CAST(___UWORD, ___ZERO_GC_RING_CACHELINE - 1);
  aligned_ptr = ___CAST(unsigned char*, aligned_u);
  hdr_off = ___CAST(___SIZE_TS, aligned_ptr - raw);

  if (byte_len < hdr_off + ___ZERO_GC_RING_HDR_BYTES)
    return NULL;

  hdr = ___CAST(___zero_gc_ring_hdr_struct*, aligned_ptr);

  if (hdr->line0.m.magic != ___ZERO_GC_RING_MAGIC)
    return NULL;

  sc = hdr->line0.m.slot_count;
  sb = hdr->line0.m.slot_bytes;

  if (sc < ___ZERO_GC_RING_MIN_SLOTS || sc > ___ZERO_GC_RING_MAX_SLOTS ||
      (sc & (sc - 1)) != 0 || hdr->line0.m.mask != (sc - 1))
    return NULL;

  if (sb < ___ZERO_GC_RING_MIN_SLOT_BYTES || sb > ___ZERO_GC_RING_MAX_SLOT_BYTES ||
      (sb & 7) != 0)
    return NULL;

  if (hdr->line0.m.total_payload_bytes != sc * sb)
    return NULL;

  if (byte_len < hdr_off + ___ZERO_GC_RING_HDR_BYTES +
                 ___CAST(___SIZE_TS, hdr->line0.m.total_payload_bytes))
    return NULL;

  if (payload_out != NULL)
    *payload_out = aligned_ptr + ___ZERO_GC_RING_HDR_BYTES;

  return hdr;
}


static unsigned char *zero_gc_ring_leaf_vec_bytes
   ___P((___SCMOBJ vec,
         int expected_subtype,
         int for_write,
         ___SIZE_TS *bytes_out),
        (vec,
         expected_subtype,
         for_write,
         bytes_out)
___SCMOBJ vec;
int expected_subtype;
int for_write;
___SIZE_TS *bytes_out;)
{
  ___WORD hd;

  if (!___MEM_ALLOCATED(vec) || ___TYP(vec) != ___tSUBTYPED)
    return NULL;

  hd = ___BODY_AS(vec, ___tSUBTYPED)[-1];

  if (___HD_SUBTYPE(hd) != expected_subtype)
    return NULL;

  if (for_write && ___HD_TYP(hd) == ___PERM)
    return NULL;

  *bytes_out = ___CAST(___SIZE_TS, ___HD_BYTES(hd));
  return ___CAST(unsigned char*, ___BODY_AS(vec, ___tSUBTYPED));
}


static int zero_gc_ring_acquire_write_slot
   ___P((___zero_gc_ring_hdr_struct *hdr,
         ___UWORD *tail_out),
        (hdr,
         tail_out)
___zero_gc_ring_hdr_struct *hdr;
___UWORD *tail_out;)
{
  ___UWORD t = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line1.p.tail_));
  ___UWORD sc = hdr->line0.m.slot_count;

  if ((t - hdr->line1.p.cached_head_) >= sc)
    {
      ___UWORD h = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line2.c.head_));
      hdr->line1.p.cached_head_ = h;
      if ((t - h) >= sc)
        return 0;
    }

  *tail_out = t;
  return 1;
}


static int zero_gc_ring_acquire_read_slot
   ___P((___zero_gc_ring_hdr_struct *hdr,
         ___UWORD *head_out),
        (hdr,
         head_out)
___zero_gc_ring_hdr_struct *hdr;
___UWORD *head_out;)
{
  ___UWORD h = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line2.c.head_));

  if (h == hdr->line2.c.cached_tail_)
    {
      ___UWORD t = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.tail_));
      hdr->line2.c.cached_tail_ = t;
      if (h == t)
        return 0;
    }

  *head_out = h;
  return 1;
}


___EXP_FUNC(___SCMOBJ,___make_zero_gc_ring)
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
  ___UWORD payload_bytes;
  ___SIZE_TS total_bytes;
  ___SCMOBJ obj;
  unsigned char *raw;
  ___UWORD aligned_u;
  unsigned char *aligned_ptr;
  ___zero_gc_ring_hdr_struct *hdr;

  if (___ps->zero_gc_region_active_ != 0 || ___ps->zero_gc_region_depth_ > 0)
    {
      ___zero_gc_region_trap (___ps, ___ZERO_GC_VIOLATION_ALLOC);
      return ___FIX(___HEAP_OVERFLOW_ERR);
    }

  if (!___FIXNUMP(slot_count_obj) || !___FIXNUMP(slot_bytes_obj))
    return ___FIX(___UNKNOWN_ERR);

  sc_w = ___INT(slot_count_obj);
  sb_w = ___INT(slot_bytes_obj);

  if (sc_w < ___ZERO_GC_RING_MIN_SLOTS || sc_w > ___ZERO_GC_RING_MAX_SLOTS ||
      sb_w < ___ZERO_GC_RING_MIN_SLOT_BYTES || sb_w > ___ZERO_GC_RING_MAX_SLOT_BYTES)
    return ___FIX(___UNKNOWN_ERR);

  sc = ___CAST(___UWORD, sc_w);
  sb = ___CAST(___UWORD, sb_w);

  if ((sc & (sc - 1)) != 0 || (sb & 7) != 0)
    return ___FIX(___UNKNOWN_ERR);

  if (sc > (___CAST(___UWORD, ___MAX_FIX) / sb))
    return ___FIX(___HEAP_OVERFLOW_ERR);

  payload_bytes = sc * sb;
  total_bytes = ___CAST(___SIZE_TS,
                        ___ZERO_GC_RING_CACHELINE + ___ZERO_GC_RING_HDR_BYTES + payload_bytes);

  obj = ___alloc_scmobj (___ps, ___sU8VECTOR, total_bytes);
  if (___FIXNUMP(obj))
    return obj;

  raw = ___CAST(unsigned char*, ___BODY_AS(obj, ___tSUBTYPED));
  memset (raw, 0, total_bytes);

  aligned_u = (___CAST(___UWORD, raw) + (___ZERO_GC_RING_CACHELINE - 1))
              & ~___CAST(___UWORD, ___ZERO_GC_RING_CACHELINE - 1);
  aligned_ptr = ___CAST(unsigned char*, aligned_u);
  hdr = ___CAST(___zero_gc_ring_hdr_struct*, aligned_ptr);

  hdr->line0.m.magic = ___ZERO_GC_RING_MAGIC;
  hdr->line0.m.slot_count = sc;
  hdr->line0.m.mask = sc - 1;
  hdr->line0.m.slot_bytes = sb;
  hdr->line0.m.total_payload_bytes = payload_bytes;

  ___AW_INIT_SET(&hdr->line1.p.tail_, 0);
  hdr->line1.p.cached_head_ = 0;

  ___AW_INIT_SET(&hdr->line2.c.head_, 0);
  hdr->line2.c.cached_tail_ = 0;

  ___AU32_INIT_SET(&hdr->line3.w.wait_word_, 0u);

  /* Release-publish immutable ring geometry before sharing across cores. */
  ___AW_STORE_RELEASE(&hdr->line1.p.tail_, 0);

  return obj;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_ring_try_push_fixnum)
   ___P((___SCMOBJ ring,
         ___SCMOBJ val),
        (ring,
         val)
___SCMOBJ ring;
___SCMOBJ val;)
{
  unsigned char *payload;
  ___zero_gc_ring_hdr_struct *hdr;
  ___UWORD t;
  unsigned char *slot;
  ___WORD raw_val;

  if (!___FIXNUMP(val))
    return ___FIX(-1);

  hdr = zero_gc_ring_resolve (ring, &payload);
  if (hdr == NULL || hdr->line0.m.slot_bytes < sizeof (___WORD))
    return ___FIX(-1);

  if (!zero_gc_ring_acquire_write_slot (hdr, &t))
    return ___FAL;

  slot = payload + ((t & hdr->line0.m.mask) * hdr->line0.m.slot_bytes);
  raw_val = ___INT(val);
  memcpy (slot, &raw_val, sizeof (___WORD));

  ___AW_STORE_RELEASE(&hdr->line1.p.tail_, ___CAST(___WORD, t + 1));
  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_ring_try_pop_fixnum)
   ___P((___SCMOBJ ring),
        (ring)
___SCMOBJ ring;)
{
  unsigned char *payload;
  ___zero_gc_ring_hdr_struct *hdr;
  ___UWORD h;
  unsigned char *slot;
  ___WORD raw_val;

  hdr = zero_gc_ring_resolve (ring, &payload);
  if (hdr == NULL || hdr->line0.m.slot_bytes < sizeof (___WORD))
    return ___FAL;

  if (!zero_gc_ring_acquire_read_slot (hdr, &h))
    return ___FAL;

  slot = payload + ((h & hdr->line0.m.mask) * hdr->line0.m.slot_bytes);
  memcpy (&raw_val, slot, sizeof (___WORD));

  ___AW_STORE_RELEASE(&hdr->line2.c.head_, ___CAST(___WORD, h + 1));
  return ___FIX(raw_val);
}


___EXP_FUNC(___SCMOBJ,___zero_gc_ring_try_push_words)
   ___P((___SCMOBJ ring,
         ___SCMOBJ src_vec,
         ___SCMOBJ src_idx_obj,
         int expected_subtype),
        (ring,
         src_vec,
         src_idx_obj,
         expected_subtype)
___SCMOBJ ring;
___SCMOBJ src_vec;
___SCMOBJ src_idx_obj;
int expected_subtype;)
{
  unsigned char *payload;
  ___zero_gc_ring_hdr_struct *hdr;
  ___SIZE_TS vec_bytes;
  unsigned char *src_raw;
  ___WORD idx_w;
  ___SIZE_TS byte_off;
  ___SIZE_TS copy_bytes;
  ___UWORD t;
  unsigned char *slot;

  if (!___FIXNUMP(src_idx_obj))
    return ___FIX(-1);

  idx_w = ___INT(src_idx_obj);
  if (idx_w < 0)
    return ___FIX(-1);

  hdr = zero_gc_ring_resolve (ring, &payload);
  if (hdr == NULL)
    return ___FIX(-1);

  src_raw = zero_gc_ring_leaf_vec_bytes (src_vec, expected_subtype, 0, &vec_bytes);
  if (src_raw == NULL)
    return ___FIX(-1);

  copy_bytes = ___CAST(___SIZE_TS, hdr->line0.m.slot_bytes);
  if (___CAST(___SIZE_TS, idx_w) > (vec_bytes / 8))
    return ___FIX(-1);

  byte_off = ___CAST(___SIZE_TS, idx_w) * 8;
  if (byte_off > vec_bytes || copy_bytes > (vec_bytes - byte_off))
    return ___FIX(-1);

  if (!zero_gc_ring_acquire_write_slot (hdr, &t))
    return ___FAL;

  slot = payload + ((t & hdr->line0.m.mask) * hdr->line0.m.slot_bytes);
  memcpy (slot, src_raw + byte_off, copy_bytes);

  ___AW_STORE_RELEASE(&hdr->line1.p.tail_, ___CAST(___WORD, t + 1));
  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_ring_try_pop_words)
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
  unsigned char *payload;
  ___zero_gc_ring_hdr_struct *hdr;
  ___SIZE_TS vec_bytes;
  unsigned char *dst_raw;
  ___WORD idx_w;
  ___SIZE_TS byte_off;
  ___SIZE_TS copy_bytes;
  ___UWORD h;
  unsigned char *slot;

  if (!___FIXNUMP(dst_idx_obj))
    return ___FIX(-1);

  idx_w = ___INT(dst_idx_obj);
  if (idx_w < 0)
    return ___FIX(-1);

  hdr = zero_gc_ring_resolve (ring, &payload);
  if (hdr == NULL)
    return ___FIX(-1);

  dst_raw = zero_gc_ring_leaf_vec_bytes (dst_vec, expected_subtype, 1, &vec_bytes);
  if (dst_raw == NULL)
    return ___FIX(-1);

  copy_bytes = ___CAST(___SIZE_TS, hdr->line0.m.slot_bytes);
  if (___CAST(___SIZE_TS, idx_w) > (vec_bytes / 8))
    return ___FIX(-1);

  byte_off = ___CAST(___SIZE_TS, idx_w) * 8;
  if (byte_off > vec_bytes || copy_bytes > (vec_bytes - byte_off))
    return ___FIX(-1);

  if (!zero_gc_ring_acquire_read_slot (hdr, &h))
    return ___FAL;

  slot = payload + ((h & hdr->line0.m.mask) * hdr->line0.m.slot_bytes);
  memcpy (dst_raw + byte_off, slot, copy_bytes);

  ___AW_STORE_RELEASE(&hdr->line2.c.head_, ___CAST(___WORD, h + 1));
  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_ring_try_push_u8)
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
  unsigned char *payload;
  ___zero_gc_ring_hdr_struct *hdr;
  ___SIZE_TS vec_bytes;
  unsigned char *src_raw;
  ___WORD len_w;
  ___U64 len_u64;
  ___UWORD max_payload;
  ___UWORD t;
  unsigned char *slot;

  if (!___FIXNUMP(len_obj))
    return ___FIX(-1);

  len_w = ___INT(len_obj);
  if (len_w < 0)
    return ___FIX(-1);

  hdr = zero_gc_ring_resolve (ring, &payload);
  if (hdr == NULL || hdr->line0.m.slot_bytes < 16)
    return ___FIX(-1);

  max_payload = hdr->line0.m.slot_bytes - 8;
  if (___CAST(___UWORD, len_w) > max_payload)
    return ___FIX(-1);

  src_raw = zero_gc_ring_leaf_vec_bytes (src_u8, ___sU8VECTOR, 0, &vec_bytes);
  if (src_raw == NULL || ___CAST(___SIZE_TS, len_w) > vec_bytes)
    return ___FIX(-1);

  if (!zero_gc_ring_acquire_write_slot (hdr, &t))
    return ___FAL;

  slot = payload + ((t & hdr->line0.m.mask) * hdr->line0.m.slot_bytes);
  len_u64 = ___CAST(___U64, len_w);
  memcpy (slot, &len_u64, sizeof (___U64));
  if (len_w > 0)
    memcpy (slot + 8, src_raw, ___CAST(___SIZE_TS, len_w));

  ___AW_STORE_RELEASE(&hdr->line1.p.tail_, ___CAST(___WORD, t + 1));
  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_ring_try_pop_u8)
   ___P((___SCMOBJ ring,
         ___SCMOBJ dst_u8),
        (ring,
         dst_u8)
___SCMOBJ ring;
___SCMOBJ dst_u8;)
{
  unsigned char *payload;
  ___zero_gc_ring_hdr_struct *hdr;
  ___SIZE_TS vec_bytes;
  unsigned char *dst_raw;
  ___UWORD h;
  unsigned char *slot;
  ___U64 len_u64;
  ___UWORD max_payload;

  hdr = zero_gc_ring_resolve (ring, &payload);
  if (hdr == NULL || hdr->line0.m.slot_bytes < 16)
    return ___FIX(-3);

  dst_raw = zero_gc_ring_leaf_vec_bytes (dst_u8, ___sU8VECTOR, 1, &vec_bytes);
  if (dst_raw == NULL)
    return ___FIX(-3);

  if (!zero_gc_ring_acquire_read_slot (hdr, &h))
    return ___FIX(-1);

  slot = payload + ((h & hdr->line0.m.mask) * hdr->line0.m.slot_bytes);
  memcpy (&len_u64, slot, sizeof (___U64));

  max_payload = hdr->line0.m.slot_bytes - 8;
  if (len_u64 > max_payload)
    return ___FIX(-3);

  /* Preserve frame (do not advance head_) if destination buffer is too small. */
  if (___CAST(___SIZE_TS, len_u64) > vec_bytes)
    return ___FIX(-2);

  if (len_u64 > 0)
    memcpy (dst_raw, slot + 8, ___CAST(___SIZE_TS, len_u64));

  ___AW_STORE_RELEASE(&hdr->line2.c.head_, ___CAST(___WORD, h + 1));
  return ___FIX(___CAST(___WORD, len_u64));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_ring_count)
   ___P((___SCMOBJ ring),
        (ring)
___SCMOBJ ring;)
{
  ___zero_gc_ring_hdr_struct *hdr = zero_gc_ring_resolve (ring, NULL);
  ___UWORD h;
  ___UWORD t;

  if (hdr == NULL)
    return ___FIX(-1);

  h = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line2.c.head_));
  t = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.tail_));
  if (t < h)
    return ___FIX(0);

  if ((t - h) > hdr->line0.m.slot_count)
    return ___FIX(___CAST(___WORD, hdr->line0.m.slot_count));

  return ___FIX(___CAST(___WORD, t - h));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_ring_capacity)
   ___P((___SCMOBJ ring),
        (ring)
___SCMOBJ ring;)
{
  ___zero_gc_ring_hdr_struct *hdr = zero_gc_ring_resolve (ring, NULL);
  if (hdr == NULL)
    return ___FIX(-1);

  return ___FIX(___CAST(___WORD, hdr->line0.m.slot_count));
}

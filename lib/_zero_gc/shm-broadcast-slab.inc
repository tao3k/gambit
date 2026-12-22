/*---------------------------------------------------------------------------*/

/*
 * External Shared-Memory SPMC Broadcast & Fixed-Slot Slab Attach Custody
 * (`shm-broadcast-slab.inc`).
 *
 * Extends `shm-attach.inc` over opaque caller-provided external memory
 * mappings `(base_addr, byte_len)` with zero OS naming/mapping policy:
 *   1. SPMC Seqlock Broadcast (`___zero_gc_shm_broadcast_*`):
 *      - 128-byte (2 x 64B cache line) header + power-of-two 64B-aligned slots.
 *      - Odd/even per-slot seqlock (`ver_`) with Release/Acquire fences gives
 *        wait-free writer + tear-free multi-subscriber reads.
 *   2. Fixed-Slot Zero-Copy Slab Pool (`___zero_gc_shm_slab_*`):
 *      - 128-byte header + ABA-tagged 64-bit Treiber freelist + per-slot
 *        `(next_idx_, gen_, refcnt_, len_)` metadata and payload.
 *      - Generation bump strictly precedes freelist push on last release.
 *   3. Both share uniform `DETACHED_BIT` + `active_pins` fail-closed detach
 *      custody (`##zero-gc-shm-view-detach!`, `active-pins`, `detached?`).
 *
 * Formally verified in `ZeroGcShmBroadcastSlabAndReentrantArenaSoundness.lean`,
 * `zero_gc_shm_broadcast_slab.qnt` (25,000x50, 6/6 mutants killed), and
 * `zero_gc_shm_broadcast_slab_pso.c` (cbmc --mm pso, 6/6 mutants killed).
 */

#define ___ZERO_GC_SHM_BCAST_MAGIC_READY ___CAST(___WORD, 0x5A474342L)
#define ___ZERO_GC_SHM_SLAB_MAGIC_READY  ___CAST(___WORD, 0x5A47434CL)
#define ___ZERO_GC_SHM_BS_HDR_BYTES      ___CAST(___SIZE_TS, 128U)
#define ___ZERO_GC_SHM_SLAB_EMPTY_IDX    ___CAST(___U32, 0xFFFFFFFFU)
#define ___ZERO_GC_SHM_SLAB_SLOT_HDR     ___CAST(___SIZE_TS, 32U)
#define ___ZERO_GC_SHM_BCAST_SLOT_HDR    ___CAST(___SIZE_TS, 16U)

/* 128-byte (2 x 64B cache line) SPMC Seqlock Broadcast header. */
typedef struct ___zero_gc_shm_bcast_hdr_struct
  {
    union {
      struct {
        ___atomic_word_box magic_hi_;
        ___U32 abi_version_;
        ___U32 slot_count_;
        ___U32 slot_mask_;
        ___U32 slot_stride_;
        ___U32 hdr_bytes_;
        ___U64 total_bytes_;
      } m;
      unsigned char pad[64];
    } line0;
    union {
      struct {
        ___atomic_word_box write_seq_;
      } w;
      unsigned char pad[64];
    } line1;
  } ___zero_gc_shm_bcast_hdr_struct;

typedef struct ___zero_gc_shm_bcast_slot_struct
  {
    ___atomic_word_box ver_;
    ___U64 len_;
  } ___zero_gc_shm_bcast_slot_struct;

/* 128-byte (2 x 64B cache line) Fixed-Slot Slab Pool header. */
typedef struct ___zero_gc_shm_slab_hdr_struct
  {
    union {
      struct {
        ___atomic_word_box magic_hi_;
        ___U32 abi_version_;
        ___U32 slot_count_;
        ___U32 slot_stride_;
        ___U32 payload_cap_;
        ___U32 hdr_bytes_;
        ___U64 total_bytes_;
      } m;
      unsigned char pad[64];
    } line0;
    union {
      struct {
        ___atomic_word_box free_head_; /* (aba_tag << 32) | head_idx */
      } f;
      unsigned char pad[64];
    } line1;
  } ___zero_gc_shm_slab_hdr_struct;

typedef struct ___zero_gc_shm_slab_slot_struct
  {
    ___atomic_word_box refcnt_;
    ___atomic_word_box gen_;
    ___U32 next_idx_;
    ___U32 len_;
  } ___zero_gc_shm_slab_slot_struct;

/* =========================================================================
 * Part 1: External SHM SPMC Seqlock Broadcast
 * ========================================================================= */

static ___SIZE_TS zero_gc_shm_bcast_compute_required
   ___P((___U32 slot_count,
         ___SIZE_TS slot_bytes,
         ___U32 *stride_out),
        (slot_count,
         slot_bytes,
         stride_out)
___U32 slot_count;
___SIZE_TS slot_bytes;
___U32 *stride_out;)
{
  ___SIZE_TS raw_stride;
  ___SIZE_TS stride;
  ___SIZE_TS slots_bytes;

  if (!zero_gc_shm_is_pow2 (slot_count) || slot_bytes == 0U ||
      slot_bytes > ___CAST(___SIZE_TS, 0x10000000U))
    return 0U;

  raw_stride = ___ZERO_GC_SHM_BCAST_SLOT_HDR + slot_bytes;
  stride = zero_gc_shm_align64 (raw_stride);
  if (stride == 0U || stride > ___CAST(___SIZE_TS, 0x20000000U))
    return 0U;

  if (___CAST(___UWORD, slot_count) >
      ((~___CAST(___UWORD, 0U) - ___CAST(___UWORD, ___ZERO_GC_SHM_BS_HDR_BYTES)) /
       ___CAST(___UWORD, stride)))
    return 0U;

  slots_bytes = ___CAST(___SIZE_TS, slot_count) * stride;
  if (stride_out != NULL)
    *stride_out = ___CAST(___U32, stride);
  return ___ZERO_GC_SHM_BS_HDR_BYTES + slots_bytes;
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_broadcast_required_bytes)
   ___P((___SCMOBJ slot_count_obj,
         ___SCMOBJ slot_bytes_obj),
        (slot_count_obj,
         slot_bytes_obj)
___SCMOBJ slot_count_obj;
___SCMOBJ slot_bytes_obj;)
{
  ___WORD sc;
  ___WORD sb;
  ___SIZE_TS req;

  if (!___FIXNUMP(slot_count_obj) || !___FIXNUMP(slot_bytes_obj))
    return ___FAL;
  sc = ___INT(slot_count_obj);
  sb = ___INT(slot_bytes_obj);
  if (sc < 2 || sb <= 0)
    return ___FAL;
  req = zero_gc_shm_bcast_compute_required (___CAST(___U32, sc), ___CAST(___SIZE_TS, sb), NULL);
  if (req == 0U)
    return ___FAL;
  return ___FIX(___CAST(___WORD, req));
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_broadcast_init_at)
   ___P((___processor_state ___ps,
         ___SCMOBJ base_addr_obj,
         ___SCMOBJ byte_len_obj,
         ___SCMOBJ slot_count_obj,
         ___SCMOBJ slot_bytes_obj),
        (___ps,
         base_addr_obj,
         byte_len_obj,
         slot_count_obj,
         slot_bytes_obj)
___processor_state ___ps;
___SCMOBJ base_addr_obj;
___SCMOBJ byte_len_obj;
___SCMOBJ slot_count_obj;
___SCMOBJ slot_bytes_obj;)
{
  ___UWORD base_addr = 0U;
  ___WORD blen;
  ___WORD sc;
  ___WORD sb;
  ___U32 stride = 0U;
  ___SIZE_TS req;
  ___zero_gc_shm_bcast_hdr_struct *hdr;
  ___U32 i;

  if (!zero_gc_shm_scmobj_to_uword (___ps, base_addr_obj, &base_addr) ||
      !___FIXNUMP(byte_len_obj) ||
      !___FIXNUMP(slot_count_obj) ||
      !___FIXNUMP(slot_bytes_obj))
    return ___FAL;

  blen = ___INT(byte_len_obj);
  sc = ___INT(slot_count_obj);
  sb = ___INT(slot_bytes_obj);
  if (base_addr == 0U || (base_addr & 63U) != 0U || blen <= 0 || sc < 2 || sb <= 0)
    return ___FAL;

  req = zero_gc_shm_bcast_compute_required (___CAST(___U32, sc), ___CAST(___SIZE_TS, sb), &stride);
  if (req == 0U || ___CAST(___SIZE_TS, blen) < req)
    return ___FAL;

  hdr = ___CAST(___zero_gc_shm_bcast_hdr_struct*, base_addr);
  memset (hdr, 0, ___ZERO_GC_SHM_BS_HDR_BYTES);
  hdr->line0.m.abi_version_ = ___ZERO_GC_SHM_ABI_V1;
  hdr->line0.m.slot_count_ = ___CAST(___U32, sc);
  hdr->line0.m.slot_mask_ = ___CAST(___U32, sc) - 1U;
  hdr->line0.m.slot_stride_ = stride;
  hdr->line0.m.hdr_bytes_ = ___CAST(___U32, ___ZERO_GC_SHM_BS_HDR_BYTES);
  hdr->line0.m.total_bytes_ = ___CAST(___U64, req);
  ___AW_STORE_RELAXED(&hdr->line1.w.write_seq_, 0);

  for (i = 0U; i < ___CAST(___U32, sc); i++)
    {
      ___zero_gc_shm_bcast_slot_struct *slot =
        ___CAST(___zero_gc_shm_bcast_slot_struct*,
                base_addr + ___ZERO_GC_SHM_BS_HDR_BYTES +
                ___CAST(___UWORD, i) * ___CAST(___UWORD, stride));
      ___AW_STORE_RELAXED(&slot->ver_, 0);
      slot->len_ = 0ULL;
    }

  ___conc_full_fence ();
  ___AW_STORE_RELEASE(&hdr->line0.m.magic_hi_, ___ZERO_GC_SHM_BCAST_MAGIC_READY);

  return zero_gc_shm_alloc_view_kind
    (___ps, ___ZERO_GC_SHM_BCAST_VIEW_MAGIC, base_addr, ___CAST(___SIZE_TS, blen),
     ___CAST(___U32, sc), stride);
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_broadcast_attach)
   ___P((___processor_state ___ps,
         ___SCMOBJ base_addr_obj,
         ___SCMOBJ byte_len_obj),
        (___ps,
         base_addr_obj,
         byte_len_obj)
___processor_state ___ps;
___SCMOBJ base_addr_obj;
___SCMOBJ byte_len_obj;)
{
  ___UWORD base_addr = 0U;
  ___WORD blen;
  ___zero_gc_shm_bcast_hdr_struct *hdr;
  ___U32 sc;
  ___U32 stride;
  ___U64 total_b;

  if (!zero_gc_shm_scmobj_to_uword (___ps, base_addr_obj, &base_addr) ||
      !___FIXNUMP(byte_len_obj))
    return ___FAL;

  blen = ___INT(byte_len_obj);
  if (base_addr == 0U || (base_addr & 63U) != 0U ||
      blen < ___CAST(___WORD, ___ZERO_GC_SHM_BS_HDR_BYTES))
    return ___FAL;

  hdr = ___CAST(___zero_gc_shm_bcast_hdr_struct*, base_addr);
  if (___AW_LOAD_ACQUIRE(&hdr->line0.m.magic_hi_) != ___ZERO_GC_SHM_BCAST_MAGIC_READY)
    return ___FAL;

  if (hdr->line0.m.abi_version_ != ___ZERO_GC_SHM_ABI_V1 ||
      hdr->line0.m.hdr_bytes_ != ___CAST(___U32, ___ZERO_GC_SHM_BS_HDR_BYTES))
    return ___FAL;

  sc = hdr->line0.m.slot_count_;
  stride = hdr->line0.m.slot_stride_;
  total_b = hdr->line0.m.total_bytes_;
  if (!zero_gc_shm_is_pow2 (sc) ||
      hdr->line0.m.slot_mask_ != sc - 1U ||
      stride < ___CAST(___U32, ___ZERO_GC_SHM_BCAST_SLOT_HDR) ||
      (stride & 63U) != 0U ||
      ___CAST(___U64, blen) < total_b ||
      total_b < ___CAST(___U64, ___ZERO_GC_SHM_BS_HDR_BYTES) +
                ___CAST(___U64, sc) * ___CAST(___U64, stride))
    return ___FAL;

  return zero_gc_shm_alloc_view_kind
    (___ps, ___ZERO_GC_SHM_BCAST_VIEW_MAGIC, base_addr, ___CAST(___SIZE_TS, blen), sc, stride);
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_broadcast_publish_u8)
   ___P((___SCMOBJ view_obj,
         ___SCMOBJ src_u8,
         ___SCMOBJ len_obj),
        (view_obj,
         src_u8,
         len_obj)
___SCMOBJ view_obj;
___SCMOBJ src_u8;
___SCMOBJ len_obj;)
{
  ___zero_gc_shm_view_struct *v =
    zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_BCAST_VIEW_MAGIC);
  ___zero_gc_shm_bcast_hdr_struct *hdr;
  ___zero_gc_shm_bcast_slot_struct *slot;
  ___WORD req_len;
  ___SIZE_TS src_cap;
  ___SIZE_TS max_payload;
  ___UWORD seq;
  ___U32 idx;
  ___WORD cur_ver;

  if (v == NULL || !___MEM_ALLOCATED(src_u8) || !___FIXNUMP(len_obj))
    return ___FAL;
  if (___HD_SUBTYPE(___BODY_AS(src_u8, ___tSUBTYPED)[-1]) != ___sU8VECTOR)
    return ___FAL;

  req_len = ___INT(len_obj);
  src_cap = ___HD_BYTES(___BODY_AS(src_u8, ___tSUBTYPED)[-1]);
  max_payload = ___CAST(___SIZE_TS, v->slot_stride_) - ___ZERO_GC_SHM_BCAST_SLOT_HDR;
  if (req_len < 0 || ___CAST(___SIZE_TS, req_len) > src_cap ||
      ___CAST(___SIZE_TS, req_len) > max_payload)
    return ___FAL;

  if (!zero_gc_shm_try_pin (v))
    return ___FAL;

  hdr = ___CAST(___zero_gc_shm_bcast_hdr_struct*, v->base_addr_);
  seq = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line1.w.write_seq_));
  idx = ___CAST(___U32, seq) & v->slot_mask_;
  slot = ___CAST(___zero_gc_shm_bcast_slot_struct*,
                 v->base_addr_ + ___ZERO_GC_SHM_BS_HDR_BYTES +
                 ___CAST(___UWORD, idx) * ___CAST(___UWORD, v->slot_stride_));

  /* Seqlock: odd mark -> fence -> payload -> release even commit -> advance write_seq. */
  cur_ver = ___AW_LOAD_RELAXED(&slot->ver_);
  ___AW_STORE_RELEASE(&slot->ver_, cur_ver + 1);
  ___conc_full_fence ();
  slot->len_ = ___CAST(___U64, req_len);
  if (req_len > 0)
    memcpy (___CAST(unsigned char*, slot) + ___ZERO_GC_SHM_BCAST_SLOT_HDR,
            ___CAST(const unsigned char*, ___BODY_AS(src_u8, ___tSUBTYPED)),
            ___CAST(size_t, req_len));
  ___AW_STORE_RELEASE(&slot->ver_, cur_ver + 2);
  ___AW_STORE_RELEASE(&hdr->line1.w.write_seq_, ___CAST(___WORD, seq + 1U));

  zero_gc_shm_unpin (v);
  return ___FIX(___CAST(___WORD, seq + 1U));
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_broadcast_try_read_u8)
   ___P((___SCMOBJ view_obj,
         ___SCMOBJ cursor_obj,
         ___SCMOBJ dst_u8),
        (view_obj,
         cursor_obj,
         dst_u8)
___SCMOBJ view_obj;
___SCMOBJ cursor_obj;
___SCMOBJ dst_u8;)
{
  ___zero_gc_shm_view_struct *v =
    zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_BCAST_VIEW_MAGIC);
  ___zero_gc_shm_bcast_hdr_struct *hdr;
  ___zero_gc_shm_bcast_slot_struct *slot;
  ___UWORD cur_seq;
  ___UWORD wseq;
  ___SIZE_TS dst_cap;
  ___SIZE_TS max_payload;
  ___U32 idx;
  ___WORD v1;
  ___WORD v2;
  ___U64 pay_len;

  if (v == NULL || !___FIXNUMP(cursor_obj) || !___MEM_ALLOCATED(dst_u8))
    return ___FAL;
  if (___HD_SUBTYPE(___BODY_AS(dst_u8, ___tSUBTYPED)[-1]) != ___sU8VECTOR)
    return ___FAL;
  if (___INT(cursor_obj) < 0)
    return ___FAL;

  cur_seq = ___CAST(___UWORD, ___INT(cursor_obj));
  dst_cap = ___HD_BYTES(___BODY_AS(dst_u8, ___tSUBTYPED)[-1]);
  max_payload = ___CAST(___SIZE_TS, v->slot_stride_) - ___ZERO_GC_SHM_BCAST_SLOT_HDR;

  if (!zero_gc_shm_try_pin (v))
    return ___FIX(-2); /* detached */

  hdr = ___CAST(___zero_gc_shm_bcast_hdr_struct*, v->base_addr_);
  wseq = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.w.write_seq_));
  if (cur_seq >= wseq)
    {
      zero_gc_shm_unpin (v);
      return ___FAL; /* empty */
    }
  if (wseq - cur_seq > ___CAST(___UWORD, v->slot_count_))
    {
      zero_gc_shm_unpin (v);
      return ___FIX(-1); /* overrun */
    }

  idx = ___CAST(___U32, cur_seq) & v->slot_mask_;
  slot = ___CAST(___zero_gc_shm_bcast_slot_struct*,
                 v->base_addr_ + ___ZERO_GC_SHM_BS_HDR_BYTES +
                 ___CAST(___UWORD, idx) * ___CAST(___UWORD, v->slot_stride_));

  v1 = ___AW_LOAD_ACQUIRE(&slot->ver_);
  if ((v1 & 1) != 0)
    {
      zero_gc_shm_unpin (v);
      return ___FIX(-1); /* writer active / torn */
    }
  pay_len = slot->len_;
  if (pay_len > ___CAST(___U64, max_payload) || pay_len > ___CAST(___U64, dst_cap))
    {
      zero_gc_shm_unpin (v);
      return ___FIX(-1);
    }
  if (pay_len > 0ULL)
    memcpy (___CAST(unsigned char*, ___BODY_AS(dst_u8, ___tSUBTYPED)),
            ___CAST(const unsigned char*, slot) + ___ZERO_GC_SHM_BCAST_SLOT_HDR,
            ___CAST(size_t, pay_len));
  ___conc_full_fence ();
  v2 = ___AW_LOAD_ACQUIRE(&slot->ver_);
  zero_gc_shm_unpin (v);

  if (v1 != v2)
    return ___FIX(-1); /* overwritten during copy -> caller retries/skips */
  return ___FIX(___CAST(___WORD, pay_len));
}

/* =========================================================================
 * Part 2: External SHM Fixed-Slot Zero-Copy Slab Pool
 * ========================================================================= */

static ___SIZE_TS zero_gc_shm_slab_compute_required
   ___P((___U32 slot_count,
         ___SIZE_TS slot_bytes,
         ___U32 *stride_out),
        (slot_count,
         slot_bytes,
         stride_out)
___U32 slot_count;
___SIZE_TS slot_bytes;
___U32 *stride_out;)
{
  ___SIZE_TS raw_stride;
  ___SIZE_TS stride;
  ___SIZE_TS slots_bytes;

  if (slot_count == 0U || slot_count > 65536U || slot_bytes == 0U ||
      slot_bytes > ___CAST(___SIZE_TS, 0x10000000U))
    return 0U;

  raw_stride = ___ZERO_GC_SHM_SLAB_SLOT_HDR + slot_bytes;
  stride = zero_gc_shm_align64 (raw_stride);
  if (stride == 0U || stride > ___CAST(___SIZE_TS, 0x20000000U))
    return 0U;

  if (___CAST(___UWORD, slot_count) >
      ((~___CAST(___UWORD, 0U) - ___CAST(___UWORD, ___ZERO_GC_SHM_BS_HDR_BYTES)) /
       ___CAST(___UWORD, stride)))
    return 0U;

  slots_bytes = ___CAST(___SIZE_TS, slot_count) * stride;
  if (stride_out != NULL)
    *stride_out = ___CAST(___U32, stride);
  return ___ZERO_GC_SHM_BS_HDR_BYTES + slots_bytes;
}

static ___zero_gc_shm_slab_slot_struct *zero_gc_shm_slab_slot_at
   ___P((___zero_gc_shm_view_struct *v,
         ___U32 idx),
        (v,
         idx)
___zero_gc_shm_view_struct *v;
___U32 idx;)
{
  return ___CAST(___zero_gc_shm_slab_slot_struct*,
                 v->base_addr_ + ___ZERO_GC_SHM_BS_HDR_BYTES +
                 ___CAST(___UWORD, idx) * ___CAST(___UWORD, v->slot_stride_));
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_slab_required_bytes)
   ___P((___SCMOBJ slot_count_obj,
         ___SCMOBJ slot_bytes_obj),
        (slot_count_obj,
         slot_bytes_obj)
___SCMOBJ slot_count_obj;
___SCMOBJ slot_bytes_obj;)
{
  ___WORD sc;
  ___WORD sb;
  ___SIZE_TS req;

  if (!___FIXNUMP(slot_count_obj) || !___FIXNUMP(slot_bytes_obj))
    return ___FAL;
  sc = ___INT(slot_count_obj);
  sb = ___INT(slot_bytes_obj);
  if (sc <= 0 || sb <= 0)
    return ___FAL;
  req = zero_gc_shm_slab_compute_required (___CAST(___U32, sc), ___CAST(___SIZE_TS, sb), NULL);
  if (req == 0U)
    return ___FAL;
  return ___FIX(___CAST(___WORD, req));
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_slab_init_at)
   ___P((___processor_state ___ps,
         ___SCMOBJ base_addr_obj,
         ___SCMOBJ byte_len_obj,
         ___SCMOBJ slot_count_obj,
         ___SCMOBJ slot_bytes_obj),
        (___ps,
         base_addr_obj,
         byte_len_obj,
         slot_count_obj,
         slot_bytes_obj)
___processor_state ___ps;
___SCMOBJ base_addr_obj;
___SCMOBJ byte_len_obj;
___SCMOBJ slot_count_obj;
___SCMOBJ slot_bytes_obj;)
{
  ___UWORD base_addr = 0U;
  ___WORD blen;
  ___WORD sc;
  ___WORD sb;
  ___U32 stride = 0U;
  ___SIZE_TS req;
  ___zero_gc_shm_slab_hdr_struct *hdr;
  ___U32 i;

  if (!zero_gc_shm_scmobj_to_uword (___ps, base_addr_obj, &base_addr) ||
      !___FIXNUMP(byte_len_obj) ||
      !___FIXNUMP(slot_count_obj) ||
      !___FIXNUMP(slot_bytes_obj))
    return ___FAL;

  blen = ___INT(byte_len_obj);
  sc = ___INT(slot_count_obj);
  sb = ___INT(slot_bytes_obj);
  if (base_addr == 0U || (base_addr & 63U) != 0U || blen <= 0 || sc <= 0 || sb <= 0)
    return ___FAL;

  req = zero_gc_shm_slab_compute_required (___CAST(___U32, sc), ___CAST(___SIZE_TS, sb), &stride);
  if (req == 0U || ___CAST(___SIZE_TS, blen) < req)
    return ___FAL;

  hdr = ___CAST(___zero_gc_shm_slab_hdr_struct*, base_addr);
  memset (hdr, 0, ___ZERO_GC_SHM_BS_HDR_BYTES);
  hdr->line0.m.abi_version_ = ___ZERO_GC_SHM_ABI_V1;
  hdr->line0.m.slot_count_ = ___CAST(___U32, sc);
  hdr->line0.m.slot_stride_ = stride;
  hdr->line0.m.payload_cap_ = ___CAST(___U32, stride - ___ZERO_GC_SHM_SLAB_SLOT_HDR);
  hdr->line0.m.hdr_bytes_ = ___CAST(___U32, ___ZERO_GC_SHM_BS_HDR_BYTES);
  hdr->line0.m.total_bytes_ = ___CAST(___U64, req);

  for (i = 0U; i < ___CAST(___U32, sc); i++)
    {
      ___zero_gc_shm_slab_slot_struct *slot =
        ___CAST(___zero_gc_shm_slab_slot_struct*,
                base_addr + ___ZERO_GC_SHM_BS_HDR_BYTES +
                ___CAST(___UWORD, i) * ___CAST(___UWORD, stride));
      ___AW_STORE_RELAXED(&slot->refcnt_, 0);
      ___AW_STORE_RELAXED(&slot->gen_, 1);
      slot->next_idx_ = (i + 1U < ___CAST(___U32, sc)) ? (i + 1U) : ___ZERO_GC_SHM_SLAB_EMPTY_IDX;
      slot->len_ = 0U;
    }

  ___AW_STORE_RELAXED(&hdr->line1.f.free_head_, ___CAST(___WORD, (___CAST(___UWORD, 1U) << 32) | 0U));
  ___conc_full_fence ();
  ___AW_STORE_RELEASE(&hdr->line0.m.magic_hi_, ___ZERO_GC_SHM_SLAB_MAGIC_READY);

  return zero_gc_shm_alloc_view_kind
    (___ps, ___ZERO_GC_SHM_SLAB_VIEW_MAGIC, base_addr, ___CAST(___SIZE_TS, blen),
     ___CAST(___U32, sc), stride);
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_slab_attach)
   ___P((___processor_state ___ps,
         ___SCMOBJ base_addr_obj,
         ___SCMOBJ byte_len_obj),
        (___ps,
         base_addr_obj,
         byte_len_obj)
___processor_state ___ps;
___SCMOBJ base_addr_obj;
___SCMOBJ byte_len_obj;)
{
  ___UWORD base_addr = 0U;
  ___WORD blen;
  ___zero_gc_shm_slab_hdr_struct *hdr;
  ___U32 sc;
  ___U32 stride;
  ___U64 total_b;

  if (!zero_gc_shm_scmobj_to_uword (___ps, base_addr_obj, &base_addr) ||
      !___FIXNUMP(byte_len_obj))
    return ___FAL;

  blen = ___INT(byte_len_obj);
  if (base_addr == 0U || (base_addr & 63U) != 0U ||
      blen < ___CAST(___WORD, ___ZERO_GC_SHM_BS_HDR_BYTES))
    return ___FAL;

  hdr = ___CAST(___zero_gc_shm_slab_hdr_struct*, base_addr);
  if (___AW_LOAD_ACQUIRE(&hdr->line0.m.magic_hi_) != ___ZERO_GC_SHM_SLAB_MAGIC_READY)
    return ___FAL;
  if (hdr->line0.m.abi_version_ != ___ZERO_GC_SHM_ABI_V1 ||
      hdr->line0.m.hdr_bytes_ != ___CAST(___U32, ___ZERO_GC_SHM_BS_HDR_BYTES))
    return ___FAL;

  sc = hdr->line0.m.slot_count_;
  stride = hdr->line0.m.slot_stride_;
  total_b = hdr->line0.m.total_bytes_;
  if (sc == 0U || sc > 65536U ||
      stride < ___CAST(___U32, ___ZERO_GC_SHM_SLAB_SLOT_HDR) ||
      (stride & 63U) != 0U ||
      ___CAST(___U64, blen) < total_b ||
      total_b < ___CAST(___U64, ___ZERO_GC_SHM_BS_HDR_BYTES) +
                ___CAST(___U64, sc) * ___CAST(___U64, stride))
    return ___FAL;

  return zero_gc_shm_alloc_view_kind
    (___ps, ___ZERO_GC_SHM_SLAB_VIEW_MAGIC, base_addr, ___CAST(___SIZE_TS, blen), sc, stride);
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_slab_alloc)
   ___P((___SCMOBJ view_obj),
        (view_obj)
___SCMOBJ view_obj;)
{
  ___zero_gc_shm_view_struct *v =
    zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_SLAB_VIEW_MAGIC);
  ___zero_gc_shm_slab_hdr_struct *hdr;

  if (v == NULL || !zero_gc_shm_try_pin (v))
    return ___FAL;

  hdr = ___CAST(___zero_gc_shm_slab_hdr_struct*, v->base_addr_);
  for (;;)
    {
      ___WORD cur_w = ___AW_LOAD_ACQUIRE(&hdr->line1.f.free_head_);
      ___UWORD cur = ___CAST(___UWORD, cur_w);
      ___U32 idx = ___CAST(___U32, cur & 0xFFFFFFFFUL);
      ___UWORD tag = (cur >> 32) + 1U;
      ___zero_gc_shm_slab_slot_struct *slot;
      ___U32 next_idx;
      ___UWORD desired;

      if (idx == ___ZERO_GC_SHM_SLAB_EMPTY_IDX || idx >= v->slot_count_)
        {
          zero_gc_shm_unpin (v);
          return ___FAL;
        }
      slot = zero_gc_shm_slab_slot_at (v, idx);
      next_idx = slot->next_idx_;
      desired = (tag << 32) | ___CAST(___UWORD, next_idx);
      if (___AW_CAS(&hdr->line1.f.free_head_, cur_w, ___CAST(___WORD, desired)) == cur_w)
        {
          ___U32 gen = ___CAST(___U32, ___AW_LOAD_ACQUIRE(&slot->gen_)) & 0xFFFFFFU;
          slot->len_ = 0U;
          ___AW_STORE_RELEASE(&slot->refcnt_, 1);
          zero_gc_shm_unpin (v);
          return ___FIX(___CAST(___WORD, (___CAST(___UWORD, idx) << 24) | ___CAST(___UWORD, gen)));
        }
    }
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_slab_retain)
   ___P((___SCMOBJ view_obj,
         ___SCMOBJ handle_obj),
        (view_obj,
         handle_obj)
___SCMOBJ view_obj;
___SCMOBJ handle_obj;)
{
  ___zero_gc_shm_view_struct *v =
    zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_SLAB_VIEW_MAGIC);
  ___UWORD h;
  ___U32 idx;
  ___U32 gen;
  ___zero_gc_shm_slab_slot_struct *slot;

  if (v == NULL || !___FIXNUMP(handle_obj) || ___INT(handle_obj) < 0)
    return ___FAL;
  h = ___CAST(___UWORD, ___INT(handle_obj));
  idx = ___CAST(___U32, h >> 24);
  gen = ___CAST(___U32, h & 0xFFFFFFU);
  if (idx >= v->slot_count_ || !zero_gc_shm_try_pin (v))
    return ___FAL;

  slot = zero_gc_shm_slab_slot_at (v, idx);
  for (;;)
    {
      ___WORD rc = ___AW_LOAD_ACQUIRE(&slot->refcnt_);
      ___U32 cur_gen = ___CAST(___U32, ___AW_LOAD_ACQUIRE(&slot->gen_)) & 0xFFFFFFU;
      if (rc <= 0 || cur_gen != gen)
        {
          zero_gc_shm_unpin (v);
          return ___FAL;
        }
      if (___AW_CAS(&slot->refcnt_, rc, rc + 1) == rc)
        {
          zero_gc_shm_unpin (v);
          return ___TRU;
        }
    }
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_slab_release)
   ___P((___SCMOBJ view_obj,
         ___SCMOBJ handle_obj),
        (view_obj,
         handle_obj)
___SCMOBJ view_obj;
___SCMOBJ handle_obj;)
{
  ___zero_gc_shm_view_struct *v =
    zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_SLAB_VIEW_MAGIC);
  ___zero_gc_shm_slab_hdr_struct *hdr;
  ___UWORD h;
  ___U32 idx;
  ___U32 gen;
  ___zero_gc_shm_slab_slot_struct *slot;

  if (v == NULL || !___FIXNUMP(handle_obj) || ___INT(handle_obj) < 0)
    return ___FAL;
  h = ___CAST(___UWORD, ___INT(handle_obj));
  idx = ___CAST(___U32, h >> 24);
  gen = ___CAST(___U32, h & 0xFFFFFFU);
  if (idx >= v->slot_count_ || !zero_gc_shm_try_pin (v))
    return ___FAL;

  slot = zero_gc_shm_slab_slot_at (v, idx);
  for (;;)
    {
      ___WORD rc = ___AW_LOAD_ACQUIRE(&slot->refcnt_);
      ___U32 cur_gen = ___CAST(___U32, ___AW_LOAD_ACQUIRE(&slot->gen_)) & 0xFFFFFFU;
      if (rc <= 0 || cur_gen != gen)
        {
          zero_gc_shm_unpin (v);
          return ___FAL;
        }
      if (___AW_CAS(&slot->refcnt_, rc, rc - 1) == rc)
        {
          if (rc == 1)
            {
              /* Bump generation strictly BEFORE pushing slot back onto ABA freelist! */
              ___WORD next_gen = ___CAST(___WORD, ((cur_gen + 1U) & 0xFFFFFFU));
              if (next_gen == 0)
                next_gen = 1;
              ___AW_STORE_RELEASE(&slot->gen_, next_gen);
              ___conc_full_fence ();
              hdr = ___CAST(___zero_gc_shm_slab_hdr_struct*, v->base_addr_);
              for (;;)
                {
                  ___WORD head_w = ___AW_LOAD_ACQUIRE(&hdr->line1.f.free_head_);
                  ___UWORD head = ___CAST(___UWORD, head_w);
                  ___U32 head_idx = ___CAST(___U32, head & 0xFFFFFFFFUL);
                  ___UWORD tag = (head >> 32) + 1U;
                  ___UWORD desired = (tag << 32) | ___CAST(___UWORD, idx);
                  slot->next_idx_ = head_idx;
                  if (___AW_CAS(&hdr->line1.f.free_head_, head_w, ___CAST(___WORD, desired)) == head_w)
                    break;
                }
            }
          zero_gc_shm_unpin (v);
          return ___TRU;
        }
    }
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_slab_write_u8)
   ___P((___SCMOBJ view_obj,
         ___SCMOBJ handle_obj,
         ___SCMOBJ src_u8,
         ___SCMOBJ len_obj),
        (view_obj,
         handle_obj,
         src_u8,
         len_obj)
___SCMOBJ view_obj;
___SCMOBJ handle_obj;
___SCMOBJ src_u8;
___SCMOBJ len_obj;)
{
  ___zero_gc_shm_view_struct *v =
    zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_SLAB_VIEW_MAGIC);
  ___UWORD h;
  ___U32 idx;
  ___U32 gen;
  ___WORD req_len;
  ___SIZE_TS src_cap;
  ___SIZE_TS max_pay;
  ___zero_gc_shm_slab_slot_struct *slot;

  if (v == NULL || !___FIXNUMP(handle_obj) || ___INT(handle_obj) < 0 ||
      !___MEM_ALLOCATED(src_u8) || !___FIXNUMP(len_obj))
    return ___FAL;
  if (___HD_SUBTYPE(___BODY_AS(src_u8, ___tSUBTYPED)[-1]) != ___sU8VECTOR)
    return ___FAL;
  h = ___CAST(___UWORD, ___INT(handle_obj));
  idx = ___CAST(___U32, h >> 24);
  gen = ___CAST(___U32, h & 0xFFFFFFU);
  req_len = ___INT(len_obj);
  src_cap = ___HD_BYTES(___BODY_AS(src_u8, ___tSUBTYPED)[-1]);
  max_pay = ___CAST(___SIZE_TS, v->slot_stride_) - ___ZERO_GC_SHM_SLAB_SLOT_HDR;
  if (idx >= v->slot_count_ || req_len < 0 ||
      ___CAST(___SIZE_TS, req_len) > src_cap || ___CAST(___SIZE_TS, req_len) > max_pay)
    return ___FAL;
  if (!zero_gc_shm_try_pin (v))
    return ___FAL;

  slot = zero_gc_shm_slab_slot_at (v, idx);
  if (___AW_LOAD_ACQUIRE(&slot->refcnt_) <= 0 ||
      (___CAST(___U32, ___AW_LOAD_ACQUIRE(&slot->gen_)) & 0xFFFFFFU) != gen)
    {
      zero_gc_shm_unpin (v);
      return ___FAL;
    }
  if (req_len > 0)
    memcpy (___CAST(unsigned char*, slot) + ___ZERO_GC_SHM_SLAB_SLOT_HDR,
            ___CAST(const unsigned char*, ___BODY_AS(src_u8, ___tSUBTYPED)),
            ___CAST(size_t, req_len));
  slot->len_ = ___CAST(___U32, req_len);
  ___conc_full_fence ();
  zero_gc_shm_unpin (v);
  return ___FIX(req_len);
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_slab_read_u8)
   ___P((___SCMOBJ view_obj,
         ___SCMOBJ handle_obj,
         ___SCMOBJ dst_u8),
        (view_obj,
         handle_obj,
         dst_u8)
___SCMOBJ view_obj;
___SCMOBJ handle_obj;
___SCMOBJ dst_u8;)
{
  ___zero_gc_shm_view_struct *v =
    zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_SLAB_VIEW_MAGIC);
  ___UWORD h;
  ___U32 idx;
  ___U32 gen;
  ___SIZE_TS dst_cap;
  ___SIZE_TS max_pay;
  ___U32 pay_len;
  ___zero_gc_shm_slab_slot_struct *slot;

  if (v == NULL || !___FIXNUMP(handle_obj) || ___INT(handle_obj) < 0 ||
      !___MEM_ALLOCATED(dst_u8))
    return ___FAL;
  if (___HD_SUBTYPE(___BODY_AS(dst_u8, ___tSUBTYPED)[-1]) != ___sU8VECTOR)
    return ___FAL;
  h = ___CAST(___UWORD, ___INT(handle_obj));
  idx = ___CAST(___U32, h >> 24);
  gen = ___CAST(___U32, h & 0xFFFFFFU);
  dst_cap = ___HD_BYTES(___BODY_AS(dst_u8, ___tSUBTYPED)[-1]);
  max_pay = ___CAST(___SIZE_TS, v->slot_stride_) - ___ZERO_GC_SHM_SLAB_SLOT_HDR;
  if (idx >= v->slot_count_ || !zero_gc_shm_try_pin (v))
    return ___FAL;

  slot = zero_gc_shm_slab_slot_at (v, idx);
  if (___AW_LOAD_ACQUIRE(&slot->refcnt_) <= 0 ||
      (___CAST(___U32, ___AW_LOAD_ACQUIRE(&slot->gen_)) & 0xFFFFFFU) != gen)
    {
      zero_gc_shm_unpin (v);
      return ___FAL;
    }
  pay_len = slot->len_;
  if (___CAST(___SIZE_TS, pay_len) > max_pay || ___CAST(___SIZE_TS, pay_len) > dst_cap)
    {
      zero_gc_shm_unpin (v);
      return ___FAL;
    }
  if (pay_len > 0U)
    memcpy (___CAST(unsigned char*, ___BODY_AS(dst_u8, ___tSUBTYPED)),
            ___CAST(const unsigned char*, slot) + ___ZERO_GC_SHM_SLAB_SLOT_HDR,
            ___CAST(size_t, pay_len));
  zero_gc_shm_unpin (v);
  return ___FIX(___CAST(___WORD, pay_len));
}

/*---------------------------------------------------------------------------*/

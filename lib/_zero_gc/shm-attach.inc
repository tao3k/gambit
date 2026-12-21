/*---------------------------------------------------------------------------*/

/*
 * External Shared-Memory Region Attach Custody (`shm-attach.inc`).
 *
 * Provides zero-GC, lock-free SPSC ring initialization, peer attachment,
 * zero-copy payload push/pop, and fail-closed detach/pin custody over an
 * opaque caller-provided external memory mapping `(base_addr, byte_len)`.
 *
 * Architectural boundary:
 *   - Caller / higher-level runtime owns OS mapping policy (`shm_open`,
 *     `memfd_create`, `mmap`, `munmap`, naming, permissions, scheduling).
 *   - Gambit owns cache-line-aligned layout validation, release/acquire
 *     magic+ABI handshake, lock-free ring operations, and active-pin custody
 *     preventing caller `munmap` UAF while zero-GC operations are in flight.
 *   - External SHM buffers are never traversed, moved, or freed by the GC.
 *
 * Formally verified in `verification/gambit-smp-formal/modern-design/asymmetric-gc-handshake/`:
 *   - `ZeroGcShmAttachSoundness.lean` (8 unbounded proofs + 5/5 BackwardSearch)
 *   - `ZeroGcCrossLayerSeamRefutation.lean` (`seam10`, live ASan+UBSan replay)
 *   - `zero_gc_shm_attach.qnt` (25,000x50, 6/6 mutants killed)
 *   - `zero_gc_shm_attach_pso.c` (cbmc --mm pso, 6/6 mutants killed)
 */

#define ___ZERO_GC_SHM_MAGIC_READY    ___CAST(___WORD, 0x5A474353L)
#define ___ZERO_GC_SHM_ABI_V1         ___CAST(___U32, 1U)
#define ___ZERO_GC_SHM_VIEW_MAGIC       ___CAST(___U64, 0x5A474353484D5631ULL)
#define ___ZERO_GC_SHM_BCAST_VIEW_MAGIC ___CAST(___U64, 0x5A474353484D4231ULL)
#define ___ZERO_GC_SHM_SLAB_VIEW_MAGIC  ___CAST(___U64, 0x5A474353484D5331ULL)
#define ___ZERO_GC_SHM_HDR_BYTES      ___CAST(___SIZE_TS, 192U)
#define ___ZERO_GC_SHM_DETACHED_BIT   ___CAST(___UWORD, 0x80000000UL)
#define ___ZERO_GC_SHM_PIN_MASK       ___CAST(___UWORD, 0x7FFFFFFFUL)

/* 192-byte (3 x 64-byte cache line) cross-process external SHM ring header. */
typedef struct ___zero_gc_shm_ring_hdr_struct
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
        ___atomic_word_box tail_;
        ___UWORD cached_head_;
      } p;
      unsigned char pad[64];
    } line1;
    union {
      struct {
        ___atomic_word_box head_;
        ___UWORD cached_tail_;
      } c;
      unsigned char pad[64];
    } line2;
  } ___zero_gc_shm_ring_hdr_struct;

/* Process-local immovable `___STILL` descriptor holding attach custody only. */
typedef struct ___zero_gc_shm_view_struct
  {
    ___U64 view_magic_;
    ___atomic_word_box custody_; /* bit 31 = DETACHED, bits 0..30 = active_pins */
    ___U32 slot_count_;
    ___U32 slot_mask_;
    ___U32 slot_stride_;
    ___UWORD base_addr_;
    ___SIZE_TS byte_len_;
  } ___zero_gc_shm_view_struct;

static ___SIZE_TS zero_gc_shm_align64
   ___P((___SIZE_TS n),
        (n)
___SIZE_TS n;)
{
  return (n + ___CAST(___SIZE_TS, 63U)) & ~___CAST(___SIZE_TS, 63U);
}

static int zero_gc_shm_is_pow2
   ___P((___U32 n),
        (n)
___U32 n;)
{
  return (n >= 2U) && ((n & (n - 1U)) == 0U);
}

static ___SIZE_TS zero_gc_shm_compute_required_bytes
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

  /* 8-byte payload length prefix + payload, rounded up to 64-byte cache line. */
  raw_stride = ___CAST(___SIZE_TS, 8U) + slot_bytes;
  stride = zero_gc_shm_align64 (raw_stride);
  if (stride > ___CAST(___SIZE_TS, 0x20000000U))
    return 0U;

  if (___CAST(___UWORD, slot_count) >
      ((~___CAST(___UWORD, 0U)) - ___CAST(___UWORD, ___ZERO_GC_SHM_HDR_BYTES)) / ___CAST(___UWORD, stride))
    return 0U;

  slots_bytes = ___CAST(___SIZE_TS, slot_count) * stride;
  if (stride_out != NULL)
    *stride_out = ___CAST(___U32, stride);
  return ___ZERO_GC_SHM_HDR_BYTES + slots_bytes;
}

static int zero_gc_shm_scmobj_to_uword
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___UWORD *out),
        (___ps,
         obj,
         out)
___processor_state ___ps;
___SCMOBJ obj;
___UWORD *out;)
{
  if (___FIXNUMP(obj))
    {
      ___WORD v = ___INT(obj);
      if (v < 0)
        return 0;
      *out = ___CAST(___UWORD, v);
      return 1;
    }
  {
    ___U64 u64 = 0U;
    if (___SCMOBJ_to_U64 (___PSP obj, &u64, 0) == ___FIX(___NO_ERR))
      {
        *out = ___CAST(___UWORD, u64);
        return 1;
      }
  }
  return 0;
}

static ___zero_gc_shm_view_struct *zero_gc_shm_view_from_obj_kind
   ___P((___SCMOBJ obj,
         ___U64 expected_magic),
        (obj,
         expected_magic)
___SCMOBJ obj;
___U64 expected_magic;)
{
  ___WORD head;
  ___zero_gc_shm_view_struct *v;

  if (!___MEM_ALLOCATED(obj))
    return NULL;

  head = ___BODY_AS(obj, ___tSUBTYPED)[-1];
  if (___HD_TYP(head) != ___STILL || ___HD_SUBTYPE(head) != ___sU8VECTOR)
    return NULL;

  if (___HD_BYTES(head) < ___CAST(___SIZE_TS, sizeof (___zero_gc_shm_view_struct)))
    return NULL;

  v = ___CAST(___zero_gc_shm_view_struct*, ___BODY_AS(obj, ___tSUBTYPED));
  if (expected_magic != 0ULL)
    {
      if (v->view_magic_ != expected_magic)
        return NULL;
    }
  else
    {
      if (v->view_magic_ != ___ZERO_GC_SHM_VIEW_MAGIC &&
          v->view_magic_ != ___ZERO_GC_SHM_BCAST_VIEW_MAGIC &&
          v->view_magic_ != ___ZERO_GC_SHM_SLAB_VIEW_MAGIC)
        return NULL;
    }

  return v;
}

static ___zero_gc_shm_view_struct *zero_gc_shm_view_from_obj
   ___P((___SCMOBJ obj),
        (obj)
___SCMOBJ obj;)
{
  return zero_gc_shm_view_from_obj_kind (obj, ___ZERO_GC_SHM_VIEW_MAGIC);
}

static int zero_gc_shm_try_pin
   ___P((___zero_gc_shm_view_struct *v),
        (v)
___zero_gc_shm_view_struct *v;)
{
  for (;;)
    {
      ___WORD cur_w = ___AW_LOAD_ACQUIRE(&v->custody_);
      ___UWORD cur = ___CAST(___UWORD, cur_w);
      if ((cur & ___ZERO_GC_SHM_DETACHED_BIT) != 0U)
        return 0;
      if ((cur & ___ZERO_GC_SHM_PIN_MASK) >= ___ZERO_GC_SHM_PIN_MASK)
        return 0;
      if (___AW_CAS(&v->custody_, cur_w, ___CAST(___WORD, cur + 1U)) == cur_w)
        return 1;
    }
}

static void zero_gc_shm_unpin
   ___P((___zero_gc_shm_view_struct *v),
        (v)
___zero_gc_shm_view_struct *v;)
{
  (void)___AW_FETCH_SUB_ACQ_REL(&v->custody_, 1);
}

static ___SCMOBJ zero_gc_shm_alloc_view_kind
   ___P((___processor_state ___ps,
         ___U64 view_magic,
         ___UWORD base_addr,
         ___SIZE_TS byte_len,
         ___U32 slot_count,
         ___U32 slot_stride),
        (___ps,
         view_magic,
         base_addr,
         byte_len,
         slot_count,
         slot_stride)
___processor_state ___ps;
___U64 view_magic;
___UWORD base_addr;
___SIZE_TS byte_len;
___U32 slot_count;
___U32 slot_stride;)
{
  ___SCMOBJ result;
  ___zero_gc_shm_view_struct *v;

  if (___ps->zero_gc_region_active_ != 0)
    {
      ___zero_gc_region_trap (___ps, 3);
      return ___FAL;
    }

  result = ___alloc_scmobj (___ps,
                            ___sU8VECTOR,
                            ___CAST(___SIZE_TS, sizeof (___zero_gc_shm_view_struct)));
  if (___FIXNUMP(result))
    return ___FAL;

  v = ___CAST(___zero_gc_shm_view_struct*, ___BODY_AS(result, ___tSUBTYPED));
  memset (v, 0, sizeof (___zero_gc_shm_view_struct));
  v->view_magic_ = view_magic;
  ___AW_STORE_RELAXED(&v->custody_, 0);
  v->slot_count_ = slot_count;
  v->slot_mask_ = (slot_count > 0U) ? (slot_count - 1U) : 0U;
  v->slot_stride_ = slot_stride;
  v->base_addr_ = base_addr;
  v->byte_len_ = byte_len;

  ___still_obj_refcount_dec (result);
  return result;
}

static ___SCMOBJ zero_gc_shm_alloc_view
   ___P((___processor_state ___ps,
         ___UWORD base_addr,
         ___SIZE_TS byte_len,
         ___U32 slot_count,
         ___U32 slot_stride),
        (___ps,
         base_addr,
         byte_len,
         slot_count,
         slot_stride)
___processor_state ___ps;
___UWORD base_addr;
___SIZE_TS byte_len;
___U32 slot_count;
___U32 slot_stride;)
{
  return zero_gc_shm_alloc_view_kind
    (___ps, ___ZERO_GC_SHM_VIEW_MAGIC, base_addr, byte_len, slot_count, slot_stride);
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_ring_required_bytes)
   ___P((___SCMOBJ slot_count_obj,
         ___SCMOBJ slot_bytes_obj),
        (slot_count_obj,
         slot_bytes_obj)
___SCMOBJ slot_count_obj;
___SCMOBJ slot_bytes_obj;)
{
  ___SIZE_TS req;
  if (!___FIXNUMP(slot_count_obj) || !___FIXNUMP(slot_bytes_obj))
    return ___FAL;
  if (___INT(slot_count_obj) < 2 || ___INT(slot_bytes_obj) <= 0)
    return ___FAL;
  req = zero_gc_shm_compute_required_bytes (___CAST(___U32, ___INT(slot_count_obj)),
                                            ___CAST(___SIZE_TS, ___INT(slot_bytes_obj)),
                                            NULL);
  if (req == 0U)
    return ___FAL;
  return ___FIX(___CAST(___WORD, req));
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_ring_init_at)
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
  ___UWORD byte_len = 0U;
  ___U32 slot_count;
  ___U32 stride = 0U;
  ___SIZE_TS req;
  ___zero_gc_shm_ring_hdr_struct *hdr;

  if (!zero_gc_shm_scmobj_to_uword (___ps, base_addr_obj, &base_addr) ||
      !zero_gc_shm_scmobj_to_uword (___ps, byte_len_obj, &byte_len) ||
      !___FIXNUMP(slot_count_obj) || !___FIXNUMP(slot_bytes_obj))
    return ___FAL;

  /* Strict 64-byte cache-line alignment and non-null base check. */
  if (base_addr == 0U || (base_addr & 63U) != 0U)
    return ___FAL;

  if (___INT(slot_count_obj) < 2 || ___INT(slot_bytes_obj) <= 0)
    return ___FAL;

  slot_count = ___CAST(___U32, ___INT(slot_count_obj));
  req = zero_gc_shm_compute_required_bytes (slot_count,
                                            ___CAST(___SIZE_TS, ___INT(slot_bytes_obj)),
                                            &stride);
  if (req == 0U || ___CAST(___SIZE_TS, byte_len) < req)
    return ___FAL;

  hdr = ___CAST(___zero_gc_shm_ring_hdr_struct*, base_addr);
  memset (hdr, 0, sizeof (___zero_gc_shm_ring_hdr_struct));
  hdr->line0.m.abi_version_ = ___ZERO_GC_SHM_ABI_V1;
  hdr->line0.m.slot_count_ = slot_count;
  hdr->line0.m.slot_mask_ = slot_count - 1U;
  hdr->line0.m.slot_stride_ = stride;
  hdr->line0.m.hdr_bytes_ = ___CAST(___U32, ___ZERO_GC_SHM_HDR_BYTES);
  hdr->line0.m.total_bytes_ = ___CAST(___U64, req);
  ___AW_STORE_RELAXED(&hdr->line1.p.tail_, 0);
  hdr->line1.p.cached_head_ = 0U;
  ___AW_STORE_RELAXED(&hdr->line2.c.head_, 0);
  hdr->line2.c.cached_tail_ = 0U;

  /* Publish READY magic with RELEASE after all metadata stores complete. */
  ___AW_STORE_RELEASE(&hdr->line0.m.magic_hi_, ___ZERO_GC_SHM_MAGIC_READY);

  return zero_gc_shm_alloc_view (___ps, base_addr, ___CAST(___SIZE_TS, byte_len),
                                 slot_count, stride);
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_ring_attach)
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
  ___UWORD byte_len = 0U;
  ___zero_gc_shm_ring_hdr_struct *hdr;
  ___WORD magic;
  ___U32 abi_ver;
  ___U32 slot_count;
  ___U32 slot_mask;
  ___U32 stride;
  ___U32 hdr_bytes;
  ___SIZE_TS need_bytes;

  if (!zero_gc_shm_scmobj_to_uword (___ps, base_addr_obj, &base_addr) ||
      !zero_gc_shm_scmobj_to_uword (___ps, byte_len_obj, &byte_len))
    return ___FAL;

  if (base_addr == 0U || (base_addr & 63U) != 0U ||
      ___CAST(___SIZE_TS, byte_len) < ___ZERO_GC_SHM_HDR_BYTES)
    return ___FAL;

  hdr = ___CAST(___zero_gc_shm_ring_hdr_struct*, base_addr);

  /* Acquire magic before reading any cross-process header field. */
  magic = ___AW_LOAD_ACQUIRE(&hdr->line0.m.magic_hi_);
  if (magic != ___ZERO_GC_SHM_MAGIC_READY)
    return ___FAL;

  abi_ver = hdr->line0.m.abi_version_;
  slot_count = hdr->line0.m.slot_count_;
  slot_mask = hdr->line0.m.slot_mask_;
  stride = hdr->line0.m.slot_stride_;
  hdr_bytes = hdr->line0.m.hdr_bytes_;

  if (abi_ver != ___ZERO_GC_SHM_ABI_V1 ||
      hdr_bytes != ___CAST(___U32, ___ZERO_GC_SHM_HDR_BYTES) ||
      !zero_gc_shm_is_pow2 (slot_count) ||
      slot_mask != slot_count - 1U ||
      stride < 64U || (stride & 63U) != 0U)
    return ___FAL;

  if (___CAST(___SIZE_TS, slot_count) >
      (___CAST(___SIZE_TS, byte_len) - ___ZERO_GC_SHM_HDR_BYTES) / ___CAST(___SIZE_TS, stride))
    return ___FAL;

  need_bytes = ___ZERO_GC_SHM_HDR_BYTES +
               ___CAST(___SIZE_TS, slot_count) * ___CAST(___SIZE_TS, stride);
  if (___CAST(___SIZE_TS, byte_len) < need_bytes)
    return ___FAL;

  return zero_gc_shm_alloc_view (___ps, base_addr, ___CAST(___SIZE_TS, byte_len),
                                 slot_count, stride);
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_ring_try_push_u8)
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
  ___zero_gc_shm_view_struct *v = zero_gc_shm_view_from_obj (view_obj);
  ___zero_gc_shm_ring_hdr_struct *hdr;
  ___SIZE_TS len;
  ___SIZE_TS src_bytes;
  ___UWORD t;
  ___UWORD h;
  unsigned char *slot;

  if (v == NULL || !___MEM_ALLOCATED(src_u8) || !___FIXNUMP(len_obj))
    return ___FAL;
  if (___HD_SUBTYPE(___SUBTYPED_HEADER(src_u8)) != ___sU8VECTOR)
    return ___FAL;
  if (___INT(len_obj) < 0)
    return ___FAL;

  len = ___CAST(___SIZE_TS, ___INT(len_obj));
  src_bytes = ___HD_BYTES(___SUBTYPED_HEADER(src_u8));
  if (len > src_bytes || len > ___CAST(___SIZE_TS, v->slot_stride_ - 8U))
    return ___FAL;

  if (!zero_gc_shm_try_pin (v))
    return ___FIX(-1); /* Detached: fail-closed rejection */

  hdr = ___CAST(___zero_gc_shm_ring_hdr_struct*, v->base_addr_);
  t = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line1.p.tail_));
  h = hdr->line1.p.cached_head_;
  if (___CAST(___UWORD, t - h) >= ___CAST(___UWORD, v->slot_count_))
    {
      h = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line2.c.head_));
      hdr->line1.p.cached_head_ = h;
      if (___CAST(___UWORD, t - h) >= ___CAST(___UWORD, v->slot_count_))
        {
          zero_gc_shm_unpin (v);
          return ___FAL;
        }
    }

  slot = ___CAST(unsigned char*, v->base_addr_ + ___ZERO_GC_SHM_HDR_BYTES) +
         ___CAST(___SIZE_TS, t & v->slot_mask_) * ___CAST(___SIZE_TS, v->slot_stride_);
  *___CAST(___U64*, slot) = ___CAST(___U64, len);
  if (len > 0U)
    memcpy (slot + 8U, ___BODY_AS(src_u8, ___tSUBTYPED), len);

  ___AW_STORE_RELEASE(&hdr->line1.p.tail_, ___CAST(___WORD, t + 1U));
  zero_gc_shm_unpin (v);
  return ___TRU;
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_ring_try_pop_u8)
   ___P((___SCMOBJ view_obj,
         ___SCMOBJ dst_u8),
        (view_obj,
         dst_u8)
___SCMOBJ view_obj;
___SCMOBJ dst_u8;)
{
  ___zero_gc_shm_view_struct *v = zero_gc_shm_view_from_obj (view_obj);
  ___zero_gc_shm_ring_hdr_struct *hdr;
  ___SIZE_TS dst_bytes;
  ___UWORD h;
  ___UWORD t;
  unsigned char *slot;
  ___U64 payload_len;

  if (v == NULL || !___MEM_ALLOCATED(dst_u8))
    return ___FAL;
  if (___HD_SUBTYPE(___SUBTYPED_HEADER(dst_u8)) != ___sU8VECTOR)
    return ___FAL;

  dst_bytes = ___HD_BYTES(___SUBTYPED_HEADER(dst_u8));
  if (!zero_gc_shm_try_pin (v))
    return ___FIX(-1); /* Detached: fail-closed rejection */

  hdr = ___CAST(___zero_gc_shm_ring_hdr_struct*, v->base_addr_);
  h = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line2.c.head_));
  t = hdr->line2.c.cached_tail_;
  if (h == t)
    {
      t = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&hdr->line1.p.tail_));
      hdr->line2.c.cached_tail_ = t;
      if (h == t)
        {
          zero_gc_shm_unpin (v);
          return ___FAL;
        }
    }

  slot = ___CAST(unsigned char*, v->base_addr_ + ___ZERO_GC_SHM_HDR_BYTES) +
         ___CAST(___SIZE_TS, h & v->slot_mask_) * ___CAST(___SIZE_TS, v->slot_stride_);
  payload_len = *___CAST(___U64*, slot);
  if (payload_len > ___CAST(___U64, v->slot_stride_ - 8U) ||
      payload_len > ___CAST(___U64, dst_bytes))
    {
      zero_gc_shm_unpin (v);
      return ___FAL;
    }

  if (payload_len > 0U)
    memcpy (___BODY_AS(dst_u8, ___tSUBTYPED), slot + 8U, ___CAST(___SIZE_TS, payload_len));

  ___AW_STORE_RELEASE(&hdr->line2.c.head_, ___CAST(___WORD, h + 1U));
  zero_gc_shm_unpin (v);
  return ___FIX(___CAST(___WORD, payload_len));
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_view_detach)
   ___P((___SCMOBJ view_obj),
        (view_obj)
___SCMOBJ view_obj;)
{
  ___zero_gc_shm_view_struct *v = zero_gc_shm_view_from_obj_kind (view_obj, 0ULL);
  ___WORD cur_w;
  ___UWORD cur;
  if (v == NULL)
    return ___FAL;

  for (;;)
    {
      cur_w = ___AW_LOAD_ACQUIRE(&v->custody_);
      cur = ___CAST(___UWORD, cur_w);
      if ((cur & ___ZERO_GC_SHM_DETACHED_BIT) != 0U)
        break;
      if (___AW_CAS(&v->custody_, cur_w, ___CAST(___WORD, cur | ___ZERO_GC_SHM_DETACHED_BIT)) == cur_w)
        break;
    }
  ___conc_full_fence ();
  cur = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&v->custody_));
  return ((cur & ___ZERO_GC_SHM_PIN_MASK) == 0U) ? ___TRU : ___FAL;
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_view_active_pins)
   ___P((___SCMOBJ view_obj),
        (view_obj)
___SCMOBJ view_obj;)
{
  ___zero_gc_shm_view_struct *v = zero_gc_shm_view_from_obj_kind (view_obj, 0ULL);
  ___UWORD cur;
  if (v == NULL)
    return ___FAL;
  cur = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&v->custody_));
  return ___FIX(___CAST(___WORD, cur & ___ZERO_GC_SHM_PIN_MASK));
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_view_detached_p)
   ___P((___SCMOBJ view_obj),
        (view_obj)
___SCMOBJ view_obj;)
{
  ___zero_gc_shm_view_struct *v = zero_gc_shm_view_from_obj_kind (view_obj, 0ULL);
  ___UWORD cur;
  if (v == NULL)
    return ___FAL;
  cur = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&v->custody_));
  return ((cur & ___ZERO_GC_SHM_DETACHED_BIT) != 0U) ? ___TRU : ___FAL;
}

___EXP_FUNC(___SCMOBJ,___zero_gc_still_u8vector_addr)
   ___P((___processor_state ___ps,
         ___SCMOBJ obj),
        (___ps,
         obj)
___processor_state ___ps;
___SCMOBJ obj;)
{
  ___WORD head;
  ___SCMOBJ res = ___FAL;
  if (!___MEM_ALLOCATED(obj))
    return ___FAL;
  head = ___SUBTYPED_HEADER(obj);
  if (___HD_TYP(head) != ___STILL || ___HD_SUBTYPE(head) != ___sU8VECTOR)
    return ___FAL;
  if (___U64_to_SCMOBJ (___ps,
                        ___CAST(___U64, ___CAST(___UWORD, ___BODY_AS(obj, ___tSUBTYPED))),
                        &res,
                        0) != ___FIX(___NO_ERR))
    return ___FAL;
  return res;
}

/*---------------------------------------------------------------------------*/

/*
 * Zero-GC External SHM Slab Typed Direct Accessors (f64 / f32 / s64 / u64).
 *
 * Eliminates u8vector bounce-copying when transferring typed telemetry,
 * sensor vectors, or fixed-width integers directly into/out of pinned
 * external SHM slab slots under uniform DETACHED_BIT + active_pins custody.
 */

static ___SIZE_TS zero_gc_shm_slab_elem_bytes (int expected_subtype)
{
  switch (expected_subtype)
    {
    case ___sF64VECTOR:
    case ___sS64VECTOR:
    case ___sU64VECTOR:
      return 8;
    case ___sF32VECTOR:
      return 4;
    default:
      return 0;
    }
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_slab_write_words)
   ___P((___SCMOBJ view_obj,
         ___SCMOBJ handle_obj,
         ___SCMOBJ src_vec,
         ___SCMOBJ src_start_obj,
         ___SCMOBJ count_obj,
         ___SCMOBJ dst_idx_obj,
         int expected_subtype),
        (view_obj,
         handle_obj,
         src_vec,
         src_start_obj,
         count_obj,
         dst_idx_obj,
         expected_subtype)
___SCMOBJ view_obj;
___SCMOBJ handle_obj;
___SCMOBJ src_vec;
___SCMOBJ src_start_obj;
___SCMOBJ count_obj;
___SCMOBJ dst_idx_obj;
int expected_subtype;)
{
  ___zero_gc_shm_view_struct *v =
    zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_SLAB_VIEW_MAGIC);
  ___SIZE_TS elem_bytes = zero_gc_shm_slab_elem_bytes (expected_subtype);
  ___UWORD h;
  ___U32 idx;
  ___U32 gen;
  ___WORD src_start;
  ___WORD count;
  ___WORD dst_idx;
  ___SIZE_TS src_cap_bytes;
  ___SIZE_TS max_pay;
  ___SIZE_TS src_off;
  ___SIZE_TS dst_off;
  ___SIZE_TS copy_bytes;
  ___SIZE_TS end_bytes;
  ___zero_gc_shm_slab_slot_struct *slot;

  if (v == NULL || elem_bytes == 0 ||
      !___FIXNUMP(handle_obj) || ___INT(handle_obj) < 0 ||
      !___MEM_ALLOCATED(src_vec) ||
      !___FIXNUMP(src_start_obj) || !___FIXNUMP(count_obj) || !___FIXNUMP(dst_idx_obj))
    return ___FAL;
  if (___HD_SUBTYPE(___BODY_AS(src_vec, ___tSUBTYPED)[-1]) != expected_subtype)
    return ___FAL;

  src_start = ___INT(src_start_obj);
  count = ___INT(count_obj);
  dst_idx = ___INT(dst_idx_obj);
  if (src_start < 0 || count < 0 || dst_idx < 0)
    return ___FAL;

  h = ___CAST(___UWORD, ___INT(handle_obj));
  idx = ___CAST(___U32, h >> 24);
  gen = ___CAST(___U32, h & 0xFFFFFFU);
  src_cap_bytes = ___HD_BYTES(___BODY_AS(src_vec, ___tSUBTYPED)[-1]);
  max_pay = ___CAST(___SIZE_TS, v->slot_stride_) - ___ZERO_GC_SHM_SLAB_SLOT_HDR;

  if (idx >= v->slot_count_ ||
      ___CAST(___SIZE_TS, src_start) > src_cap_bytes / elem_bytes ||
      ___CAST(___SIZE_TS, count) > (src_cap_bytes / elem_bytes) - ___CAST(___SIZE_TS, src_start) ||
      ___CAST(___SIZE_TS, dst_idx) > max_pay / elem_bytes ||
      ___CAST(___SIZE_TS, count) > (max_pay / elem_bytes) - ___CAST(___SIZE_TS, dst_idx))
    return ___FAL;

  src_off = ___CAST(___SIZE_TS, src_start) * elem_bytes;
  dst_off = ___CAST(___SIZE_TS, dst_idx) * elem_bytes;
  copy_bytes = ___CAST(___SIZE_TS, count) * elem_bytes;
  end_bytes = dst_off + copy_bytes;

  if (!zero_gc_shm_try_pin (v))
    return ___FAL;

  slot = zero_gc_shm_slab_slot_at (v, idx);
  if (___AW_LOAD_ACQUIRE(&slot->refcnt_) <= 0 ||
      (___CAST(___U32, ___AW_LOAD_ACQUIRE(&slot->gen_)) & 0xFFFFFFU) != gen)
    {
      zero_gc_shm_unpin (v);
      return ___FAL;
    }

  if (copy_bytes > 0)
    memcpy (___CAST(unsigned char*, slot) + ___ZERO_GC_SHM_SLAB_SLOT_HDR + dst_off,
            ___CAST(const unsigned char*, ___BODY_AS(src_vec, ___tSUBTYPED)) + src_off,
            ___CAST(size_t, copy_bytes));
  if (___CAST(___U32, end_bytes) > slot->len_)
    slot->len_ = ___CAST(___U32, end_bytes);
  ___conc_full_fence ();
  zero_gc_shm_unpin (v);
  return ___FIX(count);
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_slab_read_words)
   ___P((___SCMOBJ view_obj,
         ___SCMOBJ handle_obj,
         ___SCMOBJ dst_vec,
         ___SCMOBJ dst_start_obj,
         ___SCMOBJ count_obj,
         ___SCMOBJ src_idx_obj,
         int expected_subtype),
        (view_obj,
         handle_obj,
         dst_vec,
         dst_start_obj,
         count_obj,
         src_idx_obj,
         expected_subtype)
___SCMOBJ view_obj;
___SCMOBJ handle_obj;
___SCMOBJ dst_vec;
___SCMOBJ dst_start_obj;
___SCMOBJ count_obj;
___SCMOBJ src_idx_obj;
int expected_subtype;)
{
  ___zero_gc_shm_view_struct *v =
    zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_SLAB_VIEW_MAGIC);
  ___SIZE_TS elem_bytes = zero_gc_shm_slab_elem_bytes (expected_subtype);
  ___UWORD h;
  ___U32 idx;
  ___U32 gen;
  ___WORD dst_start;
  ___WORD count;
  ___WORD src_idx;
  ___SIZE_TS dst_cap_bytes;
  ___SIZE_TS max_pay;
  ___SIZE_TS dst_off;
  ___SIZE_TS src_off;
  ___SIZE_TS copy_bytes;
  ___zero_gc_shm_slab_slot_struct *slot;

  if (v == NULL || elem_bytes == 0 ||
      !___FIXNUMP(handle_obj) || ___INT(handle_obj) < 0 ||
      !___MEM_ALLOCATED(dst_vec) ||
      !___FIXNUMP(dst_start_obj) || !___FIXNUMP(count_obj) || !___FIXNUMP(src_idx_obj))
    return ___FAL;
  if (___HD_SUBTYPE(___BODY_AS(dst_vec, ___tSUBTYPED)[-1]) != expected_subtype)
    return ___FAL;

  dst_start = ___INT(dst_start_obj);
  count = ___INT(count_obj);
  src_idx = ___INT(src_idx_obj);
  if (dst_start < 0 || count < 0 || src_idx < 0)
    return ___FAL;

  h = ___CAST(___UWORD, ___INT(handle_obj));
  idx = ___CAST(___U32, h >> 24);
  gen = ___CAST(___U32, h & 0xFFFFFFU);
  dst_cap_bytes = ___HD_BYTES(___BODY_AS(dst_vec, ___tSUBTYPED)[-1]);
  max_pay = ___CAST(___SIZE_TS, v->slot_stride_) - ___ZERO_GC_SHM_SLAB_SLOT_HDR;

  if (idx >= v->slot_count_ ||
      ___CAST(___SIZE_TS, dst_start) > dst_cap_bytes / elem_bytes ||
      ___CAST(___SIZE_TS, count) > (dst_cap_bytes / elem_bytes) - ___CAST(___SIZE_TS, dst_start) ||
      ___CAST(___SIZE_TS, src_idx) > max_pay / elem_bytes ||
      ___CAST(___SIZE_TS, count) > (max_pay / elem_bytes) - ___CAST(___SIZE_TS, src_idx))
    return ___FAL;

  dst_off = ___CAST(___SIZE_TS, dst_start) * elem_bytes;
  src_off = ___CAST(___SIZE_TS, src_idx) * elem_bytes;
  copy_bytes = ___CAST(___SIZE_TS, count) * elem_bytes;

  if (!zero_gc_shm_try_pin (v))
    return ___FAL;

  slot = zero_gc_shm_slab_slot_at (v, idx);
  if (___AW_LOAD_ACQUIRE(&slot->refcnt_) <= 0 ||
      (___CAST(___U32, ___AW_LOAD_ACQUIRE(&slot->gen_)) & 0xFFFFFFU) != gen)
    {
      zero_gc_shm_unpin (v);
      return ___FAL;
    }

  if (copy_bytes > 0)
    memcpy (___CAST(unsigned char*, ___BODY_AS(dst_vec, ___tSUBTYPED)) + dst_off,
            ___CAST(const unsigned char*, slot) + ___ZERO_GC_SHM_SLAB_SLOT_HDR + src_off,
            ___CAST(size_t, copy_bytes));
  zero_gc_shm_unpin (v);
  return ___FIX(count);
}

#define ___ZERO_GC_SHM_SPAN_MAGIC          ___CAST(___U64, 0x5A47435350414E31ULL)
#define ___ZERO_GC_SHM_SPAN_KIND_UNBOUND   ___CAST(___U32, 0U)
#define ___ZERO_GC_SHM_SPAN_KIND_SLAB      ___CAST(___U32, 1U)
#define ___ZERO_GC_SHM_SPAN_KIND_RING_PROD ___CAST(___U32, 2U)
#define ___ZERO_GC_SHM_SPAN_KIND_RING_CONS ___CAST(___U32, 3U)

typedef struct ___zero_gc_shm_span_struct
  {
    ___U64 span_magic_;
    ___zero_gc_shm_view_struct *view_ptr_;
    ___UWORD handle_;
    ___SIZE_TS elem_off_;
    ___SIZE_TS count_;
    ___U32 span_kind_;
    ___U32 reserved_;
  } ___zero_gc_shm_span_struct;

/* Validate a leaf immovable (___STILL ___sU16VECTOR) SHM span descriptor. */
static ___zero_gc_shm_span_struct *zero_gc_shm_span_from_obj
   ___P((___SCMOBJ span_obj),
        (span_obj)
___SCMOBJ span_obj;)
{
  ___WORD head;
  ___zero_gc_shm_span_struct *sp;

  if (!___MEM_ALLOCATED(span_obj) || !___SUBTYPEDP(span_obj))
    return NULL;

  head = ___SUBTYPED_HEADER(span_obj);
  if (___HD_TYP(head) != ___STILL ||
      ___HD_SUBTYPE(head) != ___sU16VECTOR ||
      ___HD_BYTES(head) < ___CAST(___SIZE_TS, sizeof (___zero_gc_shm_span_struct)))
    return NULL;

  sp = ___CAST(___zero_gc_shm_span_struct*, ___BODY_AS(span_obj, ___tSUBTYPED));
  if (sp->span_magic_ != ___ZERO_GC_SHM_SPAN_MAGIC)
    return NULL;

  return sp;
}

/* Allocate a reusable leaf immovable (___STILL ___sU16VECTOR) SHM span
 * descriptor once outside the hot loop (admitted directly by Zero-GC Enclaves
 * with zero GC pointer scanning and zero subtype collision with typed slices). */
___EXP_FUNC(___SCMOBJ,___zero_gc_shm_slab_make_span)
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___SCMOBJ obj =
    ___alloc_scmobj (___ps, ___sU16VECTOR, sizeof (___zero_gc_shm_span_struct));
  ___zero_gc_shm_span_struct *sp;

  if (___FIXNUMP(obj))
    return ___FAL;

  sp = ___CAST(___zero_gc_shm_span_struct*, ___BODY_AS(obj, ___tSUBTYPED));
  sp->span_magic_ = ___ZERO_GC_SHM_SPAN_MAGIC;
  sp->view_ptr_ = NULL;
  sp->handle_ = 0U;
  sp->elem_off_ = 0U;
  sp->count_ = 0U;
  sp->span_kind_ = ___ZERO_GC_SHM_SPAN_KIND_UNBOUND;
  sp->reserved_ = 0U;
  ___still_obj_refcount_dec (obj);
  return obj;
}

/* Rebind a pre-allocated SHM slab span descriptor in-place with ZERO heap allocation. */
___EXP_FUNC(___SCMOBJ,___zero_gc_shm_slab_span_bind)
   ___P((___processor_state ___ps,
         ___SCMOBJ span_obj,
         ___SCMOBJ view_obj,
         ___SCMOBJ handle_obj,
         ___SCMOBJ elem_off_obj,
         ___SCMOBJ count_obj),
        (___ps,
         span_obj,
         view_obj,
         handle_obj,
         elem_off_obj,
         count_obj)
___processor_state ___ps;
___SCMOBJ span_obj;
___SCMOBJ view_obj;
___SCMOBJ handle_obj;
___SCMOBJ elem_off_obj;
___SCMOBJ count_obj;)
{
  ___zero_gc_shm_span_struct *sp;
  ___zero_gc_shm_view_struct *v;

  (void)___ps;

  if (!___FIXNUMP(handle_obj) || ___INT(handle_obj) < 0 ||
      !___FIXNUMP(elem_off_obj) || ___INT(elem_off_obj) < 0 ||
      !___FIXNUMP(count_obj) || ___INT(count_obj) < 0)
    return ___FAL;

  sp = zero_gc_shm_span_from_obj (span_obj);
  if (sp == NULL ||
      sp->span_kind_ == ___ZERO_GC_SHM_SPAN_KIND_RING_PROD ||
      sp->span_kind_ == ___ZERO_GC_SHM_SPAN_KIND_RING_CONS)
    return ___FAL;

  v = zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_SLAB_VIEW_MAGIC);
  if (v == NULL)
    return ___FAL;

  sp->view_ptr_ = v;
  sp->handle_ = ___CAST(___UWORD, ___INT(handle_obj));
  sp->elem_off_ = ___CAST(___SIZE_TS, ___INT(elem_off_obj));
  sp->count_ = ___CAST(___SIZE_TS, ___INT(count_obj));
  sp->span_kind_ = ___ZERO_GC_SHM_SPAN_KIND_SLAB;
  return ___TRU;
}

/* Zero-copy SPSC SHM ring producer reserve: pins view custody and binds `span_obj`
 * directly to the next writable slot payload until `commit_span` (ZERO memcpy/alloc). */
___EXP_FUNC(___SCMOBJ,___zero_gc_shm_ring_reserve_span)
   ___P((___processor_state ___ps,
         ___SCMOBJ span_obj,
         ___SCMOBJ view_obj,
         ___SCMOBJ elem_off_obj,
         ___SCMOBJ count_obj),
        (___ps,
         span_obj,
         view_obj,
         elem_off_obj,
         count_obj)
___processor_state ___ps;
___SCMOBJ span_obj;
___SCMOBJ view_obj;
___SCMOBJ elem_off_obj;
___SCMOBJ count_obj;)
{
  ___zero_gc_shm_span_struct *sp;
  ___zero_gc_shm_view_struct *v;
  ___zero_gc_shm_ring_hdr_struct *hdr;
  ___UWORD t;
  ___UWORD h;

  (void)___ps;

  if (!___FIXNUMP(elem_off_obj) || ___INT(elem_off_obj) < 0 ||
      !___FIXNUMP(count_obj) || ___INT(count_obj) < 0)
    return ___FAL;

  sp = zero_gc_shm_span_from_obj (span_obj);
  if (sp == NULL ||
      sp->span_kind_ == ___ZERO_GC_SHM_SPAN_KIND_RING_PROD ||
      sp->span_kind_ == ___ZERO_GC_SHM_SPAN_KIND_RING_CONS)
    return ___FAL;

  v = zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_VIEW_MAGIC);
  if (v == NULL)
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

  sp->view_ptr_ = v;
  sp->handle_ = t;
  sp->elem_off_ = ___CAST(___SIZE_TS, ___INT(elem_off_obj));
  sp->count_ = ___CAST(___SIZE_TS, ___INT(count_obj));
  sp->span_kind_ = ___ZERO_GC_SHM_SPAN_KIND_RING_PROD;
  return ___TRU;
}

/* Commit (payload_bytes >= 0) or abort (payload_bytes < 0) a reserved SHM ring
 * producer span and release its custody pin. */
___EXP_FUNC(___SCMOBJ,___zero_gc_shm_ring_commit_span)
   ___P((___processor_state ___ps,
         ___SCMOBJ span_obj,
         ___SCMOBJ view_obj,
         ___SCMOBJ payload_bytes_obj),
        (___ps,
         span_obj,
         view_obj,
         payload_bytes_obj)
___processor_state ___ps;
___SCMOBJ span_obj;
___SCMOBJ view_obj;
___SCMOBJ payload_bytes_obj;)
{
  ___zero_gc_shm_span_struct *sp;
  ___zero_gc_shm_view_struct *v;
  ___WORD pay_w;

  (void)___ps;

  if (!___FIXNUMP(payload_bytes_obj))
    return ___FAL;

  sp = zero_gc_shm_span_from_obj (span_obj);
  v = zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_VIEW_MAGIC);
  if (sp == NULL || v == NULL ||
      sp->span_kind_ != ___ZERO_GC_SHM_SPAN_KIND_RING_PROD ||
      sp->view_ptr_ != v)
    return ___FAL;

  pay_w = ___INT(payload_bytes_obj);
  if (pay_w >= 0)
    {
      ___SIZE_TS pay_len = ___CAST(___SIZE_TS, pay_w);
      ___zero_gc_shm_ring_hdr_struct *hdr;
      unsigned char *slot;

      if (pay_len > ___CAST(___SIZE_TS, v->slot_stride_ - 8U))
        return ___FAL;

      hdr = ___CAST(___zero_gc_shm_ring_hdr_struct*, v->base_addr_);
      slot = ___CAST(unsigned char*, v->base_addr_ + ___ZERO_GC_SHM_HDR_BYTES) +
             ___CAST(___SIZE_TS, sp->handle_ & v->slot_mask_) *
             ___CAST(___SIZE_TS, v->slot_stride_);
      *___CAST(___U64*, slot) = ___CAST(___U64, pay_len);
      ___AW_STORE_RELEASE(&hdr->line1.p.tail_, ___CAST(___WORD, sp->handle_ + 1U));
    }

  sp->span_kind_ = ___ZERO_GC_SHM_SPAN_KIND_UNBOUND;
  sp->view_ptr_ = NULL;
  sp->handle_ = 0U;
  sp->elem_off_ = 0U;
  sp->count_ = 0U;
  ___conc_full_fence ();
  zero_gc_shm_unpin (v);
  return ___TRU;
}

/* Zero-copy SPSC SHM ring consumer peek: pins view custody and binds `span_obj`
 * directly to the head slot payload until `release_span` (returns payload bytes,
 * #f if empty, or -1 if detached). */
___EXP_FUNC(___SCMOBJ,___zero_gc_shm_ring_peek_span)
   ___P((___processor_state ___ps,
         ___SCMOBJ span_obj,
         ___SCMOBJ view_obj,
         ___SCMOBJ elem_bytes_obj),
        (___ps,
         span_obj,
         view_obj,
         elem_bytes_obj)
___processor_state ___ps;
___SCMOBJ span_obj;
___SCMOBJ view_obj;
___SCMOBJ elem_bytes_obj;)
{
  ___zero_gc_shm_span_struct *sp;
  ___zero_gc_shm_view_struct *v;
  ___zero_gc_shm_ring_hdr_struct *hdr;
  ___SIZE_TS elem_bytes;
  ___UWORD h;
  ___UWORD t;
  unsigned char *slot;
  ___U64 payload_len;

  (void)___ps;

  if (!___FIXNUMP(elem_bytes_obj))
    return ___FAL;

  elem_bytes = ___CAST(___SIZE_TS, ___INT(elem_bytes_obj));
  if (elem_bytes != 1U && elem_bytes != 4U && elem_bytes != 8U)
    return ___FAL;

  sp = zero_gc_shm_span_from_obj (span_obj);
  if (sp == NULL ||
      sp->span_kind_ == ___ZERO_GC_SHM_SPAN_KIND_RING_PROD ||
      sp->span_kind_ == ___ZERO_GC_SHM_SPAN_KIND_RING_CONS)
    return ___FAL;

  v = zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_VIEW_MAGIC);
  if (v == NULL)
    return ___FAL;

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
  if (payload_len > ___CAST(___U64, v->slot_stride_ - 8U))
    {
      zero_gc_shm_unpin (v);
      return ___FAL;
    }

  sp->view_ptr_ = v;
  sp->handle_ = h;
  sp->elem_off_ = 0U;
  sp->count_ = ___CAST(___SIZE_TS, payload_len) / elem_bytes;
  sp->span_kind_ = ___ZERO_GC_SHM_SPAN_KIND_RING_CONS;
  return ___FIX(___CAST(___WORD, payload_len));
}

/* Release a peeked SHM ring consumer span: advances consumer head with Release
 * semantics and releases the custody pin. */
___EXP_FUNC(___SCMOBJ,___zero_gc_shm_ring_release_span)
   ___P((___processor_state ___ps,
         ___SCMOBJ span_obj,
         ___SCMOBJ view_obj),
        (___ps,
         span_obj,
         view_obj)
___processor_state ___ps;
___SCMOBJ span_obj;
___SCMOBJ view_obj;)
{
  ___zero_gc_shm_span_struct *sp;
  ___zero_gc_shm_view_struct *v;
  ___zero_gc_shm_ring_hdr_struct *hdr;

  (void)___ps;

  sp = zero_gc_shm_span_from_obj (span_obj);
  v = zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_VIEW_MAGIC);
  if (sp == NULL || v == NULL ||
      sp->span_kind_ != ___ZERO_GC_SHM_SPAN_KIND_RING_CONS ||
      sp->view_ptr_ != v)
    return ___FAL;

  hdr = ___CAST(___zero_gc_shm_ring_hdr_struct*, v->base_addr_);
  ___AW_STORE_RELEASE(&hdr->line2.c.head_, ___CAST(___WORD, sp->handle_ + 1U));
  sp->span_kind_ = ___ZERO_GC_SHM_SPAN_KIND_UNBOUND;
  sp->view_ptr_ = NULL;
  sp->handle_ = 0U;
  sp->elem_off_ = 0U;
  sp->count_ = 0U;
  ___conc_full_fence ();
  zero_gc_shm_unpin (v);
  return ___TRU;
}

/* Pin an external SHM slab or ring view and return a direct aligned pointer into
 * the mmap'd slot payload (ZERO memcpy, ZERO heap allocation). Caller MUST pair
 * every non-NULL return with ___zero_gc_shm_slab_unborrow_span(*out_token). */
___EXP_FUNC(void*,___zero_gc_shm_slab_borrow_span)
   ___P((___SCMOBJ span_obj,
         ___SIZE_TS elem_bytes,
         ___SIZE_TS *out_len,
         void **out_token),
        (span_obj,
         elem_bytes,
         out_len,
         out_token)
___SCMOBJ span_obj;
___SIZE_TS elem_bytes;
___SIZE_TS *out_len;
void **out_token;)
{
  ___zero_gc_shm_span_struct *sp;
  ___zero_gc_shm_view_struct *v;
  ___SIZE_TS elem_off;
  ___SIZE_TS count;
  ___SIZE_TS max_pay;
  ___SIZE_TS max_elems;
  unsigned char *ptr;

  *out_len = 0;
  *out_token = NULL;

  if (elem_bytes != 1u && elem_bytes != 4u && elem_bytes != 8u)
    return NULL;

  sp = zero_gc_shm_span_from_obj (span_obj);
  if (sp == NULL || sp->view_ptr_ == NULL)
    return NULL;

  v = sp->view_ptr_;
  elem_off = sp->elem_off_;
  count = sp->count_;

  if (sp->span_kind_ == ___ZERO_GC_SHM_SPAN_KIND_SLAB)
    {
      ___UWORD h;
      ___U32 idx;
      ___U32 gen;
      ___zero_gc_shm_slab_slot_struct *slot;

      if (v->view_magic_ != ___ZERO_GC_SHM_SLAB_VIEW_MAGIC)
        return NULL;

      h = sp->handle_;
      idx = ___CAST(___U32, h >> 24);
      gen = ___CAST(___U32, h & 0xFFFFFFU);
      max_pay = ___CAST(___SIZE_TS, v->slot_stride_) - ___ZERO_GC_SHM_SLAB_SLOT_HDR;
      max_elems = max_pay / elem_bytes;

      if (idx >= v->slot_count_ ||
          elem_off > max_elems ||
          count > max_elems - elem_off)
        return NULL;

      if (!zero_gc_shm_try_pin (v))
        return NULL;

      slot = zero_gc_shm_slab_slot_at (v, idx);
      if (___AW_LOAD_ACQUIRE(&slot->refcnt_) <= 0 ||
          (___CAST(___U32, ___AW_LOAD_ACQUIRE(&slot->gen_)) & 0xFFFFFFU) != gen)
        {
          zero_gc_shm_unpin (v);
          return NULL;
        }

      ptr = ___CAST(unsigned char*, slot) + ___ZERO_GC_SHM_SLAB_SLOT_HDR + (elem_off * elem_bytes);
      if ((___CAST(___UWORD, ptr) & (elem_bytes - 1u)) != 0u)
        {
          zero_gc_shm_unpin (v);
          return NULL;
        }

      *out_len = count;
      *out_token = ___CAST(void*, v);
      return ___CAST(void*, ptr);
    }

  if (sp->span_kind_ == ___ZERO_GC_SHM_SPAN_KIND_RING_PROD ||
      sp->span_kind_ == ___ZERO_GC_SHM_SPAN_KIND_RING_CONS)
    {
      unsigned char *slot;

      if (v->view_magic_ != ___ZERO_GC_SHM_VIEW_MAGIC || v->slot_stride_ < 8U)
        return NULL;

      max_pay = ___CAST(___SIZE_TS, v->slot_stride_) - 8U;
      max_elems = max_pay / elem_bytes;

      if (elem_off > max_elems || count > max_elems - elem_off)
        return NULL;

      if (!zero_gc_shm_try_pin (v))
        return NULL;

      slot = ___CAST(unsigned char*, v->base_addr_ + ___ZERO_GC_SHM_HDR_BYTES) +
             ___CAST(___SIZE_TS, sp->handle_ & v->slot_mask_) *
             ___CAST(___SIZE_TS, v->slot_stride_);
      ptr = slot + 8U + (elem_off * elem_bytes);
      if ((___CAST(___UWORD, ptr) & (elem_bytes - 1u)) != 0u)
        {
          zero_gc_shm_unpin (v);
          return NULL;
        }

      *out_len = count;
      *out_token = ___CAST(void*, v);
      return ___CAST(void*, ptr);
    }

  return NULL;
}

___EXP_FUNC(void,___zero_gc_shm_slab_unborrow_span)
   ___P((void *token),
        (token)
void *token;)
{
  if (token != NULL)
    {
      ___conc_full_fence ();
      zero_gc_shm_unpin (___CAST(___zero_gc_shm_view_struct*, token));
    }
}


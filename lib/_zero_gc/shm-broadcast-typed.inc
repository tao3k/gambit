/* =========================================================================
 * External SHM SPMC Seqlock Broadcast Typed Direct Accessors
 * (f64 / f32 / s64 / u64) — zero u8vector bounce-copying for 1-to-N fanout.
 * ========================================================================= */

static inline void zgc_shm_bcast_store_u64_relaxed (___U64 *p, ___U64 v)
{
#if defined(__GNUC__) || defined(__clang__)
  __atomic_store_n (p, v, __ATOMIC_RELAXED);
#else
  *___CAST(___VOLATILE ___U64*, p) = v;
#endif
}

static inline ___U64 zgc_shm_bcast_load_u64_relaxed (const ___U64 *p)
{
#if defined(__GNUC__) || defined(__clang__)
  return __atomic_load_n (p, __ATOMIC_RELAXED);
#else
  return *___CAST(const ___VOLATILE ___U64*, p);
#endif
}

static inline void zgc_shm_bcast_store_u32_relaxed (___U32 *p, ___U32 v)
{
#if defined(__GNUC__) || defined(__clang__)
  __atomic_store_n (p, v, __ATOMIC_RELAXED);
#else
  *___CAST(___VOLATILE ___U32*, p) = v;
#endif
}

static inline ___U32 zgc_shm_bcast_load_u32_relaxed (const ___U32 *p)
{
#if defined(__GNUC__) || defined(__clang__)
  return __atomic_load_n (p, __ATOMIC_RELAXED);
#else
  return *___CAST(const ___VOLATILE ___U32*, p);
#endif
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_broadcast_publish_words)
   ___P((___SCMOBJ view_obj,
         ___SCMOBJ src_vec,
         ___SCMOBJ elem_count_obj,
         int expected_subtype),
        (view_obj,
         src_vec,
         elem_count_obj,
         expected_subtype)
___SCMOBJ view_obj;
___SCMOBJ src_vec;
___SCMOBJ elem_count_obj;
int expected_subtype;)
{
  ___zero_gc_shm_view_struct *v =
    zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_BCAST_VIEW_MAGIC);
  ___SIZE_TS elem_bytes = zero_gc_shm_slab_elem_bytes (expected_subtype);
  ___zero_gc_shm_bcast_hdr_struct *hdr;
  ___zero_gc_shm_bcast_slot_struct *slot;
  ___WORD req_elems;
  ___SIZE_TS req_bytes;
  ___SIZE_TS src_cap;
  ___SIZE_TS max_payload;
  ___UWORD seq;
  ___U32 idx;
  ___WORD cur_ver;

  if (v == NULL || elem_bytes == 0 ||
      !___MEM_ALLOCATED(src_vec) || !___FIXNUMP(elem_count_obj))
    return ___FAL;
  if (___HD_SUBTYPE(___BODY_AS(src_vec, ___tSUBTYPED)[-1]) != expected_subtype)
    return ___FAL;

  req_elems = ___INT(elem_count_obj);
  if (req_elems < 0)
    return ___FAL;

  src_cap = ___HD_BYTES(___BODY_AS(src_vec, ___tSUBTYPED)[-1]);
  max_payload = ___CAST(___SIZE_TS, v->slot_stride_) - ___ZERO_GC_SHM_BCAST_SLOT_HDR;
  if (___CAST(___SIZE_TS, req_elems) > src_cap / elem_bytes ||
      ___CAST(___SIZE_TS, req_elems) > max_payload / elem_bytes)
    return ___FAL;

  req_bytes = ___CAST(___SIZE_TS, req_elems) * elem_bytes;

  if (!zero_gc_shm_try_pin (v))
    return ___FAL;

  hdr = ___CAST(___zero_gc_shm_bcast_hdr_struct*, v->base_addr_);
  seq = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&hdr->line1.w.write_seq_));
  idx = ___CAST(___U32, seq) & v->slot_mask_;
  slot = ___CAST(___zero_gc_shm_bcast_slot_struct*,
                 v->base_addr_ + ___ZERO_GC_SHM_BS_HDR_BYTES +
                 ___CAST(___UWORD, idx) * ___CAST(___UWORD, v->slot_stride_));

  /* Seqlock: odd mark -> fence -> relaxed atomic payload -> release even commit -> write_seq. */
  cur_ver = ___AW_LOAD_RELAXED(&slot->ver_);
  ___AW_STORE_RELEASE(&slot->ver_, cur_ver + 1);
  ___conc_full_fence ();
  zgc_shm_bcast_store_u64_relaxed (&slot->len_, ___CAST(___U64, req_bytes));
  if (req_elems > 0)
    {
      unsigned char *dst_p = ___CAST(unsigned char*, slot) + ___ZERO_GC_SHM_BCAST_SLOT_HDR;
      const unsigned char *src_p = ___CAST(const unsigned char*, ___BODY_AS(src_vec, ___tSUBTYPED));
      ___SIZE_TS i;
      if (elem_bytes == 8)
        {
          ___U64 *dp = ___CAST(___U64*, dst_p);
          const ___U64 *sp = ___CAST(const ___U64*, src_p);
          for (i = 0; i < ___CAST(___SIZE_TS, req_elems); i++)
            zgc_shm_bcast_store_u64_relaxed (&dp[i], sp[i]);
        }
      else
        {
          ___U32 *dp = ___CAST(___U32*, dst_p);
          const ___U32 *sp = ___CAST(const ___U32*, src_p);
          for (i = 0; i < ___CAST(___SIZE_TS, req_elems); i++)
            zgc_shm_bcast_store_u32_relaxed (&dp[i], sp[i]);
        }
    }
  ___AW_STORE_RELEASE(&slot->ver_, cur_ver + 2);
  ___AW_STORE_RELEASE(&hdr->line1.w.write_seq_, ___CAST(___WORD, seq + 1U));

  zero_gc_shm_unpin (v);
  return ___FIX(___CAST(___WORD, seq + 1U));
}

___EXP_FUNC(___SCMOBJ,___zero_gc_shm_broadcast_try_read_words)
   ___P((___SCMOBJ view_obj,
         ___SCMOBJ cursor_obj,
         ___SCMOBJ dst_vec,
         int expected_subtype),
        (view_obj,
         cursor_obj,
         dst_vec,
         expected_subtype)
___SCMOBJ view_obj;
___SCMOBJ cursor_obj;
___SCMOBJ dst_vec;
int expected_subtype;)
{
  ___zero_gc_shm_view_struct *v =
    zero_gc_shm_view_from_obj_kind (view_obj, ___ZERO_GC_SHM_BCAST_VIEW_MAGIC);
  ___SIZE_TS elem_bytes = zero_gc_shm_slab_elem_bytes (expected_subtype);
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

  if (v == NULL || elem_bytes == 0 ||
      !___FIXNUMP(cursor_obj) || !___MEM_ALLOCATED(dst_vec))
    return ___FAL;
  if (___HD_SUBTYPE(___BODY_AS(dst_vec, ___tSUBTYPED)[-1]) != expected_subtype)
    return ___FAL;
  if (___INT(cursor_obj) < 0)
    return ___FAL;

  cur_seq = ___CAST(___UWORD, ___INT(cursor_obj));
  dst_cap = ___HD_BYTES(___BODY_AS(dst_vec, ___tSUBTYPED)[-1]);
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
  pay_len = zgc_shm_bcast_load_u64_relaxed (&slot->len_);
  if (pay_len > ___CAST(___U64, max_payload) ||
      pay_len > ___CAST(___U64, dst_cap) ||
      (pay_len % ___CAST(___U64, elem_bytes)) != 0ULL)
    {
      zero_gc_shm_unpin (v);
      return ___FIX(-1);
    }
  if (pay_len > 0ULL)
    {
      ___SIZE_TS n_elems = ___CAST(___SIZE_TS, pay_len / ___CAST(___U64, elem_bytes));
      unsigned char *dst_p = ___CAST(unsigned char*, ___BODY_AS(dst_vec, ___tSUBTYPED));
      const unsigned char *src_p = ___CAST(const unsigned char*, slot) + ___ZERO_GC_SHM_BCAST_SLOT_HDR;
      ___SIZE_TS i;
      if (elem_bytes == 8)
        {
          ___U64 *dp = ___CAST(___U64*, dst_p);
          const ___U64 *sp = ___CAST(const ___U64*, src_p);
          for (i = 0; i < n_elems; i++)
            dp[i] = zgc_shm_bcast_load_u64_relaxed (&sp[i]);
        }
      else
        {
          ___U32 *dp = ___CAST(___U32*, dst_p);
          const ___U32 *sp = ___CAST(const ___U32*, src_p);
          for (i = 0; i < n_elems; i++)
            dp[i] = zgc_shm_bcast_load_u32_relaxed (&sp[i]);
        }
    }
  ___conc_full_fence ();
  v2 = ___AW_LOAD_ACQUIRE(&slot->ver_);
  zero_gc_shm_unpin (v);

  if (v1 != v2)
    return ___FIX(-1); /* overwritten during copy -> caller retries/skips */
  return ___FIX(___CAST(___WORD, pay_len / ___CAST(___U64, elem_bytes)));
}

/*---------------------------------------------------------------------------*/

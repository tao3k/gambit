/*---------------------------------------------------------------------------*/

/*
 * Lock-Free Zero-GC Off-Heap Slab Payload I/O Accessors (`zero-gc-slab-io`).
 *
 * Provides validated generation-checked payload-length metadata, zero-copy
 * scalar `u8`/`fixnum` accessors, and `___PERM`-guarded bulk `u8`/`s64`/`f64`
 * transfers on slots managed by `lib/_zero_gc/slab.inc`.
 */

___EXP_FUNC(___SCMOBJ,___zero_gc_slab_payload_len)
   ___P((___SCMOBJ slab,
         ___SCMOBJ handle_obj),
        (slab,
         handle_obj)
___SCMOBJ slab;
___SCMOBJ handle_obj;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___zero_gc_slab_slot_hdr_struct *slot;

  if (hdr == NULL)
    return ___FAL;

  slot = zero_gc_slab_check_handle (hdr, handle_obj, NULL, NULL);
  if (slot == NULL)
    return ___FAL;

  return ___FIX(___AW_LOAD_ACQUIRE(&slot->meta.s.payload_len_));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_set_payload_len)
   ___P((___SCMOBJ slab,
         ___SCMOBJ handle_obj,
         ___SCMOBJ len_obj),
        (slab,
         handle_obj,
         len_obj)
___SCMOBJ slab;
___SCMOBJ handle_obj;
___SCMOBJ len_obj;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___zero_gc_slab_slot_hdr_struct *slot;
  ___WORD len_w;

  if (hdr == NULL || !___FIXNUMP(len_obj))
    return ___FAL;

  len_w = ___INT(len_obj);
  if (len_w < 0 || ___CAST(___UWORD, len_w) > hdr->line0.m.slot_bytes)
    return ___FAL;

  slot = zero_gc_slab_check_handle (hdr, handle_obj, NULL, NULL);
  if (slot == NULL)
    return ___FAL;

  ___AW_STORE_RELEASE(&slot->meta.s.payload_len_, len_w);
  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_u8_ref)
   ___P((___SCMOBJ slab,
         ___SCMOBJ handle_obj,
         ___SCMOBJ byte_idx_obj),
        (slab,
         handle_obj,
         byte_idx_obj)
___SCMOBJ slab;
___SCMOBJ handle_obj;
___SCMOBJ byte_idx_obj;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___zero_gc_slab_slot_hdr_struct *slot;
  ___WORD idx_w;

  if (hdr == NULL || !___FIXNUMP(byte_idx_obj))
    return ___FAL;

  idx_w = ___INT(byte_idx_obj);
  if (idx_w < 0 || ___CAST(___UWORD, idx_w) >= hdr->line0.m.slot_bytes)
    return ___FAL;

  slot = zero_gc_slab_check_handle (hdr, handle_obj, NULL, NULL);
  if (slot == NULL)
    return ___FAL;

  return ___FIX(zero_gc_slab_payload_at (slot)[___CAST(___UWORD, idx_w)]);
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_u8_set)
   ___P((___SCMOBJ slab,
         ___SCMOBJ handle_obj,
         ___SCMOBJ byte_idx_obj,
         ___SCMOBJ val_obj),
        (slab,
         handle_obj,
         byte_idx_obj,
         val_obj)
___SCMOBJ slab;
___SCMOBJ handle_obj;
___SCMOBJ byte_idx_obj;
___SCMOBJ val_obj;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___zero_gc_slab_slot_hdr_struct *slot;
  ___WORD idx_w;
  ___WORD val_w;

  if (hdr == NULL || !___FIXNUMP(byte_idx_obj) || !___FIXNUMP(val_obj))
    return ___FAL;

  idx_w = ___INT(byte_idx_obj);
  val_w = ___INT(val_obj);
  if (idx_w < 0 || ___CAST(___UWORD, idx_w) >= hdr->line0.m.slot_bytes ||
      val_w < 0 || val_w > 255)
    return ___FAL;

  slot = zero_gc_slab_check_handle (hdr, handle_obj, NULL, NULL);
  if (slot == NULL)
    return ___FAL;

  zero_gc_slab_payload_at (slot)[___CAST(___UWORD, idx_w)] = ___CAST(unsigned char, val_w);
  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_fixnum_ref)
   ___P((___SCMOBJ slab,
         ___SCMOBJ handle_obj,
         ___SCMOBJ word_idx_obj),
        (slab,
         handle_obj,
         word_idx_obj)
___SCMOBJ slab;
___SCMOBJ handle_obj;
___SCMOBJ word_idx_obj;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___zero_gc_slab_slot_hdr_struct *slot;
  ___WORD widx;
  ___UWORD byte_off;
  ___S64 raw_val;

  if (hdr == NULL || !___FIXNUMP(word_idx_obj))
    return ___FAL;

  widx = ___INT(word_idx_obj);
  if (widx < 0 ||
      ___CAST(___UWORD, widx) >= (hdr->line0.m.slot_bytes / sizeof(___S64)))
    return ___FAL;

  byte_off = ___CAST(___UWORD, widx) * sizeof(___S64);

  slot = zero_gc_slab_check_handle (hdr, handle_obj, NULL, NULL);
  if (slot == NULL)
    return ___FAL;

  memcpy (&raw_val, zero_gc_slab_payload_at (slot) + byte_off, sizeof(___S64));
  return ___FIX(___CAST(___WORD, raw_val));
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_fixnum_set)
   ___P((___SCMOBJ slab,
         ___SCMOBJ handle_obj,
         ___SCMOBJ word_idx_obj,
         ___SCMOBJ val_obj),
        (slab,
         handle_obj,
         word_idx_obj,
         val_obj)
___SCMOBJ slab;
___SCMOBJ handle_obj;
___SCMOBJ word_idx_obj;
___SCMOBJ val_obj;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___zero_gc_slab_slot_hdr_struct *slot;
  ___WORD widx;
  ___UWORD byte_off;
  ___S64 raw_val;

  if (hdr == NULL || !___FIXNUMP(word_idx_obj) || !___FIXNUMP(val_obj))
    return ___FAL;

  widx = ___INT(word_idx_obj);
  if (widx < 0 ||
      ___CAST(___UWORD, widx) >= (hdr->line0.m.slot_bytes / sizeof(___S64)))
    return ___FAL;

  byte_off = ___CAST(___UWORD, widx) * sizeof(___S64);

  slot = zero_gc_slab_check_handle (hdr, handle_obj, NULL, NULL);
  if (slot == NULL)
    return ___FAL;

  raw_val = ___CAST(___S64, ___INT(val_obj));
  memcpy (zero_gc_slab_payload_at (slot) + byte_off, &raw_val, sizeof(___S64));
  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_write_u8)
   ___P((___SCMOBJ slab,
         ___SCMOBJ handle_obj,
         ___SCMOBJ src_u8,
         ___SCMOBJ src_start_obj,
         ___SCMOBJ len_obj,
         ___SCMOBJ dst_off_obj),
        (slab,
         handle_obj,
         src_u8,
         src_start_obj,
         len_obj,
         dst_off_obj)
___SCMOBJ slab;
___SCMOBJ handle_obj;
___SCMOBJ src_u8;
___SCMOBJ src_start_obj;
___SCMOBJ len_obj;
___SCMOBJ dst_off_obj;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___zero_gc_slab_slot_hdr_struct *slot;
  ___WORD src_head;
  ___UWORD src_bytes;
  ___WORD sstart_w;
  ___WORD len_w;
  ___WORD doff_w;
  ___UWORD sstart;
  ___UWORD len;
  ___UWORD doff;

  if (hdr == NULL || !___MEM_ALLOCATED(src_u8) ||
      !___FIXNUMP(src_start_obj) || !___FIXNUMP(len_obj) || !___FIXNUMP(dst_off_obj))
    return ___FAL;

  src_head = ___BODY(src_u8)[-1];
  if (___HD_SUBTYPE(src_head) != ___sU8VECTOR)
    return ___FAL;

  sstart_w = ___INT(src_start_obj);
  len_w = ___INT(len_obj);
  doff_w = ___INT(dst_off_obj);
  if (sstart_w < 0 || len_w < 0 || doff_w < 0)
    return ___FAL;

  src_bytes = ___CAST(___UWORD, ___HD_BYTES(src_head));
  sstart = ___CAST(___UWORD, sstart_w);
  len = ___CAST(___UWORD, len_w);
  doff = ___CAST(___UWORD, doff_w);

  if (sstart > src_bytes || len > src_bytes - sstart ||
      doff > hdr->line0.m.slot_bytes || len > hdr->line0.m.slot_bytes - doff)
    return ___FAL;

  slot = zero_gc_slab_check_handle (hdr, handle_obj, NULL, NULL);
  if (slot == NULL)
    return ___FAL;

  if (len > 0u)
    memcpy (zero_gc_slab_payload_at (slot) + doff,
            ___CAST(const unsigned char*, ___BODY_AS(src_u8, ___tSUBTYPED)) + sstart,
            len);

  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_read_u8)
   ___P((___SCMOBJ slab,
         ___SCMOBJ handle_obj,
         ___SCMOBJ dst_u8,
         ___SCMOBJ dst_start_obj,
         ___SCMOBJ len_obj,
         ___SCMOBJ src_off_obj),
        (slab,
         handle_obj,
         dst_u8,
         dst_start_obj,
         len_obj,
         src_off_obj)
___SCMOBJ slab;
___SCMOBJ handle_obj;
___SCMOBJ dst_u8;
___SCMOBJ dst_start_obj;
___SCMOBJ len_obj;
___SCMOBJ src_off_obj;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___zero_gc_slab_slot_hdr_struct *slot;
  ___WORD dst_head;
  ___UWORD dst_bytes;
  ___WORD dstart_w;
  ___WORD len_w;
  ___WORD soff_w;
  ___UWORD dstart;
  ___UWORD len;
  ___UWORD soff;

  if (hdr == NULL || !___MEM_ALLOCATED(dst_u8) ||
      !___FIXNUMP(dst_start_obj) || !___FIXNUMP(len_obj) || !___FIXNUMP(src_off_obj))
    return ___FAL;

  dst_head = ___BODY(dst_u8)[-1];
  if (___HD_TYP(dst_head) == ___PERM || ___HD_SUBTYPE(dst_head) != ___sU8VECTOR)
    return ___FAL;

  dstart_w = ___INT(dst_start_obj);
  len_w = ___INT(len_obj);
  soff_w = ___INT(src_off_obj);
  if (dstart_w < 0 || len_w < 0 || soff_w < 0)
    return ___FAL;

  dst_bytes = ___CAST(___UWORD, ___HD_BYTES(dst_head));
  dstart = ___CAST(___UWORD, dstart_w);
  len = ___CAST(___UWORD, len_w);
  soff = ___CAST(___UWORD, soff_w);

  if (dstart > dst_bytes || len > dst_bytes - dstart ||
      soff > hdr->line0.m.slot_bytes || len > hdr->line0.m.slot_bytes - soff)
    return ___FAL;

  slot = zero_gc_slab_check_handle (hdr, handle_obj, NULL, NULL);
  if (slot == NULL)
    return ___FAL;

  if (len > 0u)
    memcpy (___CAST(unsigned char*, ___BODY_AS(dst_u8, ___tSUBTYPED)) + dstart,
            zero_gc_slab_payload_at (slot) + soff,
            len);

  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_write_words)
   ___P((___SCMOBJ slab,
         ___SCMOBJ handle_obj,
         ___SCMOBJ src_vec,
         ___SCMOBJ src_start_obj,
         ___SCMOBJ count_obj,
         ___SCMOBJ dst_idx_obj,
         int expected_subtype),
        (slab,
         handle_obj,
         src_vec,
         src_start_obj,
         count_obj,
         dst_idx_obj,
         expected_subtype)
___SCMOBJ slab;
___SCMOBJ handle_obj;
___SCMOBJ src_vec;
___SCMOBJ src_start_obj;
___SCMOBJ count_obj;
___SCMOBJ dst_idx_obj;
int expected_subtype;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___zero_gc_slab_slot_hdr_struct *slot;
  ___WORD src_head;
  ___UWORD src_elems;
  ___UWORD slot_elems;
  ___WORD sstart_w;
  ___WORD count_w;
  ___WORD didx_w;
  ___UWORD sstart;
  ___UWORD count;
  ___UWORD didx;

  if (hdr == NULL || !___MEM_ALLOCATED(src_vec) ||
      !___FIXNUMP(src_start_obj) || !___FIXNUMP(count_obj) || !___FIXNUMP(dst_idx_obj))
    return ___FAL;

  src_head = ___BODY(src_vec)[-1];
  if (___HD_SUBTYPE(src_head) != expected_subtype)
    return ___FAL;

  sstart_w = ___INT(src_start_obj);
  count_w = ___INT(count_obj);
  didx_w = ___INT(dst_idx_obj);
  if (sstart_w < 0 || count_w < 0 || didx_w < 0)
    return ___FAL;

  src_elems = ___CAST(___UWORD, ___HD_BYTES(src_head)) / sizeof(___S64);
  slot_elems = hdr->line0.m.slot_bytes / sizeof(___S64);
  sstart = ___CAST(___UWORD, sstart_w);
  count = ___CAST(___UWORD, count_w);
  didx = ___CAST(___UWORD, didx_w);

  if (sstart > src_elems || count > src_elems - sstart ||
      didx > slot_elems || count > slot_elems - didx)
    return ___FAL;

  slot = zero_gc_slab_check_handle (hdr, handle_obj, NULL, NULL);
  if (slot == NULL)
    return ___FAL;

  if (count > 0u)
    memcpy (zero_gc_slab_payload_at (slot) + (didx * sizeof(___S64)),
            ___CAST(const unsigned char*, ___BODY_AS(src_vec, ___tSUBTYPED)) + (sstart * sizeof(___S64)),
            count * sizeof(___S64));

  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_read_words)
   ___P((___SCMOBJ slab,
         ___SCMOBJ handle_obj,
         ___SCMOBJ dst_vec,
         ___SCMOBJ dst_start_obj,
         ___SCMOBJ count_obj,
         ___SCMOBJ src_idx_obj,
         int expected_subtype),
        (slab,
         handle_obj,
         dst_vec,
         dst_start_obj,
         count_obj,
         src_idx_obj,
         expected_subtype)
___SCMOBJ slab;
___SCMOBJ handle_obj;
___SCMOBJ dst_vec;
___SCMOBJ dst_start_obj;
___SCMOBJ count_obj;
___SCMOBJ src_idx_obj;
int expected_subtype;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___zero_gc_slab_slot_hdr_struct *slot;
  ___WORD dst_head;
  ___UWORD dst_elems;
  ___UWORD slot_elems;
  ___WORD dstart_w;
  ___WORD count_w;
  ___WORD sidx_w;
  ___UWORD dstart;
  ___UWORD count;
  ___UWORD sidx;

  if (hdr == NULL || !___MEM_ALLOCATED(dst_vec) ||
      !___FIXNUMP(dst_start_obj) || !___FIXNUMP(count_obj) || !___FIXNUMP(src_idx_obj))
    return ___FAL;

  dst_head = ___BODY(dst_vec)[-1];
  if (___HD_TYP(dst_head) == ___PERM || ___HD_SUBTYPE(dst_head) != expected_subtype)
    return ___FAL;

  dstart_w = ___INT(dst_start_obj);
  count_w = ___INT(count_obj);
  sidx_w = ___INT(src_idx_obj);
  if (dstart_w < 0 || count_w < 0 || sidx_w < 0)
    return ___FAL;

  dst_elems = ___CAST(___UWORD, ___HD_BYTES(dst_head)) / sizeof(___S64);
  slot_elems = hdr->line0.m.slot_bytes / sizeof(___S64);
  dstart = ___CAST(___UWORD, dstart_w);
  count = ___CAST(___UWORD, count_w);
  sidx = ___CAST(___UWORD, sidx_w);

  if (dstart > dst_elems || count > dst_elems - dstart ||
      sidx > slot_elems || count > slot_elems - sidx)
    return ___FAL;

  slot = zero_gc_slab_check_handle (hdr, handle_obj, NULL, NULL);
  if (slot == NULL)
    return ___FAL;

  if (count > 0u)
    memcpy (___CAST(unsigned char*, ___BODY_AS(dst_vec, ___tSUBTYPED)) + (dstart * sizeof(___S64)),
            zero_gc_slab_payload_at (slot) + (sidx * sizeof(___S64)),
            count * sizeof(___S64));

  return ___TRU;
}

/*---------------------------------------------------------------------------*/

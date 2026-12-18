/*---------------------------------------------------------------------------*/

/*
 * Lock-Free Zero-GC Off-Heap Slab / Shared Buffer Pool (`zero-gc-slab`).
 *
 * Enables true zero-copy multi-core and 1-to-N large-payload sharing across
 * `##with-zero-gc-region` enclaves and GC-managed threads:
 *   - Backed by an immovable leaf `___STILL` `___sU8VECTOR` (zero GC pointer
 *     scanning, natively refcount-pinned by `##with-zero-gc-region`).
 *   - Sharded per-core cache-line-isolated ABA-tagged lock-free Treiber
 *     freelists (`shards[0..shard_count-1]`, up to 16 isolated 64-byte lines):
 *     each core pops from its L1-local home shard (`zero_gc_home_proc_id_ & mask`)
 *     with lock-free cross-shard work-stealing on empty, and pushes reclaimed
 *     slots onto its own home shard with explicit `___conc_release_fence()`
 *     before freelist push CAS. Signed per-shard `in_use_delta_` counters
 *     eliminate global counter contention while preserving exact global sum.
 *   - Per-slot 64-byte metadata line (`state_ = (gen << REFCNT_BITS) | refcnt`,
 *     `next_free_`, `payload_len_`) isolated from the 64-byte-aligned payload
 *     bytes starting at offset 64, eliminating false sharing between subscriber
 *     atomic refcount releases and concurrent payload reads.
 *   - Generation-tagged fixnum handles (`(gen << 16) | slot_idx`): zero heap
 *     allocation / zero boxing; last releaser (`refcnt: 1 -> 0`) atomically
 *     bumps `gen` (skipping 0) STRICTLY BEFORE pushing the slot back to the
 *     calling core's home shard, guaranteeing fail-closed rejection of stale
 *     handles and double-frees.
 *
 * Formal Verification (`verification/gambit-smp-formal/modern-design/asymmetric-gc-handshake/`):
 *   - `zero_gc_slab_pool.qnt` + `zero_gc_slab_sharded.qnt` (ultra-aggressive overlay, 12/12 negative mutants killed)
 *   - `zero_gc_slab_pool_pso.c` + `zero_gc_slab_sharded_pso.c` (cbmc --mm pso, 3-thread, 14/14 negative mutants killed)
 *   - `ZeroGcSlabPoolRefinement.lean` + `ZeroGcSlabShardedRefinement.lean` (unbounded inductive + 8/8 BackwardSearch mutants)
 */

#define ___ZERO_GC_SLAB_MAGIC_HI       ___CAST(___U64, 0x474D4254534C4142ULL)
#define ___ZERO_GC_SLAB_LINE0_BYTES    128u
#define ___ZERO_GC_SLAB_SHARD_BYTES    128u
#define ___ZERO_GC_SLAB_MAX_SHARDS     16u
#define ___ZERO_GC_SLAB_SLOT_HDR_BYTES 64u

#define ___ZERO_GC_SLAB_IDX_BITS        16u
#define ___ZERO_GC_SLAB_IDX_MASK        ___CAST(___UWORD, 0xFFFFu)
#define ___ZERO_GC_SLAB_EMPTY_IDX       ___CAST(___UWORD, 0xFFFFu)
#define ___ZERO_GC_SLAB_MAX_SLOTS       ___CAST(___UWORD, 65535u)
#define ___ZERO_GC_SLAB_MAX_SLOT_BYTES  ___CAST(___UWORD, 16u * 1024u * 1024u)
#define ___ZERO_GC_SLAB_MAX_TOTAL_BYTES ___CAST(___UWORD, 256u * 1024u * 1024u)

#if ___WORD_WIDTH >= 64
#  define ___ZERO_GC_SLAB_REFCNT_BITS 24u
#  define ___ZERO_GC_SLAB_REFCNT_MASK ___CAST(___UWORD, 0xFFFFFFu)
#  define ___ZERO_GC_SLAB_GEN_MASK    ((___CAST(___UWORD, 1u) << 40u) - 1u)
#else
#  define ___ZERO_GC_SLAB_REFCNT_BITS 20u
#  define ___ZERO_GC_SLAB_REFCNT_MASK ___CAST(___UWORD, 0xFFFFFu)
#  define ___ZERO_GC_SLAB_GEN_MASK    ___CAST(___UWORD, 0xFFFu)
#endif


typedef struct ___zero_gc_slab_shard_struct
  {
    /* Isolated 128-byte cache line per freelist shard (eliminates false sharing on 64B & 128B CPUs). */
    union
      {
        struct
          {
            ___atomic_word_box free_head_;
            ___atomic_word_box in_use_delta_;
          } f;
        unsigned char pad[128];
      } line;
  } ___zero_gc_slab_shard_struct;


typedef struct ___zero_gc_slab_hdr_struct
  {
    /* Line 0 (bytes 0..127): immutable pool geometry. */
    union
      {
        struct
          {
            ___U64 magic;
            ___UWORD slot_count;
            ___UWORD slot_bytes;
            ___UWORD slot_stride;
            ___UWORD total_bytes;
            ___UWORD shard_count;
            ___UWORD hdr_bytes;
          } m;
        unsigned char pad[128];
      } line0;
  } ___zero_gc_slab_hdr_struct;


typedef struct ___zero_gc_slab_slot_hdr_struct
  {
    /* Isolated 64-byte slot metadata line (separate from payload at +64). */
    union
      {
        struct
          {
            ___atomic_word_box state_;
            ___atomic_word_box next_free_;
            ___atomic_word_box payload_len_;
          } s;
        unsigned char pad[64];
      } meta;
  } ___zero_gc_slab_slot_hdr_struct;


static ___UWORD zero_gc_slab_align64
   ___P((___UWORD n),
        (n)
___UWORD n;)
{
  return (n + 63u) & ~___CAST(___UWORD, 63u);
}


static ___UWORD zero_gc_slab_pack_state
   ___P((___UWORD gen,
         ___UWORD refcnt),
        (gen,
         refcnt)
___UWORD gen;
___UWORD refcnt;)
{
  return ((gen & ___ZERO_GC_SLAB_GEN_MASK) << ___ZERO_GC_SLAB_REFCNT_BITS) |
         (refcnt & ___ZERO_GC_SLAB_REFCNT_MASK);
}


static ___UWORD zero_gc_slab_next_gen
   ___P((___UWORD gen),
        (gen)
___UWORD gen;)
{
  ___UWORD next_g = (gen + 1u) & ___ZERO_GC_SLAB_GEN_MASK;
  if (next_g == 0u)
    next_g = 1u;
  return next_g;
}


static ___UWORD zero_gc_slab_pack_head
   ___P((___UWORD tag,
         ___UWORD idx),
        (tag,
         idx)
___UWORD tag;
___UWORD idx;)
{
  return (tag << ___ZERO_GC_SLAB_IDX_BITS) | (idx & ___ZERO_GC_SLAB_IDX_MASK);
}


static ___UWORD zero_gc_slab_pack_handle
   ___P((___UWORD gen,
         ___UWORD idx),
        (gen,
         idx)
___UWORD gen;
___UWORD idx;)
{
  return ((gen & ___ZERO_GC_SLAB_GEN_MASK) << ___ZERO_GC_SLAB_IDX_BITS) |
         (idx & ___ZERO_GC_SLAB_IDX_MASK);
}


static ___UWORD zero_gc_slab_choose_shards
   ___P((___UWORD slot_count),
        (slot_count)
___UWORD slot_count;)
{
  ___UWORD s = 1u;
  while ((s << 1u) <= ___ZERO_GC_SLAB_MAX_SHARDS && (s << 1u) <= slot_count)
    s <<= 1u;
  return s;
}


static ___zero_gc_slab_shard_struct *zero_gc_slab_shards
   ___P((___zero_gc_slab_hdr_struct *hdr),
        (hdr)
___zero_gc_slab_hdr_struct *hdr;)
{
  return ___CAST(___zero_gc_slab_shard_struct*,
                 ___CAST(unsigned char*, hdr) + ___ZERO_GC_SLAB_LINE0_BYTES);
}


static ___UWORD zero_gc_slab_home_shard
   ___P((___processor_state ___ps,
         ___UWORD shard_mask),
        (___ps,
         shard_mask)
___processor_state ___ps;
___UWORD shard_mask;)
{
  if (___ps == NULL)
    return 0u;
  return ___ps->zero_gc_home_proc_id_ & shard_mask;
}


static int zero_gc_slab_compute_layout
   ___P((___UWORD slot_count,
         ___UWORD slot_bytes,
         ___UWORD *out_shards,
         ___UWORD *out_hdr_bytes,
         ___UWORD *out_stride,
         ___UWORD *out_total),
        (slot_count,
         slot_bytes,
         out_shards,
         out_hdr_bytes,
         out_stride,
         out_total)
___UWORD slot_count;
___UWORD slot_bytes;
___UWORD *out_shards;
___UWORD *out_hdr_bytes;
___UWORD *out_stride;
___UWORD *out_total;)
{
  ___UWORD shard_count;
  ___UWORD hdr_bytes;
  ___UWORD aligned_payload;
  ___UWORD stride;
  ___UWORD total;

  if (slot_count < 1u || slot_count > ___ZERO_GC_SLAB_MAX_SLOTS)
    return 0;

  if (slot_bytes < 8u || slot_bytes > ___ZERO_GC_SLAB_MAX_SLOT_BYTES)
    return 0;

  shard_count = zero_gc_slab_choose_shards (slot_count);
  hdr_bytes = ___ZERO_GC_SLAB_LINE0_BYTES + (shard_count * ___ZERO_GC_SLAB_SHARD_BYTES);
  aligned_payload = zero_gc_slab_align64 (slot_bytes);
  stride = ___ZERO_GC_SLAB_SLOT_HDR_BYTES + aligned_payload;

  if (stride > (___ZERO_GC_SLAB_MAX_TOTAL_BYTES - hdr_bytes) / slot_count)
    return 0;

  total = hdr_bytes + (slot_count * stride);

  if (total > ___ZERO_GC_SLAB_MAX_TOTAL_BYTES)
    return 0;

  if (out_shards != NULL)
    *out_shards = shard_count;
  if (out_hdr_bytes != NULL)
    *out_hdr_bytes = hdr_bytes;
  if (out_stride != NULL)
    *out_stride = stride;
  if (out_total != NULL)
    *out_total = total;
  return 1;
}


static ___zero_gc_slab_hdr_struct *zero_gc_slab_validate
   ___P((___SCMOBJ slab),
        (slab)
___SCMOBJ slab;)
{
  ___WORD head;
  ___UWORD byte_len;
  ___zero_gc_slab_hdr_struct *hdr;
  ___UWORD expected_shards;
  ___UWORD expected_hdr_bytes;
  ___UWORD expected_stride;
  ___UWORD expected_total;

  if (!___MEM_ALLOCATED(slab))
    return NULL;

  head = ___BODY(slab)[-1];

  if (___HD_TYP(head) != ___STILL || ___HD_SUBTYPE(head) != ___sU8VECTOR)
    return NULL;

  byte_len = ___CAST(___UWORD, ___HD_BYTES(head));

  if (byte_len < ___ZERO_GC_SLAB_LINE0_BYTES)
    return NULL;

  hdr = ___CAST(___zero_gc_slab_hdr_struct*, ___BODY_AS(slab, ___tSUBTYPED));

  if (hdr->line0.m.magic != ___ZERO_GC_SLAB_MAGIC_HI)
    return NULL;

  if (!zero_gc_slab_compute_layout (hdr->line0.m.slot_count,
                                    hdr->line0.m.slot_bytes,
                                    &expected_shards,
                                    &expected_hdr_bytes,
                                    &expected_stride,
                                    &expected_total))
    return NULL;

  if (hdr->line0.m.shard_count != expected_shards ||
      hdr->line0.m.hdr_bytes != expected_hdr_bytes ||
      hdr->line0.m.slot_stride != expected_stride ||
      hdr->line0.m.total_bytes != expected_total ||
      byte_len < expected_total)
    return NULL;

  return hdr;
}


static ___zero_gc_slab_slot_hdr_struct *zero_gc_slab_slot_at
   ___P((___zero_gc_slab_hdr_struct *hdr,
         ___UWORD idx),
        (hdr,
         idx)
___zero_gc_slab_hdr_struct *hdr;
___UWORD idx;)
{
  unsigned char *base = ___CAST(unsigned char*, hdr);
  return ___CAST(___zero_gc_slab_slot_hdr_struct*,
                 base + hdr->line0.m.hdr_bytes + (idx * hdr->line0.m.slot_stride));
}


static unsigned char *zero_gc_slab_payload_at
   ___P((___zero_gc_slab_slot_hdr_struct *slot),
        (slot)
___zero_gc_slab_slot_hdr_struct *slot;)
{
  return ___CAST(unsigned char*, slot) + ___ZERO_GC_SLAB_SLOT_HDR_BYTES;
}


static ___zero_gc_slab_slot_hdr_struct *zero_gc_slab_check_handle
   ___P((___zero_gc_slab_hdr_struct *hdr,
         ___SCMOBJ handle_obj,
         ___UWORD *out_idx,
         ___UWORD *out_gen),
        (hdr,
         handle_obj,
         out_idx,
         out_gen)
___zero_gc_slab_hdr_struct *hdr;
___SCMOBJ handle_obj;
___UWORD *out_idx;
___UWORD *out_gen;)
{
  ___WORD raw;
  ___UWORD h;
  ___UWORD idx;
  ___UWORD hgen;
  ___zero_gc_slab_slot_hdr_struct *slot;
  ___UWORD st;
  ___UWORD sgen;
  ___UWORD sref;

  if (!___FIXNUMP(handle_obj))
    return NULL;

  raw = ___INT(handle_obj);
  if (raw <= 0)
    return NULL;

  h = ___CAST(___UWORD, raw);
  idx = h & ___ZERO_GC_SLAB_IDX_MASK;
  hgen = (h >> ___ZERO_GC_SLAB_IDX_BITS) & ___ZERO_GC_SLAB_GEN_MASK;

  if (idx >= hdr->line0.m.slot_count || hgen == 0u)
    return NULL;

  slot = zero_gc_slab_slot_at (hdr, idx);
  st = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&slot->meta.s.state_));
  sgen = (st >> ___ZERO_GC_SLAB_REFCNT_BITS) & ___ZERO_GC_SLAB_GEN_MASK;
  sref = st & ___ZERO_GC_SLAB_REFCNT_MASK;

  if (sgen != hgen || sref == 0u)
    return NULL;

  if (out_idx != NULL)
    *out_idx = idx;
  if (out_gen != NULL)
    *out_gen = hgen;

  return slot;
}


static void zero_gc_slab_freelist_push_shard
   ___P((___zero_gc_slab_shard_struct *shard,
         ___zero_gc_slab_slot_hdr_struct *slot,
         ___UWORD idx),
        (shard,
         slot,
         idx)
___zero_gc_slab_shard_struct *shard;
___zero_gc_slab_slot_hdr_struct *slot;
___UWORD idx;)
{
  for (;;)
    {
      ___UWORD h = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&shard->line.f.free_head_));
      ___UWORD tag = h >> ___ZERO_GC_SLAB_IDX_BITS;
      ___UWORD cur = h & ___ZERO_GC_SLAB_IDX_MASK;
      ___UWORD new_h = zero_gc_slab_pack_head (tag + 1u, idx);
      ___WORD prev;

      ___AW_STORE_RELAXED(&slot->meta.s.next_free_, ___CAST(___WORD, cur));
      ___conc_release_fence ();
      prev = ___AW_CAS(&shard->line.f.free_head_,
                       ___CAST(___WORD, h),
                       ___CAST(___WORD, new_h));
      if (___CAST(___UWORD, prev) == h)
        return;
    }
}


static ___UWORD zero_gc_slab_try_pop_shard
   ___P((___zero_gc_slab_hdr_struct *hdr,
         ___zero_gc_slab_shard_struct *shard),
        (hdr,
         shard)
___zero_gc_slab_hdr_struct *hdr;
___zero_gc_slab_shard_struct *shard;)
{
  for (;;)
    {
      ___UWORD h = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&shard->line.f.free_head_));
      ___UWORD tag = h >> ___ZERO_GC_SLAB_IDX_BITS;
      ___UWORD idx = h & ___ZERO_GC_SLAB_IDX_MASK;
      ___zero_gc_slab_slot_hdr_struct *slot;
      ___UWORD next;
      ___UWORD new_h;
      ___WORD prev;

      if (idx == ___ZERO_GC_SLAB_EMPTY_IDX || idx >= hdr->line0.m.slot_count)
        return ___ZERO_GC_SLAB_EMPTY_IDX;

      slot = zero_gc_slab_slot_at (hdr, idx);
      next = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&slot->meta.s.next_free_));
      new_h = zero_gc_slab_pack_head (tag + 1u, next);

      prev = ___AW_CAS(&shard->line.f.free_head_,
                       ___CAST(___WORD, h),
                       ___CAST(___WORD, new_h));
      if (___CAST(___UWORD, prev) == h)
        return idx;
    }
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_byte_size)
   ___P((___SCMOBJ slot_count_obj,
         ___SCMOBJ slot_bytes_obj),
        (slot_count_obj,
         slot_bytes_obj)
___SCMOBJ slot_count_obj;
___SCMOBJ slot_bytes_obj;)
{
  ___UWORD shards = 0u;
  ___UWORD hdr_bytes = 0u;
  ___UWORD stride = 0u;
  ___UWORD total = 0u;

  if (!___FIXNUMP(slot_count_obj) || !___FIXNUMP(slot_bytes_obj))
    return ___FAL;

  if (___INT(slot_count_obj) < 1 || ___INT(slot_bytes_obj) < 8)
    return ___FAL;

  if (!zero_gc_slab_compute_layout (___CAST(___UWORD, ___INT(slot_count_obj)),
                                    ___CAST(___UWORD, ___INT(slot_bytes_obj)),
                                    &shards,
                                    &hdr_bytes,
                                    &stride,
                                    &total))
    return ___FAL;

  return ___FIX(total);
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_init)
   ___P((___SCMOBJ u8vec,
         ___SCMOBJ slot_count_obj,
         ___SCMOBJ slot_bytes_obj),
        (u8vec,
         slot_count_obj,
         slot_bytes_obj)
___SCMOBJ u8vec;
___SCMOBJ slot_count_obj;
___SCMOBJ slot_bytes_obj;)
{
  ___WORD head;
  ___UWORD byte_len;
  ___UWORD slot_count;
  ___UWORD slot_bytes;
  ___UWORD shard_count = 0u;
  ___UWORD hdr_bytes = 0u;
  ___UWORD stride = 0u;
  ___UWORD total = 0u;
  ___zero_gc_slab_hdr_struct *hdr;
  ___zero_gc_slab_shard_struct *shards;
  ___UWORD shard_heads[___ZERO_GC_SLAB_MAX_SHARDS];
  ___UWORD shard_mask;
  ___UWORD i;
  ___UWORD s;

  if (!___MEM_ALLOCATED(u8vec) ||
      !___FIXNUMP(slot_count_obj) ||
      !___FIXNUMP(slot_bytes_obj))
    return ___FAL;

  if (___INT(slot_count_obj) < 1 || ___INT(slot_bytes_obj) < 8)
    return ___FAL;

  head = ___BODY(u8vec)[-1];
  if (___HD_TYP(head) != ___STILL || ___HD_SUBTYPE(head) != ___sU8VECTOR)
    return ___FAL;

  slot_count = ___CAST(___UWORD, ___INT(slot_count_obj));
  slot_bytes = ___CAST(___UWORD, ___INT(slot_bytes_obj));

  if (!zero_gc_slab_compute_layout (slot_count,
                                    slot_bytes,
                                    &shard_count,
                                    &hdr_bytes,
                                    &stride,
                                    &total))
    return ___FAL;

  byte_len = ___CAST(___UWORD, ___HD_BYTES(head));
  if (byte_len < total)
    return ___FAL;

  hdr = ___CAST(___zero_gc_slab_hdr_struct*, ___BODY_AS(u8vec, ___tSUBTYPED));
  memset (hdr, 0, total);

  hdr->line0.m.magic = ___ZERO_GC_SLAB_MAGIC_HI;
  hdr->line0.m.slot_count = slot_count;
  hdr->line0.m.slot_bytes = slot_bytes;
  hdr->line0.m.slot_stride = stride;
  hdr->line0.m.total_bytes = total;
  hdr->line0.m.shard_count = shard_count;
  hdr->line0.m.hdr_bytes = hdr_bytes;

  shard_mask = shard_count - 1u;
  for (s = 0u; s < shard_count; ++s)
    shard_heads[s] = ___ZERO_GC_SLAB_EMPTY_IDX;

  /* Distribute slots round-robin in reverse order so lower indices pop first. */
  for (i = slot_count; i > 0u; --i)
    {
      ___UWORD idx = i - 1u;
      ___UWORD sh = idx & shard_mask;
      ___zero_gc_slab_slot_hdr_struct *slot = zero_gc_slab_slot_at (hdr, idx);
      ___AW_INIT_SET(&slot->meta.s.state_,
                     ___CAST(___WORD, zero_gc_slab_pack_state (1u, 0u)));
      ___AW_INIT_SET(&slot->meta.s.next_free_, ___CAST(___WORD, shard_heads[sh]));
      ___AW_INIT_SET(&slot->meta.s.payload_len_, 0);
      shard_heads[sh] = idx;
    }

  shards = zero_gc_slab_shards (hdr);
  for (s = 0u; s < shard_count; ++s)
    {
      ___AW_INIT_SET(&shards[s].line.f.in_use_delta_, 0);
      ___AW_STORE_RELEASE(&shards[s].line.f.free_head_,
                          ___CAST(___WORD, zero_gc_slab_pack_head (0u, shard_heads[s])));
    }

  return ___TRU;
}


___EXP_FUNC(___SCMOBJ,___make_zero_gc_slab)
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
  ___UWORD shards = 0u;
  ___UWORD hdr_bytes = 0u;
  ___UWORD stride = 0u;
  ___UWORD total = 0u;
  ___SCMOBJ slab;

  if (!___FIXNUMP(slot_count_obj) || !___FIXNUMP(slot_bytes_obj))
    return ___FAL;

  if (___INT(slot_count_obj) < 1 || ___INT(slot_bytes_obj) < 8)
    return ___FAL;

  if (!zero_gc_slab_compute_layout (___CAST(___UWORD, ___INT(slot_count_obj)),
                                    ___CAST(___UWORD, ___INT(slot_bytes_obj)),
                                    &shards,
                                    &hdr_bytes,
                                    &stride,
                                    &total))
    return ___FAL;

  slab = ___alloc_scmobj (___ps, ___sU8VECTOR, total);

  if (___FIXNUMP(slab))
    return ___FAL;

  if (___zero_gc_slab_init (slab, slot_count_obj, slot_bytes_obj) != ___TRU)
    {
      ___still_obj_refcount_dec (slab);
      return ___FAL;
    }

  /* Caller wrapper decrements refcount after restoring GVM frame (___R_ALL). */
  return slab;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_p)
   ___P((___SCMOBJ obj),
        (obj)
___SCMOBJ obj;)
{
  return (zero_gc_slab_validate (obj) != NULL) ? ___TRU : ___FAL;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_capacity)
   ___P((___SCMOBJ slab),
        (slab)
___SCMOBJ slab;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  if (hdr == NULL)
    return ___FAL;
  return ___FIX(hdr->line0.m.slot_count);
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_slot_bytes)
   ___P((___SCMOBJ slab),
        (slab)
___SCMOBJ slab;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  if (hdr == NULL)
    return ___FAL;
  return ___FIX(hdr->line0.m.slot_bytes);
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_in_use)
   ___P((___SCMOBJ slab),
        (slab)
___SCMOBJ slab;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___zero_gc_slab_shard_struct *shards;
  ___UWORD s;
  ___WORD sum = 0;

  if (hdr == NULL)
    return ___FAL;

  shards = zero_gc_slab_shards (hdr);
  for (s = 0u; s < hdr->line0.m.shard_count; ++s)
    sum += ___AW_LOAD_ACQUIRE(&shards[s].line.f.in_use_delta_);

  return ___FIX(sum < 0 ? 0 : sum);
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_shard_count)
   ___P((___SCMOBJ slab),
        (slab)
___SCMOBJ slab;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  if (hdr == NULL)
    return ___FAL;
  return ___FIX(hdr->line0.m.shard_count);
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_alloc)
   ___P((___processor_state ___ps,
         ___SCMOBJ slab,
         ___SCMOBJ init_refcnt_obj),
        (___ps,
         slab,
         init_refcnt_obj)
___processor_state ___ps;
___SCMOBJ slab;
___SCMOBJ init_refcnt_obj;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___zero_gc_slab_shard_struct *shards;
  ___WORD init_ref_w;
  ___UWORD init_ref;
  ___UWORD shard_count;
  ___UWORD shard_mask;
  ___UWORD home;
  ___UWORD step;

  if (hdr == NULL || !___FIXNUMP(init_refcnt_obj))
    return ___FAL;

  init_ref_w = ___INT(init_refcnt_obj);
  if (init_ref_w < 1 || ___CAST(___UWORD, init_ref_w) > ___ZERO_GC_SLAB_REFCNT_MASK)
    return ___FAL;

  init_ref = ___CAST(___UWORD, init_ref_w);
  shard_count = hdr->line0.m.shard_count;
  shard_mask = shard_count - 1u;
  home = zero_gc_slab_home_shard (___ps, shard_mask);
  shards = zero_gc_slab_shards (hdr);

  for (step = 0u; step < shard_count; ++step)
    {
      ___UWORD sh = (home + step) & shard_mask;
      ___UWORD idx = zero_gc_slab_try_pop_shard (hdr, &shards[sh]);
      if (idx != ___ZERO_GC_SLAB_EMPTY_IDX)
        {
          ___zero_gc_slab_slot_hdr_struct *slot = zero_gc_slab_slot_at (hdr, idx);
          ___UWORD st = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&slot->meta.s.state_));
          ___UWORD gen = (st >> ___ZERO_GC_SLAB_REFCNT_BITS) & ___ZERO_GC_SLAB_GEN_MASK;
          if (gen == 0u)
            gen = 1u;

          ___AW_STORE_RELAXED(&slot->meta.s.payload_len_, 0);
          ___AW_STORE_RELEASE(&slot->meta.s.state_,
                              ___CAST(___WORD, zero_gc_slab_pack_state (gen, init_ref)));
          ___AW_FETCH_ADD_ACQ_REL(&shards[sh].line.f.in_use_delta_, 1);
          return ___FIX(zero_gc_slab_pack_handle (gen, idx));
        }
    }

  return ___FAL;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_retain)
   ___P((___SCMOBJ slab,
         ___SCMOBJ handle_obj),
        (slab,
         handle_obj)
___SCMOBJ slab;
___SCMOBJ handle_obj;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___WORD raw;
  ___UWORD h;
  ___UWORD idx;
  ___UWORD hgen;
  ___zero_gc_slab_slot_hdr_struct *slot;

  if (hdr == NULL || !___FIXNUMP(handle_obj))
    return ___FAL;

  raw = ___INT(handle_obj);
  if (raw <= 0)
    return ___FAL;

  h = ___CAST(___UWORD, raw);
  idx = h & ___ZERO_GC_SLAB_IDX_MASK;
  hgen = (h >> ___ZERO_GC_SLAB_IDX_BITS) & ___ZERO_GC_SLAB_GEN_MASK;

  if (idx >= hdr->line0.m.slot_count || hgen == 0u)
    return ___FAL;

  slot = zero_gc_slab_slot_at (hdr, idx);

  for (;;)
    {
      ___UWORD st = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&slot->meta.s.state_));
      ___UWORD sgen = (st >> ___ZERO_GC_SLAB_REFCNT_BITS) & ___ZERO_GC_SLAB_GEN_MASK;
      ___UWORD sref = st & ___ZERO_GC_SLAB_REFCNT_MASK;
      ___UWORD new_st;
      ___WORD prev;

      if (sgen != hgen || sref == 0u || sref >= ___ZERO_GC_SLAB_REFCNT_MASK)
        return ___FAL;

      new_st = zero_gc_slab_pack_state (sgen, sref + 1u);
      prev = ___AW_CAS(&slot->meta.s.state_,
                       ___CAST(___WORD, st),
                       ___CAST(___WORD, new_st));
      if (___CAST(___UWORD, prev) == st)
        return ___TRU;
    }
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_release)
   ___P((___processor_state ___ps,
         ___SCMOBJ slab,
         ___SCMOBJ handle_obj),
        (___ps,
         slab,
         handle_obj)
___processor_state ___ps;
___SCMOBJ slab;
___SCMOBJ handle_obj;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___WORD raw;
  ___UWORD h;
  ___UWORD idx;
  ___UWORD hgen;
  ___zero_gc_slab_slot_hdr_struct *slot;

  if (hdr == NULL || !___FIXNUMP(handle_obj))
    return ___FIX(-1);

  raw = ___INT(handle_obj);
  if (raw <= 0)
    return ___FIX(-1);

  h = ___CAST(___UWORD, raw);
  idx = h & ___ZERO_GC_SLAB_IDX_MASK;
  hgen = (h >> ___ZERO_GC_SLAB_IDX_BITS) & ___ZERO_GC_SLAB_GEN_MASK;

  if (idx >= hdr->line0.m.slot_count || hgen == 0u)
    return ___FIX(-1);

  slot = zero_gc_slab_slot_at (hdr, idx);

  for (;;)
    {
      ___UWORD st = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&slot->meta.s.state_));
      ___UWORD sgen = (st >> ___ZERO_GC_SLAB_REFCNT_BITS) & ___ZERO_GC_SLAB_GEN_MASK;
      ___UWORD sref = st & ___ZERO_GC_SLAB_REFCNT_MASK;
      ___UWORD new_st;
      ___WORD prev;

      if (sgen != hgen || sref == 0u)
        return ___FIX(-1);

      if (sref > 1u)
        {
          new_st = zero_gc_slab_pack_state (sgen, sref - 1u);
          ___conc_release_fence ();
          prev = ___AW_CAS(&slot->meta.s.state_,
                           ___CAST(___WORD, st),
                           ___CAST(___WORD, new_st));
          if (___CAST(___UWORD, prev) == st)
            return ___FAL;
        }
      else
        {
          /* Last release (1 -> 0): bump generation STRICTLY BEFORE home-shard push. */
          ___UWORD next_g = zero_gc_slab_next_gen (sgen);
          new_st = zero_gc_slab_pack_state (next_g, 0u);
          ___conc_release_fence ();
          prev = ___AW_CAS(&slot->meta.s.state_,
                           ___CAST(___WORD, st),
                           ___CAST(___WORD, new_st));
          if (___CAST(___UWORD, prev) == st)
            {
              ___UWORD shard_mask = hdr->line0.m.shard_count - 1u;
              ___UWORD home = zero_gc_slab_home_shard (___ps, shard_mask);
              ___zero_gc_slab_shard_struct *shards = zero_gc_slab_shards (hdr);
              ___AW_FETCH_SUB_ACQ_REL(&shards[home].line.f.in_use_delta_, 1);
              zero_gc_slab_freelist_push_shard (&shards[home], slot, idx);
              return ___TRU;
            }
        }
    }
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_handle_valid_p)
   ___P((___SCMOBJ slab,
         ___SCMOBJ handle_obj),
        (slab,
         handle_obj)
___SCMOBJ slab;
___SCMOBJ handle_obj;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  if (hdr == NULL)
    return ___FAL;
  return (zero_gc_slab_check_handle (hdr, handle_obj, NULL, NULL) != NULL) ? ___TRU : ___FAL;
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_handle_refcnt)
   ___P((___SCMOBJ slab,
         ___SCMOBJ handle_obj),
        (slab,
         handle_obj)
___SCMOBJ slab;
___SCMOBJ handle_obj;)
{
  ___zero_gc_slab_hdr_struct *hdr = zero_gc_slab_validate (slab);
  ___zero_gc_slab_slot_hdr_struct *slot;
  ___UWORD st;
  ___UWORD hgen = 0u;
  ___UWORD sgen;

  if (hdr == NULL)
    return ___FIX(0);

  slot = zero_gc_slab_check_handle (hdr, handle_obj, NULL, &hgen);
  if (slot == NULL)
    return ___FIX(0);

  st = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&slot->meta.s.state_));
  sgen = (st >> ___ZERO_GC_SLAB_REFCNT_BITS) & ___ZERO_GC_SLAB_GEN_MASK;
  if (sgen != hgen)
    return ___FIX(0);

  return ___FIX(st & ___ZERO_GC_SLAB_REFCNT_MASK);
}


/*---------------------------------------------------------------------------*/

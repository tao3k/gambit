/*---------------------------------------------------------------------------*/

/*
 * Zero-Copy Off-Heap Slab <-> OS File Descriptor Direct I/O (`slab-fd-io.inc`).
 *
 * Transfers bytes directly between POSIX OS file descriptors (TCP/Unix sockets,
 * pipes, FIFOs, files) and generation-tagged `zero-gc-slab` off-heap payload
 * buffers with ZERO intermediate Scheme `u8vector` allocation and ZERO
 * user-space buffer copy.
 *
 * Pin Custody & Memory Ordering Protocol (formally verified in
 * `verification/gambit-smp-formal/modern-design/asymmetric-gc-handshake/`):
 *   - `zero_gc_slab_fd_io.qnt` (ultra-aggressive overlay, 6/6 mutants killed)
 *   - `zero_gc_slab_fd_io_pso.c` (cbmc --mm pso, 3-thread, 7/7 mutants killed)
 *   - `ZeroGcSlabFdIoRefinement.lean` (unbounded inductive + 4/4 BackwardSearch)
 *
 * Two-Level Custody Invariant:
 *   1. Before touching kernel I/O, atomically retain the slab slot (`refcnt += 1`
 *      after verifying `slot.gen == handle.gen`) so no concurrent `release!` from
 *      another core can recycle the slot mid-syscall.
 *   2. For cooperative blocking `fd-read!`/`fd-write!`:
 *      - Fail closed with `___ZERO_GC_VIOLATION_TRAP` if called inside a
 *        deterministic `##with-zero-gc-region` enclave.
 *      - Pin the backing immovable `___STILL` slab via `___still_obj_refcount_inc`
 *        STRICTLY BEFORE `___enter_blocking_ffi` so concurrent Major SATB / Sweep
 *        cannot reclaim the slab while this processor is parked.
 *      - On unwind: release-publish `payload_len_` (if `read` transferred > 0),
 *        drop the internal slot pin (`zero_gc_slab_fd_unpin_slot`, handling
 *        `1 -> 0` generation bump + home-shard reclaim if all external handles
 *        were dropped mid-syscall), leave `___leave_blocking_ffi`, and ONLY THEN
 *        call `___still_obj_refcount_dec`.
 *   3. For enclave-safe `fd-try-read!`/`fd-try-write!`:
 *      - Require `O_NONBLOCK` on `fd` via `fcntl(F_GETFL)`; fail closed if not
 *        non-blocking so enclaves never block in the kernel.
 */

static int zero_gc_slab_fd_validate_range
   ___P((___zero_gc_slab_hdr_struct *hdr,
         ___SCMOBJ fd_obj,
         ___SCMOBJ off_obj,
         ___SCMOBJ len_obj,
         int *fd_out,
         ___UWORD *off_out,
         ___UWORD *len_out),
        (hdr,
         fd_obj,
         off_obj,
         len_obj,
         fd_out,
         off_out,
         len_out)
___zero_gc_slab_hdr_struct *hdr;
___SCMOBJ fd_obj;
___SCMOBJ off_obj;
___SCMOBJ len_obj;
int *fd_out;
___UWORD *off_out;
___UWORD *len_out;)
{
  ___WORD fd_w;
  ___WORD off_w;
  ___WORD len_w;
  ___UWORD off;
  ___UWORD len;
  ___UWORD sb;

  if (hdr == NULL ||
      !___FIXNUMP(fd_obj) || !___FIXNUMP(off_obj) || !___FIXNUMP(len_obj))
    return 0;

  fd_w = ___INT(fd_obj);
  off_w = ___INT(off_obj);
  len_w = ___INT(len_obj);

  if (fd_w < 0 || fd_w > 2147483647 || off_w < 0 || len_w < 0)
    return 0;

  off = ___CAST(___UWORD, off_w);
  len = ___CAST(___UWORD, len_w);
  sb = hdr->line0.m.slot_bytes;

  /* Overflow-free bounds check (proven in ZeroGcSlabFdIoRefinement.lean). */
  if (off > sb || len > (sb - off))
    return 0;

  *fd_out = ___CAST(int, fd_w);
  *off_out = off;
  *len_out = len;
  return 1;
}


static int zero_gc_slab_fd_pin_slot
   ___P((___zero_gc_slab_hdr_struct *hdr,
         ___SCMOBJ handle_obj,
         ___zero_gc_slab_slot_hdr_struct **slot_out,
         ___UWORD *idx_out,
         ___UWORD *hgen_out),
        (hdr,
         handle_obj,
         slot_out,
         idx_out,
         hgen_out)
___zero_gc_slab_hdr_struct *hdr;
___SCMOBJ handle_obj;
___zero_gc_slab_slot_hdr_struct **slot_out;
___UWORD *idx_out;
___UWORD *hgen_out;)
{
  ___WORD raw;
  ___UWORD h;
  ___UWORD idx;
  ___UWORD hgen;
  ___zero_gc_slab_slot_hdr_struct *slot;

  if (hdr == NULL || !___FIXNUMP(handle_obj))
    return 0;

  raw = ___INT(handle_obj);
  if (raw <= 0)
    return 0;

  h = ___CAST(___UWORD, raw);
  idx = h & ___ZERO_GC_SLAB_IDX_MASK;
  hgen = (h >> ___ZERO_GC_SLAB_IDX_BITS) & ___ZERO_GC_SLAB_GEN_MASK;

  if (idx >= hdr->line0.m.slot_count || hgen == 0u)
    return 0;

  slot = zero_gc_slab_slot_at (hdr, idx);

  for (;;)
    {
      ___UWORD st = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&slot->meta.s.state_));
      ___UWORD sgen = (st >> ___ZERO_GC_SLAB_REFCNT_BITS) & ___ZERO_GC_SLAB_GEN_MASK;
      ___UWORD sref = st & ___ZERO_GC_SLAB_REFCNT_MASK;
      ___UWORD new_st;
      ___WORD prev;

      if (sgen != hgen || sref == 0u || sref >= ___ZERO_GC_SLAB_REFCNT_MASK)
        return 0;

      new_st = zero_gc_slab_pack_state (sgen, sref + 1u);
      prev = ___AW_CAS(&slot->meta.s.state_,
                       ___CAST(___WORD, st),
                       ___CAST(___WORD, new_st));
      if (___CAST(___UWORD, prev) == st)
        {
          *slot_out = slot;
          *idx_out = idx;
          *hgen_out = hgen;
          return 1;
        }
    }
}


static void zero_gc_slab_fd_unpin_slot
   ___P((___processor_state ___ps,
         ___zero_gc_slab_hdr_struct *hdr,
         ___zero_gc_slab_slot_hdr_struct *slot,
         ___UWORD idx,
         ___UWORD hgen),
        (___ps,
         hdr,
         slot,
         idx,
         hgen)
___processor_state ___ps;
___zero_gc_slab_hdr_struct *hdr;
___zero_gc_slab_slot_hdr_struct *slot;
___UWORD idx;
___UWORD hgen;)
{
  for (;;)
    {
      ___UWORD st = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&slot->meta.s.state_));
      ___UWORD sgen = (st >> ___ZERO_GC_SLAB_REFCNT_BITS) & ___ZERO_GC_SLAB_GEN_MASK;
      ___UWORD sref = st & ___ZERO_GC_SLAB_REFCNT_MASK;
      ___UWORD new_st;
      ___WORD prev;

      if (sgen != hgen || sref == 0u)
        return;

      if (sref > 1u)
        {
          new_st = zero_gc_slab_pack_state (sgen, sref - 1u);
          ___conc_release_fence ();
          prev = ___AW_CAS(&slot->meta.s.state_,
                           ___CAST(___WORD, st),
                           ___CAST(___WORD, new_st));
          if (___CAST(___UWORD, prev) == st)
            return;
        }
      else
        {
          /* External handles dropped mid-syscall: bump gen before home-shard push. */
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
              ___AW_STORE_RELAXED(&slot->meta.s.payload_len_, 0);
              ___conc_release_fence ();
              ___AW_FETCH_SUB_ACQ_REL(&shards[home].line.f.in_use_delta_, 1);
              zero_gc_slab_freelist_push_shard (&shards[home], slot, idx);
              return;
            }
        }
    }
}


static void zero_gc_slab_fd_update_payload_len
   ___P((___zero_gc_slab_slot_hdr_struct *slot,
         ___UWORD off,
         ___UWORD written),
        (slot,
         off,
         written)
___zero_gc_slab_slot_hdr_struct *slot;
___UWORD off;
___UWORD written;)
{
  ___UWORD end_off = off + written;
  ___UWORD new_len = end_off;

  if (off > 0u)
    {
      ___WORD old_w = ___AW_LOAD_ACQUIRE(&slot->meta.s.payload_len_);
      if (old_w > 0 && ___CAST(___UWORD, old_w) > new_len)
        new_len = ___CAST(___UWORD, old_w);
    }

  ___AW_STORE_RELEASE(&slot->meta.s.payload_len_, ___CAST(___WORD, new_len));
}


#ifdef USE_POSIX

static int zero_gc_slab_fd_is_nonblock
   ___P((int fd),
        (fd)
int fd;)
{
  int fl = fcntl (fd, F_GETFL, 0);
  if (fl < 0)
    return 0;
  return (fl & O_NONBLOCK) != 0;
}


static ___SCMOBJ zero_gc_slab_fd_do_io
   ___P((___processor_state ___ps,
         ___SCMOBJ slab,
         ___SCMOBJ handle_obj,
         ___SCMOBJ fd_obj,
         ___SCMOBJ off_obj,
         ___SCMOBJ len_obj,
         int is_write,
         int blocking_mode),
        (___ps,
         slab,
         handle_obj,
         fd_obj,
         off_obj,
         len_obj,
         is_write,
         blocking_mode)
___processor_state ___ps;
___SCMOBJ slab;
___SCMOBJ handle_obj;
___SCMOBJ fd_obj;
___SCMOBJ off_obj;
___SCMOBJ len_obj;
int is_write;
int blocking_mode;)
{
  ___zero_gc_slab_hdr_struct *hdr;
  ___zero_gc_slab_slot_hdr_struct *slot = NULL;
  ___UWORD idx = 0u;
  ___UWORD hgen = 0u;
  int fd = -1;
  ___UWORD off = 0u;
  ___UWORD len = 0u;
  unsigned char *buf;
  ssize_t n = 0;
  int saved_errno = 0;

  if (blocking_mode &&
      (___ps->zero_gc_region_active_ != 0 || ___ps->zero_gc_region_depth_ > 0))
    {
      ___zero_gc_region_trap (___ps, ___ZERO_GC_VIOLATION_TRAP);
      return ___FIX(-1);
    }

  hdr = zero_gc_slab_validate (slab);
  if (!zero_gc_slab_fd_validate_range (hdr, fd_obj, off_obj, len_obj,
                                       &fd, &off, &len))
    return ___FIX(-1);

  if (!blocking_mode && !zero_gc_slab_fd_is_nonblock (fd))
    return ___FIX(-1);

  if (!zero_gc_slab_fd_pin_slot (hdr, handle_obj, &slot, &idx, &hgen))
    return ___FIX(-1);

  if (len == 0u)
    {
      zero_gc_slab_fd_unpin_slot (___ps, hdr, slot, idx, hgen);
      return ___FIX(0);
    }

  buf = zero_gc_slab_payload_at (slot) + off;

  if (is_write)
    {
      /* Acquire payload visibility prior to kernel read from off-heap slot. */
      (void)___AW_LOAD_ACQUIRE(&slot->meta.s.payload_len_);
    }

  if (blocking_mode)
    {
      ___still_obj_refcount_inc (slab);
      ___enter_blocking_ffi (___ps);
    }

  for (;;)
    {
      if (is_write)
        n = write (fd, buf, ___CAST(size_t, len));
      else
        n = read (fd, buf, ___CAST(size_t, len));

      if (n < 0)
        {
          saved_errno = errno;
          if (saved_errno == EINTR)
            continue;
        }
      break;
    }

  if (!is_write && n > 0)
    zero_gc_slab_fd_update_payload_len (slot, off, ___CAST(___UWORD, n));

  zero_gc_slab_fd_unpin_slot (___ps, hdr, slot, idx, hgen);

  if (blocking_mode)
    {
      ___leave_blocking_ffi (___ps);
      ___still_obj_refcount_dec (slab);
    }

  if (n < 0)
    {
      if (saved_errno == EAGAIN
#if defined(EWOULDBLOCK) && (EWOULDBLOCK != EAGAIN)
          || saved_errno == EWOULDBLOCK
#endif
         )
        return ___FAL;
      return ___FIX(-1);
    }

  return ___FIX(___CAST(___WORD, n));
}

#endif /* USE_POSIX */


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_fd_try_read)
   ___P((___processor_state ___ps,
         ___SCMOBJ slab,
         ___SCMOBJ handle_obj,
         ___SCMOBJ fd_obj,
         ___SCMOBJ off_obj,
         ___SCMOBJ max_len_obj),
        (___ps,
         slab,
         handle_obj,
         fd_obj,
         off_obj,
         max_len_obj)
___processor_state ___ps;
___SCMOBJ slab;
___SCMOBJ handle_obj;
___SCMOBJ fd_obj;
___SCMOBJ off_obj;
___SCMOBJ max_len_obj;)
{
#ifdef USE_POSIX
  return zero_gc_slab_fd_do_io (___ps, slab, handle_obj, fd_obj, off_obj,
                                max_len_obj, 0, 0);
#else
  (void)___ps; (void)slab; (void)handle_obj;
  (void)fd_obj; (void)off_obj; (void)max_len_obj;
  return ___FIX(-1);
#endif
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_fd_try_write)
   ___P((___processor_state ___ps,
         ___SCMOBJ slab,
         ___SCMOBJ handle_obj,
         ___SCMOBJ fd_obj,
         ___SCMOBJ off_obj,
         ___SCMOBJ len_obj),
        (___ps,
         slab,
         handle_obj,
         fd_obj,
         off_obj,
         len_obj)
___processor_state ___ps;
___SCMOBJ slab;
___SCMOBJ handle_obj;
___SCMOBJ fd_obj;
___SCMOBJ off_obj;
___SCMOBJ len_obj;)
{
#ifdef USE_POSIX
  return zero_gc_slab_fd_do_io (___ps, slab, handle_obj, fd_obj, off_obj,
                                len_obj, 1, 0);
#else
  (void)___ps; (void)slab; (void)handle_obj;
  (void)fd_obj; (void)off_obj; (void)len_obj;
  return ___FIX(-1);
#endif
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_fd_read)
   ___P((___processor_state ___ps,
         ___SCMOBJ slab,
         ___SCMOBJ handle_obj,
         ___SCMOBJ fd_obj,
         ___SCMOBJ off_obj,
         ___SCMOBJ max_len_obj),
        (___ps,
         slab,
         handle_obj,
         fd_obj,
         off_obj,
         max_len_obj)
___processor_state ___ps;
___SCMOBJ slab;
___SCMOBJ handle_obj;
___SCMOBJ fd_obj;
___SCMOBJ off_obj;
___SCMOBJ max_len_obj;)
{
#ifdef USE_POSIX
  return zero_gc_slab_fd_do_io (___ps, slab, handle_obj, fd_obj, off_obj,
                                max_len_obj, 0, 1);
#else
  (void)___ps; (void)slab; (void)handle_obj;
  (void)fd_obj; (void)off_obj; (void)max_len_obj;
  return ___FIX(-1);
#endif
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_fd_write)
   ___P((___processor_state ___ps,
         ___SCMOBJ slab,
         ___SCMOBJ handle_obj,
         ___SCMOBJ fd_obj,
         ___SCMOBJ off_obj,
         ___SCMOBJ len_obj),
        (___ps,
         slab,
         handle_obj,
         fd_obj,
         off_obj,
         len_obj)
___processor_state ___ps;
___SCMOBJ slab;
___SCMOBJ handle_obj;
___SCMOBJ fd_obj;
___SCMOBJ off_obj;
___SCMOBJ len_obj;)
{
#ifdef USE_POSIX
  return zero_gc_slab_fd_do_io (___ps, slab, handle_obj, fd_obj, off_obj,
                                len_obj, 1, 1);
#else
  (void)___ps; (void)slab; (void)handle_obj;
  (void)fd_obj; (void)off_obj; (void)len_obj;
  return ___FIX(-1);
#endif
}


___EXP_FUNC(___SCMOBJ,___zero_gc_fd_set_nonblock)
   ___P((___SCMOBJ fd_obj,
         ___SCMOBJ enable_obj),
        (fd_obj,
         enable_obj)
___SCMOBJ fd_obj;
___SCMOBJ enable_obj;)
{
#ifdef USE_POSIX
  ___WORD fd_w;
  int fd;
  int fl;
  int enable;

  if (!___FIXNUMP(fd_obj))
    return ___FAL;

  fd_w = ___INT(fd_obj);
  if (fd_w < 0 || fd_w > 2147483647)
    return ___FAL;

  fd = ___CAST(int, fd_w);
  fl = fcntl (fd, F_GETFL, 0);
  if (fl < 0)
    return ___FAL;

  enable = (enable_obj != ___FAL);
  fl = enable ? (fl | O_NONBLOCK) : (fl & ~O_NONBLOCK);
  return (fcntl (fd, F_SETFL, fl) == 0) ? ___TRU : ___FAL;
#else
  (void)fd_obj; (void)enable_obj;
  return ___FAL;
#endif
}


___EXP_FUNC(___SCMOBJ,___zero_gc_fd_pipe)
   ___P((___SCMOBJ out_s64vec),
        (out_s64vec)
___SCMOBJ out_s64vec;)
{
#ifdef USE_POSIX
  ___SIZE_TS vec_bytes = 0;
  unsigned char *raw =
    zero_gc_ring_leaf_vec_bytes (out_s64vec, ___sS64VECTOR, 1, &vec_bytes);
  ___S64 *out;
  int fds[2];

  if (raw == NULL || vec_bytes < ___CAST(___SIZE_TS, 2 * sizeof (___S64)))
    return ___FAL;

  if (pipe (fds) != 0)
    return ___FAL;

  out = ___CAST(___S64*, raw);
  out[0] = ___CAST(___S64, fds[0]);
  out[1] = ___CAST(___S64, fds[1]);
  return ___TRU;
#else
  (void)out_s64vec;
  return ___FAL;
#endif
}


___EXP_FUNC(___SCMOBJ,___zero_gc_fd_close)
   ___P((___SCMOBJ fd_obj),
        (fd_obj)
___SCMOBJ fd_obj;)
{
#ifdef USE_POSIX
  ___WORD fd_w;
  int fd;

  if (!___FIXNUMP(fd_obj))
    return ___FAL;

  fd_w = ___INT(fd_obj);
  if (fd_w < 0 || fd_w > 2147483647)
    return ___FAL;

  fd = ___CAST(int, fd_w);
  while (close (fd) < 0)
    {
      if (errno == EINTR)
        continue;
      return ___FAL;
    }
  return ___TRU;
#else
  (void)fd_obj;
  return ___FAL;
#endif
}


/*---------------------------------------------------------------------------*/

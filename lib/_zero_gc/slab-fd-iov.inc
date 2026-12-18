/*---------------------------------------------------------------------------*/

/*
 * Vectored Zero-Copy Multi-Slot Scatter-Gather Slab <-> OS FD I/O
 * (`slab-fd-iov.inc`).
 *
 * Transfers up to `___ZERO_GC_SLAB_IOV_MAX` (16) off-heap `zero-gc-slab`
 * slot slices in a SINGLE POSIX `readv`/`writev` syscall with ZERO heap
 * allocation (stack-local `struct iovec` staging) and a single amortized
 * `O_NONBLOCK` verification on non-blocking enclave calls.
 *
 * Formally verified in `verification/gambit-smp-formal/modern-design/asymmetric-gc-handshake/`:
 *   - `zero_gc_slab_fd_iov.qnt` (ultra-aggressive overlay, 6/6 mutants killed)
 *   - `zero_gc_slab_fd_iov_pso.c` (cbmc --mm pso, 3-thread, 7/7 mutants killed)
 *   - `ZeroGcSlabFdIovRefinement.lean` (unbounded inductive + 4/4 BackwardSearch)
 *
 * Custody & Ordering Guarantees:
 *   1. Atomic multi-slot pin acquisition with exact reverse rollback on any
 *      partial-pin or validation failure (handles concurrent `1 -> 0` reclaim).
 *   2. Duplicate-handle aliasing `[h, h]` pins and unwinds each entry by exact
 *      multiplicity (never deduplicating unpins or double-reclaiming).
 *   3. Partial kernel `readv` byte distribution updates `payload_len_` (release)
 *      ONLY for slots receiving > 0 bytes, strictly BEFORE unpinning any slot.
 *   4. Blocking `readv!`/`writev!` traps with `___ZERO_GC_VIOLATION_TRAP` inside
 *      `##with-zero-gc-region` enclaves, pins all `K` slots + `___still_obj_refcount_inc`
 *      strictly BEFORE `___enter_blocking_ffi`, and unwinds strictly in order:
 *      `distribute payload_len_` -> `unpin all K slots` -> `___leave_blocking_ffi`
 *      -> `___still_obj_refcount_dec`.
 */

#ifdef USE_POSIX
#include <sys/uio.h>
#include <limits.h>
#endif

#define ___ZERO_GC_SLAB_IOV_MAX 16

static void zero_gc_slab_fd_iov_unpin_range
   ___P((___processor_state ___ps,
         ___zero_gc_slab_hdr_struct *hdr,
         ___zero_gc_slab_slot_hdr_struct **slots,
         const ___UWORD *idxs,
         const ___UWORD *hgens,
         int n_pinned),
        (___ps,
         hdr,
         slots,
         idxs,
         hgens,
         n_pinned)
___processor_state ___ps;
___zero_gc_slab_hdr_struct *hdr;
___zero_gc_slab_slot_hdr_struct **slots;
const ___UWORD *idxs;
const ___UWORD *hgens;
int n_pinned;)
{
  int i;
  for (i = n_pinned - 1; i >= 0; --i)
    zero_gc_slab_fd_unpin_slot (___ps, hdr, slots[i], idxs[i], hgens[i]);
}


#ifdef USE_POSIX

static ___SCMOBJ zero_gc_slab_fd_iov_do_io
   ___P((___processor_state ___ps,
         ___SCMOBJ slab,
         ___SCMOBJ handles_obj,
         ___SCMOBJ offsets_obj,
         ___SCMOBJ lens_obj,
         ___SCMOBJ count_obj,
         ___SCMOBJ fd_obj,
         int is_write,
         int blocking_mode),
        (___ps,
         slab,
         handles_obj,
         offsets_obj,
         lens_obj,
         count_obj,
         fd_obj,
         is_write,
         blocking_mode)
___processor_state ___ps;
___SCMOBJ slab;
___SCMOBJ handles_obj;
___SCMOBJ offsets_obj;
___SCMOBJ lens_obj;
___SCMOBJ count_obj;
___SCMOBJ fd_obj;
int is_write;
int blocking_mode;)
{
  ___zero_gc_slab_hdr_struct *hdr;
  ___WORD count_w;
  ___WORD fd_w;
  int count;
  int fd;
  ___SIZE_TS h_bytes = 0;
  ___SIZE_TS o_bytes = 0;
  ___SIZE_TS l_bytes = 0;
  unsigned char *h_raw;
  unsigned char *o_raw;
  unsigned char *l_raw;
  const ___S64 *h_arr;
  const ___S64 *o_arr;
  const ___S64 *l_arr;
  ___SIZE_TS need_bytes;
  ___UWORD sb;
  ___UWORD total_len = 0u;
  ___UWORD max_xfer;
  ___zero_gc_slab_slot_hdr_struct *slots[___ZERO_GC_SLAB_IOV_MAX];
  ___UWORD idxs[___ZERO_GC_SLAB_IOV_MAX];
  ___UWORD hgens[___ZERO_GC_SLAB_IOV_MAX];
  ___UWORD offs[___ZERO_GC_SLAB_IOV_MAX];
  ___UWORD lens[___ZERO_GC_SLAB_IOV_MAX];
  struct iovec iov[___ZERO_GC_SLAB_IOV_MAX];
  int i;
  ssize_t n = 0;
  int saved_errno = 0;

  if (blocking_mode &&
      (___ps->zero_gc_region_active_ != 0 || ___ps->zero_gc_region_depth_ > 0))
    {
      ___zero_gc_region_trap (___ps, ___ZERO_GC_VIOLATION_TRAP);
      return ___FIX(-1);
    }

  hdr = zero_gc_slab_validate (slab);
  if (hdr == NULL || !___FIXNUMP(count_obj) || !___FIXNUMP(fd_obj))
    return ___FIX(-1);

  count_w = ___INT(count_obj);
  fd_w = ___INT(fd_obj);
  if (count_w < 0 || count_w > ___ZERO_GC_SLAB_IOV_MAX ||
      fd_w < 0 || fd_w > 2147483647)
    return ___FIX(-1);

  count = ___CAST(int, count_w);
  fd = ___CAST(int, fd_w);

  h_raw = zero_gc_ring_leaf_vec_bytes (handles_obj, ___sS64VECTOR, 0, &h_bytes);
  o_raw = zero_gc_ring_leaf_vec_bytes (offsets_obj, ___sS64VECTOR, 0, &o_bytes);
  l_raw = zero_gc_ring_leaf_vec_bytes (lens_obj, ___sS64VECTOR, 0, &l_bytes);
  need_bytes = ___CAST(___SIZE_TS, count) * sizeof(___S64);
  if (h_raw == NULL || o_raw == NULL || l_raw == NULL ||
      h_bytes < need_bytes || o_bytes < need_bytes || l_bytes < need_bytes)
    return ___FIX(-1);

  if (!blocking_mode && !zero_gc_slab_fd_is_nonblock (fd))
    return ___FIX(-1);

  if (count == 0)
    return ___FIX(0);

  h_arr = ___CAST(const ___S64*, h_raw);
  o_arr = ___CAST(const ___S64*, o_raw);
  l_arr = ___CAST(const ___S64*, l_raw);
  sb = hdr->line0.m.slot_bytes;
#ifdef SSIZE_MAX
  max_xfer = ___CAST(___UWORD, SSIZE_MAX);
  if (max_xfer > ___CAST(___UWORD, ___MAX_FIX))
    max_xfer = ___CAST(___UWORD, ___MAX_FIX);
#else
  max_xfer = ___CAST(___UWORD, ___MAX_FIX);
#endif

  /* Copy & validate all descriptors into stack locals and pin every slot
   * BEFORE parking in blocking_ffi (safe even if descriptor s64vectors are
   * movable heap objects on normal mutators). */
  for (i = 0; i < count; ++i)
    {
      ___S64 h_s = h_arr[i];
      ___S64 o_s = o_arr[i];
      ___S64 l_s = l_arr[i];
      ___UWORD off_u;
      ___UWORD len_u;

      if (h_s <= 0 || h_s > ___CAST(___S64, ___MAX_FIX) ||
          o_s < 0 || l_s < 0)
        {
          zero_gc_slab_fd_iov_unpin_range (___ps, hdr, slots, idxs, hgens, i);
          return ___FIX(-1);
        }

      off_u = ___CAST(___UWORD, o_s);
      len_u = ___CAST(___UWORD, l_s);
      if (off_u > sb || len_u > (sb - off_u) || len_u > (max_xfer - total_len))
        {
          zero_gc_slab_fd_iov_unpin_range (___ps, hdr, slots, idxs, hgens, i);
          return ___FIX(-1);
        }

      if (!zero_gc_slab_fd_pin_slot (hdr, ___FIX(___CAST(___WORD, h_s)),
                                     &slots[i], &idxs[i], &hgens[i]))
        {
          zero_gc_slab_fd_iov_unpin_range (___ps, hdr, slots, idxs, hgens, i);
          return ___FIX(-1);
        }

      offs[i] = off_u;
      lens[i] = len_u;
      total_len += len_u;
      iov[i].iov_base = zero_gc_slab_payload_at (slots[i]) + off_u;
      iov[i].iov_len = ___CAST(size_t, len_u);

      if (is_write)
        {
          /* Acquire payload visibility prior to kernel writev from off-heap slot. */
          (void)___AW_LOAD_ACQUIRE(&slots[i]->meta.s.payload_len_);
        }
    }

  if (total_len == 0u)
    {
      zero_gc_slab_fd_iov_unpin_range (___ps, hdr, slots, idxs, hgens, count);
      return ___FIX(0);
    }

  if (blocking_mode)
    {
      ___still_obj_refcount_inc (slab);
      ___enter_blocking_ffi (___ps);
    }

  for (;;)
    {
      if (is_write)
        n = writev (fd, iov, count);
      else
        n = readv (fd, iov, count);

      if (n < 0)
        {
          saved_errno = errno;
          if (saved_errno == EINTR)
            continue;
        }
      break;
    }

  /* Distribute per-slot payload_len_ ONLY for slots that received bytes,
   * strictly BEFORE unpinning any slot (critical for aliased [h, h] batches). */
  if (!is_write && n > 0)
    {
      ___UWORD rem = ___CAST(___UWORD, n);
      for (i = 0; i < count && rem > 0u; ++i)
        {
          ___UWORD take = (rem >= lens[i]) ? lens[i] : rem;
          if (take > 0u)
            zero_gc_slab_fd_update_payload_len (slots[i], offs[i], take);
          rem -= take;
        }
    }

  zero_gc_slab_fd_iov_unpin_range (___ps, hdr, slots, idxs, hgens, count);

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


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_fd_try_readv)
   ___P((___processor_state ___ps,
         ___SCMOBJ slab,
         ___SCMOBJ handles_obj,
         ___SCMOBJ offsets_obj,
         ___SCMOBJ lens_obj,
         ___SCMOBJ count_obj,
         ___SCMOBJ fd_obj),
        (___ps,
         slab,
         handles_obj,
         offsets_obj,
         lens_obj,
         count_obj,
         fd_obj)
___processor_state ___ps;
___SCMOBJ slab;
___SCMOBJ handles_obj;
___SCMOBJ offsets_obj;
___SCMOBJ lens_obj;
___SCMOBJ count_obj;
___SCMOBJ fd_obj;)
{
#ifdef USE_POSIX
  return zero_gc_slab_fd_iov_do_io (___ps, slab, handles_obj, offsets_obj,
                                    lens_obj, count_obj, fd_obj, 0, 0);
#else
  (void)___ps; (void)slab; (void)handles_obj; (void)offsets_obj;
  (void)lens_obj; (void)count_obj; (void)fd_obj;
  return ___FIX(-1);
#endif
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_fd_try_writev)
   ___P((___processor_state ___ps,
         ___SCMOBJ slab,
         ___SCMOBJ handles_obj,
         ___SCMOBJ offsets_obj,
         ___SCMOBJ lens_obj,
         ___SCMOBJ count_obj,
         ___SCMOBJ fd_obj),
        (___ps,
         slab,
         handles_obj,
         offsets_obj,
         lens_obj,
         count_obj,
         fd_obj)
___processor_state ___ps;
___SCMOBJ slab;
___SCMOBJ handles_obj;
___SCMOBJ offsets_obj;
___SCMOBJ lens_obj;
___SCMOBJ count_obj;
___SCMOBJ fd_obj;)
{
#ifdef USE_POSIX
  return zero_gc_slab_fd_iov_do_io (___ps, slab, handles_obj, offsets_obj,
                                    lens_obj, count_obj, fd_obj, 1, 0);
#else
  (void)___ps; (void)slab; (void)handles_obj; (void)offsets_obj;
  (void)lens_obj; (void)count_obj; (void)fd_obj;
  return ___FIX(-1);
#endif
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_fd_readv)
   ___P((___processor_state ___ps,
         ___SCMOBJ slab,
         ___SCMOBJ handles_obj,
         ___SCMOBJ offsets_obj,
         ___SCMOBJ lens_obj,
         ___SCMOBJ count_obj,
         ___SCMOBJ fd_obj),
        (___ps,
         slab,
         handles_obj,
         offsets_obj,
         lens_obj,
         count_obj,
         fd_obj)
___processor_state ___ps;
___SCMOBJ slab;
___SCMOBJ handles_obj;
___SCMOBJ offsets_obj;
___SCMOBJ lens_obj;
___SCMOBJ count_obj;
___SCMOBJ fd_obj;)
{
#ifdef USE_POSIX
  return zero_gc_slab_fd_iov_do_io (___ps, slab, handles_obj, offsets_obj,
                                    lens_obj, count_obj, fd_obj, 0, 1);
#else
  (void)___ps; (void)slab; (void)handles_obj; (void)offsets_obj;
  (void)lens_obj; (void)count_obj; (void)fd_obj;
  return ___FIX(-1);
#endif
}


___EXP_FUNC(___SCMOBJ,___zero_gc_slab_fd_writev)
   ___P((___processor_state ___ps,
         ___SCMOBJ slab,
         ___SCMOBJ handles_obj,
         ___SCMOBJ offsets_obj,
         ___SCMOBJ lens_obj,
         ___SCMOBJ count_obj,
         ___SCMOBJ fd_obj),
        (___ps,
         slab,
         handles_obj,
         offsets_obj,
         lens_obj,
         count_obj,
         fd_obj)
___processor_state ___ps;
___SCMOBJ slab;
___SCMOBJ handles_obj;
___SCMOBJ offsets_obj;
___SCMOBJ lens_obj;
___SCMOBJ count_obj;
___SCMOBJ fd_obj;)
{
#ifdef USE_POSIX
  return zero_gc_slab_fd_iov_do_io (___ps, slab, handles_obj, offsets_obj,
                                    lens_obj, count_obj, fd_obj, 1, 1);
#else
  (void)___ps; (void)slab; (void)handles_obj; (void)offsets_obj;
  (void)lens_obj; (void)count_obj; (void)fd_obj;
  return ___FIX(-1);
#endif
}

/*---------------------------------------------------------------------------*/

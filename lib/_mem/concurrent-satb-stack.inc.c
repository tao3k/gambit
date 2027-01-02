/*---------------------------------------------------------------------------*/

/*
 * Lock-Free ABA-Free Segmented Mark-Buffer Pool & Allocation-Paced Micro-Slicing
 * for Concurrent SATB Major GC.
 *
 * Replaces the global spinlock + reallocating flat array with fixed 256-slot
 * (~2 KiB) segments indexed by 16-bit IDs in a lazily-allocated pointer table
 * (`major_mark_seg_pool_[___GC_MARK_SEG_MAX]`). On 64-bit SMP hosts, work and
 * free stacks use single-word tagged-index CAS (`(48-bit tag << 16) | id`),
 * providing zero-lock steady-state push/pop, zero malloc/memcpy after warmup,
 * and provable ABA immunity.
 */

#ifdef ___SINGLE_THREADED_VMS
#define MAJOR_MARK_LOCK(vms)
#define MAJOR_MARK_UNLOCK(vms)
#else
#define MAJOR_MARK_LOCK(vms)   ___SPINLOCK_LOCK((vms)->mem.major_mark_lock_)
#define MAJOR_MARK_UNLOCK(vms) ___SPINLOCK_UNLOCK((vms)->mem.major_mark_lock_)
#endif

#define ___GC_MAJOR_CONCURRENT_BUDGET  32768u
#define ___GC_MAJOR_MUTATOR_SLICE_MIN  1024u

#define ___GC_MARK_HEAD_ID(h)   (___CAST(unsigned int, ___CAST(___UWORD, (h)) & 0xFFFFu))
#define ___GC_MARK_HEAD_TAG(h)  (___CAST(___UWORD, (h)) >> 16)
#define ___GC_MARK_MAKE_HEAD(tag, id) \
  ___CAST(___WORD, ((___CAST(___UWORD, (tag)) << 16) | (___CAST(___UWORD, (id)) & 0xFFFFu)))


/* Allocation-paced adaptive micro-slice budget for active mutators.
 * Keeps steady-state mutator latency jitter tiny while smoothly ramping up
 * under mature heap pressure so concurrent marking completes before backstop. */
___HIDDEN unsigned int major_mutator_mark_budget
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int trig = ___vms->mem.major_trigger_mature_sections_;
  int mat = ___vms->mem.nb_msections_mature_;

  if (trig <= 0)
    return ___GC_MAJOR_MUTATOR_SLICE_MIN << 1;

  if (mat < trig)
    return ___GC_MAJOR_MUTATOR_SLICE_MIN;

  {
    int over = mat - trig;
    if (over < (trig >> 3))
      return ___GC_MAJOR_MUTATOR_SLICE_MIN << 1; /* 2048 */
    if (over < (trig >> 2))
      return ___GC_MAJOR_MUTATOR_SLICE_MIN << 2; /* 4096 */
    if (over < (trig >> 1))
      return ___GC_MAJOR_MUTATOR_SLICE_MIN << 3; /* 8192 */
    if (over < ((trig * 3) >> 2))
      return ___GC_MAJOR_MUTATOR_SLICE_MIN << 4; /* 16384 */
    return ___GC_MAJOR_CONCURRENT_BUDGET;        /* 32768 */
  }
}


/* One-time lazy allocation of the fixed segment pointer directory. */
static ___gc_mark_seg **major_mark_seg_pool_ensure
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___gc_mark_seg **pool =
    ___CAST(___gc_mark_seg**,
            ___PTR_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD**,
                                        &___vms->mem.major_mark_seg_pool_)));
  if (___EXPECT_TRUE(pool != 0))
    return pool;

  MAJOR_MARK_LOCK(___vms);
  pool = ___vms->mem.major_mark_seg_pool_;
  if (pool == 0)
    {
      size_t bytes = ___CAST(size_t, ___GC_MARK_SEG_MAX) * sizeof (___gc_mark_seg*);
      pool = ___CAST(___gc_mark_seg**, ___ALLOC_MEM(bytes));
      if (pool != 0)
        {
          memset (pool, 0, bytes);
          ___PTR_STORE_RELEASE(___CAST(___VOLATILE ___WORD**,
                                       &___vms->mem.major_mark_seg_pool_),
                               ___CAST(___WORD*, pool));
        }
    }
  MAJOR_MARK_UNLOCK(___vms);
  return pool;
}


static inline void major_mark_seg_stack_push
   ___P((___virtual_machine_state ___vms,
         ___VOLATILE ___WORD *head_p,
         ___gc_mark_seg **pool,
         unsigned int seg_id),
        (___vms,
         head_p,
         pool,
         seg_id)
___virtual_machine_state ___vms;
___VOLATILE ___WORD *head_p;
___gc_mark_seg **pool;
unsigned int seg_id;)
{
  ___gc_mark_seg *seg = pool[seg_id];
#if !defined(___SINGLE_THREADED_VMS) && (___WS >= 8)
  (void)___vms;
  for (;;)
    {
      ___WORD old_h = ___WORD_LOAD_ACQUIRE(head_p);
      unsigned int old_id = ___GC_MARK_HEAD_ID(old_h);
      ___UWORD next_tag = ___GC_MARK_HEAD_TAG(old_h) + 1u;
      ___WORD new_h = ___GC_MARK_MAKE_HEAD(next_tag, seg_id);
      ___WORD_STORE_RELAXED(&seg->next, ___CAST(___WORD, old_id));
      if (___WORD_CAS_ACQ_REL(head_p, old_h, new_h))
        return;
    }
#else
  MAJOR_MARK_LOCK(___vms);
  {
    ___WORD old_h = *head_p;
    unsigned int old_id = ___GC_MARK_HEAD_ID(old_h);
    ___UWORD next_tag = ___GC_MARK_HEAD_TAG(old_h) + 1u;
    seg->next = ___CAST(___WORD, old_id);
    *head_p = ___GC_MARK_MAKE_HEAD(next_tag, seg_id);
  }
  MAJOR_MARK_UNLOCK(___vms);
#endif
}


static inline unsigned int major_mark_seg_stack_pop
   ___P((___virtual_machine_state ___vms,
         ___VOLATILE ___WORD *head_p,
         ___gc_mark_seg **pool),
        (___vms,
         head_p,
         pool)
___virtual_machine_state ___vms;
___VOLATILE ___WORD *head_p;
___gc_mark_seg **pool;)
{
#if !defined(___SINGLE_THREADED_VMS) && (___WS >= 8)
  (void)___vms;
  for (;;)
    {
      ___WORD old_h = ___WORD_LOAD_ACQUIRE(head_p);
      unsigned int old_id = ___GC_MARK_HEAD_ID(old_h);
      ___gc_mark_seg *seg;
      unsigned int next_id;
      ___UWORD next_tag;
      ___WORD new_h;

      if (old_id == ___GC_MARK_SEG_NONE)
        return ___GC_MARK_SEG_NONE;

      seg = pool[old_id];
      next_id = ___CAST(unsigned int, ___WORD_LOAD_RELAXED(&seg->next));
      next_tag = ___GC_MARK_HEAD_TAG(old_h) + 1u;
      new_h = ___GC_MARK_MAKE_HEAD(next_tag, next_id);
      if (___WORD_CAS_ACQ_REL(head_p, old_h, new_h))
        return old_id;
    }
#else
  unsigned int res = ___GC_MARK_SEG_NONE;
  MAJOR_MARK_LOCK(___vms);
  {
    ___WORD old_h = *head_p;
    unsigned int old_id = ___GC_MARK_HEAD_ID(old_h);
    if (old_id != ___GC_MARK_SEG_NONE)
      {
        ___gc_mark_seg *seg = pool[old_id];
        unsigned int next_id = ___CAST(unsigned int, seg->next);
        ___UWORD next_tag = ___GC_MARK_HEAD_TAG(old_h) + 1u;
        *head_p = ___GC_MARK_MAKE_HEAD(next_tag, next_id);
        res = old_id;
      }
  }
  MAJOR_MARK_UNLOCK(___vms);
  return res;
#endif
}


static unsigned int major_mark_seg_acquire
   ___P((___virtual_machine_state ___vms,
         ___gc_mark_seg **pool),
        (___vms,
         pool)
___virtual_machine_state ___vms;
___gc_mark_seg **pool;)
{
  unsigned int seg_id =
    major_mark_seg_stack_pop (___vms, &___vms->mem.major_mark_free_head_, pool);
  if (seg_id != ___GC_MARK_SEG_NONE)
    return seg_id;

  {
    ___WORD idx;
    ___gc_mark_seg *seg;

    if (___WORD_LOAD_RELAXED(&___vms->mem.major_mark_seg_alloc_count_) >= ___GC_MARK_SEG_MAX)
      return ___GC_MARK_SEG_NONE;

    seg = ___CAST(___gc_mark_seg*, ___ALLOC_MEM(sizeof (___gc_mark_seg)));
    if (seg == 0)
      return ___GC_MARK_SEG_NONE;

    seg->next = ___CAST(___WORD, ___GC_MARK_SEG_NONE);
    seg->count = 0;

#ifndef ___SINGLE_THREADED_VMS
    idx = ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_mark_seg_alloc_count_, 1);
#else
    idx = ___vms->mem.major_mark_seg_alloc_count_++;
#endif
    if (idx < 0 || idx >= ___GC_MARK_SEG_MAX)
      {
        ___FREE_MEM(seg);
        return ___GC_MARK_SEG_NONE;
      }

    ___PTR_STORE_RELEASE(___CAST(___VOLATILE ___WORD**, &pool[idx]),
                         ___CAST(___WORD*, seg));
    return ___CAST(unsigned int, idx);
  }
}


/* Drain any remaining work segments back to the warm free pool at cycle boundaries. */
___HIDDEN void major_mark_stack_reset
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___gc_mark_seg **pool =
    ___CAST(___gc_mark_seg**,
            ___PTR_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD**,
                                        &___vms->mem.major_mark_seg_pool_)));
  if (pool != 0)
    {
      for (;;)
        {
          unsigned int seg_id =
            major_mark_seg_stack_pop (___vms, &___vms->mem.major_mark_work_head_, pool);
          if (seg_id == ___GC_MARK_SEG_NONE)
            break;
          pool[seg_id]->count = 0;
          major_mark_seg_stack_push (___vms, &___vms->mem.major_mark_free_head_, pool, seg_id);
        }
    }
  {
    int gi;
    for (gi = 0; gi < ___GC_MAJOR_GIANT_POOL_CAP; gi++)
      ___WORD_STORE_RELEASE(&___vms->mem.major_giant_pool_[gi].state, 0);
    ___WORD_STORE_RELEASE(&___vms->mem.major_giant_pending_, 0);
  }
  ___WORD_STORE_RELEASE(&___vms->mem.major_mark_stack_len_atomic_, 0);
}


/* Push a batch of snapshotted mature objects onto the lock-free segmented mark stack. */
___HIDDEN void major_mark_stack_push_batch
   ___P((___virtual_machine_state ___vms,
         ___processor_state ___ps,
         const ___SCMOBJ *buf,
         unsigned int count),
        (___vms,
         ___ps,
         buf,
         count)
___virtual_machine_state ___vms;
___processor_state ___ps;
const ___SCMOBJ *buf;
unsigned int count;)
{
  ___gc_mark_seg **pool;
  unsigned int off = 0;

  if (count == 0)
    return;

  pool = major_mark_seg_pool_ensure (___vms);
  if (pool == 0)
    {
      ___WORD_STORE_RELEASE(&___ps->mem.satb_overflow_, 1);
      return;
    }

  while (off < count)
    {
      unsigned int chunk = count - off;
      unsigned int seg_id;
      ___gc_mark_seg *seg;

      if (chunk > ___GC_MARK_SEG_CAP)
        chunk = ___GC_MARK_SEG_CAP;

      seg_id = major_mark_seg_acquire (___vms, pool);
      if (seg_id == ___GC_MARK_SEG_NONE)
        {
          /* Fail-closed: record sticky overflow so STW Remark recovers fully. */
          ___WORD_STORE_RELEASE(&___ps->mem.satb_overflow_, 1);
          return;
        }

      seg = pool[seg_id];
      memcpy (seg->items, buf + off, chunk * sizeof (___SCMOBJ));
      seg->count = chunk;

      /* Account quiescence & queued count strictly BEFORE publishing seg_id
       * so a concurrent popper can never drive quiescence to 0 prematurely. */
#ifndef ___SINGLE_THREADED_VMS
      ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_mark_stack_len_atomic_,
                                ___CAST(___WORD, chunk));
      ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_mark_quiescence_,
                                ___CAST(___WORD, chunk));
#else
      ___vms->mem.major_mark_stack_len_atomic_ += ___CAST(___WORD, chunk);
      ___vms->mem.major_mark_quiescence_ += ___CAST(___WORD, chunk);
#endif
      major_mark_seg_stack_push (___vms, &___vms->mem.major_mark_work_head_, pool, seg_id);
      off += chunk;
    }
}


/* Pop up to max_count objects from the lock-free segmented mark stack.
 * When claim_active is non-zero and take > 0, atomically exchanges `take`
 * queued items for +1 active worker credit (`1 - take`) in ONE atomic
 * update so quiescence never dips to 0 and idle poppers never bump quiescence. */
___HIDDEN unsigned int major_mark_stack_pop_batch_ex
   ___P((___virtual_machine_state ___vms,
         ___SCMOBJ *out,
         unsigned int max_count,
         ___BOOL claim_active),
        (___vms,
         out,
         max_count,
         claim_active)
___virtual_machine_state ___vms;
___SCMOBJ *out;
unsigned int max_count;
___BOOL claim_active;)
{
  ___gc_mark_seg **pool;
  unsigned int seg_id;
  ___gc_mark_seg *seg;
  unsigned int take;
  ___WORD delta;

  if (max_count == 0)
    return 0;

  pool = ___CAST(___gc_mark_seg**,
                 ___PTR_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD**,
                                             &___vms->mem.major_mark_seg_pool_)));
  if (pool == 0)
    return 0;

  seg_id = major_mark_seg_stack_pop (___vms, &___vms->mem.major_mark_work_head_, pool);
  if (seg_id == ___GC_MARK_SEG_NONE)
    return 0;

  seg = pool[seg_id];
  take = (seg->count < max_count) ? seg->count : max_count;
  seg->count -= take;
  memcpy (out, seg->items + seg->count, take * sizeof (___SCMOBJ));

  if (seg->count > 0)
    major_mark_seg_stack_push (___vms, &___vms->mem.major_mark_work_head_, pool, seg_id);
  else
    major_mark_seg_stack_push (___vms, &___vms->mem.major_mark_free_head_, pool, seg_id);

  delta = claim_active ? (___CAST(___WORD, 1) - ___CAST(___WORD, take))
                       : -___CAST(___WORD, take);
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_mark_stack_len_atomic_,
                            -___CAST(___WORD, take));
  if (delta != 0)
    ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.major_mark_quiescence_, delta);
#else
  ___vms->mem.major_mark_stack_len_atomic_ -= ___CAST(___WORD, take);
  if (delta != 0)
    ___vms->mem.major_mark_quiescence_ += delta;
#endif

  return take;
}


___HIDDEN unsigned int major_mark_stack_pop_batch
   ___P((___virtual_machine_state ___vms,
         ___SCMOBJ *out,
         unsigned int max_count),
        (___vms,
         out,
         max_count)
___virtual_machine_state ___vms;
___SCMOBJ *out;
unsigned int max_count;)
{
  return major_mark_stack_pop_batch_ex (___vms, out, max_count, 0);
}


/* Flush entire processor-local mark buffer to the lock-free segmented mark stack. */
___HIDDEN void major_flush_local_mark_buf
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  unsigned int n = ___ps->mem.major_mark_local_idx_;
  if (n == 0)
    return;
  ___ps->mem.major_mark_local_idx_ = 0;
  major_mark_stack_push_batch (___VMSTATE_FROM_PSTATE(___ps),
                               ___ps,
                               ___ps->mem.major_mark_local_buf_,
                               n);
}


/* Spill upper half of full local LIFO buffer to the segmented mark stack,
 * retaining the lower half hot in L1 cache for zero-contention continuation. */
___HIDDEN void major_spill_local_mark_buf
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  unsigned int n = ___ps->mem.major_mark_local_idx_;
  unsigned int spill;
  unsigned int keep;

  if (n <= ___GC_LOCAL_MARK_SPILL_COUNT)
    {
      major_flush_local_mark_buf (___ps);
      return;
    }

  spill = ___GC_LOCAL_MARK_SPILL_COUNT;
  keep = n - spill;
  ___ps->mem.major_mark_local_idx_ = keep;
  major_mark_stack_push_batch (___VMSTATE_FROM_PSTATE(___ps),
                               ___ps,
                               ___ps->mem.major_mark_local_buf_ + keep,
                               spill);
}


static inline void major_local_push
   ___P((___processor_state ___ps,
         ___SCMOBJ obj),
        (___ps,
         obj)
___processor_state ___ps;
___SCMOBJ obj;)
{
  if (___EXPECT_FALSE(___ps->mem.major_mark_local_idx_ >= ___GC_LOCAL_MARK_BUF_SIZE))
    major_spill_local_mark_buf (___ps);
  ___ps->mem.major_mark_local_buf_[___ps->mem.major_mark_local_idx_++] = obj;
}

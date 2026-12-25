/*---------------------------------------------------------------------------*/

/*
 * Exact O(1) 2-level radix section classifier (`L1[hi] -> L2[lo]`) for fast
 * msection ownership lookup without O(log M) binary search on hot GC and
 * write-barrier paths.
 *
 * Memory-ordering contract (Hazard H4, `radix_two_level_index_bijection` &
 * `MUTANT_RADIX_DROP_PUBLISH_FENCE`):
 *   - Rebuilt exclusively during STW (or VM setup) and published via a
 *     RELEASE fence so concurrent readers observing a non-NULL L2 page see
 *     all initialized slots.
 *   - Pooled L2 pages are reused across rebuilds for zero steady-state
 *     malloc/free churn, and fail closed to binary-search fallback on OOM
 *     or bucket slot overflow.
 */

#define ___GC_RADIX_L1_BUCKETS 256u
#define ___GC_RADIX_L2_BITS    10u
#define ___GC_RADIX_L2_SIZE    (1u << ___GC_RADIX_L2_BITS)

typedef struct ___gc_radix_slot_struct
  {
    ___msection *s0;
    ___msection *s1;
  } ___gc_radix_slot;

typedef struct ___gc_radix_l2_struct
  {
    ___UWORD hi_tag;
    struct ___gc_radix_l2_struct *next_hash;
    struct ___gc_radix_l2_struct *pool_next;
    int overflow;
    ___gc_radix_slot slots[___GC_RADIX_L2_SIZE];
  } ___gc_radix_l2;


static inline ___UWORD gc_radix_bucket_of(___UWORD addr)
{
  return addr / (___CAST(___UWORD, ___MSECTION_SIZE) * ___WS);
}


___HIDDEN void gc_radix_cleanup
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___gc_radix_l2 *p = ___CAST(___gc_radix_l2*, ___vms->mem.section_radix_pool_);

  while (p != 0)
    {
      ___gc_radix_l2 *next = p->pool_next;
      ___FREE_MEM(p);
      p = next;
    }

  ___vms->mem.section_radix_pool_ = 0;

  if (___vms->mem.section_radix_l1_ != 0)
    {
      ___FREE_MEM(___vms->mem.section_radix_l1_);
      ___vms->mem.section_radix_l1_ = 0;
    }

  ___WORD_STORE_RELEASE(&___vms->mem.section_radix_overflow_, 0);
}


___HIDDEN void gc_radix_insert_bucket
   ___P((___gc_radix_l2 **l1,
         ___gc_radix_l2 **pool_head,
         ___gc_radix_l2 **free_cursor,
         ___UWORD bucket,
         ___msection *sec,
         int *oom_or_overflow),
        (l1,
         pool_head,
         free_cursor,
         bucket,
         sec,
         oom_or_overflow)
___gc_radix_l2 **l1;
___gc_radix_l2 **pool_head;
___gc_radix_l2 **free_cursor;
___UWORD bucket;
___msection *sec;
int *oom_or_overflow;)
{
  ___UWORD hi = bucket >> ___GC_RADIX_L2_BITS;
  unsigned int lo = ___CAST(unsigned int, bucket & (___GC_RADIX_L2_SIZE - 1u));
  unsigned int hidx = ___CAST(unsigned int, hi & (___GC_RADIX_L1_BUCKETS - 1u));
  ___gc_radix_l2 *l2 = l1[hidx];

  while (l2 != 0)
    {
      if (l2->hi_tag == hi)
        break;
      l2 = l2->next_hash;
    }

  if (l2 == 0)
    {
      if (*free_cursor != 0)
        {
          l2 = *free_cursor;
          *free_cursor = l2->pool_next;
        }
      else
        {
          l2 = ___CAST(___gc_radix_l2*, ___ALLOC_MEM(sizeof (___gc_radix_l2)));
          if (l2 == 0)
            {
              *oom_or_overflow = 1;
              return;
            }
          l2->pool_next = *pool_head;
          *pool_head = l2;
        }

      l2->hi_tag = hi;
      l2->overflow = 0;
      memset (l2->slots, 0, sizeof (l2->slots));
      l2->next_hash = l1[hidx];
      l1[hidx] = l2;
    }

  if (l2->slots[lo].s0 == 0 || l2->slots[lo].s0 == sec)
    l2->slots[lo].s0 = sec;
  else if (l2->slots[lo].s1 == 0 || l2->slots[lo].s1 == sec)
    l2->slots[lo].s1 = sec;
  else
    {
      l2->overflow = 1;
      *oom_or_overflow = 1;
    }
}


___HIDDEN void gc_radix_rebuild
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___msections *ms = ___vms->mem.the_msections_;
  ___gc_radix_l2 **l1 = ___CAST(___gc_radix_l2**, ___vms->mem.section_radix_l1_);
  ___gc_radix_l2 *pool_head = ___CAST(___gc_radix_l2*, ___vms->mem.section_radix_pool_);
  ___gc_radix_l2 *free_cursor = pool_head;
  int ns = (ms != 0) ? ms->nb_sections : 0;
  int i;
  int overflow = 0;
  ___UWORD span_bytes = ___CAST(___UWORD, ___MSECTION_SIZE) * ___WS;

  if (ns <= 0)
    {
      if (l1 != 0)
        memset (l1, 0, ___GC_RADIX_L1_BUCKETS * sizeof (___gc_radix_l2*));
      ___SHARED_MEMORY_BARRIER();
      ___WORD_STORE_RELEASE(&___vms->mem.section_radix_overflow_, 0);
      return;
    }

  if (l1 == 0)
    {
      l1 = ___CAST(___gc_radix_l2**,
                   ___ALLOC_MEM(___GC_RADIX_L1_BUCKETS * sizeof (___gc_radix_l2*)));
      if (l1 == 0)
        {
          ___WORD_STORE_RELEASE(&___vms->mem.section_radix_overflow_, 1);
          return;
        }
      ___vms->mem.section_radix_l1_ = l1;
    }

  memset (l1, 0, ___GC_RADIX_L1_BUCKETS * sizeof (___gc_radix_l2*));

  for (i = 0; i < ns && !overflow; i++)
    {
      ___msection *sec = ms->sections[i];
      ___UWORD lo_addr = ___CAST(___UWORD, sec->base);
      ___UWORD hi_addr = lo_addr + span_bytes - 1u;
      ___UWORD b0 = gc_radix_bucket_of (lo_addr);
      ___UWORD b1 = gc_radix_bucket_of (hi_addr);

      gc_radix_insert_bucket (l1, &pool_head, &free_cursor, b0, sec, &overflow);
      if (!overflow && b1 != b0)
        gc_radix_insert_bucket (l1, &pool_head, &free_cursor, b1, sec, &overflow);
    }

  ___vms->mem.section_radix_pool_ = pool_head;

  /* Publish all initialized L1/L2 entries strictly before readers observe them. */
  ___SHARED_MEMORY_BARRIER();
  ___WORD_STORE_RELEASE(&___vms->mem.section_radix_overflow_, overflow ? 1 : 0);
}


/*
 * O(1) lock-free lookup of the ___msection containing `ptr`, falling back to
 * `find_msection` only if the radix directory is unavailable or overflowed.
 */
___HIDDEN ___msection *gc_radix_lookup_msection
   ___P((___virtual_machine_state ___vms,
         void *ptr),
        (___vms,
         ptr)
___virtual_machine_state ___vms;
void *ptr;)
{
  ___UWORD addr = ___CAST(___UWORD, ptr);
  ___UWORD span_bytes = ___CAST(___UWORD, ___MSECTION_SIZE) * ___WS;
  ___gc_radix_l2 **l1;

  if (!___WORD_LOAD_ACQUIRE(&___vms->mem.section_radix_overflow_) &&
      ___vms->mem.full_compact_radix_dirty_ == 0 &&
      (l1 = ___CAST(___gc_radix_l2**, ___PTR_LOAD_ACQUIRE(&___vms->mem.section_radix_l1_))) != 0)
    {
      ___UWORD bucket = gc_radix_bucket_of (addr);
      ___UWORD hi = bucket >> ___GC_RADIX_L2_BITS;
      unsigned int lo = ___CAST(unsigned int, bucket & (___GC_RADIX_L2_SIZE - 1u));
      unsigned int hidx = ___CAST(unsigned int, hi & (___GC_RADIX_L1_BUCKETS - 1u));
      ___gc_radix_l2 *l2 = l1[hidx];

      while (l2 != 0)
        {
          if (l2->hi_tag == hi)
            {
              ___msection *s0 = l2->slots[lo].s0;
              ___msection *s1 = l2->slots[lo].s1;

              if (s0 != 0 && addr - ___CAST(___UWORD, s0->base) < span_bytes)
                return s0;
              if (s1 != 0 && addr - ___CAST(___UWORD, s1->base) < span_bytes)
                return s1;
              if (!l2->overflow)
                return 0;
              break;
            }
          l2 = l2->next_hash;
        }

      if (l2 == 0)
        return 0;
    }

  /* Fallback: binary search over sorted sections[] protected by ALLOC_MEM_LOCK()
   * so parallel STW on-demand splicing never races with sections[] shifts. */
  {
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var
    ___msection *res = 0;
    ALLOC_MEM_LOCK();
    {
      ___msections *ms = ___vms->mem.the_msections_;
      if (ms != 0 && ms->nb_sections > 0)
        {
          int i = find_msection (ms, ptr);
          if (i >= 0 && i < ms->nb_sections)
            {
              ___msection *s = ms->sections[i];
              if (addr - ___CAST(___UWORD, s->base) < span_bytes)
                res = s;
            }
        }
    }
    ALLOC_MEM_UNLOCK();
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
    return res;
  }
}

/*---------------------------------------------------------------------------*/

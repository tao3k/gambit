/*---------------------------------------------------------------------------*/

/* Constants related to representation of permanent and still objects: */

#ifdef ___USE_HANDLES
#define ___PERM_HANDLE 0
#define ___PERM_BODY 2
#else
#define ___PERM_HANDLE ___PERM_BODY
#define ___PERM_BODY 1
#endif
#define ___PERM_HEADER (___PERM_BODY-1)

#define ___STILL_LINK 0
#define ___STILL_REFCOUNT 1
#define ___STILL_LENGTH 2
#define ___STILL_MARK 3
#ifdef ___USE_HANDLES
#define ___STILL_HANDLE 4
#define ___STILL_BODY 6
#else
#define ___STILL_HANDLE ___STILL_BODY
#define ___STILL_BODY (5+1)/************/
#endif
#define ___STILL_HEADER (___STILL_BODY-1)

#if defined(__STDC_VERSION__) && __STDC_VERSION__ >= 201112L
_Static_assert((___STILL_MARK - ___STILL_BODY) == ___GC_STILL_MARK_BODY_OFFSET,
               "still mark body offset mismatch");
_Static_assert(___sizeof_msection_full(___MSECTION_SIZE) <= ___GC_MSECTION_ALIGN_BYTES,
               "msection full footprint must fit within 1 MiB aligned block");
_Static_assert((offsetof(___msection, base) % (___GC_CARD_WORDS * ___WS)) == 0,
               "msection base must be 64-word card aligned");
#endif


/*---------------------------------------------------------------------------*/

/* Allocation and reclamation of aligned blocks of memory.  */


/*
 * 'alloc_mem_aligned_aux (words, multiplier, modulus, heap)'
 * allocates an aligned block of memory (using '___alloc_mem' when
 * heap is false, and '___alloc_mem_heap' when heap is true).  'words'
 * is the size of the block in words and 'multiplier' and 'modulus'
 * specify its alignment in words.  'multiplier' must be a power of
 * two and 0<=modulus<multiplier.  The pointer returned corresponds to
 * an address that is equal to (i*multiplier+modulus)*sizeof (___WORD)
 * for some 'i'.
 */

___HIDDEN void *alloc_mem_aligned_aux
   ___P((___SIZE_TS words,
         unsigned int multiplier,
         unsigned int modulus,
         ___BOOL heap),
        (words,
         multiplier,
         modulus,
         heap)
___SIZE_TS words;
unsigned int multiplier;
unsigned int modulus;
___BOOL heap;)
{
  void *container; /* pointer to block returned by ___alloc_mem{_heap} */
  unsigned int extra; /* space for alignment to multiplier */

  /* Make sure alignment is sufficient for pointers */

  if (multiplier < sizeof (void*) / ___WS)
    multiplier = sizeof (void*) / ___WS;

  /* How many extra bytes are needed for padding */

  extra = (multiplier * ___WS) - 1;
  if (modulus < sizeof (void*) / ___WS)
    extra += sizeof (void*);

  if (heap)
    container = ___ALLOC_MEM_HEAP(extra + (words+modulus) * ___WS);
  else
    container = ___ALLOC_MEM(extra + (words+modulus) * ___WS);

  if (container == 0)
    return 0;
  else
    {
      void *ptr = ___CAST_VOIDPTR(((___CAST_WORD(container) + extra) &
                                   -___CAST_WORD(multiplier * ___WS)) +
                                  modulus * ___WS);
      void **cptr = ___CAST(void**,
                            (___CAST_WORD(ptr) - ___CAST_WORD(sizeof (void*))) &
                            -___CAST_WORD(sizeof (void*)));

      *cptr = container;
      return ptr;
    }
}


___HIDDEN void *alloc_mem_aligned
   ___P((___SIZE_TS words,
         unsigned int multiplier,
         unsigned int modulus),
        (words,
         multiplier,
         modulus)
___SIZE_TS words;
unsigned int multiplier;
unsigned int modulus;)
{
  return alloc_mem_aligned_aux (words, multiplier, modulus, 0);
}


___HIDDEN void *alloc_mem_aligned_heap
   ___P((___SIZE_TS words,
         unsigned int multiplier,
         unsigned int modulus),
        (words,
         multiplier,
         modulus)
___SIZE_TS words;
unsigned int multiplier;
unsigned int modulus;)
{
  return alloc_mem_aligned_aux (words, multiplier, modulus, 1);
}


/*
 * 'free_mem_aligned (ptr)' reclaims the aligned block of memory 'ptr'
 * that was allocated using 'alloc_mem_aligned'.
 */

___HIDDEN void free_mem_aligned
   ___P((void *ptr),
        (ptr)
void *ptr;)
{
  void **cptr = ___CAST(void**,
                        (___CAST_WORD(ptr) - ___CAST_WORD(sizeof (void*))) &
                        -___CAST_WORD(sizeof (void*)));
  ___FREE_MEM(*cptr);
}


/*
 * 'free_mem_aligned_heap (ptr)' reclaims the aligned block of memory
 * 'ptr' that was allocated using 'alloc_mem_aligned_heap'.
 */

___HIDDEN void free_mem_aligned_heap
   ___P((void *ptr),
        (ptr)
void *ptr;)
{
  void **cptr = ___CAST(void**,
                        (___CAST_WORD(ptr) - ___CAST_WORD(sizeof (void*))) &
                        -___CAST_WORD(sizeof (void*)));
  ___FREE_MEM_HEAP(*cptr);
}


#if !defined(___SINGLE_THREADED_VMS) || !defined(___SINGLE_VM)
#define GLOBAL_MEM_LOCK()   ___MUTEX_LOCK(___GSTATE->mem.global_mem_lock)
#define GLOBAL_MEM_UNLOCK() ___MUTEX_UNLOCK(___GSTATE->mem.global_mem_lock)
#else
#define GLOBAL_MEM_LOCK()
#define GLOBAL_MEM_UNLOCK()
#endif

#ifndef ___SINGLE_THREADED_VMS
#define WARM_POOL_LOCK(vms)   ___MUTEX_LOCK((vms)->mem.warm_pool_lock_)
#define WARM_POOL_UNLOCK(vms) ___MUTEX_UNLOCK((vms)->mem.warm_pool_lock_)
#else
#define WARM_POOL_LOCK(vms)   do { (void)(vms); } while (0)
#define WARM_POOL_UNLOCK(vms) do { (void)(vms); } while (0)
#endif

#if (defined(__APPLE__) || defined(__linux__)) && defined(HAVE_SYS_MMAN_H)
#include <sys/mman.h>
#endif

/* Hardware-derived two-tier warm-pool capacities:
 *   - Hot resident tier: clamp(active_sections / 2, 2, min(soft_cap / 4, 8 * l2_secs))
 *   - Cold decommitted VA tier: min(soft_cap / 4, 8 * l2_secs)
 * Eliminates hardcoded static warm-pool caps across tiny embedded and large
 * server heaps while keeping zero-fault hot reuse proportional to live demand. */
static inline int gc_warm_pool_max_tier_cap
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int l2 = (___vms != 0 && ___vms->mem.l2_sections_ > 0)
           ? ___vms->mem.l2_sections_ : 1;
  int soft = (___vms != 0 && ___vms->mem.soft_cap_sections_ > 0)
             ? ___vms->mem.soft_cap_sections_ : (l2 << 2);
  int cap = l2 << 3;
  int soft_quarter = soft >> 2;
  if (soft_quarter > 0 && cap > soft_quarter)
    cap = soft_quarter;
  if (cap < 2)
    cap = 2;
  return cap;
}

static inline int gc_warm_pool_hot_cap
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int active = (___vms != 0 && ___vms->mem.the_msections_ != 0)
               ? ___vms->mem.the_msections_->nb_sections : 0;
  int max_hot = gc_warm_pool_max_tier_cap (___vms);
  int cap = active >> 1;
  if (cap < 2)
    cap = 2;
  if (cap > max_hot)
    cap = max_hot;
  return cap;
}

___HIDDEN ___VOLATILE ___WORD gc_mmap_1x_aligned_hint = 1;

/*
 * Allocate and free self-aligned power-of-2 ___msection blocks
 * (___GC_MSECTION_ALIGN_BYTES = 1 MiB on 64-bit, 512 KiB on 32-bit) so the
 * write barrier and concurrent SATB marker recover the owning ___msection*
 * and byte card index via a single mask and shift with zero alignment waste.
 *
 * On POSIX systems with anonymous mmap (Linux/macOS), allocate directly via
 * mmap + immediate unaligned prefix/suffix munmap so repeated 1 MiB aligned
 * allocations never fragment malloc/sbrk arenas, while a bounded warm pool
 * (flushed on force_contract and VM teardown) amortizes kernel zero-page
 * faults across cyclic allocation waves.
 */
___HIDDEN ___msection *alloc_msection_aligned_os
   ___P((___BOOL *is_fresh_os_zero_out),
        (is_fresh_os_zero_out)
___BOOL *is_fresh_os_zero_out;)
{
#if (defined(__APPLE__) || defined(__linux__)) && defined(HAVE_SYS_MMAN_H)
  size_t align = ___CAST(size_t, ___GC_MSECTION_ALIGN_BYTES);
#ifdef MAP_ANONYMOUS
  int anon_flags = MAP_PRIVATE | MAP_ANONYMOUS;
#else
  int anon_flags = MAP_PRIVATE | MAP_ANON;
#endif
  void *raw;

  if (___WORD_LOAD_RELAXED(&gc_mmap_1x_aligned_hint) != 0)
    {
      raw = mmap (0, align, PROT_READ | PROT_WRITE, anon_flags, -1, 0);
      if (raw == MAP_FAILED)
        return 0;
      if ((___CAST(___UWORD, raw) & ___CAST(___UWORD, align - 1)) == 0)
        {
          if (is_fresh_os_zero_out != 0)
            *is_fresh_os_zero_out = 1;
          return ___CAST(___msection*, raw);
        }
      munmap (raw, align);
      ___WORD_STORE_RELAXED(&gc_mmap_1x_aligned_hint, 0);
    }

  raw = mmap (0, align * 2, PROT_READ | PROT_WRITE, anon_flags, -1, 0);
  if (raw == MAP_FAILED)
    return 0;
  {
    ___UWORD raw_u = ___CAST(___UWORD, raw);
    ___UWORD aligned_u =
      (raw_u + ___CAST(___UWORD, align - 1)) & ~___CAST(___UWORD, align - 1);
    size_t prefix = ___CAST(size_t, aligned_u - raw_u);
    size_t suffix = align - prefix;
    if (prefix > 0)
      munmap (raw, prefix);
    if (suffix > 0)
      munmap (___CAST(void*, aligned_u + ___CAST(___UWORD, align)), suffix);
    if (is_fresh_os_zero_out != 0)
      *is_fresh_os_zero_out = 1;
    return ___CAST(___msection*, aligned_u);
  }
#elif defined(_POSIX_C_SOURCE) && _POSIX_C_SOURCE >= 200112L
  void *ptr = 0;
  if (posix_memalign (&ptr,
                      ___CAST(size_t, ___GC_MSECTION_ALIGN_BYTES),
                      ___CAST(size_t, ___GC_MSECTION_ALIGN_BYTES)) != 0)
    return 0;
  if (is_fresh_os_zero_out != 0)
    *is_fresh_os_zero_out = 0;
  return ___CAST(___msection*, ptr);
#else
  if (is_fresh_os_zero_out != 0)
    *is_fresh_os_zero_out = 0;
  return ___CAST(___msection*,
                 alloc_mem_aligned_heap
                   (___WORDS(___sizeof_msection_full(___MSECTION_SIZE)),
                    ___GC_MSECTION_ALIGN_WORDS,
                    0));
#endif
}


___HIDDEN void free_msection_aligned_os
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
#if (defined(__APPLE__) || defined(__linux__)) && defined(HAVE_SYS_MMAN_H)
  if (sec != 0)
    munmap (sec, ___CAST(size_t, ___GC_MSECTION_ALIGN_BYTES));
#elif defined(_POSIX_C_SOURCE) && _POSIX_C_SOURCE >= 200112L
  free (sec);
#else
  free_mem_aligned_heap (sec);
#endif
}


___HIDDEN ___msection *alloc_msection_aligned_ex
   ___P((___virtual_machine_state ___vms,
         ___BOOL *is_fresh_os_zero_out),
        (___vms,
         is_fresh_os_zero_out)
___virtual_machine_state ___vms;
___BOOL *is_fresh_os_zero_out;)
{
  ___msection *sec = 0;
  if (___vms != 0)
    {
      WARM_POOL_LOCK(___vms);
      if (___vms->mem.warm_hot_head_ != 0)
        {
          sec = ___vms->mem.warm_hot_head_;
          ___vms->mem.warm_hot_head_ = sec->next;
          ___vms->mem.warm_hot_count_--;
        }
      else if (___vms->mem.warm_cold_head_ != 0)
        {
          sec = ___vms->mem.warm_cold_head_;
          ___vms->mem.warm_cold_head_ = sec->next;
          ___vms->mem.warm_cold_count_--;
        }
      WARM_POOL_UNLOCK(___vms);
    }
  if (sec != 0)
    {
      if (is_fresh_os_zero_out != 0)
        *is_fresh_os_zero_out = 0;
      return sec;
    }
  return alloc_msection_aligned_os (is_fresh_os_zero_out);
}


/* Keep a heap-proportional hot resident tier for zero-fault nursery reuse,
 * and lazily decommit physical OS pages of excess cold-tier warm-pool
 * msections while retaining their 1 MiB self-aligned virtual address mapping
 * (keeping page 0 resident for the intrusive sec->next freelist). */
___HIDDEN void decommit_msection_aligned_os
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
#if (defined(__APPLE__) || defined(__linux__)) && defined(HAVE_SYS_MMAN_H)
  if (sec != 0)
    {
      size_t skip = 16384u; /* >= 16 KiB Apple Silicon / 4 KiB x86-64 page */
      if (___CAST(size_t, ___GC_MSECTION_ALIGN_BYTES) > skip)
        {
          void *body = ___CAST(void*, ___CAST(char*, sec) + skip);
          size_t len = ___CAST(size_t, ___GC_MSECTION_ALIGN_BYTES) - skip;
#if defined(__linux__) && defined(MADV_DONTNEED)
          (void)madvise (body, len, MADV_DONTNEED);
#elif defined(__APPLE__) && defined(MADV_FREE_REUSABLE)
          (void)madvise (body, len, MADV_FREE_REUSABLE);
#elif defined(MADV_FREE)
          (void)madvise (body, len, MADV_FREE);
#endif
        }
    }
#else
  (void)sec;
#endif
}


___HIDDEN void free_msection_aligned_pool
   ___P((___virtual_machine_state ___vms,
         ___msection *sec,
         ___BOOL allow_cache),
        (___vms,
         sec,
         allow_cache)
___virtual_machine_state ___vms;
___msection *sec;
___BOOL allow_cache;)
{
  if (sec == 0)
    return;
  if (allow_cache && ___vms != 0)
    {
      ___BOOL cached = 0;
      ___BOOL try_cold = 0;
      int hot_cap = gc_warm_pool_hot_cap (___vms);
      int cold_cap = gc_warm_pool_max_tier_cap (___vms);
      WARM_POOL_LOCK(___vms);
      if (___vms->mem.warm_hot_count_ < hot_cap)
        {
          sec->next = ___vms->mem.warm_hot_head_;
          ___vms->mem.warm_hot_head_ = sec;
          ___vms->mem.warm_hot_count_++;
          cached = 1;
        }
      else if (___vms->mem.warm_cold_count_ < cold_cap)
        {
          try_cold = 1;
        }
      WARM_POOL_UNLOCK(___vms);
      if (cached)
        return;
      if (try_cold)
        {
          /* Decommit physical pages strictly while sec is thread-private
           * BEFORE exposing it on warm_cold_head_ so no popper can race. */
          decommit_msection_aligned_os (sec);
          WARM_POOL_LOCK(___vms);
          if (___vms->mem.warm_cold_count_ < cold_cap)
            {
              sec->next = ___vms->mem.warm_cold_head_;
              ___vms->mem.warm_cold_head_ = sec;
              ___vms->mem.warm_cold_count_++;
              cached = 1;
            }
          WARM_POOL_UNLOCK(___vms);
          if (cached)
            return;
        }
    }
  free_msection_aligned_os (sec);
}


___HIDDEN void flush_warm_msection_pool
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___msection *hot_list;
  ___msection *cold_list;
  if (___vms == 0)
    return;
  WARM_POOL_LOCK(___vms);
  hot_list = ___vms->mem.warm_hot_head_;
  ___vms->mem.warm_hot_head_ = 0;
  ___vms->mem.warm_hot_count_ = 0;
  cold_list = ___vms->mem.warm_cold_head_;
  ___vms->mem.warm_cold_head_ = 0;
  ___vms->mem.warm_cold_count_ = 0;
  WARM_POOL_UNLOCK(___vms);
  while (hot_list != 0)
    {
      ___msection *next = hot_list->next;
      free_msection_aligned_os (hot_list);
      hot_list = next;
    }
  while (cold_list != 0)
    {
      ___msection *next = cold_list->next;
      free_msection_aligned_os (cold_list);
      cold_list = next;
    }
}


___HIDDEN void trim_warm_msection_pool
   ___P((___virtual_machine_state ___vms,
         int max_hot),
        (___vms,
         max_hot)
___virtual_machine_state ___vms;
int max_hot;)
{
  ___msection *trim_list = 0;
  if (___vms == 0)
    return;
  if (max_hot < 0)
    max_hot = 0;
  WARM_POOL_LOCK(___vms);
  while (___vms->mem.warm_hot_count_ > max_hot && ___vms->mem.warm_hot_head_ != 0)
    {
      ___msection *sec = ___vms->mem.warm_hot_head_;
      ___vms->mem.warm_hot_head_ = sec->next;
      ___vms->mem.warm_hot_count_--;
      sec->next = trim_list;
      trim_list = sec;
    }
  WARM_POOL_UNLOCK(___vms);
  while (trim_list != 0)
    {
      ___msection *next = trim_list->next;
      free_msection_aligned_os (trim_list);
      trim_list = next;
    }
}


/*---------------------------------------------------------------------------*/

/* Allocation of reference counted blocks of memory. */

___HIDDEN void setup_rc
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  rc_head.prev = &rc_head;
  rc_head.next = &rc_head;
  ___AW_INIT_SET (&rc_head.refcount, 1);
  rc_head.data = ___FAL;
}

___HIDDEN void cleanup_rc
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___rc_header *h;

  GLOBAL_MEM_LOCK();

  h = rc_head.next;

  rc_head.prev = &rc_head;
  rc_head.next = &rc_head;

  GLOBAL_MEM_UNLOCK();

  while (h != &rc_head)
    {
      ___rc_header *next = h->next;
      ___FREE_MEM(h);
      h = next;
    }
}


___EXP_FUNC(void*,___alloc_rc_no_register)
   ___P((___SIZE_T bytes),
        (bytes)
___SIZE_T bytes;)
{
  ___rc_header *h = ___CAST(___rc_header*,
                            ___ALLOC_MEM(bytes + sizeof (___rc_header)));

  if (h != 0)
    {
      ___AW_INIT_SET (&h->refcount, 1);
      h->owner_ps = 0;
      h->data = ___FAL;

      return ___CAST_VOIDPTR(h+1);
    }

  return 0;
}


___EXP_FUNC(void,___register_rc)
   ___P((___PSD
         void *ptr),
        (___PSV
         ptr)
___PSDKR
void *ptr;)
{
  ___PSGET
  ___rc_header *h = ___CAST(___rc_header*, ptr) - 1;
  ___rc_header *head = &rc_head;

  ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
  h->owner_ps = ___ps;

  GLOBAL_MEM_LOCK();
  {
    ___rc_header *tail = head->prev;

    h->prev = tail;
    h->next = head;
    head->prev = h;
    tail->next = h;
  }
  GLOBAL_MEM_UNLOCK();
}


___EXP_FUNC(void*,___alloc_rc)
   ___P((___PSD
         ___SIZE_T bytes),
        (___PSV
         bytes)
___PSDKR
___SIZE_T bytes;)
{
  ___PSGET
  void *ptr = ___alloc_rc_no_register (bytes);

  if (ptr != 0) ___register_rc (___PSP ptr);

  return ptr;
}


int ___release_rc_dec
   ___P((void *ptr),
        (ptr)
void *ptr;)
{
  if (ptr == 0)
    return 0;

  {
    ___rc_header *h = ___CAST(___rc_header*,ptr) - 1;
#ifndef ___SINGLE_THREADED_VMS
    return (___AW_FETCH_SUB_ACQ_REL (&h->refcount, 1) == 1);
#else
    ___WORD next = ___AW_LOAD_RELAXED (&h->refcount) - 1;
    ___AW_STORE_RELAXED (&h->refcount, next);
    return (next == 0);
#endif
  }
}


void ___release_rc_free
   ___P((void *ptr),
        (ptr)
void *ptr;)
{
  ___rc_header *h = ___CAST(___rc_header*,ptr) - 1;

  GLOBAL_MEM_LOCK();
  {
    ___rc_header *prev = h->prev;
    ___rc_header *next = h->next;

    next->prev = prev;
    prev->next = next;
  }
  GLOBAL_MEM_UNLOCK();

  ___FREE_MEM(h);
}


___EXP_FUNC(void,___release_rc)
   ___P((void *ptr),
        (ptr)
void *ptr;)
{
  if (___release_rc_dec (ptr))
    ___release_rc_free (ptr);
}


___EXP_FUNC(void,___addref_rc)
   ___P((void *ptr),
        (ptr)
void *ptr;)
{
  if (ptr != 0)
    {
      ___rc_header *h = ___CAST(___rc_header*,ptr) - 1;
#ifndef ___SINGLE_THREADED_VMS
      ___AW_FETCH_ADD_ACQ_REL (&h->refcount, 1);
#else
      ___AW_STORE_RELAXED (&h->refcount, ___AW_LOAD_RELAXED (&h->refcount) + 1);
#endif
    }
}


___EXP_FUNC(int,___refcount_rc)
   ___P((void *ptr),
        (ptr)
void *ptr;)
{
  ___rc_header *h = ___CAST(___rc_header*,ptr) - 1;
  return ___CAST(int, ___AW_LOAD_ACQUIRE (&h->refcount));
}


___EXP_FUNC(___SCMOBJ,___data_rc)
   ___P((void *ptr),
        (ptr)
void *ptr;)
{
  ___rc_header *h = ___CAST(___rc_header*,ptr) - 1;
  return ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &h->data));
}


___EXP_FUNC(void,___gc_satb_barrier_val)
   ___P((___processor_state ___ps,
         ___SCMOBJ old_val),
        ());

___EXP_FUNC(void,___set_data_rc)
   ___P((void *ptr,
         ___SCMOBJ val),
        (ptr,
         val)
void *ptr;
___SCMOBJ val;)
{
  ___rc_header *h = ___CAST(___rc_header*,ptr) - 1;
  ___processor_state owner_ps = h->owner_ps;
  ___processor_state caller_ps = ___PSTATE;
  ___processor_state barrier_ps = (caller_ps != 0) ? caller_ps : owner_ps;
  ___SCMOBJ old_val = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &h->data));

  if (barrier_ps != 0 &&
      ___EXPECT_FALSE(barrier_ps->mem.satb_active_ != 0))
    {
      if (___EXPECT_FALSE(barrier_ps->zero_gc_region_active_ != 0))
        ___gc_satb_barrier_val (barrier_ps, ___FIX(0));
      if (___MEM_ALLOCATED(old_val))
        ___gc_satb_barrier_val (barrier_ps, old_val);
      if (___EXPECT_FALSE(barrier_ps->mem.satb_active_ > 1) &&
          ___MEM_ALLOCATED(val))
        ___gc_satb_barrier_val (barrier_ps, val);
    }

  if (___MEM_ALLOCATED(val))
    {
      if (owner_ps != 0)
        ___WORD_STORE_RELAXED(&owner_ps->mem.local_young_escaped_, 1);
      if (caller_ps != 0 && caller_ps != owner_ps)
        ___WORD_STORE_RELAXED(&caller_ps->mem.local_young_escaped_, 1);
    }

  ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, &h->data), val);
}



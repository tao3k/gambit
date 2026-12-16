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
      void *ptr = ___CAST(void*,
                          (((___CAST(___WORD,container) + extra) &
                            -___CAST(___WORD,multiplier * ___WS)) +
                           modulus * ___WS));
      void **cptr = ___CAST(void**,
                            (___CAST(___WORD,ptr) - ___CAST(___WORD,sizeof (void*))) &
                            -___CAST(___WORD,sizeof (void*)));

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
                        (___CAST(___WORD,ptr) - ___CAST(___WORD,sizeof (void*))) &
                        -___CAST(___WORD,sizeof (void*)));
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
                        (___CAST(___WORD,ptr) - ___CAST(___WORD,sizeof (void*))) &
                        -___CAST(___WORD,sizeof (void*)));
  ___FREE_MEM_HEAP(*cptr);
}


#if (defined(__APPLE__) || defined(__linux__)) && defined(HAVE_SYS_MMAN_H)
#include <sys/mman.h>
#endif

/*
 * Allocate and free self-aligned power-of-2 ___msection blocks
 * (___GC_MSECTION_ALIGN_BYTES = 1 MiB on 64-bit, 512 KiB on 32-bit) so the
 * inline write barrier and concurrent SATB marker recover the owning
 * ___msection* and byte card index via a single mask and shift with zero
 * alignment padding waste.
 *
 * On POSIX systems with anonymous mmap (Linux/macOS), allocate directly via
 * mmap + immediate unaligned prefix/suffix munmap so repeated 1 MiB aligned
 * allocations never fragment malloc/sbrk arenas and munmap returns physical
 * pages to the OS immediately.
 */
___HIDDEN ___msection *alloc_msection_aligned ___PVOID
{
#if (defined(__APPLE__) || defined(__linux__)) && defined(HAVE_SYS_MMAN_H)
  size_t align = ___CAST(size_t, ___GC_MSECTION_ALIGN_BYTES);
#ifdef MAP_ANONYMOUS
  int anon_flags = MAP_PRIVATE | MAP_ANONYMOUS;
#else
  int anon_flags = MAP_PRIVATE | MAP_ANON;
#endif
  void *raw = mmap (0, align, PROT_READ | PROT_WRITE, anon_flags, -1, 0);
  if (raw == MAP_FAILED)
    return 0;
  if ((___CAST(___UWORD, raw) & ___CAST(___UWORD, align - 1)) == 0)
    return ___CAST(___msection*, raw);
  munmap (raw, align);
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
    return ___CAST(___msection*, aligned_u);
  }
#elif defined(_POSIX_C_SOURCE) && _POSIX_C_SOURCE >= 200112L
  void *ptr = 0;
  if (posix_memalign (&ptr,
                      ___CAST(size_t, ___GC_MSECTION_ALIGN_BYTES),
                      ___CAST(size_t, ___GC_MSECTION_ALIGN_BYTES)) != 0)
    return 0;
  return ___CAST(___msection*, ptr);
#else
  return ___CAST(___msection*,
                 alloc_mem_aligned_heap
                   (___WORDS(___sizeof_msection_full(___MSECTION_SIZE)),
                    ___GC_MSECTION_ALIGN_WORDS,
                    0));
#endif
}


___HIDDEN void free_msection_aligned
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


/*---------------------------------------------------------------------------*/

#if !defined(___SINGLE_THREADED_VMS) || !defined(___SINGLE_VM)
#define GLOBAL_MEM_LOCK()   ___MUTEX_LOCK(___GSTATE->mem.global_mem_lock)
#define GLOBAL_MEM_UNLOCK() ___MUTEX_UNLOCK(___GSTATE->mem.global_mem_lock)
#else
#define GLOBAL_MEM_LOCK()
#define GLOBAL_MEM_UNLOCK()
#endif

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

      return ___CAST(void*,h+1);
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
      ___EXPECT_FALSE(barrier_ps->mem.satb_active_ != 0) &&
      ___MEM_ALLOCATED(old_val))
    ___gc_satb_barrier_val (barrier_ps, old_val);

  if (___MEM_ALLOCATED(val))
    {
      if (owner_ps != 0)
        ___WORD_STORE_RELAXED(&owner_ps->mem.local_young_escaped_, 1);
      if (caller_ps != 0 && caller_ps != owner_ps)
        ___WORD_STORE_RELAXED(&caller_ps->mem.local_young_escaped_, 1);
    }

  ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, &h->data), val);
}



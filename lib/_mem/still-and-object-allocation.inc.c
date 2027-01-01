/*---------------------------------------------------------------------------*/

/*
 * '___still_obj_refcount_inc (obj)' increments the reference count of
 * the still object 'obj'.
 */

___EXP_FUNC(void,___still_obj_refcount_inc)
   ___P((___WORD obj),
        (obj)
___WORD obj;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_FETCH_ADD_ACQ_REL(
    ___CAST(___VOLATILE ___WORD*,
            &___BODY0(obj)[___STILL_REFCOUNT-___STILL_BODY]),
    1);
#else
  ___BODY0(obj)[___STILL_REFCOUNT-___STILL_BODY]++;
#endif
}


/*
 * '___still_obj_refcount_dec (obj)' decrements the reference count of
 * the still object 'obj'.
 */

___EXP_FUNC(void,___still_obj_refcount_dec)
   ___P((___WORD obj),
        (obj)
___WORD obj;)
{
#ifndef ___SINGLE_THREADED_VMS
  ___WORD_FETCH_SUB_ACQ_REL(
    ___CAST(___VOLATILE ___WORD*,
            &___BODY0(obj)[___STILL_REFCOUNT-___STILL_BODY]),
    1);
#else
  ___BODY0(obj)[___STILL_REFCOUNT-___STILL_BODY]--;
#endif
}


/*
 * '___still_obj_refcount (obj)' returns the reference count of
 * the still object 'obj'.
 */

___EXP_FUNC(___WORD,___still_obj_refcount)
   ___P((___WORD obj),
        (obj)
___WORD obj;)
{
#ifndef ___SINGLE_THREADED_VMS
  return ___WORD_LOAD_ACQUIRE(
    ___CAST(___VOLATILE ___WORD*,
            &___BODY0(obj)[___STILL_REFCOUNT-___STILL_BODY]));
#else
  return ___BODY0(obj)[___STILL_REFCOUNT-___STILL_BODY];
#endif
}


/*---------------------------------------------------------------------------*/

/*
 * '___alloc_scmobj (___ps, subtype, bytes)' allocates a permanent or
 * still Scheme object (depending on '___ps') of subtype 'subtype'
 * with a body containing 'bytes' bytes, and returns it as an encoded
 * Scheme object.  When '___ps' is NULL, a permanent object is
 * allocated, and when '___ps' is not NULL, a still object is
 * allocated in the heap of that processor's VM.  The initialization
 * of the object's body must be done by the caller.  In the case of
 * still objects this initialization must be done before the next
 * allocation is requested.  The 'refcount' field of still objects is
 * initially 1.  A fixnum error code is returned when there is an
 * error.
 */

___HIDDEN ___WORD alloc_scmobj_perm_locked
   ___P((int subtype,
         ___SIZE_TS bytes),
        (subtype,
         bytes)
int subtype;
___SIZE_TS bytes;)
{
  void *ptr;
  ___WORD *base;
  ___WORD *body;
  ___SIZE_TS words = ___PERM_BODY + ___WORDS(bytes);

  /*
   * Some objects, such as ___sFOREIGN, ___sS64VECTOR, ___sU64VECTOR,
   * ___sF64VECTOR, ___sFLONUM and ___sBIGNUM, must have a body that
   * is aligned on a multiple of 8 on some machines.  Here, we force
   * alignment to a multiple of 8 even if not necessary in all cases
   * because it is typically more efficient due to a better
   * utilization of the cache.
   */

  ptr = alloc_mem_aligned_perm_locked (words,
                                       8>>___LWS,
                                       (-___PERM_BODY)&((8>>___LWS)-1));

  if (ptr == 0)
    return ___FIX(___HEAP_OVERFLOW_ERR);

  base = ___CAST(___WORD*,ptr);
  body = base + ___PERM_BODY;

#ifdef ___USE_HANDLES
  base[___PERM_HANDLE] = ___CAST(___WORD,body);
#endif

  ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, &base[___PERM_HEADER]),
                        ___MAKE_HD(bytes, subtype, ___PERM));

#if ___tPAIR != ___tSUBTYPED
  if (subtype == ___sPAIR) return ___PAIR_FROM_BODY(body);
#endif

#ifndef ___NAN_BOXING
#if  ___tFLONUM != ___tSUBTYPED
  if (subtype == ___sFLONUM) return ___FLONUM_FROM_BODY(body);
#endif
#endif

#if ___tSTRUCTURE != ___tSUBTYPED
  if (subtype == ___sSTRUCTURE) return ___STRUCTURE_FROM_BODY(body);
#endif

#if ___tVECTOR != ___tSUBTYPED
  if (subtype == ___sVECTOR) return ___VECTOR_FROM_BODY(body);
#endif

  return ___SUBTYPED_FROM_BODY(body);
}


___HIDDEN ___WORD alloc_scmobj_perm
   ___P((int subtype,
         ___SIZE_TS bytes),
        (subtype,
         bytes)
int subtype;
___SIZE_TS bytes;)
{
  ___WORD obj;

  GLOBAL_MEM_LOCK();
  obj = alloc_scmobj_perm_locked (subtype, bytes);
  GLOBAL_MEM_UNLOCK();

  return obj;
}


___HIDDEN ___WORD alloc_scmobj_still_ex
   ___P((___processor_state ___ps,
         int subtype,
         ___SIZE_TS bytes,
         ___BOOL allow_gc),
        (___ps,
         subtype,
         bytes,
         allow_gc)
___processor_state ___ps;
int subtype;
___SIZE_TS bytes;
___BOOL allow_gc;)
{
  void *ptr;
  ___WORD *base;
  ___WORD *body;
  ___SIZE_TS payload_words = ___WORDS(bytes);
  ___SIZE_TS bitmap_words =
    (gc_still_subtype_supports_card_bitmap (subtype) &&
     payload_words >= ___GC_STILL_BITMAP_MIN_WORDS)
    ? gc_still_bitmap_words (payload_words)
    : 0;
  ___SIZE_TS words = ___STILL_BODY + payload_words + bitmap_words;
  ___SIZE_TS words_including_deferred = words + words_still_objs_deferred;

#ifdef CALL_GC_FREQUENTLY
  if (allow_gc && --___gc_calls_to_punt < 0) goto invoke_gc;
#endif

  if (words_including_deferred <= ___MAX_STILL_DEFERRED)
    {
      /*
       * Allocate the still object and defer its accounting at the VM
       * level.
       */

      /*
       * Some objects, such as ___sFOREIGN, ___sS64VECTOR,
       * ___sU64VECTOR, ___sF64VECTOR, ___sFLONUM and ___sBIGNUM, must
       * have a body that is aligned on a multiple of 8 on some
       * machines.  Here, we force alignment to a multiple of 8 even
       * if not necessary in all cases because it is typically more
       * efficient due to a better utilization of the cache.
       */

      if ((ptr = alloc_mem_aligned_heap (words,
                                         8>>___LWS,
                                         (-___STILL_BODY)&((8>>___LWS)-1)))
          == 0)
        {
          /*
           * Couldn't allocate the still object (probably the C heap is full).
           */

          return ___FIX(___HEAP_OVERFLOW_ERR);
        }

      words_still_objs_deferred = words_including_deferred;
    }
  else
    {
      ___BOOL did_gc = 0;

      /*
       * The space for the still object (and the deferred previous
       * ones) is considerable, so the availability of the space must
       * be checked at the VM level.  The VM's memory allocation lock
       * must be acquired to ensure correct bookkeeping.
       */

      ALLOC_MEM_LOCK();

      if (!allow_gc || words_including_deferred <= compute_free_heap_space_approximately())
        {
          /*
           * There is sufficient free heap space, or caller forbids GC
           * (e.g. rest-param handler spilling unframed stack args before
           * jumping to ##rest-param-check-heap).
           */

          gc_occupied_words_still_store
            (___VMSTATE_FROM_PSTATE(___ps),
             gc_occupied_words_still_load (___VMSTATE_FROM_PSTATE(___ps)) + words_including_deferred);

          ALLOC_MEM_UNLOCK();

          /*
           * Flush previously allocated deferred young stills into this
           * processor's VM-charged young still ledger.
           */

          words_young_still_objs += words_still_objs_deferred;
          words_still_objs_deferred = 0;
        }
      else
        {
          /*
           * There is insufficient free heap space, so call GC.
           * resize_heap validates demand_still = occupied_words_still + words
           * without pre-charging unallocated words into occupied_words_still.
           */

          ALLOC_MEM_UNLOCK();

#ifdef CALL_GC_FREQUENTLY
        invoke_gc:
#endif

          if (___garbage_collect (___PSP words))
            return ___FIX(___HEAP_OVERFLOW_ERR);

          did_gc = 1;
        }

      /*
       * Allocate the still object.  See comments above for other call
       * to alloc_mem_aligned_heap.
       */

      if ((ptr = alloc_mem_aligned_heap (words,
                                         8>>___LWS,
                                         (-___STILL_BODY)&((8>>___LWS)-1)))
          == 0)
        {
          /*
           * Couldn't allocate the still object (probably the C heap is full).
           * On the fast no-GC path, roll back the tentative VM charge for
           * `words` (preserving any already-allocated deferred young stills);
           * on the post-GC path, resize_heap kept occupied_words_still and
           * heap_size pure so zero rollback is required.
           */

          if (!did_gc)
            {
              ALLOC_MEM_LOCK();

              gc_occupied_words_still_store
                (___VMSTATE_FROM_PSTATE(___ps),
                 gc_occupied_words_still_load (___VMSTATE_FROM_PSTATE(___ps)) - words);

              ALLOC_MEM_UNLOCK();
            }

          return ___FIX(___HEAP_OVERFLOW_ERR);
        }

      if (did_gc)
        {
          ALLOC_MEM_LOCK();

          gc_occupied_words_still_store
            (___VMSTATE_FROM_PSTATE(___ps),
             gc_occupied_words_still_load (___VMSTATE_FROM_PSTATE(___ps)) + words);
          heap_size += words;

          ALLOC_MEM_UNLOCK();
        }

      /* Credit this processor's young still occupancy once allocation succeeds. */
      words_young_still_objs += words;
    }

  /* Initialize still object and publish onto the processor's young still list. */

  base = ___CAST(___WORD*,ptr);
  body = base + ___STILL_BODY;

  if (___subtype_has_scmobj_ptrs(subtype))
    {
      /*
       * Scrub pointer-bearing still-object slots before publishing on
       * young_still_objs so GC never scans uninitialized C heap garbage.
       */
      ___SIZE_TS i;

      for (i = 0; i < payload_words; i++)
        body[i] = ___FIX(0);
    }

  if (bitmap_words > 0)
    memset (body + payload_words, 0, bitmap_words * ___WS);

  base[___STILL_LINK] = young_still_objs;
  young_still_objs = ___CAST(___WORD,base);
  /* Only pointer-bearing young stills can ever reference core-private movable
   * nursery objects; leaf stills (strings/bytevectors/f64vectors/foreigns)
   * keep local_young_escaped_ clean so per-core zero-STW local nursery
   * collection continues unblocked. */
  if (___subtype_has_scmobj_ptrs(subtype))
    {
      ___ps->mem.young_still_has_ptrs_ = 1;
      ___WORD_STORE_RELAXED(&___ps->mem.local_young_escaped_, 1);
    }
  base[___STILL_REFCOUNT] = 1;
  base[___STILL_LENGTH] = words;
  ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]),
                        ___STILL_YOUNG_CLEAN);

  /*
   * Phantom external-memory pacing (Hazard H13): advance Concurrent SATB Major
   * pacing budget on still/___sFOREIGN allocations so FFI resource bursts
   * trigger timely mature reclamation even without movable heap churn.
   */
  if (nb_msections_mature > 0)
    {
      ___SIZE_TS pacing_delta =
        words + ((subtype == ___sFOREIGN) ? ___GC_FOREIGN_PHANTOM_WORDS : 0);
      ___WORD_FETCH_ADD_ACQ_REL(
        &___VMSTATE_FROM_PSTATE(___ps)->mem.minor_young_words_since_major_,
        ___CAST(___WORD, pacing_delta));
    }

#ifdef ___USE_HANDLES
  base[___STILL_HANDLE] = ___CAST(___WORD,body);
#endif

  ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, &base[___STILL_HEADER]),
                        ___MAKE_HD(bytes, subtype, ___STILL));

  /* Return tagged reference to still object. */

#if ___tPAIR != ___tSUBTYPED
  if (subtype == ___sPAIR) return ___PAIR_FROM_BODY(body);
#endif

#ifndef ___NAN_BOXING
#if ___tFLONUM != ___tSUBTYPED
  if (subtype == ___sFLONUM) return ___FLONUM_FROM_BODY(body);
#endif
#endif

#if ___tSTRUCTURE != ___tSUBTYPED
  if (subtype == ___sSTRUCTURE) return ___STRUCTURE_FROM_BODY(body);
#endif

#if ___tVECTOR != ___tSUBTYPED
  if (subtype == ___sVECTOR) return ___VECTOR_FROM_BODY(body);
#endif

  return ___SUBTYPED_FROM_BODY(body);
}


___EXP_FUNC(___WORD,___alloc_scmobj)
   ___P((___processor_state ___ps,
         int subtype,
         ___SIZE_TS bytes),
        (___ps,
         subtype,
         bytes)
___processor_state ___ps;
int subtype;
___SIZE_TS bytes;)
{
  if (___ps == NULL)
    return alloc_scmobj_perm (subtype, bytes);
  if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
    {
      ___EXT(___zero_gc_region_trap) (___ps, ___ZERO_GC_VIOLATION_ALLOC);
      return ___FIX(___HEAP_OVERFLOW_ERR);
    }
  if (___EXPECT_FALSE(___ps->zero_gc_region_depth_ > 0))
    {
      ___ps->zero_gc_violations_++;
      return ___FIX(___HEAP_OVERFLOW_ERR);
    }
  if (subtype == ___sWEAK)
    ___ps->mem.young_weak_alloc_ = 1;
  return alloc_scmobj_still_ex (___ps, subtype, bytes, 1);
}


/* Allocate a young still object without triggering GC; used by rest-param
 * handlers to spill unframed stack arguments when remaining ___CONS pairs
 * would exceed ___MSECTION_FUDGE right before ##rest-param-check-heap. */
___SCMOBJ ___alloc_scmobj_no_gc
   ___P((___processor_state ___ps,
         int subtype,
         ___SIZE_TS bytes),
        (___ps,
         subtype,
         bytes)
___processor_state ___ps;
int subtype;
___SIZE_TS bytes;)
{
  if (___EXPECT_FALSE(___ps->zero_gc_region_active_ != 0))
    {
      ___EXT(___zero_gc_region_trap) (___ps, ___ZERO_GC_VIOLATION_ALLOC);
      return ___FIX(___HEAP_OVERFLOW_ERR);
    }
  if (___EXPECT_FALSE(___ps->zero_gc_region_depth_ > 0))
    {
      ___ps->zero_gc_violations_++;
      return ___FIX(___HEAP_OVERFLOW_ERR);
    }
  if (subtype == ___sWEAK)
    ___ps->mem.young_weak_alloc_ = 1;
  return alloc_scmobj_still_ex (___ps, subtype, bytes, 0);
}


___EXP_FUNC(___SCMOBJ,___release_scmobj)
   ___P((___SCMOBJ obj),
        (obj)
___SCMOBJ obj;)
{
  if (___MEM_ALLOCATED(obj) &&
      ___HD_TYP(___HEADER(obj)) == ___STILL)
    ___still_obj_refcount_dec (obj);
  return obj;
}


/*
 * '___make_pair (___ps, car, cdr)' creates a Scheme pair having the
 * values 'car' and 'cdr' in its CAR and CDR fields.  The 'car' and
 * 'cdr' arguments must not be movable objects and any still object
 * must be reachable some other way or have a nonzero refcount.  A
 * permanent or still object is allocated, depending on '___ps'.  When
 * '___ps' is NULL, a permanent object is allocated, and when '___ps'
 * is not NULL, a still object is allocated in the heap of that
 * processor.  The 'refcount' field of still objects is initially 1.
 * A fixnum error code is returned when there is an error.
 */

___EXP_FUNC(___WORD,___make_pair)
   ___P((___processor_state ___ps,
         ___WORD car,
         ___WORD cdr),
        (___ps,
         car,
         cdr)
___processor_state ___ps;
___WORD car;
___WORD cdr;)
{
  ___WORD obj = ___alloc_scmobj (___ps, ___sPAIR, ___PAIR_SIZE<<___LWS);

  if (!___FIXNUMP(obj))
    {
      ___CAR_FIELD(obj) = car;
      ___CDR_FIELD(obj) = cdr;
    }

  return obj;
}


/*
 * '___make_vector (___ps, length, init)' creates a Scheme vector of
 * length 'length' and initialized with the value 'init'.  The 'init'
 * argument must not be a movable object and if it is a still object
 * it must be reachable some other way or have a nonzero refcount.  A
 * permanent or still object is allocated, depending on '___ps'.  When
 * '___ps' is NULL, a permanent object is allocated, and when '___ps'
 * is not NULL, a still object is allocated in the heap of that
 * processor.  The 'refcount' field of still objects is initially 1.
 * A fixnum error code is returned when there is an error.
 */

___EXP_FUNC(___WORD,___make_vector)
   ___P((___processor_state ___ps,
         ___SIZE_TS length,
         ___WORD init),
        (___ps,
         length,
         init)
___processor_state ___ps;
___SIZE_TS length;
___WORD init;)
{
  if (length > ___CAST(___WORD,___LMASK >> (___LF+___LWS)))
    return ___FIX(___HEAP_OVERFLOW_ERR);
  else
    {
      ___WORD obj = ___alloc_scmobj (___ps, ___sVECTOR, length<<___LWS);

      if (!___FIXNUMP(obj))
        {
          int i;
          for (i=0; i<length; i++)
            ___VECTORELEM(obj, i) = init;
        }

      return obj;
    }
}



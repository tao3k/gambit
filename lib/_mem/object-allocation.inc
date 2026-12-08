#line 1491 ___MEM_SOURCE_FILE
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

___HIDDEN ___WORD alloc_scmobj_perm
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

#ifdef ___GAMBIT_DEV_RESTORE_PROBE
  ___dev_restore_census_native("permanent-scmobj");
#endif
  ptr = alloc_mem_aligned_perm (words,
                                8>>___LWS,
                                (-___PERM_BODY)&((8>>___LWS)-1));

  if (ptr == 0)
    return ___FIX(___HEAP_OVERFLOW_ERR);

  base = ___CAST(___WORD*,ptr);
  body = base + ___PERM_BODY;

#ifdef ___USE_HANDLES
  base[___PERM_HANDLE] = ___CAST(___WORD,body);
#endif

  base[___PERM_HEADER] = ___MAKE_HD(bytes, subtype, ___PERM);

#if ___tPAIR != ___tSUBTYPED
  if (subtype == ___sPAIR) return ___PAIR_FROM_BODY(body);
#endif

#ifndef ___NAN_BOXING
#if  ___tFLONUM != ___tSUBTYPED
  if (subtype == ___sFLONUM) return ___FLONUM_FROM_BODY(body);
#endif
#endif

#if ___tVECTOR != ___tSUBTYPED
  if (subtype == ___sVECTOR) return ___VECTOR_FROM_BODY(body);
#endif

  return ___SUBTYPED_FROM_BODY(body);
}


___HIDDEN ___WORD alloc_scmobj_still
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
  ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
  void *ptr;
  ___WORD *base;
  ___WORD *body;
  ___SIZE_TS payload_words = ___WORDS(bytes);
  ___SIZE_TS card_words = 0;
  ___SIZE_TS words;
#ifndef ___USE_HANDLES
  if (payload_words >= ___STILL_CARD_MIN_WORDS &&
      still_subtype_supports_card_map(subtype))
    card_words = still_card_bitmap_words_for_payload(payload_words);
#endif
  words = ___STILL_BODY + payload_words + card_words;

#ifdef CALL_GC_FREQUENTLY
  if (--___gc_calls_to_punt < 0) goto invoke_gc;
#endif

  if (words <= ___ps->mem.local_still_credit_ &&
      ___EXPECT_TRUE(___WORD_LOAD_RELAXED(&vm->mem.phantom_gc_needed_) == 0))
    {
      /* Fast path: consume processor-private recycled still-word credit
       * (already accounted in occupied_words_still_; zero lock/atomic). */
#ifdef ___GAMBIT_DEV_RESTORE_PROBE
      ___dev_restore_census_native("still-scmobj");
#endif
      if ((ptr = alloc_mem_aligned_heap_ps (___ps,
                                            words,
                                            8>>___LWS,
                                            (-___STILL_BODY)&((8>>___LWS)-1)))
          == 0)
        return ___FIX(___HEAP_OVERFLOW_ERR);

      ___ps->mem.local_still_credit_ -= words;
    }
  else if (words <= still_words_budget &&
           ___EXPECT_TRUE(___WORD_LOAD_RELAXED(&vm->mem.phantom_gc_needed_) == 0))
    {
      /*
       * Fast path: consume from this processor's pre-reserved still-object
       * budget without acquiring ALLOC_MEM_LOCK(). The budget is already
       * accounted in reserved_words_still, preserving exact heap bounds.
       */

#ifdef ___GAMBIT_DEV_RESTORE_PROBE
      ___dev_restore_census_native("still-scmobj");
#endif
      if ((ptr = alloc_mem_aligned_heap_ps (___ps,
                                            words,
                                            8>>___LWS,
                                            (-___STILL_BODY)&((8>>___LWS)-1)))
          == 0)
        {
          /*
           * Couldn't allocate the still object (probably the C heap is full).
           */

          return ___FIX(___HEAP_OVERFLOW_ERR);
        }

      still_words_budget -= words;
      words_still_objs_deferred += words;
    }
  else
    {
      /*
       * Settle this processor's prior still-object reservation and reserve
       * space for this allocation plus a bounded prefetch chunk to amortize
       * ALLOC_MEM_LOCK() contention across high core counts.
       */
      ___SIZE_TS prev_reserved;
      ___SIZE_TS avail;
      int tried_local_gc = 0;

      /* Amp-1 Cut 1A+: Proactive processor-local young-still recycle BEFORE
       * taking ALLOC_MEM_LOCK() once deferred young-still churn reaches 128 KiB
       * (~25-50 medium objects, fitting 100% inside still_local_free_[] cap=128
       * to eliminate concurrent slab-lock and munmap/mmap kernel contention!). */
      if (___ps->mem.local_young_escaped_ == 0 &&
          ___ps->mem.local_still_escaped_ == 0 &&
          words_still_objs_deferred >= (___MSECTION_SIZE >> 3) &&
          try_local_young_still_gc(___ps, words))
        {
          if (words <= still_words_budget)
            {
              if ((ptr = alloc_mem_aligned_heap_ps (___ps,
                                                    words,
                                                    8>>___LWS,
                                                    (-___STILL_BODY)&((8>>___LWS)-1)))
                  == 0)
                return ___FIX(___HEAP_OVERFLOW_ERR);
              still_words_budget -= words;
              words_still_objs_deferred += words;
              goto init_still_obj_now;
            }
          if (words <= ___ps->mem.local_still_credit_)
            {
              ___ps->mem.local_still_credit_ -= words;
              goto alloc_still_storage_now;
            }
          tried_local_gc = 1;
        }

    retry_still_alloc:
      ALLOC_MEM_LOCK();

      amp_drain_reclaimed_still_locked(___ps, vm);

      prev_reserved = words_still_objs_deferred + still_words_budget;
      if (reserved_words_still >= prev_reserved)
        reserved_words_still -= prev_reserved;
      else
        reserved_words_still = 0;
      ___GC_OCCUPIED_STILL_STORE(
        occupied_words_still,
        ___GC_OCCUPIED_STILL_LOAD(occupied_words_still) + words_still_objs_deferred);
      words_still_objs_deferred = 0;
      still_words_budget = 0;

      if (___EXPECT_FALSE(___WORD_LOAD_RELAXED(&vm->mem.phantom_gc_needed_) != 0) &&
          ___ps == ___PSTATE &&
          ___lifecycle_gc_admitted(___ps) &&
          !vm->lifecycle->cleanup[___PROCESSOR_ID(___ps, vm)].draining)
        {
          ___WORD expected_ph = 1;
          if (___WORD_CAS_ACQUIRE(&vm->mem.phantom_gc_needed_, expected_ph, 0))
            {
              ALLOC_MEM_UNLOCK();
              if (___garbage_collect(___PSP words))
                return ___FIX(___HEAP_OVERFLOW_ERR);
              ___lifecycle_drain(___ps);
              goto alloc_still_storage_now;
            }
        }

      avail = compute_free_heap_space_approximately();

      if (words <= avail)
        {
          /*
           * There is sufficient free heap space, so no need to call GC.
           */
          ___SIZE_TS rem = avail - words;
          ___SIZE_TS extra = 0;
          if (rem > 0)
            {
              ___SIZE_TS cap = rem / (2 * vm->processor_count + 2);
              ___SIZE_TS chunk = (___MSECTION_SIZE >> 2);
              extra = cap < chunk ? cap : chunk;
              if (extra < words)
                {
                  ___SIZE_TS target = (words <= ((___SIZE_TS)-1) / 4) ? (4 * words) : rem;
                  ___SIZE_TS floor_extra = rem < target ? rem : target;
                  extra = floor_extra < chunk ? floor_extra : chunk;
                }
            }

          ___GC_OCCUPIED_STILL_STORE(
            occupied_words_still,
            ___GC_OCCUPIED_STILL_LOAD(occupied_words_still) + words);
          reserved_words_still += extra;
          still_words_budget = extra;

          ALLOC_MEM_UNLOCK();
#ifndef ___DISABLE_GENERATIONAL_GC
          if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0 && ___ps->primlock_depth == 0))
            gc_major_pace_alloc_words(___ps, words + extra);
#endif
        }
      else
        {
          /*
           * There is insufficient free heap space, so call GC.
           */

          ALLOC_MEM_UNLOCK();

#ifdef CALL_GC_FREQUENTLY
        invoke_gc:
#endif

          /* Native release callbacks have an owner service, not a running
           * Scheme activation. No nested collective can wait on this round.
           * Return allocation failure before losing any initialization debt. */
          if (___ps != ___PSTATE || !___lifecycle_gc_admitted(___ps)
              || vm->lifecycle->cleanup[___PROCESSOR_ID(___ps,vm)].draining)
            return ___FIX(___HEAP_OVERFLOW_ERR);
          /* Phase A.2.3 + Amp-1 Cut 1A: try independent processor-local young-still GC
           * first (zero global STW barrier, zero ALLOC_MEM_LOCK!). When local credit
           * covers this request directly, bypass retry_still_alloc entirely. */
          if (!tried_local_gc && try_local_young_still_gc(___ps, words))
            {
              if (words <= ___ps->mem.local_still_credit_)
                {
                  ___ps->mem.local_still_credit_ -= words;
                  goto alloc_still_storage_now;
                }
              tried_local_gc = 1;
              goto retry_still_alloc;
            }
          if (___garbage_collect (___PSP words))
            return ___FIX(___HEAP_OVERFLOW_ERR);
        }

    alloc_still_storage_now:
      /*
       * Allocate the still object.  See comments above for other call
       * to alloc_mem_aligned_heap.
       */

#ifdef ___GAMBIT_DEV_RESTORE_PROBE
      ___dev_restore_census_native("still-scmobj");
#endif
      if ((ptr = alloc_mem_aligned_heap_ps (___ps,
                                            words,
                                            8>>___LWS,
                                            (-___STILL_BODY)&((8>>___LWS)-1)))
          == 0)
        {
          /*
           * Couldn't allocate the still object (probably the C heap is full).
           * Refund this request once. A reservation resize_heap already
           * withdrew is not refunded here, because that path returns before
           * this allocation.
           */

          {
            int refunded = 0;
            long occupied;

            ALLOC_MEM_LOCK();
            occupied = (long)___GC_OCCUPIED_STILL_LOAD(occupied_words_still);
            if (___still_refund_once(&refunded,&occupied,(long)words))
              ___GC_OCCUPIED_STILL_STORE(occupied_words_still, (___SIZE_TS)occupied);
            ALLOC_MEM_UNLOCK();
          }

          return ___FIX(___HEAP_OVERFLOW_ERR);
        }
    }

  /* Initialize still object and add it to the young_still_objs list
   * (non-pointer subtypes stay clean and never dirty vm->mem.still_dirty_any_). */
init_still_obj_now:

  base = ___CAST(___WORD*,ptr);
  body = base + ___STILL_BODY;

  {
    int has_ptrs = ___conc_still_subtype_needs_scrub(
      ___CAST(unsigned int, subtype),
      ___CAST(unsigned int, ___sFOREIGN));
    /* Zero-scrub pointer-bearing still payloads to immediate fixnum 0 before
     * publishing the header and linking onto the still list so a concurrent
     * GC safepoint can never observe stale reused heap words in any slot. */
    if (has_ptrs && payload_words > 0)
      memset(body, 0, ___CAST(___SIZE_T, payload_words) * ___WS);

#ifdef ___USE_HANDLES
    base[___STILL_LINK] = still_objs;
    still_objs = ___CAST(___WORD,base);
    base[___STILL_REFCOUNT] = 1;
    base[___STILL_LENGTH] = words;
    base[___STILL_MARK] = 0;
    base[___STILL_HANDLE] = ___CAST(___WORD,body);
#else
    base[___STILL_LINK] = young_still_objs;
    young_still_objs = ___CAST(___WORD,base);
    base[___STILL_REFCOUNT] = 1;
    base[___STILL_LENGTH] = words;
    base[___STILL_MARK] = 0;
    base[___STILL_DIRTY] = ___STILL_FLAG_YOUNG | (card_words > 0 ? ___STILL_FLAG_CARD_MAP : 0);
    if (card_words > 0)
      memset(base + words - card_words, 0, ___CAST(___SIZE_T, card_words) * ___WS);
#endif
    words_still_objs_young += words;

    /* If young_still_objs_ are escaped (not scanned by movable-only local GC),
     * allocating a pointer-bearing still object that C callers may populate
     * directly conservatively flags the current movable nursery as escaped. */
    if (___ps->mem.local_still_escaped_ != 0 && has_ptrs)
      ___ps->mem.local_young_escaped_ = 1;
  }

  base[___STILL_HEADER] = ___MAKE_HD(bytes, subtype, ___STILL);

  /* Return tagged reference to still object. */

#if ___tPAIR != ___tSUBTYPED
  if (subtype == ___sPAIR) return ___PAIR_FROM_BODY(body);
#endif

#ifndef ___NAN_BOXING
#if ___tFLONUM != ___tSUBTYPED
  if (subtype == ___sFLONUM) return ___FLONUM_FROM_BODY(body);
#endif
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
  else
    return alloc_scmobj_still (___ps, subtype, bytes);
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


/* End internal memory fragment. */

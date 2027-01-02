___HIDDEN void determine_will_executability
   ___P((___PSD
         ___WORD list),
        (___PSV
         list)
___PSDKR
___WORD list;)
{
  ___PSGET
  while (___UNTAG(list) != 0)
    {
      ___WORD* will_body = ___UNTAG(list) + ___SUBTYPED_BODY;
      ___WORD will_head = will_body[-1];
      ___WORD testator;

      ___WORD *unmarked_body; /* used by the UNMARKED macro */
      int unmarked_typ;

      if (___TESTTYPE(will_head, ___FORW)) /* was will forwarded? */
        will_body = ___BODY0_AS(will_head,___FORW);

      list = will_body[___WILL_NEXT];

      testator = will_body[___WILL_TESTATOR];

      if (___MEM_ALLOCATED(testator) &&
          UNMARKED(testator)) /* testator was not marked? */
        {
          /*
           * All paths to testator object from roots pass through
           * weak references, so mark will as executable.
           */

          will_body[___WILL_NEXT] = list | ___EXECUTABLE_WILL;
        }
    }
}


static inline void gc_will_dirty_if_surv_testator
   ___P((___virtual_machine_state ___vms,
         ___WORD *will_body),
        (___vms,
         will_body)
___virtual_machine_state ___vms;
___WORD *will_body;)
{
  if ((___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0) &&
      ___HD_TYP(will_body[-1]) == ___MOVABLE1)
    {
      ___WORD t = will_body[___WILL_TESTATOR];
      if (___MEM_ALLOCATED(t) && ___HD_TYP(___BODY0(t)[-1]) == ___MOVABLE0)
        {
          ___msection *wsec =
            (___vms->mem.custom_msection_alloc_ == 0)
            ? ___CAST(___msection*, ___CAST(___UWORD, will_body - 1) & ~___GC_MSECTION_ALIGN_MASK)
            : gc_radix_lookup_msection (___vms, will_body - 1);
          if (wsec != 0 && (wsec->gc_gen == 1 || ___U8_LOAD_ACQUIRE(&wsec->gc_role) == 1 || ___U8_LOAD_ACQUIRE(&wsec->gc_role) == 3))
            gc_dirty_mature_range (___vms, wsec, will_body + ___WILL_TESTATOR, will_body + ___WILL_TESTATOR + 1);
        }
    }
}


___HIDDEN void process_wills_from
   ___P((___PSD
         ___processor_state src_ps),
        (___PSV
         src_ps)
___PSDKR
___processor_state src_ps;)
{
  ___PSGET
  ___WORD* tail_exec;
  ___WORD* tail_nonexec;
  ___WORD curr;

#ifdef ENABLE_CONSISTENCY_CHECKS
  reference_location = IN_WILL_LIST;
#endif

  determine_will_executability (___PSP src_ps->mem.nonexecutable_wills_);

  /*
   * Finish scanning the wills whose testator object remains to be
   * marked.
   *
   * The wills that have become executable are also transferred from
   * the nonexecutable wills list to the executable wills list.
   */

  tail_exec = &src_ps->mem.executable_wills_;
  curr = *tail_exec;

  while (___UNTAG(curr) != 0)
    {
      ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(curr));

      mark_array (___PSP &will, 1);

      *tail_exec = ___TAG(___SUBTYPED_TO_START(will),___EXECUTABLE_WILL);
      tail_exec = &___BODY0_AS(will,___tSUBTYPED)[___WILL_NEXT];
      curr = *tail_exec;
      if (curr & ___UNMARKED_TESTATOR_WILL)
        {
          mark_array (___PSP tail_exec+___WILL_TESTATOR, 1); /* mark testator object */
          gc_will_dirty_if_surv_testator (___VMSTATE_FROM_PSTATE(___ps), tail_exec);
        }
    }

  tail_nonexec = &src_ps->mem.nonexecutable_wills_;
  curr = *tail_nonexec;

  while (___UNTAG(curr) != 0)
    {
      ___WORD will = ___SUBTYPED_FROM_START(___UNTAG(curr));

      mark_array (___PSP &will, 1);

      if (___BODY0_AS(will,___tSUBTYPED)[___WILL_NEXT] & ___EXECUTABLE_WILL)
        {
          /* move will to executable will list */

          *tail_exec = ___TAG(___SUBTYPED_TO_START(will),___EXECUTABLE_WILL);
          tail_exec = &___BODY0_AS(will,___tSUBTYPED)[___WILL_NEXT];
          curr = *tail_exec;
          if (curr & ___UNMARKED_TESTATOR_WILL)
            {
              mark_array (___PSP tail_exec+___WILL_TESTATOR, 1); /* mark testator object */
              gc_will_dirty_if_surv_testator (___VMSTATE_FROM_PSTATE(___ps), tail_exec);
            }
        }
      else
        {
          /* leave will in nonexecutable will list */

          *tail_nonexec = ___TAG(___SUBTYPED_TO_START(will),0);
          tail_nonexec = &___BODY0_AS(will,___tSUBTYPED)[___WILL_NEXT];
          curr = *tail_nonexec;
          if (curr & ___UNMARKED_TESTATOR_WILL)
            {
              mark_array (___PSP tail_nonexec+___WILL_TESTATOR, 1); /* mark testator object */
              gc_will_dirty_if_surv_testator (___VMSTATE_FROM_PSTATE(___ps), tail_nonexec);
            }
        }
    }

  *tail_exec = ___TAG(0,___EXECUTABLE_WILL);
  *tail_nonexec = ___TAG(0,0);
}


___HIDDEN void process_wills
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  process_wills_from (___PSP ___ps);
}


#ifdef ___GC_HASH_TABLE_REHASH_EAGERLY
#ifdef ___GC_HASH_TABLE_REHASH_LAZILY
#error "Define either ___GC_HASH_TABLE_REHASH_EAGERLY or ___GC_HASH_TABLE_REHASH_LAZILY"
#endif
#else
#ifndef ___GC_HASH_TABLE_REHASH_LAZILY
#ifdef ___SINGLE_THREADED_VMS
#define ___GC_HASH_TABLE_REHASH_LAZILY
#else
#define ___GC_HASH_TABLE_REHASH_EAGERLY
#endif
#endif
#endif


#define GCHT_REHASH_STORE_SLOT(body_ptr, idx, val) \
  do { \
    ___WORD ___grs_v = (val); \
    ___VOLATILE ___WORD *___grs_p = \
      ___CAST(___VOLATILE ___WORD*, &(body_ptr)[(idx)]); \
    if (___MEM_ALLOCATED(___grs_v)) \
      ___WORD_STORE_RELEASE(___grs_p, ___grs_v); \
    else \
      ___WORD_STORE_RELAXED(___grs_p, ___grs_v); \
  } while (0)

___HIDDEN void gc_hash_table_rehash_in_situ
   ___P((___SCMOBJ ht),
        (ht)
___SCMOBJ ht;)
{
  ___WORD* body = ___BODY_AS(ht,___tSUBTYPED);
  ___SIZE_TS words = ___HD_WORDS(body[-1]);
  int size2 = words - ___GCHASHTABLE_KEY0;
  ___WORD flags =
#ifndef ___SINGLE_THREADED_VMS
    ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &body[___GCHASHTABLE_FLAGS]));
#else
    body[___GCHASHTABLE_FLAGS];
#endif
  int i;

  if (!___FIXZEROP(___FIXAND(flags,
                             ___FIX(___GCHASHTABLE_FLAG_UNION_FIND))))
    {
      /*
       * Replace entry values that are parent links by the key of
       * their parent.
       */

      for (i=size2-2; i>=0; i-=2)
        {
          ___SCMOBJ val = body[i+___GCHASHTABLE_VAL0];
          if (___FIXNUMP(val)) /* parent links are encoded as fixnums */
            GCHT_REHASH_STORE_SLOT(
              body,
              i+___GCHASHTABLE_VAL0,
              body[___INT(val)+___GCHASHTABLE_KEY0]);
        }
    }

  if (___FIXZEROP(___FIXAND(flags,
                            ___FIX(___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS))))
    {
      /*
       * Free deleted entries and mark key field of all active
       * entries.
       */

      for (i=size2-2; i>=0; i-=2)
        {
          ___WORD key = body[i+___GCHASHTABLE_KEY0];
          if (key == ___DELETED)
            {
              GCHT_REHASH_STORE_SLOT(body, i+___GCHASHTABLE_KEY0, ___UNUSED);
              ___WORD_STORE_RELAXED(
                ___CAST(___VOLATILE ___WORD*, &body[___GCHASHTABLE_FREE]),
                ___FIXADD(body[___GCHASHTABLE_FREE], ___FIX(1)));
            }
          else if (key != ___UNUSED)
            ___WORD_STORE_RELAXED(
              ___CAST(___VOLATILE ___WORD*, &body[i+___GCHASHTABLE_KEY0]),
              ___MEM_ALLOCATED_SET(key));
        }

      /*
       * Move the active entries.
       */

      for (i=size2-2; i>=0; i-=2)
        {
          ___WORD key = body[i+___GCHASHTABLE_KEY0];

          if (___MEM_ALLOCATED(key))
            {
              /* this is an active entry that has not been moved yet */

              ___SCMOBJ val = body[i+___GCHASHTABLE_VAL0];
              ___SCMOBJ obj;
              int probe2;
              int step2;

              GCHT_REHASH_STORE_SLOT(body, i+___GCHASHTABLE_KEY0, ___UNUSED);
              GCHT_REHASH_STORE_SLOT(body, i+___GCHASHTABLE_VAL0, ___UNUSED);

            chain_non_mem_alloc:
              key = ___MEM_ALLOCATED_CLEAR(key); /* recover true encoding */
              ___GCHASHTABLE_HASH_STEP(probe2, step2, key, size2>>1);
              probe2 <<= 1;
              step2 <<= 1;

            next_non_mem_alloc:
              obj = body[probe2+___GCHASHTABLE_KEY0];

              if (obj == ___UNUSED)
                {
                  /* storing into an unused entry */

                  GCHT_REHASH_STORE_SLOT(body, probe2+___GCHASHTABLE_KEY0, key);
                  GCHT_REHASH_STORE_SLOT(body, probe2+___GCHASHTABLE_VAL0, val);
                }
              else if (___MEM_ALLOCATED(obj))
                {
                  /* storing into an active entry */

                  GCHT_REHASH_STORE_SLOT(body, probe2+___GCHASHTABLE_KEY0, key);
                  key = obj;
                  obj = body[probe2+___GCHASHTABLE_VAL0];
                  GCHT_REHASH_STORE_SLOT(body, probe2+___GCHASHTABLE_VAL0, val);
                  val = obj;
                  goto chain_non_mem_alloc; /* now move overwritten entry */
                }
              else
                {
                  /* an entry has been moved here, so keep looking */

                  probe2 -= step2;
                  if (probe2 < 0)
                    probe2 += size2;
                  goto next_non_mem_alloc;
                }
            }
        }
    }
  else
    {
      /*
       * Free deleted entries and mark key field of all active
       * entries.
       */

      for (i=size2-2; i>=0; i-=2)
        {
          ___WORD key = body[i+___GCHASHTABLE_KEY0];
          if (key == ___DELETED)
            {
              GCHT_REHASH_STORE_SLOT(body, i+___GCHASHTABLE_KEY0, ___UNUSED);
              ___WORD_STORE_RELAXED(
                ___CAST(___VOLATILE ___WORD*, &body[___GCHASHTABLE_FREE]),
                ___FIXADD(body[___GCHASHTABLE_FREE], ___FIX(1)));
            }
          else if (key != ___UNUSED)
            GCHT_REHASH_STORE_SLOT(
              body,
              i+___GCHASHTABLE_KEY0,
              ___MEM_ALLOCATED_CLEAR(key));
        }

      /*
       * Move the active entries.
       */

      for (i=size2-2; i>=0; i-=2)
        {
          ___WORD key = body[i+___GCHASHTABLE_KEY0];

          if (key != ___UNUSED && !___MEM_ALLOCATED(key))
            {
              /* this is an active entry that has not been moved yet */

              ___SCMOBJ val = body[i+___GCHASHTABLE_VAL0];
              ___SCMOBJ obj;
              int probe2;
              int step2;

              GCHT_REHASH_STORE_SLOT(body, i+___GCHASHTABLE_KEY0, ___UNUSED);
              GCHT_REHASH_STORE_SLOT(body, i+___GCHASHTABLE_VAL0, ___UNUSED);

            chain_mem_alloc:
              key = ___MEM_ALLOCATED_SET(key); /* recover true encoding */
              ___GCHASHTABLE_HASH_STEP(probe2, step2, key, size2>>1);
              probe2 <<= 1;
              step2 <<= 1;

            next_mem_alloc:
              obj = body[probe2+___GCHASHTABLE_KEY0];

              if (obj == ___UNUSED)
                {
                  /* storing into an unused entry */

                  GCHT_REHASH_STORE_SLOT(body, probe2+___GCHASHTABLE_KEY0, key);
                  GCHT_REHASH_STORE_SLOT(body, probe2+___GCHASHTABLE_VAL0, val);
                }
              else if (!___MEM_ALLOCATED(obj))
                {
                  /* storing into an active entry */

                  GCHT_REHASH_STORE_SLOT(body, probe2+___GCHASHTABLE_KEY0, key);
                  key = obj;
                  obj = body[probe2+___GCHASHTABLE_VAL0];
                  GCHT_REHASH_STORE_SLOT(body, probe2+___GCHASHTABLE_VAL0, val);
                  val = obj;
                  goto chain_mem_alloc; /* now move overwritten entry */
                }
              else
                {
                  /* an entry has been moved here, so keep looking */

                  probe2 -= step2;
                  if (probe2 < 0)
                    probe2 += size2;
                  goto next_mem_alloc;
                }
            }
        }
    }

  /* Publish all relocated key/value slots with release ordering and clear
   * KEY_MOVED | REHASHING via CAS so any concurrent cursor-unpin decrement
   * in the upper cursor-count bits is preserved. */
#ifndef ___SINGLE_THREADED_VMS
  {
    ___VOLATILE ___WORD *flags_ptr =
      ___CAST(___VOLATILE ___WORD*, &body[___GCHASHTABLE_FLAGS]);
    ___WORD clear_mask =
      ___FIXNOT(___FIX(___GCHASHTABLE_FLAG_KEY_MOVED |
                       ___GCHASHTABLE_FLAG_REHASHING));
    ___WORD old_flags;
    ___WORD new_flags;

    do
      {
        old_flags = ___WORD_LOAD_RELAXED(flags_ptr);
        new_flags = ___FIXAND(old_flags, clear_mask);
      }
    while (___COMPARE_AND_SWAP_WORD(flags_ptr, old_flags, new_flags) != old_flags);
  }
#else
  body[___GCHASHTABLE_FLAGS] =
    ___FIXAND(body[___GCHASHTABLE_FLAGS],
              ___FIXNOT(___FIX(___GCHASHTABLE_FLAG_KEY_MOVED |
                               ___GCHASHTABLE_FLAG_REHASHING)));
#endif
}



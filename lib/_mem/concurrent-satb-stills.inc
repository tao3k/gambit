/*---------------------------------------------------------------------------*/

/*
 * Concurrent SATB Major GC per-processor mature still-object mark-bit clearing,
 * parallel Bloom/bounds indexing, and refcount > 0 root seeding.
 */

static inline void major_still_bloom_or_atomic
   ___P((___virtual_machine_state ___vms,
         unsigned int word_idx,
         uint64_t mask),
        (___vms,
         word_idx,
         mask)
___virtual_machine_state ___vms;
unsigned int word_idx;
uint64_t mask;)
{
  ___gc_atomic_u64_fetch_or_release (
    &___vms->mem.major_still_bloom_[word_idx],
    ___CAST(___U64, mask));
}


/* Parallel per-processor still Bloom & bounds publication (offloaded from IM_SYNC1). */
___HIDDEN void major_im_publish_still_bloom_for_ps
   ___P((___virtual_machine_state ___vms,
         ___processor_state src_ps),
        (___vms,
         src_ps)
___virtual_machine_state ___vms;
___processor_state src_ps;)
{
  ___WORD *base = ___CAST(___WORD*, src_ps->mem.still_objs_);
  ___UWORD lo = ~___CAST(___UWORD, 0);
  ___UWORD hi = 0;

  while (base != 0)
    {
      ___UWORD ba = ___CAST(___UWORD, base);
      uint64_t sh = ___conc_still_bloom_hash (___CAST(uint64_t, ba));
      if (ba < lo) lo = ba;
      if (ba > hi) hi = ba;
      major_still_bloom_or_atomic (___vms, ___conc_bloom_word_idx (sh), ___conc_bloom_mask (sh));
      base = ___CAST(___WORD*, base[___STILL_LINK]);
    }
  src_ps->mem.still_bloom_lo_ = lo;
  src_ps->mem.still_bloom_hi_ = hi;
}


/* O(P) merge of per-processor still bounds once all processors finish IM_SYNC1. */
___HIDDEN void major_im_finalize_still_bloom_coord
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int np = ___vms->processor_count;
  int p;
  ___UWORD lo = ~___CAST(___UWORD, 0);
  ___UWORD hi = 0;

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      if (ps->mem.still_bloom_lo_ <= ps->mem.still_bloom_hi_)
        {
          if (ps->mem.still_bloom_lo_ < lo) lo = ps->mem.still_bloom_lo_;
          if (ps->mem.still_bloom_hi_ > hi) hi = ps->mem.still_bloom_hi_;
        }
    }

  if (lo <= hi)
    {
      ___vms->mem.major_still_lo_ = lo;
      ___vms->mem.major_still_span_ = (hi - lo) + 1u;
    }
  else
    {
      ___vms->mem.major_still_lo_ = 0;
      ___vms->mem.major_still_span_ = 0;
    }
  ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.major_still_bloom_ready_, 1);
}


___HIDDEN void major_im_publish_still_bloom_parallel
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int is_coord = (___PROCESSOR_ID(___ps, ___vms) == ___sync_coordinator_id(___vms));

  major_im_publish_still_bloom_for_ps (___vms, ___ps);
  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          major_im_publish_still_bloom_for_ps (___vms, ___PSTATE_FROM_PROCESSOR_ID(k, ___vms));
    }
}

static void major_seed_refcnt_stills_for_ps
   ___P((___processor_state dst_ps, ___processor_state src_ps),
        (dst_ps, src_ps)
___processor_state dst_ps; ___processor_state src_ps;)
{
  ___WORD *base = ___CAST(___WORD*, src_ps->mem.still_objs_);
  while (base != 0)
    {
      ___WORD refcnt =
#ifndef ___SINGLE_THREADED_VMS
        ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &base[___STILL_REFCOUNT]));
#else
        base[___STILL_REFCOUNT];
#endif
      if (refcnt > 0)
        {
          ___VOLATILE ___WORD *mp =
            ___CAST(___VOLATILE ___WORD*, &base[___STILL_MARK]);
          if ((___WORD_FETCH_OR_RELEASE(mp, ___STILL_MAJOR_MARK_BIT) &
               ___STILL_MAJOR_MARK_BIT) == 0)
            {
              if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(base[___STILL_HEADER])))
                major_local_push (dst_ps,
                                  ___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY,
                                         ___tSUBTYPED));
            }
        }
      base = ___CAST(___WORD*, base[___STILL_LINK]);
    }
}


___HIDDEN void major_seed_refcnt_stills_parallel
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int is_coord = (___PROCESSOR_ID(___ps, ___vms) == ___sync_coordinator_id(___vms));

  major_seed_refcnt_stills_for_ps (___ps, ___ps);
  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          major_seed_refcnt_stills_for_ps (___ps, ___PSTATE_FROM_PROCESSOR_ID(k, ___vms));
    }
  major_flush_local_mark_buf (___ps);
}


static void major_clear_stills_for_ps
   ___P((___processor_state dst_ps, ___processor_state src_ps),
        (dst_ps, src_ps)
___processor_state dst_ps; ___processor_state src_ps;)
{
  ___WORD *base = ___CAST(___WORD*, src_ps->mem.still_objs_);
  while (base != 0)
    {
      ___WORD refcnt =
#ifndef ___SINGLE_THREADED_VMS
        ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &base[___STILL_REFCOUNT]));
#else
        base[___STILL_REFCOUNT];
#endif
      base[___STILL_MARK] &= ~___CAST(___WORD, ___STILL_MAJOR_MARK_BIT);
      if (refcnt > 0)
        {
          base[___STILL_MARK] |= ___STILL_MAJOR_MARK_BIT;
          if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(base[___STILL_HEADER])))
            major_local_push (dst_ps,
                              ___TAG(base + ___STILL_BODY - ___REFERENCE_TO_BODY,
                                     ___tSUBTYPED));
        }
      base = ___CAST(___WORD*, base[___STILL_LINK]);
    }
  src_ps->mem.still_major_bits_clean_ = 0;
}


/* Parallel Initial Mark bitmap clear + externally-refcounted mature still seeding. */
___HIDDEN void major_initial_mark_clear_parallel
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int id = ___PROCESSOR_ID(___ps, ___vms);
  int is_coord = (id == ___sync_coordinator_id(___vms));
  int active_n = ___sync_active_count(___vms);
  int active_rank = ___sync_active_rank(___vms, id);
  int mature_n = ___vms->mem.nb_msections_mature_;
  ___msection *sec;
  int sec_idx;

  if (___vms->mem.the_msections_ != 0 && active_n > 0 && active_rank >= 0)
    {
      sec = ___vms->mem.the_msections_->head;
      for (sec_idx = 0; sec_idx < mature_n && sec != 0; sec_idx++, sec = sec->next)
        {
          if ((sec_idx % active_n) == active_rank)
            {
              if (sec->major_mark_bits_clean == 0)
                gc_major_mark_bits_clear (sec);
              sec->major_mark_bits_clean = 0;
            }
        }
    }

  /* Clear major mark bits on mature stills; immediately seed refcount > 0 stills. */
  major_clear_stills_for_ps (___ps, ___ps);

  if (is_coord)
    {
      int k;
      int np = ___vms->processor_count;
      for (k = 0; k < np; k++)
        if (!___sync_processor_active(___vms, k))
          major_clear_stills_for_ps (___ps, ___PSTATE_FROM_PROCESSOR_ID(k, ___vms));
    }

  major_flush_local_mark_buf (___ps);
}

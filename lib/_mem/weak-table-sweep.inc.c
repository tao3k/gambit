/*---------------------------------------------------------------------------*/

/*
 * GC hash table weak-entry cleanup and forwarding repair during STW cleanup.
 */

/*
 * Card-granularity Phase-2 weak-entry sweep for a large ___STILL ___sWEAK GC
 * hash table tagged with `MATURE_CLEAN | ___STILL_DIRTY_CARDS` during Minor GC.
 * Visits only `(key, val)` pairs overlapping dirty 64-word cards in the tail
 * bitmap, repairs moved young keys/values, deletes dead young entries, and
 * retains strictly those card bits still holding Beltway survivor references.
 */
___HIDDEN void process_still_gcht_dirty_cards
   ___P((___PSD
         ___WORD *sbase,
         ___WORD *body,
         ___SIZE_TS words,
         int flags),
        (___PSV
         sbase,
         body,
         words,
         flags)
___PSDKR
___WORD *sbase;
___WORD *body;
___SIZE_TS words;
int flags;)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  ___BOOL track_surv =
    (___vms->mem.minor_surv_enabled_ != 0 || ___vms->mem.nb_msections_survivor_ != 0);
  ___BOOL weak_k =
    ((flags & (___GCHASHTABLE_FLAG_WEAK_KEYS | ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS)) ==
     (___GCHASHTABLE_FLAG_WEAK_KEYS | ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS));
  ___BOOL weak_v = ((flags & ___GCHASHTABLE_FLAG_WEAK_VALS) != 0);
  ___SIZE_TS offset = gc_still_card_offset (body);
  ___SIZE_TS n = gc_still_bitmap_words (words);
  ___UWORD *end = gc_still_bitmap_end (sbase);
  ___SIZE_TS bw;
  ___SIZE_TS retained_cards = 0;

  if (sbase[___STILL_LENGTH] < ___STILL_BODY + words + n)
    n = (sbase[___STILL_LENGTH] > ___STILL_BODY + words)
        ? (sbase[___STILL_LENGTH] - (___STILL_BODY + words))
        : 0;

  for (bw = 0; bw < n; bw++)
    {
      ___UWORD *map = end - 1 - bw;
      ___UWORD bits = *map;
      ___UWORD keep = 0;
      unsigned int bit = 0;
      if (bits == 0)
        continue;
      for (; bits != 0; bits >>= 1, bit++)
        if ((bits & 1u) != 0)
          {
            ___SIZE_TS card = bw * ___WORD_WIDTH + ___CAST(___SIZE_TS, bit);
            ___SIZE_TS lo = (card != 0) ? (card * ___GC_CARD_WORDS - offset) : 0;
            ___SIZE_TS hi = (card + 1) * ___GC_CARD_WORDS - offset;
            ___SIZE_TS pair_lo;
            ___SIZE_TS pair_hi;
            ___SIZE_TS pi;
            if (lo >= words)
              break;
            if (lo < ___GCHASHTABLE_KEY0)
              lo = ___GCHASHTABLE_KEY0;
            if (hi > words)
              hi = words;
            if (lo >= hi)
              continue;
            pair_lo = lo - ((lo - ___GCHASHTABLE_KEY0) & 1);
            pair_hi = hi + ((hi - ___GCHASHTABLE_KEY0) & 1);
            if (pair_hi > words)
              pair_hi = words;
            for (pi = pair_lo; pi + 1 < pair_hi; pi += 2)
              {
                ___WORD *unmarked_body;
                int unmarked_typ;
                ___WORD key = body[pi];
                ___WORD val = body[pi + 1];
                ___BOOL dead = 0;

                if (weak_k && ___MEM_ALLOCATED(key))
                  {
                    ___WORD khead = ___BODY0(key)[-1];
                    if (___TESTTYPE(khead, ___FORW))
                      {
                        key = ___TAG(___UNTAG_AS(khead, ___FORW), ___TYP(key));
                        body[pi] = key;
                        flags |= ___GCHASHTABLE_FLAG_KEY_MOVED;
                      }
                    else if (UNMARKED(key))
                      dead = 1;
                  }
                if (!dead && weak_v && ___MEM_ALLOCATED(val))
                  {
                    ___WORD vhead = ___BODY0(val)[-1];
                    if (___TESTTYPE(vhead, ___FORW))
                      {
                        val = ___TAG(___UNTAG_AS(vhead, ___FORW), ___TYP(val));
                        body[pi + 1] = val;
                      }
                    else if (UNMARKED(val))
                      dead = 1;
                  }
                if (dead)
                  {
                    body[pi] = ___DELETED;
                    body[pi + 1] = ___UNUSED;
                    body[___GCHASHTABLE_COUNT] =
                      ___FIXSUB(body[___GCHASHTABLE_COUNT], ___FIX(1));
                    flags |= ___GCHASHTABLE_FLAG_ENTRY_DELETED;
                  }
              }
            if (track_surv)
              {
                ___SIZE_TS idx;
                for (idx = lo; idx < hi; idx++)
                  {
                    ___WORD sv = body[idx];
                    if (___MEM_ALLOCATED(sv) &&
                        ___HD_TYP(___BODY0(sv)[-1]) == ___MOVABLE0)
                      {
                        keep |= ___CAST(___UWORD, 1) << bit;
                        retained_cards++;
                        break;
                      }
                  }
              }
          }
      *map = keep;
    }

  if (flags & ___GCHASHTABLE_FLAG_SCHEME_INDEX)
    flags &= ~___GCHASHTABLE_FLAG_KEY_MOVED;
  body[___GCHASHTABLE_FLAGS] = ___FIX(flags);

  /* Clear the transient Phase-1->Phase-2 DIRTY_CARDS marker back to CLEAN,
   * then re-arm dirty card state iff survivor references remain. */
  gc_still_mark_mature_dirty_flags_atomic (sbase, ___STILL_MATURE_CLEAN);
  gc_still_finalize_retained_cards (___ps, sbase, words, retained_cards);
}


___HIDDEN void process_gc_hash_tables
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___WORD curr = reached_gc_hash_tables;

  while (curr != ___GCHASHTABLE_LIST_END)
    {
      ___WORD* body = ___CAST(___WORD*,curr);
      ___SIZE_TS words = ___HD_WORDS(body[-1]);
      int flags = ___INT(body[___GCHASHTABLE_FLAGS]);
      int i;

      curr = body[___GCHASHTABLE_NEXT];

      body[___GCHASHTABLE_NEXT] = ___FIX(0);

      if ((___VMSTATE_FROM_PSTATE(___ps)->mem.gc_is_minor_ == ___GC_MODE_MINOR ||
           ___VMSTATE_FROM_PSTATE(___ps)->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX) &&
          ___HD_TYP(body[-1]) == ___STILL)
        {
          ___WORD *sbase = body - ___STILL_BODY;
          if ((sbase[___STILL_MARK] & (3 | ___STILL_DIRTY_CARDS)) ==
              (___STILL_MATURE_CLEAN | ___STILL_DIRTY_CARDS))
            {
              process_still_gcht_dirty_cards (___PSP sbase, body, words, flags);
              continue;
            }
        }

      if (((___GCHASHTABLE_FLAG_WEAK_KEYS | ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS)
           & flags) ==
          (___GCHASHTABLE_FLAG_WEAK_KEYS | ___GCHASHTABLE_FLAG_MEM_ALLOC_KEYS))
        {
          if (flags & ___GCHASHTABLE_FLAG_WEAK_VALS)
            {
              /* GC hash table is weak on keys and on values. */
              for (i=words-2; i>=___GCHASHTABLE_KEY0; i-=2)
                {
                  ___WORD *unmarked_body;
                  int unmarked_typ;

                  ___WORD key = body[i];
                  ___WORD val = body[i+1];

                  if (___MEM_ALLOCATED(key))
                    {
                      ___WORD key_head = ___BODY0(key)[-1];

                      if (___TESTTYPE(key_head, ___FORW))
                        {
                          if (___MEM_ALLOCATED(val))
                            {
                              ___WORD val_head = ___BODY0(val)[-1];

                              if (___TESTTYPE(val_head, ___FORW))
                                {
                                  body[i] =
                                    ___TAG(___UNTAG_AS(key_head, ___FORW),
                                           ___TYP(key));
                                  body[i+1] =
                                    ___TAG(___UNTAG_AS(val_head, ___FORW),
                                           ___TYP(val));
                                  flags |= ___GCHASHTABLE_FLAG_KEY_MOVED;
                                }
                              else if (UNMARKED(val))
                                {
                                  body[i] = ___DELETED;
                                  body[i+1] = ___UNUSED;
                                  body[___GCHASHTABLE_COUNT] =
                                    ___FIXSUB(body[___GCHASHTABLE_COUNT],
                                              ___FIX(1));
                                  flags |= ___GCHASHTABLE_FLAG_ENTRY_DELETED;
                                }
                              else
                                {
                                  body[i] =
                                    ___TAG(___UNTAG_AS(key_head, ___FORW),
                                           ___TYP(key));
                                  flags |= ___GCHASHTABLE_FLAG_KEY_MOVED;
                                }
                            }
                          else
                            {
                              body[i] =
                                ___TAG(___UNTAG_AS(key_head, ___FORW),
                                       ___TYP(key));
                              flags |= ___GCHASHTABLE_FLAG_KEY_MOVED;
                            }
                        }
                      else if (UNMARKED(key))
                        {
                          body[i] = ___DELETED;
                          body[i+1] = ___UNUSED;
                          body[___GCHASHTABLE_COUNT] =
                            ___FIXSUB(body[___GCHASHTABLE_COUNT],___FIX(1));
                          flags |= ___GCHASHTABLE_FLAG_ENTRY_DELETED;
                        }
                      else
                        {
                          if (___MEM_ALLOCATED(val))
                            {
                              ___WORD val_head = ___BODY0(val)[-1];

                              if (___TESTTYPE(val_head, ___FORW))
                                {
                                  body[i+1] =
                                    ___TAG(___UNTAG_AS(val_head, ___FORW),
                                           ___TYP(val));
                                }
                              else if (UNMARKED(val))
                                {
                                  body[i] = ___DELETED;
                                  body[i+1] = ___UNUSED;
                                  body[___GCHASHTABLE_COUNT] =
                                    ___FIXSUB(body[___GCHASHTABLE_COUNT],
                                              ___FIX(1));
                                  flags |= ___GCHASHTABLE_FLAG_ENTRY_DELETED;
                                }
                            }
                        }
                    }
                  else
                    {
                      if (___MEM_ALLOCATED(val))
                        {
                          ___WORD val_head = ___BODY0(val)[-1];

                          if (___TESTTYPE(val_head, ___FORW))
                            {
                              body[i+1] =
                                ___TAG(___UNTAG_AS(val_head, ___FORW),
                                       ___TYP(val));
                            }
                          else if (UNMARKED(val))
                            {
                              body[i] = ___DELETED;
                              body[i+1] = ___UNUSED;
                              body[___GCHASHTABLE_COUNT] =
                                ___FIXSUB(body[___GCHASHTABLE_COUNT],
                                          ___FIX(1));
                              flags |= ___GCHASHTABLE_FLAG_ENTRY_DELETED;
                            }
                        }
                    }
                }
            }
          else
            {
              /* GC hash table is weak on keys only. */
              for (i=words-2; i>=___GCHASHTABLE_KEY0; i-=2)
                {
                  ___WORD *unmarked_body;
                  int unmarked_typ;

                  ___WORD key = body[i];

                  if (___MEM_ALLOCATED(key))
                    {
                      ___WORD head = ___BODY0(key)[-1];

                      if (___TESTTYPE(head, ___FORW))
                        {
                          body[i] = ___TAG(___UNTAG_AS(head, ___FORW),
                                           ___TYP(key));
                          flags |= ___GCHASHTABLE_FLAG_KEY_MOVED;
                        }
                      else if (UNMARKED(key))
                        {
                          body[i] = ___DELETED;
                          body[i+1] = ___UNUSED;
                          body[___GCHASHTABLE_COUNT] =
                            ___FIXSUB(body[___GCHASHTABLE_COUNT],___FIX(1));
                          flags |= ___GCHASHTABLE_FLAG_ENTRY_DELETED;
                        }
                    }
                }
            }
        }
      else
        {
          if (flags & ___GCHASHTABLE_FLAG_WEAK_VALS)
            {
              /* GC hash table is weak on values only. */
              for (i=words-2; i>=___GCHASHTABLE_KEY0; i-=2)
                {
                  ___WORD *unmarked_body;
                  int unmarked_typ;

                  ___WORD val = body[i+1];

                  if (___MEM_ALLOCATED(val))
                    {
                      ___WORD head = ___BODY0(val)[-1];

                      if (___TESTTYPE(head, ___FORW))
                        {
                          body[i+1] = ___TAG(___UNTAG_AS(head, ___FORW),
                                             ___TYP(val));
                        }
                      else if (UNMARKED(val))
                        {
                          body[i] = ___DELETED;
                          body[i+1] = ___UNUSED;
                          body[___GCHASHTABLE_COUNT] =
                            ___FIXSUB(body[___GCHASHTABLE_COUNT],___FIX(1));
                          flags |= ___GCHASHTABLE_FLAG_ENTRY_DELETED;
                        }
                    }
                }
            }
        }

      /* A Scheme hash is stable for an unchanged key across GC. */
      if (flags & ___GCHASHTABLE_FLAG_SCHEME_INDEX)
        flags &= ~___GCHASHTABLE_FLAG_KEY_MOVED;

      body[___GCHASHTABLE_FLAGS] = ___FIX(flags);
      if ((___VMSTATE_FROM_PSTATE(___ps)->mem.minor_surv_enabled_ != 0 ||
           ___VMSTATE_FROM_PSTATE(___ps)->mem.nb_msections_survivor_ != 0) &&
          (___HD_TYP(body[-1]) == ___MOVABLE1 || ___HD_TYP(body[-1]) == ___STILL))
        {
          int wi;
          ___BOOL has_surv = 0;
          for (wi = ___CAST(int, words) - 2; wi >= ___GCHASHTABLE_KEY0; wi -= 2)
            {
              ___WORD wk = body[wi];
              ___WORD wv = body[wi + 1];
              if ((___MEM_ALLOCATED(wk) && ___HD_TYP(___BODY0(wk)[-1]) == ___MOVABLE0) ||
                  (___MEM_ALLOCATED(wv) && ___HD_TYP(___BODY0(wv)[-1]) == ___MOVABLE0))
                {
                  has_surv = 1;
                  break;
                }
            }
          if (has_surv)
            {
              if (___HD_TYP(body[-1]) == ___MOVABLE1)
                {
                  ___virtual_machine_state wvms = ___VMSTATE_FROM_PSTATE(___ps);
                  ___msection *wsec =
                    (wvms->mem.custom_msection_alloc_ == 0)
                    ? ___CAST(___msection*, ___CAST(___UWORD, body - 1) & ~___GC_MSECTION_ALIGN_MASK)
                    : gc_radix_lookup_msection (wvms, body - 1);
                  if (wsec != 0 && (wsec->gc_gen == 1 || ___U8_LOAD_ACQUIRE(&wsec->gc_role) == 1 || ___U8_LOAD_ACQUIRE(&wsec->gc_role) == 3))
                    gc_dirty_mature_range (wvms, wsec, body - 1, body + words);
                }
              else
                {
                  ___WORD *sbase = body - ___STILL_BODY;
                  if (gc_still_try_mark_mature_dirty_from_clean (sbase))
                    gc_record_retained_still_hint (___ps, sbase);
                }
            }
        }
    }
}

/*---------------------------------------------------------------------------*/

/*---------------------------------------------------------------------------*/

/*
 * GC hash table weak-entry cleanup and forwarding repair during STW cleanup.
 */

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
                  if (wsec != 0 && (wsec->gc_gen == 1 || wsec->gc_role == 1 || wsec->gc_role == 3))
                    gc_dirty_mature_range (wvms, wsec, body - 1, body + words);
                }
              else
                {
                  ___WORD *sbase = body - ___STILL_BODY;
                  sbase[___STILL_MARK] =
                    (sbase[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_DIRTY;
                  ___ps->mem.still_surv_retained_ = 1;
                }
            }
        }
    }
}

/*---------------------------------------------------------------------------*/

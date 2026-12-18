/*---------------------------------------------------------------------------*/

/* Parallel O(dirty) mature remembered-set scanning during Minor GC. */

static inline ___BOOL subtype_is_pure_pointer_array (int subtype)
{
  return subtype == ___sVECTOR ||
         subtype == ___sPAIR ||
         subtype == ___sRATNUM ||
         subtype == ___sCPXNUM ||
         subtype == ___sSTRUCTURE ||
         subtype == ___sBOXVALUES ||
         subtype == ___sPROMISE;
}


/*
 * Scan all dirty 64-word cards in mature sections owned by this processor
 * (partitioned by sec_idx % np == id, guaranteeing zero cross-core races on
 * multi-card objects such as GC hash tables, wills, or large vectors).
 */
___HIDDEN void scan_dirty_mature_cards
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int id = ___PROCESSOR_ID(___ps, ___vms);
  int active_n = ___sync_active_count(___vms);
  int active_rank = ___sync_active_rank(___vms, id);
  int mature_n = ___vms->mem.nb_msections_mature_;
  ___msection *sec;
  int sec_idx;

  if (___vms->mem.the_msections_ == 0 || mature_n <= 0 || active_n <= 0 || active_rank < 0)
    return;

  sec = ___vms->mem.the_msections_->head;

  for (sec_idx = 0; sec_idx < mature_n && sec != 0; sec_idx++, sec = sec->next)
    {
      ___WORD *half_base;
      ___WORD *half_end;
      ___U8 *cbytes;
      ___U8 *starts;
      ___WORD *cursor;
      unsigned int cidx_base;
      unsigned int cidx_end;
      unsigned int cidx;

      if ((sec_idx % active_n) != active_rank)
        continue;

      /* Selective evacuation must scan every surviving pinned mature section
       * completely so all authoritative references to evacuated sections are
       * rewritten (enforcing full pinned-section relocation closure).
       * Sections with gc_role == 3 during MINOR_EVAC only hold disjoint tail
       * holes starting at >= mature_words, so scanning [0..mature_words) is
       * race-free; preserve their card table so concurrent tail-hole writers
       * never lose Mature->Survivor dirty marks. */
      if (gc_is_minor == ___GC_MODE_MINOR_EVAC)
        {
          ___WORD *p;
          if (sec->gc_role != 1 && sec->gc_role != 2 && sec->gc_role != 3)
            continue;

          if (sec->gc_role != 3)
            gc_section_reset_cards (sec);

          half_base = sec->base + sec->active_offset;
          half_end = half_base + sec->minor_scan_words;
          p = half_base;
          while (p < half_end)
            {
              ___WORD head = *p;
              ___SIZE_TS words;
              if (___TESTTYPE(head, ___FORW))
                {
                  p++;
                  continue;
                }
              words = ___HD_WORDS(head);
              if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(head)))
                {
                  ___ps->mem.gc_saw_surv_ = 0;
                  scan (___PSP p + 1, head, 0);
                  if (___vms->mem.minor_surv_enabled_ != 0 && ___ps->mem.gc_saw_surv_ != 0)
                    gc_dirty_mature_range (sec, p, p + 1 + words);
                }
              p += 1 + words;
            }
          continue;
        }

      if (___WORD_LOAD_ACQUIRE(&sec->card_dirty_any) == 0)
        continue;

      ___WORD_STORE_RELEASE(&sec->card_dirty_any, 0);

      half_base = sec->base + sec->active_offset;
      half_end = half_base + sec->minor_scan_words;
      if (half_end <= half_base)
        continue;

      cbytes = ___CAST(___U8*, sec->card_bytes);
      starts = section_card_starts (sec);
      cursor = half_base;
      cidx_base = ___CAST(unsigned int,
                          (___CAST(___UWORD, half_base) & ___GC_MSECTION_ALIGN_MASK)
                          >> (___GC_CARD_SHIFT_WORDS + ___LWS));
      cidx_end = ___CAST(unsigned int,
                         ((___CAST(___UWORD, half_end - 1) & ___GC_MSECTION_ALIGN_MASK)
                          >> (___GC_CARD_SHIFT_WORDS + ___LWS)) + 1u);

      for (cidx = cidx_base; cidx < cidx_end; )
        {
          /* SWAR 8-byte fast skip over clean byte cards. */
          if ((cidx & 7u) == 0u && cidx + 8u <= cidx_end)
            {
              uint64_t chunk;
              memcpy (&chunk, cbytes + cidx, sizeof (chunk));
              if (chunk == 0)
                {
                  cidx += 8u;
                  continue;
                }
            }

          if (cbytes[cidx] == 0)
            {
              cidx++;
              continue;
            }
          if (sec->gc_role == 3)
            {
              ___WORD *c_lo = ___CAST(___WORD*,
                                      ___CAST(___UWORD, sec)
                                      + (___CAST(___UWORD, cidx) << (___GC_CARD_SHIFT_WORDS + ___LWS)));
              ___WORD *c_hi = c_lo + ___GC_CARD_WORDS;
              ___WORD *h_lo = half_base + sec->major_hole_start;
              ___WORD *h_hi = half_base + sec->major_hole_end;
              if (c_lo < h_hi && c_hi > h_lo)
                {
                  ___WORD_STORE_RELEASE(&sec->card_dirty_any, 1);
                  cidx++;
                  continue;
                }
            }
          cbytes[cidx] = 0;
          ___ps->mem.gc_saw_surv_ = 0;

          {
            ___WORD *card_lo = ___CAST(___WORD*,
                                       ___CAST(___UWORD, sec)
                                       + (___CAST(___UWORD, cidx) << (___GC_CARD_SHIFT_WORDS + ___LWS)));
            ___WORD *card_hi = card_lo + ___GC_CARD_WORDS;
            ___WORD *p;

            if (card_lo < half_base)
              card_lo = half_base;
            if (card_hi > half_end)
              card_hi = half_end;
            if (cursor < card_hi)
              {
                /* Locate the first object covering or starting within [card_lo, card_hi). */
                if (starts[cidx] == 0)
                  {
                    p = card_lo;
                  }
                else
                  {
                    int k = ___CAST(int, cidx) - 1;
                    int k_min = ___CAST(int, cidx_base);
                    while (k >= k_min && starts[k] == ___GC_CARD_NO_OBJ_START)
                      k--;
                    if (k >= k_min)
                      p = ___CAST(___WORD*,
                                  ___CAST(___UWORD, sec)
                                  + (___CAST(___UWORD, k) << (___GC_CARD_SHIFT_WORDS + ___LWS)))
                          + starts[k];
                    else
                      p = half_base;
                    if (cursor > p)
                      p = cursor;
                  }

                /* Walk objects overlapping [card_lo, card_hi). */
                while (p < card_hi)
                  {
                    ___WORD head = *p;
                    ___SIZE_TS words;
                    ___WORD *obj_end;
                    int subtype;

                    if (___TESTTYPE(head, ___FORW))
                      {
                        p++;
                        if (p > cursor)
                          cursor = p;
                        continue;
                      }

                    words = ___HD_WORDS(head);
                    obj_end = p + 1 + words;

                    if (obj_end <= card_lo)
                      {
                        p = obj_end;
                        if (p > cursor)
                          cursor = p;
                        continue;
                      }

                    subtype = ___HD_SUBTYPE(head);

                    if (!___subtype_has_scmobj_ptrs(subtype))
                      {
                        p = obj_end;
                        if (obj_end > cursor)
                          cursor = obj_end;
                        continue;
                      }

                    if (subtype_is_pure_pointer_array (subtype))
                      {
                        /* Pure pointer array: scan ONLY the slice intersecting this dirty card.
                         * Keep `cursor` strictly on a valid object header boundary! */
                        ___WORD *body = p + 1;
                        ___WORD *scan_lo = (body > card_lo) ? body : card_lo;
                        ___WORD *scan_hi = (obj_end < card_hi) ? obj_end : card_hi;
                        if (scan_hi > scan_lo)
                          mark_array (___PSP scan_lo, ___CAST(___WORD, scan_hi - scan_lo));
                        if (obj_end <= card_hi)
                          {
                            p = obj_end;
                            if (obj_end > cursor)
                              cursor = obj_end;
                          }
                        else
                          {
                            if (p > cursor)
                              cursor = p;
                            break;
                          }
                      }
                    else
                      {
                        /* Special layout (weak/frame/cont/closure/sym/key): scan whole object once. */
                        scan (___PSP p + 1, head, 0);
                        p = obj_end;
                        if (obj_end > cursor)
                          cursor = obj_end;
                      }
                  }
              }
          }
          if (___vms->mem.minor_surv_enabled_ != 0 && ___ps->mem.gc_saw_surv_ != 0)
            {
              ___U8_STORE_RELEASE(&cbytes[cidx], 1);
              ___WORD_STORE_RELEASE(&sec->card_dirty_any, 1);
            }
          cidx++;
        }
    }
}


/*
 * Scan all dirty mature still objects during Minor GC.
 * When no processor overflowed its still hint log, each processor drains its
 * own pairwise-disjoint hint log in O(dirty); otherwise falls back to scanning
 * dirty entries in its own mature still_objs_ list.
 */
___HIDDEN void scan_dirty_mature_stills
   ___P((___PSDNC),
        (___PSVNC)
___PSDKR)
{
  ___PSGET
  ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
  int np = ___vms->processor_count;
  int p;
  ___BOOL any_overflow = 0;

  /* Selective evacuation requires scanning every mature still object so
   * pointers into evacuating sections are rewritten regardless of card dirtiness. */
  if (gc_is_minor == ___GC_MODE_MINOR_EVAC)
    {
      ___WORD *base = ___CAST(___WORD*, still_objs);
      while (base != 0)
        {
          if ((base[___STILL_MARK] & 3) == ___STILL_MATURE_DIRTY)
            base[___STILL_MARK] =
              (base[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_CLEAN;
          if (___subtype_has_scmobj_ptrs(___HD_SUBTYPE(base[___STILL_HEADER])))
            {
              ___ps->mem.gc_saw_surv_ = 0;
              scan (___PSP base + ___STILL_BODY, base[___STILL_HEADER], 0);
              if (___vms->mem.minor_surv_enabled_ != 0 && ___ps->mem.gc_saw_surv_ != 0)
                {
                  base[___STILL_MARK] =
                    (base[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_DIRTY;
                  ___ps->mem.still_surv_retained_ = 1;
                }
            }
          base = ___CAST(___WORD*, base[___STILL_LINK]);
        }
      return;
    }

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.still_dirty_any_) == 0)
    return;

  for (p = 0; p < np; p++)
    {
      if (___PSTATE_FROM_PROCESSOR_ID(p, ___vms)->mem.gc_still_hints_.overflow != 0)
        {
          any_overflow = 1;
          break;
        }
    }

  if (!any_overflow)
    {
      unsigned int i;
      unsigned int n = ___ps->mem.gc_still_hints_.count;
      for (i = 0; i < n; i++)
        {
          ___WORD *base = ___ps->mem.gc_still_hints_.entries[i];
          if (base != 0 && (base[___STILL_MARK] & 3) == ___STILL_MATURE_DIRTY)
            {
              base[___STILL_MARK] =
                (base[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_CLEAN;
              ___ps->mem.gc_saw_surv_ = 0;
              scan (___PSP base + ___STILL_BODY, base[___STILL_HEADER], 0);
              if (___vms->mem.minor_surv_enabled_ != 0 && ___ps->mem.gc_saw_surv_ != 0)
                {
                  base[___STILL_MARK] =
                    (base[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_DIRTY;
                  ___ps->mem.still_surv_retained_ = 1;
                }
            }
        }
    }
  else
    {
      ___WORD *base = ___CAST(___WORD*, still_objs);
      while (base != 0)
        {
          if ((base[___STILL_MARK] & 3) == ___STILL_MATURE_DIRTY)
            {
              base[___STILL_MARK] =
                (base[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_CLEAN;
              ___ps->mem.gc_saw_surv_ = 0;
              scan (___PSP base + ___STILL_BODY, base[___STILL_HEADER], 0);
              if (___vms->mem.minor_surv_enabled_ != 0 && ___ps->mem.gc_saw_surv_ != 0)
                {
                  base[___STILL_MARK] =
                    (base[___STILL_MARK] & ~___CAST(___WORD, 3)) | ___STILL_MATURE_DIRTY;
                  ___ps->mem.still_surv_retained_ = 1;
                }
            }
          base = ___CAST(___WORD*, base[___STILL_LINK]);
        }
    }
}

/*---------------------------------------------------------------------------*/

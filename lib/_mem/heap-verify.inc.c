/*---------------------------------------------------------------------------*/
/* Deterministic C-level GC Heap & Section Partition Verifier.
 * Activated via `GAMBIT_GC_VERIFY=1` (fast structural checks) or `2` (deep
 * radix bijection, hint tables, wb_fast_base_ sync, survivor & still checks). */

#include <stdio.h>

___HIDDEN void gc_verify_fail
   ___P((const char *phase, const char *reason, ___WORD detail1, ___WORD detail2),
        (phase, reason, detail1, detail2)
const char *phase; const char *reason; ___WORD detail1; ___WORD detail2;)
{
  fprintf (stderr, "[GAMBIT-GC-VERIFY-FAIL] phase=%s reason=%s d1=%lld d2=%lld\n",
           phase, reason, ___CAST(long long, detail1), ___CAST(long long, detail2));
  fflush (stderr);
  abort ();
}

___HIDDEN void gc_verify_msections_list
   ___P((___virtual_machine_state ___vms, const char *phase,
         int *out_mature_cnt, int *out_surv_cnt),
        (___vms, phase, out_mature_cnt, out_surv_cnt)
___virtual_machine_state ___vms; const char *phase;
int *out_mature_cnt; int *out_surv_cnt;)
{
  ___msections *ms = ___vms->mem.the_msections_;
  ___msection *cur, *prev = 0;
  int count = 0, mature_cnt = 0, surv_cnt = 0;

  if (ms == 0)
    {
      if (out_mature_cnt != 0) *out_mature_cnt = 0;
      if (out_surv_cnt != 0) *out_surv_cnt = 0;
      return;
    }
  if (ms->nb_sections < 0 || ms->nb_sections > ms->max_nb_sections)
    gc_verify_fail (phase, "nb_sections_out_of_range", ms->nb_sections, ms->max_nb_sections);
  if (ms->nb_sections == 0)
    {
      if (ms->head != 0 || ms->tail != 0)
        gc_verify_fail (phase, "empty_list_nonnull_ends", ms->head != 0, ms->tail != 0);
      if (out_mature_cnt != 0) *out_mature_cnt = 0;
      if (out_surv_cnt != 0) *out_surv_cnt = 0;
      return;
    }
  if (ms->head == 0 || ms->tail == 0)
    gc_verify_fail (phase, "nonempty_list_null_ends", ms->head != 0, ms->tail != 0);
  if (ms->head->prev != 0)
    gc_verify_fail (phase, "head_prev_nonnull", ms->head->index, 0);
  if (ms->tail->next != 0)
    gc_verify_fail (phase, "tail_next_nonnull", ms->tail->index, 0);

  for (cur = ms->head; cur != 0; cur = cur->next)
    {
      if (++count > ms->max_nb_sections + 1)
        gc_verify_fail (phase, "msections_cycle", count, ms->nb_sections);

      if (cur->prev != prev)
        gc_verify_fail (phase, "msections_prev_mismatch", count, cur->index);

      if (cur->pos < 0 || cur->pos >= ms->max_nb_sections ||
          ms->sections[cur->pos] != cur)
        gc_verify_fail (phase, "msections_pos_backlink_corrupt",
                        cur->pos, ms->max_nb_sections);

      if (cur->gc_gen > 2)
        gc_verify_fail (phase, "invalid_gc_gen", cur->gc_gen, cur->pos);

      if (___U8_LOAD_ACQUIRE(&cur->gc_role) > 9)
        gc_verify_fail (phase, "invalid_gc_role", ___U8_LOAD_ACQUIRE(&cur->gc_role), cur->pos);

      if (cur->gc_gen == 1)
        mature_cnt++;
      else if (cur->gc_gen == 2)
        surv_cnt++;

      prev = cur;
    }

  if (prev != ms->tail)
    gc_verify_fail (phase, "tail_pointer_mismatch", count, ms->nb_sections);

  if (count != ms->nb_sections)
    gc_verify_fail (phase, "nb_sections_count_mismatch", count, ms->nb_sections);

  if (out_mature_cnt != 0) *out_mature_cnt = mature_cnt;
  if (out_surv_cnt != 0) *out_surv_cnt = surv_cnt;
}


___HIDDEN void gc_verify_heap_setup_post
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int np;
  int i, j;
  ___msection *qh;

  if (!___EXPECT_FALSE(___vms->mem.gc_verify_heap_))
    return;

  gc_verify_msections_list (___vms, "setup_post", 0, 0);
  if (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR ||
      ___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR_EVAC)
    {
      ___msection *s = ___vms->mem.survivor_head_;
      for (i = 0; i < ___vms->mem.nb_msections_survivor_; i++, s = s->next)
        {
          int srole = s ? ___CAST(int, ___U8_LOAD_ACQUIRE(&s->gc_role)) : -1;
          if (!s || s->gc_gen != 2 || (srole != 6 && srole != 7))
            gc_verify_fail ("setup_post", "bad_survivor_partition", i, srole);
        }
    }

  np = ___vms->processor_count;
  qh = ___vms->mem.young_quar_head_;

  /* Every section from young_quar_head_ onward must be gc_role == 8. */
  {
    ___msection *q = qh;
    int qsteps = 0;
    while (q != 0)
      {
        if (++qsteps > ___vms->mem.the_msections_->nb_sections)
          gc_verify_fail ("setup_post", "quar_list_cycle", qsteps, 0);
        if (___U8_LOAD_ACQUIRE(&q->gc_role) != 8)
          gc_verify_fail ("setup_post", "non_eden_in_quar_tail", ___U8_LOAD_ACQUIRE(&q->gc_role), q->pos);
        q = q->next;
      }
  }

  for (i = 0; i < np; i++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);
      ___msection *sm = ps->mem.stack_msection_;
      ___msection *hm = ps->mem.heap_msection_;
      ___msection *q;

      if (sm == 0)
        gc_verify_fail ("setup_post", "null_stack_msection", i, np);

      if (sm->gc_gen != 0)
        gc_verify_fail ("setup_post", "stack_msection_not_young", i, sm->gc_gen);

      if (___U8_LOAD_ACQUIRE(&sm->gc_role) == 8 || ___U8_LOAD_ACQUIRE(&sm->gc_role) == 9)
        gc_verify_fail ("setup_post", "stack_clobbers_full_eden", i, ___U8_LOAD_ACQUIRE(&sm->gc_role));

      for (q = qh; q != 0; q = q->next)
        if (q == sm)
          gc_verify_fail ("setup_post", "stack_in_quarantine_tail", i, sm->pos);

      for (j = 0; j < i; j++)
        {
          ___processor_state ps2 = ___PSTATE_FROM_PROCESSOR_ID(j, ___vms);
          if (ps2->mem.stack_msection_ == sm)
            gc_verify_fail ("setup_post", "duplicate_stack_msection", i, j);
        }

      /* Verify processor i's new stack to-space never overlaps ANY processor j's
       * live uncopied old stack [fp, stack_break + ___FIRST_BREAK_FRAME_SPACE). */
      for (j = 0; j < np; j++)
        {
          ___processor_state ps2 = ___PSTATE_FROM_PROCESSOR_ID(j, ___vms);
          ___WORD *old_lo = ps2->fp;
          ___WORD *old_hi = (ps2->stack_break != 0)
            ? (ps2->stack_break + ___FIRST_BREAK_FRAME_SPACE)
            : 0;
          if (old_lo != 0 && old_hi > old_lo &&
              ps->mem.alloc_stack_limit_ < old_hi &&
              ps->mem.alloc_stack_start_ > old_lo)
            gc_verify_fail ("setup_post", "new_stack_overlaps_live_old_stack", i, j);
        }

      if (hm != 0 && hm != sm && (___U8_LOAD_ACQUIRE(&hm->gc_role) == 8 || ___U8_LOAD_ACQUIRE(&hm->gc_role) == 9))
        gc_verify_fail ("setup_post", "promo_dest_clobbers_full_eden", i, ___U8_LOAD_ACQUIRE(&hm->gc_role));
    }

#ifdef ___SINGLE_VM
  if (___vms->mem.gc_verify_heap_ >= 2 &&
      (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR ||
       ___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX))
    {
      ___BOOL any_ovf = 0;
      for (i = 0; i < np; i++)
        if (___gc_u32_load_acquire (&___PSTATE_FROM_PROCESSOR_ID(i, ___vms)->mem.gc_glo_hints_.overflow) != 0u)
          any_ovf = 1;
      if (!any_ovf)
        {
          int gi;
          for (gi = 0; gi < ___GLO_SUBLIST_COUNT; gi++)
            {
              ___glo_struct *glo = ___GSTATE->mem.glo_list.sublist[gi].head;
              while (glo != 0)
                {
                  ___WORD *gslot = &___GLOCELL(glo->val);
                  ___SCMOBJ gv = *gslot;
                  if (___MEM_ALLOCATED(gv))
                    {
                      ___WORD *gbody = ___BODY0(gv);
                      int gvt = ___HD_TYP(gbody[-1]);
                      if (gvt == ___MOVABLE0 ||
                          (gvt == ___STILL &&
                           (gbody[___GC_STILL_MARK_BODY_OFFSET] & 3) == ___STILL_YOUNG_CLEAN))
                        {
                          ___BOOL found_g = 0;
                          int gp;
                          for (gp = 0; gp < np && !found_g; gp++)
                            {
                              ___processor_state gps = ___PSTATE_FROM_PROCESSOR_ID(gp, ___vms);
                              unsigned int gcnt = ___gc_u32_load_acquire (&gps->mem.gc_glo_hints_.count);
                              unsigned int gk;
                              for (gk = 0u; gk < gcnt; gk++)
                                if (gps->mem.gc_glo_hints_.entries[gk] == gslot)
                                  {
                                    found_g = 1;
                                    break;
                                  }
                            }
                          if (!found_g)
                            gc_verify_fail ("setup_post_deep", "dirty_glo_hint_missing", gi, gvt);
                        }
                    }
                  glo = glo->next;
                }
            }
        }
    }
#endif
}


___HIDDEN void gc_verify_heap_seal_post
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int mature_cnt = 0;
  int surv_cnt = 0;
  ___msections *ms;
  ___msection *cur;
  int k;

  if (!___EXPECT_FALSE(___vms->mem.gc_verify_heap_))
    return;

  if (___vms->mem.gc_is_minor_ == ___GC_MODE_FULL)
    {
      ___SIZE_TS still = 0;
      for (k = 0; k < ___vms->processor_count; k++)
        {
          ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(k, ___vms);
          still += ps->mem.words_mature_still_objs_ + ps->mem.words_young_still_objs_;
        }
      if (___vms->mem.major_confirmed_still_words_ != still)
        gc_verify_fail ("seal_post", "stale_confirmed_still_words",
                        ___vms->mem.major_confirmed_still_words_, still);
    }
  gc_verify_msections_list (___vms, "seal_post", &mature_cnt, &surv_cnt);

  if (mature_cnt != ___vms->mem.nb_msections_mature_)
    gc_verify_fail ("seal_post", "mature_count_mismatch",
                    mature_cnt, ___vms->mem.nb_msections_mature_);

  if (surv_cnt != ___vms->mem.nb_msections_survivor_)
    gc_verify_fail ("seal_post", "survivor_count_mismatch",
                    surv_cnt, ___vms->mem.nb_msections_survivor_);

  ms = ___vms->mem.the_msections_;
  if (ms != 0)
    {
      for (cur = ms->head; cur != 0; cur = cur->next)
        {
          if (cur->gc_gen == 1)
            {
              ___SIZE_TS cap = cur->gc_full_span ? ___MSECTION_SIZE : (___MSECTION_SIZE >> 1);
              unsigned int cap_lines = ___CAST(unsigned int, cap >> ___GC_CARD_SHIFT_WORDS);
              if (cur->mature_words > cap)
                gc_verify_fail ("seal_post", "mature_words_exceeds_cap",
                                ___CAST(___WORD, cur->mature_words),
                                ___CAST(___WORD, cap));
              if (cur->immix_hole_lines > cap_lines)
                gc_verify_fail ("seal_post", "hole_lines_overflow",
                                cur->immix_hole_lines,
                                ___CAST(___WORD, cap_lines));
              if (cur->major_hole_end > cap ||
                  cur->major_hole_start > cur->major_hole_end)
                gc_verify_fail ("seal_post", "active_hole_bounds_corrupt",
                                ___CAST(___WORD, cur->major_hole_start),
                                ___CAST(___WORD, cur->major_hole_end));
              if (cur->immix_hole_lines > 0)
                {
                  unsigned int pop = 0u;
                  unsigned int w;
                  for (w = 0; w < ___GC_IMMIX_LINE_WORDS; w++)
                    {
                      ___U64 m = ___gc_atomic_u64_load_relaxed (&cur->immix_line_bits[w]);
                      pop += ___gc_popcount64 (m);
                      while (m != 0)
                        {
                          unsigned int rl = (w << 6) + ___gc_ctz64 (m);
                          if (rl >= cap_lines)
                            gc_verify_fail ("seal_post", "hole_line_past_cap",
                                            ___CAST(___WORD, rl),
                                            ___CAST(___WORD, cap_lines));
                          m &= (m - 1u);
                        }
                    }
                  if (pop != cur->immix_hole_lines)
                    gc_verify_fail ("seal_post", "hole_line_popcount_mismatch",
                                    ___CAST(___WORD, pop),
                                    ___CAST(___WORD, cur->immix_hole_lines));
                }
            }
        }
    }

  if (___vms->mem.gc_tier_ != ___GC_TIER_FLAT_COPY)
    {
      int np = ___vms->processor_count;
      int pi;
      for (pi = 0; pi < np; pi++)
        {
          ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(pi, ___vms);
          if (pps->mem.heap_msection_ != 0 &&
              pps->mem.heap_msection_ == pps->mem.stack_msection_)
            gc_verify_fail ("seal_post", "tier2_promo_shared_stack_msection", pi, 0);
        }
    }

  if (___vms->mem.evac_tracked_count_ < 0 ||
      ___vms->mem.evac_tracked_count_ > ___GC_EVAC_TRACKED_CAP)
    gc_verify_fail ("seal_post", "evac_tracked_count_out_of_range",
                    ___vms->mem.evac_tracked_count_, ___GC_EVAC_TRACKED_CAP);

  for (k = 0; k < ___vms->mem.evac_tracked_count_; k++)
    {
      ___msection *es = ___vms->mem.evac_tracked_secs_[k];
      if (es == 0 || es->gc_gen != 1 || ___U8_LOAD_ACQUIRE(&es->evac_tracked) == 0)
        gc_verify_fail ("seal_post", "evac_tracked_entry_corrupt",
                        k, es != 0 ? es->gc_gen : -1);
    }
}


___HIDDEN void gc_verify_heap_post_gc
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int mature_cnt = 0;
  int surv_cnt = 0;
  int np;
  int i;
  ___msection *cur;

  if (!___EXPECT_FALSE(___vms->mem.gc_verify_heap_))
    return;

  gc_verify_msections_list (___vms, "post_gc", &mature_cnt, &surv_cnt);

  if (mature_cnt != ___vms->mem.nb_msections_mature_)
    gc_verify_fail ("post_gc", "mature_count_mismatch",
                    mature_cnt, ___vms->mem.nb_msections_mature_);

  if (surv_cnt != ___vms->mem.nb_msections_survivor_)
    gc_verify_fail ("post_gc", "survivor_count_mismatch",
                    surv_cnt, ___vms->mem.nb_msections_survivor_);

  /* Generational partition purity: no mature/survivor section after young_head_. */
  for (cur = ___vms->mem.young_head_; cur != 0; cur = cur->next)
    if (cur->gc_gen != 0)
      gc_verify_fail ("post_gc", "non_young_after_young_head",
                      cur->gc_gen, cur->pos);

  np = ___vms->processor_count;
  for (i = 0; i < np; i++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);
      ___msection *sm = ps->mem.stack_msection_;
      ___msection *hm = ps->mem.heap_msection_;

      if (sm == 0 || sm->gc_gen != 0 || ___U8_LOAD_ACQUIRE(&sm->gc_role) == 8)
        gc_verify_fail ("post_gc", "invalid_post_stack_msection",
                        i, sm != 0 ? ___U8_LOAD_ACQUIRE(&sm->gc_role) : -1);

      if (hm == 0 || hm->gc_gen != 0 || ___U8_LOAD_ACQUIRE(&hm->gc_role) == 8)
        gc_verify_fail ("post_gc", "invalid_post_heap_msection",
                        i, hm != 0 ? ___U8_LOAD_ACQUIRE(&hm->gc_role) : -1);

      if (ps->mem.alloc_heap_start_ > ps->mem.alloc_heap_ptr_ ||
          ps->mem.alloc_heap_ptr_ > ps->mem.alloc_heap_limit_)
        gc_verify_fail ("post_gc", "alloc_heap_cursors_corrupt", i, 0);

      if (ps->mem.alloc_stack_ptr_ < ps->mem.alloc_stack_limit_ ||
          ps->mem.alloc_stack_ptr_ > ps->mem.alloc_stack_start_)
        gc_verify_fail ("post_gc", "alloc_stack_cursors_corrupt", i, 0);

      if (sm == hm &&
          ((___GC_SEC_FLAGS_LOAD(sm) & ___GC_SEC_SHARED_STACK_HEAP) == 0 ||
           ps->mem.alloc_heap_limit_ > ps->mem.alloc_stack_limit_))
        gc_verify_fail ("post_gc", "shared_stack_heap_partition_corrupt", i, 0);

      /* Check still_objs_ list acyclicity (bounded Floyd cycle detector). */
      {
        ___WORD slow = ps->mem.still_objs_;
        ___WORD fast = slow;
        while (fast != 0)
          {
            ___WORD *fb = ___CAST(___WORD*, fast);
            fast = fb[___STILL_LINK];
            if (fast == 0)
              break;
            fb = ___CAST(___WORD*, fast);
            fast = fb[___STILL_LINK];
            slow = ___CAST(___WORD*, slow)[___STILL_LINK];
            if (fast == slow)
              gc_verify_fail ("post_gc", "still_objs_list_cycle", i, 0);
          }
      }
    }

  if (___vms->mem.gc_verify_heap_ >= 2)
    {
      ___msections *ms = ___vms->mem.the_msections_;
      int k;

      /* 1. Verify Two-Tier wb_fast_base_ / wb_fast_mask_ synchronization across all processors. */
      for (i = 0; i < np; i++)
        {
          ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);
          ___UWORD exp_smp =
            (ps->mem.smp_active_ != 0 && ps->mem.wb_solo_lease_ == 0) ? 1u : 0u;
          ___UWORD exp_fb;
          ___UWORD exp_mask;
          ___BOOL armed =
            (ps->mem.satb_active_ != 0 ||
             ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.evac_tracked_state_) != 0);
          if (armed)
            {
              exp_fb = exp_smp;
              exp_mask = ~___CAST(___UWORD, 0u);
            }
          else if (ps->mem.wb_tier_silent_ != 0)
            {
              exp_fb = (~___CAST(___UWORD, 1u)) | exp_smp;
              exp_mask = ___CAST(___UWORD, 0u);
            }
          else
            {
              ___UWORD b = ps->mem.alloc_msection_base_;
              exp_fb = ((b != 0) ? b : ~___GC_MSECTION_ALIGN_MASK) | exp_smp;
              exp_mask = ~___GC_MSECTION_ALIGN_MASK;
            }
          if ((ps->mem.wb_fast_base_ <= 1u) != armed)
            gc_verify_fail ("post_gc_deep", "wb_fast_base_armed_bijection_desync",
                            i, ___CAST(___WORD, ps->mem.wb_fast_base_));
          if (ps->mem.wb_tier_silent_ != 0 &&
              (___vms->mem.nb_msections_mature_ != 0 ||
               ___vms->mem.nb_msections_survivor_ != 0 ||
               ps->mem.satb_active_ != 0))
            gc_verify_fail ("post_gc_deep", "wb_tier_silent_with_mature_or_satb",
                            i, ___vms->mem.nb_msections_mature_);
          if (ps->mem.wb_fast_base_ != exp_fb)
            gc_verify_fail ("post_gc_deep", "wb_fast_base_bit0_desync",
                            i, ___CAST(___WORD, ps->mem.wb_fast_base_));
          if (ps->mem.wb_fast_mask_ != exp_mask)
            gc_verify_fail ("post_gc_deep", "wb_fast_mask_desync",
                            i, ___CAST(___WORD, ps->mem.wb_fast_mask_));
          if (ps->mem.satb_active_ != 0 && (ps->mem.wb_fast_base_ > 1u || ps->mem.wb_fast_mask_ != ~___CAST(___UWORD, 0u)))
            gc_verify_fail ("post_gc_deep", "wb_fast_base_satb_not_trapped",
                            i, ___CAST(___WORD, ps->mem.wb_fast_base_));
          {
            unsigned int h;
            unsigned int sidx;
            for (sidx = 0; sidx < ___GC_WB_STICKY_CARDS_SIZE; sidx++)
              if (ps->mem.wb_sticky_lease_[sidx] > 0)
                {
                  ___UWORD sc = ps->mem.wb_sticky_card_[sidx];
                  ___msection *ssec = (sc != 0)
                    ? gc_radix_lookup_msection (___vms, ___CAST(___WORD*, sc))
                    : 0;
                  ___SIZE_TS scidx =
                    (sc & ___GC_MSECTION_ALIGN_MASK) >> (___GC_CARD_SHIFT_WORDS + ___LWS);
                  if (sc == 0 || ssec == 0 || ssec->gc_gen != 1 ||
                      ___U8_LOAD_ACQUIRE(&ssec->card_bytes[scidx]) == 0 ||
                      ___WORD_LOAD_ACQUIRE(&ssec->card_dirty_any) == 0)
                    gc_verify_fail ("post_gc_deep", "sticky_pinned_card_not_dirty",
                                    i, ___CAST(___WORD, sc));
                }
            for (h = 0; h < ___GC_WB_HOT_CARDS_SIZE; h++)
              if (ps->mem.wb_hot_cards_[h] != 0)
                {
                  ___UWORD hc = ps->mem.wb_hot_cards_[h];
                  ___UWORD hs = ___GC_WB_STICKY_CARD_IDX(hc);
                  ___msection *hsec =
                    gc_radix_lookup_msection (___vms, ___CAST(___WORD*, hc));
                  ___SIZE_TS hcidx =
                    (hc & ___GC_MSECTION_ALIGN_MASK) >> (___GC_CARD_SHIFT_WORDS + ___LWS);
                  if (ps->mem.satb_active_ != 0 ||
                      ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.evac_tracked_state_) != 0 ||
                      ___WORD_LOAD_RELAXED(&ps->mem.local_young_escaped_) == 0 ||
                      ps->mem.wb_sticky_lease_[hs] == 0 ||
                      ps->mem.wb_sticky_card_[hs] != hc ||
                      hsec == 0 || hsec->gc_gen != 1 ||
                      ___U8_LOAD_ACQUIRE(&hsec->card_bytes[hcidx]) == 0 ||
                      ___WORD_LOAD_ACQUIRE(&hsec->card_dirty_any) == 0)
                    gc_verify_fail ("post_gc_deep", "wb_hot_card_not_reset",
                                    i, ___CAST(___WORD, hc));
                }
            if (ps->mem.wb_hot_still_obj_ != ___FAL)
              gc_verify_fail ("post_gc_deep", "wb_hot_still_obj_not_reset",
                              i, ___CAST(___WORD, ps->mem.wb_hot_still_obj_));
          }
        }

      if (___WORD_LOAD_RELAXED(&___vms->mem.nb_msections_full_eden_) != 0)
        gc_verify_fail ("post_gc_deep", "nb_msections_full_eden_not_reset",
                        ___CAST(___WORD, ___WORD_LOAD_RELAXED(&___vms->mem.nb_msections_full_eden_)), 0);

      /* 2. Verify 2-level section radix directory exact bijection. */
      if (ms != 0 &&
          ___WORD_LOAD_ACQUIRE(&___vms->mem.section_radix_overflow_) == 0)
        {
          for (cur = ms->head; cur != 0; cur = cur->next)
            {
              ___msection *looked = gc_radix_lookup_msection (___vms, cur->base);
              if (looked != cur)
                gc_verify_fail ("post_gc_deep", "radix_lookup_mismatch",
                                cur->pos, looked != 0 ? looked->pos : -1);
            }
        }

      /* 3. Verify bounded hint tables (when non-overflowed) contain only live mature sections. */
      if (ms != 0)
        {
          if (___WORD_LOAD_ACQUIRE(&___vms->mem.hole_sec_hint_overflow_) == 0)
            {
              ___WORD hcnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.hole_sec_hint_count_);
              if (hcnt < 0 || hcnt > ___GC_HOLE_SEC_HINT_CAP)
                gc_verify_fail ("post_gc_deep", "hole_hint_count_oob", hcnt, ___GC_HOLE_SEC_HINT_CAP);
              for (k = 0; k < (int)hcnt; k++)
                {
                  ___msection *s = ___vms->mem.hole_sec_hints_[k];
                  if (s == 0 || s->pos < 0 || s->pos >= ms->max_nb_sections ||
                      ms->sections[s->pos] != s || s->gc_gen != 1)
                    gc_verify_fail ("post_gc_deep", "hole_hint_entry_corrupt", k, s != 0 ? s->gc_gen : -1);
                }
            }
          if (___WORD_LOAD_ACQUIRE(&___vms->mem.evac_cand_hint_overflow_) == 0)
            {
              ___WORD ecnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_cand_hint_count_);
              if (ecnt < 0 || ecnt > ___GC_EVAC_CAND_HINT_CAP)
                gc_verify_fail ("post_gc_deep", "evac_cand_count_oob", ecnt, ___GC_EVAC_CAND_HINT_CAP);
              for (k = 0; k < (int)ecnt; k++)
                {
                  ___msection *s = ___vms->mem.evac_cand_hints_[k];
                  if (s == 0 || s->pos < 0 || s->pos >= ms->max_nb_sections ||
                      ms->sections[s->pos] != s || s->gc_gen != 1)
                    gc_verify_fail ("post_gc_deep", "evac_cand_entry_corrupt", k, s != 0 ? s->gc_gen : -1);
                }
            }
          if (___WORD_LOAD_ACQUIRE(&___vms->mem.dirty_sec_hint_overflow_) == 0)
            {
              ___WORD dcnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.dirty_sec_hint_count_);
              ___WORD dcap = ___vms->mem.dirty_sec_hint_cap_;
              if (dcnt < 0 || dcnt > dcap)
                gc_verify_fail ("post_gc_deep", "dirty_hint_count_oob", dcnt, dcap);
              for (k = 0; k < (int)dcnt; k++)
                {
                  ___msection *s = ___vms->mem.dirty_sec_hints_[k];
                  if (s == 0 || s->pos < 0 || s->pos >= ms->max_nb_sections ||
                      ms->sections[s->pos] != s ||
                      (s->gc_gen != 1 && !(s->gc_gen == 2 && ___U8_LOAD_ACQUIRE(&s->gc_role) == 7)))
                    gc_verify_fail ("post_gc_deep", "dirty_hint_entry_corrupt", k, s != 0 ? s->gc_gen : -1);
                }
              for (cur = ms->head; cur != 0; cur = cur->next)
                {
                  if (cur->minor_scan_dirty != 0)
                    gc_verify_fail ("post_gc_deep", "minor_scan_dirty_leaked", cur->pos, cur->gc_gen);
                  if (___WORD_LOAD_ACQUIRE(&cur->card_dirty_any) != 0)
                    {
                      ___BOOL found_d = 0;
                      for (k = 0; k < (int)dcnt; k++)
                        if (___vms->mem.dirty_sec_hints_[k] == cur)
                          {
                            found_d = 1;
                            break;
                          }
                      if (!found_d)
                        gc_verify_fail ("post_gc_deep", "dirty_sec_hint_missing", cur->pos, cur->gc_gen);
                    }
                }
            }
          if (___WORD_LOAD_ACQUIRE(&___vms->mem.post_snap_sec_hint_overflow_) == 0)
            {
              ___WORD pcnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.post_snap_sec_hint_count_);
              if (pcnt < 0 || pcnt > ___GC_POST_SNAP_HINT_CAP)
                gc_verify_fail ("post_gc_deep", "post_snap_hint_count_oob", pcnt, ___GC_POST_SNAP_HINT_CAP);
              for (k = 0; k < (int)pcnt; k++)
                {
                  ___msection *s = ___vms->mem.post_snap_sec_hints_[k];
                  if (s == 0 || s->pos < 0 || s->pos >= ms->max_nb_sections ||
                      ms->sections[s->pos] != s || s->gc_gen != 1)
                    gc_verify_fail ("post_gc_deep", "post_snap_hint_entry_corrupt", k, s != 0 ? s->gc_gen : -1);
                }
            }
          if (___WORD_LOAD_ACQUIRE(&___vms->mem.weak_sec_hint_overflow_) == 0)
            {
              ___WORD wcnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.weak_sec_hint_count_);
              if (wcnt < 0 || wcnt > ___GC_WEAK_SEC_HINT_CAP)
                gc_verify_fail ("post_gc_deep", "weak_hint_count_oob", wcnt, ___GC_WEAK_SEC_HINT_CAP);
              for (k = 0; k < (int)wcnt; k++)
                {
                  ___msection *s = ___vms->mem.weak_sec_hints_[k];
                  if (s == 0 || s->pos < 0 || s->pos >= ms->max_nb_sections ||
                      ms->sections[s->pos] != s || s->gc_gen != 1)
                    gc_verify_fail ("post_gc_deep", "weak_hint_entry_corrupt", k, s != 0 ? s->gc_gen : -1);
                }
            }
        }

      /* 4. Verify still_objs_ node headers are valid ___STILL (never ___FORW). */
      for (i = 0; i < np; i++)
        {
          ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);
          ___WORD node = ps->mem.still_objs_;
          while (node != 0)
            {
              ___WORD *sb = ___CAST(___WORD*, node);
              ___WORD hdr = sb[___STILL_BODY - 1];
              int typ = ___HD_TYP(hdr);
              if (typ != ___STILL)
                gc_verify_fail ("post_gc_deep", "still_node_bad_head_type", i, typ);
              if (ps->mem.still_major_bits_clean_ != 0 &&
                  (sb[___STILL_MARK] & ___STILL_MAJOR_MARK_BIT) != 0)
                gc_verify_fail ("post_gc_deep", "still_major_bits_clean_desync",
                                i, ___CAST(___WORD, sb[___STILL_MARK]));
              node = sb[___STILL_LINK];
            }
        }

      /* 5. Verify Survivor (gc_gen == 2) packed object headers (skipping 1-word
       * chunk-link markers) are strictly ___MOVABLE0 / ___PERM and reach end exactly. */
      if (ms != 0)
        {
          for (cur = ms->head; cur != 0; cur = cur->next)
            {
              if (cur->gc_gen == 2 && cur->mature_words > 0)
                {
                  ___WORD *p = cur->base + cur->active_offset;
                  ___WORD *end = p + cur->mature_words;
                  while (p < end)
                    {
                      ___WORD hdr = *p;
                      int typ;
                      ___SIZE_TS w;
                      if (___TESTTYPE(hdr, ___FORW))
                        {
                          p++;
                          continue;
                        }
                      typ = ___HD_TYP(hdr);
                      w = ___HD_WORDS(hdr);
                      if (typ != ___MOVABLE0 && typ != ___PERM)
                        gc_verify_fail ("post_gc_deep", "survivor_bad_obj_header", cur->pos, typ);
                      if (___HD_SUBTYPE(hdr) == ___sWEAK)
                        gc_verify_fail ("post_gc_deep", "survivor_contains_weak_obj",
                                        cur->pos, ___HD_SUBTYPE(hdr));
                      p += 1 + w;
                    }
                  if (p != end)
                    gc_verify_fail ("post_gc_deep", "survivor_walk_overshoot",
                                    cur->pos, ___CAST(___WORD, p - end));
                }
            }
        }

      /* 6. Verify cross-generation Mature -> Survivor (gc_gen == 2) AND
       * Beltway cross-cohort Survivor(age A) -> Survivor(age B != A) dirty-card
       * invariants, plus the zero-waste single-core SATB contract. */
      if (___vms->processor_count <= 1 &&
          (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_IDLE ||
           ___PSTATE_FROM_PROCESSOR_ID(0, ___vms)->mem.satb_active_ != 0))
        gc_verify_fail ("post_gc_deep", "p1_satb_armed",
                        ___vms->processor_count,
                        ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_));
      if (___vms->mem.deferred_old_msections_count_ != 0)
        gc_verify_fail ("post_gc_deep", "deferred_old_msections_not_drained",
                        ___vms->mem.deferred_old_msections_count_, 0);
      if (___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_still_limit_) > np)
        gc_verify_fail ("post_gc_deep", "major_sweep_still_limit_oob",
                        ___WORD_LOAD_ACQUIRE(&___vms->mem.major_sweep_still_limit_), np);
      if (ms != 0 &&
          ___WORD_LOAD_ACQUIRE(&___vms->mem.section_radix_overflow_) == 0)
        {
          int sp;
          for (sp = 0; sp < np; sp++)
            {
              ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(sp, ___vms);
              ___WORD *sb = ___CAST(___WORD*, ps->mem.still_objs_);
              while (sb != 0)
                {
                  ___WORD shdr = sb[___STILL_HEADER];
                  int ssub = ___HD_SUBTYPE(shdr);
                  if (gc_still_subtype_supports_card_bitmap (ssub) &&
                      (sb[___STILL_MARK] & 3) == ___STILL_MATURE_CLEAN)
                    {
                      ___SIZE_TS sw_bm = ___HD_WORDS(shdr);
                      if (gc_still_has_tail_bitmap (sb, ssub, sw_bm))
                        {
                          ___SIZE_TS bmn = gc_still_bitmap_words (sw_bm);
                          ___UWORD *bmend = gc_still_bitmap_end (sb);
                          ___SIZE_TS bmi;
                          for (bmi = 0; bmi < bmn; bmi++)
                            if (bmend[-1 - bmi] != 0)
                              gc_verify_fail ("post_gc_deep",
                                              "still_clean_tail_bitmap_nonzero",
                                              sp, ___CAST(___WORD, bmi));
                        }
                    }
                  if (subtype_is_pure_pointer_array (ssub) ||
                      (ssub == ___sWEAK && ___HD_WORDS(shdr) != ___WILL_SIZE))
                    {
                      ___SIZE_TS sw = ___HD_WORDS(shdr);
                      ___SIZE_TS sj = (ssub == ___sWEAK) ? ___GCHASHTABLE_KEY0 : 0;
                      ___WORD *sbody = sb + ___STILL_BODY;
                      for (; sj < sw; sj++)
                        {
                          ___SCMOBJ sv = sbody[sj];
                          if (___MEM_ALLOCATED(sv))
                            {
                              ___msection *sdst =
                                gc_radix_lookup_msection (___vms, ___BODY0(sv) - 1);
                              ___BOOL sdst_is_surv =
                                (sdst != 0 &&
                                 (sdst->gc_gen == 2 ||
                                  (sdst->gc_gen == 0 &&
                                   ___U8_LOAD_ACQUIRE(&sdst->gc_role) == 7 &&
                                   ___vms->mem.nb_msections_survivor_ > 0)));
                              if (sdst_is_surv &&
                                  (sb[___STILL_MARK] & 3) != ___STILL_MATURE_DIRTY)
                                gc_verify_fail ("post_gc_deep",
                                                "still_clean_ptr_to_survivor",
                                                sp, sdst->pos);
                              if (sdst_is_surv &&
                                  (sb[___STILL_MARK] & ___STILL_DIRTY_CARDS) != 0)
                                {
                                  ___SIZE_TS card =
                                    (gc_still_card_offset (sbody) + sj) >> ___GC_CARD_SHIFT_WORDS;
                                  ___UWORD bits =
                                    *(gc_still_bitmap_end (sb) - 1 - (card / ___WORD_WIDTH));
                                  if ((bits & (___CAST(___UWORD, 1) << (card % ___WORD_WIDTH))) == 0)
                                    gc_verify_fail ("post_gc_deep",
                                                    "still_clean_card_to_survivor",
                                                    sp, ___CAST(___WORD, card));
                                }
                            }
                        }
                    }
                  sb = ___CAST(___WORD*, sb[___STILL_LINK]);
                }
            }
          for (cur = ms->head; cur != 0; cur = cur->next)
            {
              if ((cur->gc_gen == 1 || cur->gc_gen == 2) &&
                  cur->mature_words > 0 && ___U8_LOAD_ACQUIRE(&cur->gc_role) != 8)
                {
                  ___WORD *half_base = cur->base + cur->active_offset;
                  ___WORD *p = half_base;
                  ___WORD *end = half_base + cur->mature_words;
                  ___WORD *h_lo = (___U8_LOAD_ACQUIRE(&cur->gc_role) == 3) ? (half_base + cur->major_hole_start) : 0;
                  ___WORD *h_hi = (___U8_LOAD_ACQUIRE(&cur->gc_role) == 3) ? (half_base + cur->major_hole_end) : 0;
                  ___U8 *cbytes = ___CAST(___U8*, cur->card_bytes);
                  while (p < end)
                    {
                      ___WORD hdr = *p;
                      int typ;
                      int sub;
                      ___SIZE_TS w;
                      if (h_lo != 0 && p >= h_lo && p < h_hi)
                        {
                          p = h_hi;
                          continue;
                        }
                      if (___TESTTYPE(hdr, ___FORW))
                        {
                          p++;
                          continue;
                        }
                      typ = ___HD_TYP(hdr);
                      sub = ___HD_SUBTYPE(hdr);
                      w = ___HD_WORDS(hdr);
                      if (cur->gc_gen == 1 && typ == ___MOVABLE1 &&
                          sub == ___sWEAK && w != ___WILL_SIZE &&
                          ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IDLE)
                        {
                          ___SIZE_TS wj;
                          for (wj = ___GCHASHTABLE_KEY0; wj + 1 < w; wj += 2)
                            {
                              ___SCMOBJ wk = p[1 + wj];
                              ___SCMOBJ wv = p[1 + wj + 1];
                              if (___MEM_ALLOCATED(wk) && ___TESTTYPE(___BODY0(wk)[-1], ___FORW))
                                gc_verify_fail ("post_gc_deep", "weak_table_dangling_forw_key", cur->pos, ___CAST(___WORD, wj));
                              if (___MEM_ALLOCATED(wv) && ___TESTTYPE(___BODY0(wv)[-1], ___FORW))
                                gc_verify_fail ("post_gc_deep", "weak_table_dangling_forw_val", cur->pos, ___CAST(___WORD, wj));
                            }
                        }
                      if ((typ == ___MOVABLE0 || typ == ___MOVABLE1) &&
                          subtype_is_pure_pointer_array (sub))
                        {
                          ___SIZE_TS j;
                          for (j = 0; j < w; j++)
                            {
                              ___SCMOBJ val = p[1 + j];
                              if (___MEM_ALLOCATED(val))
                                {
                                  ___WORD *vhdr = ___BODY0(val) - 1;
                                  ___msection *dst = gc_radix_lookup_msection (___vms, vhdr);
                                  if (dst != 0 && dst->gc_gen == 0)
                                    {
                                      unsigned int dcidx = ___CAST(unsigned int,
                                        (___CAST(___UWORD, &p[1 + j]) & ___GC_MSECTION_ALIGN_MASK)
                                        >> (___GC_CARD_SHIFT_WORDS + ___LWS));
                                      if (cbytes[dcidx] != 0 ||
                                          ___vms->mem.gc_is_minor_ == ___GC_MODE_FULL ||
                                          ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IDLE)
                                        gc_verify_fail ("post_gc_deep",
                                                        "dangling_ptr_to_young_sec",
                                                        cur->pos, dst->pos);
                                    }
                                  if (dst != 0 && dst->gc_gen == 2 &&
                                      (cur->gc_gen == 1 || dst->surv_age != cur->surv_age))
                                    {
                                      unsigned int cidx = ___CAST(unsigned int,
                                        (___CAST(___UWORD, &p[1 + j]) & ___GC_MSECTION_ALIGN_MASK)
                                        >> (___GC_CARD_SHIFT_WORDS + ___LWS));
                                      if (cbytes[cidx] == 0)
                                        gc_verify_fail ("post_gc_deep",
                                                        "mature_to_survivor_card_clean",
                                                        cur->pos, ___CAST(___WORD, cidx));
                                      if ((___gc_atomic_u64_load_acquire (&cur->card_dirty_chunks) &
                                           (___CAST(___U64, 1) << (cidx >> 5))) == 0)
                                        gc_verify_fail ("post_gc_deep",
                                                        "mature_to_survivor_chunk_bit_missing",
                                                        cur->pos, ___CAST(___WORD, cidx));
                                      if (___WORD_LOAD_ACQUIRE(&cur->card_dirty_any) == 0)
                                        gc_verify_fail ("post_gc_deep",
                                                        "mature_to_survivor_sec_not_dirty",
                                                        cur->pos, dst->pos);
                                      if (___WORD_LOAD_ACQUIRE(&___vms->mem.dirty_sec_hint_overflow_) == 0)
                                        {
                                          ___WORD dcnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.dirty_sec_hint_count_);
                                          ___WORD dcap = ___vms->mem.dirty_sec_hint_cap_;
                                          ___WORD dk;
                                          ___BOOL found_hint = 0;
                                          for (dk = 0; dk < dcnt && dk < dcap; dk++)
                                            if (___vms->mem.dirty_sec_hints_[dk] == cur)
                                              {
                                                found_hint = 1;
                                                break;
                                              }
                                          if (!found_hint)
                                            gc_verify_fail ("post_gc_deep",
                                                            "mature_to_survivor_hint_missing",
                                                            cur->pos, dst->pos);
                                        }
                                    }
                                }
                            }
                        }
                      if (cur->gc_gen == 1 &&
                          ___U8_LOAD_ACQUIRE(&cur->gc_role) == 1 &&
                          cur->immix_hole_lines > 0 &&
                          ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_IDLE)
                        {
                          ___SIZE_TS off_w = ___CAST(___SIZE_TS, p - half_base);
                          unsigned int l_lo = ___CAST(unsigned int, off_w >> ___GC_CARD_SHIFT_WORDS);
                          unsigned int l_hi = ___CAST(unsigned int, (off_w + w) >> ___GC_CARD_SHIFT_WORDS);
                          ___BOOL lo_avail = gc_immix_line_bit_test (cur, l_lo);
                          unsigned int lk;
                          if (lo_avail &&
                              (___subtype_has_scmobj_ptrs(sub) ||
                               (off_w & (___GC_CARD_WORDS - 1)) != 0 ||
                               ((off_w + 1 + w) & (___GC_CARD_WORDS - 1)) != 0))
                            gc_verify_fail ("post_gc_deep", "immix_hole_line_unaligned_obj",
                                            cur->pos, ___CAST(___WORD, off_w));
                          for (lk = l_lo; lk <= l_hi; lk++)
                            if (gc_immix_line_bit_test (cur, lk) != lo_avail)
                              gc_verify_fail ("post_gc_deep", "immix_obj_straddles_avail_hole",
                                              cur->pos, ___CAST(___WORD, off_w));
                          if (lo_avail && (off_w + 1 + w) < cur->mature_words)
                            {
                              unsigned int cbase = ___CAST(unsigned int,
                                (___CAST(___UWORD, half_base) & ___GC_MSECTION_ALIGN_MASK)
                                >> (___GC_CARD_SHIFT_WORDS + ___LWS));
                              unsigned int next_l = ___CAST(unsigned int,
                                (off_w + 1 + w) >> ___GC_CARD_SHIFT_WORDS);
                              if (!gc_immix_line_bit_test (cur, next_l) &&
                                  cbase + next_l < ___GC_MSECTION_CARDS &&
                                  section_card_starts (cur)[cbase + next_l] != 0)
                                gc_verify_fail ("post_gc_deep", "immix_hole_missing_right_firewall",
                                                cur->pos, ___CAST(___WORD, next_l));
                            }
                        }
                      p += 1 + w;
                    }
                  if (p != end)
                    gc_verify_fail ("post_gc_deep", "mature_walk_overshoot",
                                    cur->pos, ___CAST(___WORD, p - end));
                }
            }
          {
            ___SIZE_TS sum_s = 0;
            for (i = 0; i < np; i++)
              {
                ___processor_state sps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);
                ___WORD *sb = ___CAST(___WORD*, sps->mem.still_objs_);
                ___SIZE_TS mw = 0;
                if (sps->mem.young_still_objs_ != 0 || sps->mem.words_young_still_objs_ != 0 ||
                    sps->mem.words_still_objs_deferred_ != 0)
                  gc_verify_fail ("post_gc_deep", "young_still_not_drained", i, sps->mem.words_young_still_objs_);
                for (; sb != 0; sb = ___CAST(___WORD*, sb[___STILL_LINK])) mw += sb[___STILL_LENGTH];
                if (mw != sps->mem.words_mature_still_objs_)
                  gc_verify_fail ("post_gc_deep", "mature_still_mismatch", mw, sps->mem.words_mature_still_objs_);
                sum_s += mw;
              }
            if (sum_s != gc_occupied_words_still_load (___vms))
              gc_verify_fail ("post_gc_deep", "occupied_still_mismatch", sum_s, gc_occupied_words_still_load (___vms));
          }
#ifdef ___SINGLE_VM
          if (___vms->mem.nb_msections_mature_ > 0 ||
              ___vms->mem.nb_msections_survivor_ > 0)
            {
              ___BOOL any_ovf = 0;
              int gi;
              for (i = 0; i < np; i++)
                if (___gc_u32_load_acquire (&___PSTATE_FROM_PROCESSOR_ID(i, ___vms)->mem.gc_glo_hints_.overflow) != 0u)
                  any_ovf = 1;
              for (gi = 0; gi < ___GLO_SUBLIST_COUNT; gi++)
                {
                  ___glo_struct *glo = ___GSTATE->mem.glo_list.sublist[gi].head;
                  while (glo != 0)
                    {
                      ___WORD *gslot = &___GLOCELL(glo->val);
                      ___SCMOBJ gv = *gslot;
                      if (___MEM_ALLOCATED(gv))
                        {
                          ___WORD *gbody = ___BODY0(gv);
                          ___WORD ghdr = gbody[-1];
                          int gvt;
                          if (___TESTTYPE(ghdr, ___FORW))
                            gc_verify_fail ("post_gc_deep", "glo_dangling_forw", gi, 0);
                          gvt = ___HD_TYP(ghdr);
                          if (gvt == ___MOVABLE0)
                            {
                              ___msection *gdst = gc_radix_lookup_msection (___vms, gbody - 1);
                              if (gdst == 0 || gdst->gc_gen != 2)
                                gc_verify_fail ("post_gc_deep", "glo_dangling_eden_ptr",
                                                gi, gdst != 0 ? gdst->gc_gen : -1);
                              if (!any_ovf)
                                {
                                  ___BOOL found_g = 0;
                                  int gp;
                                  for (gp = 0; gp < np && !found_g; gp++)
                                    {
                                      ___processor_state gps = ___PSTATE_FROM_PROCESSOR_ID(gp, ___vms);
                                      unsigned int gcnt = ___gc_u32_load_acquire (&gps->mem.gc_glo_hints_.count);
                                      unsigned int gk;
                                      for (gk = 0u; gk < gcnt; gk++)
                                        if (gps->mem.gc_glo_hints_.entries[gk] == gslot)
                                          {
                                            found_g = 1;
                                            break;
                                          }
                                    }
                                  if (!found_g)
                                    gc_verify_fail ("post_gc_deep", "glo_survivor_hint_missing", gi, 0);
                                }
                            }
                        }
                      glo = glo->next;
                    }
                }
            }
#endif
        }
    }
}

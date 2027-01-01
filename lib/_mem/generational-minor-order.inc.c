/*---------------------------------------------------------------------------*/
/* Standalone young-tail reordering helper:
 *   1. O(1) Virgin Rotation (moves virgin sections after old_alloc ahead of
 *      previously-used young sections).
 *   2. Contiguous quarantine of all full-span Eden from-space sections
 *      (gc_role == 8) to the very tail, strictly behind stacks and promotion
 *      destinations.
 *
 * Kept self-contained so both `lib/_mem/generational-minor.inc` and
 * direct-source formal verification harnesses compile the exact same logic. */

#ifndef ___GC_GENERATIONAL_MINOR_ORDER_INC
#define ___GC_GENERATIONAL_MINOR_ORDER_INC

static ___msection *gc_reorder_young_tail_before_stacks
   ___P((___msections *ms,
         ___msection *yh,
         ___msection *old_alloc,
         int quar_count,
         unsigned char *out_needs_virgin_sweep,
         ___msection **out_quar_head),
        (ms, yh, old_alloc, quar_count,
         out_needs_virgin_sweep, out_quar_head)
___msections *ms;
___msection *yh;
___msection *old_alloc;
int quar_count;
unsigned char *out_needs_virgin_sweep;
___msection **out_quar_head;)
{
  ___msection *prefix_tail = (yh != 0) ? yh->prev : 0;

  /* 1. O(1) Virgin Rotation: move virgin sections (old_alloc->next .. ms->tail)
   *    ahead of previously-used young sections (yh .. old_alloc). */
  if (yh != 0 &&
      old_alloc != 0 &&
      old_alloc->next != 0)
    {
      ___BOOL old_alloc_in_young = 0;
      ___msection *chk;
      for (chk = yh; chk != 0; chk = chk->next)
        if (chk == old_alloc)
          {
            old_alloc_in_young = 1;
            break;
          }
      if (old_alloc_in_young)
        {
          ___msection *v_head = old_alloc->next;
          ___msection *v_tail = ms->tail;
          ___msection *y_head = yh;
          ___msection *y_tail = old_alloc;

          if (prefix_tail != 0)
            prefix_tail->next = v_head;
          else
            ms->head = v_head;
          v_head->prev = prefix_tail;
          v_tail->next = y_head;
          y_head->prev = v_tail;
          y_tail->next = 0;
          ms->tail = y_tail;
          yh = v_head;
          if (out_needs_virgin_sweep != 0)
            *out_needs_virgin_sweep = 1;
        }
    }

  /* 2. Quarantine all gc_role == 8 full-span Eden from-space sections
   *    contiguously at the very tail, strictly behind stacks and destinations. */
  if (quar_count > 0 && yh != 0)
    {
      ___msection *keep_head = 0, *keep_tail = 0;
      ___msection *quar_head = 0, *quar_tail = 0;
      ___msection *cur = yh;
      while (cur != 0)
        {
          ___msection *nxt = cur->next;
          cur->prev = 0;
          cur->next = 0;
          if (___U8_LOAD_ACQUIRE(&cur->gc_role) == 8)
            {
              if (quar_tail != 0) { quar_tail->next = cur; cur->prev = quar_tail; }
              else quar_head = cur;
              quar_tail = cur;
            }
          else
            {
              if (keep_tail != 0) { keep_tail->next = cur; cur->prev = keep_tail; }
              else keep_head = cur;
              keep_tail = cur;
            }
          cur = nxt;
        }
      if (keep_head != 0)
        {
          if (prefix_tail != 0)
            prefix_tail->next = keep_head;
          else
            ms->head = keep_head;
          keep_head->prev = prefix_tail;
          if (quar_head != 0)
            {
              keep_tail->next = quar_head;
              quar_head->prev = keep_tail;
              ms->tail = quar_tail;
            }
          else
            ms->tail = keep_tail;
          yh = keep_head;
        }
      else if (quar_head != 0)
        {
          if (prefix_tail != 0)
            prefix_tail->next = quar_head;
          else
            ms->head = quar_head;
          quar_head->prev = prefix_tail;
          ms->tail = quar_tail;
          yh = quar_head;
        }
      if (out_quar_head != 0)
        *out_quar_head = quar_head;
    }

  return yh;
}

#ifdef ___INCLUDED_FROM_MEM

static inline int gc_admit_full_immix
   ___P((___virtual_machine_state ___vms,
         int np,
         int total_sec,
         int mature_sec,
         int young_sec,
         int used_full_eden,
         int cap_sec,
         ___BOOL bounded_fc_safe),
        (___vms,
         np,
         total_sec,
         mature_sec,
         young_sec,
         used_full_eden,
         cap_sec,
         bounded_fc_safe)
___virtual_machine_state ___vms;
int np;
int total_sec;
int mature_sec;
int young_sec;
int used_full_eden;
int cap_sec;
___BOOL bounded_fc_safe;)
{
  /* Full non-moving Immix GC promotes live Eden + Survivor into Mature before
   * sweeping Mature in-place. Ensure 2*np clean young sections upfront (expanding
   * strictly within cap_sec when max_heap > 0); on-demand To-Space splicing
   * supplies any additional promo sections up to cap_sec. Under tight max_heap,
   * only require np clean stack sections when active workers can promote lazily. */
  if (___vms->mem.custom_msection_alloc_ == 0)
    {
      int fc_need_young = 2 * np;
      if (young_sec - used_full_eden < fc_need_young)
        {
          int add_secs = fc_need_young - (young_sec - used_full_eden);
          int needed_total = total_sec + add_secs;
          if (___GSTATE->setup_params.max_heap > 0 && needed_total > cap_sec)
            needed_total = cap_sec;
          if (needed_total > total_sec)
            {
              adjust_msections (___vms, &___vms->mem.the_msections_, needed_total);
              gc_refresh_young_head (___vms);
              gc_radix_rebuild (___vms);
              young_sec = ___vms->mem.the_msections_->nb_sections - mature_sec - ___vms->mem.nb_msections_survivor_;
            }
        }
    }
  if (young_sec - used_full_eden < np)
    return ___GC_MODE_FULL;
  if (young_sec - used_full_eden < np + 1 && bounded_fc_safe)
    return ___GC_MODE_FULL;
  return ___GC_MODE_FULL_IMMIX;
}


static inline int gc_admit_full_compact
   ___P((___virtual_machine_state ___vms,
         int np,
         int total_sec,
         int mature_sec,
         int young_sec,
         int used_full_eden,
         int cap_sec,
         ___BOOL bounded_fc_safe),
        (___vms,
         np,
         total_sec,
         mature_sec,
         young_sec,
         used_full_eden,
         cap_sec,
         bounded_fc_safe)
___virtual_machine_state ___vms;
int np;
int total_sec;
int mature_sec;
int young_sec;
int used_full_eden;
int cap_sec;
___BOOL bounded_fc_safe;)
{
  /* Full-span-safe Cheney compaction (___GC_MODE_FULL):
   * Quarantine all full-span sections as read-only from-space. Admitted under
   * both unbounded and bounded heaps whenever `bounded_fc_safe` holds
   * (`Q + live_copy + 2*np <= cap_sec`); ensures `2*np` clean
   * sections upfront (expanding strictly within `cap_sec`) and splices any
   * additional To-Space on demand strictly inside `cap_sec`. */
  ___msection *cs;
  int clean_secs = 0;

  ___vms->mem.major_deferred_compact_pending_ = 0;
  ___vms->mem.minor_pre_mature_words_ = ___vms->mem.occupied_words_mature_movable_;
  if (!bounded_fc_safe || ___vms->mem.custom_msection_alloc_ != 0)
    return gc_admit_full_immix (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, 0);
  for (cs = ___vms->mem.the_msections_->head; cs != 0; cs = cs->next)
    {
      if (cs->gc_full_span == 0)
        clean_secs++;
    }
  if (clean_secs < 2 * np)
    {
      int add_secs = 2 * np - clean_secs;
      int needed_total = total_sec + add_secs;
      if (___GSTATE->setup_params.max_heap > 0 && needed_total > cap_sec)
        return gc_admit_full_immix (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, 0);
      adjust_msections (___vms, &___vms->mem.the_msections_, needed_total);
      if (___vms->mem.the_msections_->nb_sections < needed_total)
        return gc_admit_full_immix (___vms, np, total_sec, mature_sec, young_sec, used_full_eden, cap_sec, 0);
      gc_refresh_young_head (___vms);
      gc_radix_rebuild (___vms);
    }
  return ___GC_MODE_FULL;
}


/*
 * Prepare immutable pre-GC `minor_scan_words` and zeroed `card_bytes[]` across
 * ONLY the O(Inbound(E) + D + Surv) sections scanned by tracked `MINOR_EVAC`,
 * avoiding an O(M) mature-prefix walk and preserving `dirty_sec_scan_overflow_ == 0`.
 */
static inline void gc_prepare_tracked_evac_scan_bounds_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___WORD k;
  ___WORD d_n = ___vms->mem.dirty_sec_scan_count_;
  ___WORD in_n = ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_inbound_count_);

  for (k = 0; k < d_n; k++)
    {
      ___msection *ds = ___vms->mem.dirty_sec_scan_[k];
      if (ds != 0)
        {
          unsigned char role = ___U8_LOAD_ACQUIRE(&ds->gc_role);
          if ((ds->gc_gen == 1 && (role == 1 || role == 2)) ||
              (ds->gc_gen == 2 && role == 7))
            {
              memset (___CAST(void*, ds->card_bytes), 0, sizeof (ds->card_bytes));
              ___gc_atomic_u64_store_release (&ds->card_dirty_chunks, 0);
              ___U8_STORE_RELAXED(&ds->card_bytes_clean, 1);
            }
        }
    }

  if (in_n > ___GC_EVAC_CAND_HINT_CAP)
    in_n = ___GC_EVAC_CAND_HINT_CAP;
  for (k = 0; k < in_n; k++)
    {
      ___msection *in_s = ___CAST(___msection*,
        ___WORD_LOAD_ACQUIRE(
          ___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_inbound_hints_[k])));
      if (in_s != 0 && in_s->gc_gen == 1)
        {
          unsigned char role = ___U8_LOAD_ACQUIRE(&in_s->gc_role);
          in_s->minor_scan_words = in_s->mature_words;
          if ((role == 1 || role == 2) &&
              ___U8_LOAD_RELAXED(&in_s->card_bytes_clean) == 0)
            {
              memset (___CAST(void*, in_s->card_bytes), 0, sizeof (in_s->card_bytes));
              ___gc_atomic_u64_store_release (&in_s->card_dirty_chunks, 0);
              ___U8_STORE_RELAXED(&in_s->card_bytes_clean, 1);
            }
        }
    }

  if (___vms->mem.nb_msections_survivor_ > 0 && ___vms->mem.survivor_head_ != 0)
    {
      ___msection *ss = ___vms->mem.survivor_head_;
      int srem = ___vms->mem.nb_msections_survivor_;
      while (srem > 0 && ss != 0)
        {
          if (ss->gc_gen == 2 && ___U8_LOAD_ACQUIRE(&ss->gc_role) == 7)
            {
              ss->minor_scan_words = ss->mature_words;
              ___WORD_STORE_RELEASE(&ss->card_dirty_any, 0);
              if (___U8_LOAD_RELAXED(&ss->card_bytes_clean) == 0)
                {
                  memset (___CAST(void*, ss->card_bytes), 0, sizeof (ss->card_bytes));
                  ___gc_atomic_u64_store_release (&ss->card_dirty_chunks, 0);
                  ___U8_STORE_RELAXED(&ss->card_bytes_clean, 1);
                }
            }
          ss = ss->next;
          srem--;
        }
    }
}

#endif

#endif

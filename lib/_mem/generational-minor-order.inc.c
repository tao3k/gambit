/*---------------------------------------------------------------------------*/
/* Standalone young-tail reordering helper:
 *   1. O(1) Virgin Rotation (moves virgin sections after old_alloc ahead of
 *      previously-used young sections).
 *   2. Contiguous quarantine of all full-span Eden from-space sections
 *      (gc_role == 8) to the very tail, strictly behind stacks and promotion
 *      destinations.
 *
 * Kept self-contained so both `lib/_mem/generational-minor.inc.c` and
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
          if (cur->gc_role == 8)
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

#endif

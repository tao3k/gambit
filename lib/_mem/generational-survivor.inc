/*---------------------------------------------------------------------------*/

/*
 * Two-step adaptive Survivor band (gc_gen == 2, objects keep ___MOVABLE0 tag)
 * positioned between the Mature prefix (gc_gen == 1) and young_head_ (stacks +
 * Eden, gc_gen == 0):
 *
 *   [ Mature (nb_msections_mature_) | Survivor (nb_msections_survivor_) |
 *     Stacks (np) | Free/Eden ]
 *
 * Implements closed-loop demographic feedback (Ungar & Jackson OOPSLA'88 /
 * TOPLAS'92; Beltway PLDI'02):
 *   - State 0 (Infant Mortality): direct 1-step promotion, zero Survivor cost.
 *   - State 1 (Medium-Lived Aging): activated when Eden survival >= 25% and
 *     >= 1 MiB; absorbs cyclic/sliding-window working sets in Survivor so they
 *     die before reaching Mature; cools down after 2 low-survival cycles.
 *   - State 2 (Permanent Build Bypass): bypassed back to 1-step promotion when
 *     >= 75% of >= 8 MiB Survivor persists alongside >= 50% Eden survival for
 *     3 consecutive cycles, avoiding 2x copying during permanent heap builds.
 */


/*
 * Classify a ___MOVABLE0 object header during Minor/Full GC:
 *   0 = Old Eden from-space (copy to Survivor if surv_on, else Mature)
 *   1 = Old Survivor from-space (promote to Mature ___MOVABLE1)
 *   2 = New Survivor to-space (already live in this GC; do NOT re-copy)
 */
static inline int gc_movable0_loc
   ___P((___msection *sec,
         ___WORD *hdr_ptr),
        (sec,
         hdr_ptr)
___msection *sec;
___WORD *hdr_ptr;)
{
  if (sec->gc_gen == 2)
    return (sec->gc_role == 6) ? 1 : 2;
  if (sec->gc_role == 7)
    {
      if (sec->gc_full_span != 0)
        return 2;
      {
        ___WORD *half_base = sec->base + sec->active_offset;
        if (hdr_ptr >= half_base && hdr_ptr < half_base + (___MSECTION_SIZE >> 1))
          return 2;
      }
    }
  return 0;
}


/*
 * L1D-friendly direct-mapped cache for gc_movable0_loc:
 * All 1 MiB self-aligned ___msection headers collide in L1D Cache Set 0.
 * Caching uniform-role msections in a 1 KiB per-processor array eliminates
 * Set-0 conflict misses across up to 128 MiB of live Eden/Survivor sections.
 * Half-span role-7 sections (whose loc depends on active_offset) bypass the
 * cache and bump surv_claim_epoch_ on claim so stale entries cannot exist.
 */
static inline int gc_movable0_loc_cached
   ___P((___processor_state ___ps,
         ___virtual_machine_state ___vms,
         ___WORD *hdr_ptr),
        (___ps,
         ___vms,
         hdr_ptr)
___processor_state ___ps;
___virtual_machine_state ___vms;
___WORD *hdr_ptr;)
{
  ___UWORD sec_u = ___CAST(___UWORD, hdr_ptr) & ~___GC_MSECTION_ALIGN_MASK;
  ___UWORD epoch =
    ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___vms->mem.surv_claim_epoch_));
  unsigned int idx;
  ___UWORD ent;

  if (___EXPECT_FALSE(___ps->mem.gc_m0_cache_epoch_ != epoch))
    {
      memset (___ps->mem.gc_m0_loc_cache_, 0, sizeof (___ps->mem.gc_m0_loc_cache_));
      ___ps->mem.gc_m0_cache_epoch_ = epoch;
    }

  idx = ___CAST(unsigned int,
                ((sec_u >> (___LWS + 17)) ^ (sec_u >> (___LWS + 24))) &
                (___GC_M0_LOC_CACHE_SIZE - 1));
  ent = ___ps->mem.gc_m0_loc_cache_[idx];
  if (___EXPECT_TRUE((ent & ~___CAST(___UWORD, 3)) == sec_u))
    return ___CAST(int, ent & 3);

  {
    ___msection *src_sec = ___CAST(___msection*, sec_u);
    int loc = gc_movable0_loc (src_sec, hdr_ptr);
    if (!(src_sec->gc_role == 7 && src_sec->gc_full_span == 0))
      ___ps->mem.gc_m0_loc_cache_[idx] = sec_u | ___CAST(___UWORD, loc);
    return loc;
  }
}


static inline ___BOOL gc_movable0_is_fromspace
   ___P((___virtual_machine_state ___vms,
         ___WORD *hdr_ptr),
        (___vms,
         hdr_ptr)
___virtual_machine_state ___vms;
___WORD *hdr_ptr;)
{
  if (___vms->mem.custom_msection_alloc_ != 0)
    return 1;
  {
    ___msection *sec =
      ___CAST(___msection*, ___CAST(___UWORD, hdr_ptr) & ~___GC_MSECTION_ALIGN_MASK);
    return gc_movable0_loc (sec, hdr_ptr) != 2;
  }
}


static inline void gc_dirty_mature_range
   ___P((___msection *sec,
         ___WORD *lo,
         ___WORD *hi),
        (sec,
         lo,
         hi)
___msection *sec;
___WORD *lo;
___WORD *hi;)
{
  if (sec == 0 || hi <= lo)
    return;
  {
    ___UWORD base_u = ___CAST(___UWORD, sec);
    unsigned int c0 =
      ___CAST(unsigned int, (___CAST(___UWORD, lo) - base_u) >> (___GC_CARD_SHIFT_WORDS + ___LWS));
    unsigned int c1 =
      ___CAST(unsigned int, (___CAST(___UWORD, hi - 1) - base_u) >> (___GC_CARD_SHIFT_WORDS + ___LWS));
    unsigned int c;
    if (c1 >= ___GC_MSECTION_CARDS)
      c1 = ___GC_MSECTION_CARDS - 1u;
    for (c = c0; c <= c1; c++)
      ___U8_STORE_RELEASE(&sec->card_bytes[c], 1);
    ___WORD_STORE_RELEASE(&sec->card_dirty_any, 1);
  }
}


___HIDDEN void start_surv_chunk
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  surv_heap_chunk_start = surv_heap_ptr;
  surv_heap_chunk_limit = surv_heap_ptr + ___MSECTION_CHUNK;
}


___HIDDEN void end_surv_chunk
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  *surv_heap_ptr++ = NULL_CHUNK_LINK;
  publish_heap_chunk (___ps, surv_heap_chunk_start, surv_heap_ptr);
}


___HIDDEN void prepare_surv_msection
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  surv_heap_limit -= 2; /* leave space for 2 end of chunk markers */
  *surv_heap_ptr++ = NULL_CHUNK_LINK;
  start_surv_chunk (___ps);
}


___HIDDEN void set_surv_heap_msection
   ___P((___processor_state ___ps,
         ___msection *ms),
        (___ps,
         ms)
___processor_state ___ps;
___msection *ms;)
{
  if (ms != stack_msection &&
      (ms->gc_flags & ___GC_SEC_VIRGIN_EMPTY) != 0 &&
      ___GSTATE->setup_params.max_heap == 0 &&
      ___VMSTATE_FROM_PSTATE(___ps)->mem.custom_msection_alloc_ == 0)
    {
      ms->active_offset = 0;
      ms->gc_full_span = 1;
      ms->gc_flags &= ~___GC_SEC_VIRGIN_EMPTY;
      surv_msection = ms;
      surv_heap_start = ms->base;
      surv_heap_limit = ms->base + ___MSECTION_SIZE;
      surv_heap_ptr = surv_heap_start;
    }
  else
    {
      ms->gc_full_span = 0;
      surv_msection = ms;
      surv_heap_start = ms->base + ms->active_offset;
      surv_heap_limit = surv_heap_start + (___MSECTION_SIZE >> 1);
      surv_heap_ptr = surv_heap_start;
    }
}


___HIDDEN void seal_surv_msection_pstate
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___msection *sm = surv_msection;
  if (sm != 0)
    {
      if (surv_heap_ptr > surv_heap_start + 1)
        {
          *surv_heap_ptr++ = NULL_CHUNK_LINK;
          sm->mature_words =
            ___CAST(___SIZE_TS, surv_heap_ptr - surv_heap_start);
          sm->gc_role = 7;
        }
      else
        {
          sm->mature_words = 0;
          sm->gc_role = 0;
          sm->gc_full_span = 0;
        }
      surv_msection = 0;
      surv_heap_start = 0;
      surv_heap_ptr = 0;
      surv_heap_limit = 0;
      surv_heap_chunk_start = 0;
      surv_heap_chunk_limit = 0;
    }
}


___HIDDEN ___BOOL next_surv_heap_msection
   ___P((___processor_state ___ps),
        (___ps)
___processor_state ___ps;)
{
  ___msection *ms;

  if (surv_msection != 0)
    {
      surv_msection->mature_words =
        ___CAST(___SIZE_TS, surv_heap_ptr - surv_heap_start);
      surv_msection->gc_role = 7;
      surv_msection = 0;
    }

  ALLOC_MEM_LOCK();
  if (the_msections == 0 ||
      alloc_msection == 0 ||
      (nb_msections_assigned != nb_msections_mature + nb_msections_survivor &&
       (alloc_msection->next == 0 || alloc_msection->next->gc_role == 8)))
    ms = 0;
  else
    ms = next_msection_without_locking (___ps, stack_msection);
  ALLOC_MEM_UNLOCK();

  if (ms == 0 || ms == stack_msection)
    {
      surv_msection = 0;
      surv_heap_start = 0;
      surv_heap_ptr = 0;
      surv_heap_limit = 0;
      surv_heap_chunk_start = 0;
      surv_heap_chunk_limit = 0;
      return 0;
    }

  ms->gc_role = 7;
  set_surv_heap_msection (___ps, ms);
  if (ms->gc_full_span == 0)
    ___FETCH_AND_ADD_WORD(&___VMSTATE_FROM_PSTATE(___ps)->mem.surv_claim_epoch_, 1);
  prepare_surv_msection (___ps);
  return 1;
}


/*
 * Copy one Old Eden (___MOVABLE0, m0_loc == 0) object into the processor's
 * Survivor to-space (gc_role == 7, preserving ___MOVABLE0 header).
 * Keeps salloc/slimit in caller registers across objects; only syncs back
 * to surv_heap_ptr/surv_heap_limit on chunk or msection rollover.
 */
static inline ___BOOL gc_try_copy_eden_to_survivor
   ___P((___processor_state ___ps,
         ___WORD *cell,
         ___WORD obj,
         ___WORD *body,
         ___WORD head,
         int subtype,
         ___BOOL is_single,
         ___WORD **salloc_io,
         ___WORD **slimit_io,
         ___msection **tail_mat_sec_io,
         ___WORD **next_cell_out),
        (___ps,
         cell,
         obj,
         body,
         head,
         subtype,
         is_single,
         salloc_io,
         slimit_io,
         tail_mat_sec_io,
         next_cell_out)
___processor_state ___ps;
___WORD *cell;
___WORD obj;
___WORD *body;
___WORD head;
int subtype;
___BOOL is_single;
___WORD **salloc_io;
___WORD **slimit_io;
___msection **tail_mat_sec_io;
___WORD **next_cell_out;)
{
  ___SIZE_TS words = ___HD_WORDS(head);
  ___WORD *salloc = *salloc_io;
  ___WORD *slimit = *slimit_io;
#if ___WS == 4
  ___BOOL pad = 0;
#endif

  (void)is_single;

#if ___WS == 4
  while (___EXPECT_FALSE(salloc == 0 ||
                         salloc + words + (subtype >= ___sS64VECTOR ? 2 : 1) > slimit))
#else
  while (___EXPECT_FALSE(salloc == 0 || salloc + words + 1 > slimit))
#endif
    {
      if (surv_msection != 0)
        {
          surv_heap_ptr = salloc;
          end_surv_chunk (___ps);
        }
      if (!next_surv_heap_msection (___ps))
        {
          *salloc_io = 0;
          *slimit_io = 0;
          return 0;
        }
      salloc = surv_heap_ptr;
      slimit = surv_heap_limit;
    }

#if ___WS != 8
  if (subtype >= ___sS64VECTOR)
    {
      if ((___CAST(___WORD, salloc) & (8 - 1)) == 0)
        *salloc++ = ___MAKE_HD(0, ___sVECTOR, ___MOVABLE0);
      else
        pad = 1;
    }
#endif

  *salloc++ = head;

#ifdef ___SINGLE_THREADED_VMS
  body[-1] = ___TAG(salloc - ___REFERENCE_TO_BODY, ___FORW);
#else
  if (is_single)
    {
      body[-1] = ___TAG(salloc - ___REFERENCE_TO_BODY, ___FORW);
    }
  else
    {
      ___WORD head_now =
        ___COMPARE_AND_SWAP_WORD(&body[-1],
                                 head,
                                 ___TAG(salloc - ___REFERENCE_TO_BODY, ___FORW));
      if (head_now != head)
        {
          ___SCMOBJ fw = ___TAG(___UNTAG_AS(head_now, ___FORW), ___TYP(obj));
          salloc--;
          *salloc_io = salloc;
          *slimit_io = slimit;
          *cell = fw;
          if (___HD_TYP(___BODY0(fw)[-1]) == ___MOVABLE0)
            {
              ___ps->mem.gc_saw_surv_ = 1;
              if (*tail_mat_sec_io != 0)
                gc_dirty_mature_range (*tail_mat_sec_io, cell, cell + 1);
            }
          *next_cell_out = 0;
          return 1;
        }
    }
#endif

  *cell = ___TAG(salloc - ___REFERENCE_TO_BODY, ___TYP(obj));
  ___ps->mem.gc_saw_surv_ = 1;
  if (*tail_mat_sec_io != 0)
    gc_dirty_mature_range (*tail_mat_sec_io, cell, cell + 1);
  *tail_mat_sec_io = 0;

  if (words > 0 && subtype <= ___sBOXVALUES)
    *next_cell_out = salloc;
  else
    *next_cell_out = 0;

  if (___EXPECT_TRUE(words == 2))
    {
      salloc[0] = body[0];
      salloc[1] = body[1];
      salloc += 2;
    }
  else
    {
      while (words > 0)
        {
          *salloc++ = *body++;
          words--;
        }
    }

#if ___WS == 4
  if (pad)
    *salloc++ = ___MAKE_HD(0, ___sVECTOR, ___MOVABLE0);
#endif

  if (___EXPECT_FALSE(salloc >= surv_heap_chunk_limit))
    {
      surv_heap_ptr = salloc;
      end_surv_chunk (___ps);
      if (surv_heap_ptr >= surv_heap_limit)
        {
          surv_msection->mature_words =
            ___CAST(___SIZE_TS, surv_heap_ptr - surv_heap_start);
          surv_msection->gc_role = 7;
          surv_msection = 0;
          surv_heap_ptr = 0;
          surv_heap_limit = 0;
          salloc = 0;
          slimit = 0;
        }
      else
        {
          start_surv_chunk (___ps);
          salloc = surv_heap_ptr;
          slimit = surv_heap_limit;
        }
    }

  *salloc_io = salloc;
  *slimit_io = slimit;
  return 1;
}


/*
 * Post-Minor upgrade of a freshly promoted lower-half (active_offset == 0)
 * mature section to full 1 MiB span (gc_full_span = 1): once copying from the
 * dead upper half has completed, expose [aligned_next .. ___MSECTION_SIZE) as
 * a card-aligned Immix hole so mature sections achieve 100% space utilization.
 */
___HIDDEN void gc_upgrade_promoted_full_span
   ___P((___virtual_machine_state ___vms,
         ___msection *s),
        (___vms,
         s)
___virtual_machine_state ___vms;
___msection *s;)
{
  if (s->gc_full_span == 0 &&
      s->active_offset == 0 &&
      ___GSTATE->setup_params.max_heap == 0 &&
      ___vms->mem.custom_msection_alloc_ == 0)
    {
      ___SIZE_TS aligned_next =
        (s->mature_words + (___GC_CARD_WORDS - 1)) &
        ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
      if (aligned_next < ___MSECTION_SIZE &&
          (___MSECTION_SIZE - aligned_next) >= ___GC_IMMIX_MIN_HOLE_WORDS)
        {
          if (aligned_next > s->mature_words)
            gc_immix_emit_filler (s, s->base, s->mature_words, aligned_next);
          s->mature_words = aligned_next;
          s->gc_full_span = 1;
          s->major_hole_count = 0;
          s->major_hole_start = 0;
          s->major_hole_end = 0;
          gc_immix_push_hole (s, aligned_next, ___MSECTION_SIZE);
        }
    }
}


/* Recompute survivor_head_ and young_head_ from the mature + survivor prefix. */
___HIDDEN void gc_refresh_young_head
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___msections *ms = ___vms->mem.the_msections_;
  ___msection *s;
  int rem;

  if (ms == 0 || ms->nb_sections == 0)
    {
      ___vms->mem.survivor_head_ = 0;
      ___vms->mem.young_head_ = 0;
      return;
    }

  s = ms->head;
  rem = ___vms->mem.nb_msections_mature_;
  while (rem > 0 && s != 0)
    {
      s = s->next;
      rem--;
    }

  ___vms->mem.survivor_head_ = (___vms->mem.nb_msections_survivor_ > 0) ? s : 0;
  rem = ___vms->mem.nb_msections_survivor_;
  while (rem > 0 && s != 0)
    {
      s = s->next;
      rem--;
    }

  ___vms->mem.young_head_ = s;
}


/*
 * Splice a newly-promoted section `s` (currently in the young tail) into the
 * mature prefix immediately before `survivor_head_` (or `young_head_` when no
 * Survivor band is present). Cards were already reset before copying and may
 * hold live Mature->Survivor dirty marks set during this Minor GC, so do NOT
 * reset cards here.
 */
___HIDDEN void move_msection_to_mature_prefix
   ___P((___virtual_machine_state ___vms,
         ___msection *s),
        (___vms,
         s)
___virtual_machine_state ___vms;
___msection *s;)
{
  ___msections *ms = ___vms->mem.the_msections_;
  ___msection *yh =
    (___vms->mem.nb_msections_survivor_ > 0 && ___vms->mem.survivor_head_ != 0)
    ? ___vms->mem.survivor_head_
    : ___vms->mem.young_head_;

  if (s == 0 || ms == 0)
    return;

  if (s == yh)
    {
      if (s == ___vms->mem.young_head_)
        ___vms->mem.young_head_ = s->next;
    }
  else
    {
      if (s->prev != 0)
        s->prev->next = s->next;
      else
        ms->head = s->next;

      if (s->next != 0)
        s->next->prev = s->prev;
      else
        ms->tail = s->prev;

      if (yh == 0)
        {
          s->prev = ms->tail;
          s->next = 0;
          if (ms->tail != 0)
            ms->tail->next = s;
          else
            ms->head = s;
          ms->tail = s;
        }
      else
        {
          s->prev = yh->prev;
          s->next = yh;
          if (yh->prev != 0)
            yh->prev->next = s;
          else
            ms->head = s;
          yh->prev = s;
        }
    }

  s->gc_gen = 1;
  s->gc_role = 1;
  ___vms->mem.nb_msections_mature_++;
  ___vms->mem.occupied_words_mature_movable_ += s->mature_words;
}


/*
 * Reset every section in the mature + survivor prefix back to young (used at
 * Full GC entry). Does NOT flip active_offset here; Full GC setup flips
 * active_offset uniformly across every section so old live data stays intact
 * in the opposite half while Full GC copies.
 */
___HIDDEN void reset_all_mature_sections_to_young
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___msections *ms = ___vms->mem.the_msections_;

  if (ms != 0)
    {
      ___msection *s = ms->head;
      int n = ___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_survivor_;
      while (n > 0 && s != 0)
        {
          s->gc_gen = 0;
          s->gc_role = 0;
          s->mature_words = 0;
          s->major_snapshot_words = 0;
          s->major_hole_start = 0;
          s->major_hole_end = 0;
          gc_section_reset_cards (s);
          s = s->next;
          n--;
        }
      ___vms->mem.young_head_ = ms->head;
    }
  else
    {
      ___vms->mem.young_head_ = 0;
    }

  ___vms->mem.nb_msections_mature_ = 0;
  ___vms->mem.nb_msections_survivor_ = 0;
  ___vms->mem.survivor_head_ = 0;
  ___vms->mem.occupied_words_mature_movable_ = 0;
  ___vms->mem.occupied_words_survivor_ = 0;
  ___vms->mem.minor_surv_enabled_ = 0;
}


/* Splice a newly-filled Survivor section (gc_role == 7) immediately before young_head_. */
___HIDDEN void move_msection_to_survivor_band
   ___P((___virtual_machine_state ___vms,
         ___msection *s),
        (___vms,
         s)
___virtual_machine_state ___vms;
___msection *s;)
{
  ___msections *ms = ___vms->mem.the_msections_;
  ___msection *yh = ___vms->mem.young_head_;

  if (s == 0 || ms == 0)
    return;

  if (s == yh)
    {
      ___vms->mem.young_head_ = s->next;
    }
  else
    {
      if (s->prev != 0)
        s->prev->next = s->next;
      else
        ms->head = s->next;

      if (s->next != 0)
        s->next->prev = s->prev;
      else
        ms->tail = s->prev;

      if (yh == 0)
        {
          s->prev = ms->tail;
          s->next = 0;
          if (ms->tail != 0)
            ms->tail->next = s;
          else
            ms->head = s;
          ms->tail = s;
        }
      else
        {
          s->prev = yh->prev;
          s->next = yh;
          if (yh->prev != 0)
            yh->prev->next = s;
          else
            ms->head = s;
          yh->prev = s;
        }
    }

  if (___vms->mem.nb_msections_survivor_ == 0)
    ___vms->mem.survivor_head_ = s;

  s->gc_gen = 2;
  s->gc_role = 7;
  ___vms->mem.nb_msections_survivor_++;
  ___vms->mem.occupied_words_survivor_ += s->mature_words;
}


/* Unlink a dying old Survivor section (gc_gen == 2, gc_role == 6) and return it
 * to the free young tail as 100% virgin-empty (both halves reusable). */
___HIDDEN void gc_unlink_dying_survivor_section
   ___P((___virtual_machine_state ___vms,
         ___msection *s),
        (___vms,
         s)
___virtual_machine_state ___vms;
___msection *s;)
{
  ___msections *ms = ___vms->mem.the_msections_;
  if (s == 0 || ms == 0)
    return;

  if (___vms->mem.survivor_head_ == s)
    ___vms->mem.survivor_head_ =
      (___vms->mem.nb_msections_survivor_ > 1) ? s->next : 0;

  if (s != ms->tail)
    {
      if (s->prev != 0)
        s->prev->next = s->next;
      else
        ms->head = s->next;

      if (s->next != 0)
        s->next->prev = s->prev;
      else
        ms->tail = s->prev;

      s->prev = ms->tail;
      s->next = 0;
      if (ms->tail != 0)
        ms->tail->next = s;
      else
        ms->head = s;
      ms->tail = s;
    }

  s->gc_gen = 0;
  s->gc_role = 0;
  s->gc_full_span = 0;
  s->gc_flags = ___GC_SEC_VIRGIN_EMPTY;
  s->active_offset = (___MSECTION_SIZE >> 1);
  s->mature_words = 0;
  s->major_snapshot_words = 0;
  s->major_hole_start = 0;
  s->major_hole_end = 0;
  s->major_hole_count = 0;
  s->major_sweep_state = 0;

  if (___vms->mem.nb_msections_survivor_ > 0)
    ___vms->mem.nb_msections_survivor_--;
}


/*
 * Update closed-loop nursery ramp hysteresis and 3-state demographic feedback
 * at the end of every GC round.
 */
___HIDDEN void gc_update_survivor_feedback_vmstate
   ___P((___virtual_machine_state ___vms,
         ___SIZE_TS evac_removed_words),
        (___vms,
         evac_removed_words)
___virtual_machine_state ___vms;
___SIZE_TS evac_removed_words;)
{
  if (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR ||
      ___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR_EVAC)
    {
      ___SIZE_TS after_w =
        ___vms->mem.occupied_words_mature_movable_ + evac_removed_words;
      ___SIZE_TS mature_added_w =
        (after_w > ___vms->mem.minor_pre_mature_words_)
        ? (after_w - ___vms->mem.minor_pre_mature_words_)
        : 0;
      ___SIZE_TS surv_added_w = ___vms->mem.occupied_words_survivor_;
      ___SIZE_TS eden_surv_w =
        ___vms->mem.minor_surv_enabled_ ? surv_added_w : mature_added_w;
      ___SIZE_TS prev_surv_w = ___vms->mem.minor_prev_surv_words_;
      ___SIZE_TS yalloc_w = ___vms->mem.minor_young_allocated_words_;
      ___BOOL high_eden_surv =
        (yalloc_w >= (___MSECTION_SIZE >> 1) &&
         eden_surv_w >= ___MSECTION_SIZE &&
         (eden_surv_w * 4 >= yalloc_w ||
          eden_surv_w >= (___CAST(___SIZE_TS, 8) * ___MSECTION_SIZE)));
      ___BOOL low_eden_surv =
        (eden_surv_w < ___MSECTION_SIZE &&
         (yalloc_w == 0 || eden_surv_w * 7 < yalloc_w));

      ___vms->mem.minor_promoted_words_ = mature_added_w;

      if (yalloc_w >= (___MSECTION_SIZE >> 1) &&
          eden_surv_w * 2 >= yalloc_w)
        {
          if (___vms->mem.high_survival_streak_ < ___GC_HIGH_SURVIVAL_MAX_STREAK)
            ___vms->mem.high_survival_streak_++;
        }
      else
        {
          ___vms->mem.high_survival_streak_ = 0u;
        }

      if (!___vms->mem.surv_demand_active_)
        {
          if (high_eden_surv)
            {
              ___vms->mem.surv_demand_active_ = 1;
              ___vms->mem.surv_low_cooldown_ = 0u;
              ___vms->mem.perm_build_streak_ = 0u;
            }
        }
      else if (___vms->mem.minor_surv_enabled_)
        {
          if (prev_surv_w >= (___CAST(___SIZE_TS, 8) * ___MSECTION_SIZE) &&
              mature_added_w * 4 >= prev_surv_w * 3 &&
              yalloc_w >= (___MSECTION_SIZE >> 1) &&
              surv_added_w * 2 >= yalloc_w)
            {
              if (___vms->mem.perm_build_streak_ < 4u)
                ___vms->mem.perm_build_streak_++;
              ___vms->mem.surv_low_cooldown_ = 0u;
            }
          else
            {
              ___vms->mem.perm_build_streak_ = 0u;
              if (low_eden_surv)
                {
                  if (++___vms->mem.surv_low_cooldown_ >= 2u)
                    {
                      ___vms->mem.surv_demand_active_ = 0;
                      ___vms->mem.surv_low_cooldown_ = 0u;
                    }
                }
              else
                ___vms->mem.surv_low_cooldown_ = 0u;
            }
        }
      else
        {
          if (yalloc_w >= (___MSECTION_SIZE >> 1) &&
              mature_added_w * 2 < yalloc_w)
            {
              ___vms->mem.perm_build_streak_ = 0u;
              if (low_eden_surv)
                ___vms->mem.surv_demand_active_ = 0;
            }
        }
    }
  else
    {
      ___vms->mem.minor_promoted_words_ = 0;
      ___vms->mem.high_survival_streak_ = 0u;
      ___vms->mem.perm_build_streak_ = 0u;
      ___vms->mem.surv_low_cooldown_ = 0u;
      ___vms->mem.surv_demand_active_ = 0;
    }
}

/*---------------------------------------------------------------------------*/

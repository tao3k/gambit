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
  unsigned char role = ___U8_LOAD_ACQUIRE(&sec->gc_role);
  if (sec->gc_gen == 2)
    return (role == 6) ? 1 : 2;
  if (role == 7)
    {
      if (___U8_LOAD_ACQUIRE(&sec->gc_full_span) != 0)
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
    ___CAST(___UWORD, ___WORD_LOAD_ACQUIRE(&___vms->mem.surv_claim_epoch_));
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
    if (!(___U8_LOAD_ACQUIRE(&src_sec->gc_role) == 7 &&
          ___U8_LOAD_ACQUIRE(&src_sec->gc_full_span) == 0))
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
   ___P((___virtual_machine_state ___vms,
         ___msection *sec,
         ___WORD *lo,
         ___WORD *hi),
        (___vms,
         sec,
         lo,
         hi)
___virtual_machine_state ___vms;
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
    ___U8 promo_bit = gc_card_promo_dirty_mask (___vms);
    ___U64 chunk_mask = 0;
    if (c1 >= ___GC_MSECTION_CARDS)
      c1 = ___GC_MSECTION_CARDS - 1u;
    for (c = c0; c <= c1; c++)
      {
        ___gc_u8_fetch_or_release (&sec->card_bytes[c], promo_bit);
        chunk_mask |= ___CAST(___U64, 1) << (c >> 5);
      }
    if (chunk_mask != 0 &&
        (___gc_atomic_u64_load_relaxed (&sec->card_dirty_chunks) & chunk_mask) != chunk_mask)
      ___gc_atomic_u64_fetch_or_release (&sec->card_dirty_chunks, chunk_mask);
    ___U8_STORE_RELAXED(&sec->card_bytes_clean, 0);
    gc_mark_section_dirty_vmstate (___vms, sec);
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
  ms->minor_scan_words = 0;
  ms->minor_scan_dirty = 0;
  gc_section_reset_cards (ms);
  gc_section_reset_card_starts (ms);
  if (ms != stack_msection &&
      (___GC_SEC_FLAGS_LOAD(ms) & ___GC_SEC_VIRGIN_EMPTY) != 0 &&
      gc_policy_allow_full_span_mature (
        ___GSTATE->setup_params.max_heap,
        ___VMSTATE_FROM_PSTATE(___ps)->mem.custom_msection_alloc_ != 0,
        gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                     gc_occupied_words_still_load (___VMSTATE_FROM_PSTATE(___ps))),
        ___VMSTATE_FROM_PSTATE(___ps)->processor_count))
    {
      ms->active_offset = 0;
      ___U8_STORE_RELEASE(&ms->gc_full_span, 1);
      ___GC_SEC_FLAGS_CLEAR(ms, ___GC_SEC_VIRGIN_EMPTY);
      surv_msection = ms;
      surv_heap_start = ms->base;
      surv_heap_limit = ms->base + ___MSECTION_SIZE;
      surv_heap_ptr = surv_heap_start;
    }
  else
    {
      ___U8_STORE_RELEASE(&ms->gc_full_span, 0);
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
          ___U8_STORE_RELEASE(&sm->gc_role, 7);
        }
      else
        {
          sm->mature_words = 0;
          ___U8_STORE_RELEASE(&sm->gc_role, 0);
          ___U8_STORE_RELEASE(&sm->gc_full_span, 0);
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
      ___U8_STORE_RELEASE(&surv_msection->gc_role, 7);
      surv_msection = 0;
    }

  ALLOC_MEM_LOCK();
  {
    ___BOOL surv_budget_ok = 1;
    if (___GSTATE->setup_params.max_heap > 0 && the_msections != 0)
      {
        ___virtual_machine_state vms_s = ___VMSTATE_FROM_PSTATE(___ps);
        int cap_s = gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                                 occupied_words_still);
        ___BOOL full_d = gc_policy_allow_full_span_mature (___GSTATE->setup_params.max_heap,
                                                           custom_msection_alloc != 0,
                                                           cap_s,
                                                           vms_s->processor_count);
        int max_s = gc_policy_max_survivor_sections (___GSTATE->setup_params.max_heap,
                                                     custom_msection_alloc != 0,
                                                     cap_s,
                                                     nb_msections_mature,
                                                     full_d,
                                                     vms_s->processor_count);
        int cur_s = 0;
        ___msection *cs;
        if (nb_msections_survivor > 0 && survivor_head != 0)
          {
            int rem_s = nb_msections_survivor;
            for (cs = survivor_head; rem_s > 0 && cs != 0; cs = cs->next, rem_s--)
              if (___U8_LOAD_ACQUIRE(&cs->gc_role) == 7)
                cur_s++;
          }
        for (cs = young_head; cs != 0; cs = cs->next)
          {
            if (___U8_LOAD_ACQUIRE(&cs->gc_role) == 7)
              cur_s++;
            if (cs == alloc_msection)
              break;
          }
        if (cur_s >= max_s)
          surv_budget_ok = 0;
      }
    if (!surv_budget_ok)
      ms = 0;
    else if (the_msections == 0 ||
        alloc_msection == 0 ||
        (nb_msections_assigned != nb_msections_mature + nb_msections_survivor &&
         (alloc_msection->next == 0 ||
          ___U8_LOAD_ACQUIRE(&alloc_msection->next->gc_role) == 8 ||
          ___U8_LOAD_ACQUIRE(&alloc_msection->next->gc_role) == 9)))
      {
        if (the_msections != 0 &&
            alloc_msection != 0 &&
            gc_policy_allow_ondemand_copy_tospace (
              ___GSTATE->setup_params.max_heap,
              custom_msection_alloc != 0,
              gc_is_minor,
              (the_msections != 0) ? the_msections->nb_sections : 0,
              gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                           occupied_words_still)))
          {
            ___msection *fresh =
              splice_fresh_msection_after_without_locking (___VMSTATE_FROM_PSTATE(___ps), &the_msections, alloc_msection);
            if (fresh != 0)
              {
                alloc_msection = fresh;
                gc_int_store_relaxed (&nb_msections_assigned, nb_msections_assigned + 1);
                ___VMSTATE_FROM_PSTATE(___ps)->mem.full_compact_radix_dirty_ = 1u;
                ms = fresh;
              }
            else
              ms = 0;
          }
        else
          ms = 0;
      }
    else
      ms = next_msection_without_locking (___ps, stack_msection);
  }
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

  set_surv_heap_msection (___ps, ms);
  ___ps->mem.surv_last_card_key_ = ~___CAST(___UWORD, 0);
  if (___VMSTATE_FROM_PSTATE(___ps)->mem.minor_bloom_ready_ != 0)
    gc_minor_bloom_insert_atomic (___VMSTATE_FROM_PSTATE(___ps), ___CAST(___UWORD, ms));
  ___U8_STORE_RELEASE(&ms->gc_role, 7);
  /* Only half-span reused young sections can have a stale loc==0 cache entry on
   * sibling workers; virgin full-span sections have never been referenced prior
   * to claim, so skip the cross-core surv_claim_epoch_ cache-flush broadcast. */
  if (___U8_LOAD_RELAXED(&ms->gc_full_span) == 0)
    {
      ___SHARED_MEMORY_BARRIER();
      ___WORD_FETCH_ADD_ACQ_REL(&___VMSTATE_FROM_PSTATE(___ps)->mem.surv_claim_epoch_, 1);
    }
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

  if (___EXPECT_FALSE(salloc == 0 && surv_heap_start != 0))
    return 0;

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
          /* Latch O(1) exhaustion for the remainder of this GC (surv_msection == 0
           * so seal_surv_msection_pstate ignores it; reset to 0 at next GC setup). */
          surv_heap_start = ___CAST(___WORD*, 1);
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
          if (___HD_TYP(___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ___BODY0(fw) - 1))) == ___MOVABLE0)
            {
              ___virtual_machine_state vms = ___VMSTATE_FROM_PSTATE(___ps);
              ___ps->mem.gc_saw_surv_ = 1;
              if (vms->mem.custom_msection_alloc_ == 0)
                {
                  ___msection *s2 = ___CAST(___msection*,
                    ___CAST(___UWORD, ___BODY0(fw) - 1) & ~___GC_MSECTION_ALIGN_MASK);
                  if (s2->gc_gen == 2)
                    ___ps->mem.gc_saw_old_surv_ = 1;
                }
              if (*tail_mat_sec_io != 0)
                gc_dirty_mature_range (vms, *tail_mat_sec_io, cell, cell + 1);
            }
          *next_cell_out = 0;
          return 1;
        }
    }
#endif

  *cell = ___TAG(salloc - ___REFERENCE_TO_BODY, ___TYP(obj));
  {
    ___UWORD sckey =
      ___CAST(___UWORD, salloc - 1) >> (___GC_CARD_SHIFT_WORDS + ___LWS);
    if (___EXPECT_FALSE(sckey != ___ps->mem.surv_last_card_key_))
      {
        ___ps->mem.surv_last_card_key_ = sckey;
        record_mature_obj_start (surv_msection, salloc - 1);
      }
  }
  ___ps->mem.gc_saw_surv_ = 1;
  if (*tail_mat_sec_io != 0)
    gc_dirty_mature_range (___VMSTATE_FROM_PSTATE(___ps), *tail_mat_sec_io, cell, cell + 1);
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
          ___U8_STORE_RELEASE(&surv_msection->gc_role, 7);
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

  if (s == ___vms->mem.young_head_)
    ___vms->mem.young_head_ = s->next;

  if (s != yh)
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
  ___U8_STORE_RELEASE(&s->gc_role, 1);
  ___GC_SEC_FLAGS_SET(s, ___GC_SEC_HAS_PTRS);
  ___vms->mem.nb_msections_mature_++;
  ___vms->mem.occupied_words_mature_movable_ += s->mature_words;
  if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) == ___GC_MAJOR_CONCURRENT_SWEEP &&
      s->mature_words > 0)
    {
#ifndef ___SINGLE_THREADED_VMS
      ___WORD_FETCH_ADD_RELEASE(&___vms->mem.major_sweep_live_words_,
                                ___CAST(___WORD, s->mature_words));
#else
      ___vms->mem.major_sweep_live_words_ += ___CAST(___WORD, s->mature_words);
#endif
    }
  gc_record_post_snap_sec_vmstate (___vms, s);
  if (___EXPECT_FALSE(___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_) != 0))
    gc_record_evac_inbound_vmstate (___vms, s);
  if (s->immix_hole_lines > 0)
    gc_record_hole_sec_vmstate (___vms, s);
  if ((___GC_SEC_FLAGS_LOAD(s) & ___GC_SEC_HAS_WEAK) != 0)
    gc_mark_section_has_weak_vmstate (___vms, s);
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
      while (s != 0)
        {
          ___U8_STORE_RELEASE(&s->weak_hinted, 0);
          s = s->next;
        }
      s = ms->head;
      int n = ___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_survivor_;
      while (n > 0 && s != 0)
        {
          s->gc_gen = 0;
          ___U8_STORE_RELEASE(&s->gc_role, 0);
          s->mature_words = 0;
          s->mature_obj_words = 0;
          s->major_snapshot_words = 0;
          s->immix_has_shrunk = 0;
          s->immix_swept_valid = 0;
          gc_immix_reset_section_holes (s);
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
  ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_overflow_, 0);
  ___vms->mem.dirty_sec_scan_count_ = 0;
  ___vms->mem.dirty_sec_scan_overflow_ = 0;
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_overflow_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.weak_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.weak_sec_hint_overflow_, 0);
  gc_reset_hole_sec_hints_vmstate (___vms);
  gc_reset_evac_cand_hints_vmstate (___vms);
  gc_reset_evac_tracked_vmstate (___vms);
  ___vms->mem.evac_active_count_ = 0;
  ___vms->mem.evac_active_overflow_ = 0;
  ___vms->mem.young_tail_needs_virgin_sweep_ = 1;
  ___vms->mem.young_quar_head_ = 0;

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
  ___U8_STORE_RELEASE(&s->gc_role, 7);
  s->surv_age = 1;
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

  gc_msection_reset_to_virgin_young (s, 1);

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
      ___SIZE_TS surv_added_w =
        (___vms->mem.occupied_words_survivor_ > ___vms->mem.minor_inplace_surv_words_)
        ? (___vms->mem.occupied_words_survivor_ - ___vms->mem.minor_inplace_surv_words_)
        : 0;
      int l2_secs = (___vms->mem.l2_sections_ > 0) ? ___vms->mem.l2_sections_ : 1;
      int satb_floor = gc_policy_satb_min_mature_sections (l2_secs);
      int l2_half = (l2_secs > 1) ? (l2_secs >> 1) : 1;
      ___SIZE_TS eden_surv_w =
        ___vms->mem.minor_surv_enabled_ ? surv_added_w : mature_added_w;
      ___SIZE_TS prev_surv_w = ___vms->mem.minor_prev_surv_words_;
      ___SIZE_TS yalloc_w = ___vms->mem.minor_young_allocated_words_;
      /* Separate pure permanent heap builds (>= 90% Eden survival, e.g. building
       * 10M-100M node graphs, which must promote directly without 2x Survivor
       * copying) from medium-lived / sliding-window mutation churn (25%..89%
       * Eden survival, which dies at 95%+ in Beltway Survivor). Sustained
       * permanent builds with 75%..89% survival are also caught below by
       * `perm_build_streak_ >= 2`. */
      ___BOOL perm_eden_surv =
        (yalloc_w >= (___MSECTION_SIZE >> 1) &&
         eden_surv_w * 10 >= yalloc_w * 9);
      ___BOOL high_eden_surv =
        (!perm_eden_surv &&
         yalloc_w >= (___MSECTION_SIZE >> 1) &&
         eden_surv_w >= ___MSECTION_SIZE &&
         (eden_surv_w * 4 >= yalloc_w ||
          eden_surv_w >= (___CAST(___SIZE_TS, satb_floor) * ___MSECTION_SIZE)));
      ___BOOL low_eden_surv =
        (eden_surv_w < ___MSECTION_SIZE &&
         (yalloc_w == 0 || eden_surv_w * 7 < yalloc_w));

      ___vms->mem.minor_promoted_words_ = mature_added_w;

      /* Update fixed-point 0..256 young survival rate EMA for the predictive
       * Appel/Beltway Crossover Law (retained across FULL_COMPACT). */
      if (yalloc_w >= (___MSECTION_SIZE >> 1))
        {
          unsigned int rate256 =
            (eden_surv_w >= yalloc_w)
            ? 256u
            : ___CAST(unsigned int, (eden_surv_w * 256u) / yalloc_w);
          if (___vms->mem.minor_surv_rate_ema_ == 0u)
            ___vms->mem.minor_surv_rate_ema_ = rate256;
          else
            ___vms->mem.minor_surv_rate_ema_ =
              (___vms->mem.minor_surv_rate_ema_ + rate256) >> 1;
        }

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
          if (prev_surv_w >= (___CAST(___SIZE_TS, l2_half) * ___MSECTION_SIZE) &&
              mature_added_w * 4 >= prev_surv_w * 3 &&
              yalloc_w >= (___MSECTION_SIZE >> 1) &&
              surv_added_w * 2 >= yalloc_w)
            {
              if (___vms->mem.perm_build_streak_ < 3u)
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
      /* Anti-Lock-In Lyapunov EMA Feedback:
       * whenever FULL_COMPACT or FULL_IMMIX finishes with mature sections strictly
       * below major_trigger (either dead garbage shrank or predictive crossover was
       * a false positive), unconditionally halve minor_surv_rate_ema_ so
       * stale survival estimates can never lock out generational Minor GC. */
      if ((___vms->mem.gc_is_minor_ == ___GC_MODE_FULL ||
           ___vms->mem.gc_is_minor_ == ___GC_MODE_FULL_IMMIX) &&
          (___vms->mem.major_trigger_mature_sections_ <= 0 ||
           ___vms->mem.nb_msections_mature_ < ___vms->mem.major_trigger_mature_sections_))
        ___vms->mem.minor_surv_rate_ema_ >>= 1;
      ___vms->mem.minor_promoted_words_ = 0;
      ___vms->mem.high_survival_streak_ = 0u;
      ___vms->mem.perm_build_streak_ = 0u;
      ___vms->mem.surv_low_cooldown_ = 0u;
      ___vms->mem.surv_demand_active_ = 0;
    }
}

/*---------------------------------------------------------------------------*/

/*---------------------------------------------------------------------------*/

/*
 * Generational Minor vs Full GC selection, section setup/sealing, and
 * remembered-set scanning.
 */


#ifdef ___GC_SCHED_PAGE_COUNT
/* Translate page hits into the existing card and still-object queues at
 * the minor collection boundary. Full collections already trace all roots.
 * Page boundaries are independent of section and object boundaries. */
static void gc_flush_scheduler_pages (___virtual_machine_state vm)
{
  ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(0,vm);
  const ___U8 *pages = ___gc_scheduler_pages;
  const ___UWORD mask = (1u << ___GC_SCHED_PAGE_SHIFT) - 1u;
  ___msection *sec;
  ___WORD *sb;

  ___msections *ms = vm->mem.the_msections_;
  int i;

  /* Probe the compact pointer array before touching the sections. The
   * page interval of an aligned section cannot wrap around the table.
   * For nonstandard alignments fall back to testing individual pages. */
  if (memchr (pages, 1, ___GC_SCHED_PAGE_COUNT) == 0)
    return;

  for (i = 0; ms && i < ms->nb_sections; i++)
    {
      sec = ms->sections[i];
      if ((___CAST(___UWORD,sec) & ___GC_MSECTION_ALIGN_MASK) == 0 &&
          memchr (pages + ___GC_SCHED_PAGE_INDEX(sec), 1,
                  ___GC_MSECTION_ALIGN_BYTES >> ___GC_SCHED_PAGE_SHIFT) == 0)
        continue;
      if (sec->gc_gen == 1 || (sec->gc_gen == 2 && sec->gc_role == 7))
        {
          ___WORD *start = sec->base + sec->active_offset;
          ___UWORD addr = ___CAST(___UWORD,start);
          ___UWORD end = ___CAST(___UWORD,start + sec->mature_words);
          while (addr < end)
            {
              ___UWORD next = (addr | mask) + 1;
              if (next > end) next = end;
              if (pages[___GC_SCHED_PAGE_INDEX(addr)])
                gc_dirty_mature_range (vm, sec, ___CAST(___WORD*,addr),
                                       ___CAST(___WORD*,next));
              addr = next;
            }
        }
    }

  /* Only the prefix can contain scheduler store destinations. */
  for (sb = ___CAST(___WORD*,ps->mem.still_objs_);
       sb && ___HD_SUBTYPE(sb[___STILL_HEADER]) == ___sSTRUCTURE;
       sb = ___CAST(___WORD*,sb[___STILL_LINK]))
    {
      ___WORD *body = sb + ___STILL_BODY;
      ___SIZE_TS words = ___HD_WORDS(sb[___STILL_HEADER]);
      ___UWORD addr = ___CAST(___UWORD,body);
      ___UWORD end = ___CAST(___UWORD,body + words);
      for (; addr < end; addr = (addr | mask) + 1)
        if (pages[___GC_SCHED_PAGE_INDEX(addr)])
          {
            gc_still_mark_dirty (ps, body, body, words);
            break;
          }
    }
}
#endif

/*
 * Select Minor GC vs Full GC at STW entry on Processor 0.
 *
 * Explicit (##gc), large still overflow, VM processor-count resize, custom
 * msection allocators, or high mature occupancy run Full GC; steady-state
 * allocation-triggered collections run O(Y + dirty) Minor GC.
 */
___HIDDEN int gc_select_minor_or_full
   ___P((___virtual_machine_state ___vms,
         ___SIZE_TS requested_words_still,
         ___BOOL force_contract),
        (___vms,
         requested_words_still,
         force_contract)
___virtual_machine_state ___vms;
___SIZE_TS requested_words_still;
___BOOL force_contract;)
{
  int np = ___vms->processor_count;
  int total_sec;
  int mature_sec;
  int young_sec;
  ___SIZE_TS total_young_words = 0;
  int max_promo_sections;
  int p;

  ___vms->mem.minor_pre_mature_words_ = ___vms->mem.occupied_words_mature_movable_;
  ___vms->mem.minor_surv_enabled_ = 0;
  ___vms->mem.pre_gc_nb_sections_ =
    (___vms->mem.the_msections_ != 0) ? ___vms->mem.the_msections_->nb_sections : 0;

  if (___vms->mem.custom_msection_alloc_ != 0 ||
      ___vms->mem.the_msections_ == 0)
    return ___GC_MODE_FULL;

  total_sec = ___vms->mem.the_msections_->nb_sections;
  mature_sec = ___vms->mem.nb_msections_mature_;
  young_sec = total_sec - mature_sec - ___vms->mem.nb_msections_survivor_;

  int cap_sec = gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                             ___vms->mem.occupied_words_still_);

  ___SIZE_TS dest_cap = (___MSECTION_SIZE >> 1) - 64;

  /* A copying major reclaims the mature generation and resets the
   * promotion threshold from the surviving live data. All generations
   * reserve their other semispace, even with a bounded heap. */
  if (force_contract || requested_words_still > 0 ||
      (___vms->mem.major_trigger_mature_sections_ > 0 &&
       mature_sec >= ___vms->mem.major_trigger_mature_sections_))
    return ___GC_MODE_FULL;

  if (mature_sec == 0 && ___vms->mem.nb_msections_survivor_ == 0)
    {
      /* Even on initial Tier 2 GC #1, ensure at least 2*np clean sections under
       * unbounded heaps so setup_stack_heap_vmstate never shares stack & heap. */
      if (___GSTATE->setup_params.max_heap == 0 && total_sec < 2 * np)
        {
          adjust_msections (___vms, &___vms->mem.the_msections_, 2 * np);
          gc_refresh_young_head (___vms);
          gc_radix_rebuild (___vms);
        }
      return ___GC_MODE_FULL;
    }

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, ___vms);
      ___SIZE_TS heap_w =
        (ps->mem.alloc_heap_ptr_ > ps->mem.alloc_heap_start_)
        ? ___CAST(___SIZE_TS, ps->mem.alloc_heap_ptr_ - ps->mem.alloc_heap_start_)
        : 0;
      ___SIZE_TS stack_w =
        (ps->mem.alloc_stack_start_ > ps->mem.alloc_stack_ptr_)
        ? ___CAST(___SIZE_TS, ps->mem.alloc_stack_start_ - ps->mem.alloc_stack_ptr_)
        : 0;
      total_young_words += ps->mem.words_prev_msections_ + heap_w + stack_w;
    }

  ___vms->mem.minor_young_allocated_words_ = total_young_words;
  ___vms->mem.minor_prev_surv_words_ = ___vms->mem.occupied_words_survivor_;

  {
    ___BOOL want_surv =
      gc_policy_allow_survivor_ring (mature_sec + ___vms->mem.nb_msections_survivor_,
                                     ___vms->mem.l2_sections_,
                                     ___vms->mem.surv_demand_active_ != 0,
                                     ___vms->mem.perm_build_streak_);
    int bounded_avail_clean =
      young_sec +
      ((___GSTATE->setup_params.max_heap > 0 && cap_sec > total_sec) ? (cap_sec - total_sec) : 0);
    unsigned char beltway_age =
      gc_policy_beltway_promote_age (want_surv,
                                     ___GC_MODE_MINOR);
    ___SIZE_TS surv_copy_words = 0;
    if (___vms->mem.nb_msections_survivor_ > 0 && ___vms->mem.survivor_head_ != 0)
      {
        ___msection *ss = ___vms->mem.survivor_head_;
        int srem = ___vms->mem.nb_msections_survivor_;
        while (srem > 0 && ss != 0)
          {
            if (ss->surv_age >= beltway_age || ss->surv_age == 0)
              surv_copy_words += ss->mature_words;
            ss = ss->next;
            srem--;
          }
      }
    {
      ___SIZE_TS total_copy_words =
        total_young_words + surv_copy_words;
      total_copy_words += (total_copy_words >> 3) + ___CAST(___SIZE_TS, 16 * np);
      max_promo_sections =
        ___CAST(int, total_copy_words / dest_cap) +
        (want_surv ? (2 * np + 2) : (np + 1));

      if (___GSTATE->setup_params.max_heap != 0 && want_surv &&
          bounded_avail_clean - np < max_promo_sections)
        {
          want_surv = 0;
          total_copy_words =
            total_young_words + ___vms->mem.occupied_words_survivor_;
          total_copy_words += (total_copy_words >> 3) + ___CAST(___SIZE_TS, 16 * np);
          max_promo_sections = ___CAST(int, total_copy_words / dest_cap) + (np + 1);
        }
    }

    if (___GSTATE->setup_params.max_heap != 0 &&
        bounded_avail_clean - np < max_promo_sections)
      {
        return ___GC_MODE_FULL;
      }
      {
        /* Reserve initial space for the stack, promotions and survivors. */
        int min_clean = want_surv ? (3 * np) : (2 * np);
        if (young_sec < min_clean)
          {
            int add_secs = min_clean - young_sec;
            int needed_total = total_sec + add_secs;
            if (___GSTATE->setup_params.max_heap > 0 && needed_total > cap_sec)
              return ___GC_MODE_FULL;
            adjust_msections (___vms, &___vms->mem.the_msections_, needed_total);
            if (___vms->mem.the_msections_->nb_sections < needed_total)
              return ___GC_MODE_FULL;
            gc_refresh_young_head (___vms);
            gc_radix_rebuild (___vms);
          }
      }
    ___vms->mem.minor_surv_enabled_ = want_surv ? 1 : 0;
  }

  return ___GC_MODE_MINOR;
}


/*
 * Setup stack and promotion heap msections for a Minor GC.
 * Mature prefix sections keep their existing active_offset untouched; every
 * young-tail section flips its active_offset to its guaranteed-empty opposite
 * half, and resets card_starts / card_bits before accepting promoted objects.
 */
___HIDDEN void setup_stack_heap_vmstate_minor
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___vms->mem.var

  ___msection *s;
  ___msection *alloc;
  ___msection *old_alloc = alloc_msection;
  ___msection *last_stack = 0;
  ___BOOL old_alloc_valid = (old_alloc != 0 && old_alloc->gc_gen == 0);
  ___BOOL past_old_alloc = 0;
  int np = ___vms->processor_count;
  int i;
  int quar_count = 0;

  /* Partition existing Survivor band (gc_gen == 2) by Beltway FIFO age BEFORE
   * snapshotting dirty_sec_hints_[]:
   *   - surv_age >= promote_age: gc_role = 6 (oldest cohort -> from-space,
   *     promote live survivors to Mature, unlink dead in O(1)).
   *   - surv_age < promote_age:  gc_role = 7 (younger cohort -> stays in-place
   *     with zero re-copy; dirty cards scanned alongside Mature!). */
  ___vms->mem.minor_inplace_surv_words_ = 0;
  ___vms->mem.minor_prev_surv_words_ = 0;
  if (___vms->mem.nb_msections_survivor_ > 0 && ___vms->mem.survivor_head_ != 0)
    {
      unsigned char promote_age =
        gc_policy_beltway_promote_age (___vms->mem.minor_surv_enabled_ != 0,
                                       ___vms->mem.gc_is_minor_);
      int srem = ___vms->mem.nb_msections_survivor_;
      ___msection *ss = ___vms->mem.survivor_head_;
      ___SIZE_TS inplace_w = 0;
      ___SIZE_TS collect_w = 0;
      while (srem > 0 && ss != 0)
        {
          if (ss->surv_age >= promote_age || ss->surv_age == 0)
            {
              ss->gc_role = 6;
              ss->minor_scan_dirty = 0;
              ss->card_bytes_clean = 0;
              ___WORD_STORE_RELEASE(&ss->card_dirty_any, 0);
              collect_w += ss->mature_words;
            }
          else
            {
              ss->gc_role = 7;
              ss->surv_age++;
              inplace_w += ss->mature_words;
            }
          ss = ss->next;
          srem--;
        }
      ___vms->mem.minor_inplace_surv_words_ = inplace_w;
      ___vms->mem.minor_prev_surv_words_ = collect_w;
    }

#ifdef ___GC_SCHED_PAGE_COUNT
  /* Role 6 is now from-space. Its live objects will be copied and
   * traced. Only role 7 stays in place and needs remembered edges. */
  gc_flush_scheduler_pages (___vms);
#endif

  /* Snapshot pre-GC mature_words and card_dirty_any into immutable per-section
   * scan bounds BEFORE the setup BARRIER() and parallel mark/card-scan.
   * Includes both Mature (gc_gen == 1) and in-place Beltway Survivor sections
   * (gc_gen == 2 && gc_role == 7). */
  if (___vms->mem.the_msections_ != 0 &&
      (___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_survivor_) > 0)
    {
      ___BOOL is_evac = (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR_EVAC);
      ___BOOL use_hints =
        (___vms->mem.gc_is_minor_ == ___GC_MODE_MINOR) &&
        (___WORD_LOAD_ACQUIRE(&___vms->mem.dirty_sec_hint_overflow_) == 0);
      ___WORD raw_cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.dirty_sec_hint_count_);
      if (raw_cnt > ___GC_DIRTY_SEC_HINT_CAP)
        use_hints = 0;

      ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_count_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_overflow_, 0);

      if (use_hints)
        {
          ___WORD k;
          ___WORD out_n = 0;
          for (k = 0; k < raw_cnt; k++)
            {
              s = ___CAST(___msection*,
                ___WORD_LOAD_ACQUIRE(
                  ___CAST(___VOLATILE ___WORD*, &___vms->mem.dirty_sec_hints_[k])));
              if (s != 0 &&
                  (s->gc_gen == 1 || (s->gc_gen == 2 && s->gc_role == 7)) &&
                  s->minor_scan_dirty == 0)
                {
                  s->minor_scan_words = s->mature_words;
                  s->minor_scan_dirty = 1;
                  s->card_bytes_clean = 0;
                  ___WORD_STORE_RELEASE(&s->card_dirty_any, 0);
                  ___vms->mem.dirty_sec_scan_[out_n++] = s;
                }
            }
          ___vms->mem.dirty_sec_scan_count_ = out_n;
          ___vms->mem.dirty_sec_scan_overflow_ = 0;
        }
      else
        {
          int rem = ___vms->mem.nb_msections_mature_ + ___vms->mem.nb_msections_survivor_;
          s = ___vms->mem.the_msections_->head;
          while (rem > 0 && s != 0)
            {
              if (s->gc_gen == 1 || (s->gc_gen == 2 && s->gc_role == 7))
                {
                  s->minor_scan_words = s->mature_words;
                  s->minor_scan_dirty =
                    (___WORD_LOAD_RELAXED(&s->card_dirty_any) != 0) ? 1 : 0;
                  if (s->minor_scan_dirty != 0)
                    s->card_bytes_clean = 0;
                  ___WORD_STORE_RELEASE(&s->card_dirty_any, 0);
                  if (is_evac &&
                      ((s->gc_gen == 1 && (s->gc_role == 1 || s->gc_role == 2)) ||
                       (s->gc_gen == 2 && s->gc_role == 7)))
                    {
                      if (s->card_bytes_clean == 0)
                        {
                          memset (___CAST(void*, s->card_bytes), 0, sizeof (s->card_bytes));
                          s->card_bytes_clean = 1;
                        }
                    }
                }
              s = s->next;
              rem--;
            }
          ___vms->mem.dirty_sec_scan_count_ = 0;
          ___vms->mem.dirty_sec_scan_overflow_ = 1;
        }
    }
  else
    {
      ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_count_, 0);
      ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_overflow_, 0);
      ___vms->mem.dirty_sec_scan_count_ = 0;
      ___vms->mem.dirty_sec_scan_overflow_ = 0;
    }

  /* Flip only young-tail sections; mature prefix stays untouched in place.
   * When young_tail_needs_virgin_sweep_ == 0, sections strictly after old_alloc
   * already carry clean virgin-empty metadata so the flip stops at old_alloc
   * in O(Y_used) instead of traversing the entire unused free tail. */
  {
    ___BOOL sweep_virgin_tail =
      (___vms->mem.young_tail_needs_virgin_sweep_ != 0 || !old_alloc_valid);
    for (s = young_head; s != 0; s = s->next)
      {
        if (past_old_alloc && !sweep_virgin_tail)
          break;
        if (!past_old_alloc && s->gc_full_span != 0)
          {
            /* Full-span 1 MiB Eden from-space: BOTH halves hold live objects
             * until copying finishes. Keep active_offset = 0 and tag gc_role = 8
             * so it is quarantined at the tail and never overwritten. */
            s->gc_gen = 0;
            s->gc_role = 8;
            s->gc_flags = 0;
            s->mature_words = 0;
            s->minor_scan_words = 0;
            s->minor_scan_dirty = 0;
            s->major_hole_count = 0;
            s->major_sweep_state = 0;
            quar_count++;
          }
        else
          {
            s->gc_gen = 0;
            s->gc_role = 0;
            s->gc_full_span = 0;
            s->mature_words = 0;
            s->minor_scan_words = 0;
            s->minor_scan_dirty = 0;
            s->major_hole_count = 0;
            s->major_sweep_state = 0;
            if (past_old_alloc)
              {
                s->active_offset = 0;
                s->gc_flags = ___GC_SEC_VIRGIN_EMPTY;
              }
            else
              {
                s->active_offset = (___MSECTION_SIZE >> 1) - s->active_offset;
                s->gc_flags &= ~(___GC_SEC_VIRGIN_EMPTY | ___GC_SEC_HAS_WEAK | ___GC_SEC_SHARED_STACK_HEAP);
              }
          }
        if (old_alloc_valid && s == old_alloc)
          past_old_alloc = 1;
      }
    ___vms->mem.young_tail_needs_virgin_sweep_ = 0;
    ___vms->mem.young_quar_head_ = 0;
  }

  ___WORD_STORE_RELEASE(&___vms->mem.surv_claim_epoch_,
                        ___WORD_LOAD_RELAXED(&___vms->mem.surv_claim_epoch_) + 1);

  /* Reorder the young tail STRICTLY BEFORE assigning stack_msection[0..np-1]
   * so stack tospace NEVER overwrites a live full-span Eden from-space section
   * (gc_role == 8) even when young_head itself was full-span Eden! */
  young_head = gc_reorder_young_tail_before_stacks (
    the_msections,
    young_head,
    old_alloc,
    quar_count,
    &___vms->mem.young_tail_needs_virgin_sweep_,
    &___vms->mem.young_quar_head_);

  alloc = young_head;

  /* Assign contiguous stack sections [0..np-1] right at clean young_head_. */
  for (i = 0; i < np; i++)
    {
      ___processor_state ___ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);

      msection_free_list = 0;
      words_prev_msections = 0;
      stack_msection = 0;
      heap_msection = 0;
      ___GC_SET_ALLOC_MSECTION_BASE (___ps, 0);
      surv_msection = 0;
      surv_heap_start = 0;
      surv_heap_ptr = 0;
      surv_heap_limit = 0;
      surv_heap_chunk_start = 0;
      surv_heap_chunk_limit = 0;
      ___ps->mem.gc_saw_surv_ = 0;
      ___ps->mem.gc_saw_old_surv_ = 0;
      ___ps->mem.still_surv_retained_ = 0;
      ___ps->mem.gc_wm_cut_fp_ = 0;
      ___ps->mem.gc_wm_cut_link_ = 0;
      ___ps->mem.gc_wm_cold_cf_ = ___FIX(0);

      alloc_msection = alloc;
      alloc->gc_role = 0;
      alloc->gc_flags &= ~___GC_SEC_VIRGIN_EMPTY;
      set_stack_msection (___ps, alloc);
      last_stack = alloc;
      alloc = alloc->next;
    }

  nb_msections_assigned = nb_msections_mature + nb_msections_survivor + np;
  nb_msections_stacks   = np;

  /* Assign initial promotion destinations: claim mature Immix holes first,
   * falling back to virgin-empty full-1MiB promotion sections after stacks. */
  for (i = 0; i < np; i++)
    {
      ___processor_state ___ps = ___PSTATE_FROM_PROCESSOR_ID(i, ___vms);

      if (!gc_immix_try_claim_hole_section (___ps, 0))
        {
          if (alloc != 0 && alloc->gc_role != 8 && alloc->gc_role != 9)
            {
              alloc_msection = alloc;
              alloc->gc_role = 1;
              set_promo_heap_msection (___ps, alloc);
              alloc = alloc->next;
              nb_msections_assigned++;
            }
          else
            {
              ___msection *fresh = 0;
              if (gc_policy_allow_ondemand_copy_tospace (
                    ___GSTATE->setup_params.max_heap,
                    ___vms->mem.custom_msection_alloc_ != 0,
                    ___vms->mem.gc_is_minor_,
                    (the_msections != 0) ? the_msections->nb_sections : 0,
                    gc_policy_heap_cap_sections (___GSTATE->setup_params.max_heap,
                                                 ___vms->mem.occupied_words_still_)))
                fresh = splice_fresh_msection_after_without_locking (___vms, &the_msections, alloc_msection);
              if (fresh == 0)
                fatal_heap_overflow ();
              alloc_msection = fresh;
              fresh->gc_role = 1;
              set_promo_heap_msection (___ps, fresh);
              nb_msections_assigned++;
              ___vms->mem.full_compact_radix_dirty_ = 1u;
            }
        }

      prepare_heap_msection (___ps);
      scan_ptr = alloc_heap_chunk_start;

      heap_chunks_to_scan = NULL_CHUNK_LINK;
      heap_chunks_to_scan_head = &heap_chunks_to_scan;
      heap_chunks_to_scan_tail = &heap_chunks_to_scan;
    }


#undef ___VMSTATE_MEM
#define ___VMSTATE_MEM(var) ___VMSTATE_FROM_PSTATE(___ps)->mem.var
}


/*---------------------------------------------------------------------------*/

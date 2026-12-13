/* Bounded Generational Minor GC, Lock-Free Card Write Barrier, and Mature
 * Section Lifecycle. Mutator write barriers are strictly non-allocating and
 * non-collecting; mature_sections_ is mutated exclusively during STW GC. */

#ifndef ___GENERATIONAL_INC
#define ___GENERATIONAL_INC

/* Mature radix directory types and read-only O(1) lookup live in
 * section-claim.inc so mark_array and write barriers share one definition. */

typedef struct ___gc_still_scan_task_struct
  {
    ___WORD *base;
    unsigned int card_lo;
    unsigned int card_hi; /* 0 = whole-object scan; >0 = card strip [card_lo, card_hi) */
  } ___gc_still_scan_task;

typedef struct ___gc_card_run_task_struct
  {
    ___msection *sec;
    int start;
    int count;
  } ___gc_card_run_task;

___HIDDEN void remset_buffers_cleanup(___virtual_machine_state vm)
{
  if (vm == 0)
    return;
  if (vm->mem.dirty_stills_buf_ != 0)
    {
      ___FREE_MEM(vm->mem.dirty_stills_buf_);
      vm->mem.dirty_stills_buf_ = 0;
      vm->mem.dirty_stills_cap_ = 0;
    }
  if (vm->mem.remset_still_tasks_ != 0)
    {
      ___FREE_MEM(vm->mem.remset_still_tasks_);
      vm->mem.remset_still_tasks_ = 0;
      vm->mem.remset_still_tasks_cap_ = 0;
    }
  if (vm->mem.remset_card_runs_ != 0)
    {
      ___FREE_MEM(vm->mem.remset_card_runs_);
      vm->mem.remset_card_runs_ = 0;
      vm->mem.remset_card_runs_cap_ = 0;
    }
}

static inline int remset_push_dirty_still
   (___virtual_machine_state vm,
    ___gc_round *g,
    ___WORD *base)
{
  if (g->dirty_still_count >= vm->mem.dirty_stills_cap_)
    {
      int ncap = vm->mem.dirty_stills_cap_ ? vm->mem.dirty_stills_cap_ * 2 : 64;
      ___WORD **nbuf;
      if (ncap <= vm->mem.dirty_stills_cap_)
        return 0;
      nbuf = ___CAST(___WORD**, ___ALLOC_MEM(___CAST(___SIZE_T, ncap) * sizeof(___WORD*)));
      if (nbuf == 0)
        return 0;
      if (g->dirty_still_count > 0 && vm->mem.dirty_stills_buf_ != 0)
        memcpy(nbuf, vm->mem.dirty_stills_buf_,
               ___CAST(___SIZE_T, g->dirty_still_count) * sizeof(___WORD*));
      if (vm->mem.dirty_stills_buf_ != 0)
        ___FREE_MEM(vm->mem.dirty_stills_buf_);
      vm->mem.dirty_stills_buf_ = nbuf;
      vm->mem.dirty_stills_cap_ = ncap;
    }
  vm->mem.dirty_stills_buf_[g->dirty_still_count++] = base;
  return 1;
}

static inline int remset_push_still_task
   (___virtual_machine_state vm,
    ___gc_round *g,
    ___WORD *base,
    unsigned int card_lo,
    unsigned int card_hi)
{
  ___gc_still_scan_task *tasks = ___CAST(___gc_still_scan_task*, vm->mem.remset_still_tasks_);
  if (g->still_task_count >= vm->mem.remset_still_tasks_cap_)
    {
      int ncap = vm->mem.remset_still_tasks_cap_ ? vm->mem.remset_still_tasks_cap_ * 2 : 128;
      ___gc_still_scan_task *nbuf;
      if (ncap <= vm->mem.remset_still_tasks_cap_)
        return 0;
      nbuf = ___CAST(___gc_still_scan_task*,
                     ___ALLOC_MEM(___CAST(___SIZE_T, ncap) * sizeof(___gc_still_scan_task)));
      if (nbuf == 0)
        return 0;
      if (g->still_task_count > 0 && tasks != 0)
        memcpy(nbuf, tasks, ___CAST(___SIZE_T, g->still_task_count) * sizeof(___gc_still_scan_task));
      if (tasks != 0)
        ___FREE_MEM(tasks);
      vm->mem.remset_still_tasks_ = nbuf;
      vm->mem.remset_still_tasks_cap_ = ncap;
      tasks = nbuf;
    }
  tasks[g->still_task_count].base = base;
  tasks[g->still_task_count].card_lo = card_lo;
  tasks[g->still_task_count].card_hi = card_hi;
  g->still_task_count++;
  return 1;
}

static inline int remset_push_card_run
   (___virtual_machine_state vm,
    ___gc_round *g,
    ___msection *sec,
    int start,
    int count)
{
  ___gc_card_run_task *runs = ___CAST(___gc_card_run_task*, vm->mem.remset_card_runs_);
  if (g->card_run_count >= vm->mem.remset_card_runs_cap_)
    {
      int ncap = vm->mem.remset_card_runs_cap_ ? vm->mem.remset_card_runs_cap_ * 2 : 64;
      ___gc_card_run_task *nbuf;
      if (ncap <= vm->mem.remset_card_runs_cap_)
        return 0;
      nbuf = ___CAST(___gc_card_run_task*,
                     ___ALLOC_MEM(___CAST(___SIZE_T, ncap) * sizeof(___gc_card_run_task)));
      if (nbuf == 0)
        return 0;
      if (g->card_run_count > 0 && runs != 0)
        memcpy(nbuf, runs, ___CAST(___SIZE_T, g->card_run_count) * sizeof(___gc_card_run_task));
      if (runs != 0)
        ___FREE_MEM(runs);
      vm->mem.remset_card_runs_ = nbuf;
      vm->mem.remset_card_runs_cap_ = ncap;
      runs = nbuf;
    }
  runs[g->card_run_count].sec = sec;
  runs[g->card_run_count].start = start;
  runs[g->card_run_count].count = count;
  g->card_run_count++;
  return 1;
}

___HIDDEN void mature_radix_cleanup(___virtual_machine_state vm)
{
  ___mature_radix_l2 *p = ___CAST(___mature_radix_l2*, vm->mem.mature_radix_pool_);
  while (p != 0)
    {
      ___mature_radix_l2 *next = p->pool_next;
      ___FREE_MEM(p);
      p = next;
    }
  vm->mem.mature_radix_pool_ = 0;
  if (vm->mem.mature_radix_l1_ != 0)
    {
      ___FREE_MEM(vm->mem.mature_radix_l1_);
      vm->mem.mature_radix_l1_ = 0;
    }
}

static inline void mature_radix_insert_bucket
   (___mature_radix_l2 **l1,
    ___mature_radix_l2 **pool_head,
    ___mature_radix_l2 **free_cursor,
    ___UWORD bucket,
    ___msection *sec,
    int *oom_out)
{
  ___UWORD hi = bucket >> ___MATURE_RADIX_L2_BITS;
  unsigned int lo = ___CAST(unsigned int, bucket & (___MATURE_RADIX_L2_SIZE - 1u));
  unsigned int hidx = ___CAST(unsigned int, hi & (___MATURE_RADIX_L1_BUCKETS - 1u));
  ___mature_radix_l2 *l2 = l1[hidx];

  while (l2 != 0)
    {
      if (l2->hi_tag == hi)
        break;
      l2 = l2->next;
    }
  if (l2 == 0)
    {
      if (*free_cursor != 0)
        {
          l2 = *free_cursor;
          *free_cursor = l2->pool_next;
        }
      else
        {
          l2 = ___CAST(___mature_radix_l2*, ___ALLOC_MEM(sizeof(___mature_radix_l2)));
          if (l2 == 0)
            {
              *oom_out = 1;
              return;
            }
          l2->pool_next = *pool_head;
          *pool_head = l2;
        }
      l2->hi_tag = hi;
      l2->overflow = 0;
      memset(l2->slots, 0, sizeof(l2->slots));
      l2->next = l1[hidx];
      l1[hidx] = l2;
    }

  if (l2->slots[lo].s0 == 0 || l2->slots[lo].s0 == sec)
    l2->slots[lo].s0 = sec;
  else if (l2->slots[lo].s1 == 0 || l2->slots[lo].s1 == sec)
    l2->slots[lo].s1 = sec;
  else
    l2->overflow = 1;
}

___HIDDEN void mature_radix_rebuild(___virtual_machine_state vm)
{
  int nm = vm->mem.nb_msections_mature_;
  ___mature_radix_l2 **l1 = ___CAST(___mature_radix_l2**, vm->mem.mature_radix_l1_);
  ___mature_radix_l2 *pool_head = ___CAST(___mature_radix_l2*, vm->mem.mature_radix_pool_);
  ___mature_radix_l2 *free_cursor = pool_head;
  int i, oom = 0;
  ___UWORD half_bytes = ___CAST(___UWORD, ___MSECTION_SIZE >> 1) * ___WS;

  if (nm <= 0)
    {
      if (l1 != 0)
        memset(l1, 0, ___MATURE_RADIX_L1_BUCKETS * sizeof(___mature_radix_l2*));
      return;
    }

  if (l1 == 0)
    {
      l1 = ___CAST(___mature_radix_l2**,
                   ___ALLOC_MEM(___MATURE_RADIX_L1_BUCKETS * sizeof(___mature_radix_l2*)));
      if (l1 == 0)
        return; /* safe fallback to binary search */
      vm->mem.mature_radix_l1_ = l1;
    }
  memset(l1, 0, ___MATURE_RADIX_L1_BUCKETS * sizeof(___mature_radix_l2*));

  for (i = 0; i < nm && !oom; i++)
    {
      ___msection *sec = vm->mem.mature_sections_[i];
      ___UWORD lo_addr = ___CAST(___UWORD, sec->base + sec->active_offset);
      ___UWORD hi_addr = lo_addr + half_bytes - 1;
      ___UWORD b0 = mature_radix_bucket(lo_addr);
      ___UWORD b1 = mature_radix_bucket(hi_addr);
      mature_radix_insert_bucket(l1, &pool_head, &free_cursor, b0, sec, &oom);
      if (!oom && b1 != b0)
        mature_radix_insert_bucket(l1, &pool_head, &free_cursor, b1, sec, &oom);
    }

  vm->mem.mature_radix_pool_ = pool_head;
  if (oom)
    {
      /* OOM during radix expansion: fall back cleanly to binary search */
      mature_radix_cleanup(vm);
    }
}

static inline unsigned int wb_dm4_slot(___UWORD addr)
{
#if (___WS == 8) && (___MSECTION_SIZE == 131072)
  return ___CAST(unsigned int, (addr >> 19) & 3u);
#else
  return ___CAST(unsigned int, (addr / (___CAST(___UWORD, ___MSECTION_SIZE >> 1) * ___WS)) & 3u);
#endif
}

static inline ___msection *wb_find_mature_section
   (___processor_state ___ps,
    ___virtual_machine_state vm,
    ___UWORD addr)
{
  ___UWORD half_bytes = ___CAST(___UWORD, ___MSECTION_SIZE >> 1) * ___WS;
  ___UWORD vm_epoch;
  unsigned int slot;
  ___msection *sec;

  if (vm->mem.nb_msections_mature_ <= 0)
    return 0;
  if (addr - vm->mem.mature_addr_lo_ >= vm->mem.mature_addr_span_)
    return 0;

  vm_epoch = vm->mem.mature_snapshot_epoch_;
  slot = wb_dm4_slot(addr);
  if (__builtin_expect(___ps->mem.wb_last_epoch_ == vm_epoch, 1))
    {
      ___msection *cand = ___ps->mem.wb_sec_ptr_[slot];
      if (__builtin_expect(
            cand != 0 && (addr - ___ps->mem.wb_sec_lo_[slot]) < half_bytes, 1))
        return cand;
    }
  else
    {
      ___ps->mem.wb_sec_ptr_[0] = 0;
      ___ps->mem.wb_sec_ptr_[1] = 0;
      ___ps->mem.wb_sec_ptr_[2] = 0;
      ___ps->mem.wb_sec_ptr_[3] = 0;
      ___ps->mem.wb_sec_lo_[0] = 0;
      ___ps->mem.wb_sec_lo_[1] = 0;
      ___ps->mem.wb_sec_lo_[2] = 0;
      ___ps->mem.wb_sec_lo_[3] = 0;
      ___ps->mem.wb_last_epoch_ = vm_epoch;
    }

  sec = mature_radix_lookup_ro(vm, addr);
  if (sec != 0)
    {
      ___ps->mem.wb_sec_ptr_[slot] = sec;
      ___ps->mem.wb_sec_lo_[slot] = ___CAST(___UWORD, sec->base + sec->active_offset);
    }
  return sec;
}

#ifndef ___USE_HANDLES
static inline void still_record_dirty_hint
   (___processor_state ___ps,
    ___virtual_machine_state vm,
    ___WORD *base)
{
  if (___ps != 0)
    {
      ___gc_still_hint_log *slog = &___ps->mem.still_hints_;
      if (slog->count < ___GC_STILL_HINT_CAPACITY)
        slog->entries[slog->count++] = base;
      else
        slog->overflow = 1;
    }
  else
    {
      ___WORD_STORE_RELEASE(&vm->mem.still_hints_overflow_any_, 1);
    }
}

static inline void still_mark_card_range
   (___WORD *base,
    ___SIZE_TS first_off,
    ___SIZE_TS last_off)
{
  ___SIZE_TS payload_cap = still_card_payload_cap(base);
  ___VOLATILE ___WORD *scards = still_card_bits(base);
  ___SIZE_TS bwords = still_card_bitmap_words(base);
  if (first_off < 0 || last_off < first_off || first_off >= payload_cap)
    {
      ___SIZE_TS wi;
      for (wi = 0; wi < bwords; wi++)
        ___WORD_STORE_RELEASE(&scards[wi], ~___CAST(___WORD, 0));
      return;
    }
  if (last_off >= payload_cap)
    last_off = payload_cap - 1;
  {
    unsigned int c0 = ___CAST(unsigned int, first_off >> ___GC_CARD_SHIFT_WORDS);
    unsigned int c1 = ___CAST(unsigned int, last_off >> ___GC_CARD_SHIFT_WORDS);
    unsigned int c;
    for (c = c0; c <= c1; c++)
      {
        unsigned int wi = c / ___WORD_WIDTH;
        ___UWORD bit = ___CAST(___UWORD, 1) << (c & (___WORD_WIDTH - 1));
        if ((___CAST(___UWORD, ___WORD_LOAD_RELAXED(&scards[wi])) & bit) == 0)
          ___WORD_FETCH_OR_RELEASE(&scards[wi], ___CAST(___WORD, bit));
      }
  }
}

static inline void still_mark_dirty_slot
   (___processor_state ___ps,
    ___virtual_machine_state vm,
    ___SCMOBJ obj,
    ___WORD head,
    ___WORD *slot_ptr,
    int cache_last_card)
{
  ___WORD *body = ___BODY0(obj);
  ___WORD *base = body - ___STILL_BODY;
  ___WORD flags = ___WORD_LOAD_RELAXED(&base[___STILL_DIRTY]);
  unsigned int ci = 0;
  int has_cmap = ((flags & ___STILL_FLAG_CARD_MAP) != 0);

  if ((flags & ___STILL_FLAG_YOUNG) != 0)
    {
      if (cache_last_card && ___ps != 0 &&
          ___ps->mem.local_young_escaped_ != 0 &&
          ___ps->mem.local_still_escaped_ != 0)
        {
          ___ps->mem.wb_young_lo_ = ___CAST(___UWORD, body);
          ___ps->mem.wb_young_span_ = ___CAST(___UWORD, ___HD_WORDS(head)) * ___WS;
        }
      return;
    }

  if ((flags & ___STILL_FLAG_YOUNG) == 0)
    {
      int card_already_set = 1;
      int all_dirty_now = 0;
      if (has_cmap &&
          (flags & (___STILL_FLAG_DIRTY | ___STILL_FLAG_ALL_CARDS_DIRTY)) !=
            (___STILL_FLAG_DIRTY | ___STILL_FLAG_ALL_CARDS_DIRTY))
        {
          ___SIZE_TS payload_cap = still_card_payload_cap(base);
          ___SIZE_TS off = ___CAST(___SIZE_TS, slot_ptr - body);
          if (off >= 0 && off < payload_cap)
            {
              ___VOLATILE ___WORD *scards = still_card_bits(base);
              unsigned int wi;
              unsigned int bi;
              ___UWORD cword;
              ci = ___CAST(unsigned int, off >> ___GC_CARD_SHIFT_WORDS);
              wi = ci / ___WORD_WIDTH;
              bi = ci & (___WORD_WIDTH - 1);
              cword = ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&scards[wi]));
              if (___EXPECT_TRUE(___conc_still_wb_already_dirty(
                    1, 1, (uint64_t)___CAST(___UWORD, flags), (uint64_t)cword, bi)))
                {
                  card_already_set = 1;
                  if (wi == 0 &&
                      (flags & ___STILL_FLAG_ALL_CARDS_DIRTY) == 0 &&
                      ___conc_still_card_word0_all_dirty(
                        (uint64_t)cword,
                        (uint64_t)payload_cap,
                        (unsigned int)___GC_CARD_SHIFT_WORDS,
                        (unsigned int)___WORD_WIDTH))
                    all_dirty_now = 1;
                }
              else
                {
                  ___UWORD bit = ___CAST(___UWORD, 1) << bi;
                  ___UWORD new_w = cword | bit;
                  card_already_set = 0;
                  if ((cword & bit) == 0)
                    {
                      ___UWORD prev_w = ___CAST(___UWORD,
                        ___WORD_FETCH_OR_RELEASE(&scards[wi], ___CAST(___WORD, bit)));
                      new_w = prev_w | bit;
                    }
                  if (wi == 0 &&
                      ___conc_still_card_word0_all_dirty(
                        (uint64_t)new_w,
                        (uint64_t)payload_cap,
                        (unsigned int)___GC_CARD_SHIFT_WORDS,
                        (unsigned int)___WORD_WIDTH))
                    all_dirty_now = 1;
                }
            }
          else
            {
              card_already_set = 0;
              still_mark_card_range(base, -1, -1);
              all_dirty_now = 1;
            }
        }
      if (!card_already_set || (flags & ___STILL_FLAG_DIRTY) == 0)
        {
          if ((flags & ___STILL_FLAG_DIRTY) == 0)
            {
              ___WORD prev = ___WORD_FETCH_OR_RELEASE(&base[___STILL_DIRTY], ___STILL_FLAG_DIRTY);
              if ((prev & ___STILL_FLAG_DIRTY) == 0)
                {
                  ___WORD_STORE_RELEASE(&vm->mem.still_dirty_any_, 1);
                  still_record_dirty_hint(___ps, vm, base);
                }
            }
        }
      if (all_dirty_now && (flags & ___STILL_FLAG_ALL_CARDS_DIRTY) == 0)
        ___WORD_FETCH_OR_RELEASE(&base[___STILL_DIRTY], ___STILL_FLAG_ALL_CARDS_DIRTY);
    }

  if (cache_last_card && ___ps != 0)
    {
      ___UWORD card_bytes = ___CAST(___UWORD, ___GC_CARD_WORDS) * ___WS;
      ___UWORD body_lo = ___CAST(___UWORD, body);
      ___UWORD body_hi = body_lo + ___CAST(___UWORD, ___HD_WORDS(head)) * ___WS;
      ___UWORD card_lo;
      if (has_cmap)
        {
          ___SIZE_TS off = ___CAST(___SIZE_TS, slot_ptr - body);
          if (off >= 0)
            {
              unsigned int c_idx = ___CAST(unsigned int, off >> ___GC_CARD_SHIFT_WORDS);
              card_lo = body_lo + (___CAST(___UWORD, c_idx) << ___GC_CARD_SHIFT_WORDS) * ___WS;
              if (card_lo >= body_lo && card_lo < body_hi && body_hi - card_lo >= card_bytes)
                ___ps->mem.wb_last_card_lo_ = card_lo;
            }
        }
      else
        {
          card_lo = ___CAST(___UWORD, slot_ptr) & ~(card_bytes - 1);
          if (card_lo >= body_lo && card_lo < body_hi && body_hi - card_lo >= card_bytes)
            ___ps->mem.wb_last_card_lo_ = card_lo;
        }
    }
}
#endif

static inline void static_mark_dirty_section(___msection *sec)
{
  if (sec != 0 && sec->major_static_gen != 0 &&
      ___WORD_LOAD_RELAXED(&sec->static_major_dirty) == 0)
    ___WORD_STORE_RELEASE(&sec->static_major_dirty, 1);
}

___EXP_FUNC(void,___gc_write_barrier_slow)
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___WORD *slot_ptr),
        (___ps,
         obj,
         slot_ptr)
___processor_state ___ps;
___SCMOBJ obj;
___WORD *slot_ptr;)
{
  ___virtual_machine_state vm;
  ___UWORD addr;
  ___msection *sec;
  ___WORD head;
  int htyp;

  if (___ps == 0 || !___MEM_ALLOCATED(obj) || slot_ptr == 0)
    return;

  vm = ___VMSTATE_FROM_PSTATE(___ps);
  if (vm == 0)
    return;
  ___ps->mem.local_young_escaped_ = 1;
  if (___ps->mem.local_still_escaped_ == 0) ___ps->mem.local_still_escaped_ = 1;

  /* Mature-first zero-header-load fast path: active mature msections contain
   * exclusively ___MOVABLE0 objects (strictly address-disjoint from ___PERM
   * and malloc-allocated ___STILL blocks), avoiding a cold obj[-1] cache miss
   * on mutations into large mature vectors and tables. */
  addr = ___CAST(___UWORD, slot_ptr);
  sec = wb_find_mature_section(___ps, vm, addr);
  if (__builtin_expect(sec != 0, 1))
    {
      ___SIZE_TS word_off =
        ___CAST(___SIZE_TS, (addr - ___CAST(___UWORD, sec->base)) / ___WS);
      ___SIZE_TS card_word_base =
        (word_off >> ___GC_CARD_SHIFT_WORDS) << ___GC_CARD_SHIFT_WORDS;
      static_mark_dirty_section(sec);
      ___gc_card_mark_in_section(sec, section_card_bits(sec), word_off,
                                 ___MSECTION_SIZE, &___ps->mem.card_hints_);
      ___ps->mem.wb_last_card_lo_ = ___CAST(___UWORD, sec->base + card_word_base);
      return;
    }

  head = ___WORD_LOAD_RELAXED(&___BODY0(obj)[-1]);
  htyp = ___HD_TYP(head);

  if (htyp == ___STILL)
    {
#ifndef ___USE_HANDLES
      still_mark_dirty_slot(___ps, vm, obj, head, slot_ptr, 1);
#endif
      return;
    }

  if (htyp == ___MOVABLE0 ||
      ___conc_wb_perm_cache_admissible(htyp == ___PERM,
                                       ___ps->mem.local_young_escaped_ != 0,
                                       ___ps->mem.local_still_escaped_ != 0))
    {
      ___ps->mem.wb_young_lo_ = ___CAST(___UWORD, ___BODY0(obj));
      ___ps->mem.wb_young_span_ = ___CAST(___UWORD, ___HD_WORDS(head)) * ___WS;
    }
}

/* Value-aware generational write barrier slow path.
 * Probes active mature sections first without loading obj[-1] (active mature
 * sections are address-disjoint from ___PERM and ___STILL), short-circuits
 * mature->local-nursery writes directly to card marking without a second lookup,
 * and skips value classification on already-escaped cross-core young targets.
 * Still elides card/still marking whenever `val` is permanent or mature.
 * SATB old-value logging has already executed in the inline macro. */
/* Suspend-boundary card dirtying for a detaching %tc-state shadow window:
 * registers every card spanned by slots[0 .. win_sp*9 - 1] (including the
 * explicit tail word) into the generational remembered set so hot-path push
 * writes can bypass per-slot card dirtying while mounted on a carrier. */
___EXP_FUNC(void,___tc_suspend_dirty)
   ___P((___processor_state ___ps,
         ___SCMOBJ tc),
        (___ps,
         tc)
___processor_state ___ps;
___SCMOBJ tc;)
{
  ___WORD *tcf, *sb;
  ___SCMOBJ slots, sp_obj;
  ___WORD sp;
  ___SIZE_TS tc_words, nwords, slen, step, off;
  if (___ps == 0 || !___TESTTYPE(tc, ___tSTRUCTURE))
    return;
  tcf = ___BODY0_AS(tc, ___tSUBTYPED);
  tc_words = ___HD_WORDS(___WORD_LOAD_RELAXED(&tcf[-1]));
  if (tc_words < ___TC_STATE_MIN_WORDS)
    return;
  step = ___CAST(___SIZE_TS, 1) << ___GC_CARD_SHIFT_WORDS;
  sp_obj = tcf[___TC_WIN_SP_FIELD];
  if (___FIXNUMP(sp_obj))
    {
      sp = ___INT(sp_obj);
      if (sp > 0)
        {
          slots = tcf[___TC_WIN_SLOTS_FIELD];
          if (___TESTTYPE(slots, ___tVECTOR))
            {
              slen = ___HD_WORDS(___WORD_LOAD_RELAXED(&___BODY0(slots)[-1]));
              nwords = ___CAST(___SIZE_TS, sp) * ___TC_WIN_FRAME_STRIDE;
              if (nwords > slen) nwords = slen;
              if (nwords > 0)
                {
                  sb = ___BODY0_AS(slots, ___tVECTOR);
                  for (off = 0; off < nwords; off += step)
                    ___gc_write_barrier_slow(___ps, slots, &sb[off]);
                  ___gc_write_barrier_slow(___ps, slots, &sb[nwords - 1]);
                }
            }
        }
    }
  if (tc_words >= ___TC_STATE_MARK_WORDS)
    {
      sp_obj = tcf[___TC_MARK_SP_FIELD];
      if (___FIXNUMP(sp_obj))
        {
          sp = ___INT(sp_obj);
          if (sp > 0)
            {
              slots = tcf[___TC_MARK_SLOTS_FIELD];
              if (___TESTTYPE(slots, ___tVECTOR))
                {
                  slen = ___HD_WORDS(___WORD_LOAD_RELAXED(&___BODY0(slots)[-1]));
                  nwords = ___CAST(___SIZE_TS, sp) * ___TC_MARK_FRAME_STRIDE;
                  if (nwords > slen) nwords = slen;
                  if (nwords > 0)
                    {
                      sb = ___BODY0_AS(slots, ___tVECTOR);
                      for (off = 0; off < nwords; off += step)
                        ___gc_write_barrier_slow(___ps, slots, &sb[off]);
                      ___gc_write_barrier_slow(___ps, slots, &sb[nwords - 1]);
                    }
                }
            }
        }
    }
}

___EXP_FUNC(void,___gc_write_barrier_slow_val)
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___WORD *slot_ptr,
         ___SCMOBJ val),
        (___ps,
         obj,
         slot_ptr,
         val)
___processor_state ___ps;
___SCMOBJ obj;
___WORD *slot_ptr;
___SCMOBJ val;)
{
  ___virtual_machine_state vm;
  ___UWORD addr;
  ___msection *sec;
  ___WORD head;
  int htyp;
  int val_in_local_nursery = 0;

  if (___ps == 0 || !___MEM_ALLOCATED(obj) || slot_ptr == 0)
    return;

  vm = ___VMSTATE_FROM_PSTATE(___ps);
  if (vm == 0)
    return;

  addr = ___CAST(___UWORD, slot_ptr);
  sec = wb_find_mature_section(___ps, vm, addr);
  if (sec != 0)
    {
      if (___MEM_ALLOCATED(val))
        {
          ___UWORD va = ___CAST(___UWORD, ___BODY0(val));
          ___UWORD lo = ___CAST(___UWORD, ___ps->mem.alloc_heap_start_);
          ___UWORD hi = ___CAST(___UWORD, ___ps->mem.alloc_heap_limit_);
          val_in_local_nursery = (va - lo < hi - lo);
        }
      if (!val_in_local_nursery && ___MEM_ALLOCATED(val))
        {
          /* Zero-dereference mature-to-mature fast bypass: test val's header
           * address (body - 1, strictly inside [sec_lo, sec_lo + half_bytes)
           * even for 0-word movable objects) against the already-validated
           * target mature section and 4-way DM cache before touching val's
           * cache line. */
          ___UWORD half_bytes = ___CAST(___UWORD, ___MSECTION_SIZE >> 1) * ___WS;
          ___UWORD vhdr = ___CAST(___UWORD, ___BODY0(val) - 1);
          ___UWORD sec_lo = ___CAST(___UWORD, sec->base + sec->active_offset);
          if (vhdr - sec_lo < half_bytes)
            {
              if (___EXPECT_FALSE(vm->mem.nb_msections_static_ > 0 && sec->major_static_gen == 0))
                static_mark_dirty_section(sec);
              return;
            }
          {
            unsigned int vslot = wb_dm4_slot(vhdr);
            ___msection *vcand = ___ps->mem.wb_sec_ptr_[vslot];
            if (vcand != 0 && vhdr - ___ps->mem.wb_sec_lo_[vslot] < half_bytes)
              {
                if (___EXPECT_FALSE(vm->mem.nb_msections_static_ > 0 && vcand->major_static_gen == 0))
                  static_mark_dirty_section(sec);
                return;
              }
          }
          {
            ___WORD vhead = ___WORD_LOAD_RELAXED(&___BODY0(val)[-1]);
            int vtyp = ___HD_TYP(vhead);
            if (vtyp == ___PERM)
              return;
            if (vtyp == ___STILL)
              {
#ifndef ___USE_HANDLES
                ___WORD *vbase = ___BODY0(val) - ___STILL_BODY;
                if ((___WORD_LOAD_RELAXED(&vbase[___STILL_DIRTY]) & ___STILL_FLAG_YOUNG) == 0)
                  {
                    if (___EXPECT_FALSE(vm->mem.nb_msections_static_ > 0))
                      static_mark_dirty_section(sec);
                    return;
                  }
#else
                return;
#endif
              }
            else if (vtyp == ___MOVABLE0)
              {
                ___msection *vsec = wb_find_mature_section(___ps, vm, vhdr);
                if (vsec != 0)
                  {
                    if (___EXPECT_FALSE(vm->mem.nb_msections_static_ > 0 && vsec->major_static_gen == 0))
                      static_mark_dirty_section(sec);
                    return;
                  }
              }
          }
        }

      /* Target is mature and value is young: mark card directly without re-lookup. */
      ___ps->mem.local_young_escaped_ = 1;
      if (___ps->mem.local_still_escaped_ == 0) ___ps->mem.local_still_escaped_ = 1;
      {
        ___SIZE_TS word_off =
          ___CAST(___SIZE_TS, (addr - ___CAST(___UWORD, sec->base)) / ___WS);
        ___SIZE_TS card_word_base =
          (word_off >> ___GC_CARD_SHIFT_WORDS) << ___GC_CARD_SHIFT_WORDS;
        if (___EXPECT_FALSE(vm->mem.nb_msections_static_ > 0))
          static_mark_dirty_section(sec);
        ___gc_card_mark_in_section(sec, section_card_bits(sec), word_off,
                                   ___MSECTION_SIZE, &___ps->mem.card_hints_);
        ___ps->mem.wb_last_card_lo_ = ___CAST(___UWORD, sec->base + card_word_base);
      }
      return;
    }

  head = ___WORD_LOAD_RELAXED(&___BODY0(obj)[-1]);
  htyp = ___HD_TYP(head);
  if (htyp == ___PERM)
    {
      /* Permanent objects (e.g. processor_scmobj, vm_scmobj) never become
       * mature or still and are always scanned as GC roots. Once local-nursery
       * escape flags are latched, pin the permanent body in wb_young_lo_ so
       * repeated scheduler writes bypass this slow path inline without
       * evicting wb_last_card_lo_. */
      if (__builtin_expect(
            ___conc_wb_perm_cache_admissible(1,
                                             ___ps->mem.local_young_escaped_ != 0,
                                             ___ps->mem.local_still_escaped_ != 0), 1))
        {
          ___ps->mem.wb_young_lo_ = ___CAST(___UWORD, ___BODY0(obj));
          ___ps->mem.wb_young_span_ = ___CAST(___UWORD, ___HD_WORDS(head)) * ___WS;
          return;
        }
      if (___MEM_ALLOCATED(val))
        {
          ___UWORD va = ___CAST(___UWORD, ___BODY0(val));
          ___UWORD lo = ___CAST(___UWORD, ___ps->mem.alloc_heap_start_);
          ___UWORD hi = ___CAST(___UWORD, ___ps->mem.alloc_heap_limit_);
          if (va - lo < hi - lo)
            {
              ___ps->mem.local_young_escaped_ = 1;
              ___ps->mem.local_still_escaped_ = 1;
            }
          else
            {
              ___WORD vhead = ___WORD_LOAD_RELAXED(&___BODY0(val)[-1]);
              int vtyp = ___HD_TYP(vhead);
              if (vtyp == ___MOVABLE0 &&
                  wb_find_mature_section(___ps, vm, ___CAST(___UWORD, ___BODY0(val))) == 0)
                {
                  ___ps->mem.local_young_escaped_ = 1;
                  ___ps->mem.local_still_escaped_ = 1;
                }
#ifndef ___USE_HANDLES
              else if (vtyp == ___STILL &&
                       (___WORD_LOAD_RELAXED(&(___BODY0(val) - ___STILL_BODY)[___STILL_DIRTY]) & ___STILL_FLAG_YOUNG) != 0)
                ___ps->mem.local_still_escaped_ = 1;
#endif
            }
        }
      if (___conc_wb_perm_cache_admissible(1,
                                           ___ps->mem.local_young_escaped_ != 0,
                                           ___ps->mem.local_still_escaped_ != 0))
        {
          ___ps->mem.wb_young_lo_ = ___CAST(___UWORD, ___BODY0(obj));
          ___ps->mem.wb_young_span_ = ___CAST(___UWORD, ___HD_WORDS(head)) * ___WS;
        }
      return;
    }

  if (htyp == ___MOVABLE0)
    {
      /* Target is in a young nursery (e.g. another processor's nursery):
       * cannot create a mature->young edge; skip value classification
       * completely once both local escape flags are already latched. */
      if (__builtin_expect(
            ___ps->mem.local_young_escaped_ != 0 &&
            ___ps->mem.local_still_escaped_ != 0, 1))
        {
          ___ps->mem.wb_young_lo_ = ___CAST(___UWORD, ___BODY0(obj));
          ___ps->mem.wb_young_span_ = ___CAST(___UWORD, ___HD_WORDS(head)) * ___WS;
          return;
        }
      if (___MEM_ALLOCATED(val))
        {
          ___UWORD va = ___CAST(___UWORD, ___BODY0(val));
          ___UWORD lo = ___CAST(___UWORD, ___ps->mem.alloc_heap_start_);
          ___UWORD hi = ___CAST(___UWORD, ___ps->mem.alloc_heap_limit_);
          if (va - lo < hi - lo)
            {
              ___ps->mem.local_young_escaped_ = 1;
              ___ps->mem.local_still_escaped_ = 1;
            }
          else
            {
              ___WORD vhead = ___WORD_LOAD_RELAXED(&___BODY0(val)[-1]);
              int vtyp = ___HD_TYP(vhead);
              if (vtyp == ___MOVABLE0 &&
                  wb_find_mature_section(___ps, vm, ___CAST(___UWORD, ___BODY0(val))) == 0)
                {
                  ___ps->mem.local_young_escaped_ = 1;
                  ___ps->mem.local_still_escaped_ = 1;
                }
#ifndef ___USE_HANDLES
              else if (vtyp == ___STILL &&
                       (___WORD_LOAD_RELAXED(&(___BODY0(val) - ___STILL_BODY)[___STILL_DIRTY]) & ___STILL_FLAG_YOUNG) != 0)
                ___ps->mem.local_still_escaped_ = 1;
#endif
            }
        }
      if (___ps->mem.local_young_escaped_ != 0 &&
          ___ps->mem.local_still_escaped_ != 0)
        {
          ___ps->mem.wb_young_lo_ = ___CAST(___UWORD, ___BODY0(obj));
          ___ps->mem.wb_young_span_ = ___CAST(___UWORD, ___HD_WORDS(head)) * ___WS;
        }
      return;
    }

  if (___MEM_ALLOCATED(val))
    {
      ___UWORD va = ___CAST(___UWORD, ___BODY0(val));
      ___UWORD lo = ___CAST(___UWORD, ___ps->mem.alloc_heap_start_);
      ___UWORD hi = ___CAST(___UWORD, ___ps->mem.alloc_heap_limit_);
      val_in_local_nursery = (va - lo < hi - lo);
    }

  if (htyp == ___STILL)
    {
#ifndef ___USE_HANDLES
      ___WORD *base = ___BODY0(obj) - ___STILL_BODY;
      if ((___WORD_LOAD_RELAXED(&base[___STILL_DIRTY]) & ___STILL_FLAG_YOUNG) != 0)
        {
          if (___ps->mem.local_young_escaped_ == 0 ||
              ___ps->mem.local_still_escaped_ == 0)
            {
              if (val_in_local_nursery)
                {
                  ___ps->mem.local_young_escaped_ = 1;
                  ___ps->mem.local_still_escaped_ = 1;
                }
              else if (___ps->mem.local_still_escaped_ == 0 && ___MEM_ALLOCATED(val))
                {
                  ___WORD vhead = ___WORD_LOAD_RELAXED(&___BODY0(val)[-1]);
                  if (___HD_TYP(vhead) == ___STILL &&
                      (___WORD_LOAD_RELAXED(&(___BODY0(val) - ___STILL_BODY)[___STILL_DIRTY]) & ___STILL_FLAG_YOUNG) != 0)
                    ___ps->mem.local_still_escaped_ = 1;
                }
            }
          if (___ps->mem.local_young_escaped_ != 0 &&
              ___ps->mem.local_still_escaped_ != 0)
            {
              ___ps->mem.wb_young_lo_ = ___CAST(___UWORD, ___BODY0(obj));
              ___ps->mem.wb_young_span_ = ___CAST(___UWORD, ___HD_WORDS(head)) * ___WS;
            }
          return;
        }
#endif
      if (!val_in_local_nursery && ___MEM_ALLOCATED(val))
        {
          ___UWORD half_bytes = ___CAST(___UWORD, ___MSECTION_SIZE >> 1) * ___WS;
          ___UWORD vhdr = ___CAST(___UWORD, ___BODY0(val) - 1);
          if (vm->mem.nb_msections_mature_ > 0 &&
              ___ps->mem.wb_last_epoch_ == vm->mem.mature_snapshot_epoch_)
            {
              unsigned int vslot = wb_dm4_slot(vhdr);
              ___msection *vcand = ___ps->mem.wb_sec_ptr_[vslot];
              if (vcand != 0 && vhdr - ___ps->mem.wb_sec_lo_[vslot] < half_bytes)
                return;
            }
          {
            ___WORD vhead = ___WORD_LOAD_RELAXED(&___BODY0(val)[-1]);
            int vtyp = ___HD_TYP(vhead);
            if (vtyp == ___PERM)
              return;
            if (vtyp == ___STILL)
              {
#ifndef ___USE_HANDLES
                ___WORD *vbase = ___BODY0(val) - ___STILL_BODY;
                if ((___WORD_LOAD_RELAXED(&vbase[___STILL_DIRTY]) & ___STILL_FLAG_YOUNG) == 0)
                  return;
#else
                return;
#endif
              }
            else if (vtyp == ___MOVABLE0 &&
                     wb_find_mature_section(___ps, vm, vhdr) != 0)
              return;
          }
        }
      ___ps->mem.local_young_escaped_ = 1;
      if (___ps->mem.local_still_escaped_ == 0) ___ps->mem.local_still_escaped_ = 1;
#ifndef ___USE_HANDLES
      still_mark_dirty_slot(___ps, vm, obj, head, slot_ptr, 1);
#endif
    }
}

/* Cross-processor-safe card barrier for C runtime writes where the caller's
 * processor_state is not passed (e.g. ___raise_high_level_interrupt_pstate).
 * Marks the mature card/still dirty flag atomically without touching any
 * remote processor's per-processor hint log or SATB buffer. */
void ___gc_write_barrier_slot_vm
   ___P((___virtual_machine_state vm,
         ___SCMOBJ obj,
         ___WORD *slot_ptr),
        (vm,
         obj,
         slot_ptr)
___virtual_machine_state vm;
___SCMOBJ obj;
___WORD *slot_ptr;)
{
  ___WORD head;
  int htyp;

  if (vm == 0 || !___MEM_ALLOCATED(obj) || slot_ptr == 0)
    return;

  head = ___WORD_LOAD_RELAXED(&___BODY0(obj)[-1]);
  htyp = ___HD_TYP(head);

  if (htyp == ___STILL)
    {
#ifndef ___USE_HANDLES
      still_mark_dirty_slot(0, vm, obj, head, slot_ptr, 0);
#endif
      return;
    }

  if (htyp != ___MOVABLE0)
    return;

  {
    ___UWORD addr = ___CAST(___UWORD, slot_ptr);
    ___msection *sec = mature_radix_lookup_ro(vm, addr);
    if (sec != 0)
      {
        ___SIZE_TS word_off =
          ___CAST(___SIZE_TS, (addr - ___CAST(___UWORD, sec->base)) / ___WS);
        static_mark_dirty_section(sec);
        ___gc_card_mark_in_section(sec, section_card_bits(sec), word_off,
                                   ___MSECTION_SIZE, 0);
        ___WORD_STORE_RELEASE(&vm->mem.card_overflow_any_, 1);
      }
  }
}

___EXP_FUNC(void,___gc_write_barrier_range)
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___WORD *start_ptr,
         ___SIZE_TS words),
        (___ps,
         obj,
         start_ptr,
         words)
___processor_state ___ps;
___SCMOBJ obj;
___WORD *start_ptr;
___SIZE_TS words;)
{
  ___virtual_machine_state vm;
  ___WORD head;
  int htyp;

  if (___ps == 0 || !___MEM_ALLOCATED(obj) || start_ptr == 0 || words <= 0)
    return;

  vm = ___VMSTATE_FROM_PSTATE(___ps);
  if (vm == 0)
    return;
  ___ps->mem.local_young_escaped_ = 1;
  if (___ps->mem.local_still_escaped_ == 0) ___ps->mem.local_still_escaped_ = 1;
  head = ___WORD_LOAD_RELAXED(&___BODY0(obj)[-1]);
  htyp = ___HD_TYP(head);

  if (htyp == ___STILL)
    {
#ifndef ___USE_HANDLES
      ___WORD *body = ___BODY0(obj);
      ___WORD *base = body - ___STILL_BODY;
      ___WORD flags = ___WORD_LOAD_RELAXED(&base[___STILL_DIRTY]);
      if ((flags & ___STILL_FLAG_YOUNG) == 0)
        {
          if ((flags & (___STILL_FLAG_DIRTY | ___STILL_FLAG_ALL_CARDS_DIRTY)) ==
              (___STILL_FLAG_DIRTY | ___STILL_FLAG_ALL_CARDS_DIRTY))
            return;
          if ((flags & ___STILL_FLAG_CARD_MAP) != 0)
            {
              ___SIZE_TS first_off = ___CAST(___SIZE_TS, start_ptr - body);
              still_mark_card_range(base, first_off, first_off + words - 1);
            }
          if ((flags & ___STILL_FLAG_DIRTY) == 0)
            {
              ___WORD prev = ___WORD_FETCH_OR_RELEASE(&base[___STILL_DIRTY], ___STILL_FLAG_DIRTY);
              if ((prev & ___STILL_FLAG_DIRTY) == 0)
                {
                  ___WORD_STORE_RELEASE(&vm->mem.still_dirty_any_, 1);
                  still_record_dirty_hint(___ps, vm, base);
                }
            }
        }
#endif
      return;
    }

  if (htyp != ___MOVABLE0)
    return;

  {
    ___UWORD addr = ___CAST(___UWORD, start_ptr);
    ___msection *sec = wb_find_mature_section(___ps, vm, addr);
    if (sec != 0)
      {
        ___SIZE_TS first_off =
          ___CAST(___SIZE_TS, (addr - ___CAST(___UWORD, sec->base)) / ___WS);
        ___SIZE_TS last_off = first_off + words - 1;
        ___SIZE_TS half_end = sec->active_offset + (___MSECTION_SIZE >> 1) - 1;
        ___SIZE_TS cur;
        static_mark_dirty_section(sec);
        if (last_off > half_end)
          last_off = half_end;
        cur = first_off;
        for (;;)
          {
            ___gc_card_mark_in_section(sec, section_card_bits(sec), cur,
                                       ___MSECTION_SIZE, &___ps->mem.card_hints_);
            if ((cur >> ___GC_CARD_SHIFT_WORDS) >= (last_off >> ___GC_CARD_SHIFT_WORDS))
              break;
            cur = ((cur >> ___GC_CARD_SHIFT_WORDS) + 1) << ___GC_CARD_SHIFT_WORDS;
          }
      }
  }
}

/* Generational & Concurrent-SATB safe in-place object shrink slow path.
 * When a mature movable object loses one or more payload words, bridge the
 * freed tail [body + new_words .. body + old_words) with a valid leaf
 * ___sU8VECTOR filler header BEFORE publishing the shrunken header so linear
 * mature walks (Minor GC card scan, selective evacuation, Immix Remark sweep)
 * remain strictly header-aligned. Also retains dropped pointer slots of
 * mature/still ___sVECTORs in the SATB buffer when concurrent Major marking
 * is active. */
___EXP_FUNC(void,___gc_shrink_object_slow)
   ___P((___processor_state ___ps,
         ___SCMOBJ obj,
         ___WORD new_head),
        (___ps,
         obj,
         new_head)
___processor_state ___ps;
___SCMOBJ obj;
___WORD new_head;)
{
  ___WORD *body;
  ___WORD *hdr;
  ___WORD old_head;
  ___SIZE_TS old_words;
  ___SIZE_TS new_words;
  int htyp;
  ___virtual_machine_state vm;

  if (!___MEM_ALLOCATED(obj))
    return;

  body = ___BODY0(obj);
  hdr = body - 1;
  old_head = ___WORD_LOAD_RELAXED(hdr);
  old_words = ___HD_WORDS(old_head);
  new_words = ___HD_WORDS(new_head);

  if (new_words >= old_words || ___ps == 0)
    {
      ___WORD_STORE_RELAXED(hdr, new_head);
      return;
    }

  vm = ___VMSTATE_FROM_PSTATE(___ps);
  htyp = ___HD_TYP(old_head);

  if (htyp == ___STILL)
    {
      if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) &&
          ___HD_SUBTYPE(old_head) == ___sVECTOR)
        ___gc_satb_barrier_range(___ps, body + new_words, old_words - new_words);
      ___WORD_STORE_RELEASE(hdr, new_head);
      return;
    }

  if (htyp == ___MOVABLE0 && vm != 0)
    {
      ___UWORD addr = ___CAST(___UWORD, hdr);
      ___msection *sec = wb_find_mature_section(___ps, vm, addr);
      if (sec != 0)
        {
          ___SIZE_TS gap = old_words - new_words;
          ___WORD *filler = body + new_words;

          if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) &&
              ___HD_SUBTYPE(old_head) == ___sVECTOR)
            ___gc_satb_barrier_range(___ps, filler, gap);

          ___WORD_STORE_RELEASE(filler, ___MAKE_HD_WORDS(gap - 1, ___sU8VECTOR));
          ___WORD_STORE_RELEASE(hdr, new_head);
          return;
        }
    }

  ___WORD_STORE_RELAXED(hdr, new_head);
}

___EXP_FUNC(void,___gc_generational_stats)
   ___P((___processor_state ___ps,
         double *out_stats),
        (___ps,
         out_stats)
___processor_state ___ps;
double *out_stats;)
{
  ___virtual_machine_state vm;
  if (___ps == 0 || out_stats == 0)
    return;
  vm = ___VMSTATE_FROM_PSTATE(___ps);
  out_stats[0] = vm->mem.nb_minor_gcs_;
  out_stats[1] = vm->mem.nb_major_gcs_;
  out_stats[2] = vm->mem.minor_gc_real_time_;
  out_stats[3] = vm->mem.major_gc_real_time_;
  out_stats[4] = ___CAST(double, vm->mem.nb_msections_mature_);
  out_stats[5] = ___CAST(double, vm->mem.minor_promoted_words_);
  out_stats[6] = ___CAST(double, vm->mem.minor_dirty_cards_scanned_);
  out_stats[7] = ___CAST(double, vm->mem.minor_overflow_fallbacks_);
}

___EXP_FUNC(int,___gc_set_generational_enabled)
   ___P((___processor_state ___ps,
         int enabled),
        (___ps,
         enabled)
___processor_state ___ps;
int enabled;)
{
  ___virtual_machine_state vm;
  int prev;
  if (___ps == 0)
    return 0;
  vm = ___VMSTATE_FROM_PSTATE(___ps);
  prev = vm->mem.gen_gc_enabled_;
  if (enabled >= 0)
    vm->mem.gen_gc_enabled_ = enabled ? 1 : 0;
  return prev;
}

/* Round-aware unmarked predicate for wills and weak GC hash tables.
 * In Minor GC, still objects and mature movable objects are conservatively
 * treated as live; only unforwarded young movable objects are unmarked. */
static inline int gc_obj_unmarked(___collector_worker *work, ___SCMOBJ obj)
{
  ___WORD *body = ___BODY0(obj);
  ___WORD head = body[-1];
  int typ = ___HD_TYP(head);
  if (___COLLECTION(work->vm).is_minor)
    {
      if (typ == ___STILL)
        {
#ifndef ___USE_HANDLES
          ___WORD *base = body - ___STILL_BODY;
          if ((base[___STILL_DIRTY] & ___STILL_FLAG_YOUNG) != 0 &&
              base[___STILL_MARK] == -1)
            return 1;
#endif
          return 0;
        }
      if (typ != ___MOVABLE0)
        return 0;
      {
        ___processor_state ___ps = work->carrier;
        ___WORD *header = body - 1;
        ___msection *sec = ___gc_find_msection_cached(work, the_msections, header);
        if (sec == 0)
          return 0;
        if (sec->region_age == ___GC_REGION_MATURE && !sec->gc_evacuating)
          return 0;
#if defined(__ATOMIC_ACQUIRE)
        if (__atomic_load_n(&sec->gc_is_dest, __ATOMIC_ACQUIRE) &&
            ___CAST(___UWORD, header) - ___CAST(___UWORD, sec->base + sec->gc_dest_offset)
              < (___MSECTION_SIZE >> 1) * ___WS)
#else
        if (sec->gc_is_dest &&
            ___CAST(___UWORD, header) - ___CAST(___UWORD, sec->base + sec->gc_dest_offset)
              < (___MSECTION_SIZE >> 1) * ___WS)
#endif
          return 0;
        return 1;
      }
    }
  if (typ == ___MOVABLE0)
    return 1;
  if (typ == ___STILL && body[___STILL_MARK - ___STILL_BODY] == -1)
    return 1;
  return 0;
}

/* Sort collected hints by (section pointer, card_index) for ascending scan and
 * deduplication of multi-card mature objects. Total hints <= MAX_PROCS * 64. */
___HIDDEN void sort_card_hints(___gc_card_hint *arr, int n)
{
  int i, j;
  for (i = 1; i < n; i++)
    {
      ___gc_card_hint key = arr[i];
      ___UWORD ks = ___CAST(___UWORD, key.section);
      j = i - 1;
      while (j >= 0)
        {
          ___UWORD js = ___CAST(___UWORD, arr[j].section);
          if (js > ks || (js == ks && arr[j].card_index > key.card_index))
            {
              arr[j + 1] = arr[j];
              j--;
            }
          else
            break;
        }
      arr[j + 1] = key;
    }
}

/* Verify whether splitting sorted movable dirty cards between c_prev and
 * c_next (<) produces object-disjoint parallel worker scans under
 * scan_mature_card_list_with_state. Safe whenever card_lo(c_next) starts a
 * fresh object, or the first object covering card_lo(c_next) starts at or
 * after card_hi(c_prev), or is a forwarding/clipped pointer-array object. */
#define ___REMSET_CARD_RUN_TARGET 16

static inline int remset_cards_split_safe
   (___msection *sec,
    unsigned int c_prev,
    unsigned int c_next)
{
  ___WORD *base = sec->base + sec->active_offset;
  ___WORD *scan_end = base + sec->scan_end_words;
  unsigned int half_card_base =
    ___CAST(unsigned int, sec->active_offset >> ___GC_CARD_SHIFT_WORDS);
  unsigned char *starts = section_card_starts(sec);
  ___WORD *prev_hi = sec->base + (___CAST(___SIZE_TS, c_prev + 1) << ___GC_CARD_SHIFT_WORDS);
  ___WORD *card_lo = sec->base + (___CAST(___SIZE_TS, c_next) << ___GC_CARD_SHIFT_WORDS);
  ___WORD *p;

  if (card_lo < base || card_lo >= scan_end)
    return 1;
  if (starts[c_next] == 0)
    return 1;
  {
    int prev = ___CAST(int, c_next) - 1;
    while (prev >= ___CAST(int, half_card_base) &&
           starts[prev] == ___GC_CARD_NO_OBJ_START)
      prev--;
    if (prev < ___CAST(int, half_card_base))
      return 1;
    p = sec->base + (___CAST(___SIZE_TS, prev) << ___GC_CARD_SHIFT_WORDS) + starts[prev];
    while (p < card_lo)
      {
        ___WORD h = *p;
        if (___TESTTYPE(h, ___FORW))
          p += 1;
        else
          {
            ___SIZE_TS sz = ___HD_WORDS(h) + 1;
            if (p + sz > card_lo)
              break;
            p += sz;
          }
      }
  }
  if (p >= prev_hi)
    return 1;
  {
    ___WORD head = *p;
    int subtype;
    if (___TESTTYPE(head, ___FORW))
      return 1;
    subtype = ___HD_SUBTYPE(head);
    return (subtype == ___sVECTOR ||
            subtype == ___sBOXVALUES ||
            subtype == ___sSTRUCTURE);
  }
}

___HIDDEN void collect_minor_card_hints(___virtual_machine_state vm)
{
  ___gc_round *g = &___COLLECTION(vm);
  int np = g->participant_count;
  int p, count = 0, overflow = 0;

  if (___WORD_LOAD_ACQUIRE(&vm->mem.card_overflow_any_) != 0)
    {
      overflow = 1;
      ___WORD_STORE_RELEASE(&vm->mem.card_overflow_any_, 0);
    }

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, vm);
      ___gc_card_hint_log *log = &ps->mem.card_hints_;
      if (log->overflow)
        overflow = 1;
      if (!overflow)
        {
          unsigned int i;
          for (i = 0; i < log->count; i++)
            {
              ___gc_card_hint h = log->entries[i];
              if (h.section != 0 &&
                  h.section->region_age == ___GC_REGION_MATURE &&
                  h.section->region_generation == h.region_generation)
                {
                  if (count < g->hint_capacity)
                    g->hints[count++] = h;
                  else
                    {
                      overflow = 1;
                      break;
                    }
                }
            }
        }
    }

  g->card_overflow = overflow;
  if (!overflow && count > 1)
    {
      int out = 0, i;
      sort_card_hints(g->hints, count);
      for (i = 0; i < count; i++)
        {
          if (out == 0 ||
              g->hints[i].section != g->hints[out - 1].section ||
              g->hints[i].card_index != g->hints[out - 1].card_index)
            g->hints[out++] = g->hints[i];
        }
      count = out;
    }
  g->hint_count = overflow ? 0 : count;
  g->card_run_count = 0;
  g->card_run_cursor = 0;
  g->overflow_sec_cursor = 0;

  /* Partition sorted movable dirty-card hints into object-disjoint
   * work-stealing runs (splitting dense sections near ___REMSET_CARD_RUN_TARGET). */
  if (!g->card_overflow && g->hint_count > 0)
    {
      int pos = 0;
      while (pos < g->hint_count)
        {
          ___msection *sec = g->hints[pos].section;
          int sec_end = pos + 1;
          while (sec_end < g->hint_count && g->hints[sec_end].section == sec)
            sec_end++;
          {
            int run_start = pos;
            int cur = pos + 1;
            int oom = 0;
            while (cur < sec_end)
              {
                if (cur - run_start >= ___REMSET_CARD_RUN_TARGET &&
                    remset_cards_split_safe(sec,
                                            g->hints[cur - 1].card_index,
                                            g->hints[cur].card_index))
                  {
                    if (!remset_push_card_run(vm, g, sec, run_start, cur - run_start))
                      {
                        oom = 1;
                        break;
                      }
                    run_start = cur;
                  }
                cur++;
              }
            if (oom || !remset_push_card_run(vm, g, sec, run_start, sec_end - run_start))
              {
                g->card_overflow = 1;
                g->hint_count = 0;
                g->card_run_count = 0;
                break;
              }
          }
          pos = sec_end;
        }
    }

  /* Gather dirty mature still objects and decompose card-mapped still arrays
   * into disjoint fine-grained parallel work-stealing strips. */
  g->still_hints_overflow = 0;
  g->still_tasks_oom = 0;
  g->dirty_still_count = 0;
  g->still_task_count = 0;
  g->still_task_cursor = 0;

#ifndef ___USE_HANDLES
  if (___WORD_LOAD_ACQUIRE(&vm->mem.still_dirty_any_) != 0)
    {
      int s_ovf = (___WORD_LOAD_ACQUIRE(&vm->mem.still_hints_overflow_any_) != 0);
      int i;
      for (p = 0; p < np && !s_ovf; p++)
        {
          ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, vm);
          if (ps->mem.still_hints_.overflow != 0)
            s_ovf = 1;
        }
      g->still_hints_overflow = s_ovf;

      if (!s_ovf)
        {
          for (p = 0; p < np && !g->still_tasks_oom; p++)
            {
              ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, vm);
              ___gc_still_hint_log *slog = &ps->mem.still_hints_;
              unsigned int hi;
              for (hi = 0; hi < slog->count; hi++)
                {
                  ___WORD *base = slog->entries[hi];
                  if (base != 0 && (base[___STILL_DIRTY] & ___STILL_FLAG_DIRTY) != 0)
                    {
                      if (!remset_push_dirty_still(vm, g, base))
                        {
                          g->still_tasks_oom = 1;
                          break;
                        }
                    }
                }
            }
        }
      else
        {
          for (p = 0; p < np && !g->still_tasks_oom; p++)
            {
              ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, vm);
              ___WORD *base = ___CAST(___WORD*, ps->mem.still_objs_);
              while (base != 0)
                {
                  if ((base[___STILL_DIRTY] & ___STILL_FLAG_DIRTY) != 0)
                    {
                      if (!remset_push_dirty_still(vm, g, base))
                        {
                          g->still_tasks_oom = 1;
                          break;
                        }
                    }
                  base = ___CAST(___WORD*, base[___STILL_LINK]);
                }
            }
        }

      for (i = 0; i < g->dirty_still_count && !g->still_tasks_oom; i++)
        {
          ___WORD *base = vm->mem.dirty_stills_buf_[i];
          if ((base[___STILL_DIRTY] & ___STILL_FLAG_CARD_MAP) == 0)
            {
              if (!remset_push_still_task(vm, g, base, 0u, 0u))
                g->still_tasks_oom = 1;
            }
          else
            {
              ___SIZE_TS bwords = still_card_bitmap_words(base);
              ___VOLATILE ___WORD *scards = still_card_bits(base);
              ___SIZE_TS wi;
              int use_byte_strips = (bwords <= 64);
              for (wi = 0; wi < bwords && !g->still_tasks_oom; wi++)
                {
                  ___UWORD w = ___CAST(___UWORD, ___WORD_LOAD_ACQUIRE(&scards[wi]));
                  if (w == 0)
                    continue;
                  if (use_byte_strips)
                    {
                      unsigned int bi;
                      unsigned int nbytes = ___WORD_WIDTH / 8;
                      for (bi = 0; bi < nbytes; bi++)
                        {
                          if (((w >> (bi * 8u)) & 0xFFu) != 0)
                            {
                              unsigned int c_lo = ___CAST(unsigned int, wi) * ___WORD_WIDTH + bi * 8u;
                              if (!remset_push_still_task(vm, g, base, c_lo, c_lo + 8u))
                                {
                                  g->still_tasks_oom = 1;
                                  break;
                                }
                            }
                        }
                    }
                  else
                    {
                      unsigned int c_lo = ___CAST(unsigned int, wi) * ___WORD_WIDTH;
                      if (!remset_push_still_task(vm, g, base, c_lo, c_lo + ___WORD_WIDTH))
                        g->still_tasks_oom = 1;
                    }
                }
            }
        }
    }
#endif
}

___HIDDEN int section_has_promo_room(___msection *sec, ___SIZE_TS *start_w_out)
{
  ___SIZE_TS start_w = (sec->mature_words + ___GC_CARD_WORDS - 1) &
                       ~___CAST(___SIZE_TS, ___GC_CARD_WORDS - 1);
  if (start_w + ___MSECTION_FUDGE + 256 < (___MSECTION_SIZE >> 1))
    {
      if (start_w_out != 0)
        *start_w_out = start_w;
      return 1;
    }
  return 0;
}

/* Claim a contiguous run of >= 2 free 128-word Immix lines (>= 256 words)
 * satisfying min_words. Uses best-fit when min_words > 256 to preserve larger
 * holes for medium objects, and largest-fit otherwise. */
___HIDDEN int section_claim_immix_hole_fitting
   (___msection *sec,
    ___SIZE_TS min_words,
    ___SIZE_TS *lo_out,
    ___SIZE_TS *hi_out)
{
  const ___SIZE_TS max_lines = 8 * ___WORD_WIDTH;
  ___SIZE_TS min_lines = (min_words + 127) >> 7;
  ___SIZE_TS best_lo = 0, best_hi = 0;
  ___SIZE_TS cur_lo = 0;
  int best_fit = (min_words > 256);
  int in_run = 0;
  ___SIZE_TS ln;

  if (sec == 0)
    return 0;
  if (min_lines < 2)
    min_lines = 2;

  for (ln = 0; ln <= max_lines; ln++)
    {
      int is_free = 0;
      if (ln < max_lines)
        {
          ___UWORD w = sec->major_line_live[ln / ___WORD_WIDTH];
          ___UWORD bit = ___CAST(___UWORD, 1) << (ln & (___WORD_WIDTH - 1));
          is_free = ((w & bit) != 0);
        }
      if (is_free)
        {
          if (!in_run)
            {
              in_run = 1;
              cur_lo = ln;
            }
        }
      else if (in_run)
        {
          ___SIZE_TS cand_hi = ln;
          /* Verify the card immediately following [cur_lo<<7, cand_hi<<7) starts
           * at offset 0 so parallel dirty-card scans can never backtrack into
           * an active Immix hole; if a chunk-link ___FORW sits at hi_w, replace
           * it with a 1-word leaf filler, otherwise skip this candidate run. */
          int boundary_ok = 1;
          ___SIZE_TS hi_w = cand_hi << 7;
          if (hi_w < sec->mature_words)
            {
              unsigned char *starts = section_card_starts(sec);
              unsigned int hi_card =
                ___CAST(unsigned int, (sec->active_offset + hi_w) >> ___GC_CARD_SHIFT_WORDS);
              if (starts[hi_card] != 0)
                {
                  ___WORD *hbase = sec->base + sec->active_offset;
                  if (___TESTTYPE(hbase[hi_w], ___FORW))
                    {
                      hbase[hi_w] = ___MAKE_HD_WORDS(0, ___sU8VECTOR);
                      starts[hi_card] = 0;
                    }
                  else
                    boundary_ok = 0;
                }
            }
          if (boundary_ok)
            {
              ___SIZE_TS run = cand_hi - cur_lo;
              if (run >= min_lines)
                {
                  ___SIZE_TS best_run = best_hi - best_lo;
                  if (best_run == 0 ||
                      (best_fit ? (run < best_run) : (run > best_run)))
                    {
                      best_lo = cur_lo;
                      best_hi = cand_hi;
                    }
                }
            }
          in_run = 0;
        }
    }

  if (best_hi > best_lo)
    {
      for (ln = best_lo; ln < best_hi; ln++)
        sec->major_line_live[ln / ___WORD_WIDTH] &=
          ~(___CAST(___UWORD, 1) << (ln & (___WORD_WIDTH - 1)));
      if (lo_out != 0) *lo_out = best_lo << 7;
      if (hi_out != 0) *hi_out = best_hi << 7;
      return 1;
    }
  return 0;
}

___HIDDEN int section_advance_next_immix_hole(___msection *sec)
{
  ___SIZE_TS lo = 0, hi = 0;
  if (sec == 0)
    return 0;
  if (section_claim_immix_hole_fitting(sec, 256, &lo, &hi))
    {
      sec->major_hole_start = lo;
      sec->major_hole_end = hi;
      return 1;
    }
  sec->major_hole_start = 0;
  sec->major_hole_end = 0;
  return 0;
}

static inline ___SIZE_TS section_total_free_hole_words(___msection *sec)
{
  ___SIZE_TS total = 0;
  int wi;
  if (sec == 0)
    return 0;
  if (sec->major_hole_end > sec->major_hole_start)
    total += (sec->major_hole_end - sec->major_hole_start);
  for (wi = 0; wi < 8; wi++)
    {
      ___UWORD w = sec->major_line_live[wi];
      if (w != 0)
        {
#if defined(__GNUC__) || defined(__clang__)
          total += ___CAST(___SIZE_TS, (__builtin_popcountll(___CAST(unsigned long long, w)) << 7));
#else
          while (w != 0)
            {
              w &= (w - 1);
              total += 128;
            }
#endif
        }
    }
  return total;
}

___HIDDEN ___SIZE_TS section_best_promo_span
   (___msection *sec,
    int allow_hole,
    ___SIZE_TS *start_w_out,
    ___SIZE_TS *end_w_out,
    int *is_hole_out)
{
  ___SIZE_TS tail_start = 0, tail_room = 0;
  ___SIZE_TS hole_room = 0;
  ___SIZE_TS total_hole_room = 0;
  if (section_has_promo_room(sec, &tail_start))
    tail_room = (___MSECTION_SIZE >> 1) - tail_start;
  if (allow_hole && sec->major_mark_epoch != 0)
    {
      if (sec->major_hole_end <= sec->major_hole_start ||
          (sec->major_hole_end - sec->major_hole_start) < 256)
        {
          int wi;
          for (wi = 0; wi < 8; wi++)
            if (sec->major_line_live[wi] != 0)
              {
                section_advance_next_immix_hole(sec);
                break;
              }
        }
      if (sec->major_hole_end > sec->major_hole_start &&
          (sec->major_hole_end - sec->major_hole_start) >= 256)
        {
          hole_room = sec->major_hole_end - sec->major_hole_start;
          total_hole_room = section_total_free_hole_words(sec);
        }
    }

  /* Prefer Immix multi-hole recycling whenever cumulative free lines in this
   * section provide substantial capacity (>= 512 words or >= tail room), and
   * return total_hole_room so candidate ranking prioritizes hole-rich sections
   * even when individual holes are 256-384 words wide. */
  if (hole_room >= 256 && (total_hole_room >= 512 || total_hole_room >= tail_room))
    {
      if (start_w_out != 0) *start_w_out = sec->major_hole_start;
      if (end_w_out != 0) *end_w_out = sec->major_hole_end;
      if (is_hole_out != 0) *is_hole_out = 1;
      return total_hole_room;
    }
  if (tail_room > 0)
    {
      if (start_w_out != 0) *start_w_out = tail_start;
      if (end_w_out != 0) *end_w_out = (___MSECTION_SIZE >> 1);
      if (is_hole_out != 0) *is_hole_out = 0;
      return tail_room;
    }
  return 0;
}

___HIDDEN void promo_cand_add(___virtual_machine_state vm, ___msection *sec)
{
  int cap = vm->mem.promo_cand_cap_;
  int i;
  ___SIZE_TS room;
  if (sec == 0 || sec->region_age != ___GC_REGION_MATURE ||
      sec->major_static_gen != 0 ||
      vm->mem.promo_cands_ == 0 || cap <= 0)
    return;
  room = section_best_promo_span(sec, 1, 0, 0, 0);
  if (room == 0)
    return;
  for (i = 0; i < vm->mem.promo_cand_count_; i++)
    if (vm->mem.promo_cands_[i] == sec)
      return;
  if (vm->mem.promo_cand_count_ < cap)
    {
      vm->mem.promo_cands_[vm->mem.promo_cand_count_++] = sec;
      return;
    }
  {
    int worst = 0;
    ___SIZE_TS worst_room = section_best_promo_span(vm->mem.promo_cands_[0], 1, 0, 0, 0);
    for (i = 1; i < cap; i++)
      {
        ___SIZE_TS r = section_best_promo_span(vm->mem.promo_cands_[i], 1, 0, 0, 0);
        if (r < worst_room)
          {
            worst = i;
            worst_room = r;
          }
      }
    if (room > worst_room)
      vm->mem.promo_cands_[worst] = sec;
  }
}

___HIDDEN void prepare_generational_round
   (___processor_state ps,
    ___SIZE_TS requested_words_still)
{
  ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(ps);
  ___gc_round *g = &___COLLECTION(vm);
  ___msection *sec;
  ___SIZE_TS young_src_off = ps->mem.tospace_offset_;
  ___WORD force_major = ___WORD_LOAD_ACQUIRE(&vm->mem.force_major_gc_);
  int np = g->participant_count;
  int p;
  int can_gen = 1;

  ___WORD_STORE_RELEASE(&vm->mem.force_major_gc_, 0);

#if defined(___DISABLE_GENERATIONAL_GC) || defined(___GAMBIT_DEV_RESTORE_PROBE) || \
    defined(___GC_SLOT_TEST_FROZEN) || defined(___GC_COPY_CONTROL_ACTIVE) || \
    defined(___CALL_GC_FREQUENTLY) || defined(CALL_GC_FREQUENTLY)
  can_gen = 0;
#endif
  if (vm->mem.custom_msection_alloc_ != 0)
    can_gen = 0;
  if (___GSTATE->setup_params.max_heap > 0)
    {
      ___SIZE_TS cap_secs =
        (___GSTATE->setup_params.max_heap >> ___LWS) / ___MSECTION_SIZE;
      if (cap_secs < ___CAST(___SIZE_TS, 2 * np + 10))
        can_gen = 0;
    }

  /* Keep mature segregation active whenever generational GC is enabled or
   * mature sections with independent active_offset already exist. */
  g->segregate_mature = (can_gen && (vm->mem.gen_gc_enabled_ || vm->mem.nb_msections_mature_ > 0)) ? 1 : 0;
  if (!vm->mem.gen_gc_enabled_)
    can_gen = 0;
  g->is_minor = 0;
  g->evac_selective = 0;
  g->major_action = 0;
  vm->mem.major_last_reclaimed_sections_ = 0;
  g->has_wills = 0;
  g->has_young_still = 0;
  g->card_overflow = 0;
  g->hint_count = 0;
  g->fast_minor_pre_nb = 0;
  g->still_hints_overflow = 0;
  g->still_tasks_oom = 0;
  g->dirty_still_count = 0;
  g->still_task_count = 0;
  g->still_task_cursor = 0;
  g->card_run_count = 0;
  g->card_run_cursor = 0;
  g->overflow_sec_cursor = 0;
  g->promo_tail_count = 0;
  g->old_mature_tail = vm->mem.mature_tail_;
  g->young_head = g->old_mature_tail ? g->old_mature_tail->next : vm->mem.the_msections_->head;
  for (p = 0; p < np; p++)
    {
      ___processor_state pps = ___PSTATE_FROM_PROCESSOR_ID(p, vm);
      if (___UNTAG(pps->mem.nonexecutable_wills_) != 0 ||
          ___UNTAG(pps->mem.executable_wills_) != 0)
        g->has_wills = 1;
      if (pps->mem.young_still_objs_ != 0)
        g->has_young_still = 1;
    }
  {
    int i;
    for (i = 0; i < g->slot_capacity; i++)
      {
        g->young_heap_secs[i] = 0;
        g->promo_tails[i] = 0;
        g->promo_tail_starts[i] = 0;
        g->promo_tail_ends[i] = 0;
        g->promo_tail_is_hole[i] = 0;
      }
  }

  if (can_gen &&
      force_major == 0 &&
      (requested_words_still == 0 ||
       (___GSTATE->setup_params.max_heap == 0 && g->has_young_still)) &&
      g->worker_count >= 1 &&
      np == vm->processor_count)
    {
      int ok = 1;
      ___WORD phase = ___WORD_LOAD_ACQUIRE(&vm->mem.major_phase_);
      ___WORD req_start = ___WORD_LOAD_ACQUIRE(&vm->mem.major_request_start_);
      ___WORD phantom_live = ___WORD_LOAD_ACQUIRE(&vm->mem.phantom_bytes_live_);
      ___WORD phantom_trig = ___WORD_LOAD_ACQUIRE(&vm->mem.major_trigger_phantom_bytes_);
      int phantom_due = (phantom_trig > 0 && phantom_live >= phantom_trig);
      int phantom_emergency = (phantom_trig > 0 && phantom_live >= phantom_trig * 2);
      int major_due = (vm->mem.nb_msections_mature_ >= vm->mem.major_trigger_sections_ ||
                       vm->mem.mature_still_words_ >= vm->mem.major_trigger_still_words_ ||
                       phantom_due ||
                       vm->mem.minor_gcs_since_major_ >= 64);
      int need_compact = (vm->mem.major_evacuate_count_ >= 4 &&
                          vm->mem.major_evacuate_count_ * 3 >= vm->mem.nb_msections_mature_);

      if (___GSTATE->setup_params.max_heap > 0)
        {
          ___SIZE_TS cap_secs =
            (___GSTATE->setup_params.max_heap >> ___LWS) / ___MSECTION_SIZE;
          if (___CAST(___SIZE_TS, vm->mem.nb_msections_mature_ + 2 * np + 2) > cap_secs)
            ok = 0;
        }

      if (ok && phase == ___GC_MAJOR_MARKING)
        {
          int mark_finished = !major_has_pending_mark_work(vm);
          int limit_hit =
            (vm->mem.nb_msections_mature_ >= vm->mem.major_trigger_sections_ * 2 ||
             vm->mem.mature_still_words_ >= vm->mem.major_trigger_still_words_ * 2 ||
             phantom_emergency);
          g->is_minor = 1;
          if (mark_finished ||
              req_start == 2 ||
              vm->mem.minor_gcs_since_major_ >= 8 ||
              limit_hit)
            {
              g->major_action = 3; /* ___GC_MAJOR_ACTION_REMARK */
              if (mark_finished ||
                  (!limit_hit && ___WORD_LOAD_ACQUIRE(&vm->mem.major_mark_stack_count_) == 0))
                vm->mem.pacing_completed_in_time_ += 1.0;
              else if (limit_hit)
                vm->mem.pacing_emergency_remarks_ += 1.0;
            }
          else
            g->major_action = 2; /* ___GC_MAJOR_ACTION_DRAIN_SATB */
        }
      else if (ok && phase == ___GC_MAJOR_IDLE)
        {
          if (major_due || req_start != 0)
            {
              if (vm->mem.concurrent_major_enabled_ != 0 &&
                  !need_compact &&
                  (vm->mem.nb_msections_mature_ > 0 || vm->mem.mature_still_words_ > 0))
                {
                  g->is_minor = 1;
                  g->major_action = 1; /* ___GC_MAJOR_ACTION_START */
                }
            }
          else if (vm->mem.major_evacuate_count_ >= 2 &&
                   vm->mem.nb_msections_mature_ > vm->mem.major_evacuate_count_)
            {
              /* Selective Immix evacuation: defragment sparse (<50% live)
               * mature sections without waiting for 2x heap growth or copying dense
               * mature sections. Runs strictly when major_phase_ == IDLE. */
              g->is_minor = 1;
              g->evac_selective = 1;
            }
          else if (vm->mem.nb_msections_mature_ > 0)
            {
              g->is_minor = 1;
            }
        }
    }

  if (!g->is_minor && ___WORD_LOAD_ACQUIRE(&vm->mem.major_phase_) != ___GC_MAJOR_IDLE)
    g->major_action = 4; /* ___GC_MAJOR_ACTION_ABORT */

  if (g->is_minor)
    {
      /* Mature sections maintain gc_dest_*==0, gc_role==0, gc_src_offset==active_offset,
       * and scan_end_words==mature_words across Minor GCs. Walk ONLY young sections O(Y),
       * plus bounded sparse mature selection when g->evac_selective != 0. */
      int max_tails = g->worker_count;
      int allow_hole = (___WORD_LOAD_ACQUIRE(&vm->mem.major_phase_) == ___GC_MAJOR_IDLE &&
                        g->major_action != 1 &&
                        !g->evac_selective);
      int ci;
      if (g->evac_selective && g->old_mature_tail != 0)
        {
          int budget = vm->mem.nb_msections_mature_ >> 2;
          int picked = 0;
          if (budget < 8) budget = 8;
          if (budget > 64) budget = 64;
          for (sec = vm->mem.the_msections_->head; sec != 0; sec = sec->next)
            {
              sec->gc_evacuating = 0;
              if (sec->region_age == ___GC_REGION_MATURE &&
                  sec->major_evacuate == 1 &&
                  picked < budget)
                {
                  sec->gc_evacuating = 1;
                  sec->gc_src_offset = sec->active_offset;
                  sec->scan_end_words = sec->mature_words;
                  picked++;
                }
              if (sec == g->old_mature_tail)
                break;
            }
          if (picked == 0)
            g->evac_selective = 0;
        }
      for (sec = g->young_head; sec != 0; sec = sec->next)
        {
          sec->gc_dest_offset = 0;
          sec->gc_dest_words = 0;
          sec->gc_is_dest = 0;
          sec->gc_role = 0;
          sec->gc_evacuating = 0;
          sec->gc_src_offset = young_src_off;
          sec->scan_end_words = 0;
        }

      collect_minor_card_hints(vm);

      /* Select up to worker_count roomiest mature promotion tails or IDLE Immix
       * dead-line holes from the O(W) candidate cache (strictly excluding any
       * section currently selected for selective evacuation). */
      for (ci = 0; ci < vm->mem.promo_cand_count_; ci++)
        {
          ___SIZE_TS start_w = 0, end_w = 0, room;
          int is_hole = 0;
          sec = vm->mem.promo_cands_[ci];
          if (sec == 0 || sec->region_age != ___GC_REGION_MATURE || sec->gc_evacuating)
            continue;
          room = section_best_promo_span(sec, allow_hole, &start_w, &end_w, &is_hole);
          if (room == 0)
            continue;
          if (g->promo_tail_count < max_tails)
            {
              int idx = g->promo_tail_count++;
              g->promo_tails[idx] = sec;
              g->promo_tail_starts[idx] = start_w;
              g->promo_tail_ends[idx] = end_w;
              g->promo_tail_is_hole[idx] = ___CAST(unsigned char, is_hole);
            }
          else
            {
              int worst = 0, j;
              ___SIZE_TS worst_room = g->promo_tail_is_hole[0]
                ? section_total_free_hole_words(g->promo_tails[0])
                : (g->promo_tail_ends[0] - g->promo_tail_starts[0]);
              for (j = 1; j < max_tails; j++)
                {
                  ___SIZE_TS r = g->promo_tail_is_hole[j]
                    ? section_total_free_hole_words(g->promo_tails[j])
                    : (g->promo_tail_ends[j] - g->promo_tail_starts[j]);
                  if (r < worst_room)
                    {
                      worst = j;
                      worst_room = r;
                    }
                }
              if (room > worst_room)
                {
                  g->promo_tails[worst] = sec;
                  g->promo_tail_starts[worst] = start_w;
                  g->promo_tail_ends[worst] = end_w;
                  g->promo_tail_is_hole[worst] = ___CAST(unsigned char, is_hole);
                }
            }
        }
    }
  else
    {
      for (sec = vm->mem.the_msections_->head; sec != 0; sec = sec->next)
        {
          sec->gc_dest_offset = 0;
          sec->gc_dest_words = 0;
          sec->gc_is_dest = 0;
          sec->gc_role = 0;
          sec->gc_evacuating = 0;
          if (sec->region_age == ___GC_REGION_MATURE)
            {
              sec->gc_src_offset = sec->active_offset;
              sec->scan_end_words = sec->mature_words;
            }
          else
            {
              sec->gc_src_offset = young_src_off;
              sec->scan_end_words = 0;
            }
        }
    }
}

___HIDDEN void downgrade_minor_to_major(___processor_state ps)
{
  ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(ps);
  ___gc_round *g = &___COLLECTION(vm);
  ___SIZE_TS young_src_off = ps->mem.tospace_offset_;
  ___msection *sec;
  g->is_minor = 0;
  g->evac_selective = 0;
  g->major_action = (___WORD_LOAD_ACQUIRE(&vm->mem.major_phase_) != ___GC_MAJOR_IDLE) ? 4 : 0;
  g->card_overflow = 0;
  g->hint_count = 0;
  g->fast_minor_pre_nb = 0;
  g->still_hints_overflow = 0;
  g->still_tasks_oom = 0;
  g->dirty_still_count = 0;
  g->still_task_count = 0;
  g->still_task_cursor = 0;
  g->card_run_count = 0;
  g->card_run_cursor = 0;
  g->overflow_sec_cursor = 0;
  g->promo_tail_count = 0;
  for (sec = vm->mem.the_msections_->head; sec != 0; sec = sec->next)
    {
      sec->gc_dest_offset = 0;
      sec->gc_dest_words = 0;
      sec->gc_is_dest = 0;
      sec->gc_role = 0;
      sec->gc_evacuating = 0;
      if (sec->region_age == ___GC_REGION_MATURE)
        {
          sec->gc_src_offset = sec->active_offset;
          sec->scan_end_words = sec->mature_words;
        }
      else
        {
          sec->gc_src_offset = young_src_off;
          sec->scan_end_words = 0;
        }
    }
}

___HIDDEN void scan_mature_object(___collector_worker *work, ___WORD *body, ___WORD head);

static inline void scan_mature_object_fast
   (___collector_worker *work,
    ___WORD *body,
    ___WORD head)
{
#ifndef ENABLE_CONSISTENCY_CHECKS
  int subtype = ___HD_SUBTYPE(head);
  if (subtype >= ___sFOREIGN)
    return;
  if (subtype <= ___sJAZZ)
    {
      mark_array(work, body, ___HD_WORDS(head));
      return;
    }
#endif
  scan_mature_object(work, body, head);
}

#ifndef ENABLE_CONSISTENCY_CHECKS
/* Single-pass remembered-set slot filter + 64-slot batched indirect collector:
 * rejects immediates, non-evacuating mature-to-mature pointers (in both IDLE
 * and concurrent-major MARKING rounds via L2-hot mark bitmaps), permanent
 * objects, and finalized forwarding pointers before invoking mark_cells_slow. */
typedef struct remset_batch_filter_struct
  {
    ___collector_worker *work;
    ___virtual_machine_state vm;
    ___UWORD m_lo;
    ___UWORD m_span;
    ___UWORD major_epoch;
    ___msection *mskip_sec0;
    ___UWORD mskip_lo0;
    ___msection *mskip_sec1;
    ___UWORD mskip_lo1;
    ___WORD *pending_cells[64];
    int n_pending;
    int single_worker;
    int check_major_black;
  } remset_batch_filter;

static inline void remset_batch_flush(remset_batch_filter *bf)
{
  if (bf->n_pending > 0)
    {
      bf->work->active_scan_object_ = bf->pending_cells[0];
      mark_cells_slow(bf->work, bf->pending_cells, bf->n_pending);
      bf->work->active_scan_object_ = 0;
      bf->n_pending = 0;
    }
}

static inline void remset_batch_init
   (remset_batch_filter *bf,
    ___collector_worker *work,
    ___msection *hint_sec,
    ___UWORD hint_lo)
{
  if (__builtin_expect(work->round_epoch_ == 0, 0))
    init_worker_round_cache_cold(work);
  bf->work = work;
  bf->vm = work->vm;
  bf->single_worker = work->round_single_worker_;
  bf->check_major_black =
    (work->round_major_marking_ && !work->traverse_weak_refs_);
  bf->m_span = work->round_is_minor_ ? work->round_m_span_ : 0;
  bf->m_lo = (bf->m_span != 0) ? work->round_m_lo_ : 0;
  bf->major_epoch = bf->check_major_black ? bf->vm->mem.major_epoch_ : 0;
  if (bf->m_span != 0 && hint_sec != 0 && !hint_sec->gc_evacuating)
    {
      bf->mskip_sec0 = hint_sec;
      bf->mskip_lo0 = hint_lo;
    }
  else
    {
      bf->mskip_sec0 = 0;
      bf->mskip_lo0 = 0;
    }
  bf->mskip_sec1 = 0;
  bf->mskip_lo1 = 0;
  bf->n_pending = 0;
}

/* Pure zero-dereference remembered-set slot filter: rejects immediates and
 * non-evacuating mature-to-mature pointers (both IDLE and concurrent-major
 * MARKING via L2-hot mark bitmaps) without issuing unprefetched acquire header
 * loads on young targets; surviving slots stream in 64-slot batches into
 * mark_cells_slow where 4-ahead prefetch hides DRAM latency and headers load once. */
static inline void remset_filter_span_to_cells
   (remset_batch_filter *bf,
    ___WORD *slo,
    ___WORD *shi)
{
  const ___SIZE_TS half_bytes = (___MSECTION_SIZE >> 1) * ___WS;
  const ___UWORD m_lo = bf->m_lo;
  const ___UWORD m_span = bf->m_span;
  const int check_major_black = bf->check_major_black;
  const ___UWORD major_ep = bf->major_epoch;
  const ___SIZE_TS round_ep = bf->work->round_epoch_;
  ___UWORD young_lo =
    (bf->work->census_section_ && bf->work->census_epoch_ == round_ep)
      ? ___CAST(___UWORD, bf->work->census_base_ + bf->work->census_offset_)
      : 0;
  ___msection *ms0 = bf->mskip_sec0;
  ___UWORD lo0 = bf->mskip_lo0;
  ___msection *ms1 = bf->mskip_sec1;
  ___UWORD lo1 = bf->mskip_lo1;
  int np = bf->n_pending;
  ___WORD *sp;

  for (sp = slo; sp < shi; sp++)
    {
      ___WORD sobj = *sp;
      if (!___MEM_ALLOCATED(sobj))
        continue;
      if (m_span != 0)
        {
          ___UWORD hdr_addr = ___CAST(___UWORD, ___BODY0(sobj) - 1);
          ___msection *hit_sec = 0;
          ___UWORD hit_lo = 0;
          if (ms0 != 0 && hdr_addr - lo0 < half_bytes)
            {
              hit_sec = ms0;
              hit_lo = lo0;
            }
          else if (ms1 != 0 && hdr_addr - lo1 < half_bytes)
            {
              hit_sec = ms1;
              hit_lo = lo1;
              ms1 = ms0;
              lo1 = lo0;
              ms0 = hit_sec;
              lo0 = hit_lo;
            }
          else if (___conc_remset_young_skip_radix(
                     ___CAST(uint64_t, hdr_addr),
                     ___CAST(uint64_t, young_lo),
                     ___CAST(uint64_t, half_bytes)))
            {
              /* Verified evacuating source half is disjoint from non-evacuating mature sections. */
            }
          else if (hdr_addr - m_lo < m_span)
            {
              ___msection *msec = mature_radix_lookup_ro(bf->vm, hdr_addr);
              if (msec != 0 && !msec->gc_evacuating)
                {
                  hit_sec = msec;
                  hit_lo = ___CAST(___UWORD, msec->base + msec->active_offset);
                  ms1 = ms0;
                  lo1 = lo0;
                  ms0 = hit_sec;
                  lo0 = hit_lo;
                }
            }
          if (hit_sec != 0 &&
              (!check_major_black ||
               major_mature_already_black_ro(hit_sec, hit_lo, hdr_addr, major_ep)))
            continue;
        }
      bf->pending_cells[np++] = sp;
      if (__builtin_expect(np == 64, 0))
        {
          bf->n_pending = np;
          bf->mskip_sec0 = ms0;
          bf->mskip_lo0 = lo0;
          bf->mskip_sec1 = ms1;
          bf->mskip_lo1 = lo1;
          remset_batch_flush(bf);
          np = 0;
          if (bf->work->census_section_ && bf->work->census_epoch_ == round_ep)
            young_lo = ___CAST(___UWORD, bf->work->census_base_ + bf->work->census_offset_);
        }
    }
  bf->n_pending = np;
  bf->mskip_sec0 = ms0;
  bf->mskip_lo0 = lo0;
  bf->mskip_sec1 = ms1;
  bf->mskip_lo1 = lo1;
}
#endif

___HIDDEN void scan_mature_card_list_with_state
   (___collector_worker *work,
    ___msection *sec,
    const unsigned int *cards,
    int ncards,
    ___WORD **last_scanned_end_p)
{
  ___WORD *base = sec->base + sec->active_offset;
  ___WORD *scan_end = base + sec->scan_end_words;
  unsigned int half_card_base =
    ___CAST(unsigned int, sec->active_offset >> ___GC_CARD_SHIFT_WORDS);
  unsigned char *starts = section_card_starts(sec);
  ___WORD *last_scanned_end = *last_scanned_end_p;
  int idx;
#ifndef ENABLE_CONSISTENCY_CHECKS
  const int use_batch = (work != 0 && work->census == 0);
  remset_batch_filter bf;
  if (__builtin_expect(use_batch, 1))
    remset_batch_init(&bf, work, sec, ___CAST(___UWORD, base));
#endif

  for (idx = 0; idx < ncards; idx++)
    {
      unsigned int c = cards[idx];
      ___WORD *card_lo = sec->base + (___CAST(___SIZE_TS, c) << ___GC_CARD_SHIFT_WORDS);
      ___WORD *card_hi;
      ___WORD *p;

      if (card_lo < base || card_lo >= scan_end)
        continue;
      /* Coalesce consecutive dirty cards into a single contiguous span so
       * starts[] back-walks and spanning-vector slot scans run once
       * per contiguous dirty run rather than once per 64-word card. */
      {
        unsigned int c_end = c;
        while (idx + 1 < ncards && cards[idx + 1] == c_end + 1)
          {
            c_end++;
            idx++;
          }
        card_hi = sec->base + (___CAST(___SIZE_TS, c_end + 1) << ___GC_CARD_SHIFT_WORDS);
      }
      if (card_hi > scan_end)
        card_hi = scan_end;

      if (starts[c] == 0)
        p = card_lo;
      else
        {
          int prev = ___CAST(int, c) - 1;
          while (prev >= ___CAST(int, half_card_base) &&
                 starts[prev] == ___GC_CARD_NO_OBJ_START)
            prev--;
          if (prev >= ___CAST(int, half_card_base))
            {
              p = sec->base + (___CAST(___SIZE_TS, prev) << ___GC_CARD_SHIFT_WORDS) + starts[prev];
              while (p < card_lo)
                {
                  ___WORD h = *p;
                  if (___TESTTYPE(h, ___FORW))
                    p += 1;
                  else
                    {
                      ___SIZE_TS sz = ___HD_WORDS(h) + 1;
                      if (p + sz > card_lo)
                        break;
                      p += sz;
                    }
                }
            }
          else
            p = (starts[c] < ___GC_CARD_WORDS) ? (card_lo + starts[c]) : card_hi;
        }

      while (p < card_hi)
        {
          ___WORD head = *p;
          if (___TESTTYPE(head, ___FORW))
            {
              p += 1;
              continue;
            }
          {
            ___SIZE_TS words = ___HD_WORDS(head);
            ___WORD *body = p + 1;
            ___WORD *obj_end = body + words;
            int subtype = ___HD_SUBTYPE(head);

#ifndef ENABLE_CONSISTENCY_CHECKS
            if (__builtin_expect(use_batch, 1))
              {
                ___WORD *slo = 0;
                ___WORD *shi = 0;
                ___WORD *next_p = obj_end;

                if ((p < card_lo || obj_end > card_hi) &&
                    (subtype == ___sVECTOR || subtype == ___sBOXVALUES ||
                     subtype == ___sSTRUCTURE))
                  {
                    slo = (body > card_lo) ? body : card_lo;
                    shi = (obj_end < card_hi) ? obj_end : card_hi;
                    next_p = shi;
                  }
                else if (p < last_scanned_end)
                  {
                    p = obj_end;
                    continue;
                  }
                else
                  {
                    last_scanned_end = obj_end;
                    if (subtype >= ___sFOREIGN)
                      {
                        p = obj_end;
                        continue;
                      }
                    if (subtype <= ___sJAZZ)
                      {
                        slo = body;
                        shi = obj_end;
                      }
                    else
                      {
                        remset_batch_flush(&bf);
                        scan_mature_object(work, body, head);
                        p = obj_end;
                        continue;
                      }
                  }

                if (slo < shi)
                  {
                    if (__builtin_expect((shi - slo) <= 32, 1))
                      remset_filter_span_to_cells(&bf, slo, shi);
                    else
                      {
                        remset_batch_flush(&bf);
                        mark_array(work, slo, shi - slo);
                      }
                  }
                p = next_p;
                continue;
              }
#endif

            if ((p < card_lo || obj_end > card_hi) &&
                (subtype == ___sVECTOR || subtype == ___sBOXVALUES ||
                 subtype == ___sSTRUCTURE))
              {
                ___WORD *slo = (body > card_lo) ? body : card_lo;
                ___WORD *shi = (obj_end < card_hi) ? obj_end : card_hi;
                if (slo < shi)
                  mark_array(work, slo, shi - slo);
                p = (obj_end < card_hi) ? obj_end : card_hi;
                continue;
              }

            if (p < last_scanned_end)
              {
                p = obj_end;
                continue;
              }
            last_scanned_end = obj_end;
            scan_mature_object_fast(work, body, head);
            p = obj_end;
          }
        }
    }
#ifndef ENABLE_CONSISTENCY_CHECKS
  if (__builtin_expect(use_batch, 1))
    remset_batch_flush(&bf);
#endif
  *last_scanned_end_p = last_scanned_end;
}

#ifndef ___USE_HANDLES
static inline void scan_mature_still_card_strip
   (___collector_worker *work,
    ___WORD *base,
    unsigned int card_lo,
    unsigned int card_hi)
{
  ___WORD head = base[___STILL_HEADER];
  ___SIZE_TS cur_words = ___HD_WORDS(head);
  ___WORD *body = base + ___STILL_BODY;
  ___VOLATILE ___WORD *scards = still_card_bits(base);
  unsigned int bwords = ___CAST(unsigned int, still_card_bitmap_words(base));
  unsigned int wi = card_lo / ___WORD_WIDTH;
  unsigned int bit_lo = card_lo & (___WORD_WIDTH - 1);
  unsigned int span = card_hi - card_lo;
  ___UWORD mask;
  ___UWORD word;

  if (wi >= bwords || cur_words <= 0)
    return;
  mask = (span >= ___WORD_WIDTH)
         ? ~___CAST(___UWORD, 0)
         : (((___CAST(___UWORD, 1) << span) - 1) << bit_lo);
  word = ___CAST(___UWORD, ___WORD_LOAD_ACQUIRE(&scards[wi])) & mask;
  if (word == 0)
    return;
  /* Full-mask contiguous fast path: when every card in this strip is dirty,
   * hand the exact clamped `[slo, shi)` range directly to `mark_array()`. */
  {
    uint64_t full_slo = ___CAST(uint64_t, card_lo) << ___GC_CARD_SHIFT_WORDS;
    if (___conc_still_strip_full_mask_valid(
          ___CAST(uint64_t, word),
          ___CAST(uint64_t, mask),
          full_slo,
          ___CAST(uint64_t, cur_words)))
      {
        uint64_t full_shi = ___conc_still_strip_full_end(
          ___CAST(uint64_t, card_hi),
          ___GC_CARD_SHIFT_WORDS,
          ___CAST(uint64_t, cur_words));
        mark_array(work,
                   body + ___CAST(___SIZE_TS, full_slo),
                   ___CAST(___SIZE_TS, full_shi - full_slo));
        return;
      }
  }
  /* Coalesce consecutive dirty card bits in this strip into contiguous
   * >=64-word runs and hand each run directly to mark_array() so large dirty
   * mature still vectors scan linearly with 4-ahead prefetch and zero
   * per-64-slot pending_cells[] chunking overhead. */
  {
    ___SIZE_TS run_lo = 0;
    ___SIZE_TS run_hi = 0;
    while (word != 0)
      {
        unsigned int bit;
        ___SIZE_TS slo, shi;
#if defined(__GNUC__) || defined(__clang__)
        bit = (___WORD_WIDTH == 64)
              ? ___CAST(unsigned int, __builtin_ctzll(word))
              : ___CAST(unsigned int, __builtin_ctz(word));
#else
        bit = 0;
        while (((word >> bit) & 1u) == 0) bit++;
#endif
        word &= word - 1;
        slo = ___CAST(___SIZE_TS, wi * ___WORD_WIDTH + bit) << ___GC_CARD_SHIFT_WORDS;
        if (slo >= cur_words)
          break;
        shi = slo + ___GC_CARD_WORDS;
        if (shi > cur_words)
          shi = cur_words;
        if (run_hi == 0)
          {
            run_lo = slo;
            run_hi = shi;
          }
        else if (slo == run_hi)
          {
            run_hi = shi;
          }
        else
          {
            mark_array(work, body + run_lo, run_hi - run_lo);
            run_lo = slo;
            run_hi = shi;
          }
      }
    if (run_hi > run_lo)
      mark_array(work, body + run_lo, run_hi - run_lo);
  }
}
#endif

static inline void scan_mature_section_overflow_cards
   (___collector_worker *work,
    ___msection *sec)
{
  ___VOLATILE ___WORD *cbits = section_card_bits(sec);
  unsigned int half_card_lo =
    ___CAST(unsigned int, sec->active_offset >> ___GC_CARD_SHIFT_WORDS);
  unsigned int half_card_hi =
    half_card_lo + ((___MSECTION_SIZE >> 1) >> ___GC_CARD_SHIFT_WORDS);
  unsigned int w_lo = half_card_lo / ___WORD_WIDTH;
  unsigned int w_hi = (half_card_hi + ___WORD_WIDTH - 1) / ___WORD_WIDTH;
  unsigned int cards[64];
  ___WORD *last_scanned_end = 0;
  int ncards = 0;
  unsigned int wi;
  for (wi = w_lo; wi < w_hi; wi++)
    {
      ___UWORD word = ___CAST(___UWORD, ___WORD_LOAD_ACQUIRE(&cbits[wi]));
      while (word != 0)
        {
          unsigned int bit;
#if defined(__GNUC__) || defined(__clang__)
          bit = (___WORD_WIDTH == 64)
                ? ___CAST(unsigned int, __builtin_ctzll(word))
                : ___CAST(unsigned int, __builtin_ctz(word));
#else
          bit = 0;
          while (((word >> bit) & 1u) == 0) bit++;
#endif
          word &= word - 1;
          cards[ncards++] = wi * ___WORD_WIDTH + bit;
          if (ncards == 64)
            {
              /* Carry last_scanned_end across 64-card chunks so multi-card
               * non-clipped mature objects (___sWEAK GC hash tables, wills,
               * frames) straddling cards[63]/cards[64] are scanned once. */
              scan_mature_card_list_with_state(work, sec, cards, ncards, &last_scanned_end);
              ncards = 0;
            }
        }
    }
  if (ncards > 0)
    scan_mature_card_list_with_state(work, sec, cards, ncards, &last_scanned_end);
}

___HIDDEN void scan_remembered_set(___collector_worker *work)
{
  ___virtual_machine_state vm = work->vm;
  ___gc_round *g = &___COLLECTION(vm);
  int is_census = (work->census != 0);
  int w_id = is_census ? 0 : work->id;
  int w_cnt = is_census ? 1 : g->worker_count;
  int i;

  if (!g->is_minor)
    return;

  if (g->evac_selective)
    {
      /* Selective Immix Evacuation root completeness: pinned mature sections
       * and mature still objects may hold pointers into gc_evacuating sections
       * on CLEAN cards. Partition all pinned mature sections and mature still
       * objects disjointly across workers so every pinned object is scanned
       * exactly once and every reference into YOUNG or gc_evacuating is updated. */
      ___msection *sec;
      int sec_idx = 0;
      if (g->old_mature_tail != 0)
        {
          for (sec = vm->mem.the_msections_->head; sec != 0; sec = sec->next)
            {
              if (sec->region_age != ___GC_REGION_MATURE)
                break;
              if (!sec->gc_evacuating)
                {
                  if ((sec_idx % w_cnt) == w_id)
                    {
                      ___WORD *p = sec->base + sec->active_offset;
                      ___WORD *end = p + sec->scan_end_words;
                      while (p < end)
                        {
                          ___WORD head = *p;
                          if (___TESTTYPE(head, ___FORW))
                            {
                              p += 1;
                              continue;
                            }
                          {
                            ___SIZE_TS words = ___HD_WORDS(head);
                            scan_mature_object_fast(work, p + 1, head);
                            p += words + 1;
                          }
                        }
                    }
                  sec_idx++;
                }
              if (sec == g->old_mature_tail)
                break;
            }
        }
      for (i = w_id; i < g->participant_count; i += w_cnt)
        {
          ___processor_state source = ___PSTATE_FROM_PROCESSOR_ID(i, vm);
          ___WORD *base = ___CAST(___WORD*, source->mem.still_objs_);
          while (base != 0)
            {
              ___WORD head = base[___STILL_HEADER];
#ifndef ___USE_HANDLES
              if ((___WORD_LOAD_RELAXED(&base[___STILL_DIRTY]) & ___STILL_FLAG_YOUNG) == 0 &&
                  still_subtype_has_pointers(___HD_SUBTYPE(head)))
#else
              if (still_subtype_has_pointers(___HD_SUBTYPE(head)))
#endif
                scan_mature_object_fast(work, base + ___STILL_BODY, head);
              base = ___CAST(___WORD*, base[___STILL_LINK]);
            }
        }
      return;
    }

  /* 1. Scan dirty mature movable cards via dynamic atomic work-stealing. */
  if (!g->card_overflow)
    {
      ___gc_card_run_task *runs = ___CAST(___gc_card_run_task*, vm->mem.remset_card_runs_);
      int r_cnt = g->card_run_count;
      int r = 0;
      for (;;)
        {
          if (is_census)
            {
              if (r >= r_cnt)
                break;
            }
          else
            {
              r = ___CAST(int, ___FETCH_AND_ADD_WORD(&g->card_run_cursor, 1));
              if (r >= r_cnt)
                break;
            }
          {
            ___msection *sec = runs[r].sec;
            int start = runs[r].start;
            int n = runs[r].count;
            unsigned int cards[64];
            ___WORD *last_scanned_end = 0;
            int done = 0;
            while (done < n)
              {
                int chunk = n - done;
                int j;
                if (chunk > 64) chunk = 64;
                for (j = 0; j < chunk; j++)
                  cards[j] = g->hints[start + done + j].card_index;
                scan_mature_card_list_with_state(work, sec, cards, chunk, &last_scanned_end);
                done += chunk;
              }
          }
          if (is_census)
            r++;
        }
    }
  else
    {
      int nm = vm->mem.nb_msections_mature_;
      if (!is_census && w_id == 0)
        vm->mem.minor_overflow_fallbacks_++;
      if (vm->mem.mature_sections_ != 0 && nm > 0)
        {
          int si = 0;
          for (;;)
            {
              if (is_census)
                {
                  if (si >= nm)
                    break;
                }
              else
                {
                  si = ___CAST(int, ___FETCH_AND_ADD_WORD(&g->overflow_sec_cursor, 1));
                  if (si >= nm)
                    break;
                }
              {
                ___msection *sec = vm->mem.mature_sections_[si];
                if (sec != 0 &&
                    sec->region_age == ___GC_REGION_MATURE &&
                    ___WORD_LOAD_ACQUIRE(&sec->card_dirty_any) != 0)
                  scan_mature_section_overflow_cards(work, sec);
              }
              if (is_census)
                si++;
            }
        }
      else
        {
          ___msection *sec;
          int sec_idx = 0;
          for (sec = vm->mem.the_msections_->head; sec != 0; sec = sec->next)
            {
              if (sec->region_age != ___GC_REGION_MATURE)
                break;
              if ((sec_idx % w_cnt) == w_id &&
                  ___WORD_LOAD_ACQUIRE(&sec->card_dirty_any) != 0)
                scan_mature_section_overflow_cards(work, sec);
              sec_idx++;
              if (sec == g->old_mature_tail)
                break;
            }
        }
    }

  /* 2. Scan mutated mature still objects via fine-grained dynamic work-stealing. */
  if (___WORD_LOAD_ACQUIRE(&vm->mem.still_dirty_any_) != 0)
    {
#ifndef ___USE_HANDLES
      if (!g->still_tasks_oom)
        {
          ___gc_still_scan_task *tasks = ___CAST(___gc_still_scan_task*, vm->mem.remset_still_tasks_);
          int t_cnt = g->still_task_count;
          int t = 0;
          for (;;)
            {
              if (is_census)
                {
                  if (t >= t_cnt)
                    break;
                }
              else
                {
                  t = ___CAST(int, ___FETCH_AND_ADD_WORD(&g->still_task_cursor, 1));
                  if (t >= t_cnt)
                    break;
                }
              if (tasks[t].card_hi == 0u)
                scan_mature_object_fast(work, tasks[t].base + ___STILL_BODY, tasks[t].base[___STILL_HEADER]);
              else
                scan_mature_still_card_strip(work, tasks[t].base, tasks[t].card_lo, tasks[t].card_hi);
              if (is_census)
                t++;
            }
        }
      else
#endif
        {
          for (i = w_id; i < g->participant_count; i += w_cnt)
            {
              ___processor_state source = ___PSTATE_FROM_PROCESSOR_ID(i, vm);
              ___WORD *base = ___CAST(___WORD*, source->mem.still_objs_);
              while (base != 0)
                {
#ifndef ___USE_HANDLES
                  if ((___WORD_LOAD_RELAXED(&base[___STILL_DIRTY]) & ___STILL_FLAG_DIRTY) != 0)
#endif
                    scan_mature_object_fast(work, base + ___STILL_BODY, base[___STILL_HEADER]);
                  base = ___CAST(___WORD*, base[___STILL_LINK]);
                }
            }
        }
    }
}

___HIDDEN void rebuild_mature_snapshot(___virtual_machine_state vm)
{
  ___msections *ms = vm->mem.the_msections_;
  int nm = vm->mem.nb_msections_mature_;
  int ns = ms ? ms->nb_sections : 0;
  int i, out = 0;

  if (nm <= 0 || ms == 0)
    {
      vm->mem.mature_addr_lo_ = 0;
      vm->mem.mature_addr_span_ = 0;
      if (vm->mem.mature_sections_ != 0 && vm->mem.mature_sections_cap_ > 0)
        memset(
          ___CAST(void*, vm->mem.mature_sections_ + vm->mem.mature_sections_cap_),
          0,
          ___CONC_MATURE_BLOOM_WORDS * sizeof(uint64_t));
      mature_radix_rebuild(vm);
      vm->mem.mature_snapshot_epoch_++;
      return;
    }

  if (nm > vm->mem.mature_sections_cap_)
    {
      int cap = vm->mem.mature_sections_cap_ ? vm->mem.mature_sections_cap_ : 16;
      ___msection **narr;
      while (cap < nm)
        cap *= 2;
      /* Pack a 4096-bit (64 x uint64_t) STW-frozen address-only 256 KiB block
       * Bloom filter inline immediately past mature_sections_[cap]. */
      narr = ___CAST(___msection**,
        ___ALLOC_MEM((cap * sizeof(___msection*)) +
                     (___CONC_MATURE_BLOOM_WORDS * sizeof(uint64_t))));
      if (narr == 0)
        {
          /* Fallback: disable further minor GCs until space frees */
          vm->mem.mature_addr_lo_ = 0;
          vm->mem.mature_addr_span_ = 0;
          vm->mem.nb_msections_mature_ = 0;
          vm->mem.mature_tail_ = 0;
          vm->mem.mature_snapshot_epoch_++;
          return;
        }
      if (vm->mem.mature_sections_ != 0)
        ___FREE_MEM(vm->mem.mature_sections_);
      vm->mem.mature_sections_ = narr;
      vm->mem.mature_sections_cap_ = cap;
    }

#ifdef ___ALLOC_MEM_UP
  for (i = 0; i < ns; i++)
    if (ms->sections[i]->region_age == ___GC_REGION_MATURE)
      vm->mem.mature_sections_[out++] = ms->sections[i];
#else
  for (i = ns - 1; i >= 0; i--)
    if (ms->sections[i]->region_age == ___GC_REGION_MATURE)
      vm->mem.mature_sections_[out++] = ms->sections[i];
#endif

  vm->mem.nb_msections_mature_ = out;
  if (vm->mem.mature_sections_ != 0 && vm->mem.mature_sections_cap_ > 0)
    {
      uint64_t *mbloom = ___CAST(
        uint64_t*,
        vm->mem.mature_sections_ + vm->mem.mature_sections_cap_);
      const ___UWORD half_bytes = ___CAST(___UWORD, ___MSECTION_SIZE >> 1) * ___WS;
      memset(mbloom, 0, ___CONC_MATURE_BLOOM_WORDS * sizeof(uint64_t));
      for (i = 0; i < out; i++)
        {
          ___msection *sec = vm->mem.mature_sections_[i];
          ___UWORD sec_lo = ___CAST(___UWORD, sec->base + sec->active_offset);
          ___UWORD sec_hi = sec_lo + half_bytes - 1;
          uint64_t b0 = ___conc_mature_bloom_block(___CAST(uint64_t, sec_lo));
          uint64_t b1 = ___conc_mature_bloom_block(___CAST(uint64_t, sec_hi));
          uint64_t b;
          for (b = b0; b <= b1; b++)
            {
              uint64_t bh = ___conc_mature_bloom_hash(b);
              mbloom[___conc_mature_bloom_word_idx(bh)] |= ___conc_mature_bloom_mask(bh);
            }
        }
    }
  if (out > 0)
    {
      ___UWORD lo = ___CAST(___UWORD, vm->mem.mature_sections_[0]->base);
      ___UWORD hi = ___CAST(___UWORD, vm->mem.mature_sections_[out - 1]->base + ___MSECTION_SIZE);
      vm->mem.mature_addr_lo_ = lo;
      vm->mem.mature_addr_span_ = (hi > lo) ? (hi - lo) : 0;
    }
  else
    {
      vm->mem.mature_addr_lo_ = 0;
      vm->mem.mature_addr_span_ = 0;
    }
  mature_radix_rebuild(vm);
  vm->mem.mature_snapshot_epoch_++;
}

/* Close one recycled Immix dead-line hole [hole_lo, hole_hi) strictly after
 * all parallel chunk-stealing workers drained behind BARRIER().
 * Shared by in-GC chained sub-holes (is_final_hole == 0) and each worker's
 * terminal promo_tail hole (is_final_hole == 1). */
___HIDDEN void close_recycled_immix_hole_stw
   (___virtual_machine_state vm,
    ___msection *s,
    ___SIZE_TS hole_lo,
    ___SIZE_TS cur_off,
    ___SIZE_TS hole_hi,
    int is_final_hole)
{
  ___WORD *hbase = s->base + s->active_offset;
  unsigned char *starts = section_card_starts(s);
  unsigned int lo_card =
    ___CAST(unsigned int, (s->active_offset + hole_lo) >> ___GC_CARD_SHIFT_WORDS);

  if (hole_hi <= hole_lo)
    {
      if (is_final_hole)
        section_advance_next_immix_hole(s);
      return;
    }

  if (cur_off <= hole_lo + 1)
    {
      /* Empty hole (nothing promoted): restore single filler & retain hole. */
      hbase[hole_lo] = ___MAKE_HD_WORDS(hole_hi - hole_lo - 1, ___sU8VECTOR);
      starts[lo_card] = 0;
      if (is_final_hole && (hole_hi - hole_lo) >= 256)
        {
          s->major_hole_start = hole_lo;
          s->major_hole_end = hole_hi;
        }
      else
        {
          ___SIZE_TS ln_lo = hole_lo >> 7;
          ___SIZE_TS ln_hi = hole_hi >> 7;
          ___SIZE_TS max_ln = 8 * ___WORD_WIDTH;
          ___SIZE_TS ln;
          if (ln_hi > max_ln) ln_hi = max_ln;
          for (ln = ln_lo; ln < ln_hi; ln++)
            s->major_line_live[ln / ___WORD_WIDTH] |=
              (___CAST(___UWORD, 1) << (ln & (___WORD_WIDTH - 1)));
          if (is_final_hole)
            section_advance_next_immix_hole(s);
        }
      return;
    }

  {
    ___SIZE_TS next_lo = (cur_off + 127) & ~___CAST(___SIZE_TS, 127);
    /* Replace initial NULL_CHUNK_LINK at hole_lo with 1-word leaf filler. */
    hbase[hole_lo] = ___MAKE_HD_WORDS(0, ___sU8VECTOR);
    starts[lo_card] = 0;
    if (cur_off >= hole_hi)
      {
        /* Promoted objects filled [hole_lo .. hole_hi) exactly; no trailing filler. */
        lxr_drc_mark_promoted_span(vm, s, hole_lo, hole_hi);
        if (is_final_hole)
          section_advance_next_immix_hole(s);
      }
    else if (hole_hi > next_lo && (hole_hi - next_lo) >= 256)
      {
        if (next_lo > cur_off)
          {
            hbase[cur_off] = ___MAKE_HD_WORDS(next_lo - cur_off - 1, ___sU8VECTOR);
            record_mature_obj_start(s, hbase + cur_off);
          }
        hbase[next_lo] = ___MAKE_HD_WORDS(hole_hi - next_lo - 1, ___sU8VECTOR);
        record_mature_obj_start(s, hbase + next_lo);
        if (is_final_hole)
          {
            s->major_hole_start = next_lo;
            s->major_hole_end = hole_hi;
          }
        else
          {
            ___SIZE_TS ln_lo = next_lo >> 7;
            ___SIZE_TS ln_hi = hole_hi >> 7;
            ___SIZE_TS max_ln = 8 * ___WORD_WIDTH;
            ___SIZE_TS ln;
            if (ln_hi > max_ln) ln_hi = max_ln;
            for (ln = ln_lo; ln < ln_hi; ln++)
              s->major_line_live[ln / ___WORD_WIDTH] |=
                (___CAST(___UWORD, 1) << (ln & (___WORD_WIDTH - 1)));
          }
        /* Mark promoted objects + padding filler [hole_lo .. next_lo) as RC_ONE. */
        lxr_drc_mark_promoted_span(vm, s, hole_lo, next_lo);
      }
    else
      {
        hbase[cur_off] = ___MAKE_HD_WORDS(hole_hi - cur_off - 1, ___sU8VECTOR);
        record_mature_obj_start(s, hbase + cur_off);
        /* Mark entire [hole_lo .. hole_hi) including trailing filler as RC_ONE so
         * LXR never reclaims a line spanned by the closing filler object. */
        lxr_drc_mark_promoted_span(vm, s, hole_lo, hole_hi);
        if (is_final_hole)
          section_advance_next_immix_hole(s);
      }
    vm->mem.concurrent_major_holes_recycled_ += 1.0;
  }
}

/* Re-order the doubly-linked list of the_msections into canonical partitions:
 *   [ MATURE (least-full last) ] -> [ active YOUNG stacks & heaps ] -> [ FREE YOUNG ]
 * Does not modify ms->sections[] address-sorted array or s->pos. */
___HIDDEN void finalize_gc_sections(___virtual_machine_state vm)
{
  ___gc_round *g = &___COLLECTION(vm);
  ___msections *ms = vm->mem.the_msections_;
  int np = g->participant_count;
  int p;
  ___msection *sec;

  /* 1. Clear dirty cards (O(H) normal minor, O(dirty) overflow/major) & hints. */
  if (g->is_minor)
    {
      if (!g->card_overflow)
        {
          int i;
          vm->mem.minor_dirty_cards_scanned_ += g->hint_count;
          for (i = 0; i < g->hint_count; i++)
            {
              ___msection *s = g->hints[i].section;
              unsigned int c = g->hints[i].card_index;
              ___VOLATILE ___WORD *cbits = section_card_bits(s);
              unsigned int wi = c / ___WORD_WIDTH;
              ___UWORD bit = ___CAST(___UWORD, 1) << (c & (___WORD_WIDTH - 1));
              ___WORD cur = ___WORD_LOAD_RELAXED(&cbits[wi]);
              ___WORD_STORE_RELEASE(&cbits[wi], ___CAST(___WORD, ___CAST(___UWORD, cur) & ~bit));
              if (___WORD_LOAD_RELAXED(&s->card_dirty_any) != 0)
                ___WORD_STORE_RELEASE(&s->card_dirty_any, 0);
            }
        }
      else
        {
          for (sec = ms->head; sec != 0; sec = sec->next)
            {
              if (sec->region_age != ___GC_REGION_MATURE)
                break;
              if (sec->card_dirty_any)
                ___gc_card_clear_section(sec, section_card_bits(sec), ___MSECTION_SIZE);
              if (sec == g->old_mature_tail)
                break;
            }
        }

      if (___WORD_LOAD_ACQUIRE(&vm->mem.still_dirty_any_) != 0)
        {
#ifndef ___USE_HANDLES
          if (!g->still_tasks_oom)
            {
              int i;
              for (i = 0; i < g->dirty_still_count; i++)
                {
                  ___WORD *base = vm->mem.dirty_stills_buf_[i];
                  if (base != 0)
                    {
                      if ((base[___STILL_DIRTY] & ___STILL_FLAG_CARD_MAP) != 0)
                        still_card_clear_all(base);
                      ___WORD_FETCH_AND_RELEASE(
                        &base[___STILL_DIRTY],
                        ~___CAST(___WORD, ___STILL_FLAG_DIRTY | ___STILL_FLAG_ALL_CARDS_DIRTY));
                    }
                }
            }
          else
            {
              for (p = 0; p < np; p++)
                {
                  ___WORD *base = ___CAST(___WORD*, ___PSTATE_FROM_PROCESSOR_ID(p, vm)->mem.still_objs_);
                  while (base != 0)
                    {
                      if ((base[___STILL_DIRTY] & ___STILL_FLAG_DIRTY) != 0)
                        {
                          if ((base[___STILL_DIRTY] & ___STILL_FLAG_CARD_MAP) != 0)
                            still_card_clear_all(base);
                          ___WORD_FETCH_AND_RELEASE(
                            &base[___STILL_DIRTY],
                            ~___CAST(___WORD, ___STILL_FLAG_DIRTY | ___STILL_FLAG_ALL_CARDS_DIRTY));
                        }
                      base = ___CAST(___WORD*, base[___STILL_LINK]);
                    }
                }
            }
#endif
          ___WORD_STORE_RELEASE(&vm->mem.still_dirty_any_, 0);
        }
      ___WORD_STORE_RELEASE(&vm->mem.still_hints_overflow_any_, 0);
    }
  else
    {
      ___WORD_STORE_RELEASE(&vm->mem.still_dirty_any_, 0);
      ___WORD_STORE_RELEASE(&vm->mem.still_hints_overflow_any_, 0);
    }

  for (p = 0; p < np; p++)
    {
      ___processor_state ps = ___PSTATE_FROM_PROCESSOR_ID(p, vm);
      ps->mem.wb_last_card_lo_ = 0;
      ps->mem.wb_young_lo_ = 0;
      ps->mem.wb_young_span_ = 0;
      ps->mem.satb_seen_epoch_ = 0;
      ps->mem.still_hints_.count = 0;
      ps->mem.still_hints_.overflow = 0;
      ___gc_card_reset_epoch(&ps->mem.card_hints_, g->epoch + 1, 0, 0, 0);
    }

  /* Recompute live mature still word total in O(np). */
  {
    ___SIZE_TS mstill = 0;
    for (p = 0; p < np; p++)
      mstill += ___PSTATE_FROM_PROCESSOR_ID(p, vm)->mem.words_still_objs_mature_;
    vm->mem.mature_still_words_ = mstill;
  }

  /* 2. Finalize section ages and mature word counts. */
  if (g->is_minor)
    {
      /* O(Y + W) Minor GC finalizer: preserve existing mature prefix [head..old_mature_tail]
       * untouched, update only modified promo_tails and newly promoted young sections, and
       * skip rebuild_mature_snapshot() in O(1) whenever no new mature section was added. */
      int i, new_mat_count = 0, active_young_count = 0;
      ___msection *new_mat_head = 0, *new_mat_tail = 0;
      ___msection *act_head = 0, *act_tail = 0;
      ___msection *free_head = 0, *free_tail = 0;
      ___msection *cur;

      lxr_drc_ensure_capacity(vm, ms->nb_sections);

      /* 1a. Close all worker-chained Immix sub-holes recorded during in-section
       * multi-hole refill strictly after BARRIER() drained all chunk stealers. */
      {
        int wi, hi;
        for (wi = 0; wi < g->worker_count; wi++)
          {
            ___collector_worker *w = &___COLLECTORS(vm)[wi];
            for (hi = 0; hi < w->closed_holes_count_; hi++)
              {
                ___gc_closed_hole *ch = &w->closed_holes_[hi];
                if (ch->sec != 0)
                  close_recycled_immix_hole_stw(vm, ch->sec, ch->lo, ch->cur, ch->hi, 0);
              }
            w->closed_holes_count_ = 0;
            if (w->immix_multihole_refills_ > 0)
              {
                vm->mem.immix_multihole_refills_ += ___CAST(___F64, w->immix_multihole_refills_);
                w->immix_multihole_refills_ = 0;
              }
            if (w->immix_overflow_preserved_ > 0)
              {
                vm->mem.immix_overflow_preserved_ += ___CAST(___F64, w->immix_overflow_preserved_);
                w->immix_overflow_preserved_ = 0;
              }
          }
      }

      /* 1b. Close each worker's terminal promo_tail (Immix hole or tail append). */
      for (i = 0; i < g->promo_tail_count; i++)
        {
          ___msection *s = g->promo_tails[i];
          if (s != 0)
            {
              if (s->gc_is_dest == 3)
                {
                  close_recycled_immix_hole_stw(
                    vm, s, g->promo_tail_starts[i], s->gc_dest_words, g->promo_tail_ends[i], 1);
                  lxr_drc_reclaim_free_lines_idle(vm, s);
                  if (s->major_hole_end <= s->major_hole_start)
                    section_advance_next_immix_hole(s);
                  s->region_age = ___GC_REGION_MATURE;
                }
              else if (s->gc_is_dest == 2)
                {
                  ___SIZE_TS old_mat = s->mature_words;
                  if (s->gc_dest_words > s->mature_words)
                    {
                      ___WORD *hbase = s->base + s->active_offset;
                      ___SIZE_TS pstart = g->promo_tail_starts[i];
                      if (___TESTTYPE(hbase[pstart], ___FORW))
                        {
                          hbase[pstart] = ___MAKE_HD_WORDS(0, ___sU8VECTOR);
                          record_mature_obj_start(s, hbase + pstart);
                        }
                      vm->mem.occupied_words_mature_ += (s->gc_dest_words - s->mature_words);
                    }
                  s->mature_words = s->gc_dest_words;
                  s->scan_end_words = s->mature_words;
                  if (s->mature_words > old_mat)
                    lxr_drc_mark_promoted_span(vm, s, old_mat, s->mature_words);
                  s->region_age = ___GC_REGION_MATURE;
                }
              s->gc_is_dest = 0;
              s->gc_dest_offset = 0;
              s->gc_dest_words = 0;
              s->gc_role = 0;
              s->gc_src_offset = s->active_offset;
            }
        }

      /* 2a. If selective Immix evacuation ran, unlink all evacuated sparse
       * mature sections from [head .. old_mature_tail] into free_head..free_tail
       * before pruning promo_cands_ and splicing new_mat / act / free. */
      int evac_reclaimed = 0;
      if (g->evac_selective && g->old_mature_tail != 0)
        {
          ___msection *s = ms->head;
          ___msection *stop_after = g->old_mature_tail;
          ___msection *new_old_tail = 0;
          while (s != 0)
            {
              ___msection *nxt = s->next;
              int is_last = (s == stop_after);
              if (s->gc_evacuating)
                {
                  if (s->prev != 0) s->prev->next = s->next;
                  else ms->head = s->next;
                  if (s->next != 0) s->next->prev = s->prev;
                  else ms->tail = s->prev;

                  if (vm->mem.nb_msections_mature_ > 0)
                    vm->mem.nb_msections_mature_--;
                  if (vm->mem.occupied_words_mature_ >= s->mature_words)
                    vm->mem.occupied_words_mature_ -= s->mature_words;
                  else
                    vm->mem.occupied_words_mature_ = 0;
                  if (vm->mem.major_evacuate_count_ > 0)
                    vm->mem.major_evacuate_count_--;

                  msection_mark_half_dirty(s, s->active_offset);
                  msection_note_claim_dirty(s, 0);
                  msection_note_claim_dirty(s, ___MSECTION_SIZE >> 1);
                  s->region_age = ___GC_REGION_YOUNG;
                  s->active_offset = 0;
                  s->mature_words = 0;
                  s->scan_end_words = 0;
                  s->gc_src_offset = 0;
                  s->gc_dest_offset = 0;
                  s->gc_dest_words = 0;
                  s->gc_is_dest = 0;
                  s->gc_role = 0;
                  s->gc_evacuating = 0;
                  s->card_dirty_any = 0;
                  s->major_mark_epoch = 0;
                  s->major_snapshot_words = 0;
                  s->major_live_words = 0;
                  s->major_evacuate = 0;
                  s->major_static_gen = 0;
                  s->major_survive_count = 0;
                  s->static_major_dirty = 0;
                  s->major_hole_start = 0;
                  s->major_hole_end = 0;
                  memset(s->major_line_live, 0, sizeof(s->major_line_live));
                  memset(___CAST(void*, section_lxr_drc_bits(s)), 0x55, SECTION_LXR_DRC_BYTES);
                  memset(___CAST(void*, section_card_bits(s)), 0, SECTION_CARD_BYTES);
                  memset(___CAST(void*, section_card_starts(s)), ___GC_CARD_NO_OBJ_START, SECTION_CARD_COUNT);
                  *section_claim_at(s, 0) = (section_claim){0};
                  *section_claim_at(s, ___MSECTION_SIZE >> 1) = (section_claim){0};
                  s->region_generation++;
                  s->prev = 0;
                  s->next = 0;
                  if (free_tail) { free_tail->next = s; s->prev = free_tail; free_tail = s; }
                  else { free_head = free_tail = s; }
                  evac_reclaimed++;
                }
              else
                {
                  new_old_tail = s;
                }
              if (is_last)
                break;
              s = nxt;
            }
          g->old_mature_tail = new_old_tail;
          vm->mem.major_last_reclaimed_sections_ = evac_reclaimed;
        }

      /* Prune full or unlinked sections out of O(W) promo_cands_ cache. */
      {
        int out = 0;
        for (i = 0; i < vm->mem.promo_cand_count_; i++)
          {
            ___msection *s = vm->mem.promo_cands_[i];
            if (s != 0 && s->region_age == ___GC_REGION_MATURE &&
                s->major_static_gen == 0 &&
                section_best_promo_span(s, 1, 0, 0, 0) > 0)
              vm->mem.promo_cands_[out++] = s;
          }
        vm->mem.promo_cand_count_ = out;
      }

      /* Partition ONLY young suffix [young_head .. tail]. */
      cur = g->young_head;
      if (g->old_mature_tail != 0)
        g->old_mature_tail->next = 0;
      else
        ms->head = 0;

      while (cur != 0)
        {
          ___msection *nxt = cur->next;
          cur->prev = 0;
          cur->next = 0;
          if (cur->gc_is_dest == 1 && cur->gc_dest_words > 1)
            {
              cur->region_age = ___GC_REGION_MATURE;
              cur->active_offset = cur->gc_dest_offset;
              cur->gc_src_offset = cur->active_offset;
              cur->mature_words = cur->gc_dest_words;
              cur->scan_end_words = cur->mature_words;
              {
                ___WORD *hbase = cur->base + cur->active_offset;
                if (___TESTTYPE(hbase[0], ___FORW))
                  {
                    hbase[0] = ___MAKE_HD_WORDS(0, ___sU8VECTOR);
                    record_mature_obj_start(cur, hbase);
                  }
              }
              {
                /* Newly promoted mature sections land before mature_tail_, which
                 * Minor GC's O(Y) reclaim_drained_source_pages intentionally skips.
                 * Immediately release the dead opposite half (512 KiB) so promoted
                 * Immix mature sections never strand 2x physical RSS. */
                ___SIZE_TS half = (___MSECTION_SIZE >> 1);
                ___SIZE_TS opp = half - cur->active_offset;
                if (opp != cur->active_offset &&
                    section_claim_at(cur, opp)->stack_state == 0 &&
                    !section_claim_at(cur, opp)->heap_used)
                  {
                    msection_note_claim_dirty(cur, opp);
                    *section_claim_at(cur, opp) = (section_claim){0};
                    if (vm->mem.custom_msection_alloc_ == 0 &&
                        ___GC_FROM_RECLAIM_MIN_SECTIONS >= 0)
                      release_drained_source_half(cur, opp, 0);
                  }
              }
              cur->gc_is_dest = 0;
              cur->gc_dest_offset = 0;
              cur->gc_dest_words = 0;
              cur->gc_role = 0;
              cur->card_dirty_any = 0;
              memset(___CAST(void*, section_card_bits(cur)), 0, SECTION_CARD_BYTES);
              if (___WORD_LOAD_ACQUIRE(&vm->mem.major_phase_) == ___GC_MAJOR_MARKING)
                {
                  cur->major_mark_epoch = vm->mem.major_epoch_;
                  cur->major_snapshot_words = 0;
                  cur->major_live_words = ___CAST(___WORD, cur->mature_words);
                  cur->major_evacuate = 0;
                  cur->major_static_gen = 0;
                  cur->major_survive_count = 0;
                  cur->static_major_dirty = 0;
                  cur->major_hole_start = 0;
                  cur->major_hole_end = 0;
                }
              else
                {
                  cur->major_mark_epoch = 0;
                  cur->major_snapshot_words = 0;
                  cur->major_live_words = 0;
                  cur->major_evacuate = 0;
                  cur->major_static_gen = 0;
                  cur->major_survive_count = 0;
                  cur->static_major_dirty = 0;
                  cur->major_hole_start = 0;
                  cur->major_hole_end = 0;
                }
              memset(cur->major_line_live, 0, sizeof(cur->major_line_live));
              memset(___CAST(void*, section_lxr_drc_bits(cur)), 0x55, SECTION_LXR_DRC_BYTES);
              cur->region_generation++;
              lxr_drc_mark_promoted_span(vm, cur, 0, cur->mature_words);
              new_mat_count++;
              vm->mem.occupied_words_mature_ += cur->mature_words;
              promo_cand_add(vm, cur);
              if (new_mat_tail) { new_mat_tail->next = cur; cur->prev = new_mat_tail; new_mat_tail = cur; }
              else { new_mat_head = new_mat_tail = cur; }
            }
          else if (cur->gc_role == 1 || cur->gc_role == 2)
            {
              cur->region_age = ___GC_REGION_YOUNG;
              cur->active_offset = 0;
              cur->mature_words = 0;
              cur->gc_is_dest = 0;
              cur->gc_dest_offset = 0;
              cur->gc_dest_words = 0;
              cur->gc_role = 0;
              active_young_count++;
              if (act_tail) { act_tail->next = cur; cur->prev = act_tail; act_tail = cur; }
              else { act_head = act_tail = cur; }
            }
          else
            {
              cur->region_age = ___GC_REGION_YOUNG;
              cur->active_offset = 0;
              cur->mature_words = 0;
              cur->gc_is_dest = 0;
              cur->gc_dest_offset = 0;
              cur->gc_dest_words = 0;
              cur->gc_role = 0;
              msection_note_claim_dirty(cur, 0);
              msection_note_claim_dirty(cur, ___MSECTION_SIZE >> 1);
              *section_claim_at(cur, 0) = (section_claim){0};
              *section_claim_at(cur, ___MSECTION_SIZE >> 1) = (section_claim){0};
              if (free_tail) { free_tail->next = cur; cur->prev = free_tail; free_tail = cur; }
              else { free_head = free_tail = cur; }
            }
          cur = nxt;
        }

      /* Splice [old_mature] -> [new_mat] -> [act] -> [free]. */
      ms->tail = g->old_mature_tail;
      if (new_mat_head)
        {
          if (ms->tail) { ms->tail->next = new_mat_head; new_mat_head->prev = ms->tail; ms->tail = new_mat_tail; }
          else { ms->head = new_mat_head; ms->tail = new_mat_tail; }
          vm->mem.mature_tail_ = new_mat_tail;
        }
      else
        vm->mem.mature_tail_ = g->old_mature_tail;

      if (act_head)
        {
          if (ms->tail) { ms->tail->next = act_head; act_head->prev = ms->tail; ms->tail = act_tail; }
          else { ms->head = act_head; ms->tail = act_tail; }
        }
      if (free_head)
        {
          if (ms->tail) { ms->tail->next = free_head; free_head->prev = ms->tail; ms->tail = free_tail; }
          else { ms->head = free_head; ms->tail = free_tail; }
        }

      /* Renumber indices across full list if selective evac unlinked mature sections,
       * otherwise ONLY across the newly spliced suffix O(Y). */
      {
        ___msection *idx_cur = (evac_reclaimed > 0)
          ? ms->head
          : (g->old_mature_tail ? g->old_mature_tail->next : ms->head);
        int idx = (evac_reclaimed > 0)
          ? 0
          : (g->old_mature_tail ? (g->old_mature_tail->index + 1) : 0);
        while (idx_cur != 0)
          {
            idx_cur->index = idx++;
            idx_cur = idx_cur->next;
          }
      }

      vm->mem.nb_msections_mature_ += new_mat_count;
      vm->mem.alloc_msection_ = act_tail ? act_tail : vm->mem.mature_tail_;
      vm->mem.nb_msections_assigned_ = vm->mem.nb_msections_mature_ + active_young_count;
      vm->mem.nb_msections_stacks_ = np;
      vm->mem.minor_gcs_since_major_++;

      lxr_drc_sync_vm_stats(vm);

      /* O(1) skip: when no mature section was added or evacuated, mature_sections_[]
       * and mature_snapshot_epoch_ stay valid and wb_sec_ptr_[] remains hot! */
      if (new_mat_count > 0 || evac_reclaimed > 0)
        rebuild_mature_snapshot(vm);
      return;
    }
  else if (g->segregate_mature)
    {
      ___SIZE_TS mature_words_total = 0;
      int mature_count = 0;
      int active_young_count = 0;
      ___msection *best_tail = 0;
      ___SIZE_TS best_tail_words = ___MSECTION_SIZE;
      ___msection *mat_head = 0, *mat_tail = 0;
      ___msection *act_head = 0, *act_tail = 0;
      ___msection *free_head = 0, *free_tail = 0;

      vm->mem.promo_cand_count_ = 0;
      lxr_drc_ensure_capacity(vm, ms->nb_sections);

      for (sec = ms->head; sec != 0; sec = sec->next)
        {
          /* Major GC with mature segregation */
          if (sec->gc_is_dest == 1 && sec->gc_dest_words > 1)
            {
              sec->region_age = ___GC_REGION_MATURE;
              sec->active_offset = sec->gc_dest_offset;
              sec->gc_src_offset = sec->active_offset;
              sec->mature_words = sec->gc_dest_words;
              sec->scan_end_words = sec->mature_words;
              {
                ___WORD *hbase = sec->base + sec->active_offset;
                if (___TESTTYPE(hbase[0], ___FORW))
                  {
                    hbase[0] = ___MAKE_HD_WORDS(0, ___sU8VECTOR);
                    record_mature_obj_start(sec, hbase);
                  }
              }
              sec->card_dirty_any = 0;
              memset(___CAST(void*, section_card_bits(sec)), 0, SECTION_CARD_BYTES);
            }
          else
            {
              sec->region_age = ___GC_REGION_YOUNG;
              sec->active_offset = 0;
              sec->mature_words = 0;
              sec->scan_end_words = 0;
              sec->card_dirty_any = 0;
              memset(___CAST(void*, section_card_bits(sec)), 0, SECTION_CARD_BYTES);
            }
          sec->gc_is_dest = 0;
          sec->gc_dest_offset = 0;
          sec->gc_dest_words = 0;
          sec->major_mark_epoch = 0;
          sec->major_snapshot_words = 0;
          sec->major_live_words = 0;
          sec->major_evacuate = 0;
          sec->gc_evacuating = 0;
          sec->major_static_gen = 0;
          sec->major_survive_count = 0;
          sec->static_major_dirty = 0;
          sec->major_hole_start = 0;
          sec->major_hole_end = 0;
          memset(sec->major_line_live, 0, sizeof(sec->major_line_live));
          memset(___CAST(void*, section_lxr_drc_bits(sec)), 0x55, SECTION_LXR_DRC_BYTES);

          if (sec->region_age == ___GC_REGION_MATURE)
            {
              lxr_drc_mark_promoted_span(vm, sec, 0, sec->mature_words);
              mature_count++;
              mature_words_total += sec->mature_words;
              promo_cand_add(vm, sec);
              if (sec->mature_words < best_tail_words)
                {
                  best_tail_words = sec->mature_words;
                  best_tail = sec;
                }
            }
        }

      /* Partition doubly-linked list: MATURE (best_tail last) -> ACTIVE YOUNG -> FREE YOUNG. */
      {
        ___msection *cur = ms->head;
        while (cur != 0)
          {
            ___msection *nxt = cur->next;
            int role = cur->gc_role;
            cur->gc_role = 0;
            cur->prev = 0;
            cur->next = 0;
            if (cur->region_age == ___GC_REGION_MATURE)
              {
                if (cur != best_tail)
                  {
                    if (mat_tail) { mat_tail->next = cur; cur->prev = mat_tail; mat_tail = cur; }
                    else { mat_head = mat_tail = cur; }
                  }
              }
            else if (role == 1 || role == 2)
              {
                active_young_count++;
                if (act_tail) { act_tail->next = cur; cur->prev = act_tail; act_tail = cur; }
                else { act_head = act_tail = cur; }
              }
            else
              {
                msection_note_claim_dirty(cur, 0);
                msection_note_claim_dirty(cur, ___MSECTION_SIZE >> 1);
                *section_claim_at(cur, 0) = (section_claim){0};
                *section_claim_at(cur, ___MSECTION_SIZE >> 1) = (section_claim){0};
                if (free_tail) { free_tail->next = cur; cur->prev = free_tail; free_tail = cur; }
                else { free_head = free_tail = cur; }
              }
            cur = nxt;
          }
        if (best_tail != 0)
          {
            if (mat_tail) { mat_tail->next = best_tail; best_tail->prev = mat_tail; mat_tail = best_tail; }
            else { mat_head = mat_tail = best_tail; }
          }

        /* Splice the three chains together */
        ms->head = 0;
        ms->tail = 0;
        if (mat_head) { ms->head = mat_head; ms->tail = mat_tail; }
        if (act_head)
          {
            if (ms->tail) { ms->tail->next = act_head; act_head->prev = ms->tail; ms->tail = act_tail; }
            else { ms->head = act_head; ms->tail = act_tail; }
          }
        if (free_head)
          {
            if (ms->tail) { ms->tail->next = free_head; free_head->prev = ms->tail; ms->tail = free_tail; }
            else { ms->head = free_head; ms->tail = free_tail; }
          }
        {
          int idx = 0;
          for (sec = ms->head; sec != 0; sec = sec->next)
            sec->index = idx++;
        }
      }

      vm->mem.nb_msections_mature_ = mature_count;
      vm->mem.nb_msections_static_ = 0;
      vm->mem.mature_tail_ = mat_tail;
      vm->mem.occupied_words_mature_ = mature_words_total;
      vm->mem.major_evacuate_count_ = 0;
      vm->mem.alloc_msection_ = act_tail ? act_tail : mat_tail;
      vm->mem.nb_msections_assigned_ = mature_count + active_young_count;
      vm->mem.nb_msections_stacks_ = np;

      gc_pacing_sample_mutator(vm);
      gc_update_major_triggers(vm);
    }
  else
    {
      /* Non-segregated Major GC fallback (tight max_heap or probes) */
      vm->mem.promo_cand_count_ = 0;
      for (sec = ms->head; sec != 0; sec = sec->next)
        {
          sec->region_age = ___GC_REGION_YOUNG;
          sec->active_offset = 0;
          sec->mature_words = 0;
          sec->card_dirty_any = 0;
          sec->major_mark_epoch = 0;
          sec->major_static_gen = 0;
          sec->major_survive_count = 0;
          sec->static_major_dirty = 0;
          sec->major_hole_start = 0;
          sec->major_hole_end = 0;
          memset(sec->major_line_live, 0, sizeof(sec->major_line_live));
          memset(___CAST(void*, section_lxr_drc_bits(sec)), 0x55, SECTION_LXR_DRC_BYTES);
        }
      vm->mem.nb_msections_mature_ = 0;
      vm->mem.nb_msections_static_ = 0;
      vm->mem.mature_tail_ = 0;
      vm->mem.occupied_words_mature_ = 0;
      vm->mem.minor_gcs_since_major_ = 0;
      vm->mem.major_trigger_still_words_ =
        (vm->mem.mature_still_words_ * 2 > 4 * ___MSECTION_SIZE)
        ? (vm->mem.mature_still_words_ * 2)
        : (4 * ___MSECTION_SIZE);
      gc_pacing_sample_mutator(vm);
      gc_update_major_triggers(vm);
    }

  rebuild_mature_snapshot(vm);
}

#endif

/*---------------------------------------------------------------------------*/

/*
 * VM-level bounded hint tables for O(dirty), O(post_snapshot), O(weak),
 * O(H) Immix hole claiming, and O(E) evacuation selection/finalization.
 *
 * Every concurrent publisher uses explicit release/acquire atomics so this
 * module is DRF-0 TSan-clean and directly compilable in production-source
 * sanitizer replay harnesses.
 */

/*
 * Atomically mark a mature section dirty (card_dirty_any: 0 -> 1) and record
 * it once in the VM-level dirty-section hint table for O(dirty) Minor GC.
 */
static inline void gc_mark_section_dirty_vmstate
   ___P((___virtual_machine_state ___vms,
         ___msection *sec),
        (___vms,
         sec)
___virtual_machine_state ___vms;
___msection *sec;)
{
  if (___WORD_LOAD_RELAXED(&sec->card_dirty_any) == 0)
    {
      ___BOOL won;
#ifndef ___SINGLE_THREADED_VMS
      won = (___COMPARE_AND_SWAP_WORD(&sec->card_dirty_any, 0, 1) == 0);
#else
      sec->card_dirty_any = 1;
      won = 1;
#endif
      if (won)
        {
          ___WORD idx = ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.dirty_sec_hint_count_, 1);
          if (idx < ___vms->mem.dirty_sec_hint_cap_ && ___vms->mem.dirty_sec_hints_ != 0)
            ___WORD_STORE_RELEASE(
              ___CAST(___VOLATILE ___WORD*, &___vms->mem.dirty_sec_hints_[idx]),
              ___CAST(___WORD, sec));
          else
            ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_overflow_, 1);
        }
    }
}


/*
 * Record a newly promoted post-snapshot mature section for O(post_snapshot)
 * STW Remark scanning. Called only at STW coordinator seal time.
 */
static inline void gc_record_post_snap_sec_vmstate
   ___P((___virtual_machine_state ___vms,
         ___msection *sec),
        (___vms,
         sec)
___virtual_machine_state ___vms;
___msection *sec;)
{
  if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_) != ___GC_MAJOR_IDLE &&
      sec->major_mark_epoch != ___vms->mem.major_epoch_)
    {
      ___GC_SEC_FLAGS_CLEAR(sec, ___GC_SEC_POST_SNAP_SCANNED);
      ___WORD idx = ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.post_snap_sec_hint_count_, 1);
      if (idx < ___GC_POST_SNAP_HINT_CAP)
        ___WORD_STORE_RELEASE(
          ___CAST(___VOLATILE ___WORD*, &___vms->mem.post_snap_sec_hints_[idx]),
          ___CAST(___WORD, sec));
      else
        ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_overflow_, 1);
    }
}


/*
 * Flag a section as containing a weak GC hash table and record it once in the
 * VM-level weak_sec_hints_[] table for O(weak) Remark clearing & async checks.
 */
static inline void gc_mark_section_has_weak_vmstate
   ___P((___virtual_machine_state ___vms,
         ___msection *sec),
        (___vms,
         sec)
___virtual_machine_state ___vms;
___msection *sec;)
{
  ___GC_SEC_FLAGS_SET(sec, ___GC_SEC_HAS_WEAK);
  if (___U8_LOAD_ACQUIRE(&sec->weak_hinted) == 0 &&
      ___gc_u8_test_and_set_acq_rel (&sec->weak_hinted))
    {
      ___WORD idx;
      idx = ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.weak_sec_hint_count_, 1);
      if (idx < ___GC_WEAK_SEC_HINT_CAP)
        ___WORD_STORE_RELEASE(
          ___CAST(___VOLATILE ___WORD*, &___vms->mem.weak_sec_hints_[idx]),
          ___CAST(___WORD, sec));
      else
        ___WORD_STORE_RELEASE(&___vms->mem.weak_sec_hint_overflow_, 1);
    }
}


/*
 * Compact weak_sec_hints_[] at STW boundaries, evicting sections that are no
 * longer mature or no longer carry ___GC_SEC_HAS_WEAK.
 */
static inline void gc_compact_weak_sec_hints_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___WORD cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.weak_sec_hint_count_);
  if (___WORD_LOAD_ACQUIRE(&___vms->mem.weak_sec_hint_overflow_) == 0 &&
      cnt <= ___GC_WEAK_SEC_HINT_CAP)
    {
      ___WORD out = 0;
      ___WORD k;
      for (k = 0; k < cnt; k++)
        {
          ___msection *sec = ___CAST(___msection*,
            ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___vms->mem.weak_sec_hints_[k])));
          if (sec != 0 && sec->gc_gen == 1 && (___GC_SEC_FLAGS_LOAD(sec) & ___GC_SEC_HAS_WEAK) != 0)
            ___WORD_STORE_RELEASE(
              ___CAST(___VOLATILE ___WORD*, &___vms->mem.weak_sec_hints_[out++]),
              ___CAST(___WORD, sec));
          else if (sec != 0)
            ___U8_STORE_RELEASE(&sec->weak_hinted, 0);
        }
      ___WORD_STORE_RELEASE(&___vms->mem.weak_sec_hint_count_, out);
    }
}


/*
 * Record a mature section with >= 1 available Immix hole once in the VM-level
 * hole_sec_hints_[] table for O(H) / O(1)-empty hole claiming under ALLOC_MEM_LOCK.
 * Safe for concurrent lock-free publication from major_sweep_nm workers:
 * slot pointers are initialized to 0 on reset and published with store-release.
 */
static inline void gc_record_hole_sec_vmstate
   ___P((___virtual_machine_state ___vms,
         ___msection *sec),
        (___vms,
         sec)
___virtual_machine_state ___vms;
___msection *sec;)
{
  if (___U8_LOAD_ACQUIRE(&sec->hole_hinted) == 0 &&
      ___gc_u8_test_and_set_acq_rel (&sec->hole_hinted))
    {
      ___WORD idx;
      idx = ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.hole_sec_hint_count_, 1);
      if (idx < ___GC_HOLE_SEC_HINT_CAP)
        ___WORD_STORE_RELEASE(
          ___CAST(___VOLATILE ___WORD*, &___vms->mem.hole_sec_hints_[idx]),
          ___CAST(___WORD, sec));
      else
        ___WORD_STORE_RELEASE(&___vms->mem.hole_sec_hint_overflow_, 1);
    }
}


/*
 * Reset hole_sec_hints_[] at STW / IM boundaries.
 */
static inline void gc_reset_hole_sec_hints_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___WORD cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.hole_sec_hint_count_);
  ___WORD k;
  if (cnt > ___GC_HOLE_SEC_HINT_CAP)
    cnt = ___GC_HOLE_SEC_HINT_CAP;
  for (k = 0; k < cnt; k++)
    {
      ___msection *sec = ___CAST(___msection*,
        ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___vms->mem.hole_sec_hints_[k])));
      if (sec != 0)
        ___U8_STORE_RELEASE(&sec->hole_hinted, 0);
      ___WORD_STORE_RELEASE(
        ___CAST(___VOLATILE ___WORD*, &___vms->mem.hole_sec_hints_[k]), 0);
    }
  ___WORD_STORE_RELEASE(&___vms->mem.hole_sec_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.hole_sec_hint_overflow_, 0);
}


/*
 * Compact hole_sec_hints_[] at STW boundaries, evicting sections that are no
 * longer mature or currently carry zero holes (preventing dangling pointers
 * before heap contraction). When hole_sec_hint_overflow_ != 0 (e.g. > 64 hole
 * sections), rebuild from the mature prefix and clear overflow whenever the
 * remaining hole-bearing sections now fit inside ___GC_HOLE_SEC_HINT_CAP.
 */
static inline void gc_compact_hole_sec_hints_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___WORD cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.hole_sec_hint_count_);
  if (___WORD_LOAD_ACQUIRE(&___vms->mem.hole_sec_hint_overflow_) == 0 &&
      cnt <= ___GC_HOLE_SEC_HINT_CAP)
    {
      ___WORD out = 0;
      ___WORD k;
      for (k = 0; k < cnt; k++)
        {
          ___msection *sec = ___CAST(___msection*,
            ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___vms->mem.hole_sec_hints_[k])));
          if (sec != 0 && sec->gc_gen == 1 && sec->immix_hole_lines > 0)
            ___WORD_STORE_RELEASE(
              ___CAST(___VOLATILE ___WORD*, &___vms->mem.hole_sec_hints_[out++]),
              ___CAST(___WORD, sec));
          else if (sec != 0)
            ___U8_STORE_RELEASE(&sec->hole_hinted, 0);
        }
      for (k = out; k < cnt; k++)
        ___WORD_STORE_RELEASE(
          ___CAST(___VOLATILE ___WORD*, &___vms->mem.hole_sec_hints_[k]), 0);
      ___WORD_STORE_RELEASE(&___vms->mem.hole_sec_hint_count_, out);
    }
  else if (___vms->mem.the_msections_ != 0)
    {
      ___WORD out = 0;
      ___BOOL still_ovf = 0;
      ___WORD k;
      ___msection *sec = ___vms->mem.the_msections_->head;
      int rem = ___vms->mem.nb_msections_mature_;
      while (rem > 0 && sec != 0)
        {
          if (sec->gc_gen == 1 && sec->immix_hole_lines > 0)
            {
              ___U8_STORE_RELEASE(&sec->hole_hinted, 1);
              if (out < ___GC_HOLE_SEC_HINT_CAP)
                ___WORD_STORE_RELEASE(
                  ___CAST(___VOLATILE ___WORD*, &___vms->mem.hole_sec_hints_[out]),
                  ___CAST(___WORD, sec));
              else
                still_ovf = 1;
              out++;
            }
          else
            ___U8_STORE_RELEASE(&sec->hole_hinted, 0);
          sec = sec->next;
          rem--;
        }
      for (k = (out < ___GC_HOLE_SEC_HINT_CAP) ? out : ___GC_HOLE_SEC_HINT_CAP;
           k < ___GC_HOLE_SEC_HINT_CAP; k++)
        ___WORD_STORE_RELEASE(
          ___CAST(___VOLATILE ___WORD*, &___vms->mem.hole_sec_hints_[k]), 0);
      ___WORD_STORE_RELEASE(&___vms->mem.hole_sec_hint_count_,
                            still_ovf ? ___GC_HOLE_SEC_HINT_CAP : out);
      ___WORD_STORE_RELEASE(&___vms->mem.hole_sec_hint_overflow_, still_ovf ? 1 : 0);
    }
}


/*
 * Record a mature section queued for evacuation (gc_role == 2) once in the
 * VM-level evac_cand_hints_[] table so Minor GC evacuation selection runs in
 * O(1) when idle and O(E) when active instead of scanning all M mature sections.
 */
static inline void gc_record_evac_cand_vmstate
   ___P((___virtual_machine_state ___vms,
         ___msection *sec),
        (___vms,
         sec)
___virtual_machine_state ___vms;
___msection *sec;)
{
  if (___U8_LOAD_ACQUIRE(&sec->evac_hinted) == 0 &&
      ___gc_u8_test_and_set_acq_rel (&sec->evac_hinted))
    {
      ___WORD idx;
      idx = ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.evac_cand_hint_count_, 1);
      if (idx < ___GC_EVAC_CAND_HINT_CAP)
        ___WORD_STORE_RELEASE(
          ___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_cand_hints_[idx]),
          ___CAST(___WORD, sec));
      else
        ___WORD_STORE_RELEASE(&___vms->mem.evac_cand_hint_overflow_, 1);
    }
}


/*
 * Reset evac_cand_hints_[] at STW / IM / FULL GC boundaries.
 */
static inline void gc_reset_evac_cand_hints_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___WORD cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_cand_hint_count_);
  ___WORD k;
  if (cnt > ___GC_EVAC_CAND_HINT_CAP)
    cnt = ___GC_EVAC_CAND_HINT_CAP;
  for (k = 0; k < cnt; k++)
    {
      ___msection *sec = ___CAST(___msection*,
        ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_cand_hints_[k])));
      if (sec != 0)
        ___U8_STORE_RELEASE(&sec->evac_hinted, 0);
      ___WORD_STORE_RELEASE(
        ___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_cand_hints_[k]), 0);
    }
  ___WORD_STORE_RELEASE(&___vms->mem.evac_cand_hint_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.evac_cand_hint_overflow_, 0);
}


/*
 * Compact evac_cand_hints_[] at STW boundaries, evicting sections that are no
 * longer mature or no longer queued for evacuation (gc_role == 2).
 */
static inline void gc_compact_evac_cand_hints_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___WORD cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_cand_hint_count_);
  if (___WORD_LOAD_ACQUIRE(&___vms->mem.evac_cand_hint_overflow_) == 0 &&
      cnt <= ___GC_EVAC_CAND_HINT_CAP)
    {
      ___WORD out = 0;
      ___WORD k;
      for (k = 0; k < cnt; k++)
        {
          ___msection *sec = ___CAST(___msection*,
            ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_cand_hints_[k])));
          if (sec != 0 && sec->gc_gen == 1 && ___U8_LOAD_ACQUIRE(&sec->gc_role) == 2)
            ___WORD_STORE_RELEASE(
              ___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_cand_hints_[out++]),
              ___CAST(___WORD, sec));
          else if (sec != 0)
            ___U8_STORE_RELEASE(&sec->evac_hinted, 0);
        }
      for (k = out; k < cnt; k++)
        ___WORD_STORE_RELEASE(
          ___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_cand_hints_[k]), 0);
      ___WORD_STORE_RELEASE(&___vms->mem.evac_cand_hint_count_, out);
    }
}


/*
 * Lock-free DRF-0 recording of a mature section that holds (or may hold) a
 * pointer into the active two-cycle EVAC_TRACKED sparse cohort. Uses atomic
 * CAS on sec->evac_inbound_hinted so concurrent marker threads and mutators
 * deduplicate cleanly and set evac_inbound_overflow_ on table saturation.
 */
static inline void gc_record_evac_inbound_vmstate
   ___P((___virtual_machine_state ___vms,
         ___msection *sec),
        (___vms,
         sec)
___virtual_machine_state ___vms;
___msection *sec;)
{
  if (sec == 0 || sec->gc_gen != 1)
    return;
  if (___WORD_LOAD_ACQUIRE(&sec->evac_inbound_hinted) == 0 &&
      ___WORD_CAS_ACQ_REL(&sec->evac_inbound_hinted, 0, 1))
    {
      ___WORD idx = ___WORD_FETCH_ADD_ACQ_REL(&___vms->mem.evac_inbound_count_, 1);
      if (idx < ___GC_EVAC_CAND_HINT_CAP)
        ___WORD_STORE_RELEASE(
          ___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_inbound_hints_[idx]),
          ___CAST(___WORD, sec));
      else
        ___WORD_STORE_RELEASE(&___vms->mem.evac_inbound_overflow_, 1);
    }
}


/*
 * Reset the active two-cycle EVAC_TRACKED cohort and inbound RemSet at STW
 * boundaries (after MINOR_EVAC consumption, Full GC, or major abort).
 */
static inline void gc_reset_evac_tracked_vmstate_ex
   ___P((___virtual_machine_state ___vms,
         ___BOOL is_stw),
        (___vms,
         is_stw)
___virtual_machine_state ___vms;
___BOOL is_stw;)
{
  int tk;
  ___WORD cnt;
  ___WORD k;

  for (tk = 0; tk < ___vms->mem.evac_tracked_count_; tk++)
    {
      ___msection *s = ___vms->mem.evac_tracked_secs_[tk];
      if (s != 0)
        ___U8_STORE_RELEASE(&s->evac_tracked, 0);
      ___vms->mem.evac_tracked_secs_[tk] = 0;
    }
  ___vms->mem.evac_tracked_count_ = 0;
  ___vms->mem.evac_use_inbound_remset_ = 0;

  cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_inbound_count_);
  if (cnt > ___GC_EVAC_CAND_HINT_CAP)
    cnt = ___GC_EVAC_CAND_HINT_CAP;
  for (k = 0; k < cnt; k++)
    {
      ___msection *sec = ___CAST(___msection*,
        ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_inbound_hints_[k])));
      if (sec != 0)
        ___WORD_STORE_RELEASE(&sec->evac_inbound_hinted, 0);
      ___WORD_STORE_RELEASE(
        ___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_inbound_hints_[k]), 0);
    }
  ___WORD_STORE_RELEASE(&___vms->mem.evac_inbound_count_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.evac_inbound_overflow_, 0);
  ___WORD_STORE_RELEASE(&___vms->mem.evac_inbound_still_dirty_, 0);
  {
    ___WORD was_armed = ___GC_ATOMIC_LOAD_RELAXED(&___vms->mem.evac_tracked_state_);
    ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.evac_tracked_state_, 0);
    if (is_stw && was_armed != 0)
      {
        int ep;
        int enp = (___vms->processor_count > 0) ? ___vms->processor_count : 1;
        for (ep = 0; ep < enp; ep++)
          ___GC_SYNC_WB_FLAGS (___PSTATE_FROM_PROCESSOR_ID(ep, ___vms));
      }
  }
}

static inline void gc_reset_evac_tracked_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  gc_reset_evac_tracked_vmstate_ex (___vms, 1);
}


/*
 * Arm a bounded two-cycle EVAC_TRACKED cohort from evac_cand_hints_[] at the
 * start of Concurrent Major Mark. When `is_stw == 0` (Zero-STW async IM_SYNC1),
 * never mutate sibling processors' thread-private `wb_*` caches; each processor
 * clears its own `wb_card_cache_[]` and calls `___GC_SYNC_WB_FLAGS(___ps)` on
 * its own thread during the IM_SYNC1 handshake.
 */
static inline void gc_arm_evac_tracked_cohort_vmstate_ex
   ___P((___virtual_machine_state ___vms,
         ___BOOL is_stw),
        (___vms,
         is_stw)
___virtual_machine_state ___vms;
___BOOL is_stw;)
{
  ___WORD hint_cnt;
  ___WORD hk;
  int armed = 0;

  gc_reset_evac_tracked_vmstate_ex (___vms, is_stw);

  if (___vms->mem.custom_msection_alloc_ != 0 ||
      ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_cand_hint_overflow_) != 0)
    return;

  hint_cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_cand_hint_count_);
  if (hint_cnt <= 0 || hint_cnt > ___GC_EVAC_CAND_HINT_CAP)
    return;

  for (hk = 0; hk < hint_cnt && armed < ___GC_EVAC_TRACKED_CAP; hk++)
    {
      ___msection *s = ___CAST(___msection*,
        ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_cand_hints_[hk])));
      if (s != 0 && s->gc_gen == 1 && ___U8_LOAD_ACQUIRE(&s->gc_role) == 2 &&
          ___U8_LOAD_ACQUIRE(&s->evac_tracked) == 0)
        {
          ___U8_STORE_RELEASE(&s->evac_tracked, 1);
          ___vms->mem.evac_tracked_secs_[armed++] = s;
        }
    }

  if (armed > 0)
    {
      ___vms->mem.evac_tracked_count_ = armed;
      ___GC_ATOMIC_STORE_RELEASE(&___vms->mem.evac_tracked_state_, 1);
      if (is_stw)
        {
          int ep;
          int enp = (___vms->processor_count > 0) ? ___vms->processor_count : 1;
          for (ep = 0; ep < enp; ep++)
            {
              unsigned int ci;
              ___processor_state eps = ___PSTATE_FROM_PROCESSOR_ID(ep, ___vms);
              for (ci = 0; ci < ___GC_WB_CARD_CACHE_SIZE; ci++)
                eps->mem.wb_card_cache_[ci] = 0;
              ___GC_SYNC_WB_FLAGS (eps);
            }
        }
    }
}

static inline void gc_arm_evac_tracked_cohort_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  gc_arm_evac_tracked_cohort_vmstate_ex (___vms, 1);
}


/*
 * Compact evac_tracked_secs_[] and evac_inbound_hints_[] before msection
 * contraction so unlinked sections are never dereferenced after munmap.
 */
static inline void gc_compact_evac_tracked_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int tk;
  int tout = 0;
  ___WORD cnt;

  if (___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.evac_tracked_state_) == 0)
    return;

  for (tk = 0; tk < ___vms->mem.evac_tracked_count_; tk++)
    {
      ___msection *s = ___vms->mem.evac_tracked_secs_[tk];
      if (s != 0 && s->gc_gen == 1 && ___U8_LOAD_ACQUIRE(&s->evac_tracked) != 0)
        ___vms->mem.evac_tracked_secs_[tout++] = s;
      else if (s != 0)
        ___U8_STORE_RELEASE(&s->evac_tracked, 0);
    }
  for (tk = tout; tk < ___vms->mem.evac_tracked_count_; tk++)
    ___vms->mem.evac_tracked_secs_[tk] = 0;
  ___vms->mem.evac_tracked_count_ = tout;

  if (tout == 0)
    {
      gc_reset_evac_tracked_vmstate (___vms);
      return;
    }

  cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.evac_inbound_count_);
  if (___WORD_LOAD_ACQUIRE(&___vms->mem.evac_inbound_overflow_) == 0 &&
      cnt <= ___GC_EVAC_CAND_HINT_CAP)
    {
      ___WORD out = 0;
      ___WORD k;
      for (k = 0; k < cnt; k++)
        {
          ___msection *sec = ___CAST(___msection*,
            ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_inbound_hints_[k])));
          if (sec != 0 && sec->gc_gen == 1)
            ___WORD_STORE_RELEASE(
              ___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_inbound_hints_[out++]),
              ___CAST(___WORD, sec));
          else if (sec != 0)
            ___WORD_STORE_RELEASE(&sec->evac_inbound_hinted, 0);
        }
      for (k = out; k < cnt; k++)
        ___WORD_STORE_RELEASE(
          ___CAST(___VOLATILE ___WORD*, &___vms->mem.evac_inbound_hints_[k]), 0);
      ___WORD_STORE_RELEASE(&___vms->mem.evac_inbound_count_, out);
    }
}


/*
 * Compact post_snap_sec_hints_[] at STW boundaries, evicting sections that are
 * no longer mature (`gc_gen != 1`) after dead-section unlinking or contraction.
 */
static inline void gc_compact_post_snap_sec_hints_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___WORD cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.post_snap_sec_hint_count_);
  if (___WORD_LOAD_ACQUIRE(&___vms->mem.post_snap_sec_hint_overflow_) == 0 &&
      cnt <= ___GC_POST_SNAP_HINT_CAP)
    {
      ___WORD out = 0;
      ___WORD k;
      for (k = 0; k < cnt; k++)
        {
          ___msection *sec = ___CAST(___msection*,
            ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___vms->mem.post_snap_sec_hints_[k])));
          if (sec != 0 && sec->gc_gen == 1)
            ___WORD_STORE_RELEASE(
              ___CAST(___VOLATILE ___WORD*, &___vms->mem.post_snap_sec_hints_[out++]),
              ___CAST(___WORD, sec));
        }
      ___WORD_STORE_RELEASE(&___vms->mem.post_snap_sec_hint_count_, out);
    }
}


/*
 * Grow dirty_sec_hints_[] and dirty_sec_scan_[] dynamically at STW resize_heap
 * (coordinator-only, zero concurrent writers) so 10M-100M+ node heaps never
 * overflow the 256-slot inline fast path into O(M) linked-list scanning.
 */
static inline void gc_ensure_dirty_sec_hint_cap_vmstate
   ___P((___virtual_machine_state ___vms,
         int min_secs),
        (___vms,
         min_secs)
___virtual_machine_state ___vms;
int min_secs;)
{
  ___WORD cur_cap = ___vms->mem.dirty_sec_hint_cap_;
  ___WORD target_cap;
  ___msection **new_hints;
  ___msection **new_scan;

  if (min_secs <= 0 || ___CAST(___WORD, min_secs) <= cur_cap)
    return;

  target_cap = (cur_cap > ___GC_DIRTY_SEC_HINT_CAP) ? cur_cap : ___GC_DIRTY_SEC_HINT_CAP;
  while (target_cap < ___CAST(___WORD, min_secs))
    target_cap <<= 1;

  new_hints = ___CAST(___msection**,
                      ___ALLOC_MEM(___CAST(size_t, target_cap) * sizeof (___msection*)));
  if (new_hints == 0)
    return;
  new_scan = ___CAST(___msection**,
                     ___ALLOC_MEM(___CAST(size_t, target_cap) * sizeof (___msection*)));
  if (new_scan == 0)
    {
      ___FREE_MEM(new_hints);
      return;
    }

  {
    ___WORD cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.dirty_sec_hint_count_);
    if (___WORD_LOAD_ACQUIRE(&___vms->mem.dirty_sec_hint_overflow_) == 0 &&
        cnt >= 0 && cnt <= cur_cap && ___vms->mem.dirty_sec_hints_ != 0)
      {
        if (cnt > 0)
          memcpy (new_hints, ___vms->mem.dirty_sec_hints_, ___CAST(size_t, cnt) * sizeof (___msection*));
      }
    else
      ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_overflow_, 1);
  }

  if (___vms->mem.dirty_sec_hints_ != 0 &&
      ___vms->mem.dirty_sec_hints_ != ___vms->mem.dirty_sec_hints_inline_)
    ___FREE_MEM(___vms->mem.dirty_sec_hints_);
  if (___vms->mem.dirty_sec_scan_ != 0 &&
      ___vms->mem.dirty_sec_scan_ != ___vms->mem.dirty_sec_scan_inline_)
    ___FREE_MEM(___vms->mem.dirty_sec_scan_);

  ___vms->mem.dirty_sec_hints_ = new_hints;
  ___vms->mem.dirty_sec_scan_ = new_scan;
  ___vms->mem.dirty_sec_hint_cap_ = target_cap;
}


/*
 * Compact dirty_sec_hints_[] at STW boundaries, evicting sections that are no
 * longer valid mature or survivor card-bearing sections.
 */
static inline void gc_compact_dirty_sec_hints_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___WORD cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.dirty_sec_hint_count_);
  if (___WORD_LOAD_ACQUIRE(&___vms->mem.dirty_sec_hint_overflow_) == 0 &&
      cnt <= ___vms->mem.dirty_sec_hint_cap_ &&
      ___vms->mem.dirty_sec_hints_ != 0)
    {
      ___WORD out = 0;
      ___WORD k;
      for (k = 0; k < cnt; k++)
        {
          ___msection *sec = ___CAST(___msection*,
            ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___vms->mem.dirty_sec_hints_[k])));
          if (sec != 0 &&
              (sec->gc_gen == 1 || (sec->gc_gen == 2 && ___U8_LOAD_ACQUIRE(&sec->gc_role) == 7)))
            ___WORD_STORE_RELEASE(
              ___CAST(___VOLATILE ___WORD*, &___vms->mem.dirty_sec_hints_[out++]),
              ___CAST(___WORD, sec));
          else if (sec != 0)
            {
              ___U8_STORE_RELAXED(&sec->card_bytes_clean, 0);
              ___WORD_STORE_RELEASE(&sec->card_dirty_any, 0);
            }
        }
      ___WORD_STORE_RELEASE(&___vms->mem.dirty_sec_hint_count_, out);
    }
}


/*
 * Unconditional STW Hint-Table Coherence Barrier:
 * Evicts any unlinked/recycled section (`gc_gen != 1`) from all six mature
 * side-index hint tables on every resize/finalization boundary.
 */
static inline void gc_compact_all_mature_hint_tables_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  gc_compact_hole_sec_hints_vmstate (___vms);
  gc_compact_evac_cand_hints_vmstate (___vms);
  gc_compact_evac_tracked_vmstate (___vms);
  gc_compact_weak_sec_hints_vmstate (___vms);
  gc_compact_post_snap_sec_hints_vmstate (___vms);
  gc_compact_dirty_sec_hints_vmstate (___vms);
}


/*
 * Record a global-variable slot retaining a Beltway Survivor (___MOVABLE0)
 * reference during Minor GC so the next Minor GC rescans it in O(retained).
 */
static inline void gc_record_retained_glo_slot
   ___P((___processor_state ___ps,
         ___WORD *slot_ptr),
        (___ps,
         slot_ptr)
___processor_state ___ps;
___WORD *slot_ptr;)
{
  unsigned int n;
  unsigned int k;

  if (___ps->mem.glo_retained_overflow_ != 0u)
    return;
  n = ___ps->mem.glo_retained_count_;
  for (k = 0u; k < n; k++)
    if (___ps->mem.glo_retained_[k] == slot_ptr)
      return;
  if (n < ___GC_GLO_HINT_CAPACITY)
    {
      ___ps->mem.glo_retained_[n] = slot_ptr;
      ___ps->mem.glo_retained_count_ = n + 1u;
    }
  else
    {
      ___ps->mem.glo_retained_overflow_ = 1u;
    }
}


/*
 * Migrate pending still & global-variable hints from an outgoing processor
 * during VM shrink so zero dirty edges are lost across processor-count changes.
 */
static inline void gc_transfer_hints_on_shrink
   ___P((___processor_state dst_ps,
         ___processor_state src_ps),
        (dst_ps,
         src_ps)
___processor_state dst_ps;
___processor_state src_ps;)
{
  if (___gc_u32_load_acquire (&src_ps->mem.gc_still_hints_.overflow) != 0)
    ___gc_u32_store_release (&dst_ps->mem.gc_still_hints_.overflow, 1u);
  else if (src_ps->mem.gc_still_hints_.count > 0 &&
           ___gc_u32_load_acquire (&dst_ps->mem.gc_still_hints_.overflow) == 0)
    {
      unsigned int i;
      for (i = 0; i < src_ps->mem.gc_still_hints_.count; i++)
        if (dst_ps->mem.gc_still_hints_.count < ___GC_STILL_HINT_CAPACITY)
          dst_ps->mem.gc_still_hints_.entries[dst_ps->mem.gc_still_hints_.count++] =
            src_ps->mem.gc_still_hints_.entries[i];
        else
          {
            ___gc_u32_store_release (&dst_ps->mem.gc_still_hints_.overflow, 1u);
            break;
          }
    }

  if (___gc_u32_load_acquire (&src_ps->mem.gc_glo_hints_.overflow) != 0u)
    ___gc_u32_store_release (&dst_ps->mem.gc_glo_hints_.overflow, 1u);
  else
    {
      unsigned int scnt = ___gc_u32_load_acquire (&src_ps->mem.gc_glo_hints_.count);
      if (scnt > 0u && ___gc_u32_load_acquire (&dst_ps->mem.gc_glo_hints_.overflow) == 0u)
        {
          unsigned int i;
          unsigned int dcnt = ___gc_u32_load_acquire (&dst_ps->mem.gc_glo_hints_.count);
          for (i = 0u; i < scnt; i++)
            if (dcnt < ___GC_GLO_HINT_CAPACITY)
              dst_ps->mem.gc_glo_hints_.entries[dcnt++] =
                src_ps->mem.gc_glo_hints_.entries[i];
            else
              {
                ___gc_u32_store_release (&dst_ps->mem.gc_glo_hints_.overflow, 1u);
                break;
              }
          ___gc_u32_store_release (&dst_ps->mem.gc_glo_hints_.count, dcnt);
        }
    }
  src_ps->mem.gc_still_hints_.count = 0u;
  ___gc_u32_store_release (&src_ps->mem.gc_still_hints_.overflow, 0u);
  src_ps->mem.still_retained_count_ = 0u;
  ___U8_STORE_RELEASE(&src_ps->mem.still_retained_overflow_, 0u);
  src_ps->mem.wb_last_glo_slot_ = 0;
  ___gc_u32_store_release (&src_ps->mem.gc_glo_hints_.count, 0u);
  ___gc_u32_store_release (&src_ps->mem.gc_glo_hints_.overflow, 0u);
  src_ps->mem.glo_retained_count_ = 0u;
  src_ps->mem.glo_retained_overflow_ = 0u;
}

/*---------------------------------------------------------------------------*/

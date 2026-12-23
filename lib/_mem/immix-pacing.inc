/*---------------------------------------------------------------------------*/

/*
 * Immix major mark-bit helpers, adaptive nursery/major trigger pacing, and
 * O(1) evacuation/fromspace address predicates.
 */

#define ___GC_IMMIX_MIN_HOLE_WORDS 512


/* Per-word major mark bit helpers for mature sections. */

static inline ___BOOL gc_major_mark_bit_test
   ___P((___msection *sec,
         ___SIZE_TS word_off),
        (sec,
         word_off)
___msection *sec;
___SIZE_TS word_off;)
{
  ___WORD *bits = section_major_mark_bits (sec);
  ___SIZE_TS widx = word_off / ___WORD_WIDTH;
  ___WORD mask = ___CAST(___WORD, 1) << (word_off % ___WORD_WIDTH);
  return (___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &bits[widx])) & mask) != 0;
}


static inline ___BOOL gc_major_mark_bit_set_atomic
   ___P((___msection *sec,
         ___SIZE_TS word_off),
        (sec,
         word_off)
___msection *sec;
___SIZE_TS word_off;)
{
  ___WORD *bits = section_major_mark_bits (sec);
  ___SIZE_TS widx = word_off / ___WORD_WIDTH;
  ___WORD mask = ___CAST(___WORD, 1) << (word_off % ___WORD_WIDTH);
  ___VOLATILE ___WORD *wp = ___CAST(___VOLATILE ___WORD*, &bits[widx]);

  if ((___WORD_LOAD_RELAXED(wp) & mask) != 0)
    return 0;

  return (___WORD_FETCH_OR_RELEASE(wp, mask) & mask) == 0;
}


static inline ___BOOL gc_major_mark_bit_set_single
   ___P((___msection *sec,
         ___SIZE_TS word_off),
        (sec,
         word_off)
___msection *sec;
___SIZE_TS word_off;)
{
  ___WORD *bits = section_major_mark_bits (sec);
  ___SIZE_TS widx = word_off / ___WORD_WIDTH;
  ___WORD mask = ___CAST(___WORD, 1) << (word_off % ___WORD_WIDTH);
  ___WORD cur = bits[widx];

  if ((cur & mask) != 0)
    return 0;

  bits[widx] = cur | mask;
  return 1;
}


___HIDDEN void gc_major_mark_bits_clear
   ___P((___msection *sec),
        (sec)
___msection *sec;)
{
  memset (section_major_mark_bits (sec),
          0,
          ___msection_major_mark_bytes(___MSECTION_SIZE));
}


/*
 * Single-point section lifecycle reset primitives:
 * Every section unlinked, recycled, quarantined, or re-claimed MUST go through
 * these helpers so no transient scan/hint/card state (e.g. minor_scan_dirty,
 * card_dirty_any, card_bytes_clean, hole/evac/weak hint flags) can ever leak
 * across generation or role transitions.
 */
___HIDDEN void gc_msection_reset_ephemeral_metadata
   ___P((___msection *s),
        (s)
___msection *s;)
{
  s->mature_words = 0;
  s->minor_scan_words = 0;
  s->minor_scan_dirty = 0;
  s->major_snapshot_words = 0;
  s->major_hole_start = 0;
  s->major_hole_end = 0;
  s->major_hole_count = 0;
  s->major_sweep_state = 0;
  s->surv_age = 0;
  s->weak_hinted = 0;
  ___U8_STORE_RELEASE(&s->hole_hinted, 0);
  ___U8_STORE_RELEASE(&s->evac_hinted, 0);
  ___U8_STORE_RELEASE(&s->evac_tracked, 0);
  ___WORD_STORE_RELEASE(&s->evac_inbound_hinted, 0);
  s->card_bytes_clean = 0;
  ___WORD_STORE_RELEASE(&s->card_dirty_any, 0);
}


___HIDDEN void gc_msection_reset_to_virgin_young
   ___P((___msection *s,
         ___BOOL reset_cards_now),
        (s,
         reset_cards_now)
___msection *s;
___BOOL reset_cards_now;)
{
  gc_msection_reset_ephemeral_metadata (s);
  s->gc_gen = 0;
  ___U8_STORE_RELEASE(&s->gc_role, 0);
  ___U8_STORE_RELEASE(&s->gc_full_span, 0);
  s->gc_flags = ___GC_SEC_VIRGIN_EMPTY;
  s->active_offset = 0;
  if (s->major_mark_bits_clean == 0)
    {
      gc_major_mark_bits_clear (s);
      s->major_mark_bits_clean = 1;
    }
  if (reset_cards_now)
    {
      gc_section_reset_cards (s);
      gc_section_reset_card_starts (s);
    }
}


/*
 * Hardware-parameterized sub-linear generational nursery cap (MemBalancer):
 *   - Cache-resident heaps (`mature_sections < l2_secs`): `l2_secs`.
 *   - Larger heaps (`mature_sections >= l2_secs`): `2 * l2_secs * isqrt(mature_sections)`,
 *     bounded by `soft_cap_secs`. Keeps medium heaps (`M ~ 10..20`) above 1x
 *     live-ratio nursery width while preserving sub-linear `O(sqrt(M))` bounds
 *     on large server heaps with zero hardcoded section floors or caps.
 */
___HIDDEN int gc_gen_nursery_cap_sections
   ___P((int mature_sections,
         int l2_secs,
         int soft_cap_secs),
        (mature_sections,
         l2_secs,
         soft_cap_secs)
int mature_sections;
int l2_secs;
int soft_cap_secs;)
{
  int unit = (l2_secs > 0) ? l2_secs : 1;
  int cap;
  if (mature_sections < unit)
    cap = unit;
  else
    {
      cap = (unit << 1) * ___CAST(int, gc_isqrt_u32 (___CAST(uint32_t, mature_sections)));
      if (cap < unit)
        cap = unit;
    }
  if (soft_cap_secs > 0 && cap > soft_cap_secs)
    cap = soft_cap_secs;
  return cap;
}


/*
 * Closed-loop high-survival nursery cap (White ISMM'13 / MemBalancer OOPSLA'22):
 *   - streak == 0 (infant mortality): returns exact sub-linear MemBalancer cap.
 *   - streak >= 1 (>=50% promotion ramp) with mature >= l2_secs: widens the
 *     nursery upper cap strictly to 1x mature (2x total heap matching 50% live
 *     ratio) bounded by hardware `soft_cap_secs`, eliminating 3x overshoot cliffs.
 */
___HIDDEN int gc_high_survival_nursery_cap_sections
   ___P((int mature_sections,
         int l2_secs,
         int soft_cap_secs,
         unsigned int high_survival_streak),
        (mature_sections,
         l2_secs,
         soft_cap_secs,
         high_survival_streak)
int mature_sections;
int l2_secs;
int soft_cap_secs;
unsigned int high_survival_streak;)
{
  int unit = (l2_secs > 0) ? l2_secs : 1;
  int base = gc_gen_nursery_cap_sections (mature_sections, unit, soft_cap_secs);
  int stride;

  if (high_survival_streak == 0u || mature_sections < unit)
    return base;

  stride = mature_sections;
  if (stride < base)
    stride = base;
  if (soft_cap_secs > 0 && stride > soft_cap_secs)
    stride = soft_cap_secs;
  return stride;
}


/*
 * Hardware-parameterized adaptive major GC trigger threshold (in mature sections):
 *   - Uses the exact live-ratio formula `(mature_sections * 100) / eff_pct`
 *     with `eff_pct in [50, 80]`.
 *   - Floors at `satb_floor = 2 * l2_secs` so concurrent SATB is never armed
 *     on tiny cache-resident heaps.
 *   - Under `max_heap > 0`, preempts the cap by `runway` sections before OOM.
 */
___HIDDEN int gc_adaptive_major_trigger_sections
   ___P((int mature_sections,
         int l2_secs,
         int eff_pct,
         int cap_sections,
         int runway,
         int min_floor),
        (mature_sections,
         l2_secs,
         eff_pct,
         cap_sections,
         runway,
         min_floor)
int mature_sections;
int l2_secs;
int eff_pct;
int cap_sections;
int runway;
int min_floor;)
{
  int unit = (l2_secs > 0) ? l2_secs : 1;
  int satb_floor = unit << 1;
  int trigger;
  if (min_floor > satb_floor)
    satb_floor = min_floor;
  if (eff_pct < 50) eff_pct = 50;
  if (eff_pct > 80) eff_pct = 80;

  trigger = (mature_sections * 100) / eff_pct;
  if (trigger < satb_floor)
    trigger = satb_floor;

  if (cap_sections > 0)
    {
      int min_cap = 2;
      int capped = (cap_sections > runway) ? (cap_sections - runway) : min_cap;
      if (capped < min_cap)
        capped = min_cap;
      if (trigger > capped)
        trigger = capped;
    }

  return trigger;
}


/*
 * Compute and store the adaptive mature-section major trigger threshold on VM.
 */
___HIDDEN void gc_update_major_trigger_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___SIZE_TS live_words =
    ___vms->mem.occupied_words_movable_ + ___vms->mem.occupied_words_still_;
  int eff_pct = gc_adaptive_live_percent
    (___GSTATE->mem.live_percent_explicit,
     ___GSTATE->setup_params.live_percent,
     live_words,
     gc_os_phys_memory_bytes (),
     gc_os_cpu_count (),
     ___GSTATE->setup_params.max_heap);
  int cap_sec = 0;
  int l2_secs = (___vms->mem.l2_sections_ > 0) ? ___vms->mem.l2_sections_ : 1;
  int runway = ___vms->processor_count + l2_secs;

  if (___GSTATE->setup_params.max_heap > 0)
    {
      ___SIZE_TS max_w = ___GSTATE->setup_params.max_heap >> ___LWS;
      ___SIZE_TS still_w = ___vms->mem.occupied_words_still_;
      cap_sec = (max_w > still_w)
                ? ___CAST(int, (max_w - still_w) / ___MSECTION_SIZE)
                : 0;
    }

  {
    int live_mature_sec = ___vms->mem.nb_msections_mature_;
    if (live_mature_sec > 0)
      {
        ___SIZE_TS sec_w =
          gc_policy_allow_full_span_mature (
            ___GSTATE->setup_params.max_heap,
            ___vms->mem.custom_msection_alloc_ != 0,
            cap_sec,
            ___vms->processor_count)
          ? ___MSECTION_SIZE
          : (___MSECTION_SIZE >> 1);
        ___SIZE_TS est =
          (___vms->mem.occupied_words_mature_movable_ + sec_w - 1) / sec_w;
        if (est < 1)
          est = 1;
        if (___CAST(int, est) < live_mature_sec)
          live_mature_sec = ___CAST(int, est);
      }

    /* On np > 1 SMP VMs, each parallel promotion worker holds a private mature
     * promotion section (up to 2*np across active + recycled buffers). Account
     * for those per-core promotion buffers so parallel Minor GC never trips a
     * back-to-back Major SATB storm when live mature occupancy is small. */
    {
      int np = ___vms->processor_count;
      int par_promo_floor = (np > 1) ? ((np << 1) + l2_secs) : 0;
      ___vms->mem.major_trigger_mature_sections_ =
        gc_adaptive_major_trigger_sections (live_mature_sec,
                                            l2_secs,
                                            eff_pct,
                                            cap_sec,
                                            runway,
                                            par_promo_floor);
    }
  }
}


/* O(1) check whether an object header resides in an evacuating mature section. */
static inline ___BOOL gc_addr_in_evac_section
   ___P((___virtual_machine_state ___vms,
         ___WORD *hdr_ptr),
        (___vms,
         hdr_ptr)
___virtual_machine_state ___vms;
___WORD *hdr_ptr;)
{
  ___msection *sec =
    (___vms->mem.custom_msection_alloc_ == 0)
    ? ___CAST(___msection*, ___CAST(___UWORD, hdr_ptr) & ~___GC_MSECTION_ALIGN_MASK)
    : gc_radix_lookup_msection (___vms, hdr_ptr);
  return (sec != 0 && ___U8_LOAD_ACQUIRE(&sec->gc_role) == 5);
}


/* True iff `hdr_ptr` resides in Fromspace during ___GC_MODE_FULL (FULL_COMPACT):
 *   - Quarantined full-span from-space (gc_role == 8): 100% Fromspace (return 1).
 *   - Freshly allocated full-span to-space (gc_role == 1 && gc_full_span != 0):
 *     100% Tospace (return 0).
 *   - Half-span section: inactive half is Fromspace, active half is Tospace. */
static inline ___BOOL gc_addr_is_full_fromspace
   ___P((___virtual_machine_state ___vms,
         ___WORD *hdr_ptr),
        (___vms,
         hdr_ptr)
___virtual_machine_state ___vms;
___WORD *hdr_ptr;)
{
  ___msection *sec =
    (___vms->mem.custom_msection_alloc_ == 0)
    ? ___CAST(___msection*, ___CAST(___UWORD, hdr_ptr) & ~___GC_MSECTION_ALIGN_MASK)
    : gc_radix_lookup_msection (___vms, hdr_ptr);
  if (sec == 0)
    return 0;
  if (___U8_LOAD_ACQUIRE(&sec->gc_role) == 8)
    return 1;
  if (___U8_LOAD_ACQUIRE(&sec->gc_role) == 1 && ___U8_LOAD_ACQUIRE(&sec->gc_full_span) != 0)
    return 0;
  {
    ___WORD *half_base = sec->base + sec->active_offset;
    ___WORD *half_end = half_base + (___MSECTION_SIZE >> 1);
    return (hdr_ptr < half_base || hdr_ptr >= half_end);
  }
}


/* L1D-cached O(1) Fromspace predicate for ___GC_MODE_FULL (FULL_COMPACT):
 * avoids L1D/L2 Cache Set-0 conflict misses across 1 MiB self-aligned msections
 * by caching 2-bit section geometry in per-processor gc_m0_loc_cache_[]:
 *   0 = full-span tospace (never fromspace)
 *   1 = quarantined full-span fromspace (always fromspace)
 *   2 = half-span active_offset == 0 (fromspace iff hdr_ptr >= base + M/2)
 *   3 = half-span active_offset != 0 (fromspace iff hdr_ptr <  base + M/2) */
static inline ___BOOL gc_addr_is_full_fromspace_cached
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
  if (___EXPECT_FALSE(___vms->mem.custom_msection_alloc_ != 0))
    return gc_addr_is_full_fromspace (___vms, hdr_ptr);
  {
    ___UWORD hdr_u = ___CAST(___UWORD, hdr_ptr);
    ___UWORD sec_u = hdr_u & ~___GC_MSECTION_ALIGN_MASK;
    ___UWORD epoch =
      ___CAST(___UWORD, ___WORD_LOAD_ACQUIRE(&___vms->mem.surv_claim_epoch_));
    unsigned int idx;
    ___UWORD ent;
    unsigned int kind;

    if (___EXPECT_FALSE(___ps->mem.gc_m0_cache_epoch_ != epoch))
      {
        memset (___ps->mem.gc_m0_loc_cache_, 0, sizeof (___ps->mem.gc_m0_loc_cache_));
        ___ps->mem.gc_m0_cache_epoch_ = epoch;
      }

    idx = ___CAST(unsigned int,
                  ((sec_u >> (___LWS + 17)) ^ (sec_u >> (___LWS + 24))) &
                  (___GC_MSECTION_ALIGN_MASK ? (___GC_M0_LOC_CACHE_SIZE - 1) : 0));
    ent = ___ps->mem.gc_m0_loc_cache_[idx];
    if (___EXPECT_TRUE((ent & ~___CAST(___UWORD, 3)) == sec_u))
      {
        kind = ___CAST(unsigned int, ent & 3u);
      }
    else
      {
        ___msection *sec = ___CAST(___msection*, sec_u);
        unsigned char r = ___U8_LOAD_ACQUIRE(&sec->gc_role);
        if (r == 8)
          kind = 1u;
        else if (r == 1 && ___U8_LOAD_ACQUIRE(&sec->gc_full_span) != 0)
          kind = 0u;
        else if (sec->active_offset == 0)
          kind = 2u;
        else
          kind = 3u;
        ___ps->mem.gc_m0_loc_cache_[idx] = sec_u | ___CAST(___UWORD, kind);
      }

    if (kind <= 1u)
      return ___CAST(___BOOL, kind);
    {
      ___WORD *mid = ___CAST(___msection*, sec_u)->base + (___MSECTION_SIZE >> 1);
      return (kind == 2u) ? (hdr_ptr >= mid) : (hdr_ptr < mid);
    }
  }
}

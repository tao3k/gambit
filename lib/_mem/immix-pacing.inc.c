/*---------------------------------------------------------------------------*/

/*
 * Immix major mark-bit helpers, adaptive nursery/major trigger pacing, and
 * O(1) evacuation/fromspace address predicates.
 */

#define ___GC_IMMIX_MIN_HOLE_WORDS (___GC_IMMIX_MIN_HOLE_LINES * ___GC_CARD_WORDS)

static inline ___U8 gc_card_promo_dirty_mask
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  return ___vms->mem.minor_card_parity_
         ? ___CAST(___U8, ___GC_CARD_PROMO_ODD)
         : ___CAST(___U8, ___GC_CARD_PROMO_EVEN);
}

static inline ___U8 gc_card_prescan_dirty_mask
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  return ___vms->mem.minor_card_parity_
         ? ___CAST(___U8, ___GC_CARD_MUTATOR_DIRTY | ___GC_CARD_PROMO_EVEN)
         : ___CAST(___U8, ___GC_CARD_MUTATOR_DIRTY | ___GC_CARD_PROMO_ODD);
}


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
 * Record exact live object span `[off .. off + obj_words - 1]` into both
 * `sec->major_marked_words` and the 2,048-bit `sec->immix_line_bits[32]`
 * occupancy bitmap immediately when the header mark bit transitions `0 -> 1`.
 */
static inline void gc_major_mark_record_live_span
   ___P((___msection *sec,
         ___SIZE_TS off,
         ___WORD head,
         ___BOOL is_single),
        (sec,
         off,
         head,
         is_single)
___msection *sec;
___SIZE_TS off;
___WORD head;
___BOOL is_single;)
{
  ___SIZE_TS snap_limit = sec->major_snapshot_words;
  ___SIZE_TS obj_words;
  ___SIZE_TS end_off;
  unsigned int l0;
  unsigned int l1;
  unsigned int w0;
  unsigned int w1;

  if (off >= snap_limit)
    return;
  obj_words = 1 + ___HD_WORDS(head);
  if (obj_words > snap_limit - off)
    obj_words = snap_limit - off;
  end_off = off + obj_words - 1;
  l0 = ___CAST(unsigned int, off >> ___GC_CARD_SHIFT_WORDS);
  l1 = ___CAST(unsigned int, end_off >> ___GC_CARD_SHIFT_WORDS);
  if (l1 >= ___GC_MSECTION_CARDS)
    l1 = ___GC_MSECTION_CARDS - 1u;
  w0 = l0 >> 6;
  w1 = l1 >> 6;

  if (is_single)
    {
      ___GC_ATOMIC_STORE_RELAXED(
        &sec->major_marked_words,
        ___GC_ATOMIC_LOAD_RELAXED(&sec->major_marked_words) + ___CAST(___WORD, obj_words));
      if (___EXPECT_TRUE(w0 == w1))
        {
          ___U64 m = ((~___CAST(___U64, 0)) >> (63u - (l1 - l0))) << (l0 & 63u);
          ___gc_atomic_u64_store_relaxed (
            &sec->immix_line_bits[w0],
            ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w0]) | m);
        }
      else
        {
          unsigned int w;
          ___gc_atomic_u64_store_relaxed (
            &sec->immix_line_bits[w0],
            ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w0]) |
            ((~___CAST(___U64, 0)) << (l0 & 63u)));
          for (w = w0 + 1u; w < w1; w++)
            ___gc_atomic_u64_store_relaxed (&sec->immix_line_bits[w], ~___CAST(___U64, 0));
          ___gc_atomic_u64_store_relaxed (
            &sec->immix_line_bits[w1],
            ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w1]) |
            ((~___CAST(___U64, 0)) >> (63u - (l1 & 63u))));
        }
    }
  else
    {
      (void)___GC_ATOMIC_FETCH_ADD_ACQ_REL(&sec->major_marked_words, ___CAST(___WORD, obj_words));
      if (___EXPECT_TRUE(w0 == w1))
        {
          ___U64 m = ((~___CAST(___U64, 0)) >> (63u - (l1 - l0))) << (l0 & 63u);
          if ((___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w0]) & m) != m)
            ___gc_atomic_u64_fetch_or_release (&sec->immix_line_bits[w0], m);
        }
      else
        {
          unsigned int w;
          ___U64 m0 = (~___CAST(___U64, 0)) << (l0 & 63u);
          ___U64 m1 = (~___CAST(___U64, 0)) >> (63u - (l1 & 63u));
          if ((___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w0]) & m0) != m0)
            ___gc_atomic_u64_fetch_or_release (&sec->immix_line_bits[w0], m0);
          for (w = w0 + 1u; w < w1; w++)
            if (___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w]) != ~___CAST(___U64, 0))
              ___gc_atomic_u64_fetch_or_release (&sec->immix_line_bits[w], ~___CAST(___U64, 0));
          if ((___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w1]) & m1) != m1)
            ___gc_atomic_u64_fetch_or_release (&sec->immix_line_bits[w1], m1);
        }
    }
}


/*
 * Targeted mark-bitmap clear guided by the 32-word `mark_lines` summary:
 *   - Dense all-ones 64-line chunks use vectorized 512-byte `memset`.
 *   - Sparse chunks zero ONLY marked 64-word lines via `ctz64`.
 */
___HIDDEN void gc_major_mark_bits_clear_from_lines
   ___P((___msection *sec,
         const ___U64 *mark_lines),
        (sec,
         mark_lines)
___msection *sec;
const ___U64 *mark_lines;)
{
#if ___WORD_WIDTH == ___GC_CARD_WORDS
  ___WORD *bits = section_major_mark_bits (sec);
  unsigned int max_lines =
    ___CAST(unsigned int, ___msection_major_mark_words(___MSECTION_SIZE));
  unsigned int w;
  for (w = 0; w < ___GC_IMMIX_LINE_WORDS; w++)
    {
      ___U64 m = mark_lines[w];
      unsigned int base_l = w << 6;
      if (m == 0 || base_l >= max_lines)
        continue;
      if (m == ~___CAST(___U64, 0) && base_l + 64u <= max_lines)
        {
          memset (&bits[base_l], 0, 64u * sizeof (___WORD));
        }
      else
        {
          while (m != 0)
            {
              unsigned int l = base_l + ___gc_ctz64 (m);
              if (l < max_lines)
                bits[l] = 0;
              m &= (m - 1u);
            }
        }
    }
#else
  (void)mark_lines;
  gc_major_mark_bits_clear (sec);
#endif
}


/*
 * Mark relative line range `[l0, l1)` available as recyclable Immix holes in
 * `sec->immix_line_bits[]`, zeroing any stale `card_bytes` across `[l0, l1)`
 * and maintaining exact `immix_hole_lines == popcount(immix_line_bits)`.
 */
___HIDDEN void gc_immix_line_mark_avail_range
   ___P((___msection *sec,
         ___WORD *half_base,
         unsigned int l0,
         unsigned int l1),
        (sec,
         half_base,
         l0,
         l1)
___msection *sec;
___WORD *half_base;
unsigned int l0;
unsigned int l1;)
{
  unsigned int cidx_base;
  unsigned int w0;
  unsigned int w1;
  unsigned int added = 0u;

  if (l1 <= l0 || (l1 - l0) < ___GC_IMMIX_MIN_HOLE_LINES)
    return;
  if (l1 > ___GC_MSECTION_CARDS)
    l1 = ___GC_MSECTION_CARDS;

  cidx_base = ___CAST(unsigned int,
    (___CAST(___UWORD, half_base) & ___GC_MSECTION_ALIGN_MASK)
    >> (___GC_CARD_SHIFT_WORDS + ___LWS));
  if (cidx_base + l1 <= ___GC_MSECTION_CARDS)
    memset (___CAST(void*, sec->card_bytes + cidx_base + l0), 0, ___CAST(size_t, l1 - l0));

  w0 = l0 >> 6;
  w1 = (l1 - 1u) >> 6;
  if (w0 == w1)
    {
      ___U64 m = ((~___CAST(___U64, 0)) >> (63u - ((l1 - 1u) - l0))) << (l0 & 63u);
      ___U64 prev = ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w0]);
      ___U64 next = prev | m;
      ___gc_atomic_u64_store_relaxed (&sec->immix_line_bits[w0], next);
      added += ___gc_popcount64 (next ^ prev);
    }
  else
    {
      unsigned int w;
      ___U64 m0 = (~___CAST(___U64, 0)) << (l0 & 63u);
      ___U64 m1 = (~___CAST(___U64, 0)) >> (63u - ((l1 - 1u) & 63u));
      ___U64 prev0 = ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w0]);
      ___U64 next0 = prev0 | m0;
      ___gc_atomic_u64_store_relaxed (&sec->immix_line_bits[w0], next0);
      added += ___gc_popcount64 (next0 ^ prev0);
      for (w = w0 + 1u; w < w1; w++)
        {
          ___U64 prevw = ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w]);
          ___gc_atomic_u64_store_relaxed (&sec->immix_line_bits[w], ~___CAST(___U64, 0));
          added += ___gc_popcount64 (~prevw);
        }
      {
        ___U64 prev1 = ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w1]);
        ___U64 next1 = prev1 | m1;
        ___gc_atomic_u64_store_relaxed (&sec->immix_line_bits[w1], next1);
        added += ___gc_popcount64 (next1 ^ prev1);
      }
    }

  {
    unsigned short prev_hl = ___gc_u16_load_relaxed (&sec->immix_hole_lines);
    ___gc_u16_store_relaxed (&sec->immix_hole_lines, ___CAST(unsigned short, prev_hl + added));
  }
  if (l0 < sec->immix_line_cursor)
    sec->immix_line_cursor = ___CAST(unsigned short, l0);
}


/* Consume relative line range `[l0, l1)` from `sec->immix_line_bits[]`. */
___HIDDEN void gc_immix_line_consume_range
   ___P((___msection *sec,
         unsigned int l0,
         unsigned int l1),
        (sec,
         l0,
         l1)
___msection *sec;
unsigned int l0;
unsigned int l1;)
{
  unsigned int w0;
  unsigned int w1;
  unsigned int removed = 0u;

  if (l1 <= l0)
    return;
  if (l1 > ___GC_MSECTION_CARDS)
    l1 = ___GC_MSECTION_CARDS;

  w0 = l0 >> 6;
  w1 = (l1 - 1u) >> 6;
  if (w0 == w1)
    {
      ___U64 m = ((~___CAST(___U64, 0)) >> (63u - ((l1 - 1u) - l0))) << (l0 & 63u);
      ___U64 prev = ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w0]);
      ___U64 next = prev & ~m;
      ___gc_atomic_u64_store_relaxed (&sec->immix_line_bits[w0], next);
      removed += ___gc_popcount64 (prev ^ next);
    }
  else
    {
      unsigned int w;
      ___U64 m0 = (~___CAST(___U64, 0)) << (l0 & 63u);
      ___U64 m1 = (~___CAST(___U64, 0)) >> (63u - ((l1 - 1u) & 63u));
      ___U64 prev0 = ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w0]);
      ___U64 next0 = prev0 & ~m0;
      ___gc_atomic_u64_store_relaxed (&sec->immix_line_bits[w0], next0);
      removed += ___gc_popcount64 (prev0 ^ next0);
      for (w = w0 + 1u; w < w1; w++)
        {
          ___U64 prevw = ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w]);
          ___gc_atomic_u64_store_relaxed (&sec->immix_line_bits[w], 0);
          removed += ___gc_popcount64 (prevw);
        }
      {
        ___U64 prev1 = ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w1]);
        ___U64 next1 = prev1 & ~m1;
        ___gc_atomic_u64_store_relaxed (&sec->immix_line_bits[w1], next1);
        removed += ___gc_popcount64 (prev1 ^ next1);
      }
    }

  {
    unsigned short prev_hl = ___gc_u16_load_relaxed (&sec->immix_hole_lines);
    ___gc_u16_store_relaxed (&sec->immix_hole_lines,
                             (prev_hl >= removed) ? ___CAST(unsigned short, prev_hl - removed) : 0u);
  }
}


/* Find lowest `1`-bit in `mark_lines` in `[start_line .. max_line]`, or `max_line + 1`. */
static inline unsigned int gc_immix_find_next_marked_line
   ___P((const ___U64 *mark_lines,
         unsigned int start_line,
         unsigned int max_line),
        (mark_lines,
         start_line,
         max_line)
const ___U64 *mark_lines;
unsigned int start_line;
unsigned int max_line;)
{
  unsigned int w;
  unsigned int w_max;
  ___U64 m;

  if (start_line > max_line || start_line >= ___GC_MSECTION_CARDS)
    return max_line + 1u;

  w = start_line >> 6;
  w_max = max_line >> 6;
  if (w_max >= ___GC_IMMIX_LINE_WORDS)
    w_max = ___GC_IMMIX_LINE_WORDS - 1u;

  m = mark_lines[w] & ((~___CAST(___U64, 0)) << (start_line & 63u));
  for (;;)
    {
      if (m != 0)
        {
          unsigned int hit = (w << 6) + ___gc_ctz64 (m);
          return (hit <= max_line) ? hit : (max_line + 1u);
        }
      if (w >= w_max)
        return max_line + 1u;
      w++;
      m = mark_lines[w];
    }
}


/*
 * Find the next contiguous available hole line run `[out_l0, out_l1)` in
 * `sec->immix_line_bits[]` starting at `start_cursor` with `(out_l1 - out_l0) >= min_lines`.
 * Also updates `*first_avail_out` to the lowest `1`-bit seen `>= start_cursor` so
 * `immix_line_cursor` never skips past smaller remaining holes when a large object probes.
 */
___HIDDEN ___BOOL gc_immix_find_avail_hole_run
   ___P((___msection *sec,
         unsigned int start_cursor,
         unsigned int min_lines,
         unsigned int *out_l0,
         unsigned int *out_l1,
         unsigned int *first_avail_out),
        (sec,
         start_cursor,
         min_lines,
         out_l0,
         out_l1,
         first_avail_out)
___msection *sec;
unsigned int start_cursor;
unsigned int min_lines;
unsigned int *out_l0;
unsigned int *out_l1;
unsigned int *first_avail_out;)
{
  unsigned int cap_lines =
    ___CAST(unsigned int, gc_section_cap_words (sec) >> ___GC_CARD_SHIFT_WORDS);
  unsigned int cur = start_cursor;
  ___BOOL saw_first = 0;

  while (cur < cap_lines)
    {
      unsigned int w = cur >> 6;
      ___U64 m;
      unsigned int r0;
      unsigned int r1;

      if (w >= ___GC_IMMIX_LINE_WORDS)
        break;
      m = ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w]) &
          ((~___CAST(___U64, 0)) << (cur & 63u));
      while (m == 0)
        {
          w++;
          if (w >= ___GC_IMMIX_LINE_WORDS || (w << 6) >= cap_lines)
            {
              if (!saw_first && first_avail_out != 0)
                *first_avail_out = cap_lines;
              return 0;
            }
          m = ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[w]);
        }

      r0 = (w << 6) + ___gc_ctz64 (m);
      if (r0 >= cap_lines)
        break;
      if (!saw_first)
        {
          saw_first = 1;
          if (first_avail_out != 0)
            *first_avail_out = r0;
        }

      /* Measure contiguous 1-bit run starting at r0 using word-at-a-time ~word ctz! */
      r1 = r0;
      for (;;)
        {
          unsigned int rw = r1 >> 6;
          unsigned int rb = r1 & 63u;
          ___U64 ones_shifted;
          if (rw >= ___GC_IMMIX_LINE_WORDS)
            break;
          ones_shifted = ___gc_atomic_u64_load_relaxed (&sec->immix_line_bits[rw]) >> rb;
          if (~ones_shifted == 0 && rb == 0u)
            {
              r1 += 64u;
            }
          else
            {
              ___U64 inv = ~ones_shifted;
              unsigned int run_in_w = (inv != 0) ? ___gc_ctz64 (inv) : (64u - rb);
              if (run_in_w > 64u - rb)
                run_in_w = 64u - rb;
              r1 += run_in_w;
              if (run_in_w < 64u - rb)
                break;
            }
          if (r1 >= cap_lines)
            break;
        }
      if (r1 > cap_lines)
        r1 = cap_lines;

      if (r1 > r0 && (r1 - r0) >= min_lines)
        {
          *out_l0 = r0;
          *out_l1 = r1;
          return 1;
        }
      cur = r1 + 1u;
    }

  if (!saw_first && first_avail_out != 0)
    *first_avail_out = cap_lines;
  return 0;
}


/*
 * Return exact total recyclable Immix hole words currently available across
 * `gc_role == 1` mature sections (O(H) over `hole_sec_hints_[]`, falling back
 * to O(M) only on hint overflow).
 */
___HIDDEN ___SIZE_TS gc_immix_available_hole_words_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  ___WORD phase = ___GC_ATOMIC_LOAD_ACQUIRE(&___vms->mem.major_phase_);
  ___SIZE_TS total_lines = 0;

  if (___vms->mem.the_msections_ == 0 ||
      ___vms->mem.nb_msections_mature_ <= 0 ||
      (phase != ___GC_MAJOR_IDLE &&
       phase != ___GC_MAJOR_CONCURRENT_MARK &&
       phase != ___GC_MAJOR_CONCURRENT_SWEEP))
    return 0;

  if (___WORD_LOAD_ACQUIRE(&___vms->mem.hole_sec_hint_overflow_) == 0)
    {
      ___WORD cnt = ___WORD_LOAD_ACQUIRE(&___vms->mem.hole_sec_hint_count_);
      ___WORD k;
      if (cnt <= ___GC_HOLE_SEC_HINT_CAP)
        {
          for (k = 0; k < cnt; k++)
            {
              ___msection *s = ___CAST(___msection*,
                ___WORD_LOAD_ACQUIRE(
                  ___CAST(___VOLATILE ___WORD*, &___vms->mem.hole_sec_hints_[k])));
              unsigned short hl = (s != 0) ? ___gc_u16_load_relaxed (&s->immix_hole_lines) : 0u;
              if (s != 0 && ___U8_LOAD_RELAXED(&s->gc_gen) == 1 &&
                  ___U8_LOAD_ACQUIRE(&s->gc_role) == 1 && hl > 0u)
                {
                  ___BOOL post_snap = (phase == ___GC_MAJOR_IDLE) ? 1 :
                    (___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &s->major_mark_epoch)) !=
                       ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &___vms->mem.major_epoch_)) &&
                     ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &s->major_snapshot_words)) == 0);
                  if (phase == ___GC_MAJOR_IDLE ||
                      (phase == ___GC_MAJOR_CONCURRENT_MARK && post_snap) ||
                      (phase == ___GC_MAJOR_CONCURRENT_SWEEP &&
                       (post_snap || ___U8_LOAD_ACQUIRE(&s->major_sweep_state) == 2)))
                    total_lines += hl;
                }
            }
          return total_lines << ___GC_CARD_SHIFT_WORDS;
        }
    }

  {
    ___msection *s = ___vms->mem.the_msections_->head;
    int rem = ___vms->mem.nb_msections_mature_;
    while (rem > 0 && s != 0)
      {
        unsigned short hl = ___gc_u16_load_relaxed (&s->immix_hole_lines);
        if (___U8_LOAD_RELAXED(&s->gc_gen) == 1 && ___U8_LOAD_ACQUIRE(&s->gc_role) == 1 &&
            hl > 0u)
          {
            ___BOOL post_snap = (phase == ___GC_MAJOR_IDLE) ? 1 :
              (___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &s->major_mark_epoch)) !=
                 ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &___vms->mem.major_epoch_)) &&
               ___WORD_LOAD_RELAXED(___CAST(___VOLATILE ___WORD*, &s->major_snapshot_words)) == 0);
            if (phase == ___GC_MAJOR_IDLE ||
                (phase == ___GC_MAJOR_CONCURRENT_MARK && post_snap) ||
                (phase == ___GC_MAJOR_CONCURRENT_SWEEP &&
                 (post_snap || ___U8_LOAD_ACQUIRE(&s->major_sweep_state) == 2)))
              total_lines += hl;
          }
        s = s->next;
        rem--;
      }
  }
  return total_lines << ___GC_CARD_SHIFT_WORDS;
}


static inline int gc_immix_effective_mature_sections_vmstate
   ___P((___virtual_machine_state ___vms),
        (___vms)
___virtual_machine_state ___vms;)
{
  int mat = ___vms->mem.nb_msections_mature_;
  ___SIZE_TS hw;
  int hole_secs;
  if (mat <= 1)
    return mat;
  hw = gc_immix_available_hole_words_vmstate (___vms);
  hole_secs = ___CAST(int, hw / ___MSECTION_SIZE);
  return (mat > hole_secs + 1) ? (mat - hole_secs) : 1;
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
  s->mature_obj_words = 0;
  s->minor_scan_words = 0;
  s->minor_scan_dirty = 0;
  s->major_snapshot_words = 0;
  gc_immix_reset_section_holes (s);
  ___U8_STORE_RELAXED(&s->immix_has_shrunk, 0);
  s->immix_swept_valid = 0;
  ___U8_STORE_RELEASE(&s->major_sweep_state, 0);
  s->surv_age = 0;
  ___U8_STORE_RELEASE(&s->weak_hinted, 0);
  ___U8_STORE_RELEASE(&s->hole_hinted, 0);
  ___U8_STORE_RELEASE(&s->evac_hinted, 0);
  ___U8_STORE_RELEASE(&s->evac_tracked, 0);
  ___WORD_STORE_RELEASE(&s->evac_inbound_hinted, 0);
  ___U8_STORE_RELAXED(&s->card_bytes_clean, 0);
  ___gc_atomic_u64_store_release (&s->card_dirty_chunks, 0);
  s->minor_scan_chunks = 0;
  ___WORD_STORE_RELEASE(&s->card_dirty_any, 0);
}


/*
 * 8192-bit (1 KiB) L1-resident Young/Survivor/YoungStill/Evac Bloom filter
 * for Minor, Full-Immix prefix, and Minor-Evac marking.
 * Every young from-space msection, stack msection, Survivor msection (both
 * from-space and in-place/to-space), evacuated mature msection (gc_role == 5),
 * and young still object's 1 MiB region (`hdr_a >> (___LWS + 17)`) is inserted
 * before parallel marking so pinned mature, permanent, and mature-still pointers
 * are rejected in ~3 CPU cycles without dereferencing `body[-1]` from DRAM.
 */
static inline void gc_minor_bloom_bits
   ___P((___UWORD hdr_a,
         unsigned int *b1_out,
         unsigned int *b2_out),
        (hdr_a,
         b1_out,
         b2_out)
___UWORD hdr_a;
unsigned int *b1_out;
unsigned int *b2_out;)
{
  uint64_t k = ___CAST(uint64_t, hdr_a) >> (___LWS + 17);
  uint64_t h1 = k * 0x9e3779b97f4a7c15ULL;
  uint64_t h2 = (k ^ (k >> 17)) * 0xbf58476d1ce4e5b9ULL;
  *b1_out = ___CAST(unsigned int, h1 >> 51);
  *b2_out = ___CAST(unsigned int, h2 >> 51);
}

static inline void gc_minor_bloom_insert
   ___P((___virtual_machine_state ___vms,
         ___UWORD hdr_a),
        (___vms,
         hdr_a)
___virtual_machine_state ___vms;
___UWORD hdr_a;)
{
  unsigned int b1, b2;
  gc_minor_bloom_bits (hdr_a, &b1, &b2);
  ___gc_atomic_u64_store_relaxed (
    &___vms->mem.minor_young_bloom_[b1 >> 6],
    ___gc_atomic_u64_load_relaxed (&___vms->mem.minor_young_bloom_[b1 >> 6]) |
    (___CAST(___U64, 1) << (b1 & 63u)));
  ___gc_atomic_u64_store_relaxed (
    &___vms->mem.minor_young_bloom_[b2 >> 6],
    ___gc_atomic_u64_load_relaxed (&___vms->mem.minor_young_bloom_[b2 >> 6]) |
    (___CAST(___U64, 1) << (b2 & 63u)));
}

static inline void gc_minor_bloom_insert_atomic
   ___P((___virtual_machine_state ___vms,
         ___UWORD hdr_a),
        (___vms,
         hdr_a)
___virtual_machine_state ___vms;
___UWORD hdr_a;)
{
  unsigned int b1, b2;
  ___U64 m1, m2;
  gc_minor_bloom_bits (hdr_a, &b1, &b2);
  m1 = ___CAST(___U64, 1) << (b1 & 63u);
  m2 = ___CAST(___U64, 1) << (b2 & 63u);
  if ((___gc_atomic_u64_load_relaxed (&___vms->mem.minor_young_bloom_[b1 >> 6]) & m1) == 0)
    ___gc_atomic_u64_fetch_or_release (&___vms->mem.minor_young_bloom_[b1 >> 6], m1);
  if ((___gc_atomic_u64_load_relaxed (&___vms->mem.minor_young_bloom_[b2 >> 6]) & m2) == 0)
    ___gc_atomic_u64_fetch_or_release (&___vms->mem.minor_young_bloom_[b2 >> 6], m2);
}

static inline ___BOOL gc_minor_bloom_may_contain
   ___P((___gc_atomic_u64_t *bloom,
         ___UWORD hdr_a),
        (bloom,
         hdr_a)
___gc_atomic_u64_t *bloom;
___UWORD hdr_a;)
{
  unsigned int b1, b2;
  gc_minor_bloom_bits (hdr_a, &b1, &b2);
  return ((___gc_atomic_u64_load_relaxed (&bloom[b1 >> 6]) &
           (___CAST(___U64, 1) << (b1 & 63u))) != 0) &&
         ((___gc_atomic_u64_load_relaxed (&bloom[b2 >> 6]) &
           (___CAST(___U64, 1) << (b2 & 63u))) != 0);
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
  ___GC_SEC_FLAGS_STORE(s, ___GC_SEC_VIRGIN_EMPTY);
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
    ___vms->mem.occupied_words_movable_ + gc_occupied_words_still_load (___vms);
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
      ___SIZE_TS still_w = gc_occupied_words_still_load (___vms);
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

/* File: "_conc/gc_mem.h" */

/* Parallel GC census, mark/scan, still-object card/WB, SATB snapshot filter, and lock-free symkey helpers. */

#ifndef ___CONC_GC_MEM_H
#define ___CONC_GC_MEM_H

#include "prologue.h"

/* Compute exact 2-bit-per-word occupancy mask for a single-word census span
 * starting at slot `off` (0 <= off < spw) with `1 <= span <= spw - off`
 * (spw = 32 on 64-bit, 16 on 32-bit), avoiding shift-width UB when span == spw. */
static inline uint64_t ___conc_census_single_word_mask(
    unsigned int off,
    uint64_t span,
    unsigned int spw)
{
  if (span >= (uint64_t)spw)
    return ~UINT64_C(0);
  unsigned int shift = 2u * off;
  return ((UINT64_C(1) << (unsigned int)(2u * span)) - UINT64_C(1)) << shift;
}

/* Compute exact 2-bit-per-word occupancy pattern for a single-word census span:
 * slot `off` receives `head_val` (2 = frame, 3 = object), trailing `span - 1`
 * interior slots receive `1` (occupied body word). */
static inline uint64_t ___conc_census_single_word_pat(
    unsigned int off,
    uint64_t span,
    unsigned int spw,
    uint64_t head_val)
{
  const uint64_t ones = (~UINT64_C(0)) / UINT64_C(3);
  uint64_t mask = ___conc_census_single_word_mask(off, span, spw);
  unsigned int shift = 2u * off;
  return ((ones & mask) & ~(UINT64_C(3) << shift)) | ((head_val & UINT64_C(3)) << shift);
}

/* Overflow-safe non-negative counter addition bounded by `max_fix`. */
static inline int ___conc_census_checked_add_u64(
    int64_t *sum,
    int64_t value,
    int64_t max_fix)
{
  if (value < 0 || *sum > max_fix - value)
    return 0;
  *sum += value;
  return 1;
}

/* Exact inline generational write-barrier slow-path filter: returns 1 iff
 * `slot_addr` lies outside the processor-private nursery, last-marked card,
 * and cached young-object range (requiring the cold generational WB). */
static inline int ___conc_wb_slow_needed(
    uintptr_t slot_addr,
    uintptr_t heap_lo,
    uintptr_t heap_hi,
    uintptr_t last_card_lo,
    uintptr_t card_bytes,
    uintptr_t young_lo,
    uintptr_t young_span)
{
  return ((slot_addr - heap_lo) >= (heap_hi - heap_lo) &&
          (slot_addr - last_card_lo) >= card_bytes &&
          (slot_addr - young_lo) >= young_span) ? 1 : 0;
}

/* Exact SATB shade guard for overwritten/consumed references on pure-leaf
 * concurrent operations (0 on normal mutator execution, 1 iff concurrent
 * major marking is active and the reference is heap-allocated). */
static inline int ___conc_satb_shade_needed(int satb_active, int val_mem_allocated)
{
  return (satb_active != 0 && val_mem_allocated != 0) ? 1 : 0;
}

/* Exact RBTree empty-insert (bit 0) and singleton-remove (bit 1) fast-path
 * classifier used to outline multi-node rebalance/FP comparison hosts. */
static inline unsigned int ___conc_rbtree_fast_kind(
    uint64_t root_id,
    uint64_t rbtree_id,
    uint64_t parent_id,
    uint64_t left_id,
    uint64_t right_id)
{
  unsigned int mask = 0u;
  if (root_id == rbtree_id)
    mask |= 1u;
  if (parent_id == rbtree_id && left_id == rbtree_id && right_id == rbtree_id)
    mask |= 2u;
  return mask;
}

#define ___CONC_STILL_LENGTH        2

#define ___CONC_STILL_DIRTY         4

#define ___CONC_STILL_BODY          6

#define ___CONC_STILL_FLAG_DIRTY    UINT64_C(1)

#define ___CONC_STILL_FLAG_YOUNG    UINT64_C(2)

#define ___CONC_STILL_FLAG_CARD_MAP UINT64_C(32)

/* Exact bijective trailing card-bitmap word count for pointer-array still
 * objects: given L = base[___STILL_LENGTH] - ___STILL_BODY = orig_payload + b
 * and K = ___GC_CARD_WORDS * ___WORD_WIDTH, returns b = (L + K - 1) / (K + 1). */
___CONC_ALWAYS_INLINE uint64_t ___conc_still_card_bitmap_words(
    uint64_t still_len_minus_body,
    uint64_t cards_per_word_span)
{
  if (cards_per_word_span == UINT64_C(0))
    return UINT64_C(0);
  return (still_len_minus_body + cards_per_word_span - UINT64_C(1)) /
         (cards_per_word_span + UINT64_C(1));
}

/* Exact already-dirty still-object write-barrier fast-exit predicate:
 * returns 1 iff this processor has already latched both local young & still
 * escape flags and either the still object is young, or it is already marked
 * dirty and (lacks a card map or its target card bit is already set).
 * Never mutates wb_young_lo_ / wb_young_span_, preserving full SATB isolation. */
___CONC_ALWAYS_INLINE int ___conc_still_wb_already_dirty(
    int local_young_esc,
    int local_still_esc,
    uint64_t still_flags,
    uint64_t card_word,
    unsigned int card_bit_idx)
{
  if (local_young_esc == 0 || local_still_esc == 0)
    return 0;
  if ((still_flags & ___CONC_STILL_FLAG_YOUNG) != UINT64_C(0))
    return 1;
  if ((still_flags & ___CONC_STILL_FLAG_DIRTY) == UINT64_C(0))
    return 0;
  if ((still_flags & ___CONC_STILL_FLAG_CARD_MAP) == UINT64_C(0))
    return 1;
  if (card_bit_idx >= 64u)
    return 0;
  return ((card_word >> card_bit_idx) & UINT64_C(1)) != UINT64_C(0) ? 1 : 0;
}

/* Zero-double-fetch chunk-scan slot decision:
 *   0 = skip immediate or zero-deref mature-skipped slot
 *   1 = queue slot directly into `pending_cells` for 4-ahead prefetched
 *       `mark_cells_slow` without un-prefetched child header dereference */
___CONC_ALWAYS_INLINE unsigned int ___conc_scan_chunk_queue_kind(
    int is_mem_alloc,
    int is_mature_skipped)
{
  if (is_mem_alloc == 0 || is_mature_skipped != 0)
    return 0u;
  return 1u;
}

#define ___CONC_SCAN_PENDING_CAP 256

#define ___CONC_SCAN_INLINE_MAX_WORDS 64

/* Exact 4-word non-heap immediate fast-skip test: in Gambit's bit-0 heap tag
 * encoding (even tags for fixnum/special immediates, odd tags for heap-allocated
 * subtyped/pair objects), bitwise OR of 4 adjacent slots has bit 0 == 0 iff all
 * 4 words are non-heap immediates requiring zero GC marking or mature-skip work. */
___CONC_ALWAYS_INLINE int ___conc_scan_quad_all_imm(
    uint64_t w0,
    uint64_t w1,
    uint64_t w2,
    uint64_t w3)
{
  return (((w0 | w1 | w2 | w3) & UINT64_C(1)) == UINT64_C(0)) ? 1 : 0;
}

/* Pending-cell batch flush predicate keeping index strictly within [0, cap). */
___CONC_ALWAYS_INLINE int ___conc_scan_pending_flush_needed(
    int n_pending,
    int cap)
{
  return (cap > 0 && n_pending >= cap) ? 1 : 0;
}

/* Admits movable objects up to ___CONC_SCAN_INLINE_MAX_WORDS remaining slots
 * into the batched quad-skip + pending_cells[256] scanner before falling back
 * to mark_array for large vectors. */
___CONC_ALWAYS_INLINE int ___conc_scan_inline_admit(uint64_t rem_w)
{
  return (rem_w <= (uint64_t)___CONC_SCAN_INLINE_MAX_WORDS) ? 1 : 0;
}

/* Returns 1 iff a 2-bit-per-word census occupancy span starting at `off`
 * (< spw) crosses strictly one bitmap word boundary (words w and w + 1),
 * avoiding out-of-line multiword spills for ordinary boundary-straddling
 * movable objects. */
___CONC_ALWAYS_INLINE int ___conc_census_two_word_eligible(
    unsigned int off,
    uint64_t span,
    unsigned int spw)
{
  if (spw == 0u || off >= spw)
    return 0;
  uint64_t first_take = (uint64_t)(spw - off);
  return (span > first_take && span <= first_take + (uint64_t)spw) ? 1 : 0;
}

/* Exact first-word (bits[w]) 2-bit occupancy mask covering slots [off, spw).
 * Explicit zero-offset branch avoids undefined 64-bit left shifts when spw=32. */
___CONC_ALWAYS_INLINE uint64_t ___conc_census_two_word_first_mask(
    unsigned int off,
    unsigned int spw)
{
  if (spw == 0u || off >= spw)
    return UINT64_C(0);
  if (off == 0u)
    return (spw >= 32u) ? ~UINT64_C(0) : ((UINT64_C(1) << (2u * spw)) - UINT64_C(1));
  {
    unsigned int first_take = spw - off;
    return ((UINT64_C(1) << (2u * first_take)) - UINT64_C(1)) << (2u * off);
  }
}

/* Exact first-word (bits[w]) 2-bit occupancy pattern: slot `off` receives
 * `head_val` (2 = frame, 3 = object); interior slots [off + 1, spw) receive 1. */
___CONC_ALWAYS_INLINE uint64_t ___conc_census_two_word_first_pat(
    unsigned int off,
    unsigned int spw,
    uint64_t head_val)
{
  if (spw == 0u || off >= spw)
    return UINT64_C(0);
  {
    const uint64_t ones = (~UINT64_C(0)) / UINT64_C(3);
    uint64_t mask = ___conc_census_two_word_first_mask(off, spw);
    unsigned int shift = 2u * off;
    return ((ones & mask) & ~(UINT64_C(3) << shift)) | ((head_val & UINT64_C(3)) << shift);
  }
}

/* Exact second-word (bits[w + 1]) 2-bit occupancy mask covering tail slots
 * [0, span - (spw - off)). Explicit full-word branch avoids shifting by 64. */
___CONC_ALWAYS_INLINE uint64_t ___conc_census_two_word_second_mask(
    unsigned int off,
    uint64_t span,
    unsigned int spw)
{
  if (!___conc_census_two_word_eligible(off, span, spw))
    return UINT64_C(0);
  {
    uint64_t rem = span - (uint64_t)(spw - off);
    if (rem >= (uint64_t)spw && spw >= 32u)
      return ~UINT64_C(0);
    return (UINT64_C(1) << (unsigned int)(2u * rem)) - UINT64_C(1);
  }
}

/* Exact second-word (bits[w + 1]) 2-bit occupancy pattern: every tail slot in
 * [0, span - (spw - off)) is an interior occupied body word (value 1). */
___CONC_ALWAYS_INLINE uint64_t ___conc_census_two_word_second_pat(
    unsigned int off,
    uint64_t span,
    unsigned int spw)
{
  const uint64_t ones = (~UINT64_C(0)) / UINT64_C(3);
  return ones & ___conc_census_two_word_second_mask(off, span, spw);
}

/* Exact 4-word (quad) partition helpers for unrolled movable GC object copy. */
___CONC_ALWAYS_INLINE uint64_t ___conc_gc_copy_quads(uint64_t words)
{
  return words >> 2u;
}

___CONC_ALWAYS_INLINE unsigned int ___conc_gc_copy_tail(uint64_t words)
{
  return (unsigned int)(words & UINT64_C(3));
}

/* Bounds predicate for multi-stage read-only GC prefetch lookahead:
 * guarantees `0 <= distance - 1 < remaining` before reading `buf[distance - 1]`. */
___CONC_ALWAYS_INLINE int ___conc_gc_prefetch_stage_valid(
    int64_t remaining,
    int64_t distance)
{
  return (distance >= 1 && remaining >= distance) ? 1 : 0;
}

/* Strictly in-bounds read-only source prefetch guard for quad-unrolled GC
 * payload copying: returns 1 iff quad `lookahead_quads` (`4 * lookahead_quads`
 * words ahead of current `src`) lies strictly inside the remaining payload. */
___CONC_ALWAYS_INLINE int ___conc_gc_copy_prefetch_valid(
    uint64_t rem_quads,
    uint64_t lookahead_quads)
{
  return (lookahead_quads >= UINT64_C(1) && rem_quads > lookahead_quads) ? 1 : 0;
}

/* Strictly in-bounds destination-half lookahead guard for chunk scanning. */
___CONC_ALWAYS_INLINE int ___conc_scan_span_prefetch_valid(
    uint64_t word_end_off,
    uint64_t dest_end_off)
{
  return (word_end_off < dest_end_off) ? 1 : 0;
}

/* Exact branch-minimal small movable object copy classifier: returns exact
 * word count in `{0,1,2,3,4}` for pair/box/4-slot fast paths, or `5` for the
 * quad-unrolled copy path (`words > 4`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_gc_copy_small_class(uint64_t words)
{
  return (words <= UINT64_C(4)) ? (unsigned int)words : 5u;
}

/* Strictly in-bounds re-entry guard for mid-object 4-word immediate skipping
 * during chunk scanning: returns 1 iff the preceding slot was non-allocated
 * (`slot_is_imm != 0`) and at least 4 unread words remain (`rem_w >= 4`). */
___CONC_ALWAYS_INLINE int ___conc_scan_quad_reenter(
    int slot_is_imm,
    uint64_t rem_w)
{
  return (slot_is_imm != 0 && rem_w >= UINT64_C(4)) ? 1 : 0;
}

/* Overflow-safe read-only lookahead guard for census BFS queue prefetching:
 * returns 1 iff `next_idx + lookahead < count` without uint64_t wraparound. */
___CONC_ALWAYS_INLINE int ___conc_census_queue_prefetch_valid(
    uint64_t next_idx,
    uint64_t count,
    uint64_t lookahead)
{
  return (count > next_idx && (count - next_idx) > lookahead) ? 1 : 0;
}

/* Exact read-only census drain subtype/size classifier:
 *   0 = empty or non-pointer leaf (`subtype >= min_leaf_subtype || words == 0`)
 *   1 = small plain pointer object (`subtype <= max_plain_subtype && words <= max_batch_words`)
 *   2 = large plain pointer object (`subtype <= max_plain_subtype && words > max_batch_words`)
 *   3 = special subtype requiring full `scan()` dispatch */
___CONC_ALWAYS_INLINE unsigned int ___conc_census_drain_dispatch(
    unsigned int subtype,
    uint64_t words,
    unsigned int max_plain_subtype,
    unsigned int min_leaf_subtype,
    uint64_t max_batch_words)
{
  if (words == UINT64_C(0) || subtype >= min_leaf_subtype)
    return 0u;
  if (subtype <= max_plain_subtype)
    return (words <= max_batch_words) ? 1u : 2u;
  return 3u;
}

/* Overflow-safe stack-batch flush predicate before appending up to `add_words`
 * candidate pointers into a fixed buffer of capacity `cap`. */
___CONC_ALWAYS_INLINE int ___conc_census_batch_flush_needed(
    unsigned int bcnt,
    unsigned int add_words,
    unsigned int cap)
{
  return (bcnt > 0u && (add_words > cap || bcnt > cap - add_words)) ? 1 : 0;
}

/* Exact termination predicate for batched census BFS drain: traversal must
 * continue while not failed and either queued objects or buffered child
 * pointers remain (flushing the tail batch can enqueue new descendants). */
___CONC_ALWAYS_INLINE int ___conc_census_drain_must_continue(
    uint64_t next_idx,
    uint64_t count,
    unsigned int bcnt,
    int failed)
{
  return (failed == 0 && (next_idx < count || bcnt > 0u)) ? 1 : 0;
}

/* Suppress wasted read-only header prefetches during Minor GC cell marking
 * when `pf_hdr` lies inside the MRU skipped non-evacuating mature half. */
___CONC_ALWAYS_INLINE int ___conc_mark_prefetch_useful(
    uint64_t pf_hdr,
    uint64_t mskip_lo,
    uint64_t half_bytes)
{
  return (mskip_lo != UINT64_C(0) && (pf_hdr - mskip_lo) < half_bytes) ? 0 : 1;
}

/* Strictly in-bounds check before computing and prefetching the 2-bit-per-word
 * census occupancy bitmap line corresponding to header address `pf_hdr`. */
___CONC_ALWAYS_INLINE int ___conc_census_bitmap_prefetch_valid(
    uint64_t pf_hdr,
    uint64_t census_lo,
    uint64_t half_bytes,
    int has_bits)
{
  return (has_bits != 0 && (pf_hdr - census_lo) < half_bytes) ? 1 : 0;
}

/* Exact bitmap word index `((rel_bytes >> word_shift) / spw)` for a valid
 * section-relative byte offset `rel_bytes < half_bytes` (returns 0 if spw=0). */
___CONC_ALWAYS_INLINE uint64_t ___conc_census_bitmap_word_index(
    uint64_t rel_bytes,
    unsigned int word_shift,
    unsigned int spw)
{
  if (spw == 0u || word_shift >= 64u)
    return UINT64_C(0);
  return (rel_bytes >> word_shift) / (uint64_t)spw;
}

/* Classify small plain pointer-only census objects for inline branch-minimal
 * unrolling: 2 = pair/2-word, 3 = binary-tree/3-word, 0 = generic loop. */
___CONC_ALWAYS_INLINE unsigned int ___conc_census_drain_fast_arity(uint64_t words)
{
  if (words == UINT64_C(2))
    return 2u;
  if (words == UINT64_C(3))
    return 3u;
  return 0u;
}

/* Read-only TTAS pre-peek eligibility before attempting a CAS trylock on a
 * GC worker's chunk-FIFO gate: skips futile bus-invalidating CAS instructions
 * when the queue is empty (`queued <= 0`) or the gate is held (`gate != 0`). */
___CONC_ALWAYS_INLINE int ___conc_chunk_trylock_eligible(
    int64_t queued,
    uint64_t gate_val)
{
  return (queued > 0 && gate_val == UINT64_C(0)) ? 1 : 0;
}

/* Overflow-safe cache-line-aligned write-intent prefetch guard for the census
 * BFS queue tail: returns 1 iff `q_cnt` is aligned to `(stride_mask + 1)`
 * elements (e.g. `stride_mask = 15` = one prefetch per 128-byte cache line)
 * and `q_cnt + ahead < q_cap` without uint64_t wraparound. */
___CONC_ALWAYS_INLINE int ___conc_census_queue_store_prefetch_valid(
    uint64_t q_cnt,
    uint64_t q_cap,
    uint64_t ahead,
    uint64_t stride_mask)
{
  return ((q_cnt & stride_mask) == UINT64_C(0) &&
          q_cap > q_cnt &&
          (q_cap - q_cnt) > ahead) ? 1 : 0;
}

/* Classify small plain pointer-only census objects for inline branch-minimal
 * unrolling: 2 = pair/2-word, 3 = 3-word, 4 = 4-word vector/record, 0 = loop. */
___CONC_ALWAYS_INLINE unsigned int ___conc_census_drain_fast_arity_v2(
    uint64_t words)
{
  if (words == UINT64_C(2))
    return 2u;
  if (words == UINT64_C(3))
    return 3u;
  if (words == UINT64_C(4))
    return 4u;
  return 0u;
}

/* Overflow-safe bounds guard for 4-wide immediate-word skip inside the
 * generic small-object census drain loop (`idx + 4 <= words`). */
___CONC_ALWAYS_INLINE int ___conc_census_drain_quad_skip_valid(
    uint64_t idx,
    uint64_t words)
{
  return (words > idx && (words - idx) >= UINT64_C(4)) ? 1 : 0;
}

/* Returns 1 strictly when a newly observed request exceeds the monotonic peak
 * `cur_max`, allowing cold peak fields to live in the census struct without
 * occupying callee-saved registers across the hot enqueue loop. */
___CONC_ALWAYS_INLINE int ___conc_census_max_update_needed(
    uint64_t request,
    uint64_t cur_max)
{
  return (request > cur_max) ? 1 : 0;
}

/* Overflow-safe cache-line-aligned read prefetch guard for the census BFS
 * queue pointer array itself (`&c->queue[next_idx + ahead]` once per
 * `stride_mask + 1` popped items, strictly verifying `next_idx + ahead < count`). */
___CONC_ALWAYS_INLINE int ___conc_census_queue_slot_prefetch_valid(
    uint64_t next_idx,
    uint64_t count,
    uint64_t ahead,
    uint64_t stride_mask)
{
  return ((next_idx & stride_mask) == UINT64_C(0) &&
          count > next_idx &&
          (count - next_idx) > ahead) ? 1 : 0;
}

/* Computes `min(min(small_max, largest_req), small_limit)` so any object with
 * `request <= fast_peak` unconditionally satisfies all three bounds without
 * relying on external struct invariants or reloading `c->` peak fields. */
___CONC_ALWAYS_INLINE uint64_t ___conc_census_fast_peak_init(
    uint64_t small_max,
    uint64_t largest_req,
    uint64_t small_limit)
{
  uint64_t m = (small_max < largest_req) ? small_max : largest_req;
  return (m < small_limit) ? m : small_limit;
}

/* Single-compare three-in-one fast skip: returns 1 iff `request <= fast_peak`,
 * guaranteeing `request <= small_limit`, `request <= small_max`, and
 * `request <= largest_req` simultaneously. */
___CONC_ALWAYS_INLINE int ___conc_census_peak_fast_skip(
    uint64_t request,
    uint64_t fast_peak)
{
  return (request <= fast_peak) ? 1 : 0;
}

/* Exact classifier for outlined still-object census recording:
 *   0 = skip (unmarked non-young under minor GC, or already marked)
 *   1 = mark and increment still counter only (leaf subtype)
 *   2 = mark, increment still counter, and enqueue into BFS queue */
___CONC_ALWAYS_INLINE unsigned int ___conc_census_still_action(
    int is_minor,
    int is_young,
    int already_marked,
    int has_ptrs)
{
  if ((is_minor != 0 && is_young == 0) || already_marked != 0)
    return 0u;
  return (has_ptrs != 0) ? 2u : 1u;
}

/* Returns 1 iff `hdr_addr` lies inside the worker's currently cached
 * evacuating from-space msection half `[census_lo, census_lo + half_bytes)`
 * (mod 2^64 unsigned difference, with non-zero base and span). Only such
 * headers are eligible for write-intent forwarding prefetch (`pstl1keep`),
 * preventing MESI S->M steals on shared permanent or read-only mature lines. */
___CONC_ALWAYS_INLINE int ___conc_mark_prefetch_write_intent(
    uint64_t hdr_addr,
    uint64_t census_lo,
    uint64_t half_bytes)
{
  return (census_lo != UINT64_C(0) &&
          half_bytes != UINT64_C(0) &&
          (hdr_addr - census_lo) < half_bytes)
           ? 1
           : 0;
}

/* Three-way source header prefetch classifier for batched GC marking:
 *   0 = skip (null header or non-evacuating mature-skip region hit)
 *   1 = read-only prefetch (`pldl1keep`, useful outside cached evac section)
 *   2 = write-intent prefetch (`pstl1keep`, useful inside cached evac section)
 * Mature-skip filtering strictly dominates write-intent promotion. */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_dual_prefetch_kind(
    uint64_t hdr_addr,
    uint64_t mskip_lo,
    uint64_t census_lo,
    uint64_t half_bytes)
{
  if (hdr_addr == UINT64_C(0) ||
      !___conc_mark_prefetch_useful(hdr_addr, mskip_lo, half_bytes))
    return 0u;
  return ___conc_mark_prefetch_write_intent(hdr_addr, census_lo, half_bytes)
           ? 2u
           : 1u;
}

/* Exact cache-line-crossing guard for variable-sized bump-allocated GC copy
 * destinations. Returns 1 iff advancing from `prev_addr` to `next_addr`
 * crosses a `2^line_shift`-byte boundary (`line_shift` in `[4, 12]`) and
 * `next_addr + lead_bytes <= limit_addr` without 64-bit wraparound. */
___CONC_ALWAYS_INLINE int ___conc_gc_arena_store_prefetch_valid(
    uint64_t prev_addr,
    uint64_t next_addr,
    uint64_t limit_addr,
    uint64_t lead_bytes,
    unsigned int line_shift)
{
  if (line_shift < 4u || line_shift > 12u)
    return 0;
  if (next_addr <= prev_addr)
    return 0;
  if ((prev_addr >> line_shift) == (next_addr >> line_shift))
    return 0;
  if (lead_bytes > limit_addr)
    return 0;
  return (next_addr <= limit_addr - lead_bytes) ? 1 : 0;
}

/* Hot-first header-type classifier for census traversal:
 *   0 = movable0 (common fast path, evaluated first)
 *   1 = permanent object (skip)
 *   2 = still object (cold outline)
 *   3 = unexpected / failure tag */
___CONC_ALWAYS_INLINE unsigned int ___conc_census_header_type_action(
    unsigned int hd_typ,
    unsigned int movable0_tag,
    unsigned int perm_tag,
    unsigned int still_tag)
{
  if (hd_typ == movable0_tag)
    return 0u;
  if (hd_typ == perm_tag)
    return 1u;
  if (hd_typ == still_tag)
    return 2u;
  return 3u;
}

/* Returns write-intent prefetch polarity (1 = `pstl1keep`) iff the census
 * occupancy bitmap is owned exclusively by the traversing worker; returns
 * read-only (0 = `pldl1keep`) otherwise. */
___CONC_ALWAYS_INLINE int ___conc_census_bitmap_prefetch_rw(int is_exclusive)
{
  return (is_exclusive != 0) ? 1 : 0;
}

/* Returns 1 iff a newly copied object is eligible for inline tail-marking
 * of its first slot (`body[0]`): non-empty payload (`words > 0`) and pointer-
 * bearing subtype (`subtype <= boxvalues_max`). */
___CONC_ALWAYS_INLINE int ___conc_gc_tail_mark_eligible(
    uint64_t words,
    unsigned int subtype,
    unsigned int boxvalues_max)
{
  return (words > UINT64_C(0) && subtype <= boxvalues_max) ? 1 : 0;
}

/* Three-way prefetch polarity for the first slot (`body[0]`) that will be
 * visited immediately on tail-mark `goto again;`:
 *   0 = skip (not tail-marked, immediate child, null hdr, or mature-skip hit)
 *   1 = read-only `pldl1keep` (outside cached evacuating from-space half)
 *   2 = write-intent `pstl1keep` (inside cached evacuating from-space half) */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_tail_child_prefetch_kind(
    int is_tail,
    int child_mem_alloc,
    uint64_t child_hdr_addr,
    uint64_t mskip_lo,
    uint64_t census_lo,
    uint64_t half_bytes)
{
  if (is_tail == 0 || child_mem_alloc == 0)
    return 0u;
  return ___conc_mark_dual_prefetch_kind(
           child_hdr_addr, mskip_lo, census_lo, half_bytes);
}

/* Returns 1 iff the census BFS queue has space for one more append (`count < cap`). */
___CONC_ALWAYS_INLINE int ___conc_census_queue_has_room(
    uint64_t count,
    uint64_t cap)
{
  return (count < cap) ? 1 : 0;
}

/* Returns 1 iff an outlined still-object census action (`___conc_census_still_action`)
 * enqueues into the BFS queue (`still_action == 2u`) and therefore requires
 * syncing/reloading caller-pinned `q_buf`, `q_cnt`, `q_cap`. */
___CONC_ALWAYS_INLINE int ___conc_census_queue_sync_needed(
    unsigned int still_action)
{
  return (still_action == 2u) ? 1 : 0;
}

/* Returns 1 iff writing a destination scan-bitmap word `sword` can use a plain
 * non-atomic load-or-store (`single_worker != 0` or `sword >= private_lo`),
 * versus 0 when multi-worker boundary overlap requires atomic release fetch-or. */
___CONC_ALWAYS_INLINE int ___conc_scan_word_is_private(
    int single_worker,
    uint64_t sword,
    uint64_t private_lo)
{
  return (single_worker != 0 || sword >= private_lo) ? 1 : 0;
}

/* Two-entry MRU hit classifier for cached evacuating young from-space halves:
 *   1 = primary hit (`y0 != 0 && half_bytes != 0 && hdr_addr - y0 < half_bytes`)
 *   2 = secondary hit (`y1 != 0 && half_bytes != 0 && hdr_addr - y1 < half_bytes`)
 *   0 = miss (neither cached young from-space half contains `hdr_addr`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_young_mru2_hit(
    uint64_t hdr_addr,
    uint64_t y0,
    uint64_t y1,
    uint64_t half_bytes)
{
  if (___conc_mark_prefetch_write_intent(hdr_addr, y0, half_bytes))
    return 1u;
  if (___conc_mark_prefetch_write_intent(hdr_addr, y1, half_bytes))
    return 2u;
  return 0u;
}

/* Three-way source header prefetch classifier using a two-entry young MRU:
 *   0 = skip (null header or non-evacuating mature-skip region hit)
 *   1 = read-only prefetch (`pldl1keep`, outside both cached evac halves)
 *   2 = write-intent prefetch (`pstl1keep`, inside `y0` or `y1`)
 * Mature-skip filtering strictly dominates write-intent promotion for both
 * primary (`y0`) and secondary (`y1`) entries. */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_dual_prefetch_kind_mru2(
    uint64_t hdr_addr,
    uint64_t mskip_lo,
    uint64_t y0,
    uint64_t y1,
    uint64_t half_bytes)
{
  if (hdr_addr == UINT64_C(0) ||
      !___conc_mark_prefetch_useful(hdr_addr, mskip_lo, half_bytes))
    return 0u;
  return (___conc_mark_young_mru2_hit(hdr_addr, y0, y1, half_bytes) != 0u)
           ? 2u
           : 1u;
}

/* Overflow-safe cache-line-strided write-intent prefetch guard for the
 * destination scan-state bitmap (`scan_bits[word_idx + lookahead]`).
 * Returns 1 iff `(word_idx & stride_mask) == 0`, `lookahead > 0`, and
 * `word_idx + lookahead < total_words` without 64-bit wraparound. */
___CONC_ALWAYS_INLINE int ___conc_scan_bits_prefetch_valid(
    uint64_t word_idx,
    uint64_t total_words,
    uint64_t lookahead,
    uint64_t stride_mask)
{
  if ((word_idx & stride_mask) != UINT64_C(0))
    return 0;
  if (lookahead == UINT64_C(0) || word_idx >= total_words)
    return 0;
  return ((total_words - word_idx) > lookahead) ? 1 : 0;
}

/* Bounded prologue cold-start prefetch count for batched `mark_cells_slow`:
 * returns `0` when `n <= 0 || cap <= 0`, otherwise `min(n, cap)`. */
___CONC_ALWAYS_INLINE int64_t ___conc_mark_cells_prime_count(
    int64_t n,
    int64_t cap)
{
  if (n <= INT64_C(0) || cap <= INT64_C(0))
    return INT64_C(0);
  return (n < cap) ? n : cap;
}

/* Overflow-safe two-tier streaming store prefetch offset for the census BFS
 * queue (`q_buf[count + stride]`). Returns `far_dist` when `far_dist > near_dist`
 * and `count + far_dist < cap`, else `near_dist` when `near_dist > 0` and
 * `count + near_dist < cap`, else `0`. Fires only when `(count & stride_mask) == 0`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_census_queue_store_stride(
    uint64_t count,
    uint64_t cap,
    uint64_t near_dist,
    uint64_t far_dist,
    uint64_t stride_mask)
{
  uint64_t rem;
  if ((count & stride_mask) != UINT64_C(0) || count >= cap)
    return UINT64_C(0);
  rem = cap - count;
  if (far_dist > near_dist && rem > far_dist)
    return far_dist;
  if (near_dist > UINT64_C(0) && rem > near_dist)
    return near_dist;
  return UINT64_C(0);
}

/* Gated cold-start prologue prefetch count for batched `mark_cells_slow`:
 * returns `0` when `n <= 0`, `min_n <= 0`, `cap <= 0`, or `n < min_n` so tiny
 * chunk tails pay zero priming call overhead; otherwise returns `min(n, cap)`. */
___CONC_ALWAYS_INLINE int64_t ___conc_mark_cells_prime_window(
    int64_t n,
    int64_t min_n,
    int64_t cap)
{
  if (n <= INT64_C(0) || min_n <= INT64_C(0) || cap <= INT64_C(0) || n < min_n)
    return INT64_C(0);
  return (n < cap) ? n : cap;
}

/* Overflow-safe two-tier write-intent prefetch byte offset emitted only when a
 * destination arena allocation crosses a `(1 << line_shift)`-byte cache-line
 * boundary (`prev_addr -> next_addr` within `limit_addr`).
 * Returns `far_bytes` when `far_bytes > near_bytes && next_addr + far_bytes < limit_addr`,
 * else `near_bytes` when `near_bytes > 0 && next_addr + near_bytes < limit_addr`,
 * else `0`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_gc_arena_store_prefetch_offset(
    uint64_t prev_addr,
    uint64_t next_addr,
    uint64_t limit_addr,
    uint64_t near_bytes,
    uint64_t far_bytes,
    unsigned int line_shift)
{
  uint64_t rem;
  if (next_addr <= prev_addr || line_shift >= 63u)
    return UINT64_C(0);
  if ((prev_addr >> line_shift) == (next_addr >> line_shift))
    return UINT64_C(0);
  if (next_addr >= limit_addr)
    return UINT64_C(0);
  rem = limit_addr - next_addr;
  if (far_bytes > near_bytes && rem > far_bytes)
    return far_bytes;
  if (near_bytes > UINT64_C(0) && rem > near_bytes)
    return near_bytes;
  return UINT64_C(0);
}

/* Overflow-safe two-tier cache-line-strided write-intent prefetch lookahead
 * (in bitmap words) for the destination scan-state bitmap (`scan_bits`).
 * Fires only when `(word_idx & stride_mask) == 0` and `word_idx < total_words`.
 * Returns `far_lookahead` when `far_lookahead > near_lookahead` and
 * `word_idx + far_lookahead < total_words`, else `near_lookahead` when
 * `near_lookahead > 0 && word_idx + near_lookahead < total_words`, else `0`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_bits_prefetch_offset(
    uint64_t word_idx,
    uint64_t total_words,
    uint64_t near_lookahead,
    uint64_t far_lookahead,
    uint64_t stride_mask)
{
  uint64_t rem;
  if ((word_idx & stride_mask) != UINT64_C(0) || word_idx >= total_words)
    return UINT64_C(0);
  rem = total_words - word_idx;
  if (far_lookahead > near_lookahead && rem > far_lookahead)
    return far_lookahead;
  if (near_lookahead > UINT64_C(0) && rem > near_lookahead)
    return near_lookahead;
  return UINT64_C(0);
}

/* Single-branch overflow guard for equal-increment 64-bit census accounting
 * (`src_w`, `dst_w`, `small_w` all incremented by `add_w`): returns 1 iff all
 * operands are non-negative, `add_w <= max_fix`, and
 * `max(src_w, dst_w, small_w) <= max_fix - add_w`. */
___CONC_ALWAYS_INLINE int ___conc_census_triple_add_safe(
    int64_t src_w,
    int64_t dst_w,
    int64_t small_w,
    int64_t add_w,
    int64_t max_fix)
{
  int64_t hi;
  if (add_w < INT64_C(0) || max_fix < INT64_C(0) ||
      src_w < INT64_C(0) || dst_w < INT64_C(0) || small_w < INT64_C(0) ||
      add_w > max_fix)
    return 0;
  hi = (src_w >= dst_w) ? src_w : dst_w;
  if (small_w > hi)
    hi = small_w;
  return (hi <= (max_fix - add_w)) ? 1 : 0;
}

/* Deterministic four-way outcome classifier for cold GC mark source-section
 * lookup misses (`ymru == 0`):
 *   1 = non-evacuating mature section skip (strictly dominates)
 *   0 = active young/evacuating from-space source hit
 *   2 = destination-half revisit skip
 *   3 = fallback to `require_fromspace_copy_source`. */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_resolve_miss_action(
    int is_mature_skip,
    int in_src,
    int in_dest)
{
  if (is_mature_skip != 0)
    return 1u;
  if (in_src != 0)
    return 0u;
  if (in_dest != 0)
    return 2u;
  return 3u;
}

/* Unified two-entry young-MRU tail-child header prefetch classifier for fused
 * movable object copying:
 *   0 = skip (not tail-eligible, immediate child, null header, or mature-skip)
 *   1 = read-only prefetch (`pldl1keep`, outside both `census_lo` and `census_lo_prev`)
 *   2 = write-intent prefetch (`pstl1keep`, inside `census_lo` or `census_lo_prev`).
 * Mature-skip (`mskip_lo`) strictly dominates write-intent promotion. */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_tail_child_prefetch_kind_mru2(
    int eligible,
    int tc_mem,
    uint64_t tc_hdr,
    uint64_t mskip_lo,
    uint64_t census_lo,
    uint64_t census_lo_prev,
    uint64_t half_bytes)
{
  if (eligible == 0 || tc_mem == 0)
    return 0u;
  return ___conc_mark_dual_prefetch_kind_mru2(
    tc_hdr, mskip_lo, census_lo, census_lo_prev, half_bytes);
}

/* Two-entry young-MRU filter gating minor-GC read-only mature radix lookups:
 * returns 1 iff `fast_m_span != 0`, `hdr_addr` misses both cached young
 * from-space halves (`census_lo`, `census_lo_prev`), and `(hdr_addr - m_lo) < fast_m_span`. */
___CONC_ALWAYS_INLINE int ___conc_mark_mature_radix_needed(
    uint64_t hdr_addr,
    uint64_t census_lo,
    uint64_t census_lo_prev,
    uint64_t half_bytes,
    uint64_t m_lo,
    uint64_t fast_m_span)
{
  if (fast_m_span == UINT64_C(0))
    return 0;
  if (___conc_mark_young_mru2_hit(hdr_addr, census_lo, census_lo_prev, half_bytes) != 0u)
    return 0;
  return ((hdr_addr - m_lo) < fast_m_span) ? 1 : 0;
}

/* Monotone idempotent minimum update for per-card first-object start offsets. */
___CONC_ALWAYS_INLINE unsigned int ___conc_gc_card_min_start(
    unsigned int cur_start,
    unsigned int in_card)
{
  return (in_card < cur_start) ? in_card : cur_start;
}

/* Deterministic three-way dispatch for cold mature-radix miss resolution inside
 * complete-chunk scanning after both two-entry minor MRU bases miss:
 *   1 = minor-GC read-only mature radix probe (fast_minor != 0 && in_minor_span != 0)
 *   2 = concurrent major-marking probe (fast_minor == 0 && major_marking != 0 && in_major_span != 0)
 *   0 = no lookup needed.
 * Active minor-GC fast mode (`fast_minor != 0`) strictly masks major mode. */
___CONC_ALWAYS_INLINE unsigned int ___conc_scan_mature_miss_action(
    int fast_minor,
    int in_minor_span,
    int major_marking,
    int in_major_span)
{
  if (fast_minor != 0)
    return (in_minor_span != 0) ? 1u : 0u;
  if (major_marking != 0 && in_major_span != 0)
    return 2u;
  return 0u;
}

/* Overflow-safe single-subtraction minor-GC mature-radix lookup gate inside
 * `census_array`: returns 1 iff `m_span != 0`, `hdr_addr` lies outside the
 * active cached young from-space half `[census_lo, census_lo + half_bytes)`
 * (when `has_census_bits != 0 && half_bytes != 0`), and
 * `(hdr_addr - m_lo) < m_span`. */
___CONC_ALWAYS_INLINE int ___conc_census_mature_radix_needed(
    uint64_t hdr_addr,
    uint64_t census_lo,
    uint64_t half_bytes,
    int has_census_bits,
    uint64_t m_lo,
    uint64_t m_span)
{
  if (m_span == UINT64_C(0))
    return 0;
  if (has_census_bits != 0 && half_bytes != UINT64_C(0) &&
      (hdr_addr - census_lo) < half_bytes)
    return 0;
  return ((hdr_addr - m_lo) < m_span) ? 1 : 0;
}

/* Pure by-value overflow check for the rare 64-bit `census_array` peak-update
 * path (`request > fast_peak`), avoiding address-taken counter locals so hot
 * totals stay register-resident. Returns 1 iff all inputs are non-negative,
 * `src_w + span <= max_fix`, `dst_w + request <= max_fix`, and (whenever
 * `request <= small_limit`) `small_w + request <= max_fix`. */
___CONC_ALWAYS_INLINE int ___conc_census_slow_add_safe(
    int64_t src_w,
    int64_t dst_w,
    int64_t small_w,
    int64_t span,
    int64_t request,
    int64_t small_limit,
    int64_t max_fix)
{
  if (src_w < INT64_C(0) || dst_w < INT64_C(0) || small_w < INT64_C(0) ||
      span < INT64_C(0) || request < INT64_C(0) || max_fix < INT64_C(0))
    return 0;
  if (span > max_fix || request > max_fix)
    return 0;
  if (src_w > max_fix - span || dst_w > max_fix - request)
    return 0;
  if (request <= small_limit && small_w > max_fix - request)
    return 0;
  return 1;
}

/* Two-entry LRU mature-skip probe for complete-chunk scanning using wrap-safe
 * unsigned half-section subtraction (`half_bytes != 0`, zero base = empty):
 *   1 = primary MRU hit (`m0`, no swap required)
 *   2 = secondary hit (`m1`, caller swap-promotes `m1 <-> m0` for true LRU)
 *   0 = miss on both cached half bases. */
___CONC_ALWAYS_INLINE unsigned int ___conc_scan_mskip_mru2_lookup(
    uint64_t hdr_addr,
    uint64_t m0,
    uint64_t m1,
    uint64_t half_bytes)
{
  if (half_bytes == UINT64_C(0))
    return 0u;
  if (m0 != UINT64_C(0) && (hdr_addr - m0) < half_bytes)
    return 1u;
  if (m1 != UINT64_C(0) && (hdr_addr - m1) < half_bytes)
    return 2u;
  return 0u;
}

/* Cold mature-miss dispatch shared by outlined mark-loop resolution helpers
 * (`mark_array_slow` and `mark_cells_slow`):
 *   0 = minor fast-skip disabled (`fast_minor == 0 || half_bytes == 0`)
 *   1 = primary cached mature base hit (`m0`)
 *   2 = secondary cached mature base hit (`m1`, skip two-level radix walk)
 *   3 = both cached bases missed; probe read-only mature radix table. */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_mskip_resolve_action(
    int fast_minor,
    uint64_t hdr_addr,
    uint64_t m0,
    uint64_t m1,
    uint64_t half_bytes)
{
  if (fast_minor == 0 || half_bytes == UINT64_C(0))
    return 0u;
  if (m0 != UINT64_C(0) && (hdr_addr - m0) < half_bytes)
    return 1u;
  if (m1 != UINT64_C(0) && (hdr_addr - m1) < half_bytes)
    return 2u;
  return 3u;
}

/* Returns 1 iff a newly allocated still object of `subtype` can contain
 * GC-traced Scheme references (`subtype < foreign_subtype`, covering
 * `___sVECTOR..___sRETURN`) and must have its payload zero-scrubbed to
 * immediate fixnum 0 before being linked onto `young_still_objs_`.
 * Leaf subtypes (`>= foreign_subtype`: foreign, strings, numeric/byte
 * vectors, flonums, bignums) carry zero traced edges and skip scrubbing. */
___CONC_ALWAYS_INLINE int ___conc_still_subtype_needs_scrub(
    unsigned int subtype,
    unsigned int foreign_subtype)
{
  return (subtype < foreign_subtype) ? 1 : 0;
}

/* Cold two-argument mark mature-miss classifier invoked strictly after the
 * inline primary cached base (`m0`) check missed:
 *   0 = invalid geometry (`half_bytes == 0`)
 *   1 = secondary cached mature base hit (`epoch_match != 0 && sec_m1 != 0 &&
 *       (hdr_addr - sec_m1) < half_bytes`; promote `sec_m1` without radix walk)
 *   2 = secondary missed or stale epoch; probe read-only mature radix table. */
___CONC_ALWAYS_INLINE unsigned int ___conc_mark_mskip_sec_action(
    int epoch_match,
    uint64_t hdr_addr,
    uint64_t sec_m1,
    uint64_t half_bytes)
{
  if (half_bytes == UINT64_C(0))
    return 0u;
  if (epoch_match != 0 && sec_m1 != UINT64_C(0) &&
      (hdr_addr - sec_m1) < half_bytes)
    return 1u;
  return 2u;
}

/* Returns 1 iff `required` words fit within the remaining copy-census budget
 * `rem` (`required <= rem`), enabling single-register countdown tracking in
 * mark loops without holding both copied-word sum and remaining limit live. */
___CONC_ALWAYS_INLINE int ___conc_mark_budget_fits(
    uint64_t rem,
    uint64_t required)
{
  return (required <= rem) ? 1 : 0;
}

/* Recovers exact words copied during a mark window from the initial census
 * headroom `init_rem` and current countdown `cur_rem` (saturating at 0 when
 * `cur_rem >= init_rem` so unsigned underflow is impossible). */
___CONC_ALWAYS_INLINE uint64_t ___conc_mark_budget_used(
    uint64_t init_rem,
    uint64_t cur_rem)
{
  return (init_rem > cur_rem) ? (init_rem - cur_rem) : UINT64_C(0);
}

/* Saturating initial copy-census headroom (`dest_words - reserved_words`,
 * clamped to 0 when `dest_words <= reserved_words` so unsigned underflow is
 * impossible). Exact complement of `___conc_mark_budget_used`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_mark_budget_init(
    uint64_t dest_words,
    uint64_t reserved_words)
{
  return (dest_words > reserved_words) ? (dest_words - reserved_words) : UINT64_C(0);
}

/* Returns 1 iff a newly observed active census section base `new_lo` is
 * non-zero and distinct from the current MRU head `cur_lo`, guarding 2-entry
 * `(census_lo, census_lo_prev)` shift inside outlined slow copy paths. */
___CONC_ALWAYS_INLINE int ___conc_mark_census_mru_shift_needed(
    uint64_t cur_lo,
    uint64_t new_lo)
{
  return (new_lo != UINT64_C(0) && new_lo != cur_lo) ? 1 : 0;
}

/* Odd-bit done mask derived from an even-bit `GC_SCAN_READY` (1) lane mask
 * (`(ready_mask & 0xAAAAAAAAAAAAAAAAULL) == 0`). Eliminates per-object
 * `done_mask` accumulation inside hot word-batch scan loops. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_batch_done_mask(
    uint64_t ready_mask)
{
  return ready_mask << 1;
}

/* Returns 1 iff every even-bit lane selected by `ready_mask` holds state
 * `GC_SCAN_READY` (0b01) in `prev`, and 0 if any selected lane is unpublished
 * (0b00) or already claimed/done (0b10/0b11). */
___CONC_ALWAYS_INLINE unsigned int ___conc_scan_batch_all_ready(
    uint64_t prev,
    uint64_t ready_mask)
{
  return ((prev & (ready_mask | (ready_mask << 1))) == ready_mask) ? 1u : 0u;
}

/* Even-bit mask of lanes in `ready_mask` whose 2-bit state in `prev` is
 * `GC_SCAN_UNPUBLISHED` (0b00). Non-zero triggers fatal scan-before-init. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_batch_unpub_mask(
    uint64_t prev,
    uint64_t ready_mask)
{
  return ready_mask & ~(prev | (prev >> 1));
}

/* Odd-bit commit mask (`2 << sh`) for lanes in `ready_mask` whose 2-bit state
 * in `prev` is `GC_SCAN_READY` (0b01), used on cold partial single-worker
 * commits without maintaining an `all_shift[]` stack array. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_batch_commit_mask(
    uint64_t prev,
    uint64_t ready_mask)
{
  return (ready_mask & prev & ~(prev >> 1)) << 1;
}

/* Even-bit mask of lanes in `ready_mask` whose 2-bit state in `prev` is
 * already claimed (`GC_SCAN_OWNED` 0b10 or `GC_SCAN_DONE` 0b11). Popcount
 * equals the exact duplicate-scan increment for the word batch. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_batch_dup_mask(
    uint64_t prev,
    uint64_t ready_mask)
{
  return ready_mask & (prev >> 1);
}

/* Pack fused-copy arena metadata into one 64-bit word to shrink live register
 * pressure inside moving collector loops:
 *   bits [15:0]  : last_card (0..65534, clamped sentinel 0xFFFF = uninitialized)
 *   bits [31:16] : private_scan_word_lo (0..65534, clamped sentinel 0xFFFF)
 *   bits [62:32] : gc_dest_offset in words (masked to 31 bits)
 *   bit  [63]    : single_worker flag (0 or 1).
 * For any card < 0xFFFF and sword < 0xFFFF, 16-bit saturation preserves exact
 * equality (card == last_card) and threshold (sword >= priv_lo) semantics. */
___CONC_ALWAYS_INLINE uint64_t ___conc_afs_meta_pack(
    uint32_t last_card,
    uint64_t priv_lo,
    uint64_t dest_off,
    int single_worker)
{
  uint64_t lc = (last_card >= 0xFFFFu) ? UINT64_C(0xFFFF) : (uint64_t)last_card;
  uint64_t pl = (priv_lo >= UINT64_C(0xFFFF)) ? UINT64_C(0xFFFF) : priv_lo;
  uint64_t df = dest_off & UINT64_C(0x7FFFFFFF);
  uint64_t sw = (single_worker != 0) ? (UINT64_C(1) << 63) : UINT64_C(0);
  return lc | (pl << 16) | (df << 32) | sw;
}

___CONC_ALWAYS_INLINE unsigned int ___conc_afs_meta_last_card(uint64_t meta)
{
  return (unsigned int)(meta & UINT64_C(0xFFFF));
}

___CONC_ALWAYS_INLINE uint64_t ___conc_afs_meta_set_last_card(
    uint64_t meta,
    uint32_t card)
{
  uint64_t lc = (card >= 0xFFFFu) ? UINT64_C(0xFFFF) : (uint64_t)card;
  return (meta & ~UINT64_C(0xFFFF)) | lc;
}

___CONC_ALWAYS_INLINE uint64_t ___conc_afs_meta_priv_lo(uint64_t meta)
{
  return (meta >> 16) & UINT64_C(0xFFFF);
}

___CONC_ALWAYS_INLINE uint64_t ___conc_afs_meta_set_priv_lo(
    uint64_t meta,
    uint64_t priv_lo)
{
  uint64_t pl = (priv_lo >= UINT64_C(0xFFFF)) ? UINT64_C(0xFFFF) : priv_lo;
  return (meta & ~(UINT64_C(0xFFFF) << 16)) | (pl << 16);
}

___CONC_ALWAYS_INLINE uint64_t ___conc_afs_meta_dest_off(uint64_t meta)
{
  return (meta >> 32) & UINT64_C(0x7FFFFFFF);
}

___CONC_ALWAYS_INLINE int ___conc_afs_meta_single_worker(uint64_t meta)
{
  return (int)(meta >> 63);
}

/* Underflow-free card-map index bounds check for non-moving still vectors:
 * returns 1 iff slen >= still_body + bwords and idx < slen - still_body - bwords. */
___CONC_ALWAYS_INLINE int ___conc_still_card_in_bounds(
    uint64_t idx,
    uint64_t slen,
    uint64_t still_body,
    uint64_t bwords)
{
  if (slen < still_body)
    return 0;
  uint64_t avail = slen - still_body;
  if (avail < bwords)
    return 0;
  return (idx < (avail - bwords)) ? 1 : 0;
}

/* Word offset inside a still-vector trailing card bitmap via combined shift. */
___CONC_ALWAYS_INLINE uint64_t ___conc_still_card_word_index(
    uint64_t idx,
    unsigned int card_shift,
    unsigned int word_shift)
{
  unsigned int sh = card_shift + word_shift;
  return (sh >= 64u) ? UINT64_C(0) : (idx >> sh);
}

/* Bit offset inside the selected card-bitmap word (power-of-two word_bits). */
___CONC_ALWAYS_INLINE unsigned int ___conc_still_card_bit_index(
    uint64_t idx,
    unsigned int card_shift,
    unsigned int word_bits)
{
  if (card_shift >= 64u || word_bits == 0u)
    return 0u;
  return (unsigned int)((idx >> card_shift) & (uint64_t)(word_bits - 1u));
}

/* Unified remaining capacity across (source_words, destination_words, small_words)
 * relative to max_fix: returns -1 on negative/out-of-range inputs, else
 * max_fix - max(src_w, dst_w, small_w) >= 0 so 64-bit census fast paths track
 * one scalar decrement instead of three parallel overflow checks and live regs. */
___CONC_ALWAYS_INLINE int64_t ___conc_census_triple_budget(
    int64_t src_w,
    int64_t dst_w,
    int64_t small_w,
    int64_t max_fix)
{
  if (max_fix < INT64_C(0) ||
      src_w < INT64_C(0) || src_w > max_fix ||
      dst_w < INT64_C(0) || dst_w > max_fix ||
      small_w < INT64_C(0) || small_w > max_fix)
    return INT64_C(-1);
  int64_t hi = (src_w >= dst_w) ? src_w : dst_w;
  if (small_w > hi)
    hi = small_w;
  return max_fix - hi;
}

/* Exact fast-path triple addition guard using remaining budget. */
___CONC_ALWAYS_INLINE int ___conc_census_budget_fits(
    int64_t add_w,
    int64_t rem)
{
  return (add_w >= INT64_C(0) && rem >= INT64_C(0) && add_w <= rem) ? 1 : 0;
}

/* Non-negative delta consumed between initial and current census budget. */
___CONC_ALWAYS_INLINE int64_t ___conc_census_budget_used(
    int64_t init_rem,
    int64_t cur_rem)
{
  return (init_rem >= INT64_C(0) && cur_rem >= INT64_C(0) && init_rem >= cur_rem)
    ? (init_rem - cur_rem)
    : INT64_C(0);
}

/* 64-bit circular rotate-right of non-empty GC worker steal bitmask so cyclic
 * probing starting at `rot` reduces from two loops (hi/lo) to one ctz loop. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_steal_ror64(
    uint64_t mask,
    unsigned int rot)
{
  unsigned int r = rot & 63u;
  return (r == 0u) ? mask : ((mask >> r) | (mask << (64u - r)));
}

/* Inverse victim worker index (mod 64) for trailing-zero position `tz` in a
 * mask rotated right by `rot`. */
___CONC_ALWAYS_INLINE unsigned int ___conc_scan_steal_victim64(
    unsigned int rot,
    unsigned int tz)
{
  return (rot + tz) & 63u;
}

#define ___CONC_STILL_FLAG_ALL_CARDS_DIRTY UINT64_C(64)

/* Overflow- and shift-UB-safe full-bitmap mask for single-word card-map still
 * objects (`1 <= ceil(payload_cap / 2^card_shift_words) <= word_bits`).
 * Returns 0 on invalid arguments or multi-word bitmaps so callers stay on the
 * exact per-card bitmap path. */
___CONC_ALWAYS_INLINE uint64_t ___conc_still_card_full_mask_w1(
    uint64_t payload_cap,
    unsigned int card_shift_words,
    unsigned int word_bits)
{
  uint64_t num_cards;
  if (payload_cap == UINT64_C(0) || card_shift_words >= 63u ||
      word_bits == 0u || word_bits > 64u)
    return UINT64_C(0);
  num_cards = ((payload_cap - UINT64_C(1)) >> card_shift_words) + UINT64_C(1);
  if (num_cards > (uint64_t)word_bits)
    return UINT64_C(0);
  if (num_cards == UINT64_C(64))
    return ~UINT64_C(0);
  return (UINT64_C(1) << (unsigned int)num_cards) - UINT64_C(1);
}

/* Returns 1 iff single-word still card bitmap word 0 has every valid card bit
 * `[0, num_cards)` already set to 1. */
___CONC_ALWAYS_INLINE int ___conc_still_card_word0_all_dirty(
    uint64_t cword,
    uint64_t payload_cap,
    unsigned int card_shift_words,
    unsigned int word_bits)
{
  uint64_t mask = ___conc_still_card_full_mask_w1(
    payload_cap, card_shift_words, word_bits);
  return (mask != UINT64_C(0) && (cword & mask) == mask) ? 1 : 0;
}

/* Fast-path generational write-barrier elision predicate for mature still
 * objects requiring no trailing card-bitmap read: both per-processor escape
 * flags are already raised, the still object is mature and dirty, and either
 * has no card bitmap or has every valid card already marked dirty. */
___CONC_ALWAYS_INLINE int ___conc_still_wb_all_cards_dirty_fast(
    int local_young_escaped,
    int local_still_escaped,
    uint64_t sflags)
{
  if (local_young_escaped == 0 || local_still_escaped == 0)
    return 0;
  if ((sflags & ___CONC_STILL_FLAG_YOUNG) != UINT64_C(0))
    return 0;
  if ((sflags & ___CONC_STILL_FLAG_DIRTY) == UINT64_C(0))
    return 0;
  return ((sflags & ___CONC_STILL_FLAG_CARD_MAP) == UINT64_C(0) ||
          (sflags & ___CONC_STILL_FLAG_ALL_CARDS_DIRTY) != UINT64_C(0))
    ? 1
    : 0;
}

/* Extended secondary 2-slot lookup over `mature_skip_bases_[2..3]` during
 * Minor GC scanning/marking: returns 1 on m2 hit, 2 on m3 hit, or 0 on miss. */
___CONC_ALWAYS_INLINE unsigned int ___conc_scan_mskip_ext2_lookup(
    uint64_t hdr_addr,
    uint64_t m2,
    uint64_t m3,
    uint64_t half_bytes)
{
  if (half_bytes == UINT64_C(0))
    return 0u;
  if (m2 != UINT64_C(0) && (hdr_addr - m2) < half_bytes)
    return 1u;
  if (m3 != UINT64_C(0) && (hdr_addr - m3) < half_bytes)
    return 2u;
  return 0u;
}

/* Updated `mature_skip_bases_[2]` when promoting `resolved` into slot `[0]`
 * (and prior `[0]` into slot `[1]`): clears on epoch change and prevents
 * duplicate entries matching `resolved`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_mskip_ext_next_m2(
    int epoch_match,
    uint64_t prev_m1,
    uint64_t prev_m2,
    uint64_t resolved)
{
  if (epoch_match == 0)
    return UINT64_C(0);
  if (prev_m1 != UINT64_C(0) && prev_m1 != resolved)
    return prev_m1;
  return (prev_m2 != resolved) ? prev_m2 : UINT64_C(0);
}

/* Updated `mature_skip_bases_[3]` paired with `___conc_scan_mskip_ext_next_m2`:
 * clears on epoch change and keeps exact duplicate-free 4-entry LRU rotation. */
___CONC_ALWAYS_INLINE uint64_t ___conc_scan_mskip_ext_next_m3(
    int epoch_match,
    uint64_t prev_m1,
    uint64_t prev_m2,
    uint64_t prev_m3,
    uint64_t resolved)
{
  if (epoch_match == 0)
    return UINT64_C(0);
  if (prev_m1 != UINT64_C(0) && prev_m1 != resolved)
    {
      if (prev_m2 != UINT64_C(0) && prev_m2 != resolved && prev_m2 != prev_m1)
        return prev_m2;
      return (prev_m3 != resolved && prev_m3 != prev_m1) ? prev_m3 : UINT64_C(0);
    }
  return (prev_m3 != resolved && prev_m3 != prev_m2) ? prev_m3 : UINT64_C(0);
}

/* Compact secondary 2-slot mature-skip base resolver: returns `m2` on slot-2
 * hit, `m3` on slot-3 hit, or `0` on miss (unifying mark and census cold probes). */
___CONC_ALWAYS_INLINE uint64_t ___conc_mskip_ext2_hit_base(
    uint64_t hdr_addr,
    uint64_t m2,
    uint64_t m3,
    uint64_t half_bytes)
{
  unsigned int hit = ___conc_scan_mskip_ext2_lookup(hdr_addr, m2, m3, half_bytes);
  if (hit == 1u)
    return m2;
  if (hit == 2u)
    return m3;
  return UINT64_C(0);
}

/* Exact delta for global active-SATB VM counter across STW phase transitions:
 *   0 -> 1 (entering ___GC_MAJOR_MARKING): +1
 *   1 -> 0 (leaving  ___GC_MAJOR_MARKING): -1
 *   0 -> 0 or 1 -> 1                     :  0 */
___CONC_ALWAYS_INLINE int ___conc_satb_vm_delta(
    int prev_marking,
    int next_marking)
{
  int p = (prev_marking != 0) ? 1 : 0;
  int n = (next_marking != 0) ? 1 : 0;
  return n - p;
}

/* Zero-TLS GCHT read-barrier pre-filter: returns 1 iff `result` is heap
 * allocated AND at least one VM is currently inside STW-synchronized SATB
 * marking. Immediates and SATB-idle rounds skip ___PSTATE TLS lookup. */
___CONC_ALWAYS_INLINE int ___conc_gcht_satb_needed(
    int result_is_mem_alloc,
    int64_t satb_active_vms)
{
  return (result_is_mem_alloc != 0 && satb_active_vms > 0) ? 1 : 0;
}

/* O(M + n) adaptive copy-worker sizing for census-free fast Major GC:
 * derives worker demand from bounded section/stack usage and still occupancy
 * without serial full-graph census, clamping to [min_required_w, w]. */
___CONC_ALWAYS_INLINE int ___conc_major_fast_target_w(
    int w,
    uint64_t upper_small,
    uint64_t occupied_still,
    uint64_t half_cap,
    int min_required_w)
{
  uint64_t copy_demand;
  uint64_t still_demand;
  uint64_t demand;
  int target;
  int floor_w;
  if (w <= 1)
    return (w < 1) ? 1 : w;
  floor_w = (min_required_w < 1) ? 1 : ((min_required_w > w) ? w : min_required_w);
  copy_demand = UINT64_C(1) + ((half_cap > UINT64_C(0)) ? (upper_small / half_cap) : UINT64_C(0));
  still_demand = (occupied_still > UINT64_C(0) && half_cap > UINT64_C(0))
                   ? (UINT64_C(1) + (occupied_still / half_cap))
                   : UINT64_C(0);
  demand = (still_demand > copy_demand) ? still_demand : copy_demand;
  if (demand >= (uint64_t)w)
    target = w;
  else
    target = (int)demand;
  if (target < floor_w)
    target = floor_w;
  return target;
}

/* Overflow-safe admission predicate for O(M + n) census-free Major GC:
 * requires fast validation, stack bound, non-negative counts, and
 * n + want_yh + k_upper <= pool_budget without signed overflow. */
___CONC_ALWAYS_INLINE int ___conc_major_fast_admit(
    int n,
    int want_yh,
    int k_upper,
    int pool_budget,
    int fast_ok,
    int max_stack_ok)
{
  int rem;
  if (!fast_ok || !max_stack_ok)
    return 0;
  if (n < 1 || want_yh < 0 || k_upper < 0 || pool_budget < 0)
    return 0;
  if (k_upper > pool_budget)
    return 0;
  rem = pool_budget - k_upper;
  if (n > rem)
    return 0;
  rem -= n;
  return (want_yh <= rem) ? 1 : 0;
}

/* Lock-free permanent symkey table reader helpers:
 *   - 2 disjoint tables: 0 = symbol, 1 = keyword
 *   - Seqlock resize version: even => no resize in progress, odd => resizing
 *   - Bounded chain walk step limit guarantees termination even if a concurrent
 *     resize temporarily relinks NEXT pointers mid-walk (falls back to gate)
 *   - Hit on a published permanent symkey is permanently valid (immutable hash
 *     and permanent name string; symbols are never uninterned). */
#define ___CONC_SYMKEY_LF_MAX_STEPS 64u

/* Permanent-object write-barrier inline-cache admissibility:
 * ___PERM objects (such as processor_scmobj and vm_scmobj) never become mature
 * or still and are always scanned as GC roots, so once both local-nursery
 * escape flags are latched they may safely occupy wb_young_lo_/wb_young_span_
 * (SATB pre-store checks execute prior to wb_young_lo_ in the inline macro,
 * and SATB value filtering already skips permanent objects). */
___CONC_ALWAYS_INLINE int ___conc_wb_perm_cache_admissible(
    int is_perm,
    int local_young_escaped,
    int local_still_escaped)
{
  return (is_perm != 0 && local_young_escaped != 0 && local_still_escaped != 0) ? 1 : 0;
}

/* Returns 1 iff every card in a mature still-object card strip is dirty
 * (`mask != 0 && word == mask`) and the strip start `slo` lies within `cur_words`,
 * allowing a single contiguous `mark_array` call without per-bit `ctz` peeling. */
___CONC_ALWAYS_INLINE int ___conc_still_strip_full_mask_valid(
    uint64_t word,
    uint64_t mask,
    uint64_t slo,
    uint64_t cur_words)
{
  return (mask != UINT64_C(0) && word == mask && slo < cur_words) ? 1 : 0;
}

/* Overflow-safe clamped end word index `min(card_hi << card_shift_words, cur_words)`
 * for the contiguous full-mask mature still-object card strip fast path. */
___CONC_ALWAYS_INLINE uint64_t ___conc_still_strip_full_end(
    uint64_t card_hi,
    unsigned int card_shift_words,
    uint64_t cur_words)
{
  if (card_shift_words >= 64u)
    return cur_words;
  if (card_hi > (UINT64_MAX >> card_shift_words))
    return cur_words;
  {
    uint64_t shi = card_hi << card_shift_words;
    return (shi < cur_words) ? shi : cur_words;
  }
}

/* Exact SATB Initial Mark snapshot address filter shared by
 * `gc_satb_barrier_val_leaf` and lock-free concurrent dequeue paths.
 * Returns 0 for local young nursery and cached young addresses; returns 1 iff
 * the object lies in the STW-frozen mature range or major still-object range. */
___CONC_ALWAYS_INLINE int ___conc_satb_addr_in_snapshot(
    uint64_t hdr_a,
    uint64_t body_a,
    uint64_t still_a,
    uint64_t young_lo,
    uint64_t young_hi,
    uint64_t wb_young_lo,
    uint64_t wb_young_span,
    int64_t mature_count,
    uint64_t mature_lo,
    uint64_t mature_span,
    uint64_t still_count,
    uint64_t still_lo,
    uint64_t still_span)
{
  if ((hdr_a - young_lo) < (young_hi - young_lo))
    return 0;
  if ((body_a - wb_young_lo) < wb_young_span)
    return 0;
  if (mature_count > INT64_C(0) && (hdr_a - mature_lo) < mature_span)
    return 1;
  if (still_count > UINT64_C(0) && still_span != UINT64_C(0) &&
      (still_a - still_lo) < still_span)
    return 1;
  return 0;
}

/* Fused concurrent-dequeue SATB shading predicate: skips immediately when
 * SATB is inactive or `val` is immediate, and otherwise filters out young and
 * out-of-snapshot addresses inline before invoking the cold shading host. */
___CONC_ALWAYS_INLINE int ___conc_satb_conc_fast_needed(
    int satb_active,
    int mem_allocated,
    uint64_t hdr_a,
    uint64_t body_a,
    uint64_t still_a,
    uint64_t young_lo,
    uint64_t young_hi,
    uint64_t wb_young_lo,
    uint64_t wb_young_span,
    int64_t mature_count,
    uint64_t mature_lo,
    uint64_t mature_span,
    uint64_t still_count,
    uint64_t still_lo,
    uint64_t still_span)
{
  if (!satb_active || !mem_allocated)
    return 0;
  return ___conc_satb_addr_in_snapshot(
      hdr_a, body_a, still_a,
      young_lo, young_hi,
      wb_young_lo, wb_young_span,
      mature_count, mature_lo, mature_span,
      still_count, still_lo, still_span);
}

___CONC_ALWAYS_INLINE unsigned int ___conc_symkey_table_bucket(int is_keyword)
{
  return (is_keyword != 0) ? 1u : 0u;
}

___CONC_ALWAYS_INLINE int ___conc_symkey_seq_readable(uint64_t seq)
{
  return ((seq & UINT64_C(1)) == UINT64_C(0)) ? 1 : 0;
}

___CONC_ALWAYS_INLINE unsigned int ___conc_symkey_chain_bucket_index(
    uint64_t hash_val,
    unsigned int num_buckets)
{
  if (num_buckets == 0u)
    return 0u;
  return (unsigned int)(hash_val % (uint64_t)num_buckets) + 1u;
}

___CONC_ALWAYS_INLINE int ___conc_symkey_lf_step_allowed(
    unsigned int step,
    unsigned int max_steps)
{
  return (step < max_steps) ? 1 : 0;
}

___CONC_ALWAYS_INLINE int ___conc_symkey_cache_hit(
    int cand_nonnull,
    int hash_eq,
    int name_eq)
{
  return (cand_nonnull != 0 && hash_eq != 0 && name_eq != 0) ? 1 : 0;
}

/* Exact snapshot-aware movable SATB logging gate: returns 1 iff the object
 * resides in an active non-static mature section of the current major epoch
 * strictly below `snapshot_words` (excluding allocate-black post-snapshot
 * objects) and its monotone mark bit is still 0 (not yet shaded). Rejects
 * cross-core young movable objects (`sec_found == 0`), static-gen sections,
 * post-snapshot promotions, stale-epoch sections, and already-marked mature
 * objects before polluting `satb_buf_`. */
___CONC_ALWAYS_INLINE int ___conc_satb_movable_needs_log(
    int sec_found,
    int sec_static_gen,
    uint64_t off_words,
    uint64_t snapshot_words,
    uint64_t sec_mark_epoch,
    uint64_t vm_mark_epoch,
    uint64_t mark_word,
    unsigned int mark_bit_idx)
{
  if (sec_found == 0 || sec_static_gen != 0)
    return 0;
  if (off_words >= snapshot_words || sec_mark_epoch != vm_mark_epoch)
    return 0;
  if (mark_bit_idx >= 64u)
    return 1;
  return ((mark_word & (UINT64_C(1) << mark_bit_idx)) == UINT64_C(0)) ? 1 : 0;
}

/* Exact snapshot-aware mature-still SATB logging gate: returns 1 iff `still_found`
 * is non-zero and neither the young flag nor the current epoch's monotone major
 * mark bit is already set in `still_flags`. */
___CONC_ALWAYS_INLINE int ___conc_satb_still_needs_log(
    int still_found,
    uint64_t still_flags,
    uint64_t young_flag,
    uint64_t mark_bit)
{
  if (still_found == 0)
    return 0;
  return ((still_flags & (young_flag | mark_bit)) == UINT64_C(0)) ? 1 : 0;
}

/* Disjoint movable-vs-still exact SATB decision: mature movable sections and
 * still objects occupy strictly disjoint virtual address spaces, so a mature
 * section hit (`sec_found != 0`) bypasses still-table lookup completely, while
 * a miss (`sec_found == 0`) requires logging iff it is an unmarked mature still
 * object (rejecting cross-core young nursery objects with zero false negatives). */
___CONC_ALWAYS_INLINE int ___conc_satb_exact_filter_decision(
    int sec_found,
    int movable_needs_log,
    int still_needs_log)
{
  if (sec_found != 0)
    return (movable_needs_log != 0) ? 1 : 0;
  return (still_needs_log != 0) ? 1 : 0;
}

/* Address-only 4096-bit (64 x 64-bit word) blocked Bloom filter for the frozen
 * STW mature-still snapshot table. Each pointer hashes to a single 64-bit word
 * and two bit positions within that word, rejecting non-still addresses (such
 * as cross-core young nursery objects whose virtual addresses fall inside
 * [major_still_lo_, major_still_lo_ + major_still_span_)) in one read-only L1
 * load with zero object-header dereferences and zero false negatives. */
#define ___CONC_STILL_BLOOM_WORDS 64u

___CONC_ALWAYS_INLINE uint64_t ___conc_still_bloom_hash(uint64_t addr)
{
  return (addr >> 3) * UINT64_C(0x9E3779B97F4A7C15);
}

___CONC_ALWAYS_INLINE unsigned int ___conc_still_bloom_word_idx(uint64_t h)
{
  return (unsigned int)((h >> 58) & UINT64_C(63));
}

___CONC_ALWAYS_INLINE uint64_t ___conc_still_bloom_mask(uint64_t h)
{
  unsigned int b1 = (unsigned int)((h >> 52) & UINT64_C(63));
  unsigned int b2 = (unsigned int)((h >> 46) & UINT64_C(63));
  return (UINT64_C(1) << b1) | (UINT64_C(1) << b2);
}

___CONC_ALWAYS_INLINE int ___conc_still_bloom_may_contain(
    uint64_t bloom_word,
    uint64_t mask)
{
  return ((bloom_word & mask) == mask) ? 1 : 0;
}

/* Address-only 4096-bit (64 x 64-bit word) blocked Bloom filter over 256 KiB
 * virtual address blocks for the STW-frozen mature msection snapshot table.
 * Each mature active half [sec_lo, sec_lo + half_bytes - 1] inserts every
 * covering block index b in [sec_lo >> 18, (sec_lo + half_bytes - 1) >> 18],
 * guaranteeing zero false negatives for any address width or section size
 * while rejecting cross-core young nursery addresses in one read-only L1 load
 * with zero header dereferences. */
#define ___CONC_MATURE_BLOOM_WORDS 64u
#define ___CONC_MATURE_BLOOM_SHIFT 18u

___CONC_ALWAYS_INLINE uint64_t ___conc_mature_bloom_block(uint64_t addr)
{
  return addr >> ___CONC_MATURE_BLOOM_SHIFT;
}

___CONC_ALWAYS_INLINE uint64_t ___conc_mature_bloom_hash(uint64_t block)
{
  return block * UINT64_C(0x9E3779B97F4A7C15);
}

___CONC_ALWAYS_INLINE unsigned int ___conc_mature_bloom_word_idx(uint64_t h)
{
  return (unsigned int)((h >> 58) & UINT64_C(63));
}

___CONC_ALWAYS_INLINE uint64_t ___conc_mature_bloom_mask(uint64_t h)
{
  unsigned int b1 = (unsigned int)((h >> 52) & UINT64_C(63));
  unsigned int b2 = (unsigned int)((h >> 46) & UINT64_C(63));
  return (UINT64_C(1) << b1) | (UINT64_C(1) << b2);
}

___CONC_ALWAYS_INLINE int ___conc_mature_bloom_may_contain(
    uint64_t bloom_word,
    uint64_t mask)
{
  return ((bloom_word & mask) == mask) ? 1 : 0;
}

/* Single-source-of-truth per-processor SATB seen-table slot index and epoch-
 * gated duplicate check shared between the runtime SATB barrier and lock-free
 * concurrent structure cold filters. */
___CONC_ALWAYS_INLINE unsigned int ___conc_satb_seen_idx(
    uint64_t body_a,
    unsigned int seen_cap_mask)
{
  return (unsigned int)(((body_a >> 4) ^ (body_a >> 13)) & (uint64_t)seen_cap_mask);
}

___CONC_ALWAYS_INLINE int ___conc_satb_seen_hit(
    int has_buf,
    uint64_t seen_ep,
    uint64_t major_ep,
    uint64_t seen_val,
    uint64_t obj_val)
{
  return (has_buf != 0 && seen_ep == major_ep && seen_val == obj_val) ? 1 : 0;
}

/* Dual address-only snapshot Bloom conjunction: an address requires exact STW
 * table lookup iff either (it lies in the mature bounding box AND hits the
 * mature-block Bloom filter) or (it lies in the still bounding box AND hits
 * the mature-still Bloom filter). */
___CONC_ALWAYS_INLINE int ___conc_satb_dual_bloom_needed(
    int mature_in_box,
    int mature_bloom_hit,
    int still_in_box,
    int still_bloom_hit)
{
  if (mature_in_box != 0 && mature_bloom_hit != 0)
    return 1;
  if (still_in_box != 0 && still_bloom_hit != 0)
    return 1;
  return 0;
}

/* Complete-chunk mature-miss dispatch with active evacuating young-source MRU
 * short-circuit: when fast minor mature-skip is active and `hdr_addr` lies
 * inside the worker's already-verified evacuating source half `[young_lo,
 * young_lo + half_bytes)`, it is disjoint from all non-evacuating mature
 * sections and skips the cold radix probe (returns 0). */
___CONC_ALWAYS_INLINE unsigned int ___conc_scan_mature_miss_action_with_young(
    int fast_m_active,
    uint64_t hdr_addr,
    uint64_t young_lo,
    uint64_t half_bytes,
    uint64_t fast_m_lo,
    uint64_t fast_m_span,
    int major_marking,
    int major_in_span)
{
  if (fast_m_active != 0)
    {
      if (young_lo != UINT64_C(0) && (hdr_addr - young_lo) < half_bytes)
        return 0u;
      return ((hdr_addr - fast_m_lo) < fast_m_span) ? 1u : 0u;
    }
  return (major_marking != 0 && major_in_span != 0) ? 2u : 0u;
}

/* Remembered-set young-source MRU short-circuit: skips mature radix probing
 * when `hdr_addr` falls inside the worker's verified evacuating source half. */
___CONC_ALWAYS_INLINE int ___conc_remset_young_skip_radix(
    uint64_t hdr_addr,
    uint64_t young_lo,
    uint64_t half_bytes)
{
  return (young_lo != UINT64_C(0) && (hdr_addr - young_lo) < half_bytes) ? 1 : 0;
}

/* Batched pre-filtered cell marking gate: all callers of `mark_cells_slow`
 * pre-filter non-evacuating mature pointers whenever fast minor mature-skip
 * is active, so initial batch entries (`is_tail_step == 0`) bypass redundant
 * mature-skip probing while unfiltered tail-marked children (`is_tail_step
 * != 0`) retain the full mature-skip filter. */
___CONC_ALWAYS_INLINE int ___conc_mark_cells_mature_check_needed(
    int is_tail_step,
    int fast_m_active)
{
  return (is_tail_step != 0 && fast_m_active != 0) ? 1 : 0;
}

/* In-card word offset extraction for inline monotonic card-start recording. */
___CONC_ALWAYS_INLINE unsigned int ___conc_gc_card_in_card_off(
    uint64_t coff,
    uint64_t card_words_mask)
{
  return (unsigned int)(coff & card_words_mask);
}

/* Single-source mature-radix Bloom gate: returns 0 (skip 3-level radix
 * traversal) iff the STW-frozen mature-block Bloom table is present and the
 * address's 256 KiB block misses its two Bloom bits; returns 1 conservatively
 * whenever the table is absent or the Bloom filter reports a possible hit. */
___CONC_ALWAYS_INLINE int ___conc_mature_radix_bloom_gate(
    int has_table,
    uint64_t bloom_word,
    uint64_t mask)
{
  if (has_table == 0)
    return 1;
  return ___conc_mature_bloom_may_contain(bloom_word, mask);
}

/* Unified young-source MRU bypass for complete-chunk mature-miss resolution:
 * both act == 1 (pure minor mature-skip) and act == 2 (minor GC while
 * concurrent major marking is active) can skip radix/black probes whenever
 * `hdr_addr` lies inside the worker's verified evacuating source half
 * `[young_lo, young_lo + half_bytes)`, which is strictly disjoint from all
 * non-evacuating mature sections. */
___CONC_ALWAYS_INLINE int ___conc_scan_mature_miss_young_bypass(
    unsigned int act,
    uint64_t hdr_addr,
    uint64_t young_lo,
    uint64_t half_bytes)
{
  if ((act != 1u && act != 2u) || young_lo == UINT64_C(0))
    return 0;
  return ((hdr_addr - young_lo) < half_bytes) ? 1 : 0;
}

/* Complete-chunk concurrent-major mature-skip decision (act == 2): returns 1
 * iff the resolved section is non-evacuating mature and either weak-ref
 * traversal is active (skipping all non-evacuating mature targets) or the
 * object is already marked black in the current major epoch. */
___CONC_ALWAYS_INLINE int ___conc_scan_act2_skip_decision(
    int traverse_weak,
    int sec_found,
    int sec_evacuating,
    int already_black)
{
  if (sec_found == 0 || sec_evacuating != 0)
    return 0;
  return (traverse_weak != 0 || already_black != 0) ? 1 : 0;
}

/* Exact 4-way per-processor SATB seen-table transition:
 *   0 = negative memoize in-place (needs_log == 0, epoch_match != 0)
 *   1 = negative reset seen-table + memoize (needs_log == 0, epoch_match == 0)
 *   2 = positive reset seen-table + log (needs_log != 0, epoch_match == 0)
 *   3 = positive log + memoize in-place (needs_log != 0, epoch_match != 0)
 * Memoizing settled negative filter results (already-black mature, static-gen,
 * post-snapshot allocate-black, or cross-core young) is sound across the full
 * major epoch because STW GCs reset `satb_seen_epoch_ = 0` on every processor,
 * mark bits are strictly monotonic (0 -> 1), and peer local nursery GCs only
 * allocate post-snapshot allocate-black objects. */
___CONC_ALWAYS_INLINE unsigned int ___conc_satb_seen_cache_action(
    int needs_log,
    int epoch_match)
{
  if (needs_log == 0)
    return (epoch_match != 0) ? 0u : 1u;
  return (epoch_match != 0) ? 3u : 2u;
}

/* Monotonicity predicate for negative SATB seen-table memoization across
 * concurrent peer local nursery collections: memoization is admissible iff the
 * processor shares the current STW major epoch and the address is neither an
 * unmarked pre-snapshot mature movable object nor an unmarked pre-snapshot
 * mature still object. */
___CONC_ALWAYS_INLINE int ___conc_satb_negative_memo_admissible(
    int stw_epoch_match,
    int unmarked_mature_movable,
    int unmarked_mature_still)
{
  return (stw_epoch_match != 0 &&
          unmarked_mature_movable == 0 &&
          unmarked_mature_still == 0) ? 1 : 0;
}

/* Sequential staged SATB pre-filter for lock-free concurrent structures:
 * rejects local young nursery, cached young, and epoch-valid seen-table hits
 * before evaluating the dual address-only mature/still Bloom conjunction. */
___CONC_ALWAYS_INLINE int ___conc_satb_conc_stage_filter(
    int local_young,
    int wb_young,
    int seen_hit,
    int mature_box,
    int mature_bloom_ok,
    int still_box,
    int still_bloom_ok)
{
  if (local_young != 0 || wb_young != 0 || seen_hit != 0)
    return 0;
  return ___conc_satb_dual_bloom_needed(
      mature_box, mature_bloom_ok, still_box, still_bloom_ok);
}

#endif /* ___CONC_GC_MEM_H */

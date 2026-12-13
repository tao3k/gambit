/* File: "_conc/kernel_rest.h" */

/* Fast movable allocators, NEON vector fill, rest/key dispatch, and SRFI-230 helpers. */

#ifndef ___CONC_KERNEL_REST_H
#define ___CONC_KERNEL_REST_H

#include "prologue.h"

/* Full bitmask covering nb_key in [1..64] keyword parameters without shift UB. */
static inline uint64_t ___conc_key_all_mask(unsigned int nb_key)
{
  if (nb_key == 0u)
    return UINT64_C(0);
  if (nb_key >= 64u)
    return ~UINT64_C(0);
  return (UINT64_C(1) << nb_key) - UINT64_C(1);
}

/* Cyclic next-keyword prediction index in [0..nb_key-1] for nb_key >= 1. */
static inline unsigned int ___conc_key_next_hint(unsigned int j, unsigned int nb_key)
{
  return (j + 1u < nb_key) ? (j + 1u) : 0u;
}

/* Total nursery + frame word demand for building rest_pairs cons cells (3 words
 * each on Gambit's boxed-pair layout) plus np parameter slots and extra_words. */
static inline int64_t ___conc_rest_grant_words(
    int64_t rest_pairs, int64_t np, int64_t extra_words)
{
  int64_t pairs_n = (rest_pairs > 0) ? rest_pairs : 0;
  return pairs_n * 3 + np + extra_words;
}

/* Lossless packing of (nb_req_opt, dsssl_flag) for fast-to-slow handoff in
 * handler_get_key_rest: nb_req_opt fits in 12 bits (0..4095) and dsssl_flag
 * is normalized to 0 or 1. */
static inline int64_t ___conc_rest_key_pack(int64_t nb_req_opt, int dsssl_flag)
{
  return ((int64_t)((uint64_t)nb_req_opt << 1u)) | (dsssl_flag ? 1 : 0);
}

static inline int64_t ___conc_rest_key_unpack_req(int64_t packed)
{
  return (int64_t)((uint64_t)packed >> 1u);
}

static inline int ___conc_rest_key_unpack_dsssl(int64_t packed)
{
  return (int)((uint64_t)packed & UINT64_C(1));
}

/* Return exact movable allocation word count in [subtyped_body, msection_biggest]
 * when a vector/string allocation qualifies for the zero-call nursery fast path,
 * or 0 if it must take the slow path (negative/overflow count or still object). */
static inline uint64_t ___conc_alloc_fast_words(
    int64_t nb_elems,
    uint64_t elem_size,
    uint64_t word_size,
    uint64_t subtyped_body,
    int align64,
    uint64_t max_bytes,
    uint64_t msection_biggest)
{
  if (nb_elems < 0 || elem_size == 0u || word_size == 0u)
    return 0u;
  if ((uint64_t)nb_elems > max_bytes / elem_size)
    return 0u;
  uint64_t bytes = (uint64_t)nb_elems * elem_size;
  uint64_t words = ((bytes + (word_size - 1u)) / word_size) + subtyped_body;
  if (word_size == 4u && align64)
    words++;
  if (words > msection_biggest)
    return 0u;
  return words;
}

/* Exact fast-path guard for public make-*vector / make-string constructors:
 * admits iff `k` is a non-negative fixnum and either `fill` is absent (default
 * fill) or `fill` satisfies the type's fast-path element predicate. */
static inline int ___conc_vec_make_fast_valid(
    int k_is_fixnum,
    int64_t k_val,
    int fill_absent,
    int fill_elem_ok)
{
  return (k_is_fixnum != 0 &&
          k_val >= 0 &&
          (fill_absent != 0 || fill_elem_ok != 0)) ? 1 : 0;
}

/* Exact pre-push stack slot demand for direct leaf rest/key hosts: computes
 * min(max(na, 0), max(max_arg_regs, 0)) + max(post_slots, 0) so bounds can be
 * verified before mutating `ctx->fp` or `ctx->r[]`, preserving zero-mutation
 * slow-path delegation on any failure. */
___CONC_ALWAYS_INLINE int64_t ___conc_rest_prepush_slots(
    int64_t na,
    int64_t max_arg_regs,
    int64_t post_slots)
{
  int64_t clamped_na = (na > 0) ? na : 0;
  int64_t clamped_regs = (max_arg_regs > 0) ? max_arg_regs : 0;
  int64_t pushed = (clamped_na <= clamped_regs) ? clamped_na : clamped_regs;
  int64_t extra = (post_slots > 0) ? post_slots : 0;
  return pushed + extra;
}

/* Classifies register-direct rest-argument marshalling for direct leaf hosts:
 *   0 = i >= max_arg_regs: build tail `max_arg_regs` pairs directly from
 *       `ctx->r[1..max_arg_regs]` with zero stack pushes (fp strictly rises)
 *   1 = na <= max_arg_regs && np <= max_arg_regs && i < max_arg_regs: all
 *       input and output args live in registers, zero stack pushes/reads
 *   2 = general push/pop fast path (na > max_arg_regs or np > max_arg_regs
 *       with i < max_arg_regs)
 *   3 = invalid or insufficient arguments (delegate to fallback host) */
___CONC_ALWAYS_INLINE unsigned int ___conc_rest_direct_mode(
    int64_t na,
    int64_t np,
    int64_t max_arg_regs)
{
  int64_t i;
  if (na < 0 || np < 1 || max_arg_regs < 1 || na < np - 1)
    return 3u;
  i = na - np + 1;
  if (i >= max_arg_regs)
    return 0u;
  if (na <= max_arg_regs && np <= max_arg_regs)
    return 1u;
  return 2u;
}

/* Conservative upfront heap word demand for single-check key-rest marshalling:
 * since `0 <= i <= k` always holds, reserving `3 * k + np + vec_body` words
 * before keyword parsing upper-bounds `___conc_rest_grant_words(i, np, vec_body)`
 * and eliminates the duplicate post-parse heap/stack grant check. */
___CONC_ALWAYS_INLINE int64_t ___conc_key_rest_upfront_words(
    int64_t k,
    int64_t np,
    int64_t vec_body)
{
  int64_t ck = (k > 0) ? k : 0;
  int64_t cnp = (np > 0) ? np : 0;
  int64_t cvb = (vec_body > 0) ? vec_body : 0;
  return ck * 3 + cnp + cvb;
}

/* Exact count of leading `key_vals` entries to push onto `fp` when the final
 * `min(nb_key, max_arg_regs - 1)` keyword values and `rest_param_list` are
 * placed directly into `ctx->r[1..max_arg_regs]` without bouncing through `fp`. */
___CONC_ALWAYS_INLINE int64_t ___conc_key_rest_direct_push_count(
    int64_t nb_key,
    int64_t max_arg_regs)
{
  int64_t direct_keys = (max_arg_regs > 1) ? (max_arg_regs - 1) : 0;
  if (nb_key <= direct_keys)
    return 0;
  return nb_key - direct_keys;
}

/* Register-only 1..2 keyword fast-path guard for direct key+rest entry host:
 * retains parsed keyword values in CPU registers without touching scratch memory. */
___CONC_ALWAYS_INLINE int ___conc_key_rest_reg2_eligible(
    int64_t nb_key,
    int64_t k)
{
  return (nb_key >= 1 && nb_key <= 2 && k >= 0) ? 1 : 0;
}

/* Algebraic sentinel match for 1..2 keyword fast path: caller sets
 * `kw1_sentinel = (nb_key == 2) ? kdp[2] : kw0`. Returns 0 for slot 0
 * (`key == kw0`), 1 for slot 1 (`key != kw0 && key == kw1_sentinel`, which is
 * algebraically unreachable when `nb_key == 1`), or -1 otherwise. */
___CONC_ALWAYS_INLINE int ___conc_key_rest_reg2_match_sentinel(
    uint64_t key,
    uint64_t kw0,
    uint64_t kw1_sentinel)
{
  if (key == kw0)
    return 0;
  if (key == kw1_sentinel)
    return 1;
  return -1;
}

/* Exact overflow-free remaining argument count for descending pair-pointer
 * keyword scanning after `consumed_pairs` pairs from `k` candidate slots. */
___CONC_ALWAYS_INLINE int64_t ___conc_key_rest_pair_rem(
    int64_t k,
    int64_t consumed_pairs)
{
  if (k <= 0)
    return 0;
  if (consumed_pairs <= 0)
    return k;
  if (consumed_pairs > (k >> 1))
    return k & 1;
  return k - (consumed_pairs * 2);
}

/* Eligibility predicate for register-direct zero-push 1..2 keyword+rest host:
 * when `nb_arg_regs == 3`, `nb_key in {1,2}`, `k >= 3`, and `dsssl_flag == 0`,
 * `fp` strictly rises by `k - 3` (zero writes below `fp`, zero stack-limit
 * check, and zero store-to-load forwarding stalls on `r[1..3]`). */
___CONC_ALWAYS_INLINE int ___conc_key_rest_zeropush_eligible(
    int64_t nb_key,
    int64_t k,
    int64_t dsssl_flag,
    int64_t nb_arg_regs)
{
  return (nb_arg_regs == 3 && nb_key >= 1 && nb_key <= 2 &&
          k >= 3 && dsssl_flag == 0) ? 1 : 0;
}

/* Exact count of candidate keyword/rest words already resident on the stack
 * (`fp_cur[0 .. m-1]`) before the trailing `nb_arg_regs` register arguments. */
___CONC_ALWAYS_INLINE int64_t ___conc_key_rest_zeropush_stk_words(
    int64_t k,
    int64_t nb_arg_regs)
{
  return (nb_arg_regs >= 0 && k >= nb_arg_regs) ? (k - nb_arg_regs) : 0;
}

/* Fused non-negative pair upper-bound check for a power-of-two-minus-one mask
 * (`mask = (1ULL << k) - 1`, e.g. 1023): evaluates `0 <= a <= mask && 0 <= b <= mask`
 * in a single bitwise OR and unsigned compare when `mask` has contiguous low 1-bits. */
___CONC_ALWAYS_INLINE int ___conc_rest_pow2_pair_in_range(
    int64_t a,
    int64_t b,
    uint64_t mask)
{
  return (a >= 0 && b >= 0 &&
          (((uint64_t)a | (uint64_t)b) <= mask)) ? 1 : 0;
}

/* Single-subtraction overflow-safe fast nursery window check for positive
 * allocation requests (`need_bytes > 0`): returns 1 iff `hp_addr != 0`,
 * `need_bytes <= span_bytes`, and `(hp_addr - lo_addr) <= span_bytes - need_bytes`
 * (which implies `(hp_addr - lo_addr) < span_bytes` whenever `need_bytes > 0`). */
___CONC_ALWAYS_INLINE int ___conc_rest_heap_window_ok(
    uint64_t hp_addr,
    uint64_t lo_addr,
    uint64_t span_bytes,
    uint64_t need_bytes)
{
  if (hp_addr == UINT64_C(0) || need_bytes == UINT64_C(0) || need_bytes > span_bytes)
    return 0;
  return ((hp_addr - lo_addr) <= (span_bytes - need_bytes)) ? 1 : 0;
}

/* Overflow-safe byte-offset guard for reading element `idx` of size `elem_size`
 * via strict-C23 `memcpy` from a potentially unaligned pointer/record array
 * within a buffer cap `max_bytes`. */
___CONC_ALWAYS_INLINE int ___conc_unaligned_ptr_elem_offset_valid(
    uint64_t idx,
    uint64_t elem_size,
    uint64_t max_bytes)
{
  if (elem_size == UINT64_C(0) || max_bytes < elem_size)
    return 0;
  return (idx <= (max_bytes - elem_size) / elem_size) ? 1 : 0;
}

/* Fused hot tail-3 rest-argument entry gate: returns 1 iff `np >= 1`,
 * `max_arg_regs >= 1`, `na >= np - 1`, `i = na - np + 1 >= max_arg_regs`,
 * and `((uint64_t)i | (uint64_t)np) <= mask` (for power-of-two-minus-one mask). */
___CONC_ALWAYS_INLINE int ___conc_rest_tail3_fast_eligible(
    int64_t na,
    int64_t np,
    int64_t max_arg_regs,
    uint64_t mask)
{
  int64_t i;
  if (na < 0 || np < 1 || max_arg_regs < 1 || na < np - 1)
    return 0;
  i = na - np + 1;
  if (i < max_arg_regs)
    return 0;
  return ((((uint64_t)i | (uint64_t)np) <= mask)) ? 1 : 0;
}

/* Missing-default bitmask for zero-push 1- or 2-keyword rest handlers:
 *   - `nb_key <= 0` -> 0
 *   - `nb_key == 1` -> bit 0 set iff `(seen_mask & 1u) == 0u`
 *   - `nb_key >= 2` -> `(~seen_mask) & 3u` (bits 0..1 for missing kw0/kw1).
 * Returning 0 keeps the descriptor pointer reload strictly off the hot path. */
___CONC_ALWAYS_INLINE unsigned int ___conc_key_rest_default_reload_mask(
    unsigned int seen_mask,
    int64_t nb_key)
{
  if (nb_key <= INT64_C(0))
    return 0u;
  if (nb_key == INT64_C(1))
    return ((seen_mask & 1u) == 0u) ? 1u : 0u;
  return (~seen_mask) & 3u;
}

/* Epilogue register-placement layout for zero-push 1- or 2-keyword rest
 * handlers so `nb_req_opt` reload stays strictly off the hot `nb_key == 2`
 * path:
 *   0 = two-keyword (`nb_key >= 2`: `r[1]=kv0, r[2]=kv1, r[3]=rest`)
 *   1 = one-keyword, zero req/opt (`nb_key == 1 && nb_req_opt == 0`)
 *   2 = one-keyword, nonzero req/opt (`nb_key == 1 && nb_req_opt != 0`)
 *   3 = out-of-domain (`nb_key <= 0`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_key_rest_finish_layout(
    int64_t nb_key,
    int64_t nb_req_opt)
{
  if (nb_key <= INT64_C(0))
    return 3u;
  if (nb_key >= INT64_C(2))
    return 0u;
  return (nb_req_opt == INT64_C(0)) ? 1u : 2u;
}

/* Algebraic pair-from-end tagging matching `___PAIR_FROM_END(end)`:
 * computes `(end_addr - ref_offset_bytes) + pair_tag` in wrap-safe unsigned
 * 64-bit arithmetic so pair pointer tagging preserves exact alignment tags
 * without coupling raw heap-cursor stores to tagged-pointer IV bases. */
___CONC_ALWAYS_INLINE uint64_t ___conc_rest_pair_tag_addr(
    uint64_t end_addr,
    uint64_t ref_offset_bytes,
    uint64_t pair_tag)
{
  return (end_addr - ref_offset_bytes) + pair_tag;
}

/* Fused exit predicate for register-direct 2-keyword + rest fast handler:
 * returns 1 iff nb_key == 2 and both keyword arguments were supplied so
 * neither default reload nor 1-keyword layout dispatch is required. */
___CONC_ALWAYS_INLINE int ___conc_key_rest_fast2_complete(
    unsigned int seen_mask,
    int64_t nb_key)
{
  return (nb_key == INT64_C(2) && (seen_mask & 3u) == 3u) ? 1 : 0;
}

/* Compact packing of (m, seen_mask, nb_key in {1,2}) into one 64-bit word so
 * outlined zero-push tail-3 rest builders fit strictly within register args:
 *   bits [1:0]  : seen_mask & 3
 *   bit  [2]    : 1 iff nb_key == 2 (0 encodes nb_key == 1)
 *   bits [19:4] : m & 0xFFFF (for m > 0, else 0). */
___CONC_ALWAYS_INLINE uint64_t ___conc_key_rest_pack_meta(
    int64_t m,
    unsigned int seen_mask,
    int64_t nb_key)
{
  uint64_t mm = (m > INT64_C(0)) ? ((uint64_t)m & UINT64_C(0xFFFF)) : UINT64_C(0);
  uint64_t sm = (uint64_t)(seen_mask & 3u);
  uint64_t k2 = (nb_key == INT64_C(2)) ? UINT64_C(4) : UINT64_C(0);
  return (mm << 4) | k2 | sm;
}

___CONC_ALWAYS_INLINE int64_t ___conc_key_rest_meta_m(uint64_t meta)
{
  return (int64_t)((meta >> 4) & UINT64_C(0xFFFF));
}

___CONC_ALWAYS_INLINE unsigned int ___conc_key_rest_meta_seen(uint64_t meta)
{
  return (unsigned int)(meta & UINT64_C(3));
}

___CONC_ALWAYS_INLINE int64_t ___conc_key_rest_meta_nb_key(uint64_t meta)
{
  return ((meta & UINT64_C(4)) != UINT64_C(0)) ? INT64_C(2) : INT64_C(1);
}

/* Unified fast-path memory-order code classifier matching two hot order
 * symbols plus omitted absent sentinel (-> 4, seq-cst), returning -1 for cold
 * or invalid order objects so callers merge all fast arms into one return. */
___CONC_ALWAYS_INLINE int ___conc_atomic_order_fast_code(
    uint64_t order,
    uint64_t sym0,
    uint64_t sym1,
    uint64_t absent_obj,
    int code0,
    int code1)
{
  if (order == sym0)
    return code0;
  if (order == sym1)
    return code1;
  if (order == absent_obj)
    return 4;
  return -1;
}

/* Positive odd remainder check for zero-push key-rest stack scanning. */
___CONC_ALWAYS_INLINE int ___conc_key_rest_is_odd_stk(int64_t rem_words)
{
  return (rem_words > INT64_C(0) &&
          (((uint64_t)rem_words & UINT64_C(1)) != UINT64_C(0))) ? 1 : 0;
}

/* First-seen keyword slot bit (1 or 2) when slot is in {0, 1} and unseen; else 0. */
___CONC_ALWAYS_INLINE unsigned int ___conc_key_rest_slot_first_bit(
    unsigned int seen_mask,
    int slot)
{
  if (slot != 0 && slot != 1)
    return 0u;
  unsigned int bit = 1u << (unsigned int)slot;
  return ((seen_mask & bit) == 0u) ? bit : 0u;
}

/* Fast-path memory-order classifier for atomic RMW operations matching the
 * three common explicit orders (acquire-release, release, relaxed) plus the
 * omitted absent sentinel (-> 4, seq-cst), returning -1 otherwise. */
___CONC_ALWAYS_INLINE int ___conc_atomic_rmw_order_fast_code(
    uint64_t order,
    uint64_t sym_acqrel,
    uint64_t sym_rel,
    uint64_t sym_rlx,
    uint64_t absent_obj)
{
  if (order == sym_acqrel)
    return 3;
  if (order == sym_rel)
    return 2;
  if (order == sym_rlx)
    return 0;
  if (order == absent_obj)
    return 4;
  return -1;
}

/* Overflow-free tight tail-3 rest-parameter fast-path predicate algebraically
 * equivalent to `___conc_rest_tail3_fast_eligible(na, np, 3, mask)` without
 * redundant `na < 0` or `na < np - 1` sequential branches. */
___CONC_ALWAYS_INLINE int ___conc_rest_tail3_fast_eligible_tight(
    int64_t na,
    int64_t np,
    uint64_t mask)
{
  uint64_t diff;
  uint64_t i_u;
  if (np < INT64_C(1) || na <= np)
    return 0;
  diff = (uint64_t)na - (uint64_t)np;
  if (diff < UINT64_C(2))
    return 0;
  i_u = diff + UINT64_C(1);
  return ((((uint64_t)np | i_u) <= mask)) ? 1 : 0;
}

/* Exact 8-element SIMD fill chunk count (`limit / 8`) for down-counted loops. */
___CONC_ALWAYS_INLINE uint64_t ___conc_vec_fill_chunks8(uint64_t limit)
{
  return limit >> 3u;
}

/* Exact scalar remainder element count (`limit % 8`) after 8-element chunks. */
___CONC_ALWAYS_INLINE uint64_t ___conc_vec_fill_tail8(uint64_t limit)
{
  return limit & UINT64_C(7);
}

/* Single-pass overflow-free key+rest entry dispatch classifier:
 *   0 = invalid / out-of-range (delegate to kernel fallback)
 *   1 = valid general wide fast path (`___rest_fast_get_key_rest_wide`)
 *   2 = register-direct zero-push path (`nb_key in {1,2}`, `k >= 3`, `dsssl_flag == 0`). */
___CONC_ALWAYS_INLINE unsigned int ___conc_key_rest_dispatch_mode(
    int64_t na,
    int64_t nb_req_opt,
    int64_t np,
    int64_t dsssl_flag,
    int64_t small_cap,
    uint64_t mask)
{
  uint64_t k_u;
  uint64_t nb_key_u;
  if (na < INT64_C(0) || nb_req_opt < INT64_C(0) ||
      np < INT64_C(2) || small_cap < INT64_C(1))
    return 0u;
  if (na < nb_req_opt || nb_req_opt >= np - INT64_C(1))
    return 0u;
  k_u = (uint64_t)na - (uint64_t)nb_req_opt;
  nb_key_u = (uint64_t)(np - INT64_C(1)) - (uint64_t)nb_req_opt;
  if ((k_u | (uint64_t)np) > mask || nb_key_u > (uint64_t)small_cap)
    return 0u;
  if (nb_key_u <= UINT64_C(2) && k_u >= UINT64_C(3) && dsssl_flag == INT64_C(0))
    return 2u;
  return 1u;
}

/* Exact 16-element (128-byte cache-line) SIMD fill chunk count (`limit / 16`). */
___CONC_ALWAYS_INLINE uint64_t ___conc_vec_fill_chunks16(uint64_t limit)
{
  return limit >> 4u;
}

/* Returns 1 iff a single 8-element SIMD middle chunk remains after 16-element chunks. */
___CONC_ALWAYS_INLINE uint64_t ___conc_vec_fill_has_chunk8(uint64_t limit)
{
  return (limit >> 3u) & UINT64_C(1);
}

/* Single-counter SIMD fill step predicate for 16-element (128-byte) chunks. */
___CONC_ALWAYS_INLINE int ___conc_vec_fill_has_chunk16(uint64_t rem)
{
  return (rem >= UINT64_C(16)) ? 1 : 0;
}

/* Single-counter SIMD fill predicate for a trailing 8-element middle chunk. */
___CONC_ALWAYS_INLINE int ___conc_vec_fill_has_chunk8_rem(uint64_t rem)
{
  return (rem >= UINT64_C(8)) ? 1 : 0;
}

/* Low-tag non-subtyped fast classifier: returns 1 iff `(raw_obj & tag_mask) !=
 * subtyped_tag`, proving `raw_obj` cannot be a subtyped keyword object. */
___CONC_ALWAYS_INLINE int ___conc_key_rest_non_subtyped_tag(
    uint64_t raw_obj,
    uint64_t tag_mask,
    uint64_t subtyped_tag)
{
  return ((raw_obj & tag_mask) != subtyped_tag) ? 1 : 0;
}

/* Certifies that a C-declared module satisfies whole-procedure host layout:
 * all raw c-declare forms carry `procedure-host`, zero c-initialize blocks,
 * only file-scope tag/object macros, and zero inline c-procs. */
___CONC_ALWAYS_INLINE int ___conc_srfi230_proc_host_eligible(
    int raw_decl_all_certified,
    int c_inits_empty,
    int c_objs_all_tag_or_obj,
    int c_procs_empty)
{
  return (raw_decl_all_certified != 0 &&
          c_inits_empty != 0 &&
          c_objs_all_tag_or_obj != 0 &&
          c_procs_empty != 0) ? 1 : 0;
}

/* Positive-domain rest-list grant bytes `(3 * i + np + vec_body) << word_shift`
 * for tail3-eligible calls (`i >= 3`, `np >= 1`, `(i | np) <= 1023`), eliminating
 * the redundant non-negative sign clamp on `i` while remaining identical to
 * `___conc_rest_grant_words(i, np, vec_body) << word_shift`. */
___CONC_ALWAYS_INLINE uint64_t ___conc_rest_tail3_grant_bytes(
    int64_t i,
    int64_t np,
    int64_t vec_body,
    unsigned int word_shift)
{
  uint64_t iu = (uint64_t)i;
  uint64_t npu = (uint64_t)np;
  uint64_t vbu = (uint64_t)vec_body;
  return ((iu * UINT64_C(3)) + npu + vbu) << word_shift;
}

/* Non-wrapping mapped heap-window admission check: for any non-null,
 * non-wrapping heap window `[fast_lo_b, fast_lo_b + fast_bytes]`
 * (`0 < fast_lo_b`, `fast_lo_b + fast_bytes <= UINT64_MAX`), `hp_u == 0`
 * wraps `(0 - fast_lo_b) > fast_bytes >= fast_bytes - req_bytes` and is
 * automatically rejected without a separate `hp_u != 0` branch. */
___CONC_ALWAYS_INLINE int ___conc_rest_heap_window_nonnull_ok(
    uint64_t hp_u,
    uint64_t fast_lo_b,
    uint64_t fast_bytes,
    uint64_t req_bytes)
{
  if (req_bytes == UINT64_C(0) || req_bytes > fast_bytes)
    return 0;
  return ((hp_u - fast_lo_b) <= (fast_bytes - req_bytes)) ? 1 : 0;
}

/* Exact alignment-aware nursery byte budget for a single movable flonum box:
 * on 64-bit (`word_size >= 8`), `___ALLOC_ALIGN64(1 + flonum_words)` consumes
 * `(1 + flonum_words) * word_size`; on 32-bit (`word_size < 8`), up to 1 extra
 * alignment pad word is reserved (`(2 + flonum_words) * word_size`). Returns 0
 * on invalid zero arguments or uint64 overflow. */
___CONC_ALWAYS_INLINE uint64_t ___conc_f64_fast_alloc_bytes(
    uint64_t flonum_words,
    uint64_t word_size)
{
  uint64_t hdr_and_pad;
  uint64_t words;
  if (flonum_words == UINT64_C(0) || word_size == UINT64_C(0))
    return UINT64_C(0);
  hdr_and_pad = (word_size < UINT64_C(8)) ? UINT64_C(2) : UINT64_C(1);
  if (flonum_words > (UINT64_MAX - hdr_and_pad))
    return UINT64_C(0);
  words = flonum_words + hdr_and_pad;
  if (words > (UINT64_MAX / word_size))
    return UINT64_C(0);
  return words * word_size;
}

/* Overflow-free nursery bump-allocation fit check: returns 1 iff
 * `req_bytes > 0`, `hp_u < lim_u`, and `(lim_u - hp_u) >= req_bytes`. */
___CONC_ALWAYS_INLINE int ___conc_f64_fast_alloc_fits(
    uint64_t hp_u,
    uint64_t lim_u,
    uint64_t req_bytes)
{
  if (req_bytes == UINT64_C(0) || hp_u >= lim_u)
    return 0;
  return ((lim_u - hp_u) >= req_bytes) ? 1 : 0;
}

#endif /* ___CONC_KERNEL_REST_H */

;;;============================================================================

;;; File: "concurrent.scm"

;;; Lock-Free SMP Concurrent Data Structures built directly on C23 atomic
;;; operations and Gambit SMP GC write barriers, with pure-Scheme fallback
;;; when interpreted without precompiled C modules.

(##supply-module gambit/concurrent)

(##namespace ("gambit/concurrent#"))
(##include "~~lib/gambit/prim/prim#.scm")
(##include "~~lib/_gambit#.scm")
(##namespace ("" error))
(##include "~~lib/srfi/230/230#.scm")
(##include "concurrent#.scm")

(declare (extended-bindings))
(declare (not safe))
(declare (block))

(##define-macro (macro-if-c-compiled then-expr else-expr)
  (let ((co (##global-var-ref (##make-global-var '##compilation-options))))
    (if (and (##not (##unbound? co))
             (let ((t (##assq 'target co)))
               (or (##not t) (##eq? (##cadr t) 'C))))
        then-expr
        else-expr)))

(macro-if-c-compiled
 (c-declare
  "#include <stdint.h>
#include <string.h>
#if defined(__aarch64__) && defined(__ARM_NEON)
#include <arm_neon.h>
#endif
#include \"../../_conc/futex.h\"
#include \"../../_conc/kernel_rest.h\"
#include \"../../_conc/gc_mem.h\"
#include \"../../_conc/concurrent_ds.h\"
#if defined(__APPLE__) && defined(__has_include)
#if __has_include(<os/os_sync_wait_on_address.h>)
#include <os/os_sync_wait_on_address.h>
#define ___CONC_WP_DARWIN_FUTEX 1
#endif
#elif defined(__linux__)
#include <limits.h>
#include <linux/futex.h>
#include <sys/syscall.h>
#include <unistd.h>
#define ___CONC_WP_LINUX_FUTEX 1
#endif

#if defined(__GNUC__) || defined(__clang__)
#define ___CONC_NOINLINE __attribute__((noinline))
#define ___CONC_COLD __attribute__((cold))
#else
#define ___CONC_NOINLINE
#define ___CONC_COLD
#endif

static inline void conc_wp_futex_wait_u32(___VOLATILE uint32_t *addr, uint32_t expected)
{
#if defined(___CONC_WP_DARWIN_FUTEX)
  (void)os_sync_wait_on_address_with_timeout(
    ___CAST(void*, ___CAST(uintptr_t, addr)),
    ___CAST(uint64_t, expected),
    sizeof(uint32_t),
    OS_SYNC_WAIT_ON_ADDRESS_NONE,
    OS_CLOCK_MACH_ABSOLUTE_TIME,
    UINT64_C(5000000));
#elif defined(___CONC_WP_LINUX_FUTEX)
  struct timespec ts;
  ts.tv_sec = 0;
  ts.tv_nsec = 5000000;
  (void)syscall(SYS_futex, ___CAST(void*, ___CAST(uintptr_t, addr)),
                FUTEX_WAIT_PRIVATE, expected, &ts, 0, 0);
#else
  (void)addr; (void)expected;
  ___THREAD_YIELD();
#endif
}

static inline void conc_wp_futex_wake_one_u32(___VOLATILE uint32_t *addr)
{
#if defined(___CONC_WP_DARWIN_FUTEX)
  (void)os_sync_wake_by_address_any(
    ___CAST(void*, ___CAST(uintptr_t, addr)),
    sizeof(uint32_t),
    OS_SYNC_WAKE_BY_ADDRESS_NONE);
#elif defined(___CONC_WP_LINUX_FUTEX)
  (void)syscall(SYS_futex, ___CAST(void*, ___CAST(uintptr_t, addr)),
                FUTEX_WAKE_PRIVATE, 1, 0, 0, 0);
#else
  (void)addr;
#endif
}

static inline void conc_wp_futex_wake_all_u32(___VOLATILE uint32_t *addr)
{
#if defined(___CONC_WP_DARWIN_FUTEX)
  (void)os_sync_wake_by_address_all(
    ___CAST(void*, ___CAST(uintptr_t, addr)),
    sizeof(uint32_t),
    OS_SYNC_WAKE_BY_ADDRESS_NONE);
#elif defined(___CONC_WP_LINUX_FUTEX)
  (void)syscall(SYS_futex, ___CAST(void*, ___CAST(uintptr_t, addr)),
                FUTEX_WAKE_PRIVATE, INT_MAX, 0, 0, 0);
#else
  (void)addr;
#endif
}

/* Single-step M:N-safe Dekker park: returns the new epoch [0..65535] if epoch
 * advanced, or -1 if the caller should cooperatively yield (when np <= 1,
 * parked_count >= np so at least one OS processor stays awake for green threads,
 * or after the bounded 5ms OS futex slice). */
static ___CONC_NOINLINE int32_t conc_wp_park_step
   (___processor_state ___ps,
    ___VOLATILE uint32_t *word,
    uint32_t expected_epoch,
    uint32_t np)
{
  uint32_t exp = expected_epoch & 0xffffu;
  uint32_t snap = __atomic_fetch_add(word, 1u, __ATOMIC_SEQ_CST);
  uint32_t cur = snap + 1u;
  if (((cur >> 16) & 0xffffu) != exp) {
    __atomic_fetch_sub(word, 1u, __ATOMIC_SEQ_CST);
    return (int32_t)((cur >> 16) & 0xffffu);
  }
  if (np <= 1u || (cur & 0xffffu) >= np) {
    __atomic_fetch_sub(word, 1u, __ATOMIC_SEQ_CST);
    return -1;
  }
  ___BEGIN_BLOCKING_FFI_PS(___ps);
  cur = __atomic_load_n(word, __ATOMIC_ACQUIRE);
  if (((cur >> 16) & 0xffffu) == exp) {
    conc_wp_futex_wait_u32(word, cur);
    cur = __atomic_load_n(word, __ATOMIC_ACQUIRE);
  }
  ___END_BLOCKING_FFI_PS(___ps);
  __atomic_fetch_sub(word, 1u, __ATOMIC_SEQ_CST);
  if (((cur >> 16) & 0xffffu) != exp)
    return (int32_t)((cur >> 16) & 0xffffu);
  return -1;
}

static ___CONC_NOINLINE ___SCMOBJ ws_steal_retry_slow
   (___processor_state ___ps,
    ___WORD *svec,
    ___WORD mask_raw,
    ___VOLATILE ___WORD *tp,
    ___VOLATILE ___WORD *bp)
{
  /* Backoff-first storm-bounded Chase-Lev steal retry: apply inline zero-call
   * uniform mask-first three-tier exponential jitter (base_max 4/5/6 via
   * ___conc_ws_retry_base_max; streak capped at 7 with periodic 1/8 reset
   * to 4) BEFORE touching tp/bp so the winning peer retains exclusive
   * cache-line ownership. Hoist rng, streak, and slot ownership into locals
   * across the retry loop and index slots in zero-shift byte domain. */
  int same_slot = (___ps->mem.cas_backoff_slot_ == tp) ? 1 : 0;
  unsigned int streak = same_slot ? ___ps->mem.cas_backoff_streak_ : 0u;
  unsigned int rng = ___ps->mem.cas_backoff_rng_;
  unsigned int yield_thr = ___conc_unpack_yield_thr(
    ___CAST(uint64_t, ___CAST(___UWORD,
      ___WORD_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.yield_os_hint_threshold_))));
  unsigned int base_max = ___conc_ws_retry_base_max(yield_thr);
  int rem = ___conc_ws_retry_max_attempts_adaptive(
    ___conc_ws_retry_max_attempts(streak), yield_thr);
  ___SCMOBJ out = ___UNB2;
  int touched_rng = 0;
  if (!same_slot)
    ___ps->mem.cas_backoff_slot_ = tp;
  while (rem-- > 0) {
    {
      unsigned int ps_seed = ___CAST(unsigned int, ___CAST(___UWORD, ___ps) >> 4);
      unsigned int nspins;
      rng = ___conc_ws_retry_rng_step(rng, ps_seed);
      touched_rng = 1;
      streak = ___conc_ws_retry_next_streak(same_slot, streak, rng);
      same_slot = 1;
      nspins = ___conc_ws_steal_retry_spins_premax(streak, rng, base_max);
      do {
        ___CPU_RELAX();
      } while (--nspins > 0u);
    }
    /* Single-pass acquire tagged-fixnum deep pre-filter eliminates redundant
     * arithmetic shifts while preserving Chase-Lev acquire ordering when > 2
     * items; pass tagged values directly to slot indexing, CAS, and retry guard. */
    {
      ___WORD t_raw = ___atomic_word_load(tp, 1);
      ___WORD b_raw = ___atomic_word_load(bp, 1);
      if (___EXPECT_FALSE(!___conc_ws_steal_raw_deep(
            ___CAST(int64_t, t_raw),
            ___CAST(int64_t, b_raw),
            ___CAST(int64_t, ___FIX(2)))))
        break;
      {
#if ___TB == ___LWS
        ___WORD *sp = ___CAST(___WORD *,
          ___CAST(char *, svec) + ___conc_ws_slot_byte_off_raw(
            ___CAST(int64_t, t_raw), ___CAST(int64_t, mask_raw)));
#else
        ___WORD *sp = &svec[___INT(t_raw) & ___INT(mask_raw)];
#endif
        ___SCMOBJ val = ___gc_atomic_slot_load(sp, 0);
        ___WORD prev_t = ___atomic_word_cas(tp, t_raw, t_raw + ___FIX(1), 4);
        if (___EXPECT_TRUE(prev_t == t_raw)) {
          if (streak > 1u)
            streak >>= 1;
          out = val;
          break;
        }
        if (___EXPECT_TRUE(!___conc_ws_steal_retry_raw_continue(
              rem,
              ___CAST(int64_t, prev_t),
              ___CAST(int64_t, t_raw),
              ___CAST(int64_t, b_raw),
              ___CAST(int64_t, ___FIX(1)),
              ___CAST(int64_t, ___FIX(2)))))
          break;
      }
    }
  }
  if (touched_rng) {
    ___ps->mem.cas_backoff_rng_ = rng;
    ___ps->mem.cas_backoff_streak_ = streak;
  }
  return out;
}

/* Outlined cold staged SATB pre-filter shared by all inline concurrent
 * pop/dequeue hosts: rejects local nursery, cached young, epoch-valid
 * per-processor seen-table hits, and dual address-only mature/still Bloom
 * misses sequentially in minimal registers before jumping to Scheme shade
 * hosts, keeping hot loops zero-spill when SATB is inactive. */
static ___CONC_NOINLINE ___CONC_COLD int conc_satb_snapshot_needed_cold
   (___processor_state ___ps,
    ___SCMOBJ val)
{
  ___virtual_machine_state ___vm = ___VMSTATE_FROM_PSTATE(___ps);
  if (___EXPECT_TRUE(___vm != 0)) {
    ___WORD *___body = ___BODY0(val);
    ___UWORD ___body_a = ___CAST(___UWORD, ___body);
    ___UWORD ___hdr_a = ___CAST(___UWORD, ___body - 1);
    ___UWORD ___still_a = ___CAST(___UWORD, ___body - ___CONC_STILL_BODY);
    int ___snap = ___conc_satb_conc_fast_needed(
      1, 1,
      ___CAST(uint64_t, ___hdr_a),
      ___CAST(uint64_t, ___body_a),
      ___CAST(uint64_t, ___still_a),
      ___CAST(uint64_t, ___CAST(___UWORD, ___ps->mem.alloc_heap_start_)),
      ___CAST(uint64_t, ___CAST(___UWORD, ___ps->mem.alloc_heap_limit_)),
      ___CAST(uint64_t, ___ps->mem.wb_young_lo_),
      ___CAST(uint64_t, ___ps->mem.wb_young_span_),
      ___CAST(int64_t, ___vm->mem.nb_msections_mature_),
      ___CAST(uint64_t, ___vm->mem.mature_addr_lo_),
      ___CAST(uint64_t, ___vm->mem.mature_addr_span_),
      ___CAST(uint64_t, ___vm->mem.major_still_bases_count_),
      ___CAST(uint64_t, ___vm->mem.major_still_lo_),
      ___CAST(uint64_t, ___vm->mem.major_still_span_));
    if (!___snap)
      return 0;
    {
      ___SCMOBJ *___sbuf = ___ps->mem.satb_buf_;
      if (___EXPECT_TRUE(___sbuf != 0)) {
        unsigned int ___sidx = ___conc_satb_seen_idx(
          ___CAST(uint64_t, ___body_a), ___GC_SATB_SEEN_CAP - 1u);
        int ___shit = ___conc_satb_seen_hit(
          1,
          ___CAST(uint64_t, ___ps->mem.satb_seen_epoch_),
          ___CAST(uint64_t, ___vm->mem.major_epoch_),
          ___CAST(uint64_t, ___CAST(___UWORD, ___sbuf[___GC_SATB_BUF_CAP + ___sidx])),
          ___CAST(uint64_t, ___CAST(___UWORD, val)));
        return ___conc_satb_conc_stage_filter(0, 0, ___shit, 1, 1, 0, 0);
      }
    }
    return 1;
  }
  return 1;
}

static ___CONC_NOINLINE ___CONC_COLD ___SCMOBJ lfq_deq_lag_spin_slow
   (___processor_state ___ps,
    ___WORD *slot_ptr)
{
  /* Outlined cold producer-lag spin and cancellation helper shared by all
   * inline `%lfq-deq-fast!` expansions so hot dequeue bodies stay compact. */
  unsigned int ythr = ___conc_unpack_yield_thr(
    ___CAST(uint64_t, ___CAST(___UWORD,
      ___WORD_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.yield_os_hint_threshold_))));
  unsigned int lag_lim = ___conc_lfq_lag_spin_limit_tiered(ythr);
  unsigned int wspins = 0u;
  ___SCMOBJ val = ___UNB2;
  unsigned int sst;
  while (___conc_lfq_lag_spin_leaf_continue(
           wspins, lag_lim,
           ___CAST(uint64_t, ___CAST(___UWORD, val)),
           ___CAST(uint64_t, ___CAST(___UWORD, ___UNB2)))) {
    if (___conc_lfq_lag_relax_due_direct(wspins, ythr)) ___CPU_RELAX();
    val = ___CAST(___SCMOBJ,
      ___atomic_word_load(___CAST(___VOLATILE ___WORD*, slot_ptr), 0));
    wspins++;
  }
  sst = ___conc_lfq_slot_state(
    ___CAST(uint64_t, ___CAST(___UWORD, val)),
    ___CAST(uint64_t, ___CAST(___UWORD, ___UNB2)),
    ___CAST(uint64_t, ___CAST(___UWORD, ___DELETED)));
  if (sst == 2u)
    return ___gc_atomic_slot_load(slot_ptr, 1);
  if (sst == 0u) {
    val = ___CAST(___SCMOBJ,
      ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, slot_ptr),
                         ___CAST(___WORD, ___UNB2),
                         ___CAST(___WORD, ___DELETED), 3));
    if (___conc_lfq_slot_state(
          ___CAST(uint64_t, ___CAST(___UWORD, val)),
          ___CAST(uint64_t, ___CAST(___UWORD, ___UNB2)),
          ___CAST(uint64_t, ___CAST(___UWORD, ___DELETED))) == 2u)
      return val;
  }
  return ___DELETED;
}

static ___CONC_NOINLINE ___CONC_COLD ___SCMOBJ lfq_deq_slow_step
   (___processor_state ___ps,
    ___SCMOBJ hc)
{
  ___WORD *hseg_p = ___BODY_AS(hc, ___tVECTOR);
  ___SCMOBJ seg = ___gc_atomic_slot_load(hseg_p, 1);
  int tries = 0;
  for (;;) {
    ___WORD *svec = ___BODY_AS(seg, ___tVECTOR);
    ___VOLATILE ___WORD *ht_p = ___CAST(___VOLATILE ___WORD*, &svec[0]);
    ___VOLATILE ___WORD *ct_p = ___CAST(___VOLATILE ___WORD*, &svec[33]);
    ___VOLATILE ___WORD *tt_p = ___CAST(___VOLATILE ___WORD*, &svec[16]);
    ___WORD t0 = ___INT(___atomic_word_load(ct_p, 0));
    unsigned int ct_st = ___conc_lfq_ct_state(___CAST(int64_t, t0), INT64_C(448));
    ___WORD h0 = (ct_st == 2u) ? 448 : ___INT(___atomic_word_load(ht_p, 0));
    if (h0 >= 448) {
      ___SCMOBJ nxt;
      int cas_ok = 0;
      unsigned int adv;
      if (ct_st != 2u)
        ___atomic_word_store(ct_p, ___FIX(449), 0);
      nxt = ___gc_atomic_slot_load(&svec[32], 1);
      if (nxt != ___FAL) {
        ___SCMOBJ prev_seg = ___gc_atomic_slot_cas(
          ___ps, hc, hseg_p, seg, nxt, 2,
          ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
        cas_ok = (prev_seg == seg) ? 1 : 0;
      }
      adv = ___conc_lfq_seg_advance_action(
        ___CAST(int64_t, h0), INT64_C(448), (nxt != ___FAL) ? 1 : 0, cas_ok);
      if (adv == 1u)
        return ___UNB2;
      if (++tries >= 64)
        return ___DELETED;
      seg = (adv == 2u) ? nxt : ___gc_atomic_slot_load(hseg_p, 1);
      continue;
    }
    if (ct_st == 0u && h0 + 2 >= t0) {
      ___WORD t_live = ___INT(___atomic_word_load(tt_p, 0));
      if (t_live > t0) {
        unsigned int ract = ___conc_lfq_ct_refresh_needed(
          ___CAST(int64_t, t0),
          ___CAST(int64_t, h0),
          ___CAST(int64_t, t_live),
          INT64_C(4),
          INT64_C(448));
        if (ract != 0u) {
          int64_t store_ct = ___conc_lfq_ct_refresh_store_val(
            ___CAST(int64_t, ___INT(___atomic_word_load(ct_p, 0))),
            ___CAST(int64_t, t_live),
            ract,
            INT64_C(448));
          if (store_ct >= INT64_C(0))
            ___atomic_word_store(ct_p, ___FIX(___CAST(___WORD, store_ct)), 0);
        }
        if (ract == 2u) {
          t0 = 448;
          ct_st = 1u;
        } else {
          t0 = t_live;
        }
      }
      if (h0 >= t0)
        return ___UNB2;
    }
    {
      ___WORD h;
      if (t0 > h0 && (t0 - h0) <= 2) {
        ___WORD prev_h = ___atomic_word_cas(ht_p, ___FIX(h0), ___FIX(h0 + 1), 0);
        if (prev_h != ___FIX(h0)) {
          ___gc_cas_contention_backoff(___ps, ht_p, 0);
          if (++tries >= 64)
            return ___DELETED;
          seg = ___gc_atomic_slot_load(hseg_p, 1);
          continue;
        }
        h = h0;
      } else {
        h = ___INT(___atomic_uword_fetch_add(ht_p, ___FIX(1), 0));
      }
      if (h >= 448) {
        ___SCMOBJ nxt;
        int cas_ok = 0;
        unsigned int adv;
        ___atomic_word_store(ct_p, ___FIX(449), 0);
        nxt = ___gc_atomic_slot_load(&svec[32], 1);
        if (nxt != ___FAL) {
          ___SCMOBJ prev_seg = ___gc_atomic_slot_cas(
            ___ps, hc, hseg_p, seg, nxt, 2,
            ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
          cas_ok = (prev_seg == seg) ? 1 : 0;
        }
        adv = ___conc_lfq_seg_advance_action(
          ___CAST(int64_t, h), INT64_C(448), (nxt != ___FAL) ? 1 : 0, cas_ok);
        if (adv == 1u)
          return ___UNB2;
        if (++tries >= 64)
          return ___DELETED;
        seg = (adv == 2u) ? nxt : ___gc_atomic_slot_load(hseg_p, 1);
        continue;
      }
      if (h == 447)
        ___atomic_word_store(ct_p, ___FIX(449), 0);
      {
        ___WORD phys = ___CAST(___WORD, ___conc_lfq_phys_slot_cl28_fast(h));
        ___WORD *slot_ptr = &svec[phys];
        ___SCMOBJ val = ___CAST(___SCMOBJ,
          ___atomic_word_load(___CAST(___VOLATILE ___WORD*, slot_ptr), 0));
        int wspins = 0;
        while (val == ___UNB2 && wspins < 32) {
          if (wspins >= 16) ___CPU_RELAX();
          val = ___CAST(___SCMOBJ,
            ___atomic_word_load(___CAST(___VOLATILE ___WORD*, slot_ptr), 0));
          wspins++;
        }
        if (val != ___UNB2 && val != ___DELETED) {
          val = ___gc_atomic_slot_load(slot_ptr, 1);
          if (___conc_lfq_slot_clear_needed(___MEM_ALLOCATED(val)))
            ___atomic_word_store(___CAST(___VOLATILE ___WORD*, slot_ptr), ___CAST(___WORD, ___DELETED), 0);
          if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) && ___MEM_ALLOCATED(val))
            ___EXT(___gc_satb_barrier_val)(___ps, val);
          if (h == 447) {
            ___SCMOBJ nxt = ___gc_atomic_slot_load(&svec[32], 1);
            if (nxt != ___FAL) {
              (void)___gc_atomic_slot_cas(
                ___ps, hc, hseg_p, seg, nxt, 2,
                ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
            }
          }
          return val;
        }
        if (val == ___UNB2) {
          ___SCMOBJ prev = ___CAST(___SCMOBJ,
            ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, slot_ptr),
                               ___CAST(___WORD, ___UNB2),
                               ___CAST(___WORD, ___DELETED), 3));
          if (prev != ___UNB2 && prev != ___DELETED) {
            if (___conc_lfq_slot_clear_needed(___MEM_ALLOCATED(prev)))
              ___atomic_word_store(___CAST(___VOLATILE ___WORD*, slot_ptr), ___CAST(___WORD, ___DELETED), 0);
            if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) && ___MEM_ALLOCATED(prev))
              ___EXT(___gc_satb_barrier_val)(___ps, prev);
            return prev;
          }
        }
        {
          ___WORD t_now = ___INT(___atomic_word_load(tt_p, 1));
          if (ct_st == 0u && h < 447) {
            unsigned int ract2 = ___conc_lfq_ct_refresh_needed(
              ___CAST(int64_t, t0),
              ___CAST(int64_t, h + 1),
              ___CAST(int64_t, t_now),
              INT64_C(4),
              INT64_C(448));
            if (ract2 != 0u) {
              int64_t store_ct2 = ___conc_lfq_ct_refresh_store_val(
                ___CAST(int64_t, ___INT(___atomic_word_load(ct_p, 0))),
                ___CAST(int64_t, t_now),
                ract2,
                INT64_C(448));
              if (store_ct2 >= INT64_C(0))
                ___atomic_word_store(ct_p, ___FIX(___CAST(___WORD, store_ct2)), 0);
            }
          }
          if (h + 1 >= t_now && ___gc_atomic_slot_load(&svec[32], 1) == ___FAL)
            return ___UNB2;
        }
      }
    }
    if (++tries >= 64)
      return ___DELETED;
    seg = ___gc_atomic_slot_load(hseg_p, 1);
  }
}

static ___CONC_NOINLINE void ct_fixnum_fill_nonnursery
   (___processor_state ___ps,
    ___SCMOBJ nxt,
    ___WORD *dp,
    ___WORD *sp,
    ___WORD len,
    ___WORD pos,
    ___SCMOBJ key,
    ___SCMOBJ val)
{
  ___WORD i;
  for (i = 0; i < len; i++) {
    ___SCMOBJ v = ___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(&sp[i]));
    if (___MEM_ALLOCATED(v))
      ___GC_WRITE_BARRIER(___ps, nxt, &dp[i], v);
    ___WORD_STORE_RELAXED(&dp[i], ___CAST(___WORD, v));
  }
  if (pos >= 0) {
    if (___MEM_ALLOCATED(val))
      ___GC_WRITE_BARRIER(___ps, nxt, &dp[pos + 1], val);
    ___WORD_STORE_RELAXED(&dp[pos + 1], ___CAST(___WORD, val));
  } else {
    ___WORD_STORE_RELAXED(&dp[len], ___CAST(___WORD, key));
    if (___MEM_ALLOCATED(val))
      ___GC_WRITE_BARRIER(___ps, nxt, &dp[len + 1], val);
    ___WORD_STORE_RELAXED(&dp[len + 1], ___CAST(___WORD, val));
  }
}

#ifndef ___DISABLE_GENERATIONAL_GC
static inline int conc_still_vec_slot_wb_already_dirty
   (___processor_state ___ps,
    ___WORD *bvec,
    ___WORD idx)
{
  ___WORD bhead = ___WORD_LOAD_RELAXED(&bvec[-1]);
  if (___EXPECT_TRUE(___HD_TYP(bhead) == ___STILL)) {
    ___WORD *sbase = bvec - ___CONC_STILL_BODY;
    uint64_t sflags =
      (uint64_t)___CAST(___UWORD, ___WORD_LOAD_RELAXED(&sbase[___CONC_STILL_DIRTY]));
    int young_esc = (___ps->mem.local_young_escaped_ != 0);
    int still_esc = (___ps->mem.local_still_escaped_ != 0);
    uint64_t cword = UINT64_C(0);
    unsigned int cbit = 0u;
    int card_in_bounds = 1;
    if (___EXPECT_TRUE(___conc_still_wb_all_cards_dirty_fast(young_esc, still_esc, sflags)))
      return 1;
    if ((sflags & ___CONC_STILL_FLAG_CARD_MAP) != UINT64_C(0)) {
      uint64_t slen = (uint64_t)___CAST(___UWORD, sbase[___CONC_STILL_LENGTH]);
      uint64_t bwords = ___conc_still_card_bitmap_words(
        slen - (uint64_t)___CONC_STILL_BODY,
        (uint64_t)___GC_CARD_WORDS * (uint64_t)___WORD_WIDTH);
      if (___EXPECT_TRUE(___conc_still_card_in_bounds(
            (uint64_t)idx, slen, (uint64_t)___CONC_STILL_BODY, bwords))) {
        unsigned int wshift = (___WORD_WIDTH == 64) ? 6u : 5u;
        uint64_t wi = ___conc_still_card_word_index(
          (uint64_t)idx, (unsigned int)___GC_CARD_SHIFT_WORDS, wshift);
        cbit = ___conc_still_card_bit_index(
          (uint64_t)idx, (unsigned int)___GC_CARD_SHIFT_WORDS, (unsigned int)___WORD_WIDTH);
        ___VOLATILE ___WORD *scards =
          ___CAST(___VOLATILE ___WORD *, sbase + slen - bwords);
        cword = (uint64_t)___CAST(___UWORD, ___WORD_LOAD_RELAXED(&scards[wi]));
      } else {
        card_in_bounds = 0;
      }
    }
    return card_in_bounds &&
      ___conc_still_wb_already_dirty(
        young_esc, still_esc, sflags, cword, cbit);
  }
  return 0;
}
#endif"
  procedure-host)
 (begin))

;; 128-byte padded fixnum atomic counter (eliminates false sharing on Apple Silicon / x86)
(define (%make-padded-ctr init)
  (let ((v (##make-vector 16 0)))
    (##vector-set! v 0 init)
    v))

(##define-macro (%ctr-load-acq c)
  `(macro-if-c-compiled
    (##c-code
     "___RESULT = ___CAST(___SCMOBJ,
        ___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)), 1));"
     ,c)
    (##vector-cas! ,c 0 #!unbound #!unbound)))

(##define-macro (%ctr-add-rel! c delta)
  `(macro-if-c-compiled
    (##c-code
     "___RESULT = ___CAST(___SCMOBJ,
        ___atomic_uword_fetch_add(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)),
                                  ___CAST(___WORD, ___ARG2), 2));"
     ,c ,delta)
    (##vector-inc! ,c 0 ,delta)))

(##define-macro (%ctr-sub-rel! c delta)
  `(macro-if-c-compiled
    (##c-code
     "___RESULT = ___CAST(___SCMOBJ,
        ___atomic_uword_fetch_sub(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG1, ___tVECTOR)),
                                  ___CAST(___WORD, ___ARG2), 2));"
     ,c ,delta)
    (let ((cv ,c) (d ,delta))
      (let loop ((old (##vector-cas! cv 0 #!unbound #!unbound)))
        (let ((prev (##vector-cas! cv 0 (##fx- old d) old)))
          (if (##eq? prev old) old (loop prev)))))))

(##define-macro (%slot-load-acq vec idx)
  `(macro-if-c-compiled
    (##c-code
     "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
      ___RESULT = ___gc_atomic_slot_load(___s, 1);"
     ,vec ,idx)
    (##vector-cas! ,vec ,idx #!unbound #!unbound)))

(##define-macro (%slot-cas-acqrel! vec idx expected desired)
  `(macro-if-c-compiled
    (##c-code
     "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___ARG2);
      ___RESULT = ___gc_atomic_slot_cas(
        ___ps, ___ARG1, ___s, ___ARG3, ___ARG4, 3,
        ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));"
     ,vec ,idx ,expected ,desired)
    (##vector-cas! ,vec ,idx ,desired ,expected)))

(declare (not inline))
(define (%raise-bad-type type-id proc x)
  (##raise-type-exception 1 type-id proc (##list x)))

;; Outlined 2-value success wrapper keeps empty polls strictly zero-heap/zero-fp.
(define (%values-ok r)
  (##values #t r))
(declare (inline))

;; Nursery bump-allocated 2-value (#t, r) fast path: keeps try-dequeue!/try-pop!/try-steal!
;; single-label leaf procedure-hosts (zero cross-host %values-ok bounce, zero callee-saved
;; prologue spills on empty or non-empty calls), falling back to %values-ok on nursery-full.
(##define-macro (%try-values-ok r)
  `(macro-if-c-compiled
    (##c-code
     "#if !defined(___GAMBIT_DEV_RESTORE_PROBE) && !defined(___GAMBIT_REST_OBSERVATION) && !defined(___USE_HANDLES)
      {
        ___UWORD hp_u = ___CAST(___UWORD, ___hp);
        ___UWORD lim_u = ___CAST(___UWORD, ___ps->heap_limit);
        if (___EXPECT_TRUE(hp_u < lim_u && (lim_u - hp_u) >= (2 + ___SUBTYPED_BODY) * ___WS)) {
          ___BEGIN_ALLOC_VALUES(2UL)
          ___ADD_VALUES_ELEM(0, ___TRU)
          ___ADD_VALUES_ELEM(1, ___ARG1)
          ___END_ALLOC_VALUES(2)
          ___RESULT = ___GET_VALUES(2);
        } else {
          ___RESULT = ___FAL;
        }
      }
      #else
      ___RESULT = ___FAL;
      #endif"
     ,r)
    #f))

;; Immutable pre-allocated empty multiple-values sentinel (zero heap allocation
;; on empty non-blocking pop/dequeue/steal polls).
(define %empty-values-2 (##values #f #f))

;; Immediate internal sentinels disjoint from all user Scheme values (#f, 0,
;; #!unbound, heap objects) in C-compiled mode, avoiding global-table acquire
;; lookups on every empty poll / retry check.
(##define-macro (%imm-sentinel-empty? x fallback)
  `(macro-if-c-compiled
    (##c-code "___RESULT = (___ARG1 == ___UNB2) ? ___TRU : ___FAL;" ,x)
    (##eq? ,x ,fallback)))

(##define-macro (%imm-sentinel-retry? x fallback)
  `(macro-if-c-compiled
    (##c-code "___RESULT = (___ARG1 == ___DELETED) ? ___TRU : ___FAL;" ,x)
    (##eq? ,x ,fallback)))

(##define-macro (%imm-sentinel-unused? x)
  `(macro-if-c-compiled
    (##c-code "___RESULT = (___ARG1 == ___UNUSED) ? ___TRU : ___FAL;" ,x)
    #f))

(##define-macro (%conc-satb-needed? x)
  `(macro-if-c-compiled
    (##c-code
     "___RESULT = (___EXPECT_FALSE(___ps->mem.satb_active_ != 0 && ___MEM_ALLOCATED(___ARG1)) &&
                   conc_satb_snapshot_needed_cold(___ps, ___ARG1))
                  ? ___TRU : ___FAL;"
     ,x)
    #f))

;; Outlined cold SATB shade hosts (not interrupts-enabled, zero pre-barrier
;; safepoints): keep hot concurrent pop/dequeue hosts pure zero-call leaves.
(declare (not inline))
(define (%conc-satb-shade-ok! r)
  (declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "___EXT(___gc_satb_barrier_val)(___ps, ___ARG1);
     ___RESULT = ___VOID;"
    r)
   (##void))
  (or (%try-values-ok r) (%values-ok r)))

(define (%conc-satb-shade-or! r)
  (declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "___EXT(___gc_satb_barrier_val)(___ps, ___ARG1);
     ___RESULT = ___ARG1;"
    r)
   r))
(declare (inline))

;;;============================================================================
;;; 1. Lock-Free Treiber Stack (GC-managed nodes -> immune to ABA)

(##define-type lf-stack
  id: 8B4E21C0-5F39-4E1A-A001-C04C00000001
  type-exhibitor: macro-type-lf-stack
  constructor: macro-make-lf-stack
  implementer: implement-type-lf-stack
  macros:
  prefix: macro-
  opaque:
  (head unprintable: read-only:))
(implement-type-lf-stack)

(##define-macro (macro-lf-stack-fast? x)
  `(and (##structure? ,x)
        (or (##eq? (##structure-type ,x) (macro-type-lf-stack))
            (macro-lf-stack? ,x))))

(define (make-lf-stack)
  (macro-make-lf-stack (##make-vector 16 '())))

(define (lf-stack? obj)
  (macro-lf-stack-fast? obj))

(define (lf-stack-empty? st)
  (if (macro-lf-stack-fast? st)
      (##null? (%slot-load-acq (macro-lf-stack-head st) 0))
      (%raise-bad-type (macro-type-lf-stack) lf-stack-empty? st)))

(define (lf-stack-push! st val)
  (if (macro-lf-stack-fast? st)
      (let ((head (macro-lf-stack-head st)))
        (let loop ()
          (let* ((cur (%slot-load-acq head 0))
                 (nxt (##cons val cur))
                 (prev (%slot-cas-acqrel! head 0 cur nxt)))
            (if (##eq? prev cur)
                #t
                (loop)))))
      (%raise-bad-type (macro-type-lf-stack) lf-stack-push! st)))

;; Returns (values #t val) on success, or (values #f #f) when empty.
(define (lf-stack-try-pop! st)
  (if (macro-lf-stack-fast? st)
      (let ((head (macro-lf-stack-head st)))
        (let loop ()
          (let ((cur (%slot-load-acq head 0)))
            (if (##null? cur)
                %empty-values-2
                (let ((prev (%slot-cas-acqrel! head 0 cur (##cdr cur))))
                  (if (##eq? prev cur)
                      (##values #t (##car cur))
                      (loop)))))))
      (%raise-bad-type (macro-type-lf-stack) lf-stack-try-pop! st)))

;;;============================================================================
;;; 2. Lock-Free Unbounded Per-Segment FAA MPMC FIFO Queue
;;;    (448-slot 16-way cache-line-permuted 2-sentinel movable segments)
;;;
;;; Each segment is a single 496-word movable vector (497 words with header
;;; <= ___MSECTION_BIGGEST = 512):
;;;   [0]       : head ticket counter (cache line 0, exclusive to consumer FAA)
;;;   [16]      : tail ticket counter (cache line 1, exclusive to producer FAA)
;;;   [32]      : successor segment link (#f or lazily CAS-linked next segment, CL 2)
;;;   [33]      : consumer-cached monotonic tail lower bound (CL 2, decoupled from CL 0)
;;;   [48..495] : 448 payload slots initialized to ___UNB2 (or private pair when
;;;               interpreted). Logical ticket idx in [0..447] maps bijectively to
;;;               physical slot 48 + (idx & 15) * 28 + (idx >> 4) so 16 consecutive
;;;               tickets land on 16 disjoint cache lines (224-byte stride).
;;;               Tickets >= 448 permanently close the segment with zero loss.
;;;               Consumed or stalled-cancelled slots transition to ___DELETED.
;;;
;;; Queue holds two 128-byte padded segment-pointer vectors:
;;;   head : #(head_seg 0 ... 0)
;;;   tail : #(tail_seg 0 ... 0)

(##define-type lf-queue
  id: 8B4E21C0-5F39-4E1A-A001-C04C00000003
  type-exhibitor: macro-type-lf-queue
  constructor: macro-make-lf-queue
  implementer: implement-type-lf-queue
  macros:
  prefix: macro-
  opaque:
  (head unprintable: read-only:)
  (tail unprintable: read-only:)
  (empty-ret unprintable: read-only:))
(implement-type-lf-queue)

(##define-macro (macro-lf-queue-fast? x)
  `(and (##structure? ,x)
        (or (##eq? (##structure-type ,x) (macro-type-lf-queue))
            (macro-lf-queue? ,x))))

(##define-macro (macro-lf-queue-direct? x)
  `(and (##structure? ,x)
        (##eq? (##structure-type ,x) (macro-type-lf-queue))))

(define %lfq-empty (##cons 'lfq-empty 'lfq-empty))
(define %lfq-retry (##cons 'lfq-retry 'lfq-retry))
(define %lfq-slot-empty (##cons 'lfq-slot-empty 'lfq-slot-empty))
(define %lfq-slot-cancelled (##cons 'lfq-slot-cancelled 'lfq-slot-cancelled))

;; Single-vector 496-word movable segment (497 words w/ header <= ___MSECTION_BIGGEST):
;;   seg[0]       : head ticket counter (cache line 0, decoupled from ct_p writes)
;;   seg[16]      : tail ticket counter (cache line 1)
;;   seg[32]      : successor segment link #f | next-seg (cache line 2)
;;   seg[33]      : consumer-cached monotonic tail lower bound (cache line 2)
;;   seg[48..495] : 448 16-way cache-line-permuted payload slots (16 stripes x 28 words,
;;                  224-byte consecutive stride eliminates false sharing on 64B & 128B lines)
(define (%make-lf-qseg)
  (or
   (macro-if-c-compiled
    (##c-code
     "#if !defined(___GAMBIT_DEV_RESTORE_PROBE) && !defined(___GAMBIT_REST_OBSERVATION) && !defined(___USE_HANDLES)
      {
        ___UWORD hp_u = ___CAST(___UWORD, ___hp);
        ___UWORD lim_u = ___CAST(___UWORD, ___ps->heap_limit);
        if (___EXPECT_TRUE(hp_u < lim_u &&
                           (lim_u - hp_u) >= (___CAST(___UWORD, 496 + ___VECTOR_BODY) * ___WS)))
          {
            ___WORD *p = ___hp;
            ___WORD *sp = p + ___VECTOR_BODY;
            ___WORD i;
            ___WORD_STORE_RELAXED(&p[0], ___MAKE_HD_WORDS(496, ___sVECTOR));
            ___WORD_STORE_RELAXED(&sp[0], ___FIX(0));
            ___WORD_STORE_RELAXED(&sp[1], ___FIX(0));
            for (i = 2; i < 16; i++)
              ___WORD_STORE_RELAXED(&sp[i], ___FAL);
            ___WORD_STORE_RELAXED(&sp[16], ___FIX(0));
            for (i = 17; i < 33; i++)
              ___WORD_STORE_RELAXED(&sp[i], ___FAL);
            ___WORD_STORE_RELAXED(&sp[33], ___FIX(0));
            for (i = 34; i < 48; i++)
              ___WORD_STORE_RELAXED(&sp[i], ___FAL);
            {
              ___WORD *dst = sp + 48;
              uint64_t q16 = ___conc_vec_fill_chunks16(UINT64_C(448));
#if defined(__aarch64__) && defined(__ARM_NEON) && ___WS == 8
              uint64x2_t vu = vdupq_n_u64(___CAST(uint64_t, ___CAST(___UWORD, ___UNB2)));
              do {
                vst1q_u64(___CAST(uint64_t *, dst),      vu);
                vst1q_u64(___CAST(uint64_t *, dst + 2),  vu);
                vst1q_u64(___CAST(uint64_t *, dst + 4),  vu);
                vst1q_u64(___CAST(uint64_t *, dst + 6),  vu);
                vst1q_u64(___CAST(uint64_t *, dst + 8),  vu);
                vst1q_u64(___CAST(uint64_t *, dst + 10), vu);
                vst1q_u64(___CAST(uint64_t *, dst + 12), vu);
                vst1q_u64(___CAST(uint64_t *, dst + 14), vu);
                dst += 16;
              } while (--q16 > UINT64_C(0));
#else
              ___WORD unb = ___CAST(___WORD, ___UNB2);
              do {
                dst[0] = unb; dst[1] = unb; dst[2] = unb; dst[3] = unb;
                dst[4] = unb; dst[5] = unb; dst[6] = unb; dst[7] = unb;
                dst[8] = unb; dst[9] = unb; dst[10] = unb; dst[11] = unb;
                dst[12] = unb; dst[13] = unb; dst[14] = unb; dst[15] = unb;
                dst += 16;
              } while (--q16 > UINT64_C(0));
#endif
            }
            ___hp = p + (496 + ___VECTOR_BODY);
            ___RESULT = ___VECTOR_FROM_START(p);
          }
        else
          ___RESULT = ___FAL;
      }
#else
      ___RESULT = ___FAL;
#endif")
    #f)
   (let ((seg (##make-vector 496 #f)))
     (##vector-set! seg 0 0)
     (##vector-set! seg 1 0)
     (##vector-set! seg 16 0)
     (##vector-set! seg 33 0)
     (macro-if-c-compiled
      (##c-code
       "___WORD *sp = ___BODY_AS(___ARG1, ___tVECTOR) + 48;
        ___WORD i;
        for (i = 0; i < 448; i++)
          ___WORD_STORE_RELAXED(&sp[i], ___CAST(___WORD, ___UNB2));
        ___RESULT = ___ARG1;"
       seg)
      (let loop ((i 0))
        (if (##fx< i 448)
            (begin
              (##vector-set! seg (##fx+ 48 i) %lfq-slot-empty)
              (loop (##fx+ i 1)))
            seg)))
     seg)))

(define (make-lf-queue)
  (let* ((seg0 (%make-lf-qseg))
         (hc (##make-vector 16 0))
         (tc (##make-vector 16 0)))
    (##vector-set! hc 0 seg0)
    (##vector-set! tc 0 seg0)
    (macro-make-lf-queue hc tc %empty-values-2)))

(define (lf-queue? obj)
  (macro-lf-queue-fast? obj))

(define (lf-queue-empty? q)
  (if (macro-lf-queue-fast? q)
      (let loop ((seg (%slot-load-acq (macro-lf-queue-head q) 0)))
        (let* ((h (%slot-load-acq seg 0))
               (t (%slot-load-acq seg 16)))
          (cond
            ((##fx>= h 448)
             (let ((nxt (%slot-load-acq seg 32)))
               (if nxt (loop nxt) #t)))
            ((##fx< h t) #f)
            (else
             (let ((nxt (%slot-load-acq seg 32)))
               (if nxt (loop nxt) #t))))))
      (%raise-bad-type (macro-type-lf-queue) lf-queue-empty? q)))

;; Returns #t if enqueued with zero write barrier required (immediate `val` or
;; young/nursery tail segment), ___UNUSED if `val` is heap-allocated and the
;; tail segment is mature (leaving tail ticket and slots untouched so the caller
;; tail-jumps to %lfq-enq-wb-slow! with GC-rooted `(tc, val)` and zero scratch
;; processor-state registers), #f to retry on a cancelled slot, or `seg` if
;; closed (needing seg[32] link).
(##define-macro (%lfq-enq-fast! tc val)
  `(macro-if-c-compiled
    (##c-code
     "___SCMOBJ tc = ___ARG1;
      ___SCMOBJ val = ___ARG2;
      ___WORD *tseg_p = ___BODY_AS(tc, ___tVECTOR);
      ___SCMOBJ seg = ___gc_atomic_slot_load(tseg_p, 1);
      ___WORD *svec = ___BODY_AS(seg, ___tVECTOR);
#ifndef ___DISABLE_GENERATIONAL_GC
      /* Each 496-word movable segment lives in a single contiguous heap section
       * (never split across young and mature generations). Checking young/nursery
       * residency with card_bytes=0 before FAA avoids claiming a ticket when the
       * rare mature-segment WB slow path is needed, keeping only (tc, val, r) live. */
      if (___MEM_ALLOCATED(val) &&
          ___EXPECT_FALSE(___conc_wb_slow_needed(
            ___CAST(uintptr_t, &svec[48]),
            ___CAST(uintptr_t, ___ps->mem.alloc_heap_start_),
            ___CAST(uintptr_t, ___ps->mem.alloc_heap_limit_),
            0, 0,
            ___CAST(uintptr_t, ___ps->mem.wb_young_lo_),
            ___CAST(uintptr_t, ___ps->mem.wb_young_span_)))) {
        ___RESULT = ___UNUSED;
      } else
#endif
      {
        ___VOLATILE ___WORD *tt_p = ___CAST(___VOLATILE ___WORD*, &svec[16]);
        ___WORD t_raw = ___atomic_uword_fetch_add(tt_p, ___FIX(1), 0);
        ___SCMOBJ enq_res;
        if (___EXPECT_TRUE(___conc_lfq_enq_ticket_open_raw(
              ___CAST(int64_t, t_raw), ___CAST(int64_t, ___FIX(448))))) {
#if ___TB == 3 && ___LWS == 3
          ___WORD *slot_ptr = ___CAST(___WORD *,
            ___CAST(char *, svec) + ___conc_lfq_phys_slot_byte_off_cl28_raw(
              ___CAST(int64_t, t_raw)));
#else
          ___WORD phys = ___CAST(___WORD, ___conc_lfq_phys_slot_cl28_fast(___INT(t_raw)));
          ___WORD *slot_ptr = &svec[phys];
#endif
          ___SCMOBJ prev = ___CAST(___SCMOBJ,
            ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, slot_ptr),
                               ___CAST(___WORD, ___UNB2),
                               ___CAST(___WORD, val), 2));
          enq_res = (prev == ___UNB2) ? ___TRU : ___FAL;
          if (___EXPECT_FALSE(___conc_lfq_enq_open_ticket_is_last_raw(
                ___CAST(int64_t, t_raw),
                ___CAST(int64_t, ___FIX(447)),
                ___CAST(int64_t, ___FIX(448))))) {
            ___VOLATILE ___WORD *ct_p = ___CAST(___VOLATILE ___WORD*, &svec[33]);
            if (___conc_lfq_ct_raw_state(
                  ___CAST(int64_t, ___atomic_word_load(ct_p, 0)),
                  ___CAST(int64_t, ___FIX(448))) == 0u)
              ___atomic_word_store(ct_p, ___FIX(448), 2);
          }
        } else {
          enq_res = seg;
          if (___EXPECT_FALSE(___conc_lfq_enq_closed_ticket_is_first_raw(
                ___CAST(int64_t, t_raw), ___CAST(int64_t, ___FIX(448))))) {
            ___VOLATILE ___WORD *ct_p = ___CAST(___VOLATILE ___WORD*, &svec[33]);
            if (___conc_lfq_ct_raw_state(
                  ___CAST(int64_t, ___atomic_word_load(ct_p, 0)),
                  ___CAST(int64_t, ___FIX(448))) == 0u)
              ___atomic_word_store(ct_p, ___FIX(448), 2);
          }
        }
        ___RESULT = enq_res;
      }"
     ,tc ,val)
    ;; Interpreted fallback
    (let* ((seg (%slot-load-acq ,tc 0))
           (t (##vector-inc! seg 16 1)))
      (if (##fx< t 448)
          (let* ((phys (##fx+ 48
                              (##fx+ (##fxarithmetic-shift-left (##fxremainder t 28) 4)
                                     (##fxquotient t 28))))
                 (prev (##vector-cas! seg phys ,val %lfq-slot-empty)))
            (##eq? prev %lfq-slot-empty))
          (let ((nxt (%slot-load-acq seg 32)))
            (if nxt
                (begin (%slot-cas-acqrel! ,tc 0 seg nxt) #f)
                seg))))))

(declare (not inline))
;; Outlined mature-segment enqueue host performing pre-CAS generational WB with
;; GC-rooted `(tc, val)` arguments (keeps lf-queue-enqueue! a pure zero-call leaf
;; with zero Scheme stack slots and zero processor-state scratch registers).
(define (%lfq-enq-wb-slow! tc val)
  (let ((r
         (macro-if-c-compiled
          (##c-code
           "___SCMOBJ tc = ___ARG1;
            ___SCMOBJ val = ___ARG2;
            ___WORD *tseg_p = ___BODY_AS(tc, ___tVECTOR);
            ___SCMOBJ seg = ___gc_atomic_slot_load(tseg_p, 1);
            ___WORD *svec = ___BODY_AS(seg, ___tVECTOR);
            ___VOLATILE ___WORD *tt_p = ___CAST(___VOLATILE ___WORD*, &svec[16]);
            ___WORD t_raw = ___atomic_uword_fetch_add(tt_p, ___FIX(1), 0);
            ___SCMOBJ enq_res;
            if (___EXPECT_TRUE(___conc_lfq_enq_ticket_open_raw(
                  ___CAST(int64_t, t_raw), ___CAST(int64_t, ___FIX(448))))) {
#if ___TB == 3 && ___LWS == 3
              ___WORD *slot_ptr = ___CAST(___WORD *,
                ___CAST(char *, svec) + ___conc_lfq_phys_slot_byte_off_cl28_raw(
                  ___CAST(int64_t, t_raw)));
#else
              ___WORD phys = ___CAST(___WORD, ___conc_lfq_phys_slot_cl28_fast(___INT(t_raw)));
              ___WORD *slot_ptr = &svec[phys];
#endif
              int wb_is_last = ___conc_lfq_enq_open_ticket_is_last_raw(
                ___CAST(int64_t, t_raw),
                ___CAST(int64_t, ___FIX(447)),
                ___CAST(int64_t, ___FIX(448)));
              if (___MEM_ALLOCATED(val))
                ___GC_WRITE_BARRIER(___ps, seg, slot_ptr, val);
              ___SCMOBJ prev = ___CAST(___SCMOBJ,
                ___atomic_word_cas(___CAST(___VOLATILE ___WORD*, slot_ptr),
                                   ___CAST(___WORD, ___UNB2),
                                   ___CAST(___WORD, val), 2));
              enq_res = (prev == ___UNB2) ? ___TRU : ___FAL;
              if (___EXPECT_FALSE(wb_is_last)) {
                ___VOLATILE ___WORD *ct_p = ___CAST(___VOLATILE ___WORD*, &svec[33]);
                if (___conc_lfq_ct_raw_state(
                      ___CAST(int64_t, ___atomic_word_load(ct_p, 0)),
                      ___CAST(int64_t, ___FIX(448))) == 0u)
                  ___atomic_word_store(ct_p, ___FIX(448), 2);
              }
            } else {
              enq_res = seg;
              if (___EXPECT_FALSE(___conc_lfq_enq_closed_ticket_is_first_raw(
                    ___CAST(int64_t, t_raw), ___CAST(int64_t, ___FIX(448))))) {
                ___VOLATILE ___WORD *ct_p = ___CAST(___VOLATILE ___WORD*, &svec[33]);
                if (___conc_lfq_ct_raw_state(
                      ___CAST(int64_t, ___atomic_word_load(ct_p, 0)),
                      ___CAST(int64_t, ___FIX(448))) == 0u)
                  ___atomic_word_store(ct_p, ___FIX(448), 2);
              }
            }
            ___RESULT = enq_res;"
           tc val)
          #f)))
    (if (##eq? r #t)
        #t
        (%lfq-enq-slow! tc val r))))

(define (%lfq-enq-slow! tc val first-r)
  (let loop ((r first-r))
    (cond
      ((##eq? r #t) #t)
      ((%imm-sentinel-unused? r) (%lfq-enq-wb-slow! tc val))
      ((##eq? r #f) (loop (%lfq-enq-fast! tc val)))
      (else
       ;; `r` is the closed tail segment needing a lazily linked successor;
       ;; elect a single allocator via immediate CAS on svec[34] (#f -> #t) so
       ;; the winner allocates with zero spin while lagging producers briefly
       ;; poll r[32] with a preemption-aware bounded budget before falling back
       ;; to lock-free allocation + CAS on r[32].
       (let* ((existing
               (macro-if-c-compiled
                (##c-code
                 "___WORD *svec = ___BODY_AS(___ARG1, ___tVECTOR);
                  ___SCMOBJ nxt = ___gc_atomic_slot_load(&svec[32], 1);
                  if (nxt == ___FAL) {
                    ___VOLATILE ___WORD *cl_p = ___CAST(___VOLATILE ___WORD*, &svec[34]);
                    int elected = 0;
                    if (___CAST(___SCMOBJ, ___atomic_word_load(cl_p, 0)) == ___FAL) {
                      ___SCMOBJ prev_claim = ___CAST(___SCMOBJ,
                        ___atomic_word_cas(cl_p,
                                           ___CAST(___WORD, ___FAL),
                                           ___CAST(___WORD, ___TRU), 0));
                      elected = (prev_claim == ___FAL) ? 1 : 0;
                    }
                    if (!elected) {
                      unsigned int ythr = ___conc_unpack_yield_thr(
                        ___CAST(uint64_t, ___CAST(___UWORD,
                          ___WORD_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.yield_os_hint_threshold_))));
                      unsigned int wait_lim = ___conc_lfq_link_wait_spins(0, ythr);
                      unsigned int lspins;
                      for (lspins = 0u; lspins < wait_lim; lspins++) {
                        if (lspins >= 8u) ___CPU_RELAX();
                        nxt = ___gc_atomic_slot_load(&svec[32], 1);
                        if (nxt != ___FAL) break;
                      }
                    } else {
                      (void)___conc_lfq_link_wait_spins(1, 0u);
                    }
                  }
                  ___RESULT = nxt;"
                 r)
                (%slot-load-acq r 32)))
              (winner (if existing
                          existing
                          (let* ((new-seg (%make-lf-qseg))
                                 (prev (%slot-cas-acqrel! r 32 #f new-seg)))
                            (if (##not prev) new-seg prev)))))
         (%slot-cas-acqrel! tc 0 r winner)
         (loop (%lfq-enq-fast! tc val)))))))
(define (%lfq-enq-slow-entry! q val)
  (if (macro-lf-queue-fast? q)
      (let* ((tc (macro-lf-queue-tail q))
             (r (%lfq-enq-fast! tc val)))
        (cond
          ((##eq? r #t) #t)
          ((%imm-sentinel-unused? r) (%lfq-enq-wb-slow! tc val))
          (else (%lfq-enq-slow! tc val r))))
      (%raise-bad-type (macro-type-lf-queue) lf-queue-enqueue! q)))
(declare (inline))

(define (lf-queue-enqueue! q val)
  (declare (not interrupts-enabled))
  (if (macro-lf-queue-direct? q)
      (let* ((tc (macro-lf-queue-tail q))
             (r (%lfq-enq-fast! tc val)))
        (cond
          ((##eq? r #t) #t)
          ((%imm-sentinel-unused? r) (%lfq-enq-wb-slow! tc val))
          (else (%lfq-enq-slow! tc val r))))
      (%lfq-enq-slow-entry! q val)))

;; Single-shot zero-call loop-free fast path: returns dequeued item, ___UNB2
;; (or `empty-sent` when interpreted) if empty, or ___DELETED (or `retry-sent`)
;; to handle segment advancement, CAS contention, or slot cancellation in
;; outlined %lfq-deq-slow!. Bounded producer-lag spin and cancellation run
;; inline with zero C calls; cold SATB shading is deferred to %conc-satb-shade-*.
(##define-macro (%lfq-deq-fast! hc empty-sent retry-sent)
  `(macro-if-c-compiled
    (##c-code
     "___SCMOBJ hc = ___ARG1;
      ___WORD *hseg_p = ___BODY_AS(hc, ___tVECTOR);
      ___SCMOBJ seg = ___gc_atomic_slot_load(hseg_p, 1);
      ___WORD *svec = ___BODY_AS(seg, ___tVECTOR);
      ___VOLATILE ___WORD *ht_p = ___CAST(___VOLATILE ___WORD*, &svec[0]);
      ___VOLATILE ___WORD *ct_p = ___CAST(___VOLATILE ___WORD*, &svec[33]);
      ___SCMOBJ out = ___DELETED;
      do {
        /* Consumer-local 3-state cached tail on CL2 (svec[33], decoupled from
         * CL0 ht_p FAA traffic):
         *   < 448 : open (monotonic tail lower bound)
         *   == 448: tail-sealed (single direct FAA on ht_p)
         *   > 448 : head-drained (all 0..447 claimed; skip ht_p FAA completely). */
        ___WORD t0_raw = ___atomic_word_load(ct_p, 0);
        ___WORD h_raw;
        unsigned int ct_st = ___conc_lfq_ct_raw_state(
          ___CAST(int64_t, t0_raw), ___CAST(int64_t, ___FIX(448)));
        if (ct_st != 0u) {
          if (___EXPECT_FALSE(ct_st == 2u))
            break;
          goto do_faa;
        } else {
          ___WORD h0_raw = ___atomic_word_load(ht_p, 0);
          if (___EXPECT_FALSE(h0_raw >= ___FIX(448))) {
            ___atomic_word_store(ct_p, ___FIX(449), 0);
            break;
          }
          if (___EXPECT_FALSE(___conc_lfq_raw_near_tail(
                ___CAST(int64_t, h0_raw),
                ___CAST(int64_t, t0_raw),
                ___CAST(int64_t, ___FIX(2))))) {
            ___WORD t_live_raw = ___atomic_word_load(___CAST(___VOLATILE ___WORD*, &svec[16]), 0);
            if (t_live_raw > t0_raw) {
              unsigned int ythr_r = ___conc_unpack_yield_thr(
                ___CAST(uint64_t, ___CAST(___UWORD,
                  ___WORD_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.yield_os_hint_threshold_))));
              int64_t stride_raw = ___conc_lfq_ct_refresh_stride_raw_adaptive(
                ythr_r,
                ___CAST(int64_t, ___FIX(___CONC_LFQ_CT_REFRESH_STRIDE_LOW)),
                ___CAST(int64_t, ___FIX(___CONC_LFQ_CT_REFRESH_STRIDE)));
              unsigned int ract = ___conc_lfq_ct_refresh_raw_needed(
                ___CAST(int64_t, t0_raw),
                ___CAST(int64_t, h0_raw),
                ___CAST(int64_t, t_live_raw),
                stride_raw,
                ___CAST(int64_t, ___FIX(448)));
              if (ract != 0u) {
                int64_t store_ct_raw = ___conc_lfq_ct_refresh_raw_store(
                  ___CAST(int64_t, ___atomic_word_load(ct_p, 0)),
                  ___CAST(int64_t, t_live_raw),
                  ract,
                  ___CAST(int64_t, ___FIX(448)));
                if (store_ct_raw >= INT64_C(0))
                  ___atomic_word_store(ct_p, ___CAST(___WORD, store_ct_raw), 0);
              }
              t0_raw = (ract == 2u) ? ___FIX(448) : t_live_raw;
            }
            if (h0_raw >= t0_raw) {
              out = ___UNB2;
              break;
            }
            if (___EXPECT_FALSE(___conc_lfq_raw_near_tail(
                  ___CAST(int64_t, h0_raw),
                  ___CAST(int64_t, t0_raw),
                  ___CAST(int64_t, ___FIX(2))))) {
              ___WORD prev_h = ___atomic_word_cas(ht_p, h0_raw, h0_raw + ___FIX(1), 0);
              unsigned int cas_o = ___conc_lfq_deq_shallow_cas_raw_outcome(
                ___CAST(int64_t, prev_h),
                ___CAST(int64_t, h0_raw),
                ___CAST(int64_t, t0_raw),
                ___CAST(int64_t, ___FIX(448)));
              if (___EXPECT_FALSE(cas_o != 0u)) {
                if (cas_o == 1u) {
                  ___atomic_word_store(ct_p, ___FIX(449), 0);
                } else if (cas_o == 2u) {
                  ___WORD t_now_raw = ___atomic_word_load(___CAST(___VOLATILE ___WORD*, &svec[16]), 0);
                  if (prev_h >= t_now_raw)
                    out = ___UNB2;
                }
                break;
              }
              h_raw = h0_raw;
              goto check_last_slot;
            }
          }
do_faa:
          {
            h_raw = ___atomic_uword_fetch_add(ht_p, ___FIX(1), 0);
            if (___EXPECT_FALSE(h_raw >= ___FIX(448))) {
              ___atomic_word_store(ct_p, ___FIX(449), 0);
              break;
            }
          }
check_last_slot:
          if (___EXPECT_FALSE(h_raw == ___FIX(447)))
            ___atomic_word_store(ct_p, ___FIX(449), 0);
        }
        {
#if ___TB == 3 && ___LWS == 3
          ___WORD *slot_ptr = ___CAST(___WORD *,
            ___CAST(char *, svec) + ___conc_lfq_phys_slot_byte_off_cl28_raw(
              ___CAST(int64_t, h_raw)));
#else
          ___WORD phys = ___CAST(___WORD, ___conc_lfq_phys_slot_cl28_fast(___INT(h_raw)));
          ___WORD *slot_ptr = &svec[phys];
#endif
          /* Single acquire load establishes release->acquire happens-before
           * directly on the published fast path; outlined cold producer-lag
           * spin/cancel stays off the hot fallthrough with one shared clear exit. */
          ___SCMOBJ val = ___gc_atomic_slot_load(slot_ptr, 1);
          if (___EXPECT_TRUE(___conc_lfq_slot_is_value(
                ___CAST(uint64_t, ___CAST(___UWORD, val)),
                ___CAST(uint64_t, ___CAST(___UWORD, ___UNB2)),
                ___CAST(uint64_t, ___CAST(___UWORD, ___DELETED))))) {
finish_val:
            if (___conc_lfq_slot_clear_needed(___MEM_ALLOCATED(val)))
              ___atomic_word_store(___CAST(___VOLATILE ___WORD*, slot_ptr), ___CAST(___WORD, ___DELETED), 0);
            out = val;
            break;
          }
          if (___EXPECT_FALSE(val == ___UNB2)) {
            val = lfq_deq_lag_spin_slow(___ps, slot_ptr);
            if (___conc_lfq_slot_is_value(
                  ___CAST(uint64_t, ___CAST(___UWORD, val)),
                  ___CAST(uint64_t, ___CAST(___UWORD, ___UNB2)),
                  ___CAST(uint64_t, ___CAST(___UWORD, ___DELETED))))
              goto finish_val;
          }
        }
      } while (0);
      ___RESULT = out;"
     ,hc)
    ;; Interpreted fallback
    (let* ((seg (%slot-load-acq ,hc 0))
           (h0 (%slot-load-acq seg 0)))
      (cond
        ((##fx>= h0 448)
         (let ((nxt (%slot-load-acq seg 32)))
           (if nxt
               (begin (%slot-cas-acqrel! ,hc 0 seg nxt) ,retry-sent)
               ,empty-sent)))
        ((##fx>= h0 (%slot-load-acq seg 16))
         (let ((nxt (%slot-load-acq seg 32)))
           (if nxt
               (begin (%slot-cas-acqrel! ,hc 0 seg nxt) ,retry-sent)
               ,empty-sent)))
        (else
         (let ((h (##vector-inc! seg 0 1)))
           (if (##fx>= h 448)
               (let ((nxt (%slot-load-acq seg 32)))
                 (if nxt
                     (begin (%slot-cas-acqrel! ,hc 0 seg nxt) ,retry-sent)
                     ,empty-sent))
               (let* ((phys (##fx+ 48
                                   (##fx+ (##fxarithmetic-shift-left (##fxremainder h 28) 4)
                                          (##fxquotient h 28))))
                      (v (%slot-load-acq seg phys)))
                 (if (and (##not (##eq? v %lfq-slot-empty))
                          (##not (##eq? v %lfq-slot-cancelled)))
                     (begin
                       (##vector-set! seg phys %lfq-slot-cancelled)
                       v)
                     (let ((prev (##vector-cas! seg phys %lfq-slot-cancelled %lfq-slot-empty)))
                       (if (and (##not (##eq? prev %lfq-slot-empty))
                                (##not (##eq? prev %lfq-slot-cancelled)))
                           (begin
                             (##vector-set! seg phys %lfq-slot-cancelled)
                             prev)
                           (if (and (##fx>= (##fx+ h 1) (%slot-load-acq seg 16))
                                    (##not (%slot-load-acq seg 32)))
                               ,empty-sent
                               ,retry-sent))))))))))))

;; Inline macro invokes outlined C `lfq_deq_slow_step` directly inside
;; `%lfq-deq-retry!` and `%lfq-deq-or-retry!`, eliminating an extra non-tail
;; Scheme continuation frame on segment transitions and slot retries while
;; keeping interrupt checks between 64-try batches and preserving `%lfq-deq-slow!`.
(##define-macro (%lfq-deq-slow-loop! hc)
  `(let loop ()
     (let ((r (macro-if-c-compiled
               (##c-code "___RESULT = lfq_deq_slow_step(___ps, ___ARG1);" ,hc)
               (%lfq-deq-fast! ,hc %lfq-empty %lfq-retry))))
       (if (%imm-sentinel-retry? r %lfq-retry)
           (loop)
           r))))

;; Outlined slow dequeue path (interrupts enabled): handles segment transition
;; (h0/h >= 448), shallow CAS contention backoff, and cancelled-slot retries.
;; Always returns either ___UNB2 (%lfq-empty) or a dequeued value.
(declare (not inline))
(define (%lfq-deq-slow! hc)
  (%lfq-deq-slow-loop! hc))

(define (%lfq-deq-retry! q hc)
  (let ((r (%lfq-deq-slow-loop! hc)))
    (if (%imm-sentinel-empty? r %lfq-empty)
        (macro-lf-queue-empty-ret q)
        (or (%try-values-ok r) (%values-ok r)))))

(define (%lfq-deq-slow-entry! q)
  (if (macro-lf-queue-fast? q)
      (%lfq-deq-retry! q (macro-lf-queue-head q))
      (%raise-bad-type (macro-type-lf-queue) lf-queue-try-dequeue! q)))
(declare (inline))

;; Returns (values #t val) on success, or (values #f #f) when empty.
;; Single-shot zero-call pure-leaf fast path with (not interrupts-enabled):
;; producer-lag spin runs inline with zero C calls, while cold retries and SATB
;; shading tail-jump to outlined hosts with only 3 live values (zero stack slots).
(define (lf-queue-try-dequeue! q)
  (declare (not interrupts-enabled))
  (if (macro-lf-queue-direct? q)
      (let* ((hc (macro-lf-queue-head q))
             (r (%lfq-deq-fast! hc %lfq-empty %lfq-retry)))
        (cond
          ((%imm-sentinel-empty? r %lfq-empty) (macro-lf-queue-empty-ret q))
          ((%imm-sentinel-retry? r %lfq-retry) (%lfq-deq-retry! q hc))
          ((%conc-satb-needed? r) (%conc-satb-shade-ok! r))
          (else (or (%try-values-ok r) (%values-ok r)))))
      (%lfq-deq-slow-entry! q)))

(declare (not inline))
(define (%lfq-deq-or-retry! hc default)
  (let ((r (%lfq-deq-slow-loop! hc)))
    (if (%imm-sentinel-empty? r %lfq-empty)
        default
        r)))

(define (%lfq-deq-or-slow-entry! q default)
  (if (macro-lf-queue-fast? q)
      (%lfq-deq-or-retry! (macro-lf-queue-head q) default)
      (%raise-bad-type (macro-type-lf-queue) lf-queue-try-dequeue-or! q)))
(declare (inline))

;; Zero-closure single-value variant: returns dequeued value or `default` when empty.
(define (lf-queue-try-dequeue-or! q default)
  (declare (not interrupts-enabled))
  (if (macro-lf-queue-direct? q)
      (let* ((hc (macro-lf-queue-head q))
             (r (%lfq-deq-fast! hc %lfq-empty %lfq-retry)))
        (cond
          ((%imm-sentinel-empty? r %lfq-empty) default)
          ((%imm-sentinel-retry? r %lfq-retry) (%lfq-deq-or-retry! hc default))
          ((%conc-satb-needed? r) (%conc-satb-shade-or! r))
          (else r)))
      (%lfq-deq-or-slow-entry! q default)))

;; Amortized batch enqueue: enqueues `count` elements from vector `src` starting
;; at `start`, avoiding per-element cross-module GVM call overhead.
(define (lf-queue-enqueue-batch! q src start count)
  (if (and (macro-lf-queue-fast? q)
           (##vector? src)
           (##fixnum? start)
           (##fixnum? count)
           (##fx>= start 0)
           (##fx>= count 0)
           (##fx<= (##fx+ start count) (##vector-length src)))
      (let ((tc (macro-lf-queue-tail q))
            (end (##fx+ start count)))
        (let loop ((i start))
          (if (##fx< i end)
              (let* ((v (##vector-ref src i))
                     (r (%lfq-enq-fast! tc v)))
                (cond
                  ((##eq? r #t) #t)
                  ((%imm-sentinel-unused? r) (%lfq-enq-wb-slow! tc v))
                  (else (%lfq-enq-slow! tc v r)))
                (loop (##fx+ i 1)))
              count)))
      (%raise-bad-type (macro-type-lf-queue) lf-queue-enqueue-batch! q)))

;; Amortized batch dequeue: drains up to `max-n` elements into `dst` starting
;; at `start` and returns the exact number of elements dequeued.
(define (lf-queue-try-dequeue-batch! q dst start max-n)
  (if (and (macro-lf-queue-fast? q)
           (##vector? dst)
           (##fixnum? start)
           (##fixnum? max-n)
           (##fx>= start 0)
           (##fx>= max-n 0)
           (##fx<= (##fx+ start max-n) (##vector-length dst)))
      (let ((hc (macro-lf-queue-head q))
            (end (##fx+ start max-n)))
        (let loop ((i start) (got 0))
          (if (##fx< i end)
              (let ((r (%lfq-deq-fast! hc %lfq-empty %lfq-retry)))
                (cond
                  ((%imm-sentinel-empty? r %lfq-empty) got)
                  ((%imm-sentinel-retry? r %lfq-retry)
                   (let ((r2 (%lfq-deq-slow! hc)))
                     (if (%imm-sentinel-empty? r2 %lfq-empty)
                         got
                         (begin
                           (##vector-set! dst i r2)
                           (loop (##fx+ i 1) (##fx+ got 1))))))
                  (else
                   (if (%conc-satb-needed? r) (%conc-satb-shade-or! r))
                   (##vector-set! dst i r)
                   (loop (##fx+ i 1) (##fx+ got 1)))))
              got)))
      (%raise-bad-type (macro-type-lf-queue) lf-queue-try-dequeue-batch! q)))

;;;============================================================================
;;; 3. Lock-Free Bounded Chase-Lev Work-Stealing Deque (Single-Block C23 Fast Path)

(##define-type ws-deque
  id: 8B4E21C0-5F39-4E1A-A001-C04C00000004
  type-exhibitor: macro-type-ws-deque
  constructor: macro-make-ws-deque
  implementer: implement-type-ws-deque
  macros:
  prefix: macro-
  opaque:
  (mask      unprintable: read-only:)
  (cap       unprintable: read-only:)
  (slots     unprintable: read-only:)
  (top       unprintable: read-only:)
  (bottom    unprintable: read-only:)
  (empty-ret unprintable: read-only:))
(implement-type-ws-deque)

(##define-macro (macro-ws-deque-fast? x)
  `(and (##structure? ,x)
        (or (##eq? (##structure-type ,x) (macro-type-ws-deque))
            (macro-ws-deque? ,x))))

(##define-macro (macro-ws-deque-direct? x)
  `(and (##structure? ,x)
        (##eq? (##structure-type ,x) (macro-type-ws-deque))))

(define %ws-empty (##cons 'ws-empty 'ws-empty))

(define (%next-pow2 n)
  (let ((max-pow2
         (macro-if-c-compiled
          (##c-code
           "___UWORD mp2 = (___CAST(___UWORD, ___MAX_FIX) >> 1) + 1;
            ___RESULT = ___CAST(___SCMOBJ, mp2 << ___TB);")
          (let loop ((p 16))
            (let ((nxt (##fx+ p p)))
              (if (##fx<= nxt p) p (loop nxt)))))))
    (if (##fx> n max-pow2)
        (error "capacity exceeds maximum supported power of two" n)
        (let loop ((p 16))
          (if (##fx>= p n)
              p
              (loop (##fxarithmetic-shift-left p 1)))))))

(define (make-ws-deque #!optional (min-cap 256))
  (let* ((cap (%next-pow2 (if (and (##fixnum? min-cap) (##fx> min-cap 0)) min-cap 256)))
         (slots (##make-vector cap #f)))
    (macro-make-ws-deque (##fx- cap 1) cap slots
                         (%make-padded-ctr 0)
                         (%make-padded-ctr 0)
                         %empty-values-2)))

(define (ws-deque? obj)
  (macro-ws-deque-fast? obj))

(define (ws-deque-size dq)
  (if (macro-ws-deque-fast? dq)
      (let ((b (%ctr-load-acq (macro-ws-deque-bottom dq)))
            (t (%ctr-load-acq (macro-ws-deque-top dq))))
        (let ((d (##fx- b t)))
          (if (##fx> d 0) d 0)))
      (%raise-bad-type (macro-type-ws-deque) ws-deque-size dq)))

;; Outlined cold push host handling SATB old-slot shading and mature generational WB
;; so ws-deque-push! remains a zero-call pure leaf on fixnum/nursery pushes.
(declare (not inline))
(define (%ws-push-slow! dq val)
  (declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "___WORD *dqb = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD mask = ___INT(dqb[1]);
     ___SCMOBJ slots = dqb[3];
     ___WORD *bvec = ___BODY_AS(dqb[5], ___tVECTOR);
     ___SCMOBJ val = ___ARG2;
     ___VOLATILE ___WORD *bp = ___CAST(___VOLATILE ___WORD*, &bvec[0]);
     ___WORD b = ___INT(___atomic_word_load(bp, 0));
     ___WORD *sp = ___BODY_AS(slots, ___tVECTOR) + (b & mask);
     if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
       ___SCMOBJ old_v = ___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(sp));
       if (___MEM_ALLOCATED(old_v))
         ___EXT(___gc_satb_barrier_val)(___ps, old_v);
     }
     if (___MEM_ALLOCATED(val))
       ___GC_WRITE_BARRIER(___ps, slots, sp, val);
     ___atomic_word_store(___CAST(___VOLATILE ___WORD*, sp), ___CAST(___WORD, val), 0);
     ___atomic_word_store(bp, ___FIX(b + 1), 2);
     ___RESULT = ___TRU;"
    dq val)
   #f))
(define (%ws-push-slow-entry! dq val)
  (if (macro-ws-deque-fast? dq)
      (macro-if-c-compiled
       (let ((r
              (##c-code
               "___WORD *dqb = ___BODY_AS(___ARG1, ___tSTRUCTURE);
                ___WORD cap = ___INT(dqb[2]);
                ___WORD *tvec = ___BODY_AS(dqb[4], ___tVECTOR);
                ___WORD *bvec = ___BODY_AS(dqb[5], ___tVECTOR);
                ___VOLATILE ___WORD *bp = ___CAST(___VOLATILE ___WORD*, &bvec[0]);
                ___VOLATILE ___WORD *tp = ___CAST(___VOLATILE ___WORD*, &tvec[0]);
                ___WORD b = ___INT(___atomic_word_load(bp, 0));
                ___WORD cached_t = ___INT(___atomic_word_load(tp, 1));
                bvec[1] = ___FIX(cached_t);
                ___RESULT = (b - cached_t >= cap) ? ___FAL : ___TRU;"
               dq)))
         (if r (%ws-push-slow! dq val) #f))
       (let* ((bot-box (macro-ws-deque-bottom dq))
              (b (%ctr-load-acq bot-box))
              (t (%ctr-load-acq (macro-ws-deque-top dq)))
              (cap (macro-ws-deque-cap dq)))
         (if (##fx>= (##fx- b t) cap)
             #f
             (begin
               (srfi/230#vector-atomic-set! (macro-ws-deque-slots dq) (##fxand b (macro-ws-deque-mask dq)) val (memory-order relaxed))
               (let loop ((old (##vector-cas! bot-box 0 #!unbound #!unbound)))
                 (let ((prev (##vector-cas! bot-box 0 (##fx+ b 1) old)))
                   (if (##eq? prev old) #t (loop prev))))))))
      (%raise-bad-type (macro-type-ws-deque) ws-deque-push! dq)))
(declare (inline))

;; Owner-only push at bottom. Zero-call pure-leaf fast path when neither SATB
;; old-slot shading nor cold generational WB is required; otherwise leaves
;; sp/bp untouched and tail-jumps to non-interruptible %ws-push-slow!.
;; Returns #t on success, #f if full.
(define (ws-deque-push! dq val)
  (declare (not interrupts-enabled))
  (if (macro-ws-deque-direct? dq)
      (macro-if-c-compiled
       (let ((r
              (##c-code
               "___WORD *dqb = ___BODY_AS(___ARG1, ___tSTRUCTURE);
                ___WORD mask_raw = dqb[1];
                ___WORD cap_raw = dqb[2];
                ___SCMOBJ slots = dqb[3];
                ___WORD *tvec = ___BODY_AS(dqb[4], ___tVECTOR);
                ___WORD *bvec = ___BODY_AS(dqb[5], ___tVECTOR);
                ___SCMOBJ val = ___ARG2;
                ___VOLATILE ___WORD *bp = ___CAST(___VOLATILE ___WORD*, &bvec[0]);
                ___VOLATILE ___WORD *tp = ___CAST(___VOLATILE ___WORD*, &tvec[0]);
                ___WORD b_raw = ___atomic_word_load(bp, 0);
                ___WORD cached_t_raw = bvec[1];
                int is_full = 0;
                if (___EXPECT_FALSE(___conc_ws_push_raw_full(
                      ___CAST(int64_t, b_raw),
                      ___CAST(int64_t, cached_t_raw),
                      ___CAST(int64_t, cap_raw)))) {
                  cached_t_raw = ___atomic_word_load(tp, 1);
                  bvec[1] = cached_t_raw;
                  is_full = ___conc_ws_push_raw_full(
                    ___CAST(int64_t, b_raw),
                    ___CAST(int64_t, cached_t_raw),
                    ___CAST(int64_t, cap_raw));
                }
                if (___EXPECT_FALSE(is_full)) {
                  ___RESULT = ___FAL;
                } else {
#if ___TB == ___LWS
                  ___WORD *sp = ___CAST(___WORD *,
                    ___CAST(char *, ___BODY_AS(slots, ___tVECTOR))
                    + ___conc_ws_slot_byte_off_raw(
                        ___CAST(int64_t, b_raw), ___CAST(int64_t, mask_raw)));
#else
                  ___WORD *sp = ___BODY_AS(slots, ___tVECTOR)
                    + (___INT(b_raw) & ___INT(mask_raw));
#endif
                  int need_satb = ___conc_satb_shade_needed(
                    (___ps->mem.satb_active_ != 0),
                    ___MEM_ALLOCATED(___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(sp))));
                  int need_wb = 0;
#ifndef ___DISABLE_GENERATIONAL_GC
                  if (___MEM_ALLOCATED(val)) {
                    need_wb = ___conc_wb_slow_needed(
                      ___CAST(uintptr_t, sp),
                      ___CAST(uintptr_t, ___ps->mem.alloc_heap_start_),
                      ___CAST(uintptr_t, ___ps->mem.alloc_heap_limit_),
                      ___CAST(uintptr_t, ___ps->mem.wb_last_card_lo_),
                      ___CAST(uintptr_t, ___GC_CARD_WORDS) * ___WS,
                      ___CAST(uintptr_t, ___ps->mem.wb_young_lo_),
                      ___CAST(uintptr_t, ___ps->mem.wb_young_span_));
                  }
#endif
                  if (___EXPECT_FALSE(need_satb || need_wb)) {
                    ___RESULT = ___DELETED;
                  } else {
                    ___atomic_word_store(___CAST(___VOLATILE ___WORD*, sp), ___CAST(___WORD, val), 0);
                    ___atomic_word_store(bp, b_raw + ___FIX(1), 2);
                    ___RESULT = ___TRU;
                  }
                }"
               dq val)))
         (if (%imm-sentinel-retry? r %lfq-retry)
             (%ws-push-slow! dq val)
             r))
       (%ws-push-slow-entry! dq val))
      (%ws-push-slow-entry! dq val)))

(##define-macro (%ws-pop-raw! dq empty-sent)
  `(macro-if-c-compiled
    (##c-code
     "___WORD *dqb = ___BODY_AS(___ARG1, ___tSTRUCTURE);
      ___WORD mask_raw = dqb[1];
      ___SCMOBJ slots = dqb[3];
      ___WORD *tvec = ___BODY_AS(dqb[4], ___tVECTOR);
      ___WORD *bvec = ___BODY_AS(dqb[5], ___tVECTOR);
      ___VOLATILE ___WORD *bp = ___CAST(___VOLATILE ___WORD*, &bvec[0]);
      ___VOLATILE ___WORD *tp = ___CAST(___VOLATILE ___WORD*, &tvec[0]);
      ___WORD b_old_raw = ___atomic_word_load(bp, 0);
      ___WORD b_raw = b_old_raw - ___FIX(1);
      ___atomic_word_store(bp, b_raw, 4);
      ___WORD t_raw = ___atomic_word_load(tp, 4);
      unsigned int pst = ___conc_ws_pop_raw_state(
        ___CAST(int64_t, t_raw), ___CAST(int64_t, b_raw));
      if (pst != 0u) {
#if ___TB == ___LWS
        ___WORD *sp = ___CAST(___WORD *,
          ___CAST(char *, ___BODY_AS(slots, ___tVECTOR))
          + ___conc_ws_slot_byte_off_raw(
              ___CAST(int64_t, b_raw), ___CAST(int64_t, mask_raw)));
#else
        ___WORD *sp = ___BODY_AS(slots, ___tVECTOR)
          + (___INT(b_raw) & ___INT(mask_raw));
#endif
        ___SCMOBJ val = ___gc_atomic_slot_load(sp, 1);
        if (pst == 2u) {
          /* Dekker exclusive ownership of slot b: clear reference; cold SATB
           * shading is deferred to %conc-satb-shade-* with val live in R1. */
          ___atomic_word_store(___CAST(___VOLATILE ___WORD*, sp), ___CAST(___WORD, ___FAL), 0);
        } else {
          if (___atomic_word_cas(tp, t_raw, t_raw + ___FIX(1), 4) != t_raw) {
            val = ___UNB2;
          }
          ___atomic_word_store(bp, b_old_raw, 0);
        }
        ___RESULT = val;
      } else {
        ___atomic_word_store(bp, b_old_raw, 0);
        ___RESULT = ___UNB2;
      }"
     ,dq)
    (let* ((bot-box (macro-ws-deque-bottom ,dq))
           (b (##fx- (%ctr-load-acq bot-box) 1))
           (top-box (macro-ws-deque-top ,dq))
           (slots (macro-ws-deque-slots ,dq))
           (idx (##fxand b (macro-ws-deque-mask ,dq))))
      (let loop ((old (##vector-cas! bot-box 0 #!unbound #!unbound)))
        (let ((prev (##vector-cas! bot-box 0 b old)))
          (if (##not (##eq? prev old)) (loop prev))))
      (let ((t (%ctr-load-acq top-box)))
        (cond
          ((##fx< t b)
           (let ((val (%slot-load-acq slots idx)))
             (##vector-set! slots idx #f)
             val))
          ((##fx= t b)
           (let* ((val (%slot-load-acq slots idx))
                  (prev (##vector-cas! top-box 0 (##fx+ t 1) t)))
             (let loop ((old (##vector-cas! bot-box 0 #!unbound #!unbound)))
               (let ((prev2 (##vector-cas! bot-box 0 (##fx+ b 1) old)))
                 (if (##not (##eq? prev2 old)) (loop prev2))))
             (if (##fx= prev t) val ,empty-sent)))
          (else
           (let loop ((old (##vector-cas! bot-box 0 #!unbound #!unbound)))
             (let ((prev2 (##vector-cas! bot-box 0 (##fx+ b 1) old)))
               (if (##not (##eq? prev2 old)) (loop prev2))))
           ,empty-sent))))))

;; Single-arg zero-call pure-leaf Chase-Lev steal: defers mask/slots loads until
;; after a relaxed non-empty peek, executes the first RCpc/SEQ_CST Dekker steal
;; inline with zero C calls, exits immediately on empty/thin/storm CAS losses,
;; and returns ___DELETED to tail-jump to outlined %ws-steal-retry-* hosts.
(##define-macro (%ws-steal-raw! dq empty-sent)
  `(macro-if-c-compiled
    (##c-code
     "___WORD *dqb = ___BODY_AS(___ARG1, ___tSTRUCTURE);
      ___WORD *tvec = ___BODY_AS(dqb[4], ___tVECTOR);
      ___WORD *bvec = ___BODY_AS(dqb[5], ___tVECTOR);
      ___VOLATILE ___WORD *tp = ___CAST(___VOLATILE ___WORD*, &tvec[0]);
      ___VOLATILE ___WORD *bp = ___CAST(___VOLATILE ___WORD*, &bvec[0]);
      ___SCMOBJ res = ___UNB2;
      ___WORD t_raw = ___atomic_word_load(tp, 1);
      ___WORD b_raw = ___atomic_word_load(bp, 1);
      if (___conc_ws_steal_raw_nonempty(
            ___CAST(int64_t, t_raw),
            ___CAST(int64_t, b_raw))) {
        ___WORD mask_raw = dqb[1];
        ___WORD *svec = ___BODY_AS(dqb[3], ___tVECTOR);
#if ___TB == ___LWS
        ___WORD *sp = ___CAST(___WORD *,
          ___CAST(char *, svec) + ___conc_ws_slot_byte_off_raw(
            ___CAST(int64_t, t_raw), ___CAST(int64_t, mask_raw)));
#else
        ___WORD *sp = &svec[___INT(t_raw) & ___INT(mask_raw)];
#endif
        ___SCMOBJ val = ___gc_atomic_slot_load(sp, 0);
        ___WORD prev_t = ___atomic_word_cas(tp, t_raw, t_raw + ___FIX(1), 4);
        if (___EXPECT_TRUE(prev_t == t_raw)) {
          if (___ps->mem.cas_backoff_slot_ == tp &&
              ___ps->mem.cas_backoff_streak_ > 1u)
            ___ps->mem.cas_backoff_streak_ >>= 1;
          res = val;
        } else if (___conc_ws_steal_raw_retry_single(
                     ___CAST(int64_t, prev_t),
                     ___CAST(int64_t, t_raw),
                     ___CAST(int64_t, b_raw),
                     ___CAST(int64_t, ___FIX(1)),
                     ___CAST(int64_t, ___FIX(2)))) {
          res = ___DELETED;
        }
      }
      ___RESULT = res;"
     ,dq)
    (let* ((top-box (macro-ws-deque-top ,dq))
           (bot-box (macro-ws-deque-bottom ,dq))
           (t (%ctr-load-acq top-box))
           (b (%ctr-load-acq bot-box)))
      (if (##fx< t b)
          (let* ((val (%slot-load-acq (macro-ws-deque-slots ,dq) (##fxand t (macro-ws-deque-mask ,dq))))
                 (prev (##vector-cas! top-box 0 (##fx+ t 1) t)))
            (if (##fx= prev t) val ,empty-sent))
          ,empty-sent))))

;; Inline macro expands `ws_steal_retry_slow` call directly inside outlined
;; `%ws-steal-retry-ok!` / `%ws-steal-retry-or!`, eliminating an extra non-tail
;; Scheme continuation frame on every steal retry while keeping `try-steal!`
;; and `try-steal-or!` pure zero-call leaves.
(##define-macro (%ws-steal-retry-raw-inline! dq)
  `(macro-if-c-compiled
    (##c-code
     "___WORD *dqb = ___BODY_AS(___ARG1, ___tSTRUCTURE);
      ___WORD mask_raw = dqb[1];
      ___WORD *svec = ___BODY_AS(dqb[3], ___tVECTOR);
      ___WORD *tvec = ___BODY_AS(dqb[4], ___tVECTOR);
      ___WORD *bvec = ___BODY_AS(dqb[5], ___tVECTOR);
      ___VOLATILE ___WORD *tp = ___CAST(___VOLATILE ___WORD*, &tvec[0]);
      ___VOLATILE ___WORD *bp = ___CAST(___VOLATILE ___WORD*, &bvec[0]);
      ___RESULT = ws_steal_retry_slow(___ps, svec, mask_raw, tp, bp);"
     ,dq)
    %ws-empty))

(declare (not inline))
(define (%ws-steal-retry-raw! dq)
  (declare (not interrupts-enabled))
  (%ws-steal-retry-raw-inline! dq))

(define (%ws-steal-retry-ok! dq)
  (declare (not interrupts-enabled))
  (let ((r (%ws-steal-retry-raw-inline! dq)))
    (if (%imm-sentinel-empty? r %ws-empty)
        (macro-ws-deque-empty-ret dq)
        (or (%try-values-ok r) (%values-ok r)))))

(define (%ws-steal-retry-or! dq default)
  (declare (not interrupts-enabled))
  (let ((r (%ws-steal-retry-raw-inline! dq)))
    (if (%imm-sentinel-empty? r %ws-empty)
        default
        r)))

(define (%ws-pop-slow-entry! dq)
  (if (macro-ws-deque-fast? dq)
      (let ((r (%ws-pop-raw! dq %ws-empty)))
        (cond
          ((%imm-sentinel-empty? r %ws-empty) (macro-ws-deque-empty-ret dq))
          ((%conc-satb-needed? r) (%conc-satb-shade-ok! r))
          (else (or (%try-values-ok r) (%values-ok r)))))
      (%raise-bad-type (macro-type-ws-deque) ws-deque-try-pop! dq)))

(define (%ws-pop-or-slow-entry! dq default)
  (if (macro-ws-deque-fast? dq)
      (let ((r (%ws-pop-raw! dq %ws-empty)))
        (cond
          ((%imm-sentinel-empty? r %ws-empty) default)
          ((%conc-satb-needed? r) (%conc-satb-shade-or! r))
          (else r)))
      (%raise-bad-type (macro-type-ws-deque) ws-deque-try-pop-or! dq)))

(define (%ws-steal-slow-entry! dq)
  (if (macro-ws-deque-fast? dq)
      (let ((r (%ws-steal-raw! dq %ws-empty)))
        (cond
          ((%imm-sentinel-empty? r %ws-empty) (macro-ws-deque-empty-ret dq))
          ((%imm-sentinel-retry? r %lfq-retry) (%ws-steal-retry-ok! dq))
          (else (or (%try-values-ok r) (%values-ok r)))))
      (%raise-bad-type (macro-type-ws-deque) ws-deque-try-steal! dq)))

(define (%ws-steal-or-slow-entry! dq default)
  (if (macro-ws-deque-fast? dq)
      (let ((r (%ws-steal-raw! dq %ws-empty)))
        (cond
          ((%imm-sentinel-empty? r %ws-empty) default)
          ((%imm-sentinel-retry? r %lfq-retry) (%ws-steal-retry-or! dq default))
          (else r)))
      (%raise-bad-type (macro-type-ws-deque) ws-deque-try-steal-or! dq)))
(declare (inline))

;; Owner-only LIFO pop from bottom. Returns (values #t val) or (values #f #f).
(define (ws-deque-try-pop! dq)
  (declare (not interrupts-enabled))
  (if (macro-ws-deque-direct? dq)
      (let ((r (%ws-pop-raw! dq %ws-empty)))
        (cond
          ((%imm-sentinel-empty? r %ws-empty) (macro-ws-deque-empty-ret dq))
          ((%conc-satb-needed? r) (%conc-satb-shade-ok! r))
          (else (or (%try-values-ok r) (%values-ok r)))))
      (%ws-pop-slow-entry! dq)))

;; Concurrent thief FIFO steal from top. Returns (values #t val) or (values #f #f).
(define (ws-deque-try-steal! dq)
  (declare (not interrupts-enabled))
  (if (macro-ws-deque-direct? dq)
      (let ((r (%ws-steal-raw! dq %ws-empty)))
        (cond
          ((%imm-sentinel-empty? r %ws-empty) (macro-ws-deque-empty-ret dq))
          ((%imm-sentinel-retry? r %lfq-retry) (%ws-steal-retry-ok! dq))
          (else (or (%try-values-ok r) (%values-ok r)))))
      (%ws-steal-slow-entry! dq)))

;; Zero-closure owner-only LIFO pop: returns popped item or `default` when empty.
(define (ws-deque-try-pop-or! dq default)
  (declare (not interrupts-enabled))
  (if (macro-ws-deque-direct? dq)
      (let ((r (%ws-pop-raw! dq %ws-empty)))
        (cond
          ((%imm-sentinel-empty? r %ws-empty) default)
          ((%conc-satb-needed? r) (%conc-satb-shade-or! r))
          (else r)))
      (%ws-pop-or-slow-entry! dq default)))

;; Zero-closure concurrent thief FIFO steal: returns stolen item or `default` when empty.
(define (ws-deque-try-steal-or! dq default)
  (declare (not interrupts-enabled))
  (if (macro-ws-deque-direct? dq)
      (let ((r (%ws-steal-raw! dq %ws-empty)))
        (cond
          ((%imm-sentinel-empty? r %ws-empty) default)
          ((%imm-sentinel-retry? r %lfq-retry) (%ws-steal-retry-or! dq default))
          (else r)))
      (%ws-steal-or-slow-entry! dq default)))

;; Amortized-fence half-batch work-stealing: steals up to min(max-n, max(1, avail/2))
;; items from top into `dst` starting at `start` and returns the exact count stolen.
;; Each item is claimed via SEQ_CST CAS(tp, t, t+1) with SEQ_CST load(bp) on steps >= 1,
;; preserving exact Chase-Lev LIFO mutual exclusion against concurrent owner pops.
(define (ws-deque-try-steal-batch! dq dst start max-n)
  (if (and (macro-ws-deque-fast? dq)
           (##vector? dst)
           (##fixnum? start)
           (##fixnum? max-n)
           (##fx>= start 0)
           (##fx>= max-n 0)
           (##fx<= (##fx+ start max-n) (##vector-length dst)))
      (if (##fx= max-n 0)
          0
          (macro-if-c-compiled
           (##c-code
            "___WORD *dqb = ___BODY_AS(___ARG1, ___tSTRUCTURE);
             ___SCMOBJ dst = ___ARG2;
             ___WORD start = ___INT(___ARG3);
             ___WORD max_n = ___INT(___ARG4);
             ___WORD *tvec = ___BODY_AS(dqb[4], ___tVECTOR);
             ___WORD *bvec = ___BODY_AS(dqb[5], ___tVECTOR);
             ___VOLATILE ___WORD *tp = ___CAST(___VOLATILE ___WORD*, &tvec[0]);
             ___VOLATILE ___WORD *bp = ___CAST(___VOLATILE ___WORD*, &bvec[0]);
             ___WORD got = 0;
             ___WORD t_peek = ___atomic_word_load(tp, 0);
             ___WORD b_peek = ___atomic_word_load(bp, 0);
             if (t_peek < b_peek) {
               ___WORD mask = ___INT(dqb[1]);
               ___WORD *svec = ___BODY_AS(dqb[3], ___tVECTOR);
               ___WORD *dvec = ___BODY_AS(dst, ___tVECTOR);
               int attempt;
               for (attempt = 0; attempt < 3 && got == 0; attempt++) {
                 ___WORD t = ___INT(___atomic_word_load(tp, 1));
                 ___WORD b = ___INT(___atomic_word_load(bp, 1));
                 if (t >= b) break;
                 {
                   ___WORD avail = b - t;
                   ___WORD half = avail >> 1;
                   ___WORD target = (half > 0) ? half : 1;
                   if (target > max_n) target = max_n;
                   while (got < target) {
                     if (got > 0) {
                       b = ___INT(___atomic_word_load(bp, 1));
                       if (t >= b) break;
                     }
                     {
                       ___SCMOBJ val = ___gc_atomic_slot_load(&svec[t & mask], 0);
                       ___WORD prev_t = ___atomic_word_cas(tp, ___FIX(t), ___FIX(t + 1), 4);
                       if (prev_t == ___FIX(t)) {
                         ___WORD *dp = &dvec[start + got];
                         if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                           ___SCMOBJ old_d = ___CAST(___SCMOBJ, *dp);
                           if (___MEM_ALLOCATED(old_d))
                             ___EXT(___gc_satb_barrier_val)(___ps, old_d);
                         }
                         if (___MEM_ALLOCATED(val))
                           ___GC_WRITE_BARRIER(___ps, dst, dp, val);
                         *dp = ___CAST(___WORD, val);
                         got++;
                         t++;
                       } else {
                         ___WORD pt = ___INT(prev_t);
                         if (got > 0 || pt >= b || (b - pt) <= 1 || (pt - t) > 1) {
                           attempt = 3;
                           break;
                         }
                         if (attempt < 2)
                           ___gc_cas_contention_backoff(___ps, tp, 1);
                         break;
                       }
                     }
                   }
                 }
               }
               if (got > 0 && ___ps->mem.cas_backoff_slot_ == tp &&
                   ___ps->mem.cas_backoff_streak_ > 1u)
                 ___ps->mem.cas_backoff_streak_ >>= 1;
             }
             ___RESULT = ___FIX(got);"
            dq dst start max-n)
           ;; Interpreted fallback
           (let* ((avail (ws-deque-size dq))
                  (half (##fxarithmetic-shift-right avail 1))
                  (want (if (##fx> half 0) half 1))
                  (target (if (##fx< want max-n) want max-n)))
             (if (##fx<= avail 0)
                 0
                 (let loop ((got 0))
                   (if (##fx< got target)
                       (let ((r (%ws-steal-raw! dq %ws-empty)))
                         (if (%imm-sentinel-empty? r %ws-empty)
                             got
                             (begin
                               (##vector-set! dst (##fx+ start got) r)
                               (loop (##fx+ got 1)))))
                       got))))))
      (%raise-bad-type (macro-type-ws-deque) ws-deque-try-steal-batch! dq)))

;;;============================================================================
;;; 4. Wait-Free-Read / Lock-Free-Write Sharded Concurrent Hash Table

(##define-type concurrent-table
  id: 8B4E21C0-5F39-4E1A-A001-C04C00000005
  type-exhibitor: macro-type-concurrent-table
  constructor: macro-make-concurrent-table
  implementer: implement-type-concurrent-table
  macros:
  prefix: macro-
  opaque:
  (mask      unprintable: read-only:)
  (buckets   unprintable: read-only:)
  (eq-fn     unprintable: read-only:)
  (hash-fn   unprintable: read-only:)
  (count     unprintable: read-only:)
  (fast-mode unprintable: read-only:))
(implement-type-concurrent-table)

(##define-macro (macro-concurrent-table-fast? x)
  `(and (##structure? ,x)
        (or (##eq? (##structure-type ,x) (macro-type-concurrent-table))
            (macro-concurrent-table? ,x))))

(##define-macro (macro-concurrent-table-direct? x)
  `(and (##structure? ,x)
        (##eq? (##structure-type ,x) (macro-type-concurrent-table))))

;; Shared immutable empty flat bucket vector: #(k0 v0 k1 v1 ...)
(define %ct-empty-bucket (##vector))

(define (make-concurrent-table #!optional (min-buckets 64) (eq-fn equal?) (hash-fn equal?-hash))
  (if (##not (##procedure? eq-fn))
      (error "make-concurrent-table: expected equality procedure" eq-fn))
  (if (##not (##procedure? hash-fn))
      (error "make-concurrent-table: expected hash procedure" hash-fn))
  (let* ((nb (%next-pow2 (if (and (##fixnum? min-buckets) (##fx> min-buckets 0)) min-buckets 64)))
         (buckets (##make-vector nb %ct-empty-bucket))
         (fast? (or (and (##eq? eq-fn equal?) (##eq? hash-fn equal?-hash))
                    (and (##eq? eq-fn eq?) (##eq? hash-fn eq?-hash)))))
    (macro-make-concurrent-table (##fx- nb 1) buckets eq-fn hash-fn (%make-padded-ctr 0) fast?)))

(define (concurrent-table? obj)
  (macro-concurrent-table-fast? obj))

(##define-macro (%ct-fixnum-hash key mask)
  `(macro-if-c-compiled
    (##c-code
     "___U64 h = ___CAST(___U64, ___CAST(___UWORD, ___ARG1)) * ___CAST(___U64, 11400714819323198485ULL);
      ___RESULT = ___FIX((___WORD)((h >> 32) & ___CAST(___U64, ___INT(___ARG2))));"
     ,key ,mask)
    (##fxand (equal?-hash ,key) ,mask)))

;; 3-register-arg zero-frame fast fixnum lookup (ct, key, default -> zero GVM stack spills).
(##define-macro (%ct-fast-fixnum-ref ct key default)
  `(macro-if-c-compiled
    (##c-code
     "___WORD *ctb = ___BODY_AS(___ARG1, ___tSTRUCTURE);
      ___SCMOBJ bvec = ctb[2];
      ___SCMOBJ key = ___ARG2;
      ___SCMOBJ res = ___ARG3;
      uint64_t h = (uint64_t)___CAST(___UWORD, key) * UINT64_C(11400714819323198485);
#if ___TB == ___LWS && ___TB < 32
      uint64_t boff = ___conc_ct_hash_byte_off(h, (uint64_t)___CAST(___UWORD, ctb[1]), (unsigned int)___TB);
      ___WORD *slot = ___CAST(___WORD *, ___CAST(char *, ___BODY_AS(bvec, ___tVECTOR)) + boff);
#else
      ___WORD idx = (___WORD)((h >> 32) & (uint64_t)___CAST(___UWORD, ___INT(ctb[1])));
      ___WORD *slot = ___BODY_AS(bvec, ___tVECTOR) + idx;
#endif
      ___SCMOBJ bv = ___gc_atomic_slot_load(slot, 1);
      ___WORD *elems = ___BODY_AS(bv, ___tVECTOR);
      ___UWORD bbytes = ___HD_BYTES(___VECTOR_HEADER(bv));
      if (___EXPECT_TRUE(___conc_ct_bucket_has_pair_at(
            (uint64_t)bbytes, UINT64_C(0), (uint64_t)(2u * ___WS)))) {
        if (___EXPECT_TRUE(___EQP(___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(&elems[0])), key))) {
          res = ___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(&elems[1]));
        } else if (___conc_ct_bucket_has_pair_at(
                     (uint64_t)bbytes, (uint64_t)(2u * ___WS), (uint64_t)(2u * ___WS))) {
          if (___EQP(___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(&elems[2])), key)) {
            res = ___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(&elems[3]));
          } else {
            char *p = ___CAST(char *, elems + 4);
            char *end = ___CAST(char *, elems) + bbytes;
            while (p < end) {
              ___WORD *pw = ___CAST(___WORD *, p);
              if (___EQP(___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(&pw[0])), key)) {
                res = ___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(&pw[1]));
                break;
              }
              p += 2 * ___WS;
            }
          }
        }
      }
      ___RESULT = res;"
     ,ct ,key ,default)
    (let* ((bv (%slot-load-acq (macro-concurrent-table-buckets ,ct)
                               (##fxand (equal?-hash ,key) (macro-concurrent-table-mask ,ct))))
           (len (##vector-length bv)))
      (let loop ((i 0))
        (cond
          ((##fx>= i len) ,default)
          ((##eq? (##vector-ref bv i) ,key) (##vector-ref bv (##fx+ i 1)))
          (else (loop (##fx+ i 2))))))))

(##define-macro (%ct-vec-find-eq bv key)
  `(macro-if-c-compiled
    (##c-code
     "___SCMOBJ bv = ___ARG1;
      ___SCMOBJ key = ___ARG2;
      ___WORD *elems = ___BODY_AS(bv, ___tVECTOR);
      ___SIZE_TS len = ___INT(___VECTORLENGTH(bv));
      ___SCMOBJ res = ___FAL;
      if (___EXPECT_TRUE(len > 0)) {
        if (___EXPECT_TRUE(___EQP(___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(&elems[0])), key))) {
          res = ___FIX(0);
        } else {
          ___WORD *p = elems + 2;
          ___WORD *end = elems + len;
          while (p < end) {
            if (___EQP(___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(&p[0])), key)) {
              res = ___FIX((___WORD)(p - elems));
              break;
            }
            p += 2;
          }
        }
      }
      ___RESULT = res;"
     ,bv ,key)
    (let ((len (##vector-length ,bv)))
      (let loop ((i 0))
        (cond
          ((##fx>= i len) #f)
          ((##eq? (##vector-ref ,bv i) ,key) i)
          (else (loop (##fx+ i 2))))))))

(##define-macro (%ct-vec-copy-range! dst doff src soff n)
  `(macro-if-c-compiled
    (##c-code
     "___SCMOBJ dst = ___ARG1;
      ___WORD doff = ___INT(___ARG2);
      ___SCMOBJ src = ___ARG3;
      ___WORD soff = ___INT(___ARG4);
      ___WORD n = ___INT(___ARG5);
      ___WORD *dp = ___BODY_AS(dst, ___tVECTOR) + doff;
      ___WORD *sp = ___BODY_AS(src, ___tVECTOR) + soff;
      ___WORD i;
      for (i = 0; i < n; i++) {
        ___SCMOBJ v = ___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(&sp[i]));
        if (___MEM_ALLOCATED(v))
          ___GC_WRITE_BARRIER(___ps, dst, &dp[i], v);
        ___WORD_STORE_RELAXED(&dp[i], ___CAST(___WORD, v));
      }
      ___RESULT = dst;"
     ,dst ,doff ,src ,soff ,n)
    (let loop ((i 0))
      (if (##fx< i ,n)
          (begin
            (##vector-set! ,dst (##fx+ ,doff i) (##vector-ref ,src (##fx+ ,soff i)))
            (loop (##fx+ i 1)))
          ,dst))))

(define (%ct-bucket-idx ct key)
  (let ((mask (macro-concurrent-table-mask ct)))
    (if (and (macro-concurrent-table-fast-mode ct) (##fixnum? key))
        (%ct-fixnum-hash key mask)
        (let ((h ((macro-concurrent-table-hash-fn ct) key)))
          (cond
            ((##fixnum? h) (##fxand h mask))
            ((##bignum? h) (##fxand (##modulo h (##fx+ mask 1)) mask))
            (else (error "concurrent-table: hash function must return an exact integer" h)))))))

(define (%ct-vec-find bv key eq-fn)
  (let ((len (##vector-length bv)))
    (let loop ((i 0))
      (cond
        ((##fx>= i len) #f)
        ((eq-fn (##vector-ref bv i) key) i)
        (else (loop (##fx+ i 2)))))))

;; 2-register-arg zero-GVM-spill full-vector COW copy with immediate WB bypass.
(##define-macro (%ct-vec-copy-all! dst src)
  `(macro-if-c-compiled
    (##c-code
     "___SCMOBJ dst = ___ARG1;
      ___SCMOBJ src = ___ARG2;
      ___WORD *dp = ___BODY_AS(dst, ___tVECTOR);
      ___WORD *sp = ___BODY_AS(src, ___tVECTOR);
      ___WORD n = ___INT(___VECTORLENGTH(src));
      ___WORD i;
      for (i = 0; i < n; i++) {
        ___SCMOBJ v = ___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(&sp[i]));
        if (___MEM_ALLOCATED(v))
          ___GC_WRITE_BARRIER(___ps, dst, &dp[i], v);
        ___WORD_STORE_RELAXED(&dp[i], ___CAST(___WORD, v));
      }
      ___RESULT = dst;"
     ,dst ,src)
    (let ((n (##vector-length ,src)))
      (let loop ((i 0))
        (if (##fx< i n)
            (begin
              (##vector-set! ,dst i (##vector-ref ,src i))
              (loop (##fx+ i 1)))
            ,dst)))))

;; Copy-on-write immutable flat bucket vector replace (zero 5-arg stack spills).
;; (> (vector-length nxt) (vector-length cur)) is #t iff key did NOT exist.
(define (%ct-vec-replace-at cur pos key val)
  (let ((len (##vector-length cur)))
    (if pos
        (let ((nxt (##make-vector len #f)))
          (%ct-vec-copy-all! nxt cur)
          (##vector-set! nxt (##fx+ pos 1) val)
          nxt)
        (let ((nxt (##make-vector (##fx+ len 2) #f)))
          (%ct-vec-copy-all! nxt cur)
          (##vector-set! nxt len key)
          (##vector-set! nxt (##fx+ len 1) val)
          nxt))))

;; Copy-on-write immutable flat bucket vector delete.
;; (eq? nxt cur) is #t iff key was NOT found.
(define (%ct-vec-delete cur key eq-fn)
  (let ((pos (%ct-vec-find cur key eq-fn)))
    (if (##not pos)
        cur
        (let ((len (##vector-length cur)))
          (if (##fx= len 2)
              %ct-empty-bucket
              (let ((nxt (##make-vector (##fx- len 2) #f)))
                (%ct-vec-copy-range! nxt 0 cur 0 pos)
                (%ct-vec-copy-range! nxt pos cur (##fx+ pos 2) (##fx- len (##fx+ pos 2)))
                nxt))))))

(define (concurrent-table-size ct)
  (if (macro-concurrent-table-fast? ct)
      (let ((n (%ctr-load-acq (macro-concurrent-table-count ct))))
        (if (##fx> n 0) n 0))
      (%raise-bad-type (macro-type-concurrent-table) concurrent-table-size ct)))

(declare (not inline))
(define (%ct-ref-slow ct key default)
  (if (macro-concurrent-table-fast? ct)
      (let* ((bv (%slot-load-acq (macro-concurrent-table-buckets ct) (%ct-bucket-idx ct key)))
             (pos (%ct-vec-find bv key (macro-concurrent-table-eq-fn ct))))
        (if pos (##vector-ref bv (##fx+ pos 1)) default))
      (%raise-bad-type (macro-type-concurrent-table) concurrent-table-ref ct)))
(declare (inline))

;; Wait-free read: single-pointer direct type check + single acquire load +
;; contiguous immutable flat bucket scan. Unified outlined slow path handles
;; cross-module UUID matches, non-fixnum keys, custom comparators, and errors.
(define (concurrent-table-ref ct key #!optional (default #f))
  (declare (not interrupts-enabled))
  (if (and (macro-concurrent-table-direct? ct)
           (macro-concurrent-table-fast-mode ct)
           (##fixnum? key))
      (%ct-fast-fixnum-ref ct key default)
      (%ct-ref-slow ct key default)))

;; Single-block fixnum bucket probe returning required COW vector length
;; (> 0 for update of existing key, < 0 negated new length for insert).
(##define-macro (%ct-fixnum-probe-len ct key)
  `(macro-if-c-compiled
    (##c-code
     "___WORD *ctb = ___BODY_AS(___ARG1, ___tSTRUCTURE);
      ___SCMOBJ key = ___ARG2;
      uint64_t h = (uint64_t)___CAST(___UWORD, key) * UINT64_C(11400714819323198485);
      ___WORD *bvec = ___BODY_AS(ctb[2], ___tVECTOR);
#if ___TB == ___LWS && ___TB < 32
      uint64_t boff = ___conc_ct_hash_byte_off(h, (uint64_t)___CAST(___UWORD, ctb[1]), (unsigned int)___TB);
      ___WORD *slot = ___CAST(___WORD *, ___CAST(char *, bvec) + boff);
#else
      ___WORD *slot = &bvec[___CAST(___WORD, h >> 32) & ___INT(ctb[1])];
#endif
      ___SCMOBJ bv = ___gc_atomic_slot_load(slot, 1);
      ___WORD *elems = ___BODY_AS(bv, ___tVECTOR);
      ___WORD len = ___INT(___VECTORLENGTH(bv));
      ___WORD i;
      ___WORD enc = -(len + 2);
      for (i = 0; i < len; i += 2) {
        if (___EQP(___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(&elems[i])), key)) {
          enc = len;
          break;
        }
      }
      ___RESULT = ___FIX(enc);"
     ,ct ,key)
    (let* ((bv (%slot-load-acq (macro-concurrent-table-buckets ,ct)
                               (%ct-fixnum-hash ,key (macro-concurrent-table-mask ,ct))))
           (len (##vector-length bv)))
      (if (%ct-vec-find-eq bv ,key) len (##fx- 0 (##fx+ len 2))))))

;; Fused COW fill + release CAS + insert count update for fixnum fast mode.
;; Reloads bucket vector fresh after `nxt` allocation, verifies exact length
;; match against the CAS snapshot, and bypasses per-slot write barriers when
;; `nxt` lies inside the processor's local nursery.
(##define-macro (%ct-fixnum-fill-cas! ct key val nxt)
  `(macro-if-c-compiled
    (##c-code
     "___WORD *ctb = ___BODY_AS(___ARG1, ___tSTRUCTURE);
      ___SCMOBJ key = ___ARG2;
      ___SCMOBJ val = ___ARG3;
      ___SCMOBJ nxt = ___ARG4;
      uint64_t h = (uint64_t)___CAST(___UWORD, key) * UINT64_C(11400714819323198485);
      ___SCMOBJ buckets = ctb[2];
      ___WORD *bvec = ___BODY_AS(buckets, ___tVECTOR);
#if ___TB == ___LWS && ___TB < 32
      uint64_t boff = ___conc_ct_hash_byte_off(h, (uint64_t)___CAST(___UWORD, ctb[1]), (unsigned int)___TB);
      ___WORD *slot_p = ___CAST(___WORD *, ___CAST(char *, bvec) + boff);
#else
      ___WORD *slot_p = &bvec[___CAST(___WORD, h >> 32) & ___INT(ctb[1])];
#endif
      ___SCMOBJ cur = ___gc_atomic_slot_load(slot_p, 1);
      ___WORD *sp = ___BODY_AS(cur, ___tVECTOR);
      ___WORD len = ___INT(___VECTORLENGTH(cur));
      ___WORD nlen = ___INT(___VECTORLENGTH(nxt));
      ___WORD pos = -1;
      ___WORD i;
      for (i = 0; i < len; i += 2) {
        if (___EQP(___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(&sp[i])), key)) {
          pos = i;
          break;
        }
      }
      if (___EXPECT_FALSE(nlen != ((pos >= 0) ? len : (len + 2)))) {
        ___RESULT = ___FAL;
      } else {
        ___WORD *dp = ___BODY_AS(nxt, ___tVECTOR);
        ___UWORD da = ___CAST(___UWORD, dp);
        ___UWORD lo = ___CAST(___UWORD, ___ps->mem.alloc_heap_start_);
        ___UWORD hi = ___CAST(___UWORD, ___ps->mem.alloc_heap_limit_);
        if (___EXPECT_TRUE(da - lo < hi - lo)) {
          for (i = 0; i < len; i++)
            ___WORD_STORE_RELAXED(&dp[i], ___WORD_LOAD_RELAXED(&sp[i]));
          if (pos >= 0) {
            ___WORD_STORE_RELAXED(&dp[pos + 1], ___CAST(___WORD, val));
          } else {
            ___WORD_STORE_RELAXED(&dp[len], ___CAST(___WORD, key));
            ___WORD_STORE_RELAXED(&dp[len + 1], ___CAST(___WORD, val));
          }
        } else {
          ct_fixnum_fill_nonnursery(___ps, nxt, dp, sp, len, pos, key, val);
        }
        {
          ___SCMOBJ prev = ___gc_atomic_slot_cas(
            ___ps, buckets, slot_p, cur, nxt, 3,
            ___EXT(___gc_write_barrier_slow), ___EXT(___gc_satb_barrier_val));
          if (___EXPECT_TRUE(___EQP(prev, cur))) {
            if (pos < 0) {
              ___WORD *cntp = ___BODY_AS(ctb[5], ___tVECTOR);
              (void)___atomic_uword_fetch_add(
                ___CAST(___VOLATILE ___WORD*, cntp), ___FIX(1), 2);
            }
            ___RESULT = ___TRU;
          } else {
            ___RESULT = ___FAL;
          }
        }
      }"
     ,ct ,key ,val ,nxt)
    #f))

(declare (not inline))
(define (%ct-set-slow! ct key val)
  (if (macro-concurrent-table-fast? ct)
      (let ((buckets (macro-concurrent-table-buckets ct))
            (cnt (macro-concurrent-table-count ct)))
        (if (and (macro-concurrent-table-fast-mode ct) (##fixnum? key))
            (let ((idx (%ct-fixnum-hash key (macro-concurrent-table-mask ct))))
              (let loop ()
                (let* ((cur (%slot-load-acq buckets idx))
                       (pos (%ct-vec-find-eq cur key))
                       (nxt (%ct-vec-replace-at cur pos key val))
                       (prev (##vector-cas! buckets idx nxt cur)))
                  (if (##eq? prev cur)
                      (begin
                        (if (##not pos)
                            (%ctr-add-rel! cnt 1))
                        val)
                      (loop)))))
            (let ((idx (%ct-bucket-idx ct key))
                  (eq-fn (macro-concurrent-table-eq-fn ct)))
              (let loop ()
                (let* ((cur (%slot-load-acq buckets idx))
                       (pos (%ct-vec-find cur key eq-fn))
                       (nxt (%ct-vec-replace-at cur pos key val))
                       (prev (##vector-cas! buckets idx nxt cur)))
                  (if (##eq? prev cur)
                      (begin
                        (if (##not pos)
                            (%ctr-add-rel! cnt 1))
                        val)
                      (loop)))))))
      (%raise-bad-type (macro-type-concurrent-table) concurrent-table-set! ct)))
(declare (inline))

;; Single-pass local-nursery allocate-fill-CAS for fixnum fast mode:
;; Hashes once, acquire-loads the bucket once, scans with direct-hit elems[0]
;; + pointer-endpoint fallback, checks SATB-inactive & nursery capacity via
;; ___conc_ct_set_fast_eligible before bumping ___hp, bump-allocates the
;; replacement flat vector directly in the processor-private nursery (zero
;; cross-module ##make-vector hop, zero redundant #f fill, zero per-slot write
;; barriers), copies even-length (k, v) pairs 2 words per iteration, and
;; publishes via pure inline ACQ_REL ___atomic_word_cas (0 C calls). Returns
;; #t when no generational write barrier is needed, a fixnum bucket index when
;; ___conc_wb_slow_needed requires deferred %ct-set-wb-slow!, or #f to route
;; SATB-active / >64-word / nursery-full / CAS-loss cases to %ct-set-slow!.
(##define-macro (%ct-fixnum-set-fast! ct key val)
  `(macro-if-c-compiled
    (##c-code
     "#if !defined(___GAMBIT_DEV_RESTORE_PROBE) && !defined(___GAMBIT_REST_OBSERVATION) && !defined(___USE_HANDLES)
      {
        ___WORD *slot_p;
        {
          ___WORD *ctb0 = ___BODY_AS(___ARG1, ___tSTRUCTURE);
          uint64_t h = (uint64_t)___CAST(___UWORD, ___ARG2) * UINT64_C(11400714819323198485);
          ___WORD *bv0 = ___BODY_AS(ctb0[2], ___tVECTOR);
#if ___TB == ___LWS && ___TB < 32
          uint64_t boff = ___conc_ct_hash_byte_off(
            h, (uint64_t)___CAST(___UWORD, ctb0[1]), (unsigned int)___TB);
          slot_p = ___CAST(___WORD *, ___CAST(char *, bv0) + boff);
#else
          slot_p = &bv0[___CAST(___WORD, h >> 32) & ___INT(ctb0[1])];
#endif
        }
        {
          ___SCMOBJ cur = ___gc_atomic_slot_load(slot_p, 1);
          char *sp_b = ___CAST(char *, ___BODY_AS(cur, ___tVECTOR));
          ___UWORD cur_b = ___HD_BYTES(___VECTOR_HEADER(cur));
          ___UWORD pos_b = cur_b;
          ___UWORD off;
          for (off = 0u; off < cur_b; off += 2u * ___WS) {
            if (___EQP(___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(
                  ___CAST(___WORD *, sp_b + off))), ___ARG2)) {
              pos_b = off;
              break;
            }
          }
          if (___EXPECT_FALSE(!___conc_ct_update_found_valid(
                (uint64_t)pos_b, (uint64_t)cur_b, (uint64_t)(2u * ___WS)))) {
            ___RESULT = ___FAL;
          } else {
            ___UWORD hp_u = ___CAST(___UWORD, ___hp);
            ___UWORD lim_u = ___CAST(___UWORD, ___ps->heap_limit);
            ___UWORD avail_b = (hp_u < lim_u) ? (lim_u - hp_u) : 0u;
            if (___EXPECT_TRUE(___conc_ct_update_fast_bytes_ok(
                  (___ps->mem.satb_active_ != 0) ? 1 : 0,
                  (uint64_t)cur_b,
                  (uint64_t)avail_b,
                  (uint64_t)(___VECTOR_BODY * ___WS),
                  (uint64_t)(2u * ___WS),
                  (uint64_t)(64u * ___WS)))) {
              ___WORD *raw = ___hp;
              char *dp_b = ___CAST(char *, raw + ___VECTOR_BODY);
              ___WORD_STORE_RELAXED(&raw[0], ___MAKE_HD_WORDS(cur_b >> ___LWS, ___sVECTOR));
              for (off = 0u; off < cur_b; off += 2u * ___WS) {
                ___WORD *sw = ___CAST(___WORD *, sp_b + off);
                ___WORD *dw = ___CAST(___WORD *, dp_b + off);
                ___WORD k0 = ___WORD_LOAD_RELAXED(&sw[0]);
                ___WORD v0 = ___WORD_LOAD_RELAXED(&sw[1]);
                ___WORD_STORE_RELAXED(&dw[0], k0);
                ___WORD_STORE_RELAXED(&dw[1], v0);
              }
              ___WORD_STORE_RELAXED(
                &___CAST(___WORD *, dp_b + pos_b)[1], ___CAST(___WORD, ___ARG3));
              ___hp = ___CAST(___WORD *, dp_b + cur_b);
              {
                ___SCMOBJ prev = ___CAST(___SCMOBJ,
                  ___atomic_word_cas(
                    ___CAST(___VOLATILE ___WORD*, slot_p),
                    ___CAST(___WORD, cur),
                    ___CAST(___WORD, ___VECTOR_FROM_START(raw)),
                    ___conc_ct_cow_publish_cas_order(0)));
                if (___EXPECT_TRUE(___EQP(prev, cur))) {
#ifndef ___DISABLE_GENERATIONAL_GC
                  if (___EXPECT_FALSE(___conc_wb_slow_needed(
                        ___CAST(uintptr_t, slot_p),
                        ___CAST(uintptr_t, ___ps->mem.alloc_heap_start_),
                        ___CAST(uintptr_t, ___ps->mem.alloc_heap_limit_),
                        ___CAST(uintptr_t, ___ps->mem.wb_last_card_lo_),
                        ___CAST(uintptr_t, ___GC_CARD_WORDS) * ___WS,
                        ___CAST(uintptr_t, ___ps->mem.wb_young_lo_),
                        ___CAST(uintptr_t, ___ps->mem.wb_young_span_)))) {
                    ___WORD *bvec_wb = ___BODY_AS(
                      ___BODY_AS(___ARG1, ___tSTRUCTURE)[2], ___tVECTOR);
                    ___WORD _bh = ___WORD_LOAD_RELAXED(&bvec_wb[-1]);
                    if (___EXPECT_TRUE(___HD_TYP(_bh) == ___STILL &&
                          ___conc_still_wb_all_cards_dirty_fast(
                            (___ps->mem.local_young_escaped_ != 0),
                            (___ps->mem.local_still_escaped_ != 0),
                            (uint64_t)___CAST(___UWORD, ___WORD_LOAD_RELAXED(
                              &(bvec_wb - ___CONC_STILL_BODY)[___CONC_STILL_DIRTY]))))) {
                      ___RESULT = ___TRU;
                    } else {
                      ___RESULT = ___FIX(___CAST(___WORD, slot_p - bvec_wb));
                    }
                  } else {
                    ___RESULT = ___TRU;
                  }
#else
                  ___RESULT = ___TRU;
#endif
                } else {
                  ___RESULT = ___FAL;
                }
              }
            } else {
              ___RESULT = ___FAL;
            }
          }
        }
      }
      #else
      ___RESULT = ___FAL;
      #endif"
     ,ct ,key ,val)
    #f))

;; Outlined cold generational write-barrier tail targets for mature/still bucket
;; tables: `%ct-set-wb-slow!` is a pure zero-call leaf that checks the still
;; card bitmap inline and tail-jumps to `%ct-set-wb-barrier-slow!` only when a
;; card or escape flag must actually be marked (all under not interrupts-enabled).
(declare (not inline))
(define (%ct-set-wb-barrier-slow! ct idx val)
  (declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "#ifndef ___DISABLE_GENERATIONAL_GC
     {
       ___WORD *ctb = ___BODY_AS(___ARG1, ___tSTRUCTURE);
       ___SCMOBJ buckets = ctb[2];
       ___WORD *bvec = ___BODY_AS(buckets, ___tVECTOR);
       ___WORD idx = ___INT(___ARG2);
       ___EXT(___gc_write_barrier_slow)(___ps, buckets, &bvec[idx]);
     }
     #endif
     ___RESULT = ___ARG3;"
    ct idx val)
   val))

(define (%ct-set-wb-slow! ct idx val)
  (declare (not interrupts-enabled))
  (if (macro-if-c-compiled
       (##c-code
        "#ifndef ___DISABLE_GENERATIONAL_GC
         {
           ___WORD *ctb = ___BODY_AS(___ARG1, ___tSTRUCTURE);
           ___WORD *bvec = ___BODY_AS(ctb[2], ___tVECTOR);
           ___WORD idx = ___INT(___ARG2);
           ___RESULT = conc_still_vec_slot_wb_already_dirty(___ps, bvec, idx)
             ? ___TRU : ___FAL;
         }
         #else
         ___RESULT = ___TRU;
         #endif"
        ct idx)
       #t)
      val
      (%ct-set-wb-barrier-slow! ct idx val)))
;; Outlined inline-CoW insert/race host tail-jumped from `concurrent-table-set!`
;; when the key was absent during `%ct-fixnum-set-fast!`, eliminating duplicate
;; CAS/FAA codegen and callee-saved spills from the steady-state update path.
(define (%ct-set-insert-fast! ct key val)
  (declare (not interrupts-enabled))
  (let ((r
         (macro-if-c-compiled
          (##c-code
           "#if !defined(___GAMBIT_DEV_RESTORE_PROBE) && !defined(___GAMBIT_REST_OBSERVATION) && !defined(___USE_HANDLES)
            {
              ___WORD *ctb0 = ___BODY_AS(___ARG1, ___tSTRUCTURE);
              uint64_t h = (uint64_t)___CAST(___UWORD, ___ARG2) * UINT64_C(11400714819323198485);
              ___WORD *bv0 = ___BODY_AS(ctb0[2], ___tVECTOR);
#if ___TB == ___LWS && ___TB < 32
              uint64_t boff = ___conc_ct_hash_byte_off(
                h, (uint64_t)___CAST(___UWORD, ctb0[1]), (unsigned int)___TB);
              ___WORD *slot_p = ___CAST(___WORD *, ___CAST(char *, bv0) + boff);
#else
              ___WORD *slot_p = &bv0[___CAST(___WORD, h >> 32) & ___INT(ctb0[1])];
#endif
              ___SCMOBJ cur = ___gc_atomic_slot_load(slot_p, 1);
              char *sp_b = ___CAST(char *, ___BODY_AS(cur, ___tVECTOR));
              ___UWORD cur_b = ___HD_BYTES(___VECTOR_HEADER(cur));
              ___UWORD pos_b = cur_b;
              ___UWORD off;
              for (off = 0u; off < cur_b; off += 2u * ___WS) {
                if (___EQP(___CAST(___SCMOBJ, ___WORD_LOAD_RELAXED(
                      ___CAST(___WORD *, sp_b + off))), ___ARG2)) {
                  pos_b = off;
                  break;
                }
              }
              {
                int is_ins = (pos_b == cur_b) ? 1 : 0;
                ___UWORD hp_u = ___CAST(___UWORD, ___hp);
                ___UWORD lim_u = ___CAST(___UWORD, ___ps->heap_limit);
                ___UWORD avail_b = (hp_u < lim_u) ? (lim_u - hp_u) : 0u;
                if (___EXPECT_TRUE(___conc_ct_set_fast_bytes_ok(
                      (___ps->mem.satb_active_ != 0) ? 1 : 0,
                      (uint64_t)cur_b,
                      is_ins,
                      (uint64_t)avail_b,
                      (uint64_t)(___VECTOR_BODY * ___WS),
                      (uint64_t)(2u * ___WS),
                      (uint64_t)(64u * ___WS)))) {
                  ___UWORD new_b = cur_b + (is_ins ? (2u * ___WS) : 0u);
                  ___WORD *raw = ___hp;
                  char *dp_b = ___CAST(char *, raw + ___VECTOR_BODY);
                  ___WORD_STORE_RELAXED(&raw[0], ___MAKE_HD_WORDS(new_b >> ___LWS, ___sVECTOR));
                  for (off = 0u; off < cur_b; off += 2u * ___WS) {
                    ___WORD *sw = ___CAST(___WORD *, sp_b + off);
                    ___WORD *dw = ___CAST(___WORD *, dp_b + off);
                    ___WORD k0 = ___WORD_LOAD_RELAXED(&sw[0]);
                    ___WORD v0 = ___WORD_LOAD_RELAXED(&sw[1]);
                    ___WORD_STORE_RELAXED(&dw[0], k0);
                    ___WORD_STORE_RELAXED(&dw[1], v0);
                  }
                  if (is_ins) {
                    ___WORD *dw = ___CAST(___WORD *, dp_b + cur_b);
                    ___WORD_STORE_RELAXED(&dw[0], ___CAST(___WORD, ___ARG2));
                    ___WORD_STORE_RELAXED(&dw[1], ___CAST(___WORD, ___ARG3));
                  } else {
                    ___WORD_STORE_RELAXED(
                      &___CAST(___WORD *, dp_b + pos_b)[1], ___CAST(___WORD, ___ARG3));
                  }
                  ___hp = ___CAST(___WORD *, dp_b + new_b);
                  {
                    ___SCMOBJ prev = ___CAST(___SCMOBJ,
                      ___atomic_word_cas(
                        ___CAST(___VOLATILE ___WORD*, slot_p),
                        ___CAST(___WORD, cur),
                        ___CAST(___WORD, ___VECTOR_FROM_START(raw)),
                        ___conc_ct_cow_publish_cas_order(0)));
                    if (___EXPECT_TRUE(___EQP(prev, cur))) {
                      if (is_ins) {
                        ___WORD *cntp = ___BODY_AS(
                          ___BODY_AS(___ARG1, ___tSTRUCTURE)[5], ___tVECTOR);
                        (void)___atomic_uword_fetch_add(
                          ___CAST(___VOLATILE ___WORD*, cntp), ___FIX(1), 2);
                      }
#ifndef ___DISABLE_GENERATIONAL_GC
                      if (___EXPECT_FALSE(___conc_wb_slow_needed(
                            ___CAST(uintptr_t, slot_p),
                            ___CAST(uintptr_t, ___ps->mem.alloc_heap_start_),
                            ___CAST(uintptr_t, ___ps->mem.alloc_heap_limit_),
                            ___CAST(uintptr_t, ___ps->mem.wb_last_card_lo_),
                            ___CAST(uintptr_t, ___GC_CARD_WORDS) * ___WS,
                            ___CAST(uintptr_t, ___ps->mem.wb_young_lo_),
                            ___CAST(uintptr_t, ___ps->mem.wb_young_span_)))) {
                        ___WORD *bvec_wb = ___BODY_AS(
                          ___BODY_AS(___ARG1, ___tSTRUCTURE)[2], ___tVECTOR);
                        ___WORD _bh = ___WORD_LOAD_RELAXED(&bvec_wb[-1]);
                        if (___EXPECT_TRUE(___HD_TYP(_bh) == ___STILL &&
                              ___conc_still_wb_all_cards_dirty_fast(
                                (___ps->mem.local_young_escaped_ != 0),
                                (___ps->mem.local_still_escaped_ != 0),
                                (uint64_t)___CAST(___UWORD, ___WORD_LOAD_RELAXED(
                                  &(bvec_wb - ___CONC_STILL_BODY)[___CONC_STILL_DIRTY]))))) {
                          ___RESULT = ___TRU;
                        } else {
                          ___RESULT = ___FIX(___CAST(___WORD, slot_p - bvec_wb));
                        }
                      } else {
                        ___RESULT = ___TRU;
                      }
#else
                      ___RESULT = ___TRU;
#endif
                    } else {
                      ___RESULT = ___FAL;
                    }
                  }
                } else {
                  ___RESULT = ___FAL;
                }
              }
            }
            #else
            ___RESULT = ___FAL;
            #endif"
           ct key val)
          #f)))
    (if (##eq? r #t)
        val
        (if r
            (%ct-set-wb-slow! ct r val)
            (%ct-set-slow! ct key val)))))
(declare (inline))

(define (concurrent-table-set! ct key val)
  (declare (not interrupts-enabled))
  (if (and (macro-concurrent-table-direct? ct)
           (macro-concurrent-table-fast-mode ct)
           (##fixnum? key))
      (let ((r (%ct-fixnum-set-fast! ct key val)))
        (if (##eq? r #t)
            val
            (if r
                (%ct-set-wb-slow! ct r val)
                (%ct-set-insert-fast! ct key val))))
      (%ct-set-slow! ct key val)))

;; Atomic functional update: (updater found? old-val) -> new-val.
(define (concurrent-table-update! ct key updater)
  (if (macro-concurrent-table-fast? ct)
      (if (##procedure? updater)
          (let ((buckets (macro-concurrent-table-buckets ct))
                (cnt (macro-concurrent-table-count ct)))
            (if (and (macro-concurrent-table-fast-mode ct) (##fixnum? key))
                (let ((idx (%ct-fixnum-hash key (macro-concurrent-table-mask ct))))
                  (let loop ()
                    (let* ((cur (%slot-load-acq buckets idx))
                           (pos (%ct-vec-find-eq cur key))
                           (new-val (if pos (updater #t (##vector-ref cur (##fx+ pos 1))) (updater #f #f)))
                           (nxt (%ct-vec-replace-at cur pos key new-val))
                           (prev (##vector-cas! buckets idx nxt cur)))
                      (if (##eq? prev cur)
                          (begin
                            (if (##not pos)
                                (%ctr-add-rel! cnt 1))
                            new-val)
                          (loop)))))
                (let ((idx (%ct-bucket-idx ct key))
                      (eq-fn (macro-concurrent-table-eq-fn ct)))
                  (let loop ()
                    (let* ((cur (%slot-load-acq buckets idx))
                           (pos (%ct-vec-find cur key eq-fn))
                           (new-val (if pos (updater #t (##vector-ref cur (##fx+ pos 1))) (updater #f #f)))
                           (nxt (%ct-vec-replace-at cur pos key new-val))
                           (prev (##vector-cas! buckets idx nxt cur)))
                      (if (##eq? prev cur)
                          (begin
                            (if (##not pos)
                                (%ctr-add-rel! cnt 1))
                            new-val)
                          (loop)))))))
          (error "concurrent-table-update!: expected procedure" updater))
      (%raise-bad-type (macro-type-concurrent-table) concurrent-table-update! ct)))

(define (concurrent-table-delete! ct key)
  (if (macro-concurrent-table-fast? ct)
      (let ((buckets (macro-concurrent-table-buckets ct))
            (idx (%ct-bucket-idx ct key))
            (eq-fn (macro-concurrent-table-eq-fn ct))
            (cnt (macro-concurrent-table-count ct)))
        (let loop ()
          (let* ((cur (%slot-load-acq buckets idx))
                 (nxt (%ct-vec-delete cur key eq-fn)))
            (if (##eq? nxt cur)
                #f
                (let ((prev (##vector-cas! buckets idx nxt cur)))
                  (if (##eq? prev cur)
                      (begin
                        (%ctr-sub-rel! cnt 1)
                        #t)
                      (loop)))))))
      (%raise-bad-type (macro-type-concurrent-table) concurrent-table-delete! ct)))

;;;============================================================================
;;; 5. Single-Word 32-Bit Dekker Work-Notification Futex Parker
;;;
;;; Split 32-bit word layout in a 128-byte non-moving ___STILL u32vector:
;;;   bits [15..0]  : parked_count (waiters currently preparing or blocked)
;;;   bits [31..16] : work_epoch   (monotonically advances mod 65536 on notify)
;;; Zero OS futex syscall on notify when parked_count == 0; blocking-FFI park
;;; keeps STW GC non-blocking while the caller's continuation frame roots `wp`.

(##define-type work-parker
  id: D4A8C301-7B2E-4E19-9F60-202604090005
  type-exhibitor: macro-type-work-parker
  constructor: macro-make-work-parker
  implementer: implement-type-work-parker
  macros:
  prefix: macro-
  opaque:
  (raw unprintable: read-only:))

(implement-type-work-parker)

(##define-macro (macro-work-parker-fast? x)
  `(and (##structure? ,x)
        (or (##eq? (##structure-type ,x) (macro-type-work-parker))
            (macro-work-parker? ,x))))

(define (work-parker? obj)
  (macro-work-parker-fast? obj))

(define (make-work-parker)
  (macro-if-c-compiled
   (let ((raw
          (##c-code
           "___SCMOBJ obj = ___EXT(___alloc_scmobj)(___ps, ___sU32VECTOR, 128);
            if (!___FIXNUMP(obj)) {
              memset(___BODY_AS(obj, ___tSUBTYPED), 0, 128);
              ___EXT(___still_obj_refcount_dec)(obj);
            }
            ___RESULT = obj;")))
     (if (##fixnum? raw)
         (error "make-work-parker: allocation failed" raw)
         (macro-make-work-parker raw)))
   (macro-make-work-parker (##vector (make-mutex) (make-condition-variable) 0))))

(define (work-parker-epoch wp)
  (declare (not interrupts-enabled))
  (if (macro-work-parker-fast? wp)
      (macro-if-c-compiled
       (##c-code
        "___VOLATILE uint32_t *w =
           ___CAST(___VOLATILE uint32_t*, ___BODY_AS(___ARG1, ___tSUBTYPED));
         uint32_t cur = __atomic_load_n(w, __ATOMIC_ACQUIRE);
         ___RESULT = ___FIX((cur >> 16) & 0xffffu);"
        (macro-work-parker-raw wp))
       (let* ((st (macro-work-parker-raw wp))
              (m (##vector-ref st 0)))
         (mutex-lock! m)
         (let ((ep (##vector-ref st 2)))
           (mutex-unlock! m)
           ep)))
      (%raise-bad-type (macro-type-work-parker) work-parker-epoch wp)))

(define (work-parker-notify-one! wp)
  (declare (not interrupts-enabled))
  (if (macro-work-parker-fast? wp)
      (macro-if-c-compiled
       (##c-code
        "___VOLATILE uint32_t *w =
           ___CAST(___VOLATILE uint32_t*, ___BODY_AS(___ARG1, ___tSUBTYPED));
         uint32_t prev = __atomic_fetch_add(w, 0x10000u, __ATOMIC_SEQ_CST);
         if (___EXPECT_FALSE((prev & 0xffffu) != 0u)) {
           conc_wp_futex_wake_one_u32(w);
           ___RESULT = ___TRU;
         } else {
           ___RESULT = ___FAL;
         }"
        (macro-work-parker-raw wp))
       (let* ((st (macro-work-parker-raw wp))
              (m (##vector-ref st 0))
              (cv (##vector-ref st 1)))
         (mutex-lock! m)
         (##vector-set! st 2 (##fxand (##fx+ (##vector-ref st 2) 1) #xffff))
         (condition-variable-signal! cv)
         (mutex-unlock! m)
         #t))
      (%raise-bad-type (macro-type-work-parker) work-parker-notify-one! wp)))

(define (work-parker-notify-all! wp)
  (declare (not interrupts-enabled))
  (if (macro-work-parker-fast? wp)
      (macro-if-c-compiled
       (##c-code
        "___VOLATILE uint32_t *w =
           ___CAST(___VOLATILE uint32_t*, ___BODY_AS(___ARG1, ___tSUBTYPED));
         uint32_t prev = __atomic_fetch_add(w, 0x10000u, __ATOMIC_SEQ_CST);
         if (___EXPECT_FALSE((prev & 0xffffu) != 0u)) {
           conc_wp_futex_wake_all_u32(w);
           ___RESULT = ___TRU;
         } else {
           ___RESULT = ___FAL;
         }"
        (macro-work-parker-raw wp))
       (let* ((st (macro-work-parker-raw wp))
              (m (##vector-ref st 0))
              (cv (##vector-ref st 1)))
         (mutex-lock! m)
         (##vector-set! st 2 (##fxand (##fx+ (##vector-ref st 2) 1) #xffff))
         (condition-variable-broadcast! cv)
         (mutex-unlock! m)
         #t))
      (%raise-bad-type (macro-type-work-parker) work-parker-notify-all! wp)))

;; Must be a `c-lambda` (not `##c-code`) so Gambit emits ___BEGIN_CFUN_CTX /
;; ___END_CFUN_CTX (___W_ALL / ___R_ALL) around ___BEGIN_BLOCKING_FFI_PS; this
;; flushes fp/hp/registers before parking and reloads fp/hp after STW GC stack
;; relocation. `raw` is a non-moving ___STILL u32vector rooted by `wp` in the
;; caller's continuation frame.
(define %wp-park-step-raw!
  (macro-if-c-compiled
   (c-lambda (scheme-object int int) int
     "___VOLATILE uint32_t *w =
        ___CAST(___VOLATILE uint32_t*, ___BODY_AS(___arg1, ___tSUBTYPED));
      ___return(conc_wp_park_step(
        ___PSTATE, w,
        ___CAST(uint32_t, ___arg2),
        ___CAST(uint32_t, ___arg3)));")
   (lambda (raw expected-epoch np)
     (let ((m (##vector-ref raw 0))
           (cv (##vector-ref raw 1))
           (exp (##fxand expected-epoch #xffff)))
       (mutex-lock! m)
       (let ((cur (##vector-ref raw 2)))
         (if (##fx= cur exp)
             (begin
               (mutex-unlock! m cv)
               -1)
             (begin
               (mutex-unlock! m)
               cur)))))))

(define (work-parker-park! wp expected-epoch)
  (if (and (macro-work-parker-fast? wp)
           (##fixnum? expected-epoch))
      (let ((raw (macro-work-parker-raw wp))
            (exp (##fxand expected-epoch #xffff)))
        (let loop ()
          (let* ((np (##current-vm-processor-count))
                 (ep (%wp-park-step-raw! raw exp np)))
            (if (##fx>= ep 0)
                ;; Keep `wp` live in this continuation frame across blocking-FFI park.
                (##first-argument ep wp)
                (begin
                  (##thread-yield!)
                  (loop))))))
      (if (macro-work-parker-fast? wp)
          (error "work-parker-park!: expected fixnum epoch" expected-epoch)
          (%raise-bad-type (macro-type-work-parker) work-parker-park! wp))))

;;;============================================================================

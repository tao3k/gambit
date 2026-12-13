;;;============================================================================

;;; File: "deque.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Inline 4096-Slot 128B-Padded Chase-Lev Work-Stealing Runqueue

;;;----------------------------------------------------------------------------
;;; Inline 4096-Slot 128B-Padded Work-Stealing Runqueue (SPSC Push, MPMC FIFO
;;; CAS(head) Pop & Tokio/Go-Style Half-Deque Batch Work-Stealing)

(macro-if-c-compiled
 (c-declare "
/* Inline carrier %tc-state mount/unmount with generational suspend-dirtying
 * and Yuasa SATB mount-boundary eager shading. */
static inline void fiber_set_tc_inline(___processor_state ___ps, ___SCMOBJ ___val) {
  ___SCMOBJ ___temp;
  (void)___temp;
  ___SCMOBJ ___thr = ___CURRENTTHREAD;
  ___SCMOBJ ___old = ___THREAD_CONTROL_STATE_FIELD(___thr);
  if (___old != ___val) {
    if (___old != ___FAL) ___TC_SUSPEND_DIRTY(___ps, ___old);
    ___GC_WRITE_BARRIER(___ps, ___thr, &___THREAD_CONTROL_STATE_FIELD(___thr), ___val);
    ___WORD_STORE_RELAXED(&___THREAD_CONTROL_STATE_FIELD(___thr), ___val);
    if (___val != ___FAL) ___TC_MOUNT_BARRIER(___ps, ___val);
  }
}

/* Detach the current carrier's %tc-state BEFORE publishing a continuation handle
 * so exclusive single-carrier ownership holds across concurrent steals/wakeups. */
static inline ___SCMOBJ fiber_detach_tc_inline(___processor_state ___ps) {
  ___SCMOBJ ___temp;
  (void)___temp;
  ___SCMOBJ ___thr = ___CURRENTTHREAD;
  ___SCMOBJ ___old = ___THREAD_CONTROL_STATE_FIELD(___thr);
  if (___old != ___FAL) {
    ___TC_SUSPEND_DIRTY(___ps, ___old);
    if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
      ___GC_WRITE_BARRIER(___ps, ___thr, &___THREAD_CONTROL_STATE_FIELD(___thr), ___FAL);
    }
    ___WORD_STORE_RELAXED(&___THREAD_CONTROL_STATE_FIELD(___thr), ___FAL);
  }
  return ___old;
}

/* Recycle a claimed %fiber-k (clearing raw_k, tc, val for zero zombie retention)
 * and attempt direct oneshot continuation return, mounting next_tc only after
 * oneshot return succeeds. */
#define FIBER_FK_RECYCLE_AND_TRY_ONESHOT_RETURN(ps, ctx_obj, ctx_f, fk_obj, fk_body) \
  do { \
    ___SCMOBJ ___ffk_nk = (fk_body)[1], ___ffk_ntc = (fk_body)[2], ___ffk_nval = (fk_body)[3], ___ffk_phead = (ctx_f)[10]; \
    ___WORD ___ffk_plen = ___INT((ctx_f)[11]); \
    int ___ffk_satb = ((ps)->mem.satb_active_ != 0); \
    int ___ffk_recycled = (___ffk_plen < 64 && FIBER_FK_PTR_IN_NURSERY((ps), (fk_body))); \
    if (___EXPECT_FALSE(___ffk_satb)) { \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[1], ___FAL); \
      if (___ffk_ntc != ___FAL) ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[2], ___FAL); \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[3], ___FAL); \
    } \
    ___WORD_STORE_RELAXED(&(fk_body)[1], ___FAL); \
    ___WORD_STORE_RELAXED(&(fk_body)[2], ___FAL); \
    ___WORD_STORE_RELAXED(&(fk_body)[3], ___FAL); \
    if (___ffk_recycled) { \
      if (___ffk_phead != ___FAL) { \
        ___WORD *___ffk_phf = ___BODY_AS(___ffk_phead, ___tSTRUCTURE); \
        if (!FIBER_FK_PTR_IN_NURSERY((ps), ___ffk_phf)) { \
          ___ffk_phead = ___FAL; \
          ___ffk_plen = 0; \
        } \
      } \
      if (___EXPECT_FALSE(___ffk_satb)) { \
        ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[4], ___ffk_phead); \
      } \
      ___WORD_STORE_RELAXED(&(fk_body)[4], ___ffk_phead); \
      ___GC_WRITE_BARRIER((ps), (ctx_obj), &(ctx_f)[10], (fk_obj)); \
      ___WORD_STORE_RELAXED(&(ctx_f)[10], (fk_obj)); \
      (ctx_f)[11] = ___FIX(___ffk_plen + 1); \
    } \
    { \
      ___WORD ___ffk_ra; \
      ___WORD *___ffk_new_fp; \
      if (___EXT(___try_return_oneshot_fiber_cont)((ps), ___ffk_nk, &___ffk_ra, &___ffk_new_fp)) { \
        if (___ffk_ntc != ___FAL) fiber_set_tc_inline((ps), ___ffk_ntc); \
        ___SET_FP(___ffk_new_fp) \
        ___SET_R1(___ffk_nval) \
        FIBER_ZERO_EXTRA_GVM_REGS() \
        ___JUMPEXTPRM(___NOTHING, ___ffk_ra) \
      } \
    } \
    if (___ffk_recycled) { \
      ___GC_WRITE_BARRIER((ps), (ctx_obj), &(ctx_f)[10], ___ffk_phead); \
      ___WORD_STORE_RELAXED(&(ctx_f)[10], ___ffk_phead); \
      (ctx_f)[11] = ___FIX(___ffk_plen); \
    } \
    ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[1], ___ffk_nk); \
    ___WORD_STORE_RELAXED(&(fk_body)[1], ___ffk_nk); \
    if (___EXPECT_FALSE(___ffk_satb) || ___MEM_ALLOCATED(___ffk_ntc)) { \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[2], ___ffk_ntc); \
    } \
    ___WORD_STORE_RELAXED(&(fk_body)[2], ___ffk_ntc); \
    if (___EXPECT_FALSE(___ffk_satb) || ___MEM_ALLOCATED(___ffk_nval)) { \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[3], ___ffk_nval); \
    } \
    ___WORD_STORE_RELAXED(&(fk_body)[3], ___ffk_nval); \
    if (___EXPECT_FALSE(___ffk_satb)) { \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[4], ___FAL); \
    } \
    ___WORD_STORE_RELAXED(&(fk_body)[4], ___FAL); \
  } while (0)

/* Fused single-barrier freelist head swap for lock-free park-and-switch with
 * tc-aware direct oneshot return. */
#define FIBER_FK_SWAP_POOL_AND_TRY_ONESHOT_RETURN(ps, ctx_obj, ctx_f, fk_obj, fk_body, pool_nxt, rem_len) \
  do { \
    ___SCMOBJ ___ffk_nk = (fk_body)[1], ___ffk_ntc = (fk_body)[2], ___ffk_nval = (fk_body)[3], ___ffk_phead = (pool_nxt); \
    ___WORD ___ffk_plen = (rem_len); \
    int ___ffk_satb = ((ps)->mem.satb_active_ != 0); \
    int ___ffk_recycled = (___ffk_plen < 64 && FIBER_FK_PTR_IN_NURSERY((ps), (fk_body))); \
    if (___EXPECT_FALSE(___ffk_satb)) { \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[1], ___FAL); \
      if (___ffk_ntc != ___FAL) ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[2], ___FAL); \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[3], ___FAL); \
    } \
    ___WORD_STORE_RELAXED(&(fk_body)[1], ___FAL); ___WORD_STORE_RELAXED(&(fk_body)[2], ___FAL); ___WORD_STORE_RELAXED(&(fk_body)[3], ___FAL); \
    if (___ffk_recycled) { \
      if (___ffk_phead != ___FAL && !FIBER_FK_PTR_IN_NURSERY((ps), ___BODY_AS(___ffk_phead, ___tSTRUCTURE))) { \
        ___ffk_phead = ___FAL; ___ffk_plen = 0; \
      } \
      if (___EXPECT_FALSE(___ffk_satb)) ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[4], ___ffk_phead); \
      ___WORD_STORE_RELAXED(&(fk_body)[4], ___ffk_phead); \
      ___GC_WRITE_BARRIER((ps), (ctx_obj), &(ctx_f)[10], (fk_obj)); \
      ___WORD_STORE_RELAXED(&(ctx_f)[10], (fk_obj)); \
      (ctx_f)[11] = ___FIX(___ffk_plen + 1); \
    } else { \
      ___GC_WRITE_BARRIER((ps), (ctx_obj), &(ctx_f)[10], ___ffk_phead); \
      ___WORD_STORE_RELAXED(&(ctx_f)[10], ___ffk_phead); \
      (ctx_f)[11] = ___FIX(___ffk_plen); \
    } \
    { ___WORD ___ffk_ra; ___WORD *___ffk_new_fp; \
      if (___EXT(___try_return_oneshot_fiber_cont)((ps), ___ffk_nk, &___ffk_ra, &___ffk_new_fp)) { \
        if (___ffk_ntc != ___FAL) fiber_set_tc_inline((ps), ___ffk_ntc); \
        ___SET_FP(___ffk_new_fp) ___SET_R1(___ffk_nval) FIBER_ZERO_EXTRA_GVM_REGS() ___JUMPEXTPRM(___NOTHING, ___ffk_ra) \
      } \
    } \
    if (___ffk_recycled) { \
      ___GC_WRITE_BARRIER((ps), (ctx_obj), &(ctx_f)[10], ___ffk_phead); \
      ___WORD_STORE_RELAXED(&(ctx_f)[10], ___ffk_phead); \
      (ctx_f)[11] = ___FIX(___ffk_plen); \
    } \
    ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[1], ___ffk_nk); \
    ___WORD_STORE_RELAXED(&(fk_body)[1], ___ffk_nk); \
    if (___EXPECT_FALSE(___ffk_satb) || ___MEM_ALLOCATED(___ffk_ntc)) \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[2], ___ffk_ntc); \
    ___WORD_STORE_RELAXED(&(fk_body)[2], ___ffk_ntc); \
    if (___EXPECT_FALSE(___ffk_satb) || ___MEM_ALLOCATED(___ffk_nval)) \
      ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[3], ___ffk_nval); \
    ___WORD_STORE_RELAXED(&(fk_body)[3], ___ffk_nval); \
    if (___EXPECT_FALSE(___ffk_satb)) ___GC_WRITE_BARRIER((ps), (fk_obj), &(fk_body)[4], ___FAL); \
    ___WORD_STORE_RELAXED(&(fk_body)[4], ___FAL); \
  } while (0)

/* Dual-regime elastic demand-driven I/O wakeup:
 * - Bulk write-backpressured streams (io_bulk_fds > 0): widen across all eff_pc P-cores.
 * - Small-message RPC: keep low/medium backlog inside Cluster-0 (half_p P-cores) while
 *   Cluster-0 has spare capacity; widen immediately to Cluster-1 once Cluster-0 is 100%
 *   saturated (c0_sat && backlog >= 2) or on backlog >= 8; wake E-cores only on active_p == 0. */
static inline void fiber_io_wake_sleeper_elastic(fiber_os_parker_t *pp,
                                                 ___VOLATILE ___WORD *srch_p,
                                                 int pc, int nw,
                                                 ___WORD backlog) {
  if (!pp || backlog <= 0) return;
  int eff_pc = (nw < pc) ? nw : pc;
  int half_p = (eff_pc > 1) ? ((eff_pc + 1) >> 1) : 1;
  uint64_t pm = (uint64_t)(uint32_t)__atomic_load_n(&pp->p_bits, __ATOMIC_RELAXED);
  uint64_t io_drv = __atomic_load_n(&pp->io_driver_bits, __ATOMIC_RELAXED);
  uint64_t pmask = (eff_pc >= 64) ? ~0ULL : ((1ULL << (unsigned int)eff_pc) - 1ULL);
  uint64_t c0mask = (half_p >= 64) ? ~0ULL : ((1ULL << (unsigned int)half_p) - 1ULL);
  int active_p = eff_pc - __builtin_popcountll((pm | io_drv) & pmask);
  int c0_no_idle = ((pm & c0mask) == 0ULL);
  int widen_c1 = fiber_parker_io_bulk(pp) ||
                 (fiber_parker_io_armed_count(pp) >= FIBER_IO_HIGH_FANOUT_FDS) ||
                 (backlog >= 8) || (c0_no_idle && backlog >= 2);
  if (!widen_c1 && active_p >= half_p) return;
  if (___INT(___atomic_word_load(srch_p, 4)) == 0) {
    if (!fiber_bits_wake_one(&pp->p_bits, pp->workers)) {
      if (active_p <= 0) {
        if (!fiber_bits_wake_one(&pp->e_bits, pp->workers)) (void)fiber_overflow_wake(pp, 0);
      }
    }
  }
}

/* Cluster-aware batch spawn wake while I/O is actively armed: caps wakes at
 * Cluster-0 (half_p) for small non-bulk spawns (qlen < 16), widening to full
 * eff_pc when bulk streaming is active or for larger connection fanouts. */
static inline void fiber_io_spawn_wake_elastic(fiber_os_parker_t *pp,
                                               int pc, int nw, int qlen) {
  if (!pp || qlen <= 0) return;
  int want = (qlen > 16) ? 16 : qlen;
  int eff_pc = (nw < pc) ? nw : pc;
  if (eff_pc <= 0) { fiber_parker_wake_n_ptr(pp, want); return; }
  if (qlen < 16 && !fiber_parker_io_bulk(pp) &&
      fiber_parker_io_armed_count(pp) < FIBER_IO_HIGH_FANOUT_FDS) {
    int half_p = (eff_pc > 1) ? ((eff_pc + 1) >> 1) : 1;
    uint64_t pm = (uint64_t)(uint32_t)__atomic_load_n(&pp->p_bits, __ATOMIC_RELAXED);
    uint64_t io_drv = __atomic_load_n(&pp->io_driver_bits, __ATOMIC_RELAXED);
    uint64_t pmask = (eff_pc >= 64) ? ~0ULL : ((1ULL << (unsigned int)eff_pc) - 1ULL);
    uint64_t c0mask = (half_p >= 64) ? ~0ULL : ((1ULL << (unsigned int)half_p) - 1ULL);
    if (!((pm & c0mask) == 0ULL && qlen >= 4)) {
      int active_p = eff_pc - __builtin_popcountll((pm | io_drv) & pmask);
      int need = half_p - active_p;
      if (need <= 0) return;
      if (want > need) want = need;
    }
  }
  fiber_parker_wake_p_only_n_ptr(pp, want);
}

/* Dual-regime two-tier I/O steal abstention (deadlock-free):
 * - Non-I/O (armed == 0) or Cluster-0 (wid < half_p): never skips.
 * - Cluster-1 (half_p <= wid < eff_pc): never skips in bulk mode; in RPC mode
 *   skips avail < 6 if parked C0 exists (waking one) or active_c0 > 0.
 * - E-core (wid >= eff_pc): strictly defers to P-cores while I/O is armed,
 *   waking a parked P-core if available and falling back only when active_p == 0. */
static inline int fiber_io_steal_skip(fiber_os_parker_t *p, int wid,
                                      int pc, int nw, int avail) {
  if (!p || !fiber_parker_io_armed(p)) return 0;
  int eff_pc = (nw < pc) ? nw : pc;
  int half_p = (eff_pc > 1) ? ((eff_pc + 1) >> 1) : 1;
  if (wid < half_p) return 0;
  uint64_t pm = (uint64_t)(uint32_t)__atomic_load_n(&p->p_bits, __ATOMIC_ACQUIRE);
  uint64_t dr = __atomic_load_n(&p->io_driver_bits, __ATOMIC_ACQUIRE);
  uint64_t pmask = (eff_pc >= 64) ? ~0ULL : ((1ULL << (unsigned int)eff_pc) - 1ULL);
  if (wid >= eff_pc) {
    if ((pm & pmask) != 0ULL) {
      if (avail > 0) (void)fiber_bits_wake_one(&p->p_bits, p->workers);
      return 1;
    }
    int act_p = eff_pc - __builtin_popcountll((pm | dr) & pmask);
    return (act_p > 0) ? 1 : 0;
  }
  uint64_t c0mask = (half_p >= 64) ? ~0ULL : ((1ULL << (unsigned int)half_p) - 1ULL);
  if (fiber_parker_io_bulk(p) ||
      (fiber_parker_io_armed_count(p) >= FIBER_IO_HIGH_FANOUT_FDS) ||
      avail >= 6 || ((pm & c0mask) == 0ULL && avail >= 2)) return 0;
  if ((pm & c0mask) != 0ULL) {
    if (avail > 0) (void)fiber_bits_wake_one(&p->p_bits, p->workers);
    return 1;
  }
  int act_c0 = half_p - __builtin_popcountll((pm | dr) & c0mask);
  return (act_c0 > 0) ? 1 : 0;
}

static inline int fiber_pick_pfree_rr(uint64_t m, int start, int lim) {
  if (m == 0ULL) return -1;
  int s = (lim > 0) ? (int)((unsigned int)start % (unsigned int)lim) : 0;
  if (s >= 64) s = 0;
  uint64_t hi = m & (~0ULL << (unsigned int)s);
  return (hi != 0ULL) ? __builtin_ctzll(hi) : __builtin_ctzll(m);
}

static inline int fiber_pick_pfree_rr_cursor(fiber_os_parker_t *pp, uint64_t m, int lim) {
  if (m == 0ULL || lim <= 0) return -1;
  uint32_t cur = __atomic_fetch_add(&pp->bulk_rr_cursor, 1u, __ATOMIC_RELAXED);
  return fiber_pick_pfree_rr(m, (int)(cur % (uint32_t)lim), lim);
}

/* Cluster-balanced bulk P-core wakeup selection with persistent round-robin:
 * preserves owner affinity once clusters are balanced (zero ping-pong),
 * migrates off the busier cluster when the lighter cluster has idle P-cores,
 * and advances a persistent cursor so single-event batches rotate evenly. */
static inline int fiber_pick_bulk_pfree(fiber_os_parker_t *pp, uint64_t pfree,
                                        uint64_t io_drv, uint64_t c0_mask,
                                        uint64_t c1_mask, int own, int own_ok,
                                        int half_p, int eff_pc) {
  if (pfree == 0ULL || eff_pc <= 0) return -1;
  uint64_t c0_free = pfree & c0_mask;
  uint64_t c1_free = pfree & c1_mask;
  int act_c0 = half_p - __builtin_popcountll((pfree | io_drv) & c0_mask);
  int act_c1 = (eff_pc - half_p) - __builtin_popcountll((pfree | io_drv) & c1_mask);
  if (own_ok && (pfree & (1ULL << (unsigned int)own)) != 0ULL) {
    if ((own < half_p && !(act_c0 > act_c1 && c1_free != 0ULL)) ||
        (own >= half_p && !(act_c1 > act_c0 && c0_free != 0ULL))) {
      return own;
    }
  }
  uint64_t pref = (act_c0 > act_c1 && c1_free != 0ULL) ? c1_free
                  : ((act_c1 > act_c0 && c0_free != 0ULL) ? c0_free : pfree);
  return fiber_pick_pfree_rr_cursor(pp, pref, eff_pc);
}
") #!void)

(define %DQ-CAP 4096)
(define %DQ-MASK 4095)
(define %MAX-STEAL-BATCH 16)

(define-type %local-dq
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000007
  constructor: %make-local-dq-raw
  predicate: %local-dq?
  (buf  %dq-buf)
  (head %dq-top)  ;; 128B-padded fxatom (shared CAS claim cursor for pop & steal)
  (tail %dq-bot)  ;; 128B-padded fxatom (owner-only push cursor)
  (nbuf %dq-nbuf)) ;; parallel nursery vector (eliminates heap pair allocation on spawn)

(define (%make-local-dq)
  (%make-local-dq-raw (make-vector %DQ-CAP #f)
                      (%make-padded-fxatom 0)
                      (%make-padded-fxatom 0)
                      (make-vector %DQ-CAP #f)))

;; Owner-only SPSC push of (item, nursery) pair (zero CAS, release tail publishes both slots)
(define (%dq-push-pair! dq item n)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___buf  = ___f[1];
     ___SCMOBJ ___nbuf = ___f[4];
     ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[2], ___tVECTOR));
     ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[3], ___tVECTOR));
     ___WORD ___t = ___INT(___atomic_word_load(___tail_p, 0));
     ___WORD ___h = ___INT(___atomic_word_load(___head_p, 1));
     if (___t - ___h >= 4096) {
       ___RESULT = ___FAL;
     } else {
       ___WORD ___idx = ___t & 4095;
       ___WORD *___s  = ___BODY_AS(___buf, ___tVECTOR) + ___idx;
       ___WORD *___ns = ___BODY_AS(___nbuf, ___tVECTOR) + ___idx;
       ___GC_WRITE_BARRIER(___ps, ___buf, ___s, ___ARG2);
       ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___ARG2), 0);
       ___GC_WRITE_BARRIER(___ps, ___nbuf, ___ns, ___ARG3);
       ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___ns), ___CAST(___WORD, ___ARG3), 0);
       ___atomic_word_store(___tail_p, ___FIX(___t + 1), 2);
       ___RESULT = ___TRU;
     }"
    dq item n)
   (let* ((tail-box (%dq-bot dq))
          (t (%fxatom-load-rlx tail-box))
          (h (%fxatom-load-acq (%dq-top dq))))
     (if (fx>= (fx- t h) %DQ-CAP)
         #f
         (let ((idx (fxand t %DQ-MASK)))
           (%dq-slot-store-rlx! (%dq-buf dq) idx item)
           (%dq-slot-store-rlx! (%dq-nbuf dq) idx n)
           (%fxatom-set-rel! tail-box (fx+ t 1))
           #t)))))

;; Owner-only FIFO pop via CAS(head, h -> h+1) (writes popped nursery into ctx.picked-n)
(define (%dq-pop! ctx)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
     ___SCMOBJ ___buf  = ___f[1];
     ___SCMOBJ ___nbuf = ___f[4];
     ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[2], ___tVECTOR));
     ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[3], ___tVECTOR));
     ___WORD *___buf_p  = ___BODY_AS(___buf, ___tVECTOR);
     ___WORD *___nbuf_p = ___BODY_AS(___nbuf, ___tVECTOR);
     ___WORD ___t = ___INT(___atomic_word_load(___tail_p, 0));
     ___SCMOBJ ___res = ___FAL;
     ___SCMOBJ ___res_n = ___FAL;
     int ___tries;
     for (___tries = 0; ___tries < 64; ___tries++) {
       ___WORD ___h = ___INT(___atomic_word_load(___head_p, 1));
       if (___h >= ___t) {
         ___res = ___FAL;
         break;
       }
       ___WORD ___idx = ___h & 4095;
       ___WORD *___s  = ___buf_p + ___idx;
       ___WORD *___ns = ___nbuf_p + ___idx;
       ___SCMOBJ ___item = ___gc_atomic_slot_load(___s, 1);
       ___SCMOBJ ___n    = ___gc_atomic_slot_load(___ns, 1);
       if (___atomic_word_cas(___head_p, ___FIX(___h), ___FIX(___h + 1), 3) == ___FIX(___h)) {
         ___GC_WRITE_BARRIER(___ps, ___buf, ___s, ___FAL);
         ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___FAL), 0);
         ___GC_WRITE_BARRIER(___ps, ___nbuf, ___ns, ___FAL);
         ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___ns), ___CAST(___WORD, ___FAL), 0);
         ___res = ___item;
         ___res_n = ___n;
         break;
       }
     }
     ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___res_n);
     ___WORD_STORE_RELAXED(&___ctx_f[16], ___res_n);
     ___RESULT = ___res;"
    ctx)
   (let* ((dq (%wctx-dq ctx))
          (head-box (%dq-top dq))
          (t (%fxatom-load-rlx (%dq-bot dq))))
     (let loop ()
       (let ((h (%fxatom-load-acq head-box)))
         (if (fx>= h t)
             (begin (%wctx-picked-n-set! ctx #f) #f)
             (let* ((idx (fxand h %DQ-MASK))
                    (item (%dq-slot-load-acq (%dq-buf dq) idx))
                    (n (%dq-slot-load-acq (%dq-nbuf dq) idx)))
               (if (fx= (%fxatom-cas-seq! head-box h (fx+ h 1)) h)
                   (begin (%wctx-picked-n-set! ctx n) item)
                   (loop)))))))))

(define (%dq-empty-rlx? dq)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[2], ___tVECTOR));
     ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[3], ___tVECTOR));
     ___RESULT = (___INT(___atomic_word_load(___tail_p, 0)) <= ___INT(___atomic_word_load(___head_p, 0))) ? ___TRU : ___FAL;"
    dq)
   (fx<= (%fxatom-load-rlx (%dq-bot dq)) (%fxatom-load-rlx (%dq-top dq)))))

(define (%dq-len-rlx dq)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[2], ___tVECTOR));
     ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[3], ___tVECTOR));
     ___WORD ___d = ___INT(___atomic_word_load(___tail_p, 0)) - ___INT(___atomic_word_load(___head_p, 0));
     ___RESULT = ___FIX((___d > 0) ? ___d : 0);"
    dq)
   (let ((d (fx- (%fxatom-load-rlx (%dq-bot dq)) (%fxatom-load-rlx (%dq-top dq)))))
     (if (fx> d 0) d 0))))

(define (%dq-nonempty-seq? dq)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[2], ___tVECTOR));
     ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[3], ___tVECTOR));
     ___RESULT = (___INT(___atomic_word_load(___tail_p, 4)) > ___INT(___atomic_word_load(___head_p, 4))) ? ___TRU : ___FAL;"
    dq)
   (fx> (%fxatom-load-seq (%dq-bot dq)) (%fxatom-load-seq (%dq-top dq)))))

;; Adaptive batch work-steal: steals strictly 1 task when avail <= 12 (preventing
;; lane hoarding across parallel multi-lane fan-outs) and claims up to
;; min((avail+1)/2, 16) (task, nursery) pairs in ONE single CAS(victim.head, h -> h+n)
;; for large fan-out deques, pushing n-1 pairs into ctx.dq and returning batch_t[0].
(define (%dq-steal-batch! victim-dq ctx)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___vf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___vbuf  = ___vf[1];
     ___SCMOBJ ___vnbuf = ___vf[4];
     ___VOLATILE ___WORD *___vhead_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___vf[2], ___tVECTOR));
     ___VOLATILE ___WORD *___vtail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___vf[3], ___tVECTOR));
     ___WORD *___ctx_f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
     ___WORD *___lf = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
     ___SCMOBJ ___lbuf  = ___lf[1];
     ___SCMOBJ ___lnbuf = ___lf[4];
     ___VOLATILE ___WORD *___lhead_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___lf[2], ___tVECTOR));
     ___VOLATILE ___WORD *___ltail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___lf[3], ___tVECTOR));
     ___WORD ___vh = ___INT(___atomic_word_load(___vhead_p, 1));
     ___WORD ___vt = ___INT(___atomic_word_load(___vtail_p, 1));
     ___WORD ___avail = ___vt - ___vh;
     if (___avail <= 0) {
       ___RESULT = ___FAL;
     } else {
       ___WORD ___wid = ___INT(___ctx_f[2]);
       ___WORD ___pc  = ___INT(___BODY_AS(___ctx_f[1], ___tSTRUCTURE)[12]);
       ___WORD ___cap = (___wid >= ___pc) ? 8 : 16;
       ___WORD ___n = (___avail <= 12) ? 1 : ((___avail + 1) >> 1);
       if (___n > ___cap) ___n = ___cap;
       ___WORD ___lt = ___INT(___atomic_word_load(___ltail_p, 0));
       ___WORD ___lh = ___INT(___atomic_word_load(___lhead_p, 1));
       ___WORD ___lroom = 4096 - (___lt - ___lh);
       if (___n > ___lroom + 1) ___n = ___lroom + 1;
       if (___n <= 0) {
         ___RESULT = ___FAL;
       } else {
         ___SCMOBJ ___batch_t[16];
         ___SCMOBJ ___batch_n[16];
         ___WORD *___vbuf_p  = ___BODY_AS(___vbuf, ___tVECTOR);
         ___WORD *___vnbuf_p = ___BODY_AS(___vnbuf, ___tVECTOR);
         ___WORD ___k;
         for (___k = 0; ___k < ___n; ___k++) {
           ___WORD ___vi = (___vh + ___k) & 4095;
           ___batch_t[___k] = ___gc_atomic_slot_load(___vbuf_p + ___vi, 1);
           ___batch_n[___k] = ___gc_atomic_slot_load(___vnbuf_p + ___vi, 1);
         }
         if (___atomic_word_cas(___vhead_p, ___FIX(___vh), ___FIX(___vh + ___n), 3) == ___FIX(___vh)) {
           int ___satb = (___ps->mem.satb_active_ != 0);
           if (___n > 1) {
             ___WORD *___lbuf_p  = ___BODY_AS(___lbuf, ___tVECTOR);
             ___WORD *___lnbuf_p = ___BODY_AS(___lnbuf, ___tVECTOR);
             /* Split contiguous card-coalesced loops so wb_last_card_lo_ stays hot */
             for (___k = 1; ___k < ___n; ___k++) {
               ___WORD *___ls = ___lbuf_p + ((___lt + ___k - 1) & 4095);
               ___GC_WRITE_BARRIER(___ps, ___lbuf, ___ls, ___batch_t[___k]);
               ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___ls), ___CAST(___WORD, ___batch_t[___k]), 0);
             }
             for (___k = 1; ___k < ___n; ___k++) {
               ___WORD *___lns = ___lnbuf_p + ((___lt + ___k - 1) & 4095);
               ___SCMOBJ ___bn = ___batch_n[___k];
               if (___EXPECT_FALSE(___satb) || ___bn != ___FAL) {
                 ___GC_WRITE_BARRIER(___ps, ___lnbuf, ___lns, ___bn);
               }
               ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___lns), ___CAST(___WORD, ___bn), 0);
             }
             ___atomic_word_store(___ltail_p, ___FIX(___lt + ___n - 1), 2);
           }
           if (___ctx_f[16] != ___batch_n[0]) {
             if (___EXPECT_FALSE(___satb) || ___batch_n[0] != ___FAL) {
               ___GC_WRITE_BARRIER(___ps, ___ARG2, &___ctx_f[16], ___batch_n[0]);
             }
             ___WORD_STORE_RELAXED(&___ctx_f[16], ___batch_n[0]);
           }
           ___RESULT = ___batch_t[0];
         } else {
           ___RESULT = ___FAL;
         }
       }
     }"
    victim-dq ctx)
   (let* ((head-box (%dq-top victim-dq))
          (h (%fxatom-load-acq head-box))
          (t (%fxatom-load-acq (%dq-bot victim-dq))))
     (if (fx< h t)
         (let* ((idx (fxand h %DQ-MASK))
                (item (%dq-slot-load-acq (%dq-buf victim-dq) idx))
                (n (%dq-slot-load-acq (%dq-nbuf victim-dq) idx)))
           (if (fx= (%fxatom-cas-seq! head-box h (fx+ h 1)) h)
               (begin (%wctx-picked-n-set! ctx n) item)
               #f))
         #f))))

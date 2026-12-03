;;;============================================================================

;;; File: "select-ch4.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Fused 1..4 Channel Fast-Path Polling & Parking for fiber-select

;;; Multi-Channel Fair Select (fiber-select-ops / fiber-select)
;;;
;;; Uses fair rotating non-blocking polling first (zero allocation on fast hit),
;;; and on contention parks across all watched channels using single-lock-at-a-time
;;; Dekker registration + an atomic one-shot claim CAS (`0 -> 1`) so concurrent
;;; wakes across channels resume the fiber at most once with zero lost wakeups
;;; and exact waiter-count cleanup.

(define %SEL-EMPTY (list 'select-empty))
(define %SEL-CH-TYPE-PROTO (make-fiber-channel 1))
(define %select-rr-cursor (%make-fxatom 0))

;; Single-C-call fused multi-channel fast-poll for 2..4 bounded fiber-channel
;; recv arms (fair-rotating or biased) with built-in micro-re-poll spins.
;; flags = k (bits 0..2) | (biased? << 3) | (spins << 4).
;; Returns:
;;   0..3 : popped arm index (payload stored in ctx.picked-n)
;;   4..7 : popped arm index + 4 (payload in ctx.picked-n; caller wakes one sender)
;;   -1   : non-channel, unbuffered, closed, or retry budget hit (run generic path)
;;   -2   : all k channels verified open & empty after 1+spins passes
(define (%select-poll-ch4-c! ctx ch-proto flags c0 c1 c2 c3)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___ch_type = ___BODY_AS(___ARG2, ___tSTRUCTURE)[0];
     ___WORD ___fl = ___INT(___ARG3);
     ___WORD ___k = ___fl & 7;
     int ___biased = (___fl >> 3) & 1;
     ___WORD ___spins = ___fl >> 4;
     if (___spins > 0) {
       ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
       if (___INT(___sch_f[1]) <= 1 || ___ctx_f[6] != ___FAL) {
         ___spins = 0;
       } else {
         ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
         ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
         ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
         if (___INT(___atomic_word_load(___dt_p, 0)) > ___INT(___atomic_word_load(___dh_p, 0))) {
           ___spins = 0;
         }
       }
     }
     ___SCMOBJ ___chs[4];
     ___chs[0] = ___ARG4;
     ___chs[1] = ___ARG5;
     ___chs[2] = ___ARG6;
     ___chs[3] = ___ARG7;
     int ___all_ok = (___k >= 2 && ___k <= 4);
     ___WORD ___i;
     if (___all_ok) {
       for (___i = 0; ___i < ___k; ___i++) {
         ___SCMOBJ ___c = ___chs[___i];
         if (!___STRUCTUREP(___c)) { ___all_ok = 0; break; }
         ___WORD *___cf = ___BODY_AS(___c, ___tSTRUCTURE);
         if (___cf[0] != ___ch_type || ___INT(___cf[1]) <= 0) {
           ___all_ok = 0;
           break;
         }
       }
     }
     if (!___all_ok) {
       ___RESULT = ___FIX(-1);
     } else {
       ___WORD ___start = 0;
       if (!___biased) {
         ___WORD ___tk = (___INT(___ctx_f[8]) + 1) & 0x3fffffff;
         ___ctx_f[8] = ___FIX(___tk);
         if (___k == 2) ___start = ___tk & 1;
         else if (___k == 4) ___start = ___tk & 3;
         else ___start = ___tk % ___k;
       }
       ___WORD ___out = -2;
       ___WORD ___sp;
       for (___sp = 0; ___sp <= ___spins; ___sp++) {
         if (___sp > 0) {
           ___WORD ___pmax = ((___WORD)1) << (___sp < 4 ? ___sp : 4);
           ___WORD ___p;
           for (___p = 0; ___p < ___pmax; ___p++) {
#if defined(__aarch64__)
             __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
             __asm__ __volatile__(\"pause\");
#endif
           }
         }
         ___WORD ___step;
         for (___step = 0; ___step < ___k; ___step++) {
           ___WORD ___idx = ___biased ? ___step : (___start + ___sp + ___step);
           if (!___biased) {
             if (___k == 2) ___idx &= 1;
             else if (___k == 4) ___idx &= 3;
             else ___idx %= ___k;
           }
           ___WORD *___f = ___BODY_AS(___chs[___idx], ___tSTRUCTURE);
           ___WORD ___cap = ___INT(___f[1]);
           ___WORD ___mask = ___INT(___f[2]);
           ___SCMOBJ ___buf = ___f[3];
           ___SCMOBJ ___seq = ___f[4];
           ___WORD *___tail_base = ___BODY_AS(___f[5], ___tVECTOR);
           ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___tail_base);
           ___WORD *___head_base = ___BODY_AS(___f[6], ___tVECTOR);
           ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___head_base);
           ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
           ___SCMOBJ ___item = ___FAL;
           ___WORD ___pop_raw_h = 0;
           int ___popped = 0;
           int ___fallback = 0;
           if (___seq == ___FAL) {
             ___WORD ___raw_h0 = ___INT(___atomic_word_load(___head_p, 0));
             ___WORD ___pos = ___raw_h0 >> 1;
             ___WORD ___ctl = ___INT(___head_base[1]);
             if (___pos >= ___ctl) {
               ___WORD ___raw_t = ___INT(___atomic_word_load(___tail_p, 1));
               ___WORD ___nt = ___raw_t >> 2;
               if (___pos >= ___nt) {
                 if (___raw_t & 1) ___fallback = 1;
               } else {
                 ___head_base[1] = ___FIX(___nt);
                 ___ctl = ___nt;
               }
             }
             if (!___fallback && ___pos < ___ctl) {
               ___WORD ___sidx = (___mask >= 0) ? (___pos & ___mask) : (___pos % ___cap);
               ___WORD *___slot = ___buf_p + ___sidx;
               ___item = ___WORD_LOAD_RELAXED(___slot);
               if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                 ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___FAL);
               }
               ___WORD_STORE_RELAXED(___slot, ___FAL);
               ___pop_raw_h = ___INT(___CAST(___SCMOBJ,
                 ___atomic_uword_fetch_add(___head_p, ___CAST(___WORD, ___FIX(2)), 2)));
               ___popped = 1;
             }
           } else {
             ___VOLATILE ___WORD *___seq_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR));
             int ___tries;
             int ___empty = 0;
             for (___tries = 0; ___tries < 16; ___tries++) {
               ___WORD ___raw_h = ___INT(___atomic_word_load(___head_p, 0));
               ___WORD ___pos = ___raw_h >> 1;
               ___WORD ___sidx = (___mask >= 0) ? (___pos & ___mask) : (___pos % ___cap);
               ___WORD ___s = ___INT(___atomic_word_load(___seq_p + ___sidx, 1));
               ___WORD ___exp = (___pos << 1) + 1;
               ___WORD ___dif = ___s - ___exp;
               if (___dif == 0) {
                 ___WORD ___new_h = ((___pos + 1) << 1) | (___raw_h & 1);
                 if (___atomic_word_cas(___head_p, ___FIX(___raw_h), ___FIX(___new_h), 0) == ___FIX(___raw_h)) {
                   ___WORD *___slot = ___buf_p + ___sidx;
                   ___item = ___WORD_LOAD_RELAXED(___slot);
                   if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                     ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___FAL);
                   }
                   ___WORD_STORE_RELAXED(___slot, ___FAL);
                   ___atomic_word_store(___seq_p + ___sidx, ___FIX((___pos + ___cap) << 1), 2);
                   ___pop_raw_h = ___raw_h;
                   ___popped = 1;
                   break;
                 }
               } else if (___dif < 0) {
                 ___WORD ___raw_t = ___INT(___atomic_word_load(___tail_p, 1));
                 ___WORD ___tp = ___raw_t >> 2;
                 if (___tp > ___pos) {
#if defined(__aarch64__)
                   __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
                   __asm__ __volatile__(\"pause\");
#endif
                   continue;
                 }
                 if (___raw_t & 1) ___fallback = 1;
                 ___empty = 1;
                 break;
               }
             }
             if (!___popped && !___empty) ___fallback = 1;
           }
           if (___fallback) {
             ___out = -1;
             break;
           }
           if (___popped) {
             if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___item)) {
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___item);
             }
             ___WORD_STORE_RELAXED(&___ctx_f[16], ___item);
             ___out = (___pop_raw_h & 1) ? (___idx + 4) : ___idx;
             break;
           }
         }
         if (___out != -2) break;
       }
       ___RESULT = ___FIX(___out);
     }"
    ctx ch-proto flags c0 c1 c2 c3)
   -1))

(define (%select-poll-ch4! k c0 c1 c2 c3 biased? spins)
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (let* ((flags (fxior k (fxior (if biased? 8 0) (fxarithmetic-shift-left spins 4))))
               (r (%select-poll-ch4-c! ctx %SEL-CH-TYPE-PROTO flags c0 c1 c2 c3)))
          (if (fx>= r 4)
              (let ((idx (fxand r 3))
                    (val (%wctx-picked-n ctx)))
                (%wctx-picked-n-set! ctx #f)
                (%ch-wake-one-sender!
                 (cond ((fx= idx 0) c0) ((fx= idx 1) c1) ((fx= idx 2) c2) (else c3)))
                (%wctx-picked-n-set! ctx val)
                idx)
              r))
        -1)))

(define (%select-take-val!)
  (let* ((ctx (%carrier-wctx))
         (v (%wctx-picked-n ctx)))
    (%wctx-picked-n-set! ctx #f)
    v))

;; Register a 4-state select entry on one bounded fiber-channel recv list.
(define (%ch-reg-recv! ch entry)
  (let ((lock (%ch-lock ch)))
    (%spin-lock! lock)
    (let ((rxw (%ch-rx-waiters ch)))
      (%ch-sel-recv-waiters-set! ch (cons entry (%ch-sel-recv-waiters ch)))
      (%fxatom-set-seq! rxw (fx+ (##vector-ref rxw 0) 1))
      (%ch-set-rx-wait-bit! ch))
    (%spin-unlock! lock)))

;; Seq-cst readiness/closed probe for a verified bounded fiber-channel (cap > 0).
(define (%ch-recv-ready-or-closed? ch)
  (let ((raw-t (%fxatom-load-seq (%ch-tail ch))))
    (or (not (fx= (fxand raw-t 1) 0))
        (fx> (fxarithmetic-shift-right raw-t 2)
             (fxarithmetic-shift-right (%fxatom-load-seq (%ch-head ch)) 1)))))

;; Single-C-block lock-free multi-channel select park using per-channel
;; `sel-rxf` (rx-waiters[2]) with 4-state Dekker commit + inline LIFO zero-hop
;; direct switch (0 spinlocks on the common single-select-waiter path!).
;; `entry` is `#(0 #f dmask c0 c1 c2 c3)` where `dmask` has bit i set for distinct arm c_i.
;; Returns:
;;   (never returns on inline zero-hop %fiber-k LIFO switch)
;;   1 : parked cleanly; caller dispatches via %sched-switch-next!
;;   2 : aborted cleanly (channel ready/closed or early signal); fk restored
;;   3 : sel-rxf occupied by concurrent select; caller falls back to locked path
;;   4 : fk-pool empty; caller falls back to Scheme allocation path
;;   5 : pending nursery batch > 0; caller flushes and retries/falls back
(define (%select-ch4-park-and-pop-c! ctx entry raw-k)
  (##declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     if (___INT(___ctx_f[14]) > 0) {
       ___RESULT = ___FIX(5);
     } else {
       ___SCMOBJ ___fk = ___ctx_f[10];
       if (___fk == ___FAL) {
         ___RESULT = ___FIX(4);
       } else {
         ___WORD *___fk_f = ___BODY_AS(___fk, ___tSTRUCTURE);
         if (fiber_fk_pool_flush_if_mature(___ps, ___ARG1, ___ctx_f, ___fk_f)) {
           ___RESULT = ___FIX(4);
         } else {
         ___SCMOBJ ___fk_type = ___fk_f[0];
         ___SCMOBJ ___pool_nxt = ___fk_f[4];
         int ___satb = (___ps->mem.satb_active_ != 0);
         /* Commit private freelist pop and populate fk */
         ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___pool_nxt);
         ___WORD_STORE_RELAXED(&___ctx_f[10], ___pool_nxt);
         ___ctx_f[11] = ___FIX(___INT(___ctx_f[11]) - 1);
         ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[1], ___ARG3);
         ___WORD_STORE_RELAXED(&___fk_f[1], ___ARG3);
         if (___EXPECT_FALSE(___satb)) {
           ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[2], ___FAL);
           ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[3], ___FAL);
           ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[4], ___FAL);
         }
         ___WORD_STORE_RELAXED(&___fk_f[2], ___FAL);
         ___WORD_STORE_RELAXED(&___fk_f[3], ___FAL);
         ___WORD_STORE_RELAXED(&___fk_f[4], ___FAL);

         ___SCMOBJ ___entry = ___ARG2;
         ___WORD *___ep = ___BODY_AS(___entry, ___tVECTOR);
         ___WORD ___dmask = ___INT(___ep[2]);
         ___GC_WRITE_BARRIER(___ps, ___entry, &___ep[1], ___fk);
         ___WORD_STORE_RELAXED(&___ep[1], ___fk);
         ___ep[2] = ___FIX(0);

         ___SCMOBJ ___chs[4];
         ___chs[0] = ___ep[3];
         ___chs[1] = ___ep[4];
         ___chs[2] = ___ep[5];
         ___chs[3] = ___ep[6];

         ___WORD ___armed = 0;
         int ___aborted = 0;
         int ___fallback = 0;
         int ___i;
         for (___i = 0; ___i < 4; ___i++) {
           if (!(___dmask & (1 << ___i))) continue;
           ___WORD *___cf = ___BODY_AS(___chs[___i], ___tSTRUCTURE);
           ___SCMOBJ ___rxw_vec = ___cf[7];
           ___WORD *___self_p = ___BODY_AS(___rxw_vec, ___tVECTOR) + 2;
           if (___gc_atomic_slot_cas(___ps, ___rxw_vec, ___self_p, ___FAL, ___entry, 4,
                                     ___EXT(___gc_write_barrier_slow),
                                     ___EXT(___gc_satb_barrier_val)) != ___FAL) {
             ___fallback = 1;
             break;
           }
           ___armed |= (1 << ___i);
           /* Ensure rx_wait bit (bit 1) is set in ch.tail with seq_cst ordering */
           ___VOLATILE ___WORD *___tp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___cf[5], ___tVECTOR));
           ___VOLATILE ___WORD *___hp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___cf[6], ___tVECTOR));
           ___WORD ___rt = 0;
           for (;;) {
             ___rt = ___INT(___atomic_word_load(___tp, 4));
             if (___rt & 2) break;
             if (___atomic_word_cas(___tp, ___FIX(___rt), ___FIX(___rt | 2), 4) == ___FIX(___rt)) {
               ___rt |= 2;
               break;
             }
           }
           ___WORD ___rh = ___INT(___atomic_word_load(___hp, 4));
           if ((___rt & 1) != 0 || (___rt >> 2) > (___rh >> 1)) {
             ___aborted = 1;
             break;
           }
         }

         int ___parked = 0;
         if (!___aborted && !___fallback) {
           /* Final seq_cst Dekker re-check across all armed channels */
           for (___i = 0; ___i < 4; ___i++) {
             if (!(___armed & (1 << ___i))) continue;
             ___WORD *___cf = ___BODY_AS(___chs[___i], ___tSTRUCTURE);
             ___VOLATILE ___WORD *___tp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___cf[5], ___tVECTOR));
             ___VOLATILE ___WORD *___hp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___cf[6], ___tVECTOR));
             ___WORD ___rt = ___INT(___atomic_word_load(___tp, 4));
             ___WORD ___rh = ___INT(___atomic_word_load(___hp, 4));
             if ((___rt & 1) != 0 || (___rt >> 2) > (___rh >> 1)) {
               ___aborted = 1;
               break;
             }
           }
           if (!___aborted) {
             ___ep[2] = ___FIX(___armed);
             ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___ep);
             if (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(1), 4) == ___FIX(0)) {
               ___parked = 1;
             } else {
               ___aborted = 1;
             }
           }
         }

         if (!___parked) {
           /* Rollback: entry never reached PARKED(1), so fk is still exclusively ours */
           ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___ep);
           ___atomic_word_store(___st_p, ___FIX(3), 4);
           for (___i = 0; ___i < 4; ___i++) {
             if (!(___armed & (1 << ___i))) continue;
             ___WORD *___cf = ___BODY_AS(___chs[___i], ___tSTRUCTURE);
             ___SCMOBJ ___rxw_vec = ___cf[7];
             ___WORD *___self_p = ___BODY_AS(___rxw_vec, ___tVECTOR) + 2;
             if (___gc_atomic_slot_load(___self_p, 1) == ___entry) {
               (void)___gc_atomic_slot_cas(___ps, ___rxw_vec, ___self_p, ___entry, ___FAL, 4,
                                           ___EXT(___gc_write_barrier_slow),
                                           ___EXT(___gc_satb_barrier_val));
             }
           }
           if (___EXPECT_FALSE(___satb)) {
             ___GC_WRITE_BARRIER(___ps, ___entry, &___ep[1], ___FAL);
           }
           ___WORD_STORE_RELAXED(&___ep[1], ___FAL);
           ___ep[2] = ___FIX(0);
           /* Restore fk to private freelist */
           if (___EXPECT_FALSE(___satb)) {
             ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[1], ___FAL);
           }
           ___WORD_STORE_RELAXED(&___fk_f[1], ___FAL);
           ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[4], ___pool_nxt);
           ___WORD_STORE_RELAXED(&___fk_f[4], ___pool_nxt);
           ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___fk);
           ___WORD_STORE_RELAXED(&___ctx_f[10], ___fk);
           ___ctx_f[11] = ___FIX(___INT(___ctx_f[11]) + 1);
           ___RESULT = ___FIX(___fallback ? 3 : 2);
         } else {
           /* Parked cleanly: try inline LIFO zero-hop direct switch */
           ___SCMOBJ ___lifo = ___ctx_f[6];
           if (___lifo != ___FAL && ___STRUCTUREP(___lifo)) {
             ___WORD ___ticks = ___INT(___ctx_f[8]);
             ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
             int ___need_global = 0;
             if ((___ticks & 31) == 31) {
               ___VOLATILE ___WORD *___gp_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch_f[4], ___tVECTOR));
               if (___INT(___atomic_word_load(___gp_p, 0)) > 0) ___need_global = 1;
             }
             if (!___need_global) {
               ___WORD ___streak = ___INT(___ctx_f[7]);
               ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
               ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
               ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
               int ___dq_empty = (___INT(___atomic_word_load(___dt_p, 0)) <= ___INT(___atomic_word_load(___dh_p, 0)));
               if (!___dq_empty) {
                 ___SCMOBJ ___pk2 = ___sch_f[11];
                 if (___pk2 != ___FAL) {
                   fiber_os_parker_t *___pp2 = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___pk2, ___tU64VECTOR)))[0];
                   ___VOLATILE ___WORD *___srch_p2 = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch_f[9], ___tVECTOR));
                   fiber_parker_wake_one_ptr(___pp2, ___srch_p2);
                 }
               }
               int ___ok_lifo = (___streak < 8);
               if (!___ok_lifo && ___dq_empty) {
                 ___ok_lifo = 1;
                 ___streak = 0;
               }
               if (___ok_lifo) {
                 ___WORD *___lf = ___BODY_AS(___lifo, ___tSTRUCTURE);
                 if (___lf[0] == ___fk_type && ___lf[2] == ___FAL) {
                   int ___satb2 = (___ps->mem.satb_active_ != 0);
                   ___ctx_f[8] = ___FIX(___ticks + 1);
                   if (___EXPECT_FALSE(___satb2)) {
                     ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___FAL);
                     ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[15], ___FAL);
                   }
                   ___WORD_STORE_RELAXED(&___ctx_f[6], ___FAL);
                   ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
                   ___ctx_f[7] = ___FIX(___streak + 1);
                   FIBER_FK_RECYCLE_AND_TRY_ONESHOT_RETURN(___ps, ___ARG1, ___ctx_f, ___lifo, ___lf);
                   /* Restore lifo if oneshot return declined */
                   ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___lifo);
                   ___WORD_STORE_RELAXED(&___ctx_f[6], ___lifo);
                 }
               }
             }
           }
           ___RESULT = ___FIX(1);
         }
         }
       }
     }"
    ctx entry raw-k)
   3))

;; Single-C-block lock-free unregister of `entry` from all armed `sel-rxf` slots.
(define (%select-ch4-unreg-c! entry)
  (macro-if-c-compiled
   (##c-code
    "___SCMOBJ ___entry = ___ARG1;
     ___WORD *___ep = ___BODY_AS(___entry, ___tVECTOR);
     ___WORD ___armed = ___INT(___ep[2]);
     if (___armed != 0) {
       ___SCMOBJ ___chs[4];
       ___chs[0] = ___ep[3];
       ___chs[1] = ___ep[4];
       ___chs[2] = ___ep[5];
       ___chs[3] = ___ep[6];
       int ___i;
       for (___i = 0; ___i < 4; ___i++) {
         if (!(___armed & (1 << ___i))) continue;
         ___WORD *___cf = ___BODY_AS(___chs[___i], ___tSTRUCTURE);
         ___SCMOBJ ___rxw_vec = ___cf[7];
         ___WORD *___self_p = ___BODY_AS(___rxw_vec, ___tVECTOR) + 2;
         if (___gc_atomic_slot_load(___self_p, 1) == ___entry) {
           (void)___gc_atomic_slot_cas(___ps, ___rxw_vec, ___self_p, ___entry, ___FAL, 4,
                                       ___EXT(___gc_write_barrier_slow),
                                       ___EXT(___gc_satb_barrier_val));
         }
       }
       ___ep[2] = ___FIX(0);
     }
     ___RESULT = ___VOID;"
    entry)
   #!void))

;; Continuation receiver for lock-free single-select-waiter ch4 park.
;; Runs with interrupts disabled so a fallback switch after publication grafts
;; onto sched-k with zero ___POLL/GC on raw-k's stack (no dangling break-link).
(define (%select-ch4-fast-park-cont! raw-k ctx entry)
  (##declare (not interrupts-enabled))
  (let ((res (%select-ch4-park-and-pop-c! ctx entry raw-k)))
    (cond
      ((fx= res 1)
       (##continuation-graft-no-winding (%wctx-sched-k ctx) %sched-switch-next! ctx))
      ((fx= res 2) (%return-oneshot! raw-k 'aborted))
      (else (%return-oneshot! raw-k 'fallback)))))

;; Direct zero-list 4-state Dekker park continuation for 2..4 verified open
;; bounded fiber-channels (fallback when tc != #f or concurrent select occupies sel-rxf).
(define (%select-ch4-park-on-sched! ctx raw-k args)
  (let* ((entry (vector-ref args 0))
         (c0 (vector-ref args 1))
         (c1 (vector-ref args 2))
         (c2 (vector-ref args 3))
         (c3 (vector-ref args 4))
         (d1 (vector-ref args 5))
         (d2 (vector-ref args 6))
         (d3 (vector-ref args 7))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (state (car entry)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (set-cdr! entry fk)
    (let ((abort-prefix
           (lambda (nreg)
             (%fxatom-set-seq! state 3)
             (if (fx>= nreg 1) (%ch-single-unregister! c0 #f entry))
             (if (and d1 (fx>= nreg 2)) (%ch-single-unregister! c1 #f entry))
             (if (and d2 (fx>= nreg 3)) (%ch-single-unregister! c2 #f entry))
             (if (and d3 (fx>= nreg 4)) (%ch-single-unregister! c3 #f entry))
             (%free-fk! ctx fk)
             (if tc (%set-tc! tc))
             (%return-oneshot! raw-k 'aborted))))
      (%ch-reg-recv! c0 entry)
      (if (%ch-recv-ready-or-closed? c0)
          (abort-prefix 1)
          (begin
            (if d1 (%ch-reg-recv! c1 entry))
            (if (and d1 (%ch-recv-ready-or-closed? c1))
                (abort-prefix 2)
                (begin
                  (if d2 (%ch-reg-recv! c2 entry))
                  (if (and d2 (%ch-recv-ready-or-closed? c2))
                      (abort-prefix 3)
                      (begin
                        (if d3 (%ch-reg-recv! c3 entry))
                        (if (and d3 (%ch-recv-ready-or-closed? c3))
                            (abort-prefix 4)
                            (begin
                              (%seq-cst-fence!)
                              (if (or (%ch-recv-ready-or-closed? c0)
                                      (and d1 (%ch-recv-ready-or-closed? c1))
                                      (and d2 (%ch-recv-ready-or-closed? c2))
                                      (and d3 (%ch-recv-ready-or-closed? c3)))
                                  (abort-prefix 4)
                                  (if (fx= (%fxatom-cas-seq! state 0 1) 0)
                                      (%sched-switch-next! ctx)
                                      (abort-prefix 4))))))))))))))

(define (%select-ch4-park-cont! raw-k args)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %select-ch4-park-on-sched! ctx raw-k args)))

;; Direct zero-spinlock fast-park loop for 2..4 verified bounded fiber-channel
;; recv arms after `%select-poll-ch4!` returns -2 (all open & empty).
;; Returns 0..k-1 with payload in ctx.picked-n, or -1 if a channel closed.
(define (%select-wait-ch4! k c0 c1 c2 c3 biased?)
  (let* ((ctx0 (%carrier-wctx))
         (r0 (if (and (%worker-ctx? ctx0)
                      (or (%wctx-lifo ctx0) (not (%dq-empty-rlx? (%wctx-dq ctx0)))))
                 (begin
                   (fiber-yield)
                   (%select-poll-ch4! k c0 c1 c2 c3 biased? 0))
                 -2)))
    (cond
      ((fx>= r0 0) r0)
      ((fx= r0 -1) -1)
      (else
       (let* ((d1 (not (eq? c1 c0)))
              (d2 (and (fx>= k 3) (not (eq? c2 c0)) (not (eq? c2 c1))))
              (d3 (and (fx= k 4) (not (eq? c3 c0)) (not (eq? c3 c1)) (not (eq? c3 c2))))
              (dmask (fxior 1
                            (fxior (if d1 2 0)
                                   (fxior (if d2 4 0) (if d3 8 0))))))
         (let loop ((aborts 0))
           (let* ((ctx (%carrier-wctx))
                  (res
                   (if (and (%worker-ctx? ctx) (not (%get-tc)))
                       (begin
                         (if (fx> (%wctx-nursery-batch ctx) 0)
                             (%nursery-flush! ctx))
                         (if (not (%wctx-fk-pool ctx))
                             (%free-fk! ctx (%make-fiber-k #f #f #f #f (%wctx-sched ctx))))
                         (let* ((fentry (vector 0 #f dmask c0 c1 c2 c3))
                                (fres (##continuation-capture
                                       %select-ch4-fast-park-cont! ctx fentry)))
                           (if (eq? fres 'fallback)
                               (let* ((entry (cons (%make-fxatom 0) #f))
                                      (sres (##continuation-capture
                                             %select-ch4-park-cont!
                                             (vector entry c0 c1 c2 c3 d1 d2 d3))))
                                 (if (not (eq? sres 'aborted))
                                     (begin
                                       (%ch-single-unregister! c0 #f entry)
                                       (if d1 (%ch-single-unregister! c1 #f entry))
                                       (if d2 (%ch-single-unregister! c2 #f entry))
                                       (if d3 (%ch-single-unregister! c3 #f entry))))
                                 sres)
                               (begin
                                 (if (not (eq? fres 'aborted))
                                     (%select-ch4-unreg-c! fentry))
                                 fres))))
                       (let* ((entry (cons (%make-fxatom 0) #f))
                              (sres (##continuation-capture
                                     %select-ch4-park-cont!
                                     (vector entry c0 c1 c2 c3 d1 d2 d3))))
                         (if (not (eq? sres 'aborted))
                             (begin
                               (%ch-single-unregister! c0 #f entry)
                               (if d1 (%ch-single-unregister! c1 #f entry))
                               (if d2 (%ch-single-unregister! c2 #f entry))
                               (if d3 (%ch-single-unregister! c3 #f entry))))
                         sres))))
             (let ((r (%select-poll-ch4! k c0 c1 c2 c3 biased? 0)))
               (cond
                 ((fx>= r 0) r)
                 ((fx= r -1) -1)
                 (else
                  (let ((next-aborts (if (eq? res 'aborted) (fx+ aborts 1) 0)))
                    (if (fx>= next-aborts 4)
                        (begin
                          (fiber-yield)
                          (loop 0))
                        (loop next-aborts)))))))))))))

;;;============================================================================

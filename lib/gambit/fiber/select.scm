;;;============================================================================

;;; File: "select.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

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
         ___UWORD ___nlo = ___CAST(___UWORD, ___ps->mem.alloc_heap_start_);
         ___UWORD ___nhi = ___CAST(___UWORD, ___ps->mem.alloc_heap_limit_);
         if (___CAST(___UWORD, ___fk_f) - ___nlo >= ___nhi - ___nlo) {
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
             ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___FAL);
           }
           ___WORD_STORE_RELAXED(&___ctx_f[10], ___FAL);
           ___ctx_f[11] = ___FIX(0);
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
                   ___SCMOBJ ___nk = ___lf[1];
                   ___SCMOBJ ___nval = ___lf[3];
                   ___WORD ___plen2 = ___INT(___ctx_f[11]);
                   ___SCMOBJ ___phead = ___ctx_f[10];
                   int ___recycled = (___plen2 < 64 &&
                                      (___CAST(___UWORD, ___lf) - ___nlo) < (___nhi - ___nlo));
                   if (___EXPECT_FALSE(___satb2)) {
                     ___GC_WRITE_BARRIER(___ps, ___lifo, &___lf[1], ___FAL);
                     ___GC_WRITE_BARRIER(___ps, ___lifo, &___lf[3], ___FAL);
                   }
                   ___WORD_STORE_RELAXED(&___lf[1], ___FAL);
                   ___WORD_STORE_RELAXED(&___lf[3], ___FAL);
                   if (___recycled) {
                     if (___phead != ___FAL) {
                       ___WORD *___phf = ___BODY_AS(___phead, ___tSTRUCTURE);
                       if (___CAST(___UWORD, ___phf) - ___nlo >= ___nhi - ___nlo) {
                         ___phead = ___FAL;
                         ___plen2 = 0;
                       }
                     }
                     if (___EXPECT_FALSE(___satb2)) {
                       ___GC_WRITE_BARRIER(___ps, ___lifo, &___lf[4], ___phead);
                     }
                     ___WORD_STORE_RELAXED(&___lf[4], ___phead);
                     ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___lifo);
                     ___WORD_STORE_RELAXED(&___ctx_f[10], ___lifo);
                     ___ctx_f[11] = ___FIX(___plen2 + 1);
                   }
                   {
                     ___WORD ___ra;
                     ___WORD *___new_fp;
                     if (___EXT(___try_return_oneshot_fiber_cont)(___ps, ___nk, &___ra, &___new_fp)) {
                       ___SET_FP(___new_fp)
                       ___SET_R1(___nval)
#if ___NB_GVM_REGS > 2
                       ___SET_R2(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 3
                       ___SET_R3(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 4
                       ___SET_R4(___FIX(0L))
#endif
                       ___JUMPEXTPRM(___NOTHING, ___ra)
                     }
                   }
                   /* Restore lifo/pool if oneshot return declined */
                   if (___recycled) {
                     ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___phead);
                     ___WORD_STORE_RELAXED(&___ctx_f[10], ___phead);
                     ___ctx_f[11] = ___FIX(___plen2);
                   }
                   ___GC_WRITE_BARRIER(___ps, ___lifo, &___lf[1], ___nk);
                   ___WORD_STORE_RELAXED(&___lf[1], ___nk);
                   ___GC_WRITE_BARRIER(___ps, ___lifo, &___lf[3], ___nval);
                   ___WORD_STORE_RELAXED(&___lf[3], ___nval);
                   ___GC_WRITE_BARRIER(___ps, ___lifo, &___lf[4], ___FAL);
                   ___WORD_STORE_RELAXED(&___lf[4], ___FAL);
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

;; Carrier-local fair rotation cursor: eliminates 12-core global atomic
;; cache-line bouncing on every fiber-select call inside run-fibers.
(define (%select-fast-start n)
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (let ((c (fxand (fx+ (%wctx-ticks ctx) 1) #x3fffffff)))
          (%wctx-ticks-set! ctx c)
          (cond
            ((fx= n 2) (fxand c 1))
            ((fx= n 4) (fxand c 3))
            (else (fxremainder c n))))
        (let ((c (fxand (%fxatom-add-acqrel! %select-rr-cursor 1) #x3fffffff)))
          (cond
            ((fx= n 2) (fxand c 1))
            ((fx= n 4) (fxand c 3))
            (else (fxremainder c n)))))))

;; Unified non-blocking receive helper for fiber-select fast-poll & slow-poll
;; supporting all 19 selectable endpoints: fiber-channel, fiber-tcp-stream,
;; fiber-tcp-listener, fiber-udp-socket, fiber-unix-stream, fiber-unix-listener,
;; fiber-fd-stream, fiber-stream-reader, fiber-unbounded-channel, fiber-oneshot,
;; fiber-watch-receiver, fiber-broadcast-receiver, fiber-cancel-token,
;; fiber-task, fiber-promise, fiber-latch, fiber-join-set, fiber-ticker, and
;; fiber-notify.
(define (%select-try-recv! ch empty)
  (cond
    ((fiber-channel? ch) (fiber-try-recv! ch empty))
    ((fiber-tcp-stream? ch) (%ftcp-try-read-chunk! ch empty))
    ((fiber-tcp-listener? ch) (%ftcp-try-accept! ch empty))
    ((fiber-udp-socket? ch) (%fudp-try-recv-packet! ch empty))
    ((fiber-unix-stream? ch) (%funix-try-read-chunk! ch empty))
    ((fiber-unix-listener? ch) (%funix-try-accept! ch empty))
    ((fiber-fd-stream? ch) (%ffds-try-read-chunk! ch empty))
    ((fiber-stream-reader? ch) (%fstrr-try-read-chunk! ch empty))
    ((fiber-unbounded-channel? ch) (fiber-unbounded-try-recv! ch empty))
    ((fiber-oneshot? ch) (fiber-oneshot-try-recv! ch empty))
    ((fiber-watch-receiver? ch) (%fwatch-try-recv! ch empty))
    ((fiber-broadcast-receiver? ch) (fiber-broadcast-try-recv! ch empty))
    ((fiber-cancel-token? ch)
     (if (not (fx= (%fxatom-load-acq (%fctok-cancelled ch)) 0)) #t empty))
    ((fiber-task? ch)
     (let ((s (%fxatom-load-acq (%ftask-state ch))))
       (cond
         ((fx= s 1) (%ftask-val ch))
         ((fx>= s 2) (raise (%ftask-val ch)))
         (else empty))))
    ((fiber-promise? ch)
     (let ((s (%fxatom-load-acq (%fprom-state ch))))
       (cond
         ((fx= s 2) (%fprom-val ch))
         ((fx= s 3) (raise (%fprom-val ch)))
         (else empty))))
    ((fiber-latch? ch)
     (if (fx= (%fxatom-load-acq (%flatch-count ch)) 0) #t empty))
    ((fiber-join-set? ch)
     (%fjs-try-select-recv! ch empty))
    ((fiber-ticker? ch)
     (fiber-try-recv! (%ftick-ch ch) empty))
    ((fiber-notify? ch)
     (if (%fnot-try-consume-c! ch) #t empty))
    (else
     (error "fiber-select: recv arm expected selectable endpoint" ch))))

;; Dekker readiness probe after seq_cst registration on `ch`.
;; Fast-paths `fiber-channel?` and async TCP endpoints first.
(define (%select-reg-ready? kind ch)
  (cond
    ((fiber-channel? ch)
     (if (eq? kind 'recv)
         (if (%ch-closed-seq? ch)
             #t
             (let ((cap (%ch-cap ch)))
               (if (fx> cap 0)
                   (fx> (fxarithmetic-shift-right (%fxatom-load-seq (%ch-tail ch)) 2)
                        (fxarithmetic-shift-right (%fxatom-load-seq (%ch-head ch)) 1))
                   (if (%wq-head-acq (%ch-send-waiters ch)) #t #f))))
         ;; Closed bounded channel is never send-ready again (avoids spin-abort in multi-arm select)
         (if (%ch-closed-seq? ch)
             #f
             (let ((cap (%ch-cap ch)))
               (if (fx> cap 0)
                   (fx< (fx- (fxarithmetic-shift-right (%fxatom-load-seq (%ch-tail ch)) 2)
                             (fxarithmetic-shift-right (%fxatom-load-seq (%ch-head ch)) 1))
                        cap)
                   (if (%wq-head-acq (%ch-recv-waiters ch)) #t #f))))))
    ((fiber-tcp-stream? ch)
     (fiber-tcp-stream-closed? ch))
    ((fiber-tcp-listener? ch)
     (fiber-tcp-listener-closed? ch))
    ((fiber-udp-socket? ch)
     (fiber-udp-socket-closed? ch))
    ((fiber-unix-stream? ch)
     (fiber-unix-stream-closed? ch))
    ((fiber-unix-listener? ch)
     (fiber-unix-listener-closed? ch))
    ((fiber-fd-stream? ch)
     (fiber-fd-stream-closed? ch))
    ((fiber-stream-reader? ch)
     (fiber-stream-reader-closed? ch))
    ((fiber-unbounded-channel? ch)
     (or (not (lf-queue-empty? (%uch-q ch)))
         (let ((s (%fxatom-load-seq (%uch-state ch))))
           (and (not (fx= (fxand s 1) 0))
                (fx= (fxarithmetic-shift-right s 2) 0)))))
    ((fiber-oneshot? ch)
     (let ((s (%fxatom-load-seq (%fos-slot ch))))
       (or (fx= s 2) (fx= s 6))))
    ((fiber-watch-receiver? ch)
     (let* ((w (%fwrx-watch ch))
            (snap (%objbox-load-acq (%fwatch-snap w))))
       (or (fx> (car snap) (%fwrx-seen ch))
           (fx= (fxand (%fxatom-load-seq (%fwatch-state w)) 1) 1))))
    ((fiber-broadcast-receiver? ch)
     (let* ((bc (%fbcrx-bc ch))
            (s (%fxatom-load-seq (%fbc-state bc)))
            (t (fxarithmetic-shift-right s 1)))
       (or (fx< (%fbcrx-next ch) t)
           (fx= (fxand s 1) 1))))
    ((fiber-cancel-token? ch)
     (not (fx= (%fxatom-load-seq (%fctok-cancelled ch)) 0)))
    ((fiber-task? ch)
     (fx> (%fxatom-load-seq (%ftask-state ch)) 0))
    ((fiber-promise? ch)
     (fx>= (%fxatom-load-seq (%fprom-state ch)) 2))
    ((fiber-latch? ch)
     (fx= (%fxatom-load-seq (%flatch-count ch)) 0))
    ((fiber-join-set? ch)
     (%fjs-select-ready? ch))
    ((fiber-ticker? ch)
     (%select-reg-ready? 'recv (%ftick-ch ch)))
    ((fiber-notify? ch)
     (fx= (%fxatom-load-seq (%fnot-state ch)) 1))
    (else #f)))

;; Register `entry` = (state-atom . fk) on every unique #(kind ch idx) in `regs`
;; one lock at a time (deadlock-free) with seq_cst waiter increments, waiter-bit
;; publication, and zero-syscall edge-epoch Dekker checks for TCP endpoints.
;; Returns #t if all arms registered cleanly, or a list of ONLY the already-
;; registered prefix arms if an async I/O arm detected early readiness / close.
(define (%select-register-all! regs entry io-gens)
  (let loop ((rs regs) (done '()))
    (if (null? rs)
        #t
        (let* ((reg (car rs))
               (kind (vector-ref reg 0))
               (ch (vector-ref reg 1)))
          (cond
            ((fiber-channel? ch)
             (let ((lock (%ch-lock ch)))
               (%spin-lock! lock)
               (if (eq? kind 'recv)
                   (let ((rxw (%ch-rx-waiters ch)))
                     (%ch-sel-recv-waiters-set! ch (cons entry (%ch-sel-recv-waiters ch)))
                     (%fxatom-set-seq! rxw (fx+ (##vector-ref rxw 0) 1))
                     (%ch-set-rx-wait-bit! ch))
                   (let ((txw (%ch-tx-waiters ch)))
                     (%ch-sel-send-waiters-set! ch (cons entry (%ch-sel-send-waiters ch)))
                     (%fxatom-set-seq! txw (fx+ (##vector-ref txw 0) 1))
                     (%ch-set-tx-wait-bit! ch)))
               (%spin-unlock! lock))
             (loop (cdr rs) (cons reg done)))
            ((fiber-tcp-stream? ch)
             (let ((seen-gen (if io-gens (vector-ref io-gens (vector-ref reg 2)) -1)))
               (if (%io-sel-register! (%ftcps-sched ch) (%ftcps-fd ch) #f seen-gen (%ftcps-closed ch) entry)
                   (loop (cdr rs) (cons reg done))
                   done)))
            ((fiber-tcp-listener? ch)
             (let ((seen-gen (if io-gens (vector-ref io-gens (vector-ref reg 2)) -1)))
               (if (%io-sel-register! (%ftcpl-sched ch) (%ftcpl-fd ch) #f seen-gen (%ftcpl-closed ch) entry)
                   (loop (cdr rs) (cons reg done))
                   done)))
            ((fiber-udp-socket? ch)
             (let ((seen-gen (if io-gens (vector-ref io-gens (vector-ref reg 2)) -1)))
               (if (%io-sel-register! (%fudp-sched ch) (%fudp-fd ch) #f seen-gen (%fudp-closed ch) entry)
                   (loop (cdr rs) (cons reg done))
                   done)))
            ((fiber-unix-stream? ch)
             (let ((seen-gen (if io-gens (vector-ref io-gens (vector-ref reg 2)) -1)))
               (if (%io-sel-register! (%funixs-sched ch) (%funixs-fd ch) #f seen-gen (%funixs-closed ch) entry)
                   (loop (cdr rs) (cons reg done))
                   done)))
            ((fiber-unix-listener? ch)
             (let ((seen-gen (if io-gens (vector-ref io-gens (vector-ref reg 2)) -1)))
               (if (%io-sel-register! (%funixl-sched ch) (%funixl-fd ch) #f seen-gen (%funixl-closed ch) entry)
                   (loop (cdr rs) (cons reg done))
                   done)))
            ((fiber-fd-stream? ch)
             (let ((seen-gen (if io-gens (vector-ref io-gens (vector-ref reg 2)) -1)))
               (if (%io-sel-register! (%ffds-sched ch) (%ffds-fd ch) #f seen-gen (%ffds-closed ch) entry)
                   (loop (cdr rs) (cons reg done))
                   done)))
            ((fiber-stream-reader? ch)
             (let ((seen-gen (if io-gens (vector-ref io-gens (vector-ref reg 2)) -1)))
               (if (and (fx= (%fxatom-load-acq (%fstrr-fd-closed ch)) 0)
                        (%io-sel-register! (%fstrr-sched ch) (%fstrr-fd ch) #f seen-gen (%fstrr-half-closed ch) entry))
                   (loop (cdr rs) (cons reg done))
                   done)))
            ((fiber-unbounded-channel? ch)
             (let ((lock (%uch-rx-lock ch)))
               (%spin-lock! lock)
               (%uch-sel-rx-set! ch (cons entry (%uch-sel-rx ch)))
               (%uch-set-rx-wait-bit! (%uch-state ch))
               (%spin-unlock! lock))
             (loop (cdr rs) (cons reg done)))
            ((fiber-oneshot? ch)
             (%oneshot-sel-register-c! ch entry)
             (loop (cdr rs) (cons reg done)))
            ((fiber-watch-receiver? ch)
             (let* ((w (%fwrx-watch ch))
                    (slock (%fwatch-sel-lock w))
                    (scnt (%fwatch-sel-cnt w)))
               (%spin-lock! slock)
               (%fwatch-sel-rx-set! w (cons entry (%fwatch-sel-rx w)))
               (%fxatom-set-seq! scnt (fx+ (##vector-ref scnt 0) 1))
               (%spin-unlock! slock))
             (loop (cdr rs) (cons reg done)))
            ((fiber-broadcast-receiver? ch)
             (let* ((bc (%fbcrx-bc ch))
                    (slock (%fbc-sel-lock bc))
                    (scnt (%fbc-sel-cnt bc)))
               (%spin-lock! slock)
               (%fbc-sel-rx-set! bc (cons entry (%fbc-sel-rx bc)))
               (%fxatom-set-seq! scnt (fx+ (##vector-ref scnt 0) 1))
               (%spin-unlock! slock))
             (loop (cdr rs) (cons reg done)))
            ((fiber-cancel-token? ch)
             (let ((lock (%fctok-lock ch)))
               (%spin-lock! lock)
               (%fctok-sel-rx-set! ch (cons entry (%fctok-sel-rx ch)))
               (%spin-unlock! lock))
             (loop (cdr rs) (cons reg done)))
            ((fiber-task? ch)
             (let ((lock (%ftask-lock ch)))
               (%spin-lock! lock)
               (%ftask-sel-rx-set! ch (cons entry (%ftask-sel-rx ch)))
               (%spin-unlock! lock))
             (loop (cdr rs) (cons reg done)))
            ((fiber-promise? ch)
             (let ((lock (%fprom-lock ch)))
               (%spin-lock! lock)
               (%fprom-sel-rx-set! ch (cons entry (%fprom-sel-rx ch)))
               (%spin-unlock! lock))
             (loop (cdr rs) (cons reg done)))
            ((fiber-latch? ch)
             (let ((lock (%flatch-lock ch)))
               (%spin-lock! lock)
               (%flatch-sel-rx-set! ch (cons entry (%flatch-sel-rx ch)))
               (%spin-unlock! lock))
             (loop (cdr rs) (cons reg done)))
            ((fiber-join-set? ch)
             (let ((lock (%fjs-lock ch)))
               (%spin-lock! lock)
               (%fjs-sel-rx-set! ch (cons entry (%fjs-sel-rx ch)))
               (%spin-unlock! lock))
             (loop (cdr rs) (cons reg done)))
            ((fiber-ticker? ch)
             (let* ((tch (%ftick-ch ch))
                    (lock (%ch-lock tch))
                    (rxw (%ch-rx-waiters tch)))
               (%spin-lock! lock)
               (%ch-sel-recv-waiters-set! tch (cons entry (%ch-sel-recv-waiters tch)))
               (%fxatom-set-seq! rxw (fx+ (##vector-ref rxw 0) 1))
               (%ch-set-rx-wait-bit! tch)
               (%spin-unlock! lock))
             (loop (cdr rs) (cons reg done)))
            ((fiber-notify? ch)
             (let ((lock (%fnot-lock ch))
                   (st (%fnot-state ch)))
               (%spin-lock! lock)
               (let lp ()
                 (let ((s (%fxatom-load-acq st)))
                   (cond
                     ((fx= s 0)
                      (if (fx= (%fxatom-cas-seq! st 0 2) 0)
                          (%fnot-sel-rx-set! ch (cons entry (%fnot-sel-rx ch)))
                          (lp)))
                     ((fx= s 2)
                      (%fnot-sel-rx-set! ch (cons entry (%fnot-sel-rx ch))))
                     (else #!void))))
               (%spin-unlock! lock))
             (loop (cdr rs) (cons reg done)))
            (else
             (loop (cdr rs) (cons reg done))))))))

;; Remove `entry` from every channel in `regs` where it is still linked,
;; decrementing rx-waiters / tx-waiters, clearing stale channel wait bits
;; when no direct or select waiters remain, or restoring oneshot EMPTY(0).
;; Fast-paths `fiber-channel?` first.
(define (%select-unregister-all! regs entry)
  (let loop ((rs regs))
    (if (pair? rs)
        (let* ((reg (car rs))
               (kind (vector-ref reg 0))
               (ch (vector-ref reg 1)))
          (cond
            ((fiber-channel? ch)
             (let ((lock (%ch-lock ch)))
               (%spin-lock! lock)
               (if (eq? kind 'recv)
                   (begin
                     (let rm ((cur (%ch-sel-recv-waiters ch)) (prev #f))
                       (cond
                         ((null? cur) #!void)
                         ((eq? (car cur) entry)
                          (if prev
                              (set-cdr! prev (cdr cur))
                              (%ch-sel-recv-waiters-set! ch (cdr cur)))
                          (let ((rxw (%ch-rx-waiters ch)))
                            (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))))
                         (else (rm (cdr cur) cur))))
                     (if (and (%wq-empty? (%ch-recv-waiters ch))
                              (null? (%ch-sel-recv-waiters ch))
                              (not (##vector-ref (%ch-rx-waiters ch) 1))
                              (not (##vector-ref (%ch-rx-waiters ch) 2)))
                         (begin
                           (%ch-clear-rx-wait-bit! ch)
                           (if (or (##vector-ref (%ch-rx-waiters ch) 1)
                                   (##vector-ref (%ch-rx-waiters ch) 2))
                               (%ch-set-rx-wait-bit! ch)))))
                   (begin
                     (let rm ((cur (%ch-sel-send-waiters ch)) (prev #f))
                       (cond
                         ((null? cur) #!void)
                         ((eq? (car cur) entry)
                          (if prev
                              (set-cdr! prev (cdr cur))
                              (%ch-sel-send-waiters-set! ch (cdr cur)))
                          (let ((txw (%ch-tx-waiters ch)))
                            (%fxatom-set-seq! txw (fx- (##vector-ref txw 0) 1))))
                         (else (rm (cdr cur) cur))))
                     (if (and (%wq-empty? (%ch-send-waiters ch))
                              (null? (%ch-sel-send-waiters ch))
                              (not (##vector-ref (%ch-tx-waiters ch) 1)))
                         (begin
                           (%ch-clear-tx-wait-bit! ch)
                           (if (##vector-ref (%ch-tx-waiters ch) 1)
                               (%ch-set-tx-wait-bit! ch))))))
               (%spin-unlock! lock)))
            ((fiber-tcp-stream? ch)
             (%io-sel-unregister! (%ftcps-sched ch) (%ftcps-fd ch) #f entry))
            ((fiber-tcp-listener? ch)
             (%io-sel-unregister! (%ftcpl-sched ch) (%ftcpl-fd ch) #f entry))
            ((fiber-udp-socket? ch)
             (%io-sel-unregister! (%fudp-sched ch) (%fudp-fd ch) #f entry))
            ((fiber-unix-stream? ch)
             (%io-sel-unregister! (%funixs-sched ch) (%funixs-fd ch) #f entry))
            ((fiber-unix-listener? ch)
             (%io-sel-unregister! (%funixl-sched ch) (%funixl-fd ch) #f entry))
            ((fiber-fd-stream? ch)
             (%io-sel-unregister! (%ffds-sched ch) (%ffds-fd ch) #f entry))
            ((fiber-stream-reader? ch)
             (%io-sel-unregister! (%fstrr-sched ch) (%fstrr-fd ch) #f entry))
            ((fiber-unbounded-channel? ch)
             (let ((lock (%uch-rx-lock ch)))
               (%spin-lock! lock)
               (let rm ((cur (%uch-sel-rx ch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%uch-sel-rx-set! ch (cdr cur))))
                   (else (rm (cdr cur) cur))))
               (if (and (not (%uch-rx-head ch)) (null? (%uch-sel-rx ch)))
                   (%uch-clear-rx-wait-bit! (%uch-state ch)))
               (%spin-unlock! lock)))
            ((fiber-oneshot? ch)
             (%oneshot-sel-unregister-c! ch entry))
            ((fiber-watch-receiver? ch)
             (let* ((w (%fwrx-watch ch))
                    (slock (%fwatch-sel-lock w))
                    (scnt (%fwatch-sel-cnt w)))
               (%spin-lock! slock)
               (let rm ((cur (%fwatch-sel-rx w)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%fwatch-sel-rx-set! w (cdr cur)))
                    (%fxatom-set-seq! scnt (fx- (##vector-ref scnt 0) 1)))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! slock)))
            ((fiber-broadcast-receiver? ch)
             (let* ((bc (%fbcrx-bc ch))
                    (slock (%fbc-sel-lock bc))
                    (scnt (%fbc-sel-cnt bc)))
               (%spin-lock! slock)
               (let rm ((cur (%fbc-sel-rx bc)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%fbc-sel-rx-set! bc (cdr cur)))
                    (%fxatom-set-seq! scnt (fx- (##vector-ref scnt 0) 1)))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! slock)))
            ((fiber-cancel-token? ch)
             (let ((lock (%fctok-lock ch)))
               (%spin-lock! lock)
               (let rm ((cur (%fctok-sel-rx ch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%fctok-sel-rx-set! ch (cdr cur))))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! lock)))
            ((fiber-task? ch)
             (let ((lock (%ftask-lock ch)))
               (%spin-lock! lock)
               (let rm ((cur (%ftask-sel-rx ch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%ftask-sel-rx-set! ch (cdr cur))))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! lock)))
            ((fiber-promise? ch)
             (let ((lock (%fprom-lock ch)))
               (%spin-lock! lock)
               (let rm ((cur (%fprom-sel-rx ch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%fprom-sel-rx-set! ch (cdr cur))))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! lock)))
            ((fiber-latch? ch)
             (let ((lock (%flatch-lock ch)))
               (%spin-lock! lock)
               (let rm ((cur (%flatch-sel-rx ch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%flatch-sel-rx-set! ch (cdr cur))))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! lock)))
            ((fiber-join-set? ch)
             (let ((lock (%fjs-lock ch)))
               (%spin-lock! lock)
               (let rm ((cur (%fjs-sel-rx ch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%fjs-sel-rx-set! ch (cdr cur))))
                   (else (rm (cdr cur) cur))))
               (%spin-unlock! lock)))
            ((fiber-ticker? ch)
             (let* ((tch (%ftick-ch ch))
                    (lock (%ch-lock tch)))
               (%spin-lock! lock)
               (let rm ((cur (%ch-sel-recv-waiters tch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%ch-sel-recv-waiters-set! tch (cdr cur)))
                    (let ((rxw (%ch-rx-waiters tch)))
                      (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))))
                   (else (rm (cdr cur) cur))))
               (if (and (%wq-empty? (%ch-recv-waiters tch))
                        (null? (%ch-sel-recv-waiters tch))
                        (not (##vector-ref (%ch-rx-waiters tch) 1))
                        (not (##vector-ref (%ch-rx-waiters tch) 2)))
                   (begin
                     (%ch-clear-rx-wait-bit! tch)
                     (if (or (##vector-ref (%ch-rx-waiters tch) 1)
                             (##vector-ref (%ch-rx-waiters tch) 2))
                         (%ch-set-rx-wait-bit! tch))))
               (%spin-unlock! lock)))
            ((fiber-notify? ch)
             (let ((lock (%fnot-lock ch))
                   (st (%fnot-state ch)))
               (%spin-lock! lock)
               (let rm ((cur (%fnot-sel-rx ch)) (prev #f))
                 (cond
                   ((null? cur) #!void)
                   ((eq? (car cur) entry)
                    (if prev
                        (set-cdr! prev (cdr cur))
                        (%fnot-sel-rx-set! ch (cdr cur))))
                   (else (rm (cdr cur) cur))))
               (if (and (not (%fnot-head ch))
                        (null? (%fnot-sel-rx ch))
                        (fx= (%fxatom-load-acq st) 2))
                   (%fxatom-set-seq! st 0))
               (%spin-unlock! lock))))
          (loop (cdr rs))))))

;; Direct single-channel 4-state Dekker timed park for fiber-recv-timeout!
;; and fiber-send-timeout! (zero ops-vec / regs-list / call-with-values overhead).
(define (%ch-single-unregister! ch send? entry)
  (let ((lock (%ch-lock ch)))
    (%spin-lock! lock)
    (if send?
        (begin
          (let rm ((cur (%ch-sel-send-waiters ch)) (prev #f))
            (cond
              ((null? cur) #!void)
              ((eq? (car cur) entry)
               (if prev
                   (set-cdr! prev (cdr cur))
                   (%ch-sel-send-waiters-set! ch (cdr cur)))
               (let ((txw (%ch-tx-waiters ch)))
                 (%fxatom-set-seq! txw (fx- (##vector-ref txw 0) 1))))
              (else (rm (cdr cur) cur))))
          (if (and (%wq-empty? (%ch-send-waiters ch))
                   (null? (%ch-sel-send-waiters ch))
                   (not (##vector-ref (%ch-tx-waiters ch) 1)))
              (begin
                (%ch-clear-tx-wait-bit! ch)
                (if (##vector-ref (%ch-tx-waiters ch) 1)
                    (%ch-set-tx-wait-bit! ch)))))
        (begin
          (let rm ((cur (%ch-sel-recv-waiters ch)) (prev #f))
            (cond
              ((null? cur) #!void)
              ((eq? (car cur) entry)
               (if prev
                   (set-cdr! prev (cdr cur))
                   (%ch-sel-recv-waiters-set! ch (cdr cur)))
               (let ((rxw (%ch-rx-waiters ch)))
                 (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))))
              (else (rm (cdr cur) cur))))
          (if (and (%wq-empty? (%ch-recv-waiters ch))
                   (null? (%ch-sel-recv-waiters ch))
                   (not (##vector-ref (%ch-rx-waiters ch) 1))
                   (not (##vector-ref (%ch-rx-waiters ch) 2)))
              (begin
                (%ch-clear-rx-wait-bit! ch)
                (if (or (##vector-ref (%ch-rx-waiters ch) 1)
                        (##vector-ref (%ch-rx-waiters ch) 2))
                    (%ch-set-rx-wait-bit! ch))))))
    (%spin-unlock! lock)))

;; Pop and claim the first live 5-state timed rendezvous entry (vector?) from
;; ch's sel-send-waiters (send-list? = #t) or sel-recv-waiters (send-list? = #f).
;; Must be called under ch.lock. Returns (cons fk-or-'early entry) or #f.
(define (%ch-unbuf-pop-timed-locked! ch send-list?)
  (let lp ((cur (if send-list? (%ch-sel-send-waiters ch) (%ch-sel-recv-waiters ch)))
           (prev #f))
    (cond
      ((null? cur) #f)
      ((vector? (car cur))
       (let ((e (car cur))
             (nxt (cdr cur)))
         (if prev
             (set-cdr! prev nxt)
             (if send-list?
                 (%ch-sel-send-waiters-set! ch nxt)
                 (%ch-sel-recv-waiters-set! ch nxt)))
         (let ((wc (if send-list? (%ch-tx-waiters ch) (%ch-rx-waiters ch))))
           (%fxatom-set-seq! wc (fx- (##vector-ref wc 0) 1)))
         (let ((c (%timed-entry-claim! e)))
           (if c
               (cons c e)
               (lp nxt prev)))))
      (else (lp (cdr cur) cur)))))

;; Unbuffered (cap == 0) direct timed send park continuation:
;; entry = #(est fk #f val); on handoff returns #t, on close returns %CH-RETRY, on timeout #f.
(define (%ch-unbuf-park-send-timeout-on-sched! ctx raw-k args)
  (let* ((ch (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (val (vector-ref info 0))
         (entry (vector-ref info 1))
         (deadline (vector-ref info 2))
         (tbox (vector-ref info 3))
         (est (vector-ref entry 0))
         (lock (%ch-lock ch))
         (rwq (%ch-recv-waiters ch))
         (parked? #f)
         (direct-res #f)
         (wake-rk #f)
         (wake-sel #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (cond
      ((%ch-closed-seq? ch)
       (set! direct-res %CH-RETRY))
      ((not (%wq-empty? rwq))
       (set! wake-rk (%wq-pop! rwq))
       (set! direct-res #t))
      (else
       (let ((hit (%ch-unbuf-pop-timed-locked! ch #f)))
         (if hit
             (let ((c (car hit))
                   (e2 (cdr hit)))
               (if (eq? c 'early)
                   (vector-set! e2 3 val)
                   (set! wake-rk c))
               (set! direct-res #t))
             (begin
               (%ch-sel-send-waiters-set! ch (cons entry (%ch-sel-send-waiters ch)))
               (let ((txw (%ch-tx-waiters ch)))
                 (%fxatom-set-seq! txw (fx+ (##vector-ref txw 0) 1)))
               (let ((sr (%ch-sel-recv-waiters ch)))
                 (if (and (pair? sr) (pair? (car sr)))
                     (begin
                       (set! wake-sel (car sr))
                       (%ch-sel-recv-waiters-set! ch (cdr sr))
                       (let ((rxw (%ch-rx-waiters ch)))
                         (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))))))
               (set! parked? #t))))))
    (%spin-unlock! lock)
    (if (not parked?)
        (begin
          (if wake-rk
              (begin
                (%fk-val-set! wake-rk val)
                (%wake-fk! wake-rk)))
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k direct-res))
        (begin
          (if wake-sel (%ch-sel-wake-entry! wake-sel))
          (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
            (set-car! tbox tn)
            (let ((prev (%fxatom-cas-seq! est 0 1)))
              (if (fx= prev 0)
                  (%sched-switch-next! ctx)
                  (begin
                    (%timer-cancel! tn)
                    (set-car! tbox #f)
                    (if (fx= prev 3)
                        (begin (%spin-lock! lock) (%spin-unlock! lock))
                        (%ch-single-unregister! ch #t entry))
                    (%free-fk! ctx fk)
                    (if tc (%set-tc! tc))
                    (%return-oneshot! raw-k
                      (if (fx= prev 3)
                          (if (eq? (vector-ref entry 3) %CH-RETRY) %CH-RETRY #t)
                          #f))))))))))

(define (%ch-unbuf-park-send-timeout-cont! raw-k ch info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %ch-unbuf-park-send-timeout-on-sched! ctx raw-k (cons ch info))))

;; Unbuffered (cap == 0) direct timed recv park continuation:
;; entry = #(est fk %CH-EMPTY #f); on handoff returns payload, on close #!eof, on timeout %CH-EMPTY.
(define (%ch-unbuf-park-recv-timeout-on-sched! ctx raw-k args)
  (let* ((ch (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (lock (%ch-lock ch))
         (swq (%ch-send-waiters ch))
         (parked? #f)
         (direct-res %CH-EMPTY)
         (wake-sk #f)
         (wake-sel #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (cond
      ((not (%wq-empty? swq))
       (let ((sk (%wq-pop! swq)))
         (set! direct-res (%fk-val sk))
         (set! wake-sk sk)))
      (else
       (let ((hit (%ch-unbuf-pop-timed-locked! ch #t)))
         (if hit
             (let ((c (car hit))
                   (e2 (cdr hit)))
               (set! direct-res (vector-ref e2 3))
               (if (eq? c 'early)
                   (vector-set! e2 3 #t)
                   (set! wake-sk c)))
             (if (%ch-closed-seq? ch)
                 (set! direct-res #!eof)
                 (begin
                   (%ch-sel-recv-waiters-set! ch (cons entry (%ch-sel-recv-waiters ch)))
                   (let ((rxw (%ch-rx-waiters ch)))
                     (%fxatom-set-seq! rxw (fx+ (##vector-ref rxw 0) 1)))
                   (let ((ss (%ch-sel-send-waiters ch)))
                     (if (and (pair? ss) (pair? (car ss)))
                         (begin
                           (set! wake-sel (car ss))
                           (%ch-sel-send-waiters-set! ch (cdr ss))
                           (let ((txw (%ch-tx-waiters ch)))
                             (%fxatom-set-seq! txw (fx- (##vector-ref txw 0) 1))))))
                   (set! parked? #t)))))))
    (%spin-unlock! lock)
    (if (not parked?)
        (begin
          (if wake-sk
              (begin
                (%fk-val-set! wake-sk #t)
                (%wake-fk! wake-sk)))
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k direct-res))
        (begin
          (if wake-sel (%ch-sel-wake-entry! wake-sel))
          (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
            (set-car! tbox tn)
            (let ((prev (%fxatom-cas-seq! est 0 1)))
              (if (fx= prev 0)
                  (%sched-switch-next! ctx)
                  (begin
                    (%timer-cancel! tn)
                    (set-car! tbox #f)
                    (if (fx= prev 3)
                        (begin (%spin-lock! lock) (%spin-unlock! lock))
                        (%ch-single-unregister! ch #f entry))
                    (%free-fk! ctx fk)
                    (if tc (%set-tc! tc))
                    (%return-oneshot! raw-k
                      (if (fx= prev 3)
                          (let ((v (vector-ref entry 3)))
                            (if (eq? v %CH-RETRY) #!eof v))
                          %CH-EMPTY))))))))))

(define (%ch-unbuf-park-recv-timeout-cont! raw-k ch info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %ch-unbuf-park-recv-timeout-on-sched! ctx raw-k (cons ch info))))

(define (%ch-single-park-timeout-on-sched! ctx raw-k args)
  (let* ((ch (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (send? (vector-ref info 0))
         (entry (vector-ref info 1))
         (deadline (vector-ref info 2))
         (tbox (vector-ref info 3))
         (state (car entry))
         (lock (%ch-lock ch)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (set-cdr! entry fk)
    (%spin-lock! lock)
    (if send?
        (let ((txw (%ch-tx-waiters ch)))
          (%ch-sel-send-waiters-set! ch (cons entry (%ch-sel-send-waiters ch)))
          (%fxatom-set-seq! txw (fx+ (##vector-ref txw 0) 1))
          (%ch-set-tx-wait-bit! ch))
        (let ((rxw (%ch-rx-waiters ch)))
          (%ch-sel-recv-waiters-set! ch (cons entry (%ch-sel-recv-waiters ch)))
          (%fxatom-set-seq! rxw (fx+ (##vector-ref rxw 0) 1))
          (%ch-set-rx-wait-bit! ch)))
    (%spin-unlock! lock)
    (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'select entry)))
      (set-car! tbox tn)
      (%seq-cst-fence!)
      (let ((ready? (if send?
                        (or (%ch-closed-seq? ch) (%select-reg-ready? 'send ch))
                        (%select-reg-ready? 'recv ch))))
        (if ready?
            (begin
              (%fxatom-set-seq! state 3)
              (%timer-cancel! tn)
              (set-car! tbox #f)
              (%ch-single-unregister! ch send? entry)
              (%free-fk! ctx fk)
              (if tc (%set-tc! tc))
              (%return-oneshot! raw-k 'aborted))
            (if (fx= (%fxatom-cas-seq! state 0 1) 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (%ch-single-unregister! ch send? entry)
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k 'aborted))))))))

(define (%ch-single-park-timeout-cont! raw-k ch info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %ch-single-park-timeout-on-sched! ctx raw-k (cons ch info))))

;; Multi-channel Dekker park continuation (4-state protocol):
;;   0 = REGISTERING  (registering across channels; wakers transition 0 -> 3 without waking fk)
;;   1 = PARKED       (all registrations complete; wakers CAS 1 -> 2 and call %wake-fk!)
;;   2 = CLAIMED      (fk woken exactly once)
;;   3 = EARLY_SIGNAL (signaled during registration; this fiber aborts & unregisters cleanly)
;; `park-info` is either #f (no timeout, no I/O) or #(deadline tnode io-gens).
(define (%select-park-on-sched! ctx raw-k args)
  (let* ((regs (vector-ref args 0))
         (entry (vector-ref args 1))
         (park-info (vector-ref args 2))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (state (car entry))
         (deadline (and park-info (vector-ref park-info 0)))
         (io-gens (and park-info (vector-ref park-info 2))))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (set-cdr! entry fk)
    (let ((reg-res (%select-register-all! regs entry io-gens)))
      (if (not (eq? reg-res #t))
          ;; Zero-syscall edge-epoch Dekker early abort: unregister ONLY the prefix
          ;; arms that registered before the ready/closed FD, skipping timer & switch.
          (begin
            (%fxatom-set-seq! state 3)
            (if (pair? reg-res)
                (%select-unregister-all! reg-res entry))
            (%free-fk! ctx fk)
            (if tc (%set-tc! tc))
            (%return-oneshot! raw-k 'aborted))
          (begin
            (if deadline
                (vector-set! park-info 1 (%timer-schedule! (%wctx-sched ctx) deadline 'select entry)))
            (%seq-cst-fence!)
            (let rchk ((rs regs))
              (cond
                ((null? rs)
                 (if (and deadline (>= (real-time) deadline))
                     (begin
                       (%fxatom-set-seq! state 3)
                       (let ((tn (vector-ref park-info 1)))
                         (if tn
                             (begin
                               (%timer-cancel! tn)
                               (vector-set! park-info 1 #f))))
                       (%select-unregister-all! regs entry)
                       (%free-fk! ctx fk)
                       (if tc (%set-tc! tc))
                       (%return-oneshot! raw-k 'aborted))
                     ;; Transition REGISTERING (0) -> PARKED (1). If a channel, I/O poller,
                     ;; or timer already set EARLY_SIGNAL (3) during registration, abort directly.
                     (if (fx= (%fxatom-cas-seq! state 0 1) 0)
                         (%sched-switch-next! ctx)
                         (begin
                           (if park-info
                               (let ((tn (vector-ref park-info 1)))
                                 (if tn
                                     (begin
                                       (%timer-cancel! tn)
                                       (vector-set! park-info 1 #f)))))
                           (%select-unregister-all! regs entry)
                           (%free-fk! ctx fk)
                           (if tc (%set-tc! tc))
                           (%return-oneshot! raw-k 'aborted)))))
                ((%select-reg-ready? (vector-ref (car rs) 0) (vector-ref (car rs) 1))
                 ;; Still in REGISTERING (0) or EARLY_SIGNAL (3) — no waker can call %wake-fk!
                 (%fxatom-set-seq! state 3)
                 (if park-info
                     (let ((tn (vector-ref park-info 1)))
                       (if tn
                           (begin
                             (%timer-cancel! tn)
                             (vector-set! park-info 1 #f)))))
                 (%select-unregister-all! regs entry)
                 (%free-fk! ctx fk)
                 (if tc (%set-tc! tc))
                 (%return-oneshot! raw-k 'aborted))
                (else
                 (rchk (cdr rs))))))))))

(define (%select-park-cont! raw-k regs entry park-info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %select-park-on-sched! ctx raw-k
     (vector regs entry park-info))))

;; Fair rotating non-blocking poll across ops vector of length n (0 <= start < n).
;; When `io-gens` is non-#f, snapshots each TCP endpoint's C-slab readiness epoch
;; BEFORE the non-blocking accept/read syscall for zero-syscall Dekker parking.
;; Returns (values idx val) on hit, or (values -1 %SEL-EMPTY) if none ready.
(define (%select-try-poll! ops-vec n start io-gens)
  (let ((last (fx- n 1)))
    (let loop ((step 0) (idx start))
      (if (fx= step n)
          (values -1 %SEL-EMPTY)
          (let* ((op (vector-ref ops-vec idx))
                 (kind (car op))
                 (next-idx (if (fx= idx last) 0 (fx+ idx 1))))
            (if (eq? kind 'recv)
                (let ((ch (cdr op)))
                  (if io-gens
                      (cond
                        ((fiber-tcp-stream? ch)
                         (vector-set! io-gens idx (%io-peek-gen-acq (%ftcps-sched ch) (%ftcps-fd ch) #f)))
                        ((fiber-tcp-listener? ch)
                         (vector-set! io-gens idx (%io-peek-gen-acq (%ftcpl-sched ch) (%ftcpl-fd ch) #f)))
                        ((fiber-udp-socket? ch)
                         (vector-set! io-gens idx (%io-peek-gen-acq (%fudp-sched ch) (%fudp-fd ch) #f)))
                        ((fiber-unix-stream? ch)
                         (vector-set! io-gens idx (%io-peek-gen-acq (%funixs-sched ch) (%funixs-fd ch) #f)))
                        ((fiber-unix-listener? ch)
                         (vector-set! io-gens idx (%io-peek-gen-acq (%funixl-sched ch) (%funixl-fd ch) #f)))
                        ((fiber-fd-stream? ch)
                         (vector-set! io-gens idx (%io-peek-gen-acq (%ffds-sched ch) (%ffds-fd ch) #f)))
                        ((fiber-stream-reader? ch)
                         (vector-set! io-gens idx (%io-peek-gen-acq (%fstrr-sched ch) (%fstrr-fd ch) #f)))))
                  (let ((v (%select-try-recv! ch %SEL-EMPTY)))
                    (if (not (eq? v %SEL-EMPTY))
                        (values idx v)
                        (loop (fx+ step 1) next-idx))))
                (let* ((ch (cadr op))
                       (val (caddr op)))
                  (if (fiber-try-send! ch val)
                      (values idx #t)
                      (loop (fx+ step 1) next-idx)))))))))

;; Build deduplicated #(kind ch idx) registration list lazily (only when parking).
(define (%select-build-regs ops-vec n)
  (let loop ((i 0) (regs '()))
    (if (fx= i n)
        regs
        (let* ((op (vector-ref ops-vec i))
               (kind (car op))
               (ch (if (eq? kind 'recv) (cdr op) (cadr op))))
          (let dup ((rs regs))
            (cond
              ((null? rs) (loop (fx+ i 1) (cons (vector kind ch i) regs)))
              ((and (eq? (vector-ref (car rs) 0) kind)
                    (eq? (vector-ref (car rs) 1) ch))
               (loop (fx+ i 1) regs))
              (else (dup (cdr rs)))))))))

;; Procedural multi-channel select (fair rotating by default, or priority-biased):
;;   ops: list of `(cons 'recv ch)` or `(list 'send ch val)`
;;   default-thunk (optional): invoked when no op is immediately ready
;;   timeout-secs (optional): non-negative real timeout in seconds
;;   timeout-thunk (optional): invoked when timeout expires (defaults to (values -2 #f))
;;   biased? (optional): when #t, always polls arms strictly in declaration order 0..n-1
;; Returns `(values idx val)` for the winning op (or default/timeout thunk result).
(define (fiber-select-ops ops
                          #!optional
                          (default-thunk #f)
                          (timeout-secs #f)
                          (timeout-thunk #f)
                          (biased? #f))
  (if (and default-thunk (not (procedure? default-thunk)))
      (error "fiber-select-ops: default-thunk must be a procedure or #f" default-thunk))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-select-ops: timeout-secs must be a non-negative real or #f" timeout-secs))
  (if (and timeout-thunk (not (procedure? timeout-thunk)))
      (error "fiber-select-ops: timeout-thunk must be a procedure or #f" timeout-thunk))
  (if (and default-thunk timeout-secs)
      (error "fiber-select-ops: cannot specify both default and timeout"))
  (if (null? ops)
      (cond
        (default-thunk (default-thunk))
        (timeout-secs
         (fiber-sleep! timeout-secs)
         (if timeout-thunk (timeout-thunk) (values -2 #f)))
        (else
         (error "fiber-select-ops: empty ops list without default or timeout")))
      ;; Validate ops and build compact vector (regs built lazily only on park)
      (let* ((n (length ops))
             (ops-vec (make-vector n #f))
             (has-io? #f))
        (let vloop ((xs ops) (i 0))
          (if (pair? xs)
              (let ((op (car xs)))
                (if (not (pair? op))
                    (error "fiber-select-ops: invalid op descriptor" op))
                (let ((kind (car op)))
                  (cond
                    ((eq? kind 'recv)
                     (let ((ch (cdr op)))
                       (cond
                         ((or (fiber-tcp-listener? ch)
                              (fiber-tcp-stream? ch)
                              (fiber-udp-socket? ch)
                              (fiber-unix-listener? ch)
                              (fiber-unix-stream? ch)
                              (fiber-fd-stream? ch)
                              (fiber-stream-reader? ch))
                          (set! has-io? #t))
                         ((and (not (fiber-channel? ch))
                               (not (fiber-unbounded-channel? ch))
                               (not (fiber-oneshot? ch))
                               (not (fiber-watch-receiver? ch))
                               (not (fiber-broadcast-receiver? ch))
                               (not (fiber-cancel-token? ch))
                               (not (fiber-task? ch))
                               (not (fiber-promise? ch))
                               (not (fiber-latch? ch))
                               (not (fiber-join-set? ch))
                               (not (fiber-ticker? ch))
                               (not (fiber-notify? ch)))
                          (error "fiber-select-ops: recv op expected selectable endpoint" ch)))
                       (vector-set! ops-vec i op)))
                    ((eq? kind 'send)
                     (if (not (and (pair? (cdr op)) (pair? (cddr op)) (null? (cdddr op))))
                         (error "fiber-select-ops: send op must be (list 'send ch val)" op))
                     (let ((ch (cadr op)))
                       (if (not (fiber-channel? ch))
                           (error "fiber-select-ops: send op expected fiber-channel" ch))
                       (vector-set! ops-vec i op)))
                    (else
                     (error "fiber-select-ops: unknown op kind (expected 'recv or 'send)" kind))))
                (vloop (cdr xs) (fx+ i 1)))))
        (let ((start (if biased? 0 (%select-fast-start n)))
              (io-gens (if has-io? (make-vector n -1) #f)))
          ;; Fast path: single non-blocking poll pass (zero regs/timer/park allocation)
          (call-with-values
           (lambda () (%select-try-poll! ops-vec n start io-gens))
           (lambda (idx val)
             (if (fx>= idx 0)
                 (values idx val)
                 (cond
                   (default-thunk
                    (default-thunk))
                   ((and timeout-secs (<= timeout-secs 0))
                    (if timeout-thunk (timeout-thunk) (values -2 #f)))
                   (else
                    ;; Zero-lock micro-re-poll before paying multi-lock Dekker registration
                    ;; (skipped for async I/O endpoints to avoid wasted EAGAIN syscalls).
                    (let spin ((sp 0))
                      (if (and (not has-io?) (fx< sp 4) (%worker-ctx? (%carrier-wctx)))
                          (begin
                            (%idle-pause-c! sp)
                            (call-with-values
                             (lambda () (%select-try-poll! ops-vec n (if biased? 0 (fxremainder (fx+ start sp 1) n)) #f))
                             (lambda (sidx sval)
                               (if (fx>= sidx 0)
                                   (values sidx sval)
                                   (spin (fx+ sp 1))))))
                          ;; Blocking path: lazily build deduplicated regs and park across endpoints
                          (let ((regs (%select-build-regs ops-vec n))
                                (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
                            (let ploop ((round 1) (aborts 0))
                              (let ((rstart (if biased? 0 (fxremainder (fx+ start round) n))))
                                (if (%worker-ctx? (%carrier-wctx))
                                    (let* ((entry (cons (%make-fxatom 0) #f))
                                           (park-info (if (or deadline io-gens) (vector deadline #f io-gens) #f))
                                           (res (##continuation-capture %select-park-cont! regs entry park-info)))
                                      (if park-info
                                          (let ((tn (vector-ref park-info 1)))
                                            (if tn
                                                (begin
                                                  (%timer-cancel! tn)
                                                  (vector-set! park-info 1 #f)))))
                                      (if (not (eq? res 'aborted))
                                          (%select-unregister-all! regs entry))
                                      (call-with-values
                                       (lambda () (%select-try-poll! ops-vec n rstart io-gens))
                                       (lambda (idx2 val2)
                                         (cond
                                           ((fx>= idx2 0) (values idx2 val2))
                                           ((and deadline (>= (real-time) deadline))
                                            (if timeout-thunk (timeout-thunk) (values -2 #f)))
                                           (else
                                            (let ((next-aborts (if (eq? res 'aborted) (fx+ aborts 1) 0)))
                                              (if (fx>= next-aborts 4)
                                                  (begin
                                                    (fiber-yield)
                                                    (ploop (fx+ round 1) 0))
                                                  (ploop (fx+ round 1) next-aborts))))))))
                                    (begin
                                      (thread-yield!)
                                      (call-with-values
                                       (lambda () (%select-try-poll! ops-vec n rstart io-gens))
                                       (lambda (idx2 val2)
                                         (cond
                                           ((fx>= idx2 0) (values idx2 val2))
                                           ((and deadline (>= (real-time) deadline))
                                            (if timeout-thunk (timeout-thunk) (values -2 #f)))
                                           (else
                                            (ploop (fx+ round 1) 0)))))))))))))))))))))

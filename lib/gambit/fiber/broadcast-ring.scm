;;;============================================================================

;;; File: "broadcast-ring.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Lock-Free Seqlock Ring & C Fast Paths for fiber-broadcast

;;;----------------------------------------------------------------------------
;;; Bounded Multi-Subscriber Broadcast Channel (fiber-broadcast)
;;;
;;; Power-of-2 bitmask ring buffer (`ring-cap >= cap`, `mask = ring-cap - 1`):
;;; producers never block on slow subscribers; lagging subscribers clamp safely
;;; to `[tail - cap]` with exact cumulative lag tracking, wait-free `closed?`
;;; and `len`, and zero condvar lock when no receivers are parked.

(define %FBC-EMPTY (list 'fbc-empty))
(define %FBC-RETRY (list 'fbc-retry))

(define-type fiber-broadcast
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000013
  constructor: %make-fiber-broadcast
  predicate: fiber-broadcast?
  (mtx      %fbc-mtx)
  (cv       %fbc-cv)
  (cap      %fbc-cap)                           ;; exact logical retention window >= 1
  (mask     %fbc-mask)                          ;; ring-cap - 1 (power-of-2 bitmask)
  (buf      %fbc-buf)                           ;; vector of size ring-cap
  (state    %fbc-state)                         ;; 128B-padded fxatom: (tail << 1) | closed
  (waiters  %fbc-waiters  %fbc-waiters-set!)    ;; fixnum non-fiber cv waiters parked under mtx
  (sel-lock %fbc-sel-lock)                      ;; fxatom spinlock for select & fiber waiter queues
  (sel-cnt  %fbc-sel-cnt)                       ;; fxatom count of parked select + fiber waiters (Dekker)
  (sel-rx   %fbc-sel-rx   %fbc-sel-rx-set!)     ;; list of 4-state fiber-select entries
  (seq      %fbc-seq)                           ;; per-slot seqlock vector: 0, (t<<1)|1 writing, (t+1)<<1 committed
  (wait-q   %fbc-wait-q   %fbc-wait-q-set!))    ;; list of parked fiber waiters (fk or timed-entry) under sel-lock

(define-type fiber-broadcast-receiver
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000014
  constructor: %make-fiber-broadcast-receiver
  predicate: fiber-broadcast-receiver?
  (bc     %fbcrx-bc)
  (next   %fbcrx-next   %fbcrx-next-set!)
  (lagged %fbcrx-lagged %fbcrx-lagged-set!))

(define (make-fiber-broadcast capacity)
  (if (or (not (fixnum? capacity)) (fx< capacity 1))
      (error "make-fiber-broadcast: expected positive fixnum capacity" capacity))
  (let ((ring-cap
         (let lp ((n 1))
           (if (fx< n capacity)
               (lp (fxarithmetic-shift-left n 1))
               n))))
    (%make-fiber-broadcast
     (make-fiber-mutex)
     (make-fiber-condvar)
     capacity
     (fx- ring-cap 1)
     (make-vector ring-cap #f)
     (%make-padded-fxatom 0)
     0
     (%make-fxatom 0)
     (%make-fxatom 0)
     '()
     (make-vector ring-cap 0)
     '())))

;; Seqlock writer helper (called while holding `bc.mtx`): publishes relaxed odd
;; seq (ordered before payload by the following release store), writes
;; GC/SATB-barriered payload with release semantics, then commits even seq.
(define (%fbc-write-slot-c! bc idx t val)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___idx = ___INT(___ARG2);
     ___WORD ___t = ___INT(___ARG3);
     ___SCMOBJ ___buf = ___f[5];
     ___SCMOBJ ___seq = ___f[11];
     ___VOLATILE ___WORD *___sp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR) + ___idx);
     ___WORD *___bp = ___BODY_AS(___buf, ___tVECTOR) + ___idx;
     ___atomic_word_store(___sp, ___FIX((___t << 1) | 1), 0);
     ___gc_atomic_slot_store_release(___ps, ___buf, ___bp, ___ARG4,
                                     ___EXT(___gc_write_barrier_slow),
                                     ___EXT(___gc_satb_barrier_val));
     ___atomic_word_store(___sp, ___FIX((___t + 1) << 1), 2);
     ___RESULT = ___VOID;"
    bc idx t val)
   (vector-set! (%fbc-buf bc) idx val)))

;; Fused single-C-call uncontended broadcast publish: acquires `bc.mtx` via
;; acquire CAS, publishes seqlock slot + `state`, checks waiters, unlocks `bc.mtx`,
;; executes Dekker seq_cst fence, and inspects `sel-cnt`.
;; Returns:
;;    0 : sent, unlocked, no waiters, no selects (done)
;;    1 : sent, unlocked, no waiters, sel-cnt > 0 (caller wakes selects)
;;    2 : sent, waiters > 0 (still holds mtx; caller broadcasts cv & unlocks)
;;    3 : sent, no waiters, unlock CAS contended (still holds mtx; caller runs %fmtx-unlock-checked!)
;;   -1 : mutex busy (not locked; caller runs generic locked path)
;;   -2 : broadcast closed (unlocked cleanly; caller raises closed error)
;;   -3 : broadcast closed & unlock CAS contended (still holds mtx; caller unlocks & raises)
(define (%fbc-send-fast-c! bc val)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___bf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___mf = ___BODY_AS(___bf[1], ___tSTRUCTURE);
     ___VOLATILE ___WORD *___mp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___mf[1], ___tVECTOR));
     if (___atomic_word_cas(___mp, ___FIX(0), ___FIX(1), 1) != ___FIX(0)) {
       ___RESULT = ___FIX(-1);
     } else {
       ___VOLATILE ___WORD *___stp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[6], ___tVECTOR));
       ___WORD ___s = ___INT(___atomic_word_load(___stp, 0));
       if ((___s & 1) != 0) {
         if (___atomic_word_cas(___mp, ___FIX(1), ___FIX(0), 2) == ___FIX(1)) {
           ___RESULT = ___FIX(-2);
         } else {
           ___RESULT = ___FIX(-3);
         }
       } else {
         ___WORD ___t = ___s >> 1;
         ___WORD ___idx = ___t & ___INT(___bf[4]);
         ___SCMOBJ ___buf = ___bf[5];
         ___SCMOBJ ___seq = ___bf[11];
         ___VOLATILE ___WORD *___sp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR) + ___idx);
         ___WORD *___bp = ___BODY_AS(___buf, ___tVECTOR) + ___idx;
         ___atomic_word_store(___sp, ___FIX((___t << 1) | 1), 0);
         ___gc_atomic_slot_store_release(___ps, ___buf, ___bp, ___ARG2,
                                         ___EXT(___gc_write_barrier_slow),
                                         ___EXT(___gc_satb_barrier_val));
         ___atomic_word_store(___sp, ___FIX((___t + 1) << 1), 2);
         ___atomic_word_store(___stp, ___FIX((___t + 1) << 1), 4);
         if (___INT(___bf[7]) > 0) {
           ___RESULT = ___FIX(2);
         } else if (___atomic_word_cas(___mp, ___FIX(1), ___FIX(0), 2) != ___FIX(1)) {
           ___RESULT = ___FIX(3);
         } else {
           ___atomic_fence_order(4);
           ___VOLATILE ___WORD *___scp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[9], ___tVECTOR));
           ___RESULT = (___INT(___atomic_word_load(___scp, 0)) > 0) ? ___FIX(1) : ___FIX(0);
         }
       }
     }"
    bc val)
   -1))

;; Lock-free per-slot seqlock single-item subscriber read:
;; returns payload, `#!eof` iff closed and drained, `empty-tag` iff open & caught up,
;; or `retry-tag` if 8 consecutive overwrite retries occurred (caller uses locked fallback).
(define (%fbc-try-read-lf-c! sub empty-tag retry-tag)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___sf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___bc = ___sf[1];
     ___WORD *___bf = ___BODY_AS(___bc, ___tSTRUCTURE);
     ___WORD ___cap  = ___INT(___bf[3]);
     ___WORD ___mask = ___INT(___bf[4]);
     ___SCMOBJ ___buf = ___bf[5];
     ___VOLATILE ___WORD *___stp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[6], ___tVECTOR));
     ___SCMOBJ ___seq = ___bf[11];
     ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
     ___WORD *___seq_p = ___BODY_AS(___seq, ___tVECTOR);
     ___SCMOBJ ___out = ___ARG3;
     int ___tries;
     for (___tries = 0; ___tries < 8; ___tries++) {
       ___WORD ___s = ___INT(___atomic_word_load(___stp, 1));
       ___WORD ___t = ___s >> 1;
       ___WORD ___oldest = (___t > ___cap) ? (___t - ___cap) : 0;
       ___WORD ___nxt = ___INT(___sf[2]);
       if (___nxt < ___oldest) {
         ___sf[3] = ___FIX(___INT(___sf[3]) + (___oldest - ___nxt));
         ___nxt = ___oldest;
         ___sf[2] = ___FIX(___nxt);
       }
       if (___nxt >= ___t) {
         ___out = ((___s & 1) != 0) ? ___EOF : ___ARG2;
         break;
       }
       ___WORD ___idx = ___nxt & ___mask;
       ___WORD ___exp = (___nxt + 1) << 1;
       ___VOLATILE ___WORD *___sp = ___CAST(___VOLATILE ___WORD*, ___seq_p + ___idx);
       ___WORD ___sq1 = ___INT(___atomic_word_load(___sp, 1));
       if (___sq1 != ___exp) continue;
       ___SCMOBJ ___v = ___gc_atomic_slot_load(___buf_p + ___idx, 1);
       ___WORD ___sq2 = ___INT(___atomic_word_load(___sp, 1));
       if (___sq2 == ___exp) {
         ___sf[2] = ___FIX(___nxt + 1);
         ___out = ___v;
         break;
       }
     }
     ___RESULT = ___out;"
    sub empty-tag retry-tag)
   retry-tag))

;; Bounded SMP micro-spin before condvar parking for blocking `fiber-broadcast-recv!`:
;; only spins when `num_workers > 1` and the current worker has no runnable work in
;; `lifo` or `dq`, bailing immediately if work arrives or `bc.state` advances/closes.
(define (%fbc-spin-read-lf-c! sub ctx empty-tag retry-tag)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
     ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
     ___SCMOBJ ___out = ___ARG3;
     if (___INT(___sch_f[1]) > 1 && ___ctx_f[6] == ___FAL) {
       ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
       ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
       ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
       if (___INT(___atomic_word_load(___dt_p, 0)) <= ___INT(___atomic_word_load(___dh_p, 0))) {
         ___WORD *___sf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
         ___SCMOBJ ___bc = ___sf[1];
         ___WORD *___bf = ___BODY_AS(___bc, ___tSTRUCTURE);
         ___VOLATILE ___WORD *___stp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[6], ___tVECTOR));
         ___WORD ___nxt0 = ___INT(___sf[2]);
         int ___ready = 0;
         int ___sp;
         for (___sp = 0; ___sp < 48; ___sp++) {
           ___WORD ___pmax = (___sp < 4) ? (((___WORD)1) << ___sp) : 16;
           ___WORD ___p;
           for (___p = 0; ___p < ___pmax; ___p++) {
#if defined(__aarch64__)
             __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
             __asm__ __volatile__(\"pause\");
#endif
           }
           ___WORD ___s0 = ___INT(___atomic_word_load(___stp, 0));
           if ((___s0 >> 1) > ___nxt0 || (___s0 & 1) != 0) {
             ___ready = 1;
             break;
           }
           if (___ctx_f[6] != ___FAL ||
               ___INT(___atomic_word_load(___dt_p, 0)) > ___INT(___atomic_word_load(___dh_p, 0))) {
             break;
           }
         }
         if (___ready) {
           ___WORD ___cap  = ___INT(___bf[3]);
           ___WORD ___mask = ___INT(___bf[4]);
           ___SCMOBJ ___buf = ___bf[5];
           ___SCMOBJ ___seq = ___bf[11];
           ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
           ___WORD *___seq_p = ___BODY_AS(___seq, ___tVECTOR);
           ___out = ___ARG4;
           int ___tries;
           for (___tries = 0; ___tries < 8; ___tries++) {
             ___WORD ___s = ___INT(___atomic_word_load(___stp, 1));
             ___WORD ___t = ___s >> 1;
             ___WORD ___oldest = (___t > ___cap) ? (___t - ___cap) : 0;
             ___WORD ___nxt = ___INT(___sf[2]);
             if (___nxt < ___oldest) {
               ___sf[3] = ___FIX(___INT(___sf[3]) + (___oldest - ___nxt));
               ___nxt = ___oldest;
               ___sf[2] = ___FIX(___nxt);
             }
             if (___nxt >= ___t) {
               ___out = ((___s & 1) != 0) ? ___EOF : ___ARG3;
               break;
             }
             ___WORD ___idx = ___nxt & ___mask;
             ___WORD ___exp = (___nxt + 1) << 1;
             ___VOLATILE ___WORD *___seqp = ___CAST(___VOLATILE ___WORD*, ___seq_p + ___idx);
             ___WORD ___sq1 = ___INT(___atomic_word_load(___seqp, 1));
             if (___sq1 != ___exp) continue;
             ___SCMOBJ ___v = ___gc_atomic_slot_load(___buf_p + ___idx, 1);
             ___WORD ___sq2 = ___INT(___atomic_word_load(___seqp, 1));
             if (___sq2 == ___exp) {
               ___sf[2] = ___FIX(___nxt + 1);
               ___out = ___v;
               break;
             }
           }
         }
       }
     }
     ___RESULT = ___out;"
    sub ctx empty-tag retry-tag)
   empty-tag))

;; Lock-free per-slot seqlock batched subscriber drain into `vec[start..start+len)`.
;; Returns: 1..len (drained count), 0 (open & empty), -2 (closed & drained -> #!eof),
;; or -1 (concurrent overwrite retry budget hit -> caller uses locked fallback).
(define (%fbc-try-read-batch-lf-c! sub vec start len)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___sf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___bc = ___sf[1];
     ___WORD *___bf = ___BODY_AS(___bc, ___tSTRUCTURE);
     ___WORD ___cap  = ___INT(___bf[3]);
     ___WORD ___mask = ___INT(___bf[4]);
     ___SCMOBJ ___buf = ___bf[5];
     ___VOLATILE ___WORD *___stp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[6], ___tVECTOR));
     ___SCMOBJ ___seq = ___bf[11];
     ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
     ___WORD *___seq_p = ___BODY_AS(___seq, ___tVECTOR);
     ___SCMOBJ ___vec = ___ARG2;
     ___WORD *___vec_p = ___BODY_AS(___vec, ___tVECTOR);
     ___WORD ___start = ___INT(___ARG3);
     ___WORD ___len = ___INT(___ARG4);
     ___WORD ___out = -1;
     int ___tries;
     for (___tries = 0; ___tries < 8; ___tries++) {
       ___WORD ___s = ___INT(___atomic_word_load(___stp, 1));
       ___WORD ___t = ___s >> 1;
       ___WORD ___oldest = (___t > ___cap) ? (___t - ___cap) : 0;
       ___WORD ___nxt = ___INT(___sf[2]);
       if (___nxt < ___oldest) {
         ___sf[3] = ___FIX(___INT(___sf[3]) + (___oldest - ___nxt));
         ___nxt = ___oldest;
         ___sf[2] = ___FIX(___nxt);
       }
       if (___nxt >= ___t) {
         ___out = ((___s & 1) != 0) ? -2 : 0;
         break;
       }
       ___WORD ___avail = ___t - ___nxt;
       ___WORD ___take = (___avail < ___len) ? ___avail : ___len;
       ___WORD ___k = 0;
       int ___satb = (___ps->mem.satb_active_ != 0);
       while (___k < ___take) {
         ___WORD ___pos = ___nxt + ___k;
         ___WORD ___idx = ___pos & ___mask;
         ___WORD ___exp = (___pos + 1) << 1;
         ___VOLATILE ___WORD *___sp = ___CAST(___VOLATILE ___WORD*, ___seq_p + ___idx);
         ___WORD ___sq1 = ___INT(___atomic_word_load(___sp, 1));
         if (___sq1 != ___exp) break;
         ___SCMOBJ ___v = ___gc_atomic_slot_load(___buf_p + ___idx, 1);
         ___WORD ___sq2 = ___INT(___atomic_word_load(___sp, 1));
         if (___sq2 != ___exp) break;
         ___WORD *___dst = ___vec_p + ___start + ___k;
         if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___v)) {
           ___GC_WRITE_BARRIER(___ps, ___vec, ___dst, ___v);
         }
         ___WORD_STORE_RELAXED(___dst, ___v);
         ___k++;
       }
       if (___k > 0) {
         ___sf[2] = ___FIX(___nxt + ___k);
         ___out = ___k;
         break;
       }
     }
     ___RESULT = ___FIX(___out);"
    sub vec start len)
   -1))

;; Bounded SMP micro-spin before condvar parking for blocking `fiber-broadcast-recv-batch!`.
(define (%fbc-spin-read-batch-lf-c! sub ctx vec start len)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
     ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
     ___WORD ___out = 0;
     if (___INT(___sch_f[1]) > 1 && ___ctx_f[6] == ___FAL) {
       ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
       ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
       ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
       if (___INT(___atomic_word_load(___dt_p, 0)) <= ___INT(___atomic_word_load(___dh_p, 0))) {
         ___WORD *___sf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
         ___SCMOBJ ___bc = ___sf[1];
         ___WORD *___bf = ___BODY_AS(___bc, ___tSTRUCTURE);
         ___VOLATILE ___WORD *___stp = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___bf[6], ___tVECTOR));
         ___WORD ___nxt0 = ___INT(___sf[2]);
         int ___ready = 0;
         int ___sp;
         for (___sp = 0; ___sp < 48; ___sp++) {
           ___WORD ___pmax = (___sp < 4) ? (((___WORD)1) << ___sp) : 16;
           ___WORD ___p;
           for (___p = 0; ___p < ___pmax; ___p++) {
#if defined(__aarch64__)
             __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
             __asm__ __volatile__(\"pause\");
#endif
           }
           ___WORD ___s0 = ___INT(___atomic_word_load(___stp, 0));
           if ((___s0 >> 1) > ___nxt0 || (___s0 & 1) != 0) {
             ___ready = 1;
             break;
           }
           if (___ctx_f[6] != ___FAL ||
               ___INT(___atomic_word_load(___dt_p, 0)) > ___INT(___atomic_word_load(___dh_p, 0))) {
             break;
           }
         }
         if (___ready) {
           ___WORD ___cap  = ___INT(___bf[3]);
           ___WORD ___mask = ___INT(___bf[4]);
           ___SCMOBJ ___buf = ___bf[5];
           ___SCMOBJ ___seq = ___bf[11];
           ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
           ___WORD *___seq_p = ___BODY_AS(___seq, ___tVECTOR);
           ___SCMOBJ ___vec = ___ARG3;
           ___WORD *___vec_p = ___BODY_AS(___vec, ___tVECTOR);
           ___WORD ___start = ___INT(___ARG4);
           ___WORD ___len = ___INT(___ARG5);
           ___out = -1;
           int ___tries;
           for (___tries = 0; ___tries < 8; ___tries++) {
             ___WORD ___s = ___INT(___atomic_word_load(___stp, 1));
             ___WORD ___t = ___s >> 1;
             ___WORD ___oldest = (___t > ___cap) ? (___t - ___cap) : 0;
             ___WORD ___nxt = ___INT(___sf[2]);
             if (___nxt < ___oldest) {
               ___sf[3] = ___FIX(___INT(___sf[3]) + (___oldest - ___nxt));
               ___nxt = ___oldest;
               ___sf[2] = ___FIX(___nxt);
             }
             if (___nxt >= ___t) {
               ___out = ((___s & 1) != 0) ? -2 : 0;
               break;
             }
             ___WORD ___avail = ___t - ___nxt;
             ___WORD ___take = (___avail < ___len) ? ___avail : ___len;
             ___WORD ___k = 0;
             int ___satb = (___ps->mem.satb_active_ != 0);
             while (___k < ___take) {
               ___WORD ___pos = ___nxt + ___k;
               ___WORD ___idx = ___pos & ___mask;
               ___WORD ___exp = (___pos + 1) << 1;
               ___VOLATILE ___WORD *___seqp = ___CAST(___VOLATILE ___WORD*, ___seq_p + ___idx);
               ___WORD ___sq1 = ___INT(___atomic_word_load(___seqp, 1));
               if (___sq1 != ___exp) break;
               ___SCMOBJ ___v = ___gc_atomic_slot_load(___buf_p + ___idx, 1);
               ___WORD ___sq2 = ___INT(___atomic_word_load(___seqp, 1));
               if (___sq2 != ___exp) break;
               ___WORD *___dst = ___vec_p + ___start + ___k;
               if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___v)) {
                 ___GC_WRITE_BARRIER(___ps, ___vec, ___dst, ___v);
               }
               ___WORD_STORE_RELAXED(___dst, ___v);
               ___k++;
             }
             if (___k > 0) {
               ___sf[2] = ___FIX(___nxt + ___k);
               ___out = ___k;
               break;
             }
           }
         }
       }
     }
     ___RESULT = ___FIX(___out);"
    sub ctx vec start len)
   0))

;;;============================================================================

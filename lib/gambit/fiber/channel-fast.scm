;;;============================================================================

;;; File: "channel-fast.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Fused C Fast-Path Channel Send & Receive Primitives

;;; Fast-Path Channel Send/Recv Dispatch & Public Channel API

;; Single-C-block fused buffered send (linearizable direct handoff + fused
;; empty-LIFO wakeup placement + bounded-retry Vyukov push).
;; Returns:
;;   #t        : pushed into ring (rx-waiters == 0) OR handed off directly into empty ctx.lifo
;;   %fiber-k  : handed off directly to parked receiver while ctx.lifo occupied (caller evicts)
;;   1         : pushed into ring and rx-waiters > 0 (caller wakes one receiver)
;;   2         : ring full (caller parks)
;;   3         : Vyukov CAS retry budget exhausted (caller polls safepoint and retries)
;;   4         : unbuffered channel (cap == 0)
;;   5         : direct-handoff spinlock budget exhausted (caller yields and retries)
;;   6         : channel closed (caller raises)
(define (%ch-send-fast-c! ch val ctx)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___tail_base = ___BODY_AS(___f[5], ___tVECTOR);
     ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___tail_base);
     ___WORD ___raw_t0 = ___INT(___atomic_word_load(___tail_p, 0));
     if (___raw_t0 & 1) {
       ___RESULT = ___FIX(6);
     } else {
       ___WORD ___cap = ___INT(___f[1]);
       if (___cap <= 0) {
         ___RESULT = ___FIX(4);
       } else {
         ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[6], ___tVECTOR));
         ___SCMOBJ ___out = ___FAL;
         ___SCMOBJ ___woke = ___FAL;
         int ___done = 0;
         /* Only touch rxw/rxf cache line when rx_wait bit (bit 1 of tail) is set! */
         if (___raw_t0 & 2) {
           ___SCMOBJ ___rxw_vec = ___f[7];
           ___WORD *___rxw_base = ___BODY_AS(___rxw_vec, ___tVECTOR);
           ___VOLATILE ___WORD *___rxw_p = ___CAST(___VOLATILE ___WORD*, ___rxw_base);
           ___WORD *___rxf_p = ___rxw_base + 1;
           /* Fast path A1: Lock-free single-waiter rx-fast direct handoff (0 spinlocks!) */
           ___SCMOBJ ___rxf = ___gc_atomic_slot_load(___rxf_p, 0);
           if (___rxf != ___FAL) {
             ___WORD ___raw_h = ___INT(___atomic_word_load(___head_p, 0));
             if ((___raw_t0 >> 2) == (___raw_h >> 1)) {
               if (___gc_atomic_slot_cas(___ps, ___rxw_vec, ___rxf_p, ___rxf, ___FAL, 3,
                                         ___EXT(___gc_write_barrier_slow),
                                         ___EXT(___gc_satb_barrier_val)) == ___rxf) {
                 ___WORD *___rk_f = ___BODY_AS(___rxf, ___tSTRUCTURE);
                 if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___ARG2)) {
                   ___GC_WRITE_BARRIER(___ps, ___rxf, &___rk_f[3], ___ARG2);
                 }
                 ___WORD_STORE_RELAXED(&___rk_f[3], ___ARG2);
                 ___woke = ___rxf;
                 ___done = 1;
               }
             }
           }
           /* Fast path A2: Fallback rwq direct handoff when >=2 concurrent receivers parked */
           if (!___done && ___INT(___atomic_word_load(___rxw_p, 0)) > 0) {
             ___VOLATILE ___WORD *___lock_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[9], ___tVECTOR));
             int ___got_lock = 0;
             int ___i;
             for (___i = 0; ___i < 64; ___i++) {
               if (___atomic_word_cas(___lock_p, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) {
                 ___got_lock = 1;
                 break;
               }
#if defined(__aarch64__)
               __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
               __asm__ __volatile__(\"pause\");
#endif
             }
             if (!___got_lock) {
               ___out = ___FIX(5);
               ___done = 1;
             } else {
               ___SCMOBJ ___rwq = ___f[10];
               ___WORD *___rwq_f = ___BODY_AS(___rwq, ___tSTRUCTURE);
               ___SCMOBJ ___rk = ___rwq_f[1];
               if (___rk != ___FAL) {
                 ___WORD ___raw_t = ___INT(___atomic_word_load(___tail_p, 1));
                 ___WORD ___raw_h = ___INT(___atomic_word_load(___head_p, 1));
                 if ((___raw_t & 1) == 0 && (___raw_t >> 2) == (___raw_h >> 1)) {
                   ___WORD *___rk_f = ___BODY_AS(___rk, ___tSTRUCTURE);
                   ___SCMOBJ ___nxt = ___rk_f[4];
                   ___GC_WRITE_BARRIER(___ps, ___rk, &___rk_f[4], ___FAL);
                   ___WORD_STORE_RELAXED(&___rk_f[4], ___FAL);
                   ___GC_WRITE_BARRIER(___ps, ___rwq, &___rwq_f[1], ___nxt);
                   ___WORD_STORE_RELAXED(&___rwq_f[1], ___nxt);
                   if (___nxt == ___FAL) {
                     ___GC_WRITE_BARRIER(___ps, ___rwq, &___rwq_f[2], ___FAL);
                     ___WORD_STORE_RELAXED(&___rwq_f[2], ___FAL);
                   }
                   ___GC_WRITE_BARRIER(___ps, ___rk, &___rk_f[3], ___ARG2);
                   ___WORD_STORE_RELAXED(&___rk_f[3], ___ARG2);
                   ___WORD ___cur_rxw = ___INT(___WORD_LOAD_RELAXED(___CAST(___WORD*, ___rxw_p)));
                   ___atomic_word_store(___rxw_p, ___FIX(___cur_rxw - 1), 4);
                   ___woke = ___rk;
                   ___done = 1;
                 }
               }
               ___atomic_word_store(___lock_p, ___FIX(0), 2);
             }
           }
         }
         if (___woke != ___FAL) {
           ___SCMOBJ ___ctx = ___ARG3;
           if (___ctx != ___FAL) {
             ___WORD *___ctx_f = ___BODY_AS(___ctx, ___tSTRUCTURE);
             ___WORD *___wf = ___BODY_AS(___woke, ___tSTRUCTURE);
             if (___ctx_f[1] == ___wf[5] && ___ctx_f[6] == ___FAL) {
               ___GC_WRITE_BARRIER(___ps, ___ctx, &___ctx_f[6], ___woke);
               ___WORD_STORE_RELAXED(&___ctx_f[6], ___woke);
               if (___ctx_f[15] != ___FAL) {
                 ___GC_WRITE_BARRIER(___ps, ___ctx, &___ctx_f[15], ___FAL);
                 ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
               }
               ___out = ___TRU;
             } else {
               ___out = ___woke;
             }
           } else {
             ___out = ___woke;
           }
         }
         if (!___done) {
           ___WORD ___mask = ___INT(___f[2]);
           ___SCMOBJ ___buf = ___f[3];
           ___SCMOBJ ___seq = ___f[4];
           ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
           ___SCMOBJ ___val = ___ARG2;
           ___out = ___FIX(3);
           if (___seq == ___FAL) {
             /* Zero-seq[] cached-index SPSC push (1 release CAS, 0 seq[] touches!) */
             int ___tries;
             for (___tries = 0; ___tries < 64; ___tries++) {
               ___WORD ___raw_t = (___tries == 0) ? ___raw_t0 : ___INT(___atomic_word_load(___tail_p, 0));
               if (___raw_t & 1) { ___out = ___FIX(6); break; }
               ___WORD ___pos = ___raw_t >> 2;
               ___WORD ___chd = ___INT(___tail_base[1]);
               if (___pos - ___chd >= ___cap) {
                 ___WORD ___nh = ___INT(___atomic_word_load(___head_p, 0)) >> 1;
                 if (___pos - ___nh >= ___cap) { ___out = ___FIX(2); break; }
                 __atomic_thread_fence(__ATOMIC_ACQUIRE);
                 ___tail_base[1] = ___FIX(___nh);
               }
               ___WORD ___idx = (___mask >= 0) ? (___pos & ___mask) : (___pos % ___cap);
               ___WORD *___slot = ___buf_p + ___idx;
               if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___val)) {
                 ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___val);
               }
               ___WORD_STORE_RELAXED(___slot, ___val);
               ___WORD ___new_t = ((___pos + 1) << 2) | (___raw_t & 2);
               if (___atomic_word_cas(___tail_p, ___FIX(___raw_t), ___FIX(___new_t), 2) == ___FIX(___raw_t)) {
                 ___out = (___raw_t & 2) ? ___FIX(1) : ___TRU;
                 break;
               }
             }
           } else {
             ___VOLATILE ___WORD *___seq_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR));
             int ___tries;
             for (___tries = 0; ___tries < 64; ___tries++) {
               ___WORD ___raw_t = (___tries == 0) ? ___raw_t0 : ___INT(___atomic_word_load(___tail_p, 0));
               if (___raw_t & 1) {
                 ___out = ___FIX(6);
                 break;
               }
               ___WORD ___pos = ___raw_t >> 2;
               ___WORD ___idx = (___mask >= 0) ? (___pos & ___mask) : (___pos % ___cap);
               ___WORD ___s   = ___INT(___atomic_word_load(___seq_p + ___idx, 1));
               ___WORD ___exp = ___pos << 1;
               ___WORD ___dif = ___s - ___exp;
               if (___dif == 0) {
                 ___WORD ___new_t = ((___pos + 1) << 2) | (___raw_t & 2);
                 if (___atomic_word_cas(___tail_p, ___FIX(___raw_t), ___FIX(___new_t), 0) == ___FIX(___raw_t)) {
                   ___WORD *___slot = ___buf_p + ___idx;
                   if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___val)) {
                     ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___val);
                   }
                   ___WORD_STORE_RELAXED(___slot, ___val);
                   ___atomic_word_store(___seq_p + ___idx, ___FIX(___exp + 1), 2);
                   ___out = (___raw_t & 2) ? ___FIX(1) : ___TRU;
                   break;
                 }
               } else if (___dif < 0) {
                 ___WORD ___hp = ___INT(___atomic_word_load(___head_p, 0)) >> 1;
                 if (___pos - ___hp < ___cap) {
#if defined(__aarch64__)
                   __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
                   __asm__ __volatile__(\"pause\");
#endif
                   continue;
                 }
                 ___out = ___FIX(2);
                 break;
               }
             }
           }
           /* Fast inline wakeup of lock-free single-select-waiter slot (rx-waiters[2])
              when ring push committed with rx_wait set (0 spinlocks, 0 Scheme slow bounce!) */
           if (___out == ___FIX(1)) {
             __atomic_thread_fence(__ATOMIC_SEQ_CST);
             ___SCMOBJ ___rxw_vec2 = ___f[7];
             ___WORD *___rxw_base2 = ___BODY_AS(___rxw_vec2, ___tVECTOR);
             ___WORD *___self_p = ___rxw_base2 + 2;
             ___SCMOBJ ___sel = ___gc_atomic_slot_load(___self_p, 1);
             if (___sel != ___FAL &&
                 ___gc_atomic_slot_cas(___ps, ___rxw_vec2, ___self_p, ___sel, ___FAL, 4,
                                       ___EXT(___gc_write_barrier_slow),
                                       ___EXT(___gc_satb_barrier_val)) == ___sel) {
               ___WORD *___sel_p = ___BODY_AS(___sel, ___tVECTOR);
               ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___sel_p);
               ___SCMOBJ ___swoke = ___FAL;
               int ___shandled = 0;
               for (;;) {
                 ___WORD ___s = ___INT(___atomic_word_load(___st_p, 4));
                 if (___s == 1) {
                   if (___atomic_word_cas(___st_p, ___FIX(1), ___FIX(2), 4) == ___FIX(1)) {
                     ___swoke = ___sel_p[1];
                     ___shandled = 1;
                     break;
                   }
                 } else if (___s == 0) {
                   if (___atomic_word_cas(___st_p, ___FIX(0), ___FIX(3), 4) == ___FIX(0)) {
                     ___shandled = 1;
                     break;
                   }
                 } else {
                   break;
                 }
               }
               if (___swoke != ___FAL) {
                 ___WORD *___wf = ___BODY_AS(___swoke, ___tSTRUCTURE);
                 if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                   ___GC_WRITE_BARRIER(___ps, ___swoke, &___wf[3], ___TRU);
                 }
                 ___WORD_STORE_RELAXED(&___wf[3], ___TRU);
                 ___SCMOBJ ___ctx2 = ___ARG3;
                 if (___ctx2 != ___FAL) {
                   ___WORD *___ctx_f2 = ___BODY_AS(___ctx2, ___tSTRUCTURE);
                   if (___ctx_f2[1] == ___wf[5] && ___ctx_f2[6] == ___FAL) {
                     ___GC_WRITE_BARRIER(___ps, ___ctx2, &___ctx_f2[6], ___swoke);
                     ___WORD_STORE_RELAXED(&___ctx_f2[6], ___swoke);
                     if (___ctx_f2[15] != ___FAL) {
                       ___GC_WRITE_BARRIER(___ps, ___ctx2, &___ctx_f2[15], ___FAL);
                       ___WORD_STORE_RELAXED(&___ctx_f2[15], ___FAL);
                     }
                     ___out = ___TRU;
                   } else {
                     ___out = ___swoke;
                   }
                 } else {
                   ___out = ___swoke;
                 }
               } else if (___shandled) {
                 ___out = ___TRU;
               } else if (___gc_atomic_slot_load(___rxw_base2 + 1, 4) == ___FAL &&
                          ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___rxw_base2), 4)) == 0) {
                 ___out = ___TRU;
               }
             }
           }
         }
         ___RESULT = ___out;
       }
     }"
    ch val ctx)
   (if (%ch-closed-seq? ch)
       6
       (if (fx<= (%ch-cap ch) 0)
           4
           (let ((rxw (%ch-rx-waiters ch))
                 (rk #f))
             (if (fx> (%fxatom-load-rlx rxw) 0)
                 (let ((lock (%ch-lock ch))
                       (rwq (%ch-recv-waiters ch)))
                   (%spin-lock! lock)
                   (if (and (not (%wq-empty? rwq))
                            (let* ((raw-t (%fxatom-load-acq (%ch-tail ch)))
                                   (h (fxarithmetic-shift-right (%fxatom-load-acq (%ch-head ch)) 1)))
                              (and (fx= (fxand raw-t 1) 0)
                                   (fx= (fxarithmetic-shift-right raw-t 2) h))))
                       (begin
                         (set! rk (%wq-pop! rwq))
                         (%fk-val-set! rk val)
                         (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))))
                   (%spin-unlock! lock)))
             (if rk
                 rk
                 (let ((st (%vyukov-try-push-c! ch val)))
                   (if (fx= st 0) #t st))))))))

(define %CH-CLOSED-EMPTY (list 'ch-closed-empty))

;; Single-C-block fused buffered receive (bounded-retry Vyukov pop + inline
;; Dekker seq_cst tx-waiters check + lock-free single-waiter tx-fast direct
;; ring refill & core-local LIFO wakeup placement).
;; Returns item directly when tx-waiters == 0 OR after inline tx-fast refill +
;; LIFO wakeup (single C-call fast path!), `wake-tx-tag` when slow sender wake
;; is needed, `wake-rx-tag` when an inline refill must wake a concurrently
;; parked receiver, `empty-tag` if ring open & empty, `closed-tag` if ring
;; closed & empty, or `retry-tag` if cap == 0 or retry budget hit.
(define (%ch-recv-fast-c! ch empty-tag retry-tag wake-tx-tag wake-rx-tag ctx closed-tag)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___cap = ___INT(___f[1]);
     if (___cap <= 0) {
       ___RESULT = ___ARG3;
     } else {
       ___WORD ___mask = ___INT(___f[2]);
       ___SCMOBJ ___buf = ___f[3];
       ___SCMOBJ ___seq = ___f[4];
       ___WORD *___tail_base = ___BODY_AS(___f[5], ___tVECTOR);
       ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___tail_base);
       ___WORD *___head_base = ___BODY_AS(___f[6], ___tVECTOR);
       ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___head_base);
       ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
       ___SCMOBJ ___res = ___ARG3;
       ___WORD ___pop_pos = 0;
       ___WORD ___pop_raw_h = 0;
       ___SCMOBJ ___item = ___FAL;
       int ___popped = 0;
       if (___seq == ___FAL) {
         /* Wait-free zero-CAS SPSC pop via release fetch_add(head, +2) */
         ___WORD ___raw_h0 = ___INT(___atomic_word_load(___head_p, 0));
         ___WORD ___pos = ___raw_h0 >> 1;
         ___WORD ___ctl = ___INT(___head_base[1]);
         if (___pos >= ___ctl) {
           ___WORD ___raw_t = ___INT(___atomic_word_load(___tail_p, 1));
           ___WORD ___nt = ___raw_t >> 2;
           if (___pos >= ___nt) {
             ___res = (___raw_t & 1) ? ___ARG7 : ___ARG2;
           } else {
             ___head_base[1] = ___FIX(___nt);
             ___ctl = ___nt;
           }
         }
         if (___pos < ___ctl) {
           ___WORD ___idx = (___mask >= 0) ? (___pos & ___mask) : (___pos % ___cap);
           ___WORD *___slot = ___buf_p + ___idx;
           ___SCMOBJ ___val = ___WORD_LOAD_RELAXED(___slot);
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
             ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___FAL);
           }
           ___WORD_STORE_RELAXED(___slot, ___FAL);
           ___WORD ___old_h = ___INT(___CAST(___SCMOBJ,
             ___atomic_uword_fetch_add(___head_p, ___CAST(___WORD, ___FIX(2)), 2)));
           ___item = ___val;
           ___pop_pos = ___pos;
           ___pop_raw_h = ___old_h;
           ___popped = 1;
         }
       } else {
         ___VOLATILE ___WORD *___seq_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR));
         int ___tries;
         for (___tries = 0; ___tries < 64; ___tries++) {
           ___WORD ___raw_h = ___INT(___atomic_word_load(___head_p, 0));
           ___WORD ___pos = ___raw_h >> 1;
           ___WORD ___idx = (___mask >= 0) ? (___pos & ___mask) : (___pos % ___cap);
           ___WORD ___s   = ___INT(___atomic_word_load(___seq_p + ___idx, 1));
           ___WORD ___exp = (___pos << 1) + 1;
           ___WORD ___dif = ___s - ___exp;
           if (___dif == 0) {
             ___WORD ___new_h = ((___pos + 1) << 1) | (___raw_h & 1);
             if (___atomic_word_cas(___head_p, ___FIX(___raw_h), ___FIX(___new_h), 0) == ___FIX(___raw_h)) {
               ___WORD *___slot = ___buf_p + ___idx;
               ___item = ___WORD_LOAD_RELAXED(___slot);
               if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                 ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___FAL);
               }
               ___WORD_STORE_RELAXED(___slot, ___FAL);
               ___atomic_word_store(___seq_p + ___idx, ___FIX((___pos + ___cap) << 1), 2);
               ___pop_pos = ___pos;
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
             ___res = (___raw_t & 1) ? ___ARG7 : ___ARG2;
             break;
           }
         }
       }
       if (___popped) {
         /* Only touch txw/txf cache line when tx_wait bit (bit 0 of head) is set! */
         if (___pop_raw_h & 1) {
           __atomic_thread_fence(__ATOMIC_SEQ_CST);
           ___SCMOBJ ___txw_vec = ___f[8];
           ___WORD *___txw_base = ___BODY_AS(___txw_vec, ___tVECTOR);
           ___VOLATILE ___WORD *___txw_p = ___CAST(___VOLATILE ___WORD*, ___txw_base);
           ___WORD *___txf_p = ___txw_base + 1;
           ___SCMOBJ ___txf = ___gc_atomic_slot_load(___txf_p, 1);
           ___WORD ___txw = ___INT(___atomic_word_load(___txw_p, 1));
           if (___txf == ___FAL && ___txw == 0) {
             ___WORD ___ch0 = ___INT(___atomic_word_load(___head_p, 4));
             if ((___ch0 & 1) &&
                 ___atomic_word_cas(___head_p, ___FIX(___ch0), ___FIX(___ch0 & ~1), 4) == ___FIX(___ch0)) {
               ___txf = ___gc_atomic_slot_load(___txf_p, 4);
               ___txw = ___INT(___atomic_word_load(___txw_p, 4));
               if (___txf != ___FAL || ___txw != 0) {
                 ___WORD ___rh2 = ___INT(___atomic_word_load(___head_p, 4));
                 while ((___rh2 & 1) == 0) {
                   if (___atomic_word_cas(___head_p, ___FIX(___rh2), ___FIX(___rh2 | 1), 4) == ___FIX(___rh2)) break;
                   ___rh2 = ___INT(___atomic_word_load(___head_p, 4));
                 }
               }
             }
           }
           if (___ARG6 != ___FAL) {
             ___WORD *___ctx_f = ___BODY_AS(___ARG6, ___tSTRUCTURE);
             int ___refilled_inline = 0;
             if (___txf != ___FAL && ___txw == 0) {
               ___WORD *___sk_f = ___BODY_AS(___txf, ___tSTRUCTURE);
               ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
               ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
               ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
               ___WORD ___dt = ___INT(___atomic_word_load(___dt_p, 0));
               ___WORD ___dh = ___INT(___atomic_word_load(___dh_p, 1));
               int ___can_dq = (___dt - ___dh < 4096);
               int ___can_lifo = (___ctx_f[6] == ___FAL);
               if (___ctx_f[1] == ___sk_f[5] && (___can_dq || ___can_lifo) &&
                   ___gc_atomic_slot_cas(___ps, ___txw_vec, ___txf_p, ___txf, ___FAL, 3,
                                         ___EXT(___gc_write_barrier_slow),
                                         ___EXT(___gc_satb_barrier_val)) == ___txf) {
                 ___SCMOBJ ___sval = ___sk_f[3];
                 int ___pushed = 0;
                 int ___need_rx_wake = 0;
                 ___WORD ___after_tail = ___pop_pos + 1;
                 int ___pt;
                 if (___seq == ___FAL) {
                   /* Frozen-producer SPSC inline refill: producer is parked in txf until woken */
                   for (___pt = 0; ___pt < 8; ___pt++) {
                     ___WORD ___rt = ___INT(___atomic_word_load(___tail_p, 0));
                     if (___rt & 1) { ___after_tail = ___rt >> 2; break; }
                     ___WORD ___ppos = ___rt >> 2;
                     if ((___ppos - (___pop_pos + 1)) >= ___cap) { ___after_tail = ___ppos; break; }
                     ___WORD ___pidx = (___mask >= 0) ? (___ppos & ___mask) : (___ppos % ___cap);
                     ___WORD *___pslot = ___buf_p + ___pidx;
                     if (___pt == 0) {
                       if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___sval)) {
                         ___GC_WRITE_BARRIER(___ps, ___buf, ___pslot, ___sval);
                       }
                       ___WORD_STORE_RELAXED(___pslot, ___sval);
                       ___tail_base[1] = ___FIX(___pop_pos + 1);
                     }
                     ___WORD ___new_rt = ((___ppos + 1) << 2) | (___rt & 2);
                     if (___atomic_word_cas(___tail_p, ___FIX(___rt), ___FIX(___new_rt), 2) == ___FIX(___rt)) {
                       ___after_tail = ___ppos + 1;
                       ___head_base[1] = ___FIX(___after_tail);
                       ___pushed = 1;
                       if (___rt & 2) ___need_rx_wake = 1;
                       break;
                     }
                   }
                 } else {
                   ___VOLATILE ___WORD *___seq_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR));
                   for (___pt = 0; ___pt < 8; ___pt++) {
                     ___WORD ___rt = ___INT(___atomic_word_load(___tail_p, 0));
                     if (___rt & 1) break;
                     ___WORD ___ppos = ___rt >> 2;
                     ___WORD ___pidx = (___mask >= 0) ? (___ppos & ___mask) : (___ppos % ___cap);
                     ___WORD ___ps2  = ___INT(___atomic_word_load(___seq_p + ___pidx, 1));
                     ___WORD ___pexp = ___ppos << 1;
                     ___WORD ___pdif = ___ps2 - ___pexp;
                     if (___pdif == 0) {
                       ___WORD ___new_rt = ((___ppos + 1) << 2) | (___rt & 2);
                       if (___atomic_word_cas(___tail_p, ___FIX(___rt), ___FIX(___new_rt), 0) == ___FIX(___rt)) {
                         ___WORD *___pslot = ___buf_p + ___pidx;
                         if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___sval)) {
                           ___GC_WRITE_BARRIER(___ps, ___buf, ___pslot, ___sval);
                         }
                         ___WORD_STORE_RELAXED(___pslot, ___sval);
                         ___atomic_word_store(___seq_p + ___pidx, ___FIX(___pexp + 1), 2);
                         ___after_tail = ___ppos + 1;
                         ___pushed = 1;
                         if (___rt & 2) ___need_rx_wake = 1;
                         break;
                       }
                     } else if (___pdif < 0) {
                       break;
                     }
                   }
                 }
                 /* Inline Dekker-safe clear of tx_wait bit while sender is still frozen (0 spinlocks!) */
                 for (;;) {
                   ___WORD ___ch0 = ___INT(___atomic_word_load(___head_p, 4));
                   if (!(___ch0 & 1)) break;
                   if (___atomic_word_cas(___head_p, ___FIX(___ch0), ___FIX(___ch0 & ~((___WORD)1)), 4) == ___FIX(___ch0)) {
                     if (___gc_atomic_slot_load(___txf_p, 4) != ___FAL ||
                         ___INT(___atomic_word_load(___txw_p, 4)) > 0) {
                       for (;;) {
                         ___WORD ___ch1 = ___INT(___atomic_word_load(___head_p, 4));
                         if (___ch1 & 1) break;
                         if (___atomic_word_cas(___head_p, ___FIX(___ch1), ___FIX(___ch1 | 1), 4) == ___FIX(___ch1)) break;
                       }
                     }
                     break;
                   }
                 }
                 ___SCMOBJ ___wake_val = ___pushed ? ___TRU : ___ARG3;
                 if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___wake_val)) {
                   ___GC_WRITE_BARRIER(___ps, ___txf, &___sk_f[3], ___wake_val);
                 }
                 ___WORD_STORE_RELAXED(&___sk_f[3], ___wake_val);
                 /* Keep woken sender core-local in ctx.lifo when ring is near-full
                    (avoids cross-core thrashing when sender would immediately re-block). */
                 if (___can_dq && (!___can_lifo || (___after_tail - (___pop_pos + 1)) < (___cap - (___cap >> 2)))) {
                   ___SCMOBJ ___lbuf = ___dq_f[1];
                   ___SCMOBJ ___lnbuf = ___dq_f[4];
                   ___WORD ___didx = ___dt & 4095;
                   ___WORD *___ds  = ___BODY_AS(___lbuf, ___tVECTOR) + ___didx;
                   ___WORD *___dns = ___BODY_AS(___lnbuf, ___tVECTOR) + ___didx;
                   ___GC_WRITE_BARRIER(___ps, ___lbuf, ___ds, ___txf);
                   ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___ds), ___CAST(___WORD, ___txf), 0);
                   if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                     ___GC_WRITE_BARRIER(___ps, ___lnbuf, ___dns, ___FAL);
                   }
                   ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___dns), ___CAST(___WORD, ___FAL), 0);
                   ___atomic_word_store(___dt_p, ___FIX(___dt + 1), 2);
                   {
                     ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
                     ___SCMOBJ ___pk = ___sch_f[11];
                     if (___pk != ___FAL) {
                       fiber_os_parker_t *___pp = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___pk, ___tU64VECTOR)))[0];
                       ___VOLATILE ___WORD *___srch_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch_f[9], ___tVECTOR));
                       fiber_parker_wake_one_ptr(___pp, ___srch_p);
                     }
                   }
                 } else {
                   ___GC_WRITE_BARRIER(___ps, ___ARG6, &___ctx_f[6], ___txf);
                   ___WORD_STORE_RELAXED(&___ctx_f[6], ___txf);
                   if (___ctx_f[15] != ___FAL) {
                     ___GC_WRITE_BARRIER(___ps, ___ARG6, &___ctx_f[15], ___FAL);
                     ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
                   }
                 }
                 ___refilled_inline = 1;
                 if (___need_rx_wake) {
                   ___GC_WRITE_BARRIER(___ps, ___ARG6, &___ctx_f[16], ___item);
                   ___WORD_STORE_RELAXED(&___ctx_f[16], ___item);
                   ___res = ___ARG5;
                 } else {
                   ___res = ___item;
                 }
               }
             } else if (___txf == ___FAL && ___txw == 0) {
               /* Stale tx_wait bit with no parked senders: clear inline with Dekker re-check */
               int ___new_tx = 0;
               for (;;) {
                 ___WORD ___ch0 = ___INT(___atomic_word_load(___head_p, 4));
                 if (!(___ch0 & 1)) break;
                 if (___atomic_word_cas(___head_p, ___FIX(___ch0), ___FIX(___ch0 & ~((___WORD)1)), 4) == ___FIX(___ch0)) {
                   if (___gc_atomic_slot_load(___txf_p, 4) != ___FAL ||
                       ___INT(___atomic_word_load(___txw_p, 4)) > 0) {
                     ___new_tx = 1;
                     for (;;) {
                       ___WORD ___ch1 = ___INT(___atomic_word_load(___head_p, 4));
                       if (___ch1 & 1) break;
                       if (___atomic_word_cas(___head_p, ___FIX(___ch1), ___FIX(___ch1 | 1), 4) == ___FIX(___ch1)) break;
                     }
                   }
                   break;
                 }
               }
               if (!___new_tx) {
                 ___refilled_inline = 1;
                 ___res = ___item;
               }
             }
             if (!___refilled_inline) {
               ___GC_WRITE_BARRIER(___ps, ___ARG6, &___ctx_f[16], ___item);
               ___WORD_STORE_RELAXED(&___ctx_f[16], ___item);
               ___res = ___ARG4;
             }
           } else {
             ___res = ___item;
           }
         } else {
           ___res = ___item;
         }
       }
       ___RESULT = ___res;
     }"
    ch empty-tag retry-tag wake-tx-tag wake-rx-tag ctx closed-tag)
   (if (fx<= (%ch-cap ch) 0)
       retry-tag
       (let ((item (%vyukov-try-pop-c! ch empty-tag retry-tag)))
         (if (eq? item empty-tag)
             (if (%ch-closed-seq? ch) closed-tag empty-tag)
             (if (eq? item retry-tag)
                 item
                 (if (and ctx (%ch-tx-any-waiters-seq? ch))
                     (begin (%wctx-picked-n-set! ctx item) wake-tx-tag)
                     item)))))))

;;;============================================================================

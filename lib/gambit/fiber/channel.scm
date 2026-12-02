;;;============================================================================

;;; File: "channel.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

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
           ___SCMOBJ ___txw_vec = ___f[8];
           ___WORD *___txw_base = ___BODY_AS(___txw_vec, ___tVECTOR);
           ___VOLATILE ___WORD *___txw_p = ___CAST(___VOLATILE ___WORD*, ___txw_base);
           ___WORD *___txf_p = ___txw_base + 1;
           ___SCMOBJ ___txf = ___gc_atomic_slot_load(___txf_p, 1);
           ___WORD ___txw = ___INT(___atomic_word_load(___txw_p, 1));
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

(define (%fiber-send-evict-and-true! ctx prev prev-n)
  (%sched-push-dq-pair! ctx prev prev-n)
  #t)

(define (%fiber-send-slow! ch val st)
  (cond
    ((fx= st 6)
     (error "fiber-send!: channel closed" ch))
    ((fx= st 1)
     (%ch-wake-one-receiver! ch)
     #t)
    ((fx= st 2)
     (if (%worker-ctx? (%carrier-wctx))
         (let ((res (##continuation-capture %park-send-buf-cont! ch val)))
           (if (eq? res %CH-RETRY)
               (fiber-send! ch val)
               #t))
         (begin
           (thread-yield!)
           (fiber-send! ch val))))
    ((fx= st 3)
     (fiber-send! ch val))
    ((fx= st 5)
     (thread-yield!)
     (fiber-send! ch val))
    (else
     ;; Unbuffered rendezvous (cap == 0) with acquire hint
     (let ((rwq (%ch-recv-waiters ch))
           (in-fiber? (%worker-ctx? (%carrier-wctx))))
       (if (%ch-closed-seq? ch)
           (error "fiber-send!: channel closed" ch)
           (if (not (%wq-head-acq rwq))
               (if in-fiber?
                   (let ((res (##continuation-capture %park-send-unbuf-cont! ch val)))
                     (if (eq? res %CH-RETRY) (fiber-send! ch val) #t))
                   (begin
                     (thread-yield!)
                     (fiber-send! ch val)))
               (let ((lock (%ch-lock ch)))
                 (%spin-lock! lock)
                 (cond
                   ((%ch-closed-seq? ch)
                    (%spin-unlock! lock)
                    (error "fiber-send!: channel closed" ch))
                   ((not (%wq-empty? rwq))
                    (let ((rk (%wq-pop! rwq)))
                      (%spin-unlock! lock)
                      (%fk-val-set! rk val)
                      (%wake-fk! rk)
                      #t))
                   (else
                    (%spin-unlock! lock)
                    (if in-fiber?
                        (let ((res (##continuation-capture %park-send-unbuf-cont! ch val)))
                          (if (eq? res %CH-RETRY) (fiber-send! ch val) #t))
                        (begin
                          (thread-yield!)
                          (fiber-send! ch val))))))))))))

(define (fiber-send! ch val)
  (if (not (fiber-channel? ch))
      (error "fiber-send!: expected fiber-channel" ch)
      (let* ((ctx (%carrier-wctx))
             (st (%ch-send-fast-c! ch val (if (%worker-ctx? ctx) ctx #f))))
        (cond
          ((eq? st #t) #t)
          ((fixnum? st) (%fiber-send-slow! ch val st))
          (else
           (if (and (%worker-ctx? ctx) (eq? (%wctx-sched ctx) (%fk-sched st)))
               (let ((prev (%wctx-lifo ctx))
                     (prev-n (%wctx-lifo-n ctx)))
                 (%wctx-lifo-set! ctx st)
                 (%wctx-lifo-n-set! ctx #f)
                 (if prev
                     (%fiber-send-evict-and-true! ctx prev prev-n)
                     #t))
               (begin
                 (%sched-enqueue-global! (%fk-sched st) st)
                 #t)))))))

(define (fiber-try-send! ch val)
  (if (not (fiber-channel? ch))
      (error "fiber-try-send!: expected fiber-channel" ch)
      (let loop ()
        (let* ((ctx (%carrier-wctx))
               (st (%ch-send-fast-c! ch val (if (%worker-ctx? ctx) ctx #f))))
          (cond
            ((eq? st #t) #t)
            ((fixnum? st)
             (cond
               ((fx= st 6) (error "fiber-try-send!: channel closed" ch))
               ((fx= st 1) (%ch-wake-one-receiver! ch) #t)
               ((fx= st 2) #f)
               ((fx= st 3) (loop))
               ((fx= st 5) (thread-yield!) (loop))
               (else
                ;; Unbuffered channel: succeed only if a receiver is already parked
                (let ((rwq (%ch-recv-waiters ch))
                      (lock (%ch-lock ch)))
                  (%spin-lock! lock)
                  (cond
                    ((%ch-closed-seq? ch)
                     (%spin-unlock! lock)
                     (error "fiber-try-send!: channel closed" ch))
                    ((not (%wq-empty? rwq))
                     (let ((rk (%wq-pop! rwq)))
                       (%spin-unlock! lock)
                       (%fk-val-set! rk val)
                       (%wake-fk! rk)
                       #t))
                    (else
                     (let ((hit (%ch-unbuf-pop-timed-locked! ch #f)))
                       (if hit
                           (let ((c (car hit))
                                 (e2 (cdr hit)))
                             (if (eq? c 'early)
                                 (begin
                                   (vector-set! e2 3 val)
                                   (%spin-unlock! lock)
                                   #t)
                                 (begin
                                   (%spin-unlock! lock)
                                   (%fk-val-set! c val)
                                   (%wake-fk! c)
                                   #t)))
                           (begin
                             (%spin-unlock! lock)
                             #f)))))))))
            (else
             (%wake-fk! st)
             #t))))))

(define (%fiber-recv-wake-and-ret! ch item)
  (%ch-wake-one-sender! ch)
  item)

(define (%fiber-recv-park! ch ctx)
  (if (%ch-closed-rlx? ch)
      (%ch-drain-closed-or-eof! ch)
      (if ctx
          (let ((res (##continuation-capture %park-recv-buf-cont! ch ctx)))
            (if (eq? res %CH-RETRY)
                (fiber-recv! ch)
                res))
          (begin
            (thread-yield!)
            (fiber-recv! ch)))))

(define (%fiber-recv-slow! ch)
  (if (fx> (%ch-cap ch) 0)
      (fiber-recv! ch)
      ;; Unbuffered rendezvous (cap == 0) with acquire hint
      (let ((swq (%ch-send-waiters ch))
            (in-fiber? (%worker-ctx? (%carrier-wctx))))
        (if (and (not (%wq-head-acq swq)) (not (%ch-closed-seq? ch)))
            (if in-fiber?
                (let ((res (##continuation-capture %park-recv-unbuf-cont! ch)))
                  (if (eq? res %CH-RETRY) (fiber-recv! ch) res))
                (begin
                  (thread-yield!)
                  (fiber-recv! ch)))
            (let ((lock (%ch-lock ch)))
              (%spin-lock! lock)
              (cond
                ((not (%wq-empty? swq))
                 (let* ((sk (%wq-pop! swq))
                        (sval (%fk-val sk)))
                   (%spin-unlock! lock)
                   (%fk-val-set! sk #t)
                   (%wake-fk! sk)
                   sval))
                ((%ch-closed-seq? ch)
                 (%spin-unlock! lock)
                 #!eof)
                (else
                 (%spin-unlock! lock)
                 (if in-fiber?
                     (let ((res (##continuation-capture %park-recv-unbuf-cont! ch)))
                       (if (eq? res %CH-RETRY) (fiber-recv! ch) res))
                     (begin
                       (thread-yield!)
                       (fiber-recv! ch))))))))))

(define (fiber-recv! ch)
  (if (not (fiber-channel? ch))
      (error "fiber-recv!: expected fiber-channel" ch)
      (let* ((raw-ctx (%carrier-wctx))
             (ctx (if (%worker-ctx? raw-ctx) raw-ctx #f))
             (item (%ch-recv-fast-c! ch %CH-EMPTY %CH-RETRY %CH-WAKE-TX %CH-WAKE-RX ctx %CH-CLOSED-EMPTY)))
        (cond
          ((eq? item %CH-EMPTY) (%fiber-recv-park! ch ctx))
          ((eq? item %CH-CLOSED-EMPTY) (%ch-drain-closed-or-eof! ch))
          ((eq? item %CH-RETRY) (%fiber-recv-slow! ch))
          ((eq? item %CH-WAKE-TX)
           (let ((val (%wctx-picked-n ctx)))
             (%wctx-picked-n-set! ctx #f)
             (%fiber-recv-wake-and-ret! ch val)))
          ((eq? item %CH-WAKE-RX)
           (let ((val (%wctx-picked-n ctx)))
             (%wctx-picked-n-set! ctx #f)
             (%ch-wake-one-receiver! ch)
             val))
          ((and (not ctx) (%ch-tx-any-waiters-seq? ch))
           (%fiber-recv-wake-and-ret! ch item))
          (else item)))))

(define (fiber-try-recv! ch #!optional (default #f))
  (if (not (fiber-channel? ch))
      (error "fiber-try-recv!: expected fiber-channel" ch)
      (let* ((raw-ctx (%carrier-wctx))
             (ctx (if (%worker-ctx? raw-ctx) raw-ctx #f)))
        (let loop ()
          (let ((item (%ch-recv-fast-c! ch %CH-EMPTY %CH-RETRY %CH-WAKE-TX %CH-WAKE-RX ctx %CH-CLOSED-EMPTY)))
            (cond
              ((eq? item %CH-EMPTY) default)
              ((eq? item %CH-CLOSED-EMPTY) (%ch-drain-closed-or-eof! ch))
              ((eq? item %CH-RETRY)
               (if (fx> (%ch-cap ch) 0)
                   (loop)
                   ;; Unbuffered channel: succeed only if a sender is already parked
                   (let ((swq (%ch-send-waiters ch))
                         (lock (%ch-lock ch)))
                     (%spin-lock! lock)
                     (cond
                       ((not (%wq-empty? swq))
                        (let* ((sk (%wq-pop! swq))
                               (sval (%fk-val sk)))
                          (%spin-unlock! lock)
                          (%fk-val-set! sk #t)
                          (%wake-fk! sk)
                          sval))
                       (else
                        (let ((hit (%ch-unbuf-pop-timed-locked! ch #t)))
                          (if hit
                              (let* ((c (car hit))
                                     (e2 (cdr hit))
                                     (sval (vector-ref e2 3)))
                                (if (eq? c 'early)
                                    (begin
                                      (vector-set! e2 3 #t)
                                      (%spin-unlock! lock)
                                      sval)
                                    (begin
                                      (%spin-unlock! lock)
                                      (%fk-val-set! c #t)
                                      (%wake-fk! c)
                                      sval)))
                              (if (%ch-closed-seq? ch)
                                  (begin (%spin-unlock! lock) #!eof)
                                  (begin (%spin-unlock! lock) default)))))))))
              ((eq? item %CH-WAKE-TX)
               (let ((val (%wctx-picked-n ctx)))
                 (%wctx-picked-n-set! ctx #f)
                 (%fiber-recv-wake-and-ret! ch val)))
              ((eq? item %CH-WAKE-RX)
               (let ((val (%wctx-picked-n ctx)))
                 (%wctx-picked-n-set! ctx #f)
                 (%ch-wake-one-receiver! ch)
                 val))
              ((and (not ctx) (%ch-tx-any-waiters-seq? ch))
               (%fiber-recv-wake-and-ret! ch item))
              (else item)))))))

;;;----------------------------------------------------------------------------
;;; Fused Direct Send-Recv Request-Reply Exchange (fiber-send-recv!)
;;;
;;; Semantically equivalent to `(begin (fiber-send! send-ch val) (fiber-recv! recv-ch))`.
;;; When the peer is already parked in `send-ch.rxf` on the same scheduler and
;;; `recv-ch` is empty and open, atomically claims `send-ch.rxf`, reuses its
;;; `%fiber-k` container directly as the parked `recv-ch.rxf` waiter (zero
;;; freelist traffic, zero `ctx.lifo` traffic, zero spinlocks), and jumps
;;; straight into the peer's oneshot continuation with `R1 = val`.

(define %CH-EXCHANGE-FALLBACK (list 'ch-exchange-fallback))

(define (%ch-can-direct-exchange-c? send-ch recv-ch)
  (macro-if-c-compiled
   (##c-code
    "if (___ARG1 == ___ARG2) {
       ___RESULT = ___FAL;
     } else {
       ___WORD *___sf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
       ___WORD *___rf = ___BODY_AS(___ARG2, ___tSTRUCTURE);
       if (___INT(___sf[1]) <= 0 || ___INT(___rf[1]) <= 0) {
         ___RESULT = ___FAL;
       } else {
         ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sf[5], ___tVECTOR));
         ___VOLATILE ___WORD *___sh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sf[6], ___tVECTOR));
         ___VOLATILE ___WORD *___rt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___rf[5], ___tVECTOR));
         ___VOLATILE ___WORD *___rh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___rf[6], ___tVECTOR));
         ___WORD ___st = ___INT(___atomic_word_load(___st_p, 0));
         ___WORD ___sh = ___INT(___atomic_word_load(___sh_p, 0));
         ___WORD ___rt = ___INT(___atomic_word_load(___rt_p, 0));
         ___WORD ___rh = ___INT(___atomic_word_load(___rh_p, 0));
         ___WORD *___srxf_p = ___BODY_AS(___sf[7], ___tVECTOR) + 1;
         ___WORD *___rrxf_p = ___BODY_AS(___rf[7], ___tVECTOR) + 1;
         if ((___st & 3) == 2 && (___st >> 2) == (___sh >> 1) &&
             (___rt & 1) == 0 && (___rt >> 2) == (___rh >> 1) &&
             ___gc_atomic_slot_load(___srxf_p, 0) != ___FAL &&
             ___gc_atomic_slot_load(___rrxf_p, 0) == ___FAL) {
           ___RESULT = ___TRU;
         } else {
           ___RESULT = ___FAL;
         }
       }
     }"
    send-ch recv-ch)
   #f))

;; Returns:
;;   (never returns on normal fast path: jumps directly into peer oneshot cont with R1 = val)
;;   0     : preconditions failed before claiming send-ch.rxf; nothing modified
;;   1     : claimed send-ch.rxf (send committed) but recv-ch.rxf busy; peer fk in ctx.picked-n
;;   cont  : claimed send-ch.rxf and handled recv-ch; caller wakes ctx.picked-n (if non-#f)
;;           with %CH-RETRY and resumes returned cont with val
(define (%ch-send-recv-direct-c! ctx send-ch val recv-ch raw-k)
  (##declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     if (___INT(___ctx_f[14]) > 0 || ___ctx_f[6] != ___FAL || ___ARG2 == ___ARG4) {
       ___RESULT = ___FIX(0);
     } else {
       ___WORD *___sf = ___BODY_AS(___ARG2, ___tSTRUCTURE);
       ___WORD *___rf = ___BODY_AS(___ARG4, ___tSTRUCTURE);
       if (___INT(___sf[1]) <= 0 || ___INT(___rf[1]) <= 0) {
         ___RESULT = ___FIX(0);
       } else {
         ___VOLATILE ___WORD *___st_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sf[5], ___tVECTOR));
         ___VOLATILE ___WORD *___sh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sf[6], ___tVECTOR));
         ___VOLATILE ___WORD *___rt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___rf[5], ___tVECTOR));
         ___VOLATILE ___WORD *___rh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___rf[6], ___tVECTOR));
         ___WORD ___st0 = ___INT(___atomic_word_load(___st_p, 0));
         ___WORD ___sh0 = ___INT(___atomic_word_load(___sh_p, 0));
         ___WORD ___rt0 = ___INT(___atomic_word_load(___rt_p, 0));
         ___WORD ___rh0 = ___INT(___atomic_word_load(___rh_p, 0));
         ___SCMOBJ ___srxw_vec = ___sf[7];
         ___WORD *___srxf_p = ___BODY_AS(___srxw_vec, ___tVECTOR) + 1;
         ___SCMOBJ ___rrxw_vec = ___rf[7];
         ___WORD *___rrxf_p = ___BODY_AS(___rrxw_vec, ___tVECTOR) + 1;
         ___SCMOBJ ___rk = ___gc_atomic_slot_load(___srxf_p, 0);
         if ((___st0 & 3) == 2 && (___st0 >> 2) == (___sh0 >> 1) &&
             (___rt0 & 1) == 0 && (___rt0 >> 2) == (___rh0 >> 1) &&
             ___rk != ___FAL &&
             ___gc_atomic_slot_load(___rrxf_p, 0) == ___FAL) {
           ___WORD *___rk_f = ___BODY_AS(___rk, ___tSTRUCTURE);
           if (___rk_f[5] == ___ctx_f[1] && ___rk_f[2] == ___FAL &&
               FIBER_FK_PTR_IN_NURSERY(___ps, ___rk_f) &&
               ___gc_atomic_slot_cas(___ps, ___srxw_vec, ___srxf_p, ___rk, ___FAL, 4,
                                     ___EXT(___gc_write_barrier_slow),
                                     ___EXT(___gc_satb_barrier_val)) == ___rk) {
             /* Send is committed: we own rk exclusively; extract peer continuation nk */
             ___SCMOBJ ___nk = ___rk_f[1];
             int ___satb = (___ps->mem.satb_active_ != 0);
             /* Reuse rk directly as our parked waiter on recv-ch (0 freelist / 0 lifo!) */
             ___GC_WRITE_BARRIER(___ps, ___rk, &___rk_f[1], ___ARG5);
             ___WORD_STORE_RELAXED(&___rk_f[1], ___ARG5);
             if (___EXPECT_FALSE(___satb)) {
               ___GC_WRITE_BARRIER(___ps, ___rk, &___rk_f[3], ___FAL);
               ___GC_WRITE_BARRIER(___ps, ___rk, &___rk_f[4], ___FAL);
             }
             ___WORD_STORE_RELAXED(&___rk_f[3], ___FAL);
             ___WORD_STORE_RELAXED(&___rk_f[4], ___FAL);
             if (___gc_atomic_slot_cas(___ps, ___rrxw_vec, ___rrxf_p, ___FAL, ___rk, 4,
                                       ___EXT(___gc_write_barrier_slow),
                                       ___EXT(___gc_satb_barrier_val)) == ___FAL) {
               ___WORD *___rtxw_base = ___BODY_AS(___rf[8], ___tVECTOR);
               ___VOLATILE ___WORD *___rtxw_p = ___CAST(___VOLATILE ___WORD*, ___rtxw_base);
               ___WORD *___rtxf_p = ___rtxw_base + 1;
               int ___ok_park = 0;
               for (;;) {
                 ___WORD ___rt = ___INT(___atomic_word_load(___rt_p, 4));
                 ___WORD ___rh = ___INT(___atomic_word_load(___rh_p, 4));
                 if ((___rt & 1) != 0 || (___rt >> 2) != (___rh >> 1)) {
                   break;
                 }
                 if (!(___rt & 2)) {
                   if (___atomic_word_cas(___rt_p, ___FIX(___rt), ___FIX(___rt | 2), 4) != ___FIX(___rt)) {
                     continue;
                   }
                   ___rh = ___INT(___atomic_word_load(___rh_p, 4));
                   ___rt = ___INT(___atomic_word_load(___rt_p, 4));
                   if ((___rt & 1) != 0 || (___rt >> 2) != (___rh >> 1)) {
                     break;
                   }
                 }
                 if ((___rh & 1) != 0 &&
                     (___gc_atomic_slot_load(___rtxf_p, 4) != ___FAL ||
                      ___INT(___atomic_word_load(___rtxw_p, 4)) > 0)) {
                   break;
                 }
                 ___ok_park = 1;
                 break;
               }
               if (___ok_park) {
                 ___SCMOBJ ___val = ___ARG3;
                 ___WORD ___ra;
                 ___WORD *___new_fp;
                 if (___EXT(___try_return_oneshot_fiber_cont)(___ps, ___nk, &___ra, &___new_fp)) {
                   ___SET_FP(___new_fp)
                   ___SET_R1(___val)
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
                 if (___EXPECT_FALSE(___satb)) {
                   ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___FAL);
                 }
                 ___WORD_STORE_RELAXED(&___ctx_f[16], ___FAL);
                 ___RESULT = ___nk;
               } else {
                 /* Race on recv-ch: ABA-free exchange cancel */
                 ___SCMOBJ ___prev = ___gc_atomic_slot_exchange(
                   ___ps, ___rrxw_vec, ___rrxf_p, ___FAL, 4,
                   ___EXT(___gc_write_barrier_slow),
                   ___EXT(___gc_satb_barrier_val));
                 if (___prev != ___FAL) {
                   ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___prev);
                   ___WORD_STORE_RELAXED(&___ctx_f[16], ___prev);
                 } else {
                   if (___EXPECT_FALSE(___satb)) {
                     ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___FAL);
                   }
                   ___WORD_STORE_RELAXED(&___ctx_f[16], ___FAL);
                 }
                 ___RESULT = ___nk;
               }
             } else {
               /* recv-ch.rxf occupied: restore rk for peer wakeup, return 1 */
               ___GC_WRITE_BARRIER(___ps, ___rk, &___rk_f[1], ___nk);
               ___WORD_STORE_RELAXED(&___rk_f[1], ___nk);
               if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___ARG3)) {
                 ___GC_WRITE_BARRIER(___ps, ___rk, &___rk_f[3], ___ARG3);
               }
               ___WORD_STORE_RELAXED(&___rk_f[3], ___ARG3);
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___rk);
               ___WORD_STORE_RELAXED(&___ctx_f[16], ___rk);
               ___RESULT = ___FIX(1);
             }
           } else {
             ___RESULT = ___FIX(0);
           }
         } else {
           ___RESULT = ___FIX(0);
         }
       }
     }"
    ctx send-ch val recv-ch raw-k)
   0))

(define (%send-recv-direct-retry! ctx raw-k)
  (let ((rk (%wctx-picked-n ctx)))
    (%wctx-picked-n-set! ctx #f)
    (%wake-fk! rk)
    (%return-oneshot! raw-k %CH-RETRY)))

(define (%send-recv-direct-finish-on-sched! ctx res val)
  (let ((w (%wctx-picked-n ctx)))
    (if w
        (begin
          (%wctx-picked-n-set! ctx #f)
          (%fk-val-set! w %CH-RETRY)
          (%wake-fk! w)))
    (%return-oneshot! res val)))

(define (%send-recv-direct-cont! raw-k send-ch val recv-ch)
  (##declare (not interrupts-enabled))
  (let* ((ctx (%carrier-wctx))
         (res (%ch-send-recv-direct-c! ctx send-ch val recv-ch raw-k)))
    (cond
      ((eq? res 0)
       (%return-oneshot! raw-k %CH-EXCHANGE-FALLBACK))
      ((eq? res 1)
       (%send-recv-direct-retry! ctx raw-k))
      (else
       (##continuation-graft-no-winding
        (%wctx-sched-k ctx) %send-recv-direct-finish-on-sched! ctx res val)))))

(define (fiber-send-recv! send-ch val recv-ch)
  (if (not (fiber-channel? send-ch))
      (error "fiber-send-recv!: expected fiber-channel" send-ch))
  (if (not (fiber-channel? recv-ch))
      (error "fiber-send-recv!: expected fiber-channel" recv-ch))
  (let ((raw-ctx (%carrier-wctx)))
    (if (and (%worker-ctx? raw-ctx)
             (not (%get-tc))
             (%ch-can-direct-exchange-c? send-ch recv-ch))
        (let ((res (##continuation-capture %send-recv-direct-cont! send-ch val recv-ch)))
          (cond
            ((eq? res %CH-EXCHANGE-FALLBACK)
             (fiber-send! send-ch val)
             (fiber-recv! recv-ch))
            ((eq? res %CH-RETRY)
             (fiber-recv! recv-ch))
            (else res)))
        (begin
          (fiber-send! send-ch val)
          (fiber-recv! recv-ch)))))

(define (fiber-channel-closed? ch)
  (if (not (fiber-channel? ch))
      (error "fiber-channel-closed?: expected fiber-channel" ch)
      (%ch-closed-seq? ch)))

(define (fiber-channel-capacity ch)
  (if (not (fiber-channel? ch))
      (error "fiber-channel-capacity: expected fiber-channel" ch))
  (%ch-cap ch))

;; Linearizable idempotent channel close:
;;   1. Atomically seal bit 0 of ch.tail = (final_tail << 1) | 1 with seq_cst
;;   2. Drain lock-free rx-fast & tx-fast slots + all rwq & swq waiters under ch.lock
;;   3. Re-drain rx-fast & tx-fast once more after lock release
;;   4. Wake every drained waiter via %wake-fk! with %CH-RETRY (receivers drain
;;      all pre-close buffered items up to final_tail then return #!eof; senders
;;      observe closed & raise).
(define (fiber-channel-close! ch)
  (if (not (fiber-channel? ch))
      (error "fiber-channel-close!: expected fiber-channel" ch))
  (%ch-seal-tail-seq! ch)
  (let ((woken '())
        (sel-woken '())
        (lock (%ch-lock ch))
        (rwq (%ch-recv-waiters ch))
        (swq (%ch-send-waiters ch))
        (rxw (%ch-rx-waiters ch))
        (txw (%ch-tx-waiters ch)))
    (let ((rk (%ch-try-pop-rxfast-c! ch)))
      (if rk (set! woken (cons rk woken))))
    (let ((sv (%ch-try-pop-sel-rxfast-c! ch)))
      (if sv (%ch-sel-wake-vec-entry! sv)))
    (let ((sk (%ch-try-pop-txfast-c! ch)))
      (if sk (set! woken (cons sk woken))))
    (%spin-lock! lock)
    (let rloop ()
      (if (not (%wq-empty? rwq))
          (begin
            (set! woken (cons (%wq-pop! rwq) woken))
            (rloop))))
    (let ((sr (%ch-sel-recv-waiters ch)))
      (if (pair? sr)
          (begin
            (set! sel-woken (append sr sel-woken))
            (%ch-sel-recv-waiters-set! ch '()))))
    (%fxatom-set-seq! rxw 0)
    (let sloop ()
      (if (not (%wq-empty? swq))
          (begin
            (set! woken (cons (%wq-pop! swq) woken))
            (sloop))))
    (let ((ss (%ch-sel-send-waiters ch)))
      (if (pair? ss)
          (begin
            (set! sel-woken (append ss sel-woken))
            (%ch-sel-send-waiters-set! ch '()))))
    (%fxatom-set-seq! txw 0)
    (%spin-unlock! lock)
    (let ((rk2 (%ch-try-pop-rxfast-c! ch)))
      (if rk2 (set! woken (cons rk2 woken))))
    (let ((sv2 (%ch-try-pop-sel-rxfast-c! ch)))
      (if sv2 (%ch-sel-wake-vec-entry! sv2)))
    (let ((sk2 (%ch-try-pop-txfast-c! ch)))
      (if sk2 (set! woken (cons sk2 woken))))
    (let wloop ((ws woken))
      (if (pair? ws)
          (let ((fk (car ws)))
            (%fk-val-set! fk %CH-RETRY)
            (%wake-fk! fk)
            (wloop (cdr ws)))))
    (let sloop2 ((ss sel-woken))
      (if (pair? ss)
          (let ((e (car ss)))
            (if (pair? e)
                (%ch-sel-wake-entry! e)
                (let ((c (%timed-entry-claim! e)))
                  (cond
                    ((eq? c 'early) (vector-set! e 3 %CH-RETRY))
                    ((%fiber-k? c)
                     (%fk-val-set! c %CH-RETRY)
                     (%wake-fk! c)))))
            (sloop2 (cdr ss)))))
    #!void))

;; Wait-free clamped buffered item count in [0, cap] (always 0 for unbuffered).
(define (fiber-channel-len ch)
  (if (not (fiber-channel? ch))
      (error "fiber-channel-len: expected fiber-channel" ch))
  (let ((cap (%ch-cap ch)))
    (if (fx<= cap 0)
        0
        (let* ((t (fxarithmetic-shift-right (%fxatom-load-acq (%ch-tail ch)) 2))
               (h (fxarithmetic-shift-right (%fxatom-load-acq (%ch-head ch)) 1))
               (d (fx- t h)))
          (cond
            ((fx<= d 0) 0)
            ((fx> d cap) cap)
            (else d))))))

(define (fiber-channel-empty? ch)
  (if (not (fiber-channel? ch))
      (error "fiber-channel-empty?: expected fiber-channel" ch))
  (fx= (fiber-channel-len ch) 0))

;; Zero-allocation fast-path timed send on bounded/unbuffered fiber-channel.
;; Returns #t if sent before `timeout-secs`, `timeout-val` on expiration, or
;; raises immediately if the channel is (or becomes) closed.
(define (fiber-send-timeout! ch val timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-channel? ch))
      (error "fiber-send-timeout!: expected fiber-channel" ch))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-send-timeout!: expected non-negative real timeout" timeout-secs))
  (cond
    ((%ch-closed-seq? ch)
     (error "fiber-send-timeout!: cannot send to closed channel" ch))
    ((fiber-try-send! ch val) #t)
    ((%ch-closed-seq? ch)
     (error "fiber-send-timeout!: cannot send to closed channel" ch))
    ((= timeout-secs 0) timeout-val)
    ((and (fx= (%ch-cap ch) 0) (%worker-ctx? (%carrier-wctx)))
     (let* ((entry (vector (%make-fxatom 0) #f #f val))
            (tbox (cons #f #f))
            (info (vector val entry (+ (real-time) timeout-secs) tbox))
            (res (##continuation-capture %ch-unbuf-park-send-timeout-cont! ch info)))
       (if (car tbox)
           (begin
             (%timer-cancel! (car tbox))
             (set-car! tbox #f)))
       (cond
         ((eq? res #t) #t)
         ((eq? res %CH-RETRY)
          (error "fiber-send-timeout!: cannot send to closed channel" ch))
         (else
          (%ch-single-unregister! ch #t entry)
          timeout-val))))
    (else
     (let ((deadline (+ (real-time) timeout-secs)))
       (let loop ((first? #t))
         (cond
           ((%ch-closed-seq? ch)
            (error "fiber-send-timeout!: cannot send to closed channel" ch))
           ((and (not first?) (fiber-try-send! ch val)) #t)
           ((%ch-closed-seq? ch)
            (error "fiber-send-timeout!: cannot send to closed channel" ch))
           ((and (not first?) (<= (- deadline (real-time)) 0.0)) timeout-val)
           ((%worker-ctx? (%carrier-wctx))
            (let* ((entry (cons (%make-fxatom 0) #f))
                   (tbox (cons #f #f))
                   (info (vector #t entry deadline tbox)))
              (##continuation-capture %ch-single-park-timeout-cont! ch info)
              (if (car tbox)
                  (begin
                    (%timer-cancel! (car tbox))
                    (set-car! tbox #f)))
              (if (pair? (%ch-sel-send-waiters ch))
                  (%ch-single-unregister! ch #t entry))
              (loop #f)))
           (else
            (thread-yield!)
            (loop #f))))))))

;; Zero-allocation fast-path timed receive on bounded/unbuffered fiber-channel.
;; Returns payload (including #f) or #!eof if closed & drained, or `timeout-val`.
(define (fiber-recv-timeout! ch timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-channel? ch))
      (error "fiber-recv-timeout!: expected fiber-channel" ch))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-recv-timeout!: expected non-negative real timeout" timeout-secs))
  (let ((v (fiber-try-recv! ch %CH-EMPTY)))
    (if (not (eq? v %CH-EMPTY))
        v
        (cond
          ((= timeout-secs 0) timeout-val)
          ((and (fx= (%ch-cap ch) 0) (%worker-ctx? (%carrier-wctx)))
           (let* ((entry (vector (%make-fxatom 0) #f %CH-EMPTY #f))
                  (tbox (cons #f #f))
                  (info (vector entry (+ (real-time) timeout-secs) tbox))
                  (res (##continuation-capture %ch-unbuf-park-recv-timeout-cont! ch info)))
             (if (car tbox)
                 (begin
                   (%timer-cancel! (car tbox))
                   (set-car! tbox #f)))
             (cond
               ((eq? res %CH-EMPTY)
                (%ch-single-unregister! ch #f entry)
                timeout-val)
               ((eq? res %CH-RETRY) #!eof)
               (else res))))
          (else
           (let ((deadline (+ (real-time) timeout-secs)))
             (let loop ((first? #t))
               (let ((v2 (if first? %CH-EMPTY (fiber-try-recv! ch %CH-EMPTY))))
                 (cond
                   ((not (eq? v2 %CH-EMPTY)) v2)
                   ((and (not first?) (<= (- deadline (real-time)) 0.0)) timeout-val)
                   ((%worker-ctx? (%carrier-wctx))
                    (let* ((entry (cons (%make-fxatom 0) #f))
                           (tbox (cons #f #f))
                           (info (vector #f entry deadline tbox)))
                      (##continuation-capture %ch-single-park-timeout-cont! ch info)
                      (if (car tbox)
                          (begin
                            (%timer-cancel! (car tbox))
                            (set-car! tbox #f)))
                      (if (pair? (%ch-sel-recv-waiters ch))
                          (%ch-single-unregister! ch #f entry))
                      (loop #f)))
                   (else
                    (thread-yield!)
                    (loop #f)))))))))))

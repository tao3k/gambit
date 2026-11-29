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
               ___WORD ___s   = ___INT(___atomic_word_load(___seq_p + ___idx, 0));
               ___WORD ___exp = ___pos << 1;
               ___WORD ___dif = ___s - ___exp;
               if (___dif == 0) {
                 ___WORD ___new_t = ((___pos + 1) << 2) | (___raw_t & 2);
                 if (___atomic_word_cas(___tail_p, ___FIX(___raw_t), ___FIX(___new_t), 0) == ___FIX(___raw_t)) {
                   __atomic_thread_fence(__ATOMIC_ACQUIRE);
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

;; Single-C-block fused buffered receive (bounded-retry Vyukov pop + inline
;; Dekker seq_cst tx-waiters check + lock-free single-waiter tx-fast direct
;; ring refill & empty-LIFO wakeup placement).
;; Returns item directly when tx-waiters == 0 OR after inline tx-fast refill +
;; LIFO wakeup (single C-call fast path!), `wake-tx-tag` when slow sender wake
;; is needed, `wake-rx-tag` when an inline refill must wake a concurrently
;; parked receiver, `empty-tag` if ring empty, or `retry-tag` if cap == 0 or
;; retry budget hit.
(define (%ch-recv-fast-c! ch empty-tag retry-tag wake-tx-tag wake-rx-tag ctx)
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
         /* Zero-seq[] cached-index SPSC pop (1 release CAS, 0 seq[] touches!) */
         int ___tries;
         for (___tries = 0; ___tries < 64; ___tries++) {
           ___WORD ___raw_h = ___INT(___atomic_word_load(___head_p, 0));
           ___WORD ___pos = ___raw_h >> 1;
           ___WORD ___ctl = ___INT(___head_base[1]);
           if (___pos >= ___ctl) {
             ___WORD ___nt = ___INT(___atomic_word_load(___tail_p, 0)) >> 2;
             if (___pos >= ___nt) { ___res = ___ARG2; break; }
             __atomic_thread_fence(__ATOMIC_ACQUIRE);
             ___head_base[1] = ___FIX(___nt);
           }
           ___WORD ___idx = (___mask >= 0) ? (___pos & ___mask) : (___pos % ___cap);
           ___WORD *___slot = ___buf_p + ___idx;
           ___SCMOBJ ___val = ___WORD_LOAD_RELAXED(___slot);
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
             ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___FAL);
           }
           ___WORD_STORE_RELAXED(___slot, ___FAL);
           ___WORD ___new_h = ((___pos + 1) << 1) | (___raw_h & 1);
           if (___atomic_word_cas(___head_p, ___FIX(___raw_h), ___FIX(___new_h), 2) == ___FIX(___raw_h)) {
             ___item = ___val;
             ___pop_pos = ___pos;
             ___pop_raw_h = ___raw_h;
             ___popped = 1;
             break;
           }
           if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___val)) {
             ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___val);
           }
           ___WORD_STORE_RELAXED(___slot, ___val);
         }
       } else {
         ___VOLATILE ___WORD *___seq_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR));
         int ___tries;
         for (___tries = 0; ___tries < 64; ___tries++) {
           ___WORD ___raw_h = ___INT(___atomic_word_load(___head_p, 0));
           ___WORD ___pos = ___raw_h >> 1;
           ___WORD ___idx = (___mask >= 0) ? (___pos & ___mask) : (___pos % ___cap);
           ___WORD ___s   = ___INT(___atomic_word_load(___seq_p + ___idx, 0));
           ___WORD ___exp = (___pos << 1) + 1;
           ___WORD ___dif = ___s - ___exp;
           if (___dif == 0) {
             ___WORD ___new_h = ((___pos + 1) << 1) | (___raw_h & 1);
             if (___atomic_word_cas(___head_p, ___FIX(___raw_h), ___FIX(___new_h), 0) == ___FIX(___raw_h)) {
               __atomic_thread_fence(__ATOMIC_ACQUIRE);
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
             ___WORD ___tp = ___INT(___atomic_word_load(___tail_p, 0)) >> 2;
             if (___tp > ___pos) {
#if defined(__aarch64__)
               __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
               __asm__ __volatile__(\"pause\");
#endif
               continue;
             }
             ___res = ___ARG2;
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
                   /* Strict SPSC ownership: never push tail on consumer thread; wake producer with %CH-RETRY */
                   ___after_tail = ___INT(___atomic_word_load(___tail_p, 0)) >> 2;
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
                 ___SCMOBJ ___wake_val = ___pushed ? ___TRU : ___ARG3;
                 if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___MEM_ALLOCATED(___wake_val)) {
                   ___GC_WRITE_BARRIER(___ps, ___txf, &___sk_f[3], ___wake_val);
                 }
                 ___WORD_STORE_RELAXED(&___sk_f[3], ___wake_val);
                 if (___can_dq && (!___can_lifo || (___after_tail - (___pop_pos + 1)) > 1)) {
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
    ch empty-tag retry-tag wake-tx-tag wake-rx-tag ctx)
   (if (fx<= (%ch-cap ch) 0)
       retry-tag
       (let ((item (%vyukov-try-pop-c! ch empty-tag retry-tag)))
         (if (or (eq? item empty-tag) (eq? item retry-tag))
             item
             (if (and ctx (%ch-tx-any-waiters-seq? ch))
                 (begin (%wctx-picked-n-set! ctx item) wake-tx-tag)
                 item))))))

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
                     (%spin-unlock! lock)
                     #f))))))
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
             (item (%ch-recv-fast-c! ch %CH-EMPTY %CH-RETRY %CH-WAKE-TX %CH-WAKE-RX ctx)))
        (cond
          ((eq? item %CH-EMPTY) (%fiber-recv-park! ch ctx))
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
          (let ((item (%ch-recv-fast-c! ch %CH-EMPTY %CH-RETRY %CH-WAKE-TX %CH-WAKE-RX ctx)))
            (cond
              ((eq? item %CH-EMPTY)
               (if (%ch-closed-seq? ch)
                   (%ch-drain-closed-or-eof! ch)
                   default))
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
                       ((%ch-closed-seq? ch)
                        (%spin-unlock! lock)
                        #!eof)
                       (else
                        (%spin-unlock! lock)
                        default)))))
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

;; Publish woken peer(s) from private LIFO onto the stealable local deque so
;; multi-item batch producer/consumer pipelines run in parallel across cores.
(define (%ch-flush-lifo-to-dq!)
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (let ((prev (%wctx-lifo ctx)))
          (if prev
              (let ((prev-n (%wctx-lifo-n ctx)))
                (%wctx-lifo-set! ctx #f)
                (%wctx-lifo-n-set! ctx #f)
                (%sched-push-dq-pair! ctx prev prev-n)))))))

;; Batched waiter wakeups for lock-free batched Vyukov ring operations.
;; Always invokes the first wake when k > 0 so stale rx_wait / tx_wait bits
;; are cleared via Dekker re-check when no waiters remain.
(define (%ch-wake-n-receivers! ch k)
  (if (fx> k 0)
      (begin
        (%ch-wake-one-receiver! ch)
        (let loop ((rem (fx- k 1)))
          (if (and (fx> rem 0) (%ch-rx-any-waiters-seq? ch))
              (begin
                (%ch-wake-one-receiver! ch)
                (loop (fx- rem 1)))))
        (if (fx> k 1) (%ch-flush-lifo-to-dq!)))))

(define (%ch-wake-n-senders! ch k)
  (if (fx> k 0)
      (begin
        (%ch-wake-one-sender! ch)
        (let loop ((rem (fx- k 1)))
          (if (and (fx> rem 0) (%ch-tx-any-waiters-seq? ch))
              (begin
                (%ch-wake-one-sender! ch)
                (loop (fx- rem 1)))))
        (if (fx> k 1) (%ch-flush-lifo-to-dq!)))))

;; Fence-amortized single-CAS batched push of up to min(count, cap) items from
;; vec[start .. start+count-1] into a bounded Vyukov ring channel.
;; Zero per-slot LDAR/STLR, zero seq_cst fences on uncontended batches!
(define (%ch-try-send-batch-c! ch vec start count)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD *___tail_base = ___BODY_AS(___f[5], ___tVECTOR);
     ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___tail_base);
     ___WORD ___raw_t0 = ___INT(___atomic_word_load(___tail_p, 0));
     if (___raw_t0 & 1) {
       ___RESULT = ___FIX(-1);
     } else {
       ___WORD ___cap = ___INT(___f[1]);
       if (___cap <= 0) {
         ___RESULT = ___FIX(-3);
       } else {
         ___WORD ___mask = ___INT(___f[2]);
         ___SCMOBJ ___buf = ___f[3];
         ___SCMOBJ ___seq = ___f[4];
         ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
         ___WORD *___vec_p = ___BODY_AS(___ARG2, ___tVECTOR);
         ___WORD ___start = ___INT(___ARG3);
         ___WORD ___count = ___INT(___ARG4);
         ___WORD ___limit = (___count < ___cap) ? ___count : ___cap;
         ___SCMOBJ ___out = ___FIX(-2);
         if (___seq == ___FAL) {
           /* Zero-seq[] cached-index SPSC batch push: 1 single release CAS for k items! */
           ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[6], ___tVECTOR));
           int ___tries;
           for (___tries = 0; ___tries < 64; ___tries++) {
             ___WORD ___raw_t = (___tries == 0) ? ___raw_t0 : ___INT(___atomic_word_load(___tail_p, 0));
             if (___raw_t & 1) { ___out = ___FIX(-1); break; }
             ___WORD ___pos = ___raw_t >> 2;
             ___WORD ___chd = ___INT(___tail_base[1]);
             ___WORD ___avail = ___cap - (___pos - ___chd);
             if (___avail < ___limit) {
               ___chd = ___INT(___atomic_word_load(___head_p, 1)) >> 1;
               ___tail_base[1] = ___FIX(___chd);
               ___avail = ___cap - (___pos - ___chd);
             }
             if (___avail <= 0) { ___out = ___FIX(0); break; }
             ___WORD ___k = (___limit < ___avail) ? ___limit : ___avail;
             int ___satb = (___ps->mem.satb_active_ != 0);
             ___WORD ___i;
             for (___i = 0; ___i < ___k; ___i++) {
               ___WORD ___p = ___pos + ___i;
               ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
               ___WORD *___slot = ___buf_p + ___idx;
               ___SCMOBJ ___v = ___vec_p[___start + ___i];
               if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___v)) {
                 ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___v);
               }
               ___WORD_STORE_RELAXED(___slot, ___v);
             }
             ___WORD ___new_t = ((___pos + ___k) << 2) | (___raw_t & 2);
             if (___atomic_word_cas(___tail_p, ___FIX(___raw_t), ___FIX(___new_t), 2) == ___FIX(___raw_t)) {
               ___out = (___raw_t & 2) ? ___FIX(-(___k + 10)) : ___FIX(___k);
               break;
             }
           }
         } else {
           ___VOLATILE ___WORD *___seq_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR));
           int ___tries;
           for (___tries = 0; ___tries < 64; ___tries++) {
             ___WORD ___raw_t = (___tries == 0) ? ___raw_t0 : ___INT(___atomic_word_load(___tail_p, 0));
             if (___raw_t & 1) {
               ___out = ___FIX(-1);
               break;
             }
             ___WORD ___pos = ___raw_t >> 2;
             ___WORD ___k = 0;
             ___WORD ___first_dif = 0;
             while (___k < ___limit) {
               ___WORD ___p = ___pos + ___k;
               ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
               ___WORD ___s = ___INT(___atomic_word_load(___seq_p + ___idx, 0));
               ___WORD ___exp = ___p << 1;
               ___WORD ___dif = ___s - ___exp;
               if (___dif == 0) {
                 ___k++;
               } else {
                 if (___k == 0) ___first_dif = ___dif;
                 break;
               }
             }
             if (___k == 0) {
               if (___first_dif < 0) {
                 ___out = ___FIX(0);
                 break;
               }
               continue;
             }
             ___WORD ___new_t = ((___pos + ___k) << 2) | (___raw_t & 2);
             if (___atomic_word_cas(___tail_p, ___FIX(___raw_t), ___FIX(___new_t), 0) == ___FIX(___raw_t)) {
               __atomic_thread_fence(__ATOMIC_ACQUIRE);
               int ___satb = (___ps->mem.satb_active_ != 0);
               ___WORD ___i;
               for (___i = 0; ___i < ___k; ___i++) {
                 ___WORD ___p = ___pos + ___i;
                 ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
                 ___WORD *___slot = ___buf_p + ___idx;
                 ___SCMOBJ ___v = ___vec_p[___start + ___i];
                 if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___v)) {
                   ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___v);
                 }
                 ___WORD_STORE_RELAXED(___slot, ___v);
               }
               __atomic_thread_fence(__ATOMIC_RELEASE);
               for (___i = 0; ___i < ___k; ___i++) {
                 ___WORD ___p = ___pos + ___i;
                 ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
                 ___atomic_word_store(___seq_p + ___idx, ___FIX((___p << 1) + 1), 0);
               }
               ___out = (___raw_t & 2) ? ___FIX(-(___k + 10)) : ___FIX(___k);
               break;
             }
           }
         }
         ___RESULT = ___out;
       }
     }"
    ch vec start count)
   (if (%ch-closed-seq? ch)
       -1
       (if (fx<= (%ch-cap ch) 0)
           -3
           (let loop ((i 0))
             (if (fx= i count)
                 (if (and (fx> i 0) (%ch-rx-any-waiters-seq? ch))
                     (fx- 0 (fx+ i 10))
                     i)
                 (let ((st (%vyukov-try-push-c! ch (vector-ref vec (fx+ start i)))))
                   (cond
                     ((or (fx= st 0) (fx= st 1)) (loop (fx+ i 1)))
                     ((fx= st 6) (if (fx= i 0) -1 (if (%ch-rx-any-waiters-seq? ch) (fx- 0 (fx+ i 10)) i)))
                     ((fx= st 3) (loop i))
                     (else
                      (if (and (fx> i 0) (%ch-rx-any-waiters-seq? ch))
                          (fx- 0 (fx+ i 10))
                          i))))))))))

;; Fence-amortized single-CAS batched pop of up to min(count, cap) committed items
;; from a bounded Vyukov/SPSC ring channel into vec[start .. start+k-1].
;; Zero per-slot LDAR/STLR, zero seq_cst fences on uncontended batches!
(define (%ch-try-recv-batch-c! ch vec start count)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___WORD ___cap = ___INT(___f[1]);
     if (___cap <= 0) {
       ___RESULT = ___FIX(-3);
     } else {
       ___WORD ___mask = ___INT(___f[2]);
       ___SCMOBJ ___buf = ___f[3];
       ___SCMOBJ ___seq = ___f[4];
       ___WORD *___head_base = ___BODY_AS(___f[6], ___tVECTOR);
       ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___head_base);
       ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR);
       ___SCMOBJ ___vec = ___ARG2;
       ___WORD *___vec_p = ___BODY_AS(___vec, ___tVECTOR);
       ___WORD ___start = ___INT(___ARG3);
       ___WORD ___count = ___INT(___ARG4);
       ___WORD ___limit = (___count < ___cap) ? ___count : ___cap;
       ___SCMOBJ ___out = ___FIX(-2);
       if (___seq == ___FAL) {
         /* Zero-seq[] cached-index SPSC batch pop: 1 single release CAS for k items! */
         ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[5], ___tVECTOR));
         int ___tries;
         for (___tries = 0; ___tries < 64; ___tries++) {
           ___WORD ___raw_h = ___INT(___atomic_word_load(___head_p, 0));
           ___WORD ___pos = ___raw_h >> 1;
           ___WORD ___ctl = ___INT(___head_base[1]);
           ___WORD ___avail = ___ctl - ___pos;
           if (___avail < ___limit) {
             ___ctl = ___INT(___atomic_word_load(___tail_p, 1)) >> 2;
             ___head_base[1] = ___FIX(___ctl);
             ___avail = ___ctl - ___pos;
           }
           if (___avail <= 0) { ___out = ___FIX(0); break; }
           ___WORD ___k = (___limit < ___avail) ? ___limit : ___avail;
           int ___satb = (___ps->mem.satb_active_ != 0);
           ___WORD ___i;
           for (___i = 0; ___i < ___k; ___i++) {
             ___WORD ___p = ___pos + ___i;
             ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
             ___WORD *___slot = ___buf_p + ___idx;
             ___SCMOBJ ___item = ___WORD_LOAD_RELAXED(___slot);
             ___WORD *___dst = ___vec_p + ___start + ___i;
             if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___item)) {
               ___GC_WRITE_BARRIER(___ps, ___vec, ___dst, ___item);
             }
             ___WORD_STORE_RELAXED(___dst, ___item);
             if (___EXPECT_FALSE(___satb)) {
               ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___FAL);
             }
             ___WORD_STORE_RELAXED(___slot, ___FAL);
           }
           ___WORD ___new_h = ((___pos + ___k) << 1) | (___raw_h & 1);
           if (___atomic_word_cas(___head_p, ___FIX(___raw_h), ___FIX(___new_h), 2) == ___FIX(___raw_h)) {
             ___out = (___raw_h & 1) ? ___FIX(-(___k + 10)) : ___FIX(___k);
             break;
           }
           /* Restore slots if CAS failed (concurrent tx_wait set) before retry */
           for (___i = 0; ___i < ___k; ___i++) {
             ___WORD ___p = ___pos + ___i;
             ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
             ___WORD *___slot = ___buf_p + ___idx;
             ___SCMOBJ ___item = ___vec_p[___start + ___i];
             if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___item)) {
               ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___item);
             }
             ___WORD_STORE_RELAXED(___slot, ___item);
           }
         }
       } else {
         ___VOLATILE ___WORD *___seq_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR));
         int ___tries;
         for (___tries = 0; ___tries < 64; ___tries++) {
           ___WORD ___raw_h = ___INT(___atomic_word_load(___head_p, 0));
           ___WORD ___pos = ___raw_h >> 1;
           ___WORD ___k = 0;
           ___WORD ___first_dif = 0;
           while (___k < ___limit) {
             ___WORD ___p = ___pos + ___k;
             ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
             ___WORD ___s = ___INT(___atomic_word_load(___seq_p + ___idx, 0));
             ___WORD ___exp = (___p << 1) + 1;
             ___WORD ___dif = ___s - ___exp;
             if (___dif == 0) {
               ___k++;
             } else {
               if (___k == 0) ___first_dif = ___dif;
               break;
             }
           }
           if (___k == 0) {
             if (___first_dif < 0) {
               ___out = ___FIX(0);
               break;
             }
             continue;
           }
           ___WORD ___new_h = ((___pos + ___k) << 1) | (___raw_h & 1);
           if (___atomic_word_cas(___head_p, ___FIX(___raw_h), ___FIX(___new_h), 0) == ___FIX(___raw_h)) {
             __atomic_thread_fence(__ATOMIC_ACQUIRE);
             int ___satb = (___ps->mem.satb_active_ != 0);
             ___WORD ___i;
             for (___i = 0; ___i < ___k; ___i++) {
               ___WORD ___p = ___pos + ___i;
               ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
               ___WORD *___slot = ___buf_p + ___idx;
               ___SCMOBJ ___item = ___WORD_LOAD_RELAXED(___slot);
               ___WORD *___dst = ___vec_p + ___start + ___i;
               if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___item)) {
                 ___GC_WRITE_BARRIER(___ps, ___vec, ___dst, ___item);
               }
               ___WORD_STORE_RELAXED(___dst, ___item);
               if (___EXPECT_FALSE(___satb)) {
                 ___GC_WRITE_BARRIER(___ps, ___buf, ___slot, ___FAL);
               }
               ___WORD_STORE_RELAXED(___slot, ___FAL);
             }
             __atomic_thread_fence(__ATOMIC_RELEASE);
             for (___i = 0; ___i < ___k; ___i++) {
               ___WORD ___p = ___pos + ___i;
               ___WORD ___idx = (___mask >= 0) ? (___p & ___mask) : (___p % ___cap);
               ___atomic_word_store(___seq_p + ___idx, ___FIX((___p + ___cap) << 1), 0);
             }
             ___out = (___raw_h & 1) ? ___FIX(-(___k + 10)) : ___FIX(___k);
             break;
           }
         }
       }
       ___RESULT = ___out;
     }"
    ch vec start count)
   (if (fx<= (%ch-cap ch) 0)
       -3
       (let loop ((i 0))
         (if (fx= i count)
             (if (and (fx> i 0) (%ch-tx-any-waiters-seq? ch))
                 (fx- 0 (fx+ i 10))
                 i)
             (let ((item (%vyukov-try-pop-c! ch %CH-EMPTY %CH-RETRY)))
               (cond
                 ((eq? item %CH-EMPTY)
                  (if (and (fx> i 0) (%ch-tx-any-waiters-seq? ch))
                      (fx- 0 (fx+ i 10))
                      i))
                 ((eq? item %CH-RETRY) (loop i))
                 (else
                  (vector-set! vec (fx+ start i) item)
                  (loop (fx+ i 1))))))))))

(define (fiber-try-send-batch! ch vec #!optional (start 0) (count #f))
  (if (not (fiber-channel? ch))
      (error "fiber-try-send-batch!: expected fiber-channel" ch))
  (if (not (vector? vec))
      (error "fiber-try-send-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (cnt (if count count (if (fixnum? start) (fx- vlen start) -1))))
    (if (not (and (fixnum? start) (fixnum? cnt)
                  (fx>= start 0) (fx>= cnt 0)
                  (fx<= start vlen) (fx<= cnt (fx- vlen start))))
        (error "fiber-try-send-batch!: invalid range" vec start cnt))
    (if (fx= cnt 0)
        (if (%ch-closed-seq? ch)
            (error "fiber-try-send-batch!: channel closed" ch)
            0)
        (let loop ()
          (let ((r (%ch-try-send-batch-c! ch vec start cnt)))
            (cond
              ((fx> r 0) r)
              ((fx= r 0) 0)
              ((fx= r -1) (error "fiber-try-send-batch!: channel closed" ch))
              ((fx= r -2) (loop))
              ((fx<= r -10)
               (let ((k (fx- (fx- 0 r) 10)))
                 (%ch-wake-n-receivers! ch k)
                 k))
              (else
               ;; Unbuffered channel fallback (cap == 0): hand off directly to parked receivers
               (let uloop ((i 0))
                 (if (fx= i cnt)
                     i
                     (if (and (fx> i 0) (%ch-closed-seq? ch))
                         i
                         (if (fiber-try-send! ch (vector-ref vec (fx+ start i)))
                             (uloop (fx+ i 1))
                             i)))))))))))

(define (fiber-try-recv-batch! ch vec #!optional (start 0) (count #f))
  (if (not (fiber-channel? ch))
      (error "fiber-try-recv-batch!: expected fiber-channel" ch))
  (if (not (vector? vec))
      (error "fiber-try-recv-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (cnt (if count count (if (fixnum? start) (fx- vlen start) -1))))
    (if (not (and (fixnum? start) (fixnum? cnt)
                  (fx>= start 0) (fx>= cnt 0)
                  (fx<= start vlen) (fx<= cnt (fx- vlen start))))
        (error "fiber-try-recv-batch!: invalid range" vec start cnt))
    (if (fx= cnt 0)
        0
        (let loop ()
          (let ((r (%ch-try-recv-batch-c! ch vec start cnt)))
            (cond
              ((fx> r 0) r)
              ((fx= r 0)
               (if (%ch-closed-seq? ch)
                   (let ((v0 (%ch-drain-closed-or-eof! ch)))
                     (if (eof-object? v0)
                         #!eof
                         (begin
                           (vector-set! vec start v0)
                           (if (fx= cnt 1)
                               1
                               (let ((r2 (%ch-try-recv-batch-c! ch vec (fx+ start 1) (fx- cnt 1))))
                                 (cond
                                   ((fx> r2 0) (fx+ 1 r2))
                                   ((fx<= r2 -10)
                                    (let ((k2 (fx- (fx- 0 r2) 10)))
                                      (%ch-wake-n-senders! ch k2)
                                      (fx+ 1 k2)))
                                   (else 1)))))))
                   0))
              ((fx= r -2) (loop))
              ((fx<= r -10)
               (let ((k (fx- (fx- 0 r) 10)))
                 (%ch-wake-n-senders! ch k)
                 k))
              (else
               ;; Unbuffered channel fallback (cap == 0)
               (let uloop ((i 0))
                 (if (fx= i cnt)
                     i
                     (let ((v (fiber-try-recv! ch %CH-EMPTY)))
                       (cond
                         ((eof-object? v) (if (fx= i 0) #!eof i))
                         ((eq? v %CH-EMPTY) i)
                         (else
                          (vector-set! vec (fx+ start i) v)
                          (uloop (fx+ i 1))))))))))))))

;; Blocking batched send: delivers all `count` items from vec[start .. start+count-1]
;; using single-CAS ring chunks and blocking via fiber-send! only when the ring is
;; temporarily full. Raises on closed channel; returns `count` on full delivery.
(define (fiber-send-batch! ch vec #!optional (start 0) (count #f))
  (if (not (fiber-channel? ch))
      (error "fiber-send-batch!: expected fiber-channel" ch))
  (if (not (vector? vec))
      (error "fiber-send-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (cnt (if count count (if (fixnum? start) (fx- vlen start) -1))))
    (if (not (and (fixnum? start) (fixnum? cnt)
                  (fx>= start 0) (fx>= cnt 0)
                  (fx<= start vlen) (fx<= cnt (fx- vlen start))))
        (error "fiber-send-batch!: invalid range" vec start cnt))
    (if (fx= cnt 0)
        (if (%ch-closed-seq? ch)
            (error "fiber-send-batch!: channel closed" ch)
            0)
        (let loop ((off 0))
          (if (fx= off cnt)
              cnt
              (let ((r (%ch-try-send-batch-c! ch vec (fx+ start off) (fx- cnt off))))
                (cond
                  ((fx> r 0) (loop (fx+ off r)))
                  ((fx= r 0)
                   (fiber-send! ch (vector-ref vec (fx+ start off)))
                   (loop (fx+ off 1)))
                  ((fx= r -1) (error "fiber-send-batch!: channel closed" ch))
                  ((fx= r -2) (loop off))
                  ((fx<= r -10)
                   (let ((k (fx- (fx- 0 r) 10)))
                     (%ch-wake-n-receivers! ch k)
                     (loop (fx+ off k))))
                  (else
                   ;; Unbuffered channel (cap == 0): deliver every item via rendezvous
                   (let uloop ((i off))
                     (if (fx= i cnt)
                         cnt
                         (begin
                           (fiber-send! ch (vector-ref vec (fx+ start i)))
                           (uloop (fx+ i 1)))))))))))))

;; Blocking batched receive: receives between 1 and `count` items into
;; vec[start .. start+k-1] (0 when count == 0), blocking via fiber-recv! only
;; when empty and opportunistically draining additional buffered items in one
;; CAS once woken. Returns #!eof strictly when closed and completely drained.
(define (fiber-recv-batch! ch vec #!optional (start 0) (count #f))
  (if (not (fiber-channel? ch))
      (error "fiber-recv-batch!: expected fiber-channel" ch))
  (if (not (vector? vec))
      (error "fiber-recv-batch!: expected vector" vec))
  (let* ((vlen (vector-length vec))
         (cnt (if count count (if (fixnum? start) (fx- vlen start) -1))))
    (if (not (and (fixnum? start) (fixnum? cnt)
                  (fx>= start 0) (fx>= cnt 0)
                  (fx<= start vlen) (fx<= cnt (fx- vlen start))))
        (error "fiber-recv-batch!: invalid range" vec start cnt))
    (if (fx= cnt 0)
        0
        (let loop ()
          (let ((r (%ch-try-recv-batch-c! ch vec start cnt)))
            (cond
              ((fx> r 0) r)
              ((fx= r 0)
               (let ((v0 (fiber-recv! ch)))
                 (if (eof-object? v0)
                     #!eof
                     (begin
                       (vector-set! vec start v0)
                       (if (fx= cnt 1)
                           1
                           (let ((r2 (%ch-try-recv-batch-c! ch vec (fx+ start 1) (fx- cnt 1))))
                             (cond
                               ((fx> r2 0) (fx+ 1 r2))
                               ((fx<= r2 -10)
                                (let ((k2 (fx- (fx- 0 r2) 10)))
                                  (%ch-wake-n-senders! ch k2)
                                  (fx+ 1 k2)))
                               (else 1))))))))
              ((fx= r -2) (loop))
              ((fx<= r -10)
               (let ((k (fx- (fx- 0 r) 10)))
                 (%ch-wake-n-senders! ch k)
                 k))
              (else
               ;; Unbuffered channel (cap == 0): block for first item, then grab any ready senders
               (let ((v0 (fiber-recv! ch)))
                 (if (eof-object? v0)
                     #!eof
                     (begin
                       (vector-set! vec start v0)
                       (let uloop ((i 1))
                         (if (fx= i cnt)
                             i
                             (let ((v (fiber-try-recv! ch %CH-EMPTY)))
                               (if (or (eof-object? v) (eq? v %CH-EMPTY))
                                   i
                                   (begin
                                     (vector-set! vec (fx+ start i) v)
                                     (uloop (fx+ i 1)))))))))))))))))

(define (fiber-channel-closed? ch)
  (if (not (fiber-channel? ch))
      (error "fiber-channel-closed?: expected fiber-channel" ch)
      (%ch-closed-seq? ch)))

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
          (begin
            (%ch-sel-wake-entry! (car ss))
            (sloop2 (cdr ss)))))
    #!void))

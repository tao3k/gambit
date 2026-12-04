;;;============================================================================

;;; File: "channel-recv.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Fused Direct-Handoff Recv-Park, Slow-Path FIFO Recv & Unbuffered Rendezvous

;; Single-C-block fused Dekker park-recv for empty buffered channels.
;; Returns: #t if parked cleanly, #f if race (item arrived or sender parked),
;; or retry-tag if lock spin budget exhausted.
(define (%ch-park-recv-c! ch fk retry-tag)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___lock_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[9], ___tVECTOR));
     int ___got = 0;
     int ___i;
     for (___i = 0; ___i < 64; ___i++) {
       if (___atomic_word_cas(___lock_p, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) {
         ___got = 1;
         break;
       }
#if defined(__aarch64__)
       __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
       __asm__ __volatile__(\"pause\");
#endif
     }
     if (!___got) {
       ___RESULT = ___ARG3;
     } else {
       ___VOLATILE ___WORD *___rxw_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[7], ___tVECTOR));
       ___WORD ___cur_rxw = ___INT(___WORD_LOAD_RELAXED(___CAST(___WORD*, ___rxw_p)));
       ___atomic_word_store(___rxw_p, ___FIX(___cur_rxw + 1), 4);
       ___WORD ___cap  = ___INT(___f[1]);
       ___WORD ___mask = ___INT(___f[2]);
       ___SCMOBJ ___seq = ___f[4];
       ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[5], ___tVECTOR));
       ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[6], ___tVECTOR));
       for (;;) {
         ___WORD ___rt0 = ___INT(___atomic_word_load(___tail_p, 4));
         if (___rt0 & 2) break;
         if (___atomic_word_cas(___tail_p, ___FIX(___rt0), ___FIX(___rt0 | 2), 4) == ___FIX(___rt0)) break;
       }
       ___WORD ___raw_h = ___INT(___atomic_word_load(___head_p, 4));
       ___WORD ___raw_t = ___INT(___atomic_word_load(___tail_p, 4));
       ___WORD ___pos = ___raw_h >> 1;
       int ___slot_empty = 1;
       if (___seq != ___FAL) {
         ___VOLATILE ___WORD *___seq_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR));
         ___WORD ___idx = (___mask >= 0) ? (___pos & ___mask) : (___pos % ___cap);
         ___WORD ___s   = ___INT(___atomic_word_load(___seq_p + ___idx, 4));
         ___slot_empty = (___s - ((___pos << 1) + 1) < 0);
       }
       ___SCMOBJ ___swq = ___f[11];
       ___WORD *___swq_f = ___BODY_AS(___swq, ___tSTRUCTURE);
       ___WORD *___txf_p = ___BODY_AS(___f[8], ___tVECTOR) + 1;
       if ((___raw_t & 1) == 0 && (___raw_t >> 2) == ___pos &&
           ___slot_empty && ___swq_f[1] == ___FAL &&
           ___gc_atomic_slot_load(___txf_p, 4) == ___FAL) {
         ___SCMOBJ ___rwq = ___f[10];
         ___WORD *___rwq_f = ___BODY_AS(___rwq, ___tSTRUCTURE);
         ___SCMOBJ ___fk = ___ARG2;
         ___WORD *___fk_f = ___BODY_AS(___fk, ___tSTRUCTURE);
         ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[4], ___FAL);
         ___WORD_STORE_RELAXED(&___fk_f[4], ___FAL);
         ___SCMOBJ ___t = ___rwq_f[2];
         if (___t == ___FAL) {
           ___GC_WRITE_BARRIER(___ps, ___rwq, &___rwq_f[1], ___fk);
           ___WORD_STORE_RELAXED(&___rwq_f[1], ___fk);
           ___GC_WRITE_BARRIER(___ps, ___rwq, &___rwq_f[2], ___fk);
           ___WORD_STORE_RELAXED(&___rwq_f[2], ___fk);
         } else {
           ___WORD *___t_f = ___BODY_AS(___t, ___tSTRUCTURE);
           ___GC_WRITE_BARRIER(___ps, ___t, &___t_f[4], ___fk);
           ___WORD_STORE_RELAXED(&___t_f[4], ___fk);
           ___GC_WRITE_BARRIER(___ps, ___rwq, &___rwq_f[2], ___fk);
           ___WORD_STORE_RELAXED(&___rwq_f[2], ___fk);
         }
         ___atomic_word_store(___lock_p, ___FIX(0), 2);
         ___RESULT = ___TRU;
       } else {
         ___atomic_word_store(___rxw_p, ___FIX(___cur_rxw), 4);
         ___atomic_word_store(___lock_p, ___FIX(0), 2);
         ___RESULT = ___FAL;
       }
     }"
    ch fk retry-tag)
   #f))

;; Single-C-block fused freelist pop + lock-free rx-fast Dekker park-recv
;; (with fallback to ch.lock + rwq when rx-fast occupied) + LIFO %fiber-k pop.
;; Returns:
;;   %fiber-k : parked cleanly and popped next runnable %fiber-k directly from ctx.lifo
;;   1        : parked cleanly, caller dispatches via %sched-switch-next!
;;   2        : race on rwq path (item arrived or sender parked); fk-pool untouched
;;   3        : spinlock budget exhausted; fk-pool untouched
;;   4        : fk-pool empty; caller allocates %fiber-k in Scheme
;;   5        : pending nursery batch > 0; caller flushes in slow path
;;   6        : race on rx-fast canceled via exchange; caller wakes ctx.picked-n with %CH-RETRY
(define (%ch-park-recv-and-pop-c! ctx ch raw-k)
  (##declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "do {
     ___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     if (___INT(___ctx_f[14]) > 0) {
       ___RESULT = ___FIX(5);
     } else {
       ___SCMOBJ ___fk = ___ctx_f[10];
       if (___fk == ___FAL) {
         ___RESULT = ___FIX(4);
       } else {
         ___WORD *___fk_head_f = ___BODY_AS(___fk, ___tSTRUCTURE);
         if (fiber_fk_pool_flush_if_mature(___ps, ___ARG1, ___ctx_f, ___fk_head_f)) {
           ___RESULT = ___FIX(4);
           break;
         }
         ___SCMOBJ ___fk_type = ___fk_head_f[0];
         /* Never publish raw-k while still on raw-k's stack unless inline LIFO switch is eligible */
         ___SCMOBJ ___lifo0 = ___ctx_f[6];
         if (___lifo0 == ___FAL || !___STRUCTUREP(___lifo0)) {
           ___RESULT = ___FIX(4);
           break;
         }
         if (!___ps->context || !___ps->context->stack_break || !___ps->mem.alloc_stack_limit_ ||
             ___ps->context->stack_break <= ___ps->mem.alloc_stack_limit_ + 768) {
           ___RESULT = ___FIX(4);
           break;
         }
         ___WORD ___ticks0 = ___INT(___ctx_f[8]);
         ___WORD *___sch0 = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
         if ((___ticks0 & 63) == 63 && ___INT(___ctx_f[2]) >= ___INT(___sch0[12])) {
           ___RESULT = ___FIX(4);
           break;
         }
         if ((___ticks0 & 31) == 31) {
           ___VOLATILE ___WORD *___gp0 = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch0[4], ___tVECTOR));
           if (___INT(___atomic_word_load(___gp0, 0)) > 0) {
             ___RESULT = ___FIX(4);
             break;
           }
         }
         if (___INT(___ctx_f[7]) >= 8) {
           ___WORD *___dq0 = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
           ___VOLATILE ___WORD *___dh0 = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq0[2], ___tVECTOR));
           ___VOLATILE ___WORD *___dt0 = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq0[3], ___tVECTOR));
           if (___INT(___atomic_word_load(___dt0, 0)) > ___INT(___atomic_word_load(___dh0, 0))) {
             ___RESULT = ___FIX(4);
             break;
           }
         }
         ___WORD *___lf0 = ___BODY_AS(___lifo0, ___tSTRUCTURE);
         if (___lf0[0] != ___fk_type || ___lf0[2] != ___FAL) {
           ___RESULT = ___FIX(4);
           break;
         }
         ___WORD *___f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
         ___SCMOBJ ___rxw_vec = ___f[7];
         ___WORD *___rxw_base = ___BODY_AS(___rxw_vec, ___tVECTOR);
         ___VOLATILE ___WORD *___rxw_p = ___CAST(___VOLATILE ___WORD*, ___rxw_base);
         ___WORD *___rxf_p = ___rxw_base + 1;
         ___WORD *___txw_base = ___BODY_AS(___f[8], ___tVECTOR);
         ___VOLATILE ___WORD *___txw_p = ___CAST(___VOLATILE ___WORD*, ___txw_base);
         ___WORD *___txf_p = ___txw_base + 1;
         ___WORD ___cap  = ___INT(___f[1]);
         ___WORD ___mask = ___INT(___f[2]);
         ___SCMOBJ ___seq = ___f[4];
         ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[5], ___tVECTOR));
         ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[6], ___tVECTOR));
         int ___parked = 0;
         int ___canceled = 0;
         /* Fast path: lock-free single-waiter rx-fast slot + rx_wait bit in ch.tail (0 spinlocks!) */
         ___WORD ___rt0 = ___INT(___atomic_word_load(___tail_p, 0));
         ___WORD ___rh0 = ___INT(___atomic_word_load(___head_p, 0));
         if ((___rt0 & 1) == 0 &&
             (___rt0 >> 2) == (___rh0 >> 1) &&
             ___gc_atomic_slot_load(___rxf_p, 0) == ___FAL) {
           ___WORD *___fk_f = ___fk_head_f;
           ___SCMOBJ ___pool_nxt = ___fk_f[4];
           int ___satb = (___ps->mem.satb_active_ != 0);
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
           if (___gc_atomic_slot_cas(___ps, ___rxw_vec, ___rxf_p, ___FAL, ___fk, 4,
                                     ___EXT(___gc_write_barrier_slow),
                                     ___EXT(___gc_satb_barrier_val)) == ___FAL) {
             /* Commit private freelist pop */
             ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___pool_nxt);
             ___WORD_STORE_RELAXED(&___ctx_f[10], ___pool_nxt);
             ___ctx_f[11] = ___FIX(___INT(___ctx_f[11]) - 1);
             /* Single-word CAS publication/reuse of rx_wait bit (bit 1) in ch.tail
                with zero-cache-line reciprocal tx_wait check (Dekker seq_cst ordered) */
             int ___ok_park = 0;
             for (;;) {
               ___WORD ___rt = ___INT(___atomic_word_load(___tail_p, 4));
               ___WORD ___rh = ___INT(___atomic_word_load(___head_p, 4));
               if ((___rt & 1) != 0 || (___rt >> 2) != (___rh >> 1)) {
                 break;
               }
               if (!(___rt & 2)) {
                 if (___atomic_word_cas(___tail_p, ___FIX(___rt), ___FIX(___rt | 2), 4) != ___FIX(___rt)) {
                   continue;
                 }
                 ___rh = ___INT(___atomic_word_load(___head_p, 4));
                 ___rt = ___INT(___atomic_word_load(___tail_p, 4));
                 if ((___rt & 1) != 0 || (___rt >> 2) != (___rh >> 1)) {
                   break;
                 }
               }
               if ((___rh & 1) != 0 &&
                   (___gc_atomic_slot_load(___txf_p, 4) != ___FAL ||
                    ___INT(___atomic_word_load(___txw_p, 4)) > 0)) {
                 break;
               }
               ___ok_park = 1;
               break;
             }
             if (___ok_park) {
               ___parked = 1;
             } else {
               /* Race: ABA-free exchange cancel (never recycle or clear raw_k on prev!) */
               ___SCMOBJ ___prev = ___gc_atomic_slot_exchange(
                 ___ps, ___rxw_vec, ___rxf_p, ___FAL, 4,
                 ___EXT(___gc_write_barrier_slow),
                 ___EXT(___gc_satb_barrier_val));
               if (___prev != ___FAL) {
                 ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___prev);
                 ___WORD_STORE_RELAXED(&___ctx_f[16], ___prev);
                 ___canceled = 1;
               } else {
                 /* Sender already claimed fk and will resume it */
                 ___parked = 1;
               }
             }
           } else {
             /* Initial CAS lost (another receiver occupies rx-fast): restore fk in pool */
             ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[1], ___FAL);
             ___WORD_STORE_RELAXED(&___fk_f[1], ___FAL);
             ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[4], ___pool_nxt);
             ___WORD_STORE_RELAXED(&___fk_f[4], ___pool_nxt);
           }
         }
         if (___canceled) {
           ___RESULT = ___FIX(6);
         } else if (!___parked) {
           /* Fallback path: ch.lock + rwq for >=2 concurrent parked receivers */
           ___VOLATILE ___WORD *___lock_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[9], ___tVECTOR));
           int ___got = 0;
           int ___i;
           for (___i = 0; ___i < 64; ___i++) {
             if (___atomic_word_cas(___lock_p, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) {
               ___got = 1;
               break;
             }
#if defined(__aarch64__)
             __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
             __asm__ __volatile__(\"pause\");
#endif
           }
           if (!___got) {
             ___RESULT = ___FIX(3);
           } else {
             ___WORD ___cur_rxw = ___INT(___WORD_LOAD_RELAXED(___CAST(___WORD*, ___rxw_p)));
             ___atomic_word_store(___rxw_p, ___FIX(___cur_rxw + 1), 4);
             for (;;) {
               ___WORD ___rt2 = ___INT(___atomic_word_load(___tail_p, 4));
               if (___rt2 & 2) break;
               if (___atomic_word_cas(___tail_p, ___FIX(___rt2), ___FIX(___rt2 | 2), 4) == ___FIX(___rt2)) break;
             }
             ___WORD ___raw_h = ___INT(___atomic_word_load(___head_p, 4));
             ___WORD ___raw_t = ___INT(___atomic_word_load(___tail_p, 4));
             ___WORD ___pos = ___raw_h >> 1;
             int ___slot_empty = 1;
             if (___seq != ___FAL) {
               ___VOLATILE ___WORD *___seq_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___seq, ___tVECTOR));
               ___WORD ___idx = (___mask >= 0) ? (___pos & ___mask) : (___pos % ___cap);
               ___WORD ___s   = ___INT(___atomic_word_load(___seq_p + ___idx, 4));
               ___slot_empty = (___s - ((___pos << 1) + 1) < 0);
             }
             ___SCMOBJ ___swq = ___f[11];
             ___WORD *___swq_f = ___BODY_AS(___swq, ___tSTRUCTURE);
             if ((___raw_t & 1) == 0 && (___raw_t >> 2) == ___pos &&
                 ___slot_empty && ___swq_f[1] == ___FAL &&
                 ___gc_atomic_slot_load(___txf_p, 4) == ___FAL) {
               ___WORD *___fk_f = ___fk_head_f;
               ___SCMOBJ ___pool_nxt = ___fk_f[4];
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___pool_nxt);
               ___WORD_STORE_RELAXED(&___ctx_f[10], ___pool_nxt);
               ___ctx_f[11] = ___FIX(___INT(___ctx_f[11]) - 1);
               ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[1], ___ARG3);
               ___WORD_STORE_RELAXED(&___fk_f[1], ___ARG3);
               ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[2], ___FAL);
               ___WORD_STORE_RELAXED(&___fk_f[2], ___FAL);
               ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[3], ___FAL);
               ___WORD_STORE_RELAXED(&___fk_f[3], ___FAL);
               ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[4], ___FAL);
               ___WORD_STORE_RELAXED(&___fk_f[4], ___FAL);
               ___SCMOBJ ___rwq = ___f[10];
               ___WORD *___rwq_f = ___BODY_AS(___rwq, ___tSTRUCTURE);
               ___SCMOBJ ___t = ___rwq_f[2];
               if (___t == ___FAL) {
                 ___GC_WRITE_BARRIER(___ps, ___rwq, &___rwq_f[1], ___fk);
                 ___WORD_STORE_RELAXED(&___rwq_f[1], ___fk);
                 ___GC_WRITE_BARRIER(___ps, ___rwq, &___rwq_f[2], ___fk);
                 ___WORD_STORE_RELAXED(&___rwq_f[2], ___fk);
               } else {
                 ___WORD *___t_f = ___BODY_AS(___t, ___tSTRUCTURE);
                 ___GC_WRITE_BARRIER(___ps, ___t, &___t_f[4], ___fk);
                 ___WORD_STORE_RELAXED(&___t_f[4], ___fk);
                 ___GC_WRITE_BARRIER(___ps, ___rwq, &___rwq_f[2], ___fk);
                 ___WORD_STORE_RELAXED(&___rwq_f[2], ___fk);
               }
               ___atomic_word_store(___lock_p, ___FIX(0), 2);
               ___parked = 1;
             } else {
               ___atomic_word_store(___rxw_p, ___FIX(___cur_rxw), 4);
               ___atomic_word_store(___lock_p, ___FIX(0), 2);
               ___RESULT = ___FIX(2);
             }
           }
         }
         if (___parked) {
           /* Fused LIFO direct-switch candidate check + straggler spill + zero-hop jump */
           ___SCMOBJ ___lifo = ___ctx_f[6];
           if (___lifo != ___FAL && ___STRUCTUREP(___lifo)) {
             ___WORD ___ticks = ___INT(___ctx_f[8]);
             ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
             /* Idle-searcher-aware E-core straggler spill: expose private LIFO to idle P-cores */
             if ((___ticks & 63) == 63 && ___INT(___ctx_f[2]) >= ___INT(___sch_f[12])) {
               ___VOLATILE ___WORD *___srch_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch_f[9], ___tVECTOR));
               ___SCMOBJ ___pk = ___sch_f[11];
               fiber_os_parker_t *___pp = (___pk != ___FAL) ? (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___pk, ___tU64VECTOR)))[0] : 0;
               int ___idle_peer = (___INT(___atomic_word_load(___srch_p, 0)) > 0 ||
                                   (___pp != 0 && (__atomic_load_n(&___pp->park_state, __ATOMIC_RELAXED) >> 32) > 0u));
               if (___idle_peer) {
                 ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
                 ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
                 ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
                 ___WORD ___dt = ___INT(___atomic_word_load(___dt_p, 0));
                 ___WORD ___dh = ___INT(___atomic_word_load(___dh_p, 1));
                 if (___dt - ___dh < 4096) {
                   ___SCMOBJ ___lbuf = ___dq_f[1];
                   ___SCMOBJ ___lnbuf = ___dq_f[4];
                   ___WORD ___didx = ___dt & 4095;
                   ___WORD *___ds = ___BODY_AS(___lbuf, ___tVECTOR) + ___didx;
                   ___WORD *___dns = ___BODY_AS(___lnbuf, ___tVECTOR) + ___didx;
                   ___GC_WRITE_BARRIER(___ps, ___lbuf, ___ds, ___lifo);
                   ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___ds), ___CAST(___WORD, ___lifo), 0);
                   ___GC_WRITE_BARRIER(___ps, ___lnbuf, ___dns, ___FAL);
                   ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___dns), ___CAST(___WORD, ___FAL), 0);
                   ___atomic_word_store(___dt_p, ___FIX(___dt + 1), 2);
                   fiber_parker_wake_one_ptr(___pp, ___srch_p);
                   ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___FAL);
                   ___WORD_STORE_RELAXED(&___ctx_f[6], ___FAL);
                   ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[15], ___FAL);
                   ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
                   ___ctx_f[8] = ___FIX(___ticks + 1);
                   ___ctx_f[7] = ___FIX(0);
                   ___RESULT = ___FIX(7);
                   ___parked = 0;
                 }
               }
             }
             if (___parked) {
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
                   int ___satb2 = (___ps->mem.satb_active_ != 0);
                   ___ctx_f[8] = ___FIX(___ticks + 1);
                   if (___EXPECT_FALSE(___satb2)) {
                     ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___FAL);
                     ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[15], ___FAL);
                   }
                   ___WORD_STORE_RELAXED(&___ctx_f[6], ___FAL);
                   ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
                   ___ctx_f[7] = ___FIX(___streak + 1);
                   ___WORD *___lf = ___BODY_AS(___lifo, ___tSTRUCTURE);
                   if (___lf[0] == ___fk_type && ___lf[2] == ___FAL) {
                     FIBER_FK_RECYCLE_AND_TRY_ONESHOT_RETURN(___ps, ___ARG1, ___ctx_f, ___lifo, ___lf);
                   }
                   ___RESULT = ___lifo;
                 } else {
                   ___RESULT = ___FIX(1);
                 }
               } else {
                 ___RESULT = ___FIX(1);
               }
             }
           } else {
             ___RESULT = ___FIX(1);
           }
         }
       }
     }
     } while (0);"
    ctx ch raw-k)
   4))

(define (%park-recv-buf-slow! ctx raw-k tc ch fast-code)
  (if (fx> (%wctx-nursery-batch ctx) 0) (%nursery-flush! ctx))
  (let ((fk (%alloc-fk! ctx raw-k tc #f)))
    (let ((fast (if (or (fx= fast-code 4) (fx= fast-code 5))
                    (%ch-park-recv-c! ch fk %CH-RETRY)
                    (if (fx= fast-code 3) %CH-RETRY #f))))
      (if (not (eq? fast #t))
          (let ((lock (%ch-lock ch))
                (rwq (%ch-recv-waiters ch))
                (swq (%ch-send-waiters ch))
                (rxw (%ch-rx-waiters ch))
                (txw (%ch-tx-waiters ch)))
            (if (eq? fast %CH-RETRY) (%os-sched-yield!))
            (%spin-lock! lock)
            (%fxatom-set-seq! rxw (fx+ (##vector-ref rxw 0) 1))
            (%ch-set-rx-wait-bit! ch)
            (%seq-cst-fence!)
            (let ((item (%vyukov-try-pop-or! ch %CH-EMPTY)))
              (cond
                ((not (eq? item %CH-EMPTY))
                 (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))
                 (%spin-unlock! lock)
                 (if (%ch-tx-any-waiters-seq? ch)
                     (%ch-wake-one-sender! ch))
                 (%fk-val-set! fk item)
                 (%sched-push-lifo! ctx fk))
                ((%ch-closed-seq? ch)
                 (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))
                 (%spin-unlock! lock)
                 (%fk-val-set! fk %CH-RETRY)
                 (%sched-push-lifo! ctx fk))
                ((let ((sk-fast (%ch-try-pop-txfast-c! ch)))
                   (if sk-fast
                       (begin
                         (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))
                         (%spin-unlock! lock)
                         (%fk-val-set! sk-fast %CH-RETRY)
                         (%fk-val-set! fk %CH-RETRY)
                         (%wake-fk! sk-fast)
                         (%sched-push-lifo! ctx fk)
                         #t)
                       #f))
                 #!void)
                ((not (%wq-empty? swq))
                 (let ((sk (%wq-pop! swq)))
                   (%fxatom-set-seq! txw (fx- (##vector-ref txw 0) 1))
                   (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))
                   (%spin-unlock! lock)
                   (%fk-val-set! sk %CH-RETRY)
                   (%fk-val-set! fk %CH-RETRY)
                   (%wake-fk! sk)
                   (%sched-push-lifo! ctx fk)))
                (else
                 (%wq-push! rwq fk)
                 (%spin-unlock! lock)))))))
    (%sched-switch-next! ctx)))

(define (%park-buf-cancel-on-sched! ctx)
  (let ((w (%wctx-picked-n ctx)))
    (%wctx-picked-n-set! ctx #f)
    (%fk-val-set! w %CH-RETRY)
    (%wake-fk! w)
    (%sched-switch-next! ctx)))

(define (%park-buf-yield-on-sched! ctx)
  (%os-sched-yield!)
  (%sched-switch-next! ctx))

;; Out-of-line lock-free single-waiter rx-fast Dekker park on already-grafted
;; `sched-k` trampoline (keeps hot trampoline I-cache compact, 0 spinlocks,
;; exact 3-way ABA-free exchange cancel).
(macro-if-c-compiled
 (c-declare "
static int fiber_ch_park_recv_sched(___processor_state ___ps,
                                    ___SCMOBJ ___ctx,
                                    ___SCMOBJ ___ch,
                                    ___SCMOBJ ___raw_k) {
  ___SCMOBJ ___temp;
  (void)___temp;
  ___WORD *___ctx_f = ___BODY_AS(___ctx, ___tSTRUCTURE);
  if (___INT(___ctx_f[14]) > 0) return 4;
  ___SCMOBJ ___fk = ___ctx_f[10];
  if (___fk == ___FAL) return 4;
  ___WORD *___fk_f = ___BODY_AS(___fk, ___tSTRUCTURE);
  if (fiber_fk_pool_flush_if_mature(___ps, ___ctx, ___ctx_f, ___fk_f)) return 4;
  ___WORD *___f = ___BODY_AS(___ch, ___tSTRUCTURE);
  ___SCMOBJ ___rxw_vec = ___f[7];
  ___WORD *___rxf_p = ___BODY_AS(___rxw_vec, ___tVECTOR) + 1;
  ___WORD *___txw_base = ___BODY_AS(___f[8], ___tVECTOR);
  ___VOLATILE ___WORD *___txw_p = ___CAST(___VOLATILE ___WORD*, ___txw_base);
  ___WORD *___txf_p = ___txw_base + 1;
  ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[5], ___tVECTOR));
  ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[6], ___tVECTOR));
  ___WORD ___rt0 = ___INT(___atomic_word_load(___tail_p, 0));
  ___WORD ___rh0 = ___INT(___atomic_word_load(___head_p, 0));
  if ((___rt0 & 1) != 0 || (___rt0 >> 2) != (___rh0 >> 1) ||
      ___gc_atomic_slot_load(___rxf_p, 0) != ___FAL) {
    return 4;
  }
  ___SCMOBJ ___pool_nxt = ___fk_f[4];
  int ___satb = (___ps->mem.satb_active_ != 0);
  ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[1], ___raw_k);
  ___WORD_STORE_RELAXED(&___fk_f[1], ___raw_k);
  if (___EXPECT_FALSE(___satb)) {
    ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[2], ___FAL);
    ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[3], ___FAL);
    ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[4], ___FAL);
  }
  ___WORD_STORE_RELAXED(&___fk_f[2], ___FAL);
  ___WORD_STORE_RELAXED(&___fk_f[3], ___FAL);
  ___WORD_STORE_RELAXED(&___fk_f[4], ___FAL);
  if (___gc_atomic_slot_cas(___ps, ___rxw_vec, ___rxf_p, ___FAL, ___fk, 4,
                            ___EXT(___gc_write_barrier_slow),
                            ___EXT(___gc_satb_barrier_val)) != ___FAL) {
    if (___EXPECT_FALSE(___satb)) ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[1], ___FAL);
    ___WORD_STORE_RELAXED(&___fk_f[1], ___FAL);
    ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[4], ___pool_nxt);
    ___WORD_STORE_RELAXED(&___fk_f[4], ___pool_nxt);
    return 4;
  }
  ___GC_WRITE_BARRIER(___ps, ___ctx, &___ctx_f[10], ___pool_nxt);
  ___WORD_STORE_RELAXED(&___ctx_f[10], ___pool_nxt);
  ___ctx_f[11] = ___FIX(___INT(___ctx_f[11]) - 1);
  int ___ok_park = 0;
  for (;;) {
    ___WORD ___rt = ___INT(___atomic_word_load(___tail_p, 4));
    ___WORD ___rh = ___INT(___atomic_word_load(___head_p, 4));
    if ((___rt & 1) != 0 || (___rt >> 2) != (___rh >> 1)) break;
    if (!(___rt & 2)) {
      if (___atomic_word_cas(___tail_p, ___FIX(___rt), ___FIX(___rt | 2), 4) != ___FIX(___rt)) {
        continue;
      }
      ___rh = ___INT(___atomic_word_load(___head_p, 4));
      ___rt = ___INT(___atomic_word_load(___tail_p, 4));
      if ((___rt & 1) != 0 || (___rt >> 2) != (___rh >> 1)) break;
    }
    if ((___rh & 1) != 0 &&
        (___gc_atomic_slot_load(___txf_p, 4) != ___FAL ||
         ___INT(___atomic_word_load(___txw_p, 4)) > 0)) {
      break;
    }
    ___ok_park = 1;
    break;
  }
  if (!___ok_park) {
    ___SCMOBJ ___prev = ___gc_atomic_slot_exchange(
      ___ps, ___rxw_vec, ___rxf_p, ___FAL, 4,
      ___EXT(___gc_write_barrier_slow),
      ___EXT(___gc_satb_barrier_val));
    if (___prev == ___fk) {
      if (___EXPECT_FALSE(___satb)) ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[1], ___FAL);
      ___WORD_STORE_RELAXED(&___fk_f[1], ___FAL);
      ___SCMOBJ ___ph = ___ctx_f[10];
      ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[4], ___ph);
      ___WORD_STORE_RELAXED(&___fk_f[4], ___ph);
      ___GC_WRITE_BARRIER(___ps, ___ctx, &___ctx_f[10], ___fk);
      ___WORD_STORE_RELAXED(&___ctx_f[10], ___fk);
      ___ctx_f[11] = ___FIX(___INT(___ctx_f[11]) + 1);
      return 2;
    } else if (___prev != ___FAL) {
      ___GC_WRITE_BARRIER(___ps, ___ctx, &___ctx_f[16], ___prev);
      ___WORD_STORE_RELAXED(&___ctx_f[16], ___prev);
      return 6;
    }
  }
  ___WORD ___ticks = ___INT(___ctx_f[8]);
  ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
  ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
  ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
  if (___ctx_f[6] == ___FAL &&
      ___INT(___atomic_word_load(___dt_p, 0)) <= ___INT(___atomic_word_load(___dh_p, 0)) &&
      (___ticks & 15) != 15) {
    return 8;
  }
  return 1;
}
")
 (begin))

(define (%ch-park-recv-sched-c! ctx ch raw-k)
  (macro-if-c-compiled
   (##c-code
    "___RESULT = ___FIX(fiber_ch_park_recv_sched(___ps, ___ARG1, ___ARG2, ___ARG3));"
    ctx ch raw-k)
   4))

(define (%park-recv-buf-slow4-on-sched! ctx raw-k ch)
  (if (not (%wctx-fk-pool ctx))
      (%free-fk! ctx (%make-fiber-k #f #f #f #f (%wctx-sched ctx))))
  (let ((rc (%ch-park-recv-sched-c! ctx ch raw-k)))
    (cond
      ((fx= rc 8) (%worker-dispatch ctx 0))
      ((fx= rc 1) (%sched-switch-next! ctx))
      ((fx= rc 2) (%return-oneshot! raw-k %CH-RETRY))
      ((fx= rc 6) (%park-buf-cancel-on-sched! ctx))
      (else (%park-recv-buf-slow! ctx raw-k #f ch 4)))))

(define (%park-recv-buf-slow-on-sched! ctx raw-k ch)
  (let ((tc (%get-tc))
        (code (%wctx-picked-n ctx)))
    (%wctx-picked-n-set! ctx #f)
    (if tc (%set-tc! #f))
    (%park-recv-buf-slow! ctx raw-k tc ch code)))

(define (%park-recv-buf-fast-dispatch! ctx raw-k ch)
  (##declare (not interrupts-enabled))
  (let ((res (%ch-park-recv-and-pop-c! ctx ch raw-k)))
    (cond
      ((%fiber-k? res)
       (##continuation-graft-no-winding (%wctx-sched-k ctx) %worker-run-task ctx res #f))
      ((fx= res 1)
       (##continuation-graft-no-winding (%wctx-sched-k ctx) %sched-switch-next! ctx))
      ((fx= res 4)
       (##continuation-graft-no-winding (%wctx-sched-k ctx) %park-recv-buf-slow4-on-sched! ctx raw-k ch))
      ((fx= res 6)
       (##continuation-graft-no-winding (%wctx-sched-k ctx) %park-buf-cancel-on-sched! ctx))
      ((fx= res 7)
       (##continuation-graft-no-winding (%wctx-sched-k ctx) %park-buf-yield-on-sched! ctx))
      (else
       (%wctx-picked-n-set! ctx res)
       (##continuation-graft-no-winding (%wctx-sched-k ctx) %park-recv-buf-slow-on-sched! ctx raw-k ch)))))

(define (%park-recv-buf-cont! raw-k ch ctx)
  (let ((tc (%get-tc)))
    (if tc
        (begin
          (%wctx-picked-n-set! ctx 4)
          (##continuation-graft-no-winding (%wctx-sched-k ctx) %park-recv-buf-slow-on-sched! ctx raw-k ch))
        (%park-recv-buf-fast-dispatch! ctx raw-k ch))))

;; Zero-closure multi-arg park receivers for unbuffered rendezvous (cap == 0)
(define (%park-send-unbuf-on-sched! ctx raw-k info)
  (let* ((ch (car info))
         (val (cdr info))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc val))
         (lock (%ch-lock ch))
         (rwq (%ch-recv-waiters ch))
         (swq (%ch-send-waiters ch)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (cond
      ((%ch-closed-seq? ch)
       (%spin-unlock! lock)
       (%fk-val-set! fk %CH-RETRY)
       (%sched-push-lifo! ctx fk))
      ((not (%wq-empty? rwq))
       (let ((rk (%wq-pop! rwq)))
         (%spin-unlock! lock)
         (%fk-val-set! rk val)
         (%fk-val-set! fk #t)
         (%sched-push-lifo! ctx fk)
         (%wake-fk! rk)))
      (else
       (let ((hit (%ch-unbuf-pop-timed-locked! ch #f)))
         (if hit
             (let ((c (car hit))
                   (e2 (cdr hit)))
               (if (eq? c 'early)
                   (begin
                     (vector-set! e2 3 val)
                     (%spin-unlock! lock)
                     (%fk-val-set! fk #t)
                     (%sched-push-lifo! ctx fk))
                   (begin
                     (%spin-unlock! lock)
                     (%fk-val-set! c val)
                     (%fk-val-set! fk #t)
                     (%sched-push-lifo! ctx fk)
                     (%wake-fk! c))))
             (begin
               (%wq-push! swq fk)
               (let ((s (%ch-sel-recv-waiters ch))
                     (rxw (%ch-rx-waiters ch)))
                 (if (and (pair? s) (pair? (car s)))
                     (let ((entry (car s)))
                       (%ch-sel-recv-waiters-set! ch (cdr s))
                       (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))
                       (%spin-unlock! lock)
                       (if (and (not (%ch-sel-wake-entry! entry))
                                (%ch-rx-any-waiters-seq? ch))
                           (%ch-wake-one-receiver! ch)))
                     (%spin-unlock! lock))))))))
    (%sched-switch-next! ctx)))

(define (%park-send-unbuf-cont! raw-k ch val)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %park-send-unbuf-on-sched! ctx raw-k (cons ch val))))

(define (%park-recv-unbuf-on-sched! ctx raw-k ch)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%ch-lock ch))
         (rwq (%ch-recv-waiters ch))
         (swq (%ch-send-waiters ch)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (cond
      ((not (%wq-empty? swq))
       (let* ((sk (%wq-pop! swq))
              (sval (%fk-val sk)))
         (%spin-unlock! lock)
         (%fk-val-set! sk #t)
         (%fk-val-set! fk sval)
         (%wake-fk! sk)
         (%sched-push-lifo! ctx fk)))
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
                     (%fk-val-set! fk sval)
                     (%sched-push-lifo! ctx fk))
                   (begin
                     (%spin-unlock! lock)
                     (%fk-val-set! c #t)
                     (%fk-val-set! fk sval)
                     (%wake-fk! c)
                     (%sched-push-lifo! ctx fk))))
             (if (%ch-closed-seq? ch)
                 (begin
                   (%spin-unlock! lock)
                   (%fk-val-set! fk %CH-RETRY)
                   (%sched-push-lifo! ctx fk))
                 (begin
                   (%wq-push! rwq fk)
                   (let ((s (%ch-sel-send-waiters ch))
                         (txw (%ch-tx-waiters ch)))
                     (if (and (pair? s) (pair? (car s)))
                         (let ((entry (car s)))
                           (%ch-sel-send-waiters-set! ch (cdr s))
                           (%fxatom-set-seq! txw (fx- (##vector-ref txw 0) 1))
                           (%spin-unlock! lock)
                           (if (and (not (%ch-sel-wake-entry! entry))
                                    (%ch-tx-any-waiters-seq? ch))
                               (%ch-wake-one-sender! ch)))
                         (%spin-unlock! lock)))))))))
    (%sched-switch-next! ctx)))

(define (%park-recv-unbuf-cont! raw-k ch)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %park-recv-unbuf-on-sched! ctx raw-k ch)))

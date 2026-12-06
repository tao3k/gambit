;;;============================================================================

;;; File: "io/park.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Async I/O Dekker Park Continuations, Select Registrations & FD Close Drain

;; Close and drain ALL waiters & select registrations on `fd` under its per-fd
;; lock before closing the OS file descriptor (zero orphaned waiters, ABA-safe).
;; Publishes `armed = 0` (SEQ_CST) BEFORE atomically draining fast slots so
;; lock-free parkers either abort cleanly or are guaranteed to be woken here.
(define (%io-close-fd! sched fd)
  (let ((ior (%sched-io sched)))
    (if ior
        (let ((pvec (%ior-ptr-vec ior))
              (rf #f)
              (wf #f)
              (rsf #f)
              (wsf #f)
              (woken-fk '())
              (woken-sel '()))
          (%io-fd-lock! ior fd)
          (%io-c-set-armed! pvec fd 0)
          (let ((slot (%io-find-slot-locked ior fd)))
            (if slot
                (begin
                  (vector-set! slot 4 #t)
                  (%vec-fx-store-seq! slot 5 0)
                  (let ((f0 (%vec-slot-xchg-seq! slot 6 #f))
                        (f1 (%vec-slot-xchg-seq! slot 7 #f))
                        (sf0 (%vec-slot-xchg-seq! slot 8 #f))
                        (sf1 (%vec-slot-xchg-seq! slot 9 #f))
                        (rw (vector-ref slot 0))
                        (ww (vector-ref slot 1))
                        (rs (vector-ref slot 2))
                        (ws (vector-ref slot 3)))
                    (%vec-slot-store-seq! slot 0 '())
                    (%vec-slot-store-seq! slot 1 '())
                    (%vec-slot-store-seq! slot 2 '())
                    (%vec-slot-store-seq! slot 3 '())
                    (set! rf f0)
                    (set! wf f1)
                    (set! rsf sf0)
                    (set! wsf sf1)
                    (set! woken-fk (%drain-mixed-waiters! rw woken-fk))
                    (set! woken-fk (%drain-mixed-waiters! ww woken-fk))
                    (set! woken-sel (append rs ws)))
                  (%io-clear-slot-locked! ior fd))))
          (%io-c-clear-waiter-bit! pvec fd 3)
          (%io-c-disarm! pvec fd)
          (%io-c-fd-close! fd)
          (%io-fd-unlock! ior fd)
          (if rf (begin (%fk-val-set! rf #f) (%wake-fk! rf)))
          (if wf (begin (%fk-val-set! wf #f) (%wake-fk! wf)))
          (if rsf (%ch-sel-wake-entry! rsf))
          (if wsf (%ch-sel-wake-entry! wsf))
          (if (pair? woken-fk) (%wake-waiter-list! woken-fk #f))
          (if (pair? woken-sel) (%wake-select-list! woken-sel)))
        (%io-c-fd-close! fd))))

;; Per-fd-locked half-close (`how-mask`: 1=SHUT_RD, 2=SHUT_WR, 3=SHUT_RDWR).
;; Acquires the exact same per-fd lock as `%io-close-fd!` and re-checks
;; `closed == 0` under the lock before calling `shutdown(2)`, guaranteeing that
;; a delayed half-close can NEVER touch a closed or OS-recycled file descriptor.
(define (%io-shutdown-fd! sched fd closed how-mask who)
  (let ((ior (%sched-io sched)))
    (if ior
        (let ((rc 0)
              (rf #f)
              (wf #f)
              (rsf #f)
              (wsf #f)
              (woken-fk '())
              (woken-sel '()))
          (%io-fd-lock! ior fd)
          (if (fx= (%fxatom-load-acq closed) 0)
              (begin
                (set! rc (%io-c-fd-shutdown! fd how-mask))
                (let ((slot (%io-find-slot-locked ior fd)))
                  (if slot
                      (begin
                        (if (not (fx= (fxand how-mask 1) 0))
                            (let ((f0 (%vec-slot-xchg-seq! slot 6 #f))
                                  (sf0 (%vec-slot-xchg-seq! slot 8 #f))
                                  (rw (vector-ref slot 0))
                                  (rs (vector-ref slot 2)))
                              (if f0 (set! rf f0))
                              (if sf0 (set! rsf sf0))
                              (if (pair? rw)
                                  (begin
                                    (%vec-slot-store-seq! slot 0 '())
                                    (set! woken-fk (%drain-mixed-waiters! rw woken-fk))))
                              (if (pair? rs)
                                  (begin
                                    (%vec-slot-store-seq! slot 2 '())
                                    (set! woken-sel (append rs woken-sel))))))
                        (if (not (fx= (fxand how-mask 2) 0))
                            (let ((f1 (%vec-slot-xchg-seq! slot 7 #f))
                                  (sf1 (%vec-slot-xchg-seq! slot 9 #f))
                                  (ww (vector-ref slot 1))
                                  (ws (vector-ref slot 3)))
                              (if f1 (set! wf f1))
                              (if sf1 (set! wsf sf1))
                              (if (pair? ww)
                                  (begin
                                    (%vec-slot-store-seq! slot 1 '())
                                    (set! woken-fk (%drain-mixed-waiters! ww woken-fk))))
                              (if (pair? ws)
                                  (begin
                                    (%vec-slot-store-seq! slot 3 '())
                                    (set! woken-sel (append ws woken-sel)))))))))))
          (%io-fd-unlock! ior fd)
          (if rf (begin (%fk-val-set! rf #t) (%wake-fk! rf)))
          (if wf (begin (%fk-val-set! wf #t) (%wake-fk! wf)))
          (if rsf (%ch-sel-wake-entry! rsf))
          (if wsf (%ch-sel-wake-entry! wsf))
          (if (pair? woken-fk) (%wake-waiter-list! woken-fk #t))
          (if (pair? woken-sel) (%wake-select-list! woken-sel))
          (if (fx< rc 0)
              (error (string-append who ": shutdown failed") (fx- -2 rc)))
          #!void)
        #!void)))

;; Per-fd-locked TCP_NODELAY setter (ABA-safe against concurrent close + FD recycle).
(define (%io-set-nodelay-fd! sched fd closed flag who)
  (let ((ior (%sched-io sched)))
    (if ior
        (let ((rc 0))
          (%io-fd-lock! ior fd)
          (if (fx= (%fxatom-load-acq closed) 0)
              (set! rc (%io-c-tcp-set-nodelay! fd (if flag 1 0))))
          (%io-fd-unlock! ior fd)
          (if (fx< rc 0)
              (error (string-append who ": setsockopt TCP_NODELAY failed") (fx- -2 rc)))
          #!void)
        #!void)))

(define (%io-list-remove! slot idx target)
  (let rm ((cur (vector-ref slot idx)) (prev #f))
    (cond
      ((null? cur) #!void)
      ((eq? (car cur) target)
       (if prev
           (set-cdr! prev (cdr cur))
           (%vec-slot-store-seq! slot idx (cdr cur))))
      (else (rm (cdr cur) cur)))))

;; Zero-syscall edge-epoch Dekker select registration on `fd` (write? = #f for
;; read, #t for write). Installs entry BEFORE publishing `has_waiter` so
;; lock-free dispatch always observes linked waiters after `bump_and_clear`.
(define (%io-sel-register! sched fd write? seen-gen closed-atom entry)
  (let* ((ior (%sched-ensure-io-reactor! sched))
         (pvec (%ior-ptr-vec ior))
         (idx (if write? 3 2))
         (mask (if write? 2 1))
         (ok? #f))
    (%io-fd-lock! ior fd)
    (if (and closed-atom (not (fx= (%fxatom-load-acq closed-atom) 0)))
        (set! ok? #f)
        (let* ((slot (%io-get-slot-locked! ior fd))
               (armed (vector-ref slot 5)))
          (if (fx= (fxand armed mask) 0)
              (let* ((new-mask (fxior armed mask))
                     (rc (%io-c-arm-edge! pvec fd new-mask)))
                (if (fx>= rc 0)
                    (begin
                      (%vec-fx-store-seq! slot 5 new-mask)
                      (%io-c-set-armed! pvec fd new-mask)))
                (set! ok? #f))
              (let ((fast-sel-idx (if write? 9 8)))
                (if (not (%vec-slot-cas-seq! slot fast-sel-idx #f entry))
                    (let ((g (%io-c-publish-waiter-and-gen! pvec fd write?)))
                      (if (fx= g seen-gen)
                          (set! ok? #t)
                          (begin
                            (%vec-slot-cas-seq! slot fast-sel-idx entry #f)
                            (set! ok? #f))))
                    (begin
                      (%vec-slot-store-seq! slot idx (cons entry (vector-ref slot idx)))
                      (let ((g (%io-c-publish-waiter-and-gen! pvec fd write?)))
                        (if (fx= g seen-gen)
                            (set! ok? #t)
                            (begin
                              (%io-list-remove! slot idx entry)
                              (set! ok? #f))))))))))
    (%io-fd-unlock! ior fd)
    ok?))

(define (%io-sel-unregister! sched fd write? entry)
  (let ((ior (%sched-io sched)))
    (if ior
        (let ((idx (if write? 3 2))
              (fast-sel-idx (if write? 9 8)))
          (%io-fd-lock! ior fd)
          (let ((slot (%io-find-slot-locked ior fd)))
            (if slot
                (if (not (eq? (%vec-slot-cas-seq! slot fast-sel-idx entry #f) entry))
                    (%io-list-remove! slot idx entry))))
          (%io-fd-unlock! ior fd)))))

;; Unlink a timed waiter entry from fd slot on timeout
(define (%io-unlink-waiter! ior fd write? entry)
  (let ((idx (if write? 1 0)))
    (%io-fd-lock! ior fd)
    (let ((slot (%io-find-slot-locked ior fd)))
      (if slot (%io-list-remove! slot idx entry)))
    (%io-fd-unlock! ior fd)))

(define (%io-park-on-sched! ctx raw-k info)
  (let* ((ior (%sched-io (%wctx-sched ctx)))
         (fd (vector-ref info 0))
         (write? (vector-ref info 1))
         (closed-atom (vector-ref info 2))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (pvec (%ior-ptr-vec ior))
         (idx (if write? 1 0))
         (fast-idx (if write? 7 6))
         (mask (if write? 2 1))
         (failed? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%io-fd-lock! ior fd)
    (if (and closed-atom (not (fx= (%fxatom-load-acq closed-atom) 0)))
        (set! failed? #t)
        (let* ((slot (%io-get-slot-locked! ior fd))
               (armed (vector-ref slot 5))
               (in-fast? (not (%vec-slot-cas-seq! slot fast-idx #f fk))))
          (if (not in-fast?)
              (%vec-slot-store-seq! slot idx (cons fk (vector-ref slot idx))))
          (%io-c-set-waiter-bit! pvec fd mask)
          (let ((rc (if (fx= (fxand armed mask) 0)
                        (%io-c-arm! pvec fd mask)
                        (%io-c-arm-edge! pvec fd armed))))
            (if (fx< rc 0)
                (if in-fast?
                    (if (eq? (%vec-slot-cas-seq! slot fast-idx fk #f) fk)
                        (set! failed? #t))
                    (begin
                      (%io-list-remove! slot idx fk)
                      (set! failed? #t)))))))
    (%io-fd-unlock! ior fd)
    (if failed?
        (begin
          (%fk-val-set! fk #f)
          (%sched-push-lifo! ctx fk)))
    (%sched-switch-next! ctx)))

(define (%io-park-cont! raw-k ior info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %io-park-on-sched! ctx raw-k info)))

(define (%io-park-timeout-on-sched! ctx raw-k info)
  (let* ((sched (%wctx-sched ctx))
         (ior (%sched-io sched))
         (fd (vector-ref info 0))
         (write? (vector-ref info 1))
         (deadline (vector-ref info 2))
         (closed-atom (vector-ref info 3))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (est (%make-fxatom 0))
         (entry (vector est fk 'io-timeout))
         (pvec (%ior-ptr-vec ior))
         (idx (if write? 1 0))
         (mask (if write? 2 1))
         (failed? #f)
         (tnode (%timer-schedule! sched deadline 'timed-entry entry)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%io-fd-lock! ior fd)
    (if (and closed-atom (not (fx= (%fxatom-load-acq closed-atom) 0)))
        (set! failed? #t)
        (let* ((slot (%io-get-slot-locked! ior fd))
               (armed (vector-ref slot 5)))
          (%vec-slot-store-seq! slot idx (cons entry (vector-ref slot idx)))
          (%io-c-set-waiter-bit! pvec fd mask)
          (let ((rc (if (fx= (fxand armed mask) 0)
                        (%io-c-arm! pvec fd mask)
                        (%io-c-arm-edge! pvec fd armed))))
            (if (fx< rc 0)
                (begin
                  (%io-list-remove! slot idx entry)
                  (set! failed? #t))))))
    (%io-fd-unlock! ior fd)
    (if failed?
        (begin
          (%timer-cancel! tnode)
          (%fk-val-set! fk #f)
          (%sched-push-lifo! ctx fk)
          (%sched-switch-next! ctx))
        (let ((st (%timed-entry-park! entry)))
          (cond
            ((eq? st 'parked)
             (%sched-switch-next! ctx))
            ((eq? st 'early)
             (%timer-cancel! tnode)
             (%fk-val-set! fk #t)
             (%sched-push-lifo! ctx fk)
             (%sched-switch-next! ctx))
            (else
             (%io-unlink-waiter! ior fd write? entry)
             (%fk-val-set! fk 'io-timeout)
             (%sched-push-lifo! ctx fk)
             (%sched-switch-next! ctx)))))))

(define (%io-park-timeout-cont! raw-k ior info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %io-park-timeout-on-sched! ctx raw-k info)))

;; Single-C-block fused edge-triggered I/O park + Dekker (has_waiter vs r_gen/w_gen)
;; + freelist %fiber-k pop + inline LIFO zero-hop direct continuation switch.
;; Never publishes `raw-k` while still on `raw-k`'s stack unless an inline
;; zero-hop %fiber-k LIFO switch is eligible with stack headroom; otherwise
;; returns 5 so the caller grafts onto `sched-k` BEFORE publishing `raw-k`.
;; Returns:
;;   (never returns on inline zero-hop %fiber-k LIFO switch)
;;   1 : parked cleanly, inline switch declined; caller no-poll grafts onto sched-k
;;   2 : epoch already advanced (Dekker abort); caller retries syscall immediately
;;   3 : slow path needed (unarmed, contended lock, second waiter, empty pool, or batch > 0)
;;   4 : fd/stream already closed; caller returns #f
;;   5 : inline LIFO switch unavailable; graft to sched-k BEFORE publishing raw-k
(define (%io-park-edge-and-pop-c! ctx ior raw-k fd-dir seen-gen closed-atom)
  (##declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "do {
     ___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     /* Read-only pre-checks before deciding whether to graft onto sched-k */
     if (___ARG6 != ___FAL &&
         ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG6, ___tVECTOR)), 1)) != 0) {
       ___RESULT = ___FIX(4);
       break;
     }
     ___WORD ___fdd0 = ___INT(___ARG4);
     ___WORD ___fd0 = ___fdd0 >> 1;
     int ___wr0 = (int)(___fdd0 & 1);
     if (___fd0 < 0 || (___fd0 >> 10) >= 1024) {
       ___RESULT = ___FIX(3);
       break;
     }
     ___WORD *___ior_f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
     fiber_io_reactor_t *___r0 = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ior_f[1], ___tU64VECTOR)))[0];
     fiber_io_fd_state_t *___st0 = ___r0 ? fiber_io_fd_state_get(___r0, (int)___fd0, 0) : NULL;
     if (!___st0) {
       ___RESULT = ___FIX(3);
       break;
     }
     if (fiber_io_st_gen_acq(___st0, ___wr0) != (int)___INT(___ARG5)) {
       ___RESULT = ___FIX(2);
       break;
     }
     /* Never publish raw-k while still on raw-k's stack unless an inline zero-hop
      * %fiber-k switch (from private lifo OR local dq head) is eligible with headroom. */
     if (___INT(___ctx_f[14]) > 0 || ___ctx_f[10] == ___FAL) {
       ___RESULT = ___FIX(5);
       break;
     }
     ___SCMOBJ ___fk = ___ctx_f[10];
     ___WORD *___fk_head_f = ___BODY_AS(___fk, ___tSTRUCTURE);
     if (fiber_fk_pool_flush_if_mature(___ps, ___ARG1, ___ctx_f, ___fk_head_f)) {
       ___RESULT = ___FIX(5);
       break;
     }
     ___WORD ___ticks0 = ___INT(___ctx_f[8]);
     if ((___ticks0 & 15) == 15) {
       ___RESULT = ___FIX(5);
       break;
     }
     if (!___ps->context || !___ps->context->stack_break || !___ps->mem.alloc_stack_limit_ ||
         ___ps->context->stack_break <= ___ps->mem.alloc_stack_limit_ + 768) {
       ___RESULT = ___FIX(5);
       break;
     }
     ___WORD *___sch0 = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
     if ((___ticks0 & 31) == 31) {
       ___VOLATILE ___WORD *___gp0 = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch0[4], ___tVECTOR));
       if (___INT(___atomic_word_load(___gp0, 0)) > 0) {
         ___RESULT = ___FIX(5);
         break;
       }
     }
     ___SCMOBJ ___fk_type0 = ___fk_head_f[0];
     ___SCMOBJ ___lifo0 = ___ctx_f[6];
     ___WORD ___str0 = ___INT(___ctx_f[7]);
     ___WORD *___dq0 = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
     ___VOLATILE ___WORD *___dh0 = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq0[2], ___tVECTOR));
     ___VOLATILE ___WORD *___dt0 = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq0[3], ___tVECTOR));
     ___WORD ___h0 = ___INT(___atomic_word_load(___dh0, 1));
     ___WORD ___t0 = ___INT(___atomic_word_load(___dt0, 0));
     fiber_os_parker_t *___pp0 = (___sch0[11] != ___FAL)
       ? (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___sch0[11], ___tU64VECTOR)))[0] : NULL;
     int ___wid0 = (int)___INT(___ctx_f[2]);
     int ___has_ib0 = (___pp0 != NULL && ___wid0 < FIBER_MAX_DIRECT_WORKERS &&
                       __atomic_load_n(&___pp0->workers[___wid0].inbox_count, __ATOMIC_ACQUIRE) > 0);
     int ___can_lifo0 = 0;
     if (___lifo0 != ___FAL && ___STRUCTUREP(___lifo0) && (___str0 < 8 || (___t0 <= ___h0 && !___has_ib0))) {
       ___WORD *___lf0 = ___BODY_AS(___lifo0, ___tSTRUCTURE);
       if (___lf0[0] == ___fk_type0 && ___lf0[2] == ___FAL) ___can_lifo0 = 1;
     }
     int ___can_ib0 = (!___can_lifo0 && ___has_ib0);
     int ___can_dq0 = 0;
     if (!___can_lifo0 && !___can_ib0 && ___h0 < ___t0) {
       ___SCMOBJ ___peek0 = ___gc_atomic_slot_load(___BODY_AS(___dq0[1], ___tVECTOR) + (___h0 & 4095), 1);
       if (___STRUCTUREP(___peek0) && ___BODY_AS(___peek0, ___tSTRUCTURE)[0] == ___fk_type0 &&
           ___BODY_AS(___peek0, ___tSTRUCTURE)[2] == ___FAL) ___can_dq0 = 1;
     }
     if (!___can_lifo0 && !___can_ib0 && !___can_dq0) { ___RESULT = ___FIX(5); break; }
     {
       ___SCMOBJ ___saved_pnxt = ___FAL;
       ___WORD ___saved_plen = 0;
       int ___out_code = fiber_io_try_park_fast_inline(
         ___ps, ___ARG1, ___ctx_f, ___ior_f, ___ARG3, ___st0, ___fd0, ___wr0, ___INT(___ARG5), ___ARG6,
         &___saved_pnxt, &___saved_plen);
       if (___out_code == 1) {
         /* Parked cleanly: ensure shard has a driver before inline-switching away. */
         fiber_io_shard_t *___sh0 = &___r0->shards[fiber_io_fd_shard(___r0, (int)___fd0)];
         if (___EXPECT_FALSE(__atomic_load_n(&___sh0->driver_locked, __ATOMIC_RELAXED) == 0u)) {
           fiber_io_ensure_shard_covered(___r0, ___sh0);
         }
         /* Pre-checks already verified tick&15!=15, no global_pending,
          * and lifo/dq eligibility. Directly switch with fused single-barrier pool swap. */
         ___WORD ___dq_empty = (___t0 <= ___h0);
         ___SCMOBJ ___next_fk = ___FAL;
         int ___from_lifo = 0;
         int ___ib_slow = 0;
         if (___can_lifo0) {
           ___next_fk = ___lifo0; ___from_lifo = 1;
           if (!___dq_empty && ___pp0 != NULL) {
             ___VOLATILE ___WORD *___srch_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch0[9], ___tVECTOR));
             fiber_io_wake_sleeper_elastic(___pp0, ___srch_p, (int)___INT(___sch0[12]), ___t0 - ___h0);
           }
         } else {
           if (___can_ib0) {
             ___SCMOBJ ___ib_fk = fiber_inbox_try_pop(___ps, ___sch0[31], ___pp0, ___wid0);
             if (___ib_fk != ___FAL) {
               ___next_fk = ___ib_fk;
               if (!___STRUCTUREP(___ib_fk) || ___BODY_AS(___ib_fk, ___tSTRUCTURE)[0] != ___fk_type0 ||
                   ___BODY_AS(___ib_fk, ___tSTRUCTURE)[2] != ___FAL) ___ib_slow = 1;
             }
           }
           if (___next_fk == ___FAL && ___h0 < ___t0) {
             ___SCMOBJ ___buf = ___dq0[1], ___nbuf = ___dq0[4];
             ___WORD *___buf_p = ___BODY_AS(___buf, ___tVECTOR), *___nbuf_p = ___BODY_AS(___nbuf, ___tVECTOR);
             for (int ___tries = 0; ___tries < 16; ___tries++) {
               ___WORD ___ch = ___INT(___atomic_word_load(___dh0, 1));
               if (___ch >= ___t0) break;
               ___WORD ___cidx = ___ch & 4095, *___s = ___buf_p + ___cidx, *___ns = ___nbuf_p + ___cidx;
               ___SCMOBJ ___item = ___gc_atomic_slot_load(___s, 1);
               if (!___STRUCTUREP(___item)) break;
               ___WORD *___if = ___BODY_AS(___item, ___tSTRUCTURE);
               if (___if[0] != ___fk_type0 || ___if[2] != ___FAL) break;
               if (___atomic_word_cas(___dh0, ___FIX(___ch), ___FIX(___ch + 1), 3) == ___FIX(___ch)) {
                 if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                   ___GC_WRITE_BARRIER(___ps, ___buf, ___s, ___FAL); ___GC_WRITE_BARRIER(___ps, ___nbuf, ___ns, ___FAL);
                 }
                 ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___FAL), 0);
                 ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___ns), ___CAST(___WORD, ___FAL), 0);
                 ___next_fk = ___item;
                 if (___t0 - (___ch + 1) > 0 && ___pp0 != NULL) {
                   ___VOLATILE ___WORD *___srch_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch0[9], ___tVECTOR));
                   fiber_io_wake_sleeper_elastic(___pp0, ___srch_p, (int)___INT(___sch0[12]), ___t0 - (___ch + 1));
                 }
                 break;
               }
             }
           }
         }
         if (___next_fk != ___FAL && ___ib_slow) {
           ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___saved_pnxt); ___WORD_STORE_RELAXED(&___ctx_f[10], ___saved_pnxt);
           ___ctx_f[11] = ___FIX(___saved_plen - 1);
           ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___next_fk); ___WORD_STORE_RELAXED(&___ctx_f[16], ___next_fk);
           ___out_code = 6;
         } else if (___next_fk != ___FAL) {
           int ___satb2 = (___ps->mem.satb_active_ != 0);
           ___WORD *___lf = ___BODY_AS(___next_fk, ___tSTRUCTURE);
           ___ctx_f[8] = ___FIX(___ticks0 + 1);
           if (___from_lifo) {
             if (___EXPECT_FALSE(___satb2)) {
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___FAL);
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[15], ___FAL);
             }
             ___WORD_STORE_RELAXED(&___ctx_f[6], ___FAL);
             ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
             ___ctx_f[7] = ___FIX((___str0 < 8) ? (___str0 + 1) : 1);
           } else {
             ___ctx_f[7] = ___FIX(0);
           }
           FIBER_FK_SWAP_POOL_AND_TRY_ONESHOT_RETURN(___ps, ___ARG1, ___ctx_f, ___next_fk, ___lf, ___saved_pnxt, ___saved_plen - 1);
           if (___from_lifo) {
             ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___next_fk);
             ___WORD_STORE_RELAXED(&___ctx_f[6], ___next_fk);
           } else {
             ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___next_fk);
             ___WORD_STORE_RELAXED(&___ctx_f[16], ___next_fk);
             ___out_code = 6;
           }
         } else {
           ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___saved_pnxt);
           ___WORD_STORE_RELAXED(&___ctx_f[10], ___saved_pnxt);
           ___ctx_f[11] = ___FIX(___saved_plen - 1);
           if (___lifo0 == ___FAL && ___INT(___atomic_word_load(___dh0, 1)) >= ___t0) {
             ___out_code = 7;
           }
         }
       }
       ___RESULT = ___FIX(___out_code);
     }
    } while (0);"
    ctx ior raw-k fd-dir seen-gen closed-atom)
   3))

;; Lock-free C park on already-grafted `sched-k` trampoline with fused read-only
;; Steal-Before-IoPoll scan + in-band kevent(0) harvest + zero-hop direct switch.
;; Returns:
;;   (never returns on inline zero-hop %fiber-k direct jump)
;;   1 : parked cleanly, peer/global work visible (caller runs %worker-dispatch ctx 0)
;;   2 : epoch already advanced (caller retries syscall immediately)
;;   3 : slow path needed
;;   4 : fd/stream closed
;;   5 : parked cleanly, lifo/dq/tick15 due (caller runs %sched-switch-next! ctx)
;;   8 : harvested with slow_n > 0 residual in ctx.picked-n
;;   9 : harvested 0 woken events (caller runs %worker-dispatch ctx 1)
(define (%io-park-edge-c-sched! ctx ior raw-k fd-dir seen-gen closed-atom)
  (##declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     if (___INT(___ctx_f[14]) > 0 || ___ctx_f[10] == ___FAL ||
         fiber_fk_pool_flush_if_mature(___ps, ___ARG1, ___ctx_f, ___BODY_AS(___ctx_f[10], ___tSTRUCTURE))) {
       ___RESULT = ___FIX(3);
     } else if (___ARG6 != ___FAL &&
                ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG6, ___tVECTOR)), 1)) != 0) {
       ___RESULT = ___FIX(4);
     } else {
       ___WORD ___fdd = ___INT(___ARG4);
       ___WORD ___fd = ___fdd >> 1;
       int ___write = (int)(___fdd & 1);
       if (___fd < 0 || (___fd >> 10) >= 1024) {
         ___RESULT = ___FIX(3);
       } else {
         ___WORD *___ior_f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
         fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ior_f[1], ___tU64VECTOR)))[0];
         fiber_io_fd_state_t *___st = ___r ? fiber_io_fd_state_get(___r, (int)___fd, 0) : NULL;
         uint8_t ___mask = ___write ? 2u : 1u;
         if (!___st || ((__atomic_load_n(&___st->armed, __ATOMIC_ACQUIRE) & ___mask) == 0u)) {
           ___RESULT = ___FIX(3);
         } else if ((___WORD)fiber_io_st_gen_acq(___st, ___write) != ___INT(___ARG5)) {
           ___RESULT = ___FIX(2);
         } else {
           ___SCMOBJ ___fk_type = ___BODY_AS(___ctx_f[10], ___tSTRUCTURE)[0];
           ___SCMOBJ ___saved_pnxt = ___FAL;
           ___WORD ___saved_plen = 0;
           int ___out_code = fiber_io_try_park_fast_inline(
             ___ps, ___ARG1, ___ctx_f, ___ior_f, ___ARG3, ___st, ___fd, ___write, ___INT(___ARG5), ___ARG6,
             &___saved_pnxt, &___saved_plen);
           if (___out_code == 1) {
             ___SCMOBJ ___nxt = ___FAL;
             int ___hr = fiber_io_sched_empty_harvest(
               ___ps, ___ARG1, ___ARG2, ___ctx_f, ___ior_f, ___r, ___fk_type, &___nxt);
             if (___hr == 10 || ___hr == 5) {
               fiber_io_shard_t *___sh = &___r->shards[fiber_io_fd_shard(___r, (int)___fd)];
               if (___EXPECT_FALSE(__atomic_load_n(&___sh->driver_locked, __ATOMIC_RELAXED) == 0u)) {
                 fiber_io_ensure_shard_covered(___r, ___sh);
               }
             }
             if (___hr == 10 && ___STRUCTUREP(___nxt)) {
               ___WORD *___nf = ___BODY_AS(___nxt, ___tSTRUCTURE);
               if (___nf[0] == ___fk_type && ___nf[2] == ___FAL) {
                 ___ctx_f[8] = ___FIX(___INT(___ctx_f[8]) + 1);
                 ___ctx_f[7] = ___FIX(0);
                 FIBER_FK_SWAP_POOL_AND_TRY_ONESHOT_RETURN(___ps, ___ARG1, ___ctx_f, ___nxt, ___nf, ___saved_pnxt, ___saved_plen - 1);
                 ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___nxt);
                 ___WORD_STORE_RELAXED(&___ctx_f[6], ___nxt);
                 ___out_code = 5;
               } else {
                 ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___saved_pnxt);
                 ___WORD_STORE_RELAXED(&___ctx_f[10], ___saved_pnxt);
                 ___ctx_f[11] = ___FIX(___saved_plen - 1);
                 ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___nxt);
                 ___WORD_STORE_RELAXED(&___ctx_f[6], ___nxt);
                 ___out_code = 5;
               }
             } else {
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___saved_pnxt);
               ___WORD_STORE_RELAXED(&___ctx_f[10], ___saved_pnxt);
               ___ctx_f[11] = ___FIX(___saved_plen - 1);
               if (___hr == 10 && ___nxt != ___FAL) {
                 ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___nxt);
                 ___WORD_STORE_RELAXED(&___ctx_f[6], ___nxt);
                 ___out_code = 5;
               } else {
                 ___out_code = ___hr;
               }
             }
           }
           ___RESULT = ___FIX(___out_code);
         }
       }
     }"
    ctx ior raw-k fd-dir seen-gen closed-atom)
   3))

(define (%io-park-edge-slow-body! ctx ior raw-k fd-dir seen-gen closed-atom)
  (let* ((fd (fxarithmetic-shift-right fd-dir 1))
         (write? (not (fx= (fxand fd-dir 1) 0)))
         (idx (if write? 1 0))
         (fast-idx (if write? 7 6))
         (mask (if write? 2 1))
         (pvec (%ior-ptr-vec ior))
         (action 0)) ;; 0=parked, 1=retry(#t), 2=closed/err(#f)
    (if (fx> (%wctx-nursery-batch ctx) 0) (%nursery-flush! ctx))
    (%io-fd-lock! ior fd)
    (if (and closed-atom (not (fx= (%fxatom-load-acq closed-atom) 0)))
        (set! action 2)
        (let* ((slot (%io-get-slot-locked! ior fd))
               (armed (vector-ref slot 5)))
          (if (fx= (fxand armed mask) 0)
              (let* ((new-mask (fxior armed mask))
                     (rc (%io-c-arm-edge! pvec fd new-mask)))
                (if (fx< rc 0)
                    (set! action 2)
                    (begin
                      (%vec-fx-store-seq! slot 5 new-mask)
                      (%io-c-set-armed! pvec fd new-mask)
                      (set! action 1))))
              (let* ((tc (%get-tc))
                     (fk (%alloc-fk! ctx raw-k tc #f)))
                (if tc (%set-tc! #f))
                (if (not (%vec-slot-cas-seq! slot fast-idx #f fk))
                    (let ((g (%io-c-publish-waiter-and-gen! pvec fd write?)))
                      (if (not (fx= g seen-gen))
                          (if (eq? (%vec-slot-cas-seq! slot fast-idx fk #f) fk)
                              (begin
                                (if tc (%set-tc! tc))
                                (%free-fk! ctx fk)
                                (set! action 1)))))
                    (begin
                      (%vec-slot-store-seq! slot idx (cons fk (vector-ref slot idx)))
                      (let ((g (%io-c-publish-waiter-and-gen! pvec fd write?)))
                        (if (not (fx= g seen-gen))
                            (begin
                              (%io-list-remove! slot idx fk)
                              (if tc (%set-tc! tc))
                              (%free-fk! ctx fk)
                              (set! action 1))))))))))
    (%io-fd-unlock! ior fd)
    (cond
      ((fx= action 0) (%sched-switch-next! ctx))
      ((fx= action 1) (%return-oneshot! raw-k #t))
      (else (%return-oneshot! raw-k #f)))))

;; Precomputed 64-bit fixnum width predicate (avoids nontail call inside not interrupts-enabled)
(define %IO-FX-64BIT? (fx>= (##fixnum-width) 56))

;; Zero-allocation trampoline park on sched-k: unpacks (fd-dir, seen-gen) from
;; a single 64-bit fixnum (or vector fallback on 32-bit) and closed-atom from
;; carrier-private ctx.picked-n, then executes the fused C fast-path!
;; Because we are ALREADY on `sched-k`, dispatches directly to `%worker-dispatch`
;; when both `lifo` and `dq` are empty (eliminating a redundant second graft!).
(define (%io-park-edge-slow-on-sched! ctx raw-k packed)
  (let* ((ior (%sched-io (%wctx-sched ctx)))
         (closed-atom (%wctx-picked-n ctx)))
    (%wctx-picked-n-set! ctx #f)
    (let ((fd-dir (if (fixnum? packed) (fxarithmetic-shift-right packed 30) (vector-ref packed 0)))
          (seen-gen (if (fixnum? packed) (fxand packed #x3fffffff) (vector-ref packed 1))))
      (let ((rc (if (not (%get-tc))
                    (%io-park-edge-c-sched! ctx ior raw-k fd-dir seen-gen closed-atom)
                    3)))
        (cond
          ((or (fx= rc 1) (fx= rc 5) (fx= rc 8) (fx= rc 9))
           (%io-sched-finish-harvest! ctx ior rc))
          ((fx= rc 2) (%return-oneshot! raw-k #t))
          ((fx= rc 4) (%return-oneshot! raw-k #f))
          (else (%io-park-edge-slow-body! ctx ior raw-k fd-dir seen-gen closed-atom)))))))

(define (%io-park-edge-run-picked-on-sched! ctx)
  (let ((t (%wctx-picked-n ctx)))
    (%wctx-picked-n-set! ctx #f)
    (%worker-run-task ctx t #f)))

;; No-poll dispatch around %io-park-edge-and-pop-c! when running on raw-k's stack:
;; if fast-rc == 1 or 6 (inline switch declined after publish), grafts directly
;; onto sched-k with interrupts disabled (3-arg primitive, zero ___POLL/GC below raw-k).
;; Otherwise (fast-rc == 3 or 5, raw-k not yet published), packs args with zero
;; heap allocation on 64-bit and grafts onto sched-k with 5-arg primitive!
(define (%io-park-edge-fast-dispatch! ctx ior raw-k fd-dir seen-gen closed-atom)
  (##declare (not interrupts-enabled))
  (let ((fast-rc (%io-park-edge-and-pop-c! ctx ior raw-k fd-dir seen-gen closed-atom)))
    (cond
      ((fx= fast-rc 7)
       (##continuation-graft-no-winding (%wctx-sched-k ctx) %worker-dispatch ctx 0))
      ((fx= fast-rc 1)
       (##continuation-graft-no-winding (%wctx-sched-k ctx) %sched-switch-next! ctx))
      ((fx= fast-rc 6)
       (##continuation-graft-no-winding (%wctx-sched-k ctx) %io-park-edge-run-picked-on-sched! ctx))
      ((fx= fast-rc 2) (%return-oneshot! raw-k #t))
      ((fx= fast-rc 4) (%return-oneshot! raw-k #f))
      (else
       (%wctx-picked-n-set! ctx closed-atom)
       (let ((packed (if (and %IO-FX-64BIT? (fx< fd-dir 1048576))
                         (fxior (fxarithmetic-shift-left fd-dir 30) (fxand seen-gen #x3fffffff))
                         (vector fd-dir seen-gen))))
         (##continuation-graft-no-winding
          (%wctx-sched-k ctx) %io-park-edge-slow-on-sched! ctx raw-k packed))))))

;; Zero-allocation edge-triggered park continuation with striped FD locking,
;; 2-variable Dekker (has_waiter + C-side monotonic readiness epoch), and direct
;; r-fast/w-fast single-waiter slots.
(define (%io-park-edge-cont! raw-k fd-dir seen-gen closed-atom)
  (let* ((ctx (%carrier-wctx))
         (ior (%sched-io (%wctx-sched ctx))))
    (if (not (%get-tc))
        (%io-park-edge-fast-dispatch! ctx ior raw-k fd-dir seen-gen closed-atom)
        (begin
          (%wctx-picked-n-set! ctx closed-atom)
          (let ((packed (if (and %IO-FX-64BIT? (fx< fd-dir 1048576))
                            (fxior (fxarithmetic-shift-left fd-dir 30) (fxand seen-gen #x3fffffff))
                            (vector fd-dir seen-gen))))
            (##continuation-graft-no-winding
             (%wctx-sched-k ctx) %io-park-edge-slow-on-sched! ctx raw-k packed))))))

(define (%io-park-edge-timeout-on-sched! ctx raw-k info)
  (let* ((sched (%wctx-sched ctx))
         (ior (%sched-io sched))
         (fd (vector-ref info 0))
         (write? (vector-ref info 1))
         (seen-gen (vector-ref info 2))
         (deadline (vector-ref info 3))
         (closed-atom (vector-ref info 4))
         (oneshot? (and (fx> (vector-length info) 5) (vector-ref info 5)))
         (idx (if write? 1 0))
         (mask (if write? 2 1))
         (pvec (%ior-ptr-vec ior))
         (action 0) ;; 0=parked, 1=retry(#t), 2=closed/err(#f)
         (entry #f)
         (fk #f)
         (tnode #f))
    (if (fx> (%wctx-nursery-batch ctx) 0) (%nursery-flush! ctx))
    (%io-fd-lock! ior fd)
    (if (and closed-atom (not (fx= (%fxatom-load-acq closed-atom) 0)))
        (set! action 2)
        (let* ((slot (%io-get-slot-locked! ior fd))
               (armed (vector-ref slot 5)))
          (if (and (not oneshot?) (fx= (fxand armed mask) 0))
              (let* ((new-mask (fxior armed mask))
                     (rc (%io-c-arm-edge! pvec fd new-mask)))
                (if (fx< rc 0)
                    (set! action 2)
                    (begin
                      (%vec-fx-store-seq! slot 5 new-mask)
                      (%io-c-set-armed! pvec fd new-mask)
                      (set! action 1))))
              (let* ((tc (%get-tc))
                     (fk0 (%alloc-fk! ctx raw-k tc #f))
                     (est (%make-fxatom 0))
                     (e0 (vector est fk0 'io-timeout)))
                (%vec-slot-store-seq! slot idx (cons e0 (vector-ref slot idx)))
                (let ((g (%io-c-publish-waiter-and-gen! pvec fd write?)))
                  (if (not (fx= g seen-gen))
                      (begin
                        (%io-list-remove! slot idx e0)
                        (%free-fk! ctx fk0)
                        (set! action 1))
                      (begin
                        (if tc (%set-tc! #f))
                        (set! fk fk0)
                        (set! entry e0)
                        (set! tnode (%timer-schedule! sched deadline 'timed-entry e0)))))))))
    (%io-fd-unlock! ior fd)
    (cond
      ((fx= action 1) (%return-oneshot! raw-k #t))
      ((fx= action 2) (%return-oneshot! raw-k #f))
      (else
       (let ((st (%timed-entry-park! entry)))
         (cond
           ((eq? st 'parked)
            (%sched-switch-next! ctx))
           ((eq? st 'early)
            (%timer-cancel! tnode)
            (%fk-val-set! fk #t)
            (%sched-push-lifo! ctx fk)
            (%sched-switch-next! ctx))
           (else
            (%io-unlink-waiter! ior fd write? entry)
            (%fk-val-set! fk 'io-timeout)
            (%sched-push-lifo! ctx fk)
            (%sched-switch-next! ctx))))))))

(define (%io-park-edge-timeout-cont! raw-k ior info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %io-park-edge-timeout-on-sched! ctx raw-k info)))

;; One-shot EINPROGRESS connect write waiter: parks on slot[7]/slot[1] with
;; Dekker check against `seen-w` without promoting persistent EVFILT_WRITE so
;; post-connect RPC sockets remain read-only armed on kqueue.
(define (%io-park-connect-on-sched! ctx raw-k info)
  (let* ((ior (%sched-io (%wctx-sched ctx)))
         (fd (vector-ref info 0))
         (seen-w (vector-ref info 1))
         (pvec (%ior-ptr-vec ior))
         (action 0)) ;; 0=parked, 1=ready(#t)
    (if (fx> (%wctx-nursery-batch ctx) 0) (%nursery-flush! ctx))
    (%io-fd-lock! ior fd)
    (let ((slot (%io-find-slot-locked ior fd)))
      (if (not slot)
          (set! action 1)
          (let* ((tc (%get-tc))
                 (fk (%alloc-fk! ctx raw-k tc #f)))
            (if tc (%set-tc! #f))
            (if (not (%vec-slot-cas-seq! slot 7 #f fk))
                (let ((g (%io-c-publish-waiter-and-gen! pvec fd #t)))
                  (if (not (fx= g seen-w))
                      (if (eq? (%vec-slot-cas-seq! slot 7 fk #f) fk)
                          (begin
                            (if tc (%set-tc! tc))
                            (%free-fk! ctx fk)
                            (set! action 1)))))
                (begin
                  (%vec-slot-store-seq! slot 1 (cons fk (vector-ref slot 1)))
                  (let ((g (%io-c-publish-waiter-and-gen! pvec fd #t)))
                    (if (not (fx= g seen-w))
                        (begin
                          (%io-list-remove! slot 1 fk)
                          (if tc (%set-tc! tc))
                          (%free-fk! ctx fk)
                          (set! action 1)))))))))
    (%io-fd-unlock! ior fd)
    (if (fx= action 1)
        (%return-oneshot! raw-k #t)
        (%sched-switch-next! ctx))))

(define (%io-park-connect-cont! raw-k info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %io-park-connect-on-sched! ctx raw-k info)))

(define (%io-wait-connect-write! sched fd seen-w deadline)
  (if (fx< seen-w 0)
      #f
      (let* ((ior (%sched-ensure-io-reactor! sched))
             (pvec (%ior-ptr-vec ior)))
        (if (not (fx= (%io-c-get-gen-seq pvec fd #t) seen-w))
            #t
            (if (fx>= (%io-c-peek-gen-acq pvec fd #t) 0)
                (%io-wait-fd-edge! sched fd #t seen-w deadline)
                (if deadline
                    (if (if (fixnum? deadline)
                            (fx<= (fx- deadline (%timer-now-us)) 0)
                            (<= (- deadline (real-time)) 0.0))
                        #f
                        (eq? (##continuation-capture
                              %io-park-edge-timeout-cont!
                              ior (vector fd #t seen-w deadline #f #t))
                             #t))
                    (eq? (##continuation-capture
                          %io-park-connect-cont!
                          (vector fd seen-w))
                         #t)))))))

;; Park current fiber using persistent edge-triggered EV_CLEAR / EPOLLET with
;; monotonic readiness epoch `seen-gen` snapshotted before the EAGAIN syscall.
(define (%io-wait-fd-edge! sched fd write? seen-gen deadline #!optional (closed-atom #f))
  (let ((ior (or (%sched-io sched) (%sched-ensure-io-reactor! sched))))
    (if deadline
        (if (if (fixnum? deadline)
                (fx<= (fx- deadline (%timer-now-us)) 0)
                (<= (- deadline (real-time)) 0.0))
            #f
            (eq? (##continuation-capture
                  %io-park-edge-timeout-cont!
                  ior (vector fd write? seen-gen deadline closed-atom))
                 #t))
        (let* ((ctx (%carrier-wctx))
               (fd-dir (fxior (fxarithmetic-shift-left fd 1) (if write? 1 0))))
          (if (and (%worker-ctx? ctx) (not (%wctx-fk-pool ctx)))
              (%free-fk! ctx (%make-fiber-k #f #f #f #f sched -1)))
          (eq? (##continuation-capture
                %io-park-edge-cont! fd-dir seen-gen closed-atom)
               #t)))))

;; Park current fiber until EITHER `(fd1, w1)` OR `(fd2, w2)` becomes ready
;; using the 4-state select claim protocol (0=REG, 1=PARKED, 2=CLAIMED, 3=EARLY).
;; Used by single-fiber bidirectional copy when both directions hit EAGAIN.
(define (%io-wait-2fd-on-sched! ctx raw-k info)
  (let* ((sched (%wctx-sched ctx))
         (ior (%sched-io sched))
         (fd1 (vector-ref info 0))
         (w1 (vector-ref info 1))
         (seen1 (vector-ref info 2))
         (cl1 (vector-ref info 3))
         (fd2 (vector-ref info 4))
         (w2 (vector-ref info 5))
         (seen2 (vector-ref info 6))
         (cl2 (vector-ref info 7))
         (ebox (vector-ref info 8))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (est (%make-fxatom 0))
         (entry (cons est fk)))
    (if (fx> (%wctx-nursery-batch ctx) 0) (%nursery-flush! ctx))
    (if tc (%set-tc! #f))
    (let ((frc (%io-sel-reg-2fd-c! ior entry fd1 w1 seen1 cl1 fd2 w2 seen2 cl2)))
      (cond
        ((fx= frc 1)
         (vector-set! ebox 0 entry)
         (vector-set! ebox 1 #t)
         (if (fx= (%fxatom-cas-seq! est 0 1) 0)
             (if (not tc)
                 (%io-sched-finish-harvest!
                  ctx ior (%io-sched-empty-harvest-c! ctx ior %FK-TYPE-PROTO))
                 (%sched-switch-next! ctx))
             (begin
               (vector-set! ebox 0 #f)
               (%io-sel-unreg-2fd-c! ior entry fd1 w1 fd2 w2)
               (if tc (%set-tc! tc))
               (%free-fk! ctx fk)
               (%return-oneshot! raw-k #t))))
        ((fx= frc 0)
         (vector-set! ebox 0 #f)
         (if tc (%set-tc! tc))
         (%free-fk! ctx fk)
         (%return-oneshot! raw-k #t))
        (else
         (vector-set! ebox 0 entry)
         (vector-set! ebox 1 #f)
         (if (not (%io-sel-register! sched fd1 w1 seen1 cl1 entry))
             (begin
               (vector-set! ebox 0 #f)
               (if tc (%set-tc! tc))
               (%free-fk! ctx fk)
               (%return-oneshot! raw-k #t))
             (if (not (%io-sel-register! sched fd2 w2 seen2 cl2 entry))
                 (begin
                   (vector-set! ebox 0 #f)
                   (%io-sel-unregister! sched fd1 w1 entry)
                   (if tc (%set-tc! tc))
                   (%free-fk! ctx fk)
                   (%return-oneshot! raw-k #t))
                 (if (fx= (%fxatom-cas-seq! est 0 1) 0)
                     (if (not tc)
                         (%io-sched-finish-harvest!
                          ctx ior (%io-sched-empty-harvest-c! ctx ior %FK-TYPE-PROTO))
                         (%sched-switch-next! ctx))
                     (begin
                       (vector-set! ebox 0 #f)
                       (%io-sel-unregister! sched fd1 w1 entry)
                       (%io-sel-unregister! sched fd2 w2 entry)
                       (if tc (%set-tc! tc))
                       (%free-fk! ctx fk)
                       (%return-oneshot! raw-k #t))))))))))

(define (%io-wait-2fd-cont! raw-k info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %io-wait-2fd-on-sched! ctx raw-k info)))

(define (%io-wait-2fd-edge! sched fd1 w1 seen1 cl1 fd2 w2 seen2 cl2)
  (if (and (fx= fd1 fd2) (eq? w1 w2))
      (%io-wait-fd-edge! sched fd1 w1 seen1 #f cl1)
      (let ((ior (or (%sched-io sched) (%sched-ensure-io-reactor! sched))))
        (if (%io-sel-precheck-2fd-c ior fd1 w1 seen1 cl1 fd2 w2 seen2 cl2)
            #t
            (let ((ebox (vector #f #f)))
              (##continuation-capture
               %io-wait-2fd-cont!
               (vector fd1 w1 seen1 cl1 fd2 w2 seen2 cl2 ebox))
              (let ((entry (vector-ref ebox 0)))
                (if entry
                    (if (vector-ref ebox 1)
                        (%io-sel-unreg-2fd-c! ior entry fd1 w1 fd2 w2)
                        (begin
                          (%io-sel-unregister! sched fd1 w1 entry)
                          (%io-sel-unregister! sched fd2 w2 entry)))))
              #t)))))

;; Park current fiber until `fd` is readable (`write? = #f`) or writable (`write? = #t`),
;; or until `deadline` expires. Returns #t if ready, #f if timed out / closed.
(define (%io-wait-fd! fd write? deadline #!optional (closed-atom #f))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (ior (%sched-ensure-io-reactor! sched)))
    (if deadline
        (if (if (fixnum? deadline)
                (fx<= (fx- deadline (%timer-now-us)) 0)
                (<= (- deadline (real-time)) 0.0))
            #f
            (let ((r (##continuation-capture
                      %io-park-timeout-cont! ior (vector fd write? deadline closed-atom))))
              (eq? r #t)))
        (eq? (##continuation-capture %io-park-cont! ior (vector fd write? closed-atom)) #t))))

;;;============================================================================

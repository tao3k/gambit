;;;============================================================================

;;; File: "io/park.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Async I/O Dekker Park Continuations, Select Registrations & FD Close Drain

;; Close and drain ALL waiters & select registrations on `fd` under its lock
;; stripe before closing the OS file descriptor (zero orphaned waiters, ABA-safe).
(define (%io-close-fd! sched fd)
  (let ((ior (%sched-io sched)))
    (if ior
        (let ((slk (%io-stripe-lock ior fd))
              (rf #f)
              (wf #f)
              (rsf #f)
              (woken-fk '())
              (woken-sel '()))
          (%spin-lock! slk)
          (let ((slot (%io-find-slot-locked ior fd)))
            (if slot
                (begin
                  (vector-set! slot 4 #t)
                  (%vec-fx-store-seq! slot 5 0)
                  (let ((f0 (vector-ref slot 6))
                        (f1 (vector-ref slot 7))
                        (sf0 (vector-ref slot 8))
                        (rw (vector-ref slot 0))
                        (ww (vector-ref slot 1))
                        (rs (vector-ref slot 2))
                        (ws (vector-ref slot 3)))
                    (vector-set! slot 6 #f)
                    (vector-set! slot 7 #f)
                    (vector-set! slot 8 #f)
                    (vector-set! slot 0 '())
                    (vector-set! slot 1 '())
                    (vector-set! slot 2 '())
                    (vector-set! slot 3 '())
                    (set! rf f0)
                    (set! wf f1)
                    (set! rsf sf0)
                    (set! woken-fk (%drain-mixed-waiters! rw woken-fk))
                    (set! woken-fk (%drain-mixed-waiters! ww woken-fk))
                    (set! woken-sel (append rs ws)))
                  (%io-clear-slot-locked! ior fd))))
          (%io-c-set-armed! (%ior-ptr-vec ior) fd 0)
          (%io-c-clear-waiter-bit! (%ior-ptr-vec ior) fd 3)
          (%io-c-disarm! (%ior-ptr-vec ior) fd)
          (%io-c-fd-close! fd)
          (%spin-unlock! slk)
          (if rf (begin (%fk-val-set! rf #f) (%wake-fk! rf)))
          (if wf (begin (%fk-val-set! wf #f) (%wake-fk! wf)))
          (if rsf (%ch-sel-wake-entry! rsf))
          (if (pair? woken-fk) (%wake-waiter-list! woken-fk #f))
          (if (pair? woken-sel) (%wake-select-list! woken-sel)))
        (%io-c-fd-close! fd))))

;; Stripe-locked half-close (`how-mask`: 1=SHUT_RD, 2=SHUT_WR, 3=SHUT_RDWR).
;; Acquires the exact same per-fd lock stripe as `%io-close-fd!` and re-checks
;; `closed == 0` under the lock before calling `shutdown(2)`, guaranteeing that
;; a delayed half-close can NEVER touch a closed or OS-recycled file descriptor.
(define (%io-shutdown-fd! sched fd closed how-mask who)
  (let ((ior (%sched-io sched)))
    (if ior
        (let ((pvec (%ior-ptr-vec ior))
              (slk (%io-stripe-lock ior fd))
              (rc 0)
              (rf #f)
              (wf #f)
              (rsf #f)
              (woken-fk '())
              (woken-sel '()))
          (%spin-lock! slk)
          (if (fx= (%fxatom-load-acq closed) 0)
              (begin
                (set! rc (%io-c-fd-shutdown! fd how-mask))
                (let ((slot (%io-find-slot-locked ior fd)))
                  (if slot
                      (begin
                        (if (not (fx= (fxand how-mask 1) 0))
                            (let ((f0 (vector-ref slot 6))
                                  (sf0 (vector-ref slot 8))
                                  (rw (vector-ref slot 0))
                                  (rs (vector-ref slot 2)))
                              (if f0 (begin (vector-set! slot 6 #f) (set! rf f0)))
                              (if sf0 (begin (vector-set! slot 8 #f) (set! rsf sf0)))
                              (if (pair? rw)
                                  (begin
                                    (vector-set! slot 0 '())
                                    (set! woken-fk (%drain-mixed-waiters! rw woken-fk))))
                              (if (pair? rs)
                                  (begin
                                    (vector-set! slot 2 '())
                                    (set! woken-sel (append rs woken-sel))))
                              (%io-c-clear-waiter-bit! pvec fd 1)))
                        (if (not (fx= (fxand how-mask 2) 0))
                            (let ((f1 (vector-ref slot 7))
                                  (ww (vector-ref slot 1))
                                  (ws (vector-ref slot 3)))
                              (if f1 (begin (vector-set! slot 7 #f) (set! wf f1)))
                              (if (pair? ww)
                                  (begin
                                    (vector-set! slot 1 '())
                                    (set! woken-fk (%drain-mixed-waiters! ww woken-fk))))
                              (if (pair? ws)
                                  (begin
                                    (vector-set! slot 3 '())
                                    (set! woken-sel (append ws woken-sel))))
                              (%io-c-clear-waiter-bit! pvec fd 2))))))))
          (%spin-unlock! slk)
          (if rf (begin (%fk-val-set! rf #t) (%wake-fk! rf)))
          (if wf (begin (%fk-val-set! wf #t) (%wake-fk! wf)))
          (if rsf (%ch-sel-wake-entry! rsf))
          (if (pair? woken-fk) (%wake-waiter-list! woken-fk #t))
          (if (pair? woken-sel) (%wake-select-list! woken-sel))
          (if (fx< rc 0)
              (error (string-append who ": shutdown failed") (fx- -2 rc)))
          #!void)
        #!void)))

;; Stripe-locked TCP_NODELAY setter (ABA-safe against concurrent close + FD recycle).
(define (%io-set-nodelay-fd! sched fd closed flag who)
  (let ((ior (%sched-io sched)))
    (if ior
        (let ((slk (%io-stripe-lock ior fd))
              (rc 0))
          (%spin-lock! slk)
          (if (fx= (%fxatom-load-acq closed) 0)
              (set! rc (%io-c-tcp-set-nodelay! fd (if flag 1 0))))
          (%spin-unlock! slk)
          (if (fx< rc 0)
              (error (string-append who ": setsockopt TCP_NODELAY failed") (fx- -2 rc)))
          #!void)
        #!void)))

;; Zero-syscall edge-epoch Dekker select registration on `fd` (write? = #f for
;; read, #t for write). Uses direct zero-cons `r-sel-fast` slot (index 8) when
;; free for read selects. Returns #t if `entry` was linked under persistent
;; EV_CLEAR / EPOLLET with `cur-gen == seen-gen`, or #f if closed, first-armed,
;; or already advanced. Preserves `has_waiter` via `%io-slot-has-waiters?`.
(define (%io-sel-register! sched fd write? seen-gen closed-atom entry)
  (let* ((ior (%sched-ensure-io-reactor! sched))
         (pvec (%ior-ptr-vec ior))
         (slk (%io-stripe-lock ior fd))
         (idx (if write? 3 2))
         (mask (if write? 2 1))
         (ok? #f))
    (%spin-lock! slk)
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
              (begin
                ;; Zero-syscall Dekker Step 1: publish has_waiter bit (seq_cst)
                (%io-c-set-waiter-bit! pvec fd mask)
                ;; Zero-syscall Dekker Step 2: check C-side monotonic readiness epoch (seq_cst)
                (if (not (fx= (%io-c-get-gen-seq pvec fd write?) seen-gen))
                    (begin
                      (if (not (%io-slot-has-waiters? slot write?))
                          (%io-c-clear-waiter-bit! pvec fd mask))
                      (set! ok? #f))
                    (begin
                      (if (and (not write?) (not (vector-ref slot 8)))
                          (vector-set! slot 8 entry)
                          (vector-set! slot idx (cons entry (vector-ref slot idx))))
                      (set! ok? #t)))))))
    (%spin-unlock! slk)
    ok?))

(define (%io-sel-unregister! sched fd write? entry)
  (let ((ior (%sched-io sched)))
    (if ior
        (let ((pvec (%ior-ptr-vec ior))
              (slk (%io-stripe-lock ior fd))
              (idx (if write? 3 2))
              (mask (if write? 2 1)))
          (%spin-lock! slk)
          (let ((slot (%io-find-slot-locked ior fd)))
            (if slot
                (begin
                  (if (and (not write?) (eq? (vector-ref slot 8) entry))
                      (vector-set! slot 8 #f)
                      (let rm ((cur (vector-ref slot idx)) (prev #f))
                        (cond
                          ((null? cur) #!void)
                          ((eq? (car cur) entry)
                           (if prev
                               (set-cdr! prev (cdr cur))
                               (vector-set! slot idx (cdr cur))))
                          (else (rm (cdr cur) cur)))))
                  (if (not (%io-slot-has-waiters? slot write?))
                      (%io-c-clear-waiter-bit! pvec fd mask)))))
          (%spin-unlock! slk)))))

;; Unlink a timed waiter entry from fd slot on timeout
(define (%io-unlink-waiter! ior fd write? entry)
  (let ((pvec (%ior-ptr-vec ior))
        (slk (%io-stripe-lock ior fd))
        (idx (if write? 1 0))
        (mask (if write? 2 1)))
    (%spin-lock! slk)
    (let ((slot (%io-find-slot-locked ior fd)))
      (if slot
          (begin
            (let rm ((cur (vector-ref slot idx)) (prev #f))
              (cond
                ((null? cur) #!void)
                ((eq? (car cur) entry)
                 (if prev
                     (set-cdr! prev (cdr cur))
                     (vector-set! slot idx (cdr cur))))
                (else (rm (cdr cur) cur))))
            (if (not (%io-slot-has-waiters? slot write?))
                (%io-c-clear-waiter-bit! pvec fd mask)))))
    (%spin-unlock! slk)))

(define (%io-park-on-sched! ctx raw-k info)
  (let* ((ior (%sched-io (%wctx-sched ctx)))
         (fd (vector-ref info 0))
         (write? (vector-ref info 1))
         (closed-atom (vector-ref info 2))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (pvec (%ior-ptr-vec ior))
         (slk (%io-stripe-lock ior fd))
         (idx (if write? 1 0))
         (fast-idx (if write? 7 6))
         (mask (if write? 2 1))
         (failed? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! slk)
    (if (and closed-atom (not (fx= (%fxatom-load-acq closed-atom) 0)))
        (set! failed? #t)
        (let* ((slot (%io-get-slot-locked! ior fd))
               (armed (vector-ref slot 5)))
          (%io-c-set-waiter-bit! pvec fd mask)
          (let ((rc (if (fx= (fxand armed mask) 0)
                        (%io-c-arm! pvec fd mask)
                        (%io-c-arm-edge! pvec fd armed))))
            (if (fx< rc 0)
                (set! failed? #t)
                (if (not (vector-ref slot fast-idx))
                    (vector-set! slot fast-idx fk)
                    (vector-set! slot idx (cons fk (vector-ref slot idx))))))))
    (%spin-unlock! slk)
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
         (slk (%io-stripe-lock ior fd))
         (idx (if write? 1 0))
         (mask (if write? 2 1))
         (failed? #f)
         (tnode (%timer-schedule! sched deadline 'timed-entry entry)))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! slk)
    (if (and closed-atom (not (fx= (%fxatom-load-acq closed-atom) 0)))
        (set! failed? #t)
        (let* ((slot (%io-get-slot-locked! ior fd))
               (armed (vector-ref slot 5)))
          (%io-c-set-waiter-bit! pvec fd mask)
          (let ((rc (if (fx= (fxand armed mask) 0)
                        (%io-c-arm! pvec fd mask)
                        (%io-c-arm-edge! pvec fd armed))))
            (if (fx< rc 0)
                (set! failed? #t)
                (vector-set! slot idx (cons entry (vector-ref slot idx)))))))
    (%spin-unlock! slk)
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
     if (___fd0 >= 0 && (___fd0 >> 10) < 1024) {
       ___WORD *___ior0 = ___BODY_AS(___ARG2, ___tSTRUCTURE);
       fiber_io_reactor_t *___r0 = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ior0[1], ___tU64VECTOR)))[0];
       fiber_io_fd_state_t *___st0 = ___r0 ? fiber_io_fd_state_get(___r0, (int)___fd0, 0) : 0;
       if (___st0) {
         uint32_t ___g0 = __atomic_load_n(___wr0 ? &___st0->w_gen : &___st0->r_gen, __ATOMIC_ACQUIRE);
         if ((___WORD)(___g0 & 0x3fffffffu) != ___INT(___ARG5)) {
           ___RESULT = ___FIX(2);
           break;
         }
       }
     }
     /* Never publish raw-k while still on raw-k's stack unless an inline zero-hop
      * %fiber-k switch (from private lifo OR local dq head) is eligible with headroom. */
     if (___INT(___ctx_f[14]) > 0 || ___ctx_f[10] == ___FAL) {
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
     ___SCMOBJ ___fk_type0 = ___BODY_AS(___ctx_f[10], ___tSTRUCTURE)[0];
     ___SCMOBJ ___lifo0 = ___ctx_f[6];
     ___WORD ___str0 = ___INT(___ctx_f[7]);
     ___WORD *___dq0 = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
     ___VOLATILE ___WORD *___dh0 = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq0[2], ___tVECTOR));
     ___VOLATILE ___WORD *___dt0 = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq0[3], ___tVECTOR));
     ___WORD ___h0 = ___INT(___atomic_word_load(___dh0, 1));
     ___WORD ___t0 = ___INT(___atomic_word_load(___dt0, 0));
     int ___can_lifo0 = 0;
     if (___lifo0 != ___FAL && ___STRUCTUREP(___lifo0) && (___str0 < 8 || ___t0 <= ___h0)) {
       ___WORD *___lf0 = ___BODY_AS(___lifo0, ___tSTRUCTURE);
       if (___lf0[0] == ___fk_type0 && ___lf0[2] == ___FAL) ___can_lifo0 = 1;
     }
     int ___can_dq0 = 0;
     if (!___can_lifo0 && ___h0 < ___t0) {
       ___SCMOBJ ___peek0 = ___gc_atomic_slot_load(___BODY_AS(___dq0[1], ___tVECTOR) + (___h0 & 4095), 1);
       if (___STRUCTUREP(___peek0)) {
         ___WORD *___pf0 = ___BODY_AS(___peek0, ___tSTRUCTURE);
         if (___pf0[0] == ___fk_type0 && ___pf0[2] == ___FAL) ___can_dq0 = 1;
       }
     }
     if (!___can_lifo0 && !___can_dq0) {
       ___RESULT = ___FIX(5);
       break;
     }
     if (___INT(___ctx_f[14]) > 0) {
       ___RESULT = ___FIX(3);
     } else {
       ___SCMOBJ ___fk = ___ctx_f[10];
       if (___fk == ___FAL) {
         ___RESULT = ___FIX(3);
       } else {
         ___WORD ___fdd = ___INT(___ARG4);
         ___WORD ___fd = ___fdd >> 1;
         int ___write = (int)(___fdd & 1);
         if (___fd < 0 || (___fd >> 10) >= 1024) {
           ___RESULT = ___FIX(3);
         } else {
           ___WORD *___ior_f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
           ___WORD *___stripes = ___BODY_AS(___ior_f[3], ___tVECTOR);
           ___VOLATILE ___WORD *___slk = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___stripes[___fd & 63], ___tVECTOR));
           int ___got = 0;
           int ___sp;
           for (___sp = 0; ___sp < 64; ___sp++) {
             if (___atomic_word_cas(___slk, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) {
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
             int ___out_code = 3;
             if (___ARG6 != ___FAL &&
                 ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG6, ___tVECTOR)), 1)) != 0) {
               ___out_code = 4;
             } else {
               ___WORD *___chunks = ___BODY_AS(___ior_f[4], ___tVECTOR);
               ___SCMOBJ ___chunk = ___gc_atomic_slot_load(___chunks + (___fd >> 10), 1);
               ___SCMOBJ ___slot = (___chunk != ___FAL)
                                   ? ___BODY_AS(___chunk, ___tVECTOR)[___fd & 1023]
                                   : ___FAL;
               if (___slot != ___FAL) {
                 ___WORD *___sf = ___BODY_AS(___slot, ___tVECTOR);
                 uint8_t ___mask = ___write ? 2u : 1u;
                 int ___fast_idx = ___write ? 7 : 6;
                 if ((___INT(___sf[5]) & (___WORD)___mask) != 0 && ___sf[___fast_idx] == ___FAL) {
                   fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ior_f[1], ___tU64VECTOR)))[0];
                   fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, (int)___fd, 0);
                   if (___st) {
                     /* Dekker Step 1: publish has_waiter bit (seq_cst) */
                     __atomic_fetch_or(&___st->has_waiter, ___mask, __ATOMIC_SEQ_CST);
                     /* Dekker Step 2: check monotonic readiness epoch (seq_cst) */
                     uint32_t ___g = __atomic_load_n(___write ? &___st->w_gen : &___st->r_gen, __ATOMIC_SEQ_CST);
                     if ((___WORD)(___g & 0x3fffffffu) != ___INT(___ARG5)) {
                       int ___other = ___write
                                      ? (___sf[1] != ___NUL || ___sf[3] != ___NUL)
                                      : (___sf[0] != ___NUL || ___sf[2] != ___NUL || ___sf[8] != ___FAL);
                       if (!___other) {
                         __atomic_fetch_and(&___st->has_waiter, (uint8_t)(~___mask), __ATOMIC_SEQ_CST);
                       }
                       ___out_code = 2;
                     } else {
                       /* Commit park: pop fk from freelist and install in slot[fast_idx] */
                       ___WORD *___fk_f = ___BODY_AS(___fk, ___tSTRUCTURE);
                       ___SCMOBJ ___pool_nxt = ___fk_f[4];
                       int ___satb = (___ps->mem.satb_active_ != 0);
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
                       ___GC_WRITE_BARRIER(___ps, ___slot, &___sf[___fast_idx], ___fk);
                       ___WORD_STORE_RELAXED(&___sf[___fast_idx], ___fk);
                       ___out_code = 1;
                     }
                   }
                 }
               }
             }
             ___atomic_word_store(___slk, ___FIX(0), 2);
             if (___out_code == 1) {
               /* Parked cleanly: inline LIFO or local-dq zero-hop direct continuation switch */
               ___WORD ___ticks = ___INT(___ctx_f[8]);
               if ((___ticks & 15) != 15) {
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
                   ___WORD ___dt = ___INT(___atomic_word_load(___dt_p, 0));
                   ___WORD ___dh = ___INT(___atomic_word_load(___dh_p, 1));
                   int ___dq_empty = (___dt <= ___dh);
                   ___SCMOBJ ___fk_type = ___BODY_AS(___fk, ___tSTRUCTURE)[0];
                   ___SCMOBJ ___lifo = ___ctx_f[6];
                   ___SCMOBJ ___next_fk = ___FAL;
                   int ___from_lifo = 0;
                   int ___ok_lifo = (___lifo != ___FAL && ___STRUCTUREP(___lifo) && (___streak < 8 || ___dq_empty));
                   if (___ok_lifo) {
                     ___WORD *___lf = ___BODY_AS(___lifo, ___tSTRUCTURE);
                     if (___lf[0] == ___fk_type && ___lf[2] == ___FAL) {
                       ___next_fk = ___lifo;
                       ___from_lifo = 1;
                       if (!___dq_empty) {
                         ___SCMOBJ ___pk = ___sch_f[11];
                         if (___pk != ___FAL) {
                           fiber_os_parker_t *___pp = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___pk, ___tU64VECTOR)))[0];
                           ___VOLATILE ___WORD *___srch_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch_f[9], ___tVECTOR));
                           fiber_parker_wake_one_ptr(___pp, ___srch_p);
                         }
                       }
                     }
                   }
                   if (___next_fk == ___FAL && !___dq_empty) {
                     ___SCMOBJ ___buf  = ___dq_f[1];
                     ___SCMOBJ ___nbuf = ___dq_f[4];
                     ___WORD *___buf_p  = ___BODY_AS(___buf, ___tVECTOR);
                     ___WORD *___nbuf_p = ___BODY_AS(___nbuf, ___tVECTOR);
                     int ___tries;
                     for (___tries = 0; ___tries < 16; ___tries++) {
                       ___WORD ___ch = ___INT(___atomic_word_load(___dh_p, 1));
                       if (___ch >= ___dt) break;
                       ___WORD ___cidx = ___ch & 4095;
                       ___WORD *___s  = ___buf_p + ___cidx;
                       ___WORD *___ns = ___nbuf_p + ___cidx;
                       ___SCMOBJ ___item = ___gc_atomic_slot_load(___s, 1);
                       if (!___STRUCTUREP(___item)) break;
                       ___WORD *___if = ___BODY_AS(___item, ___tSTRUCTURE);
                       if (___if[0] != ___fk_type || ___if[2] != ___FAL) break;
                       if (___atomic_word_cas(___dh_p, ___FIX(___ch), ___FIX(___ch + 1), 3) == ___FIX(___ch)) {
                         int ___satb_d = (___ps->mem.satb_active_ != 0);
                         if (___EXPECT_FALSE(___satb_d)) {
                           ___GC_WRITE_BARRIER(___ps, ___buf, ___s, ___FAL);
                           ___GC_WRITE_BARRIER(___ps, ___nbuf, ___ns, ___FAL);
                         }
                         ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___FAL), 0);
                         ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___ns), ___CAST(___WORD, ___FAL), 0);
                         ___next_fk = ___item;
                         if (___dt - (___ch + 1) > 0) {
                           ___SCMOBJ ___pk = ___sch_f[11];
                           if (___pk != ___FAL) {
                             fiber_os_parker_t *___pp = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___pk, ___tU64VECTOR)))[0];
                             ___VOLATILE ___WORD *___srch_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch_f[9], ___tVECTOR));
                             fiber_parker_wake_one_ptr(___pp, ___srch_p);
                           }
                         }
                         break;
                       }
                     }
                   }
                   if (___next_fk != ___FAL) {
                     int ___satb2 = (___ps->mem.satb_active_ != 0);
                     ___WORD *___lf = ___BODY_AS(___next_fk, ___tSTRUCTURE);
                     ___ctx_f[8] = ___FIX(___ticks + 1);
                     if (___from_lifo) {
                       if (___EXPECT_FALSE(___satb2)) {
                         ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___FAL);
                         ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[15], ___FAL);
                       }
                       ___WORD_STORE_RELAXED(&___ctx_f[6], ___FAL);
                       ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
                       ___ctx_f[7] = ___FIX((___streak < 8) ? (___streak + 1) : 1);
                     } else {
                       ___ctx_f[7] = ___FIX(0);
                     }
                     ___SCMOBJ ___nk = ___lf[1];
                     ___SCMOBJ ___nval = ___lf[3];
                     ___SCMOBJ ___phead = ___ctx_f[10];
                     if (___EXPECT_FALSE(___satb2)) {
                       ___GC_WRITE_BARRIER(___ps, ___next_fk, &___lf[1], ___FAL);
                       ___GC_WRITE_BARRIER(___ps, ___next_fk, &___lf[3], ___FAL);
                       ___GC_WRITE_BARRIER(___ps, ___next_fk, &___lf[4], ___phead);
                     } else if (___phead != ___FAL) {
                       ___GC_WRITE_BARRIER(___ps, ___next_fk, &___lf[4], ___phead);
                     }
                     ___WORD_STORE_RELAXED(&___lf[1], ___FAL);
                     ___WORD_STORE_RELAXED(&___lf[3], ___FAL);
                     ___WORD_STORE_RELAXED(&___lf[4], ___phead);
                     ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___next_fk);
                     ___WORD_STORE_RELAXED(&___ctx_f[10], ___next_fk);
                     ___ctx_f[11] = ___FIX(___INT(___ctx_f[11]) + 1);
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
                     /* Restore if oneshot return declined (put back into lifo or push onto lifo) */
                     ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___phead);
                     ___WORD_STORE_RELAXED(&___ctx_f[10], ___phead);
                     ___ctx_f[11] = ___FIX(___INT(___ctx_f[11]) - 1);
                     ___GC_WRITE_BARRIER(___ps, ___next_fk, &___lf[1], ___nk);
                     ___WORD_STORE_RELAXED(&___lf[1], ___nk);
                     ___GC_WRITE_BARRIER(___ps, ___next_fk, &___lf[3], ___nval);
                     ___WORD_STORE_RELAXED(&___lf[3], ___nval);
                     ___GC_WRITE_BARRIER(___ps, ___next_fk, &___lf[4], ___FAL);
                     ___WORD_STORE_RELAXED(&___lf[4], ___FAL);
                     if (___from_lifo) {
                       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___next_fk);
                       ___WORD_STORE_RELAXED(&___ctx_f[6], ___next_fk);
                     } else {
                       /* Stash popped dq fk in ctx.picked-n for no-poll graft to %worker-run-task */
                       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___next_fk);
                       ___WORD_STORE_RELAXED(&___ctx_f[16], ___next_fk);
                       ___out_code = 6;
                     }
                   }
                 }
               }
             }
             ___RESULT = ___FIX(___out_code);
           }
         }
       }
     }
    } while (0);"
    ctx ior raw-k fd-dir seen-gen closed-atom)
   3))

;; Lightweight C-only park for already-grafted `sched-k` trampoline (zero inline
;; continuation switch; immediately returns 1/2/3/4 so caller invokes %sched-switch-next!).
(define (%io-park-edge-c-sched! ctx ior raw-k fd-dir seen-gen closed-atom)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     if (___INT(___ctx_f[14]) > 0 || ___ctx_f[10] == ___FAL) {
       ___RESULT = ___FIX(3);
     } else {
       ___WORD ___fdd = ___INT(___ARG4);
       ___WORD ___fd = ___fdd >> 1;
       int ___write = (int)(___fdd & 1);
       if (___fd < 0 || (___fd >> 10) >= 1024) {
         ___RESULT = ___FIX(3);
       } else {
         ___WORD *___ior_f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
         ___WORD *___stripes = ___BODY_AS(___ior_f[3], ___tVECTOR);
         ___VOLATILE ___WORD *___slk = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___stripes[___fd & 63], ___tVECTOR));
         int ___got = 0;
         int ___sp;
         for (___sp = 0; ___sp < 64; ___sp++) {
           if (___atomic_word_cas(___slk, ___FIX(0), ___FIX(1), 1) == ___FIX(0)) {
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
           int ___out_code = 3;
           if (___ARG6 != ___FAL &&
               ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ARG6, ___tVECTOR)), 1)) != 0) {
             ___out_code = 4;
           } else {
             ___WORD *___chunks = ___BODY_AS(___ior_f[4], ___tVECTOR);
             ___SCMOBJ ___chunk = ___gc_atomic_slot_load(___chunks + (___fd >> 10), 1);
             ___SCMOBJ ___slot = (___chunk != ___FAL)
                                 ? ___BODY_AS(___chunk, ___tVECTOR)[___fd & 1023]
                                 : ___FAL;
             if (___slot != ___FAL) {
               ___WORD *___sf = ___BODY_AS(___slot, ___tVECTOR);
               uint8_t ___mask = ___write ? 2u : 1u;
               int ___fast_idx = ___write ? 7 : 6;
               if ((___INT(___sf[5]) & (___WORD)___mask) != 0 && ___sf[___fast_idx] == ___FAL) {
                 fiber_io_reactor_t *___r = (fiber_io_reactor_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ior_f[1], ___tU64VECTOR)))[0];
                 fiber_io_fd_state_t *___st = fiber_io_fd_state_get(___r, (int)___fd, 0);
                 if (___st) {
                   __atomic_fetch_or(&___st->has_waiter, ___mask, __ATOMIC_SEQ_CST);
                   uint32_t ___g = __atomic_load_n(___write ? &___st->w_gen : &___st->r_gen, __ATOMIC_SEQ_CST);
                   if ((___WORD)(___g & 0x3fffffffu) != ___INT(___ARG5)) {
                     int ___other = ___write
                                    ? (___sf[1] != ___NUL || ___sf[3] != ___NUL)
                                    : (___sf[0] != ___NUL || ___sf[2] != ___NUL || ___sf[8] != ___FAL);
                     if (!___other) {
                       __atomic_fetch_and(&___st->has_waiter, (uint8_t)(~___mask), __ATOMIC_SEQ_CST);
                     }
                     ___out_code = 2;
                   } else {
                     ___SCMOBJ ___fk = ___ctx_f[10];
                     ___WORD *___fk_f = ___BODY_AS(___fk, ___tSTRUCTURE);
                     ___SCMOBJ ___pool_nxt = ___fk_f[4];
                     int ___satb = (___ps->mem.satb_active_ != 0);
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
                     ___GC_WRITE_BARRIER(___ps, ___slot, &___sf[___fast_idx], ___fk);
                     ___WORD_STORE_RELAXED(&___sf[___fast_idx], ___fk);
                     ___out_code = 1;
                   }
                 }
               }
             }
           }
           ___atomic_word_store(___slk, ___FIX(0), 2);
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
         (slk (%io-stripe-lock ior fd))
         (action 0)) ;; 0=parked, 1=retry(#t), 2=closed/err(#f)
    (if (fx> (%wctx-nursery-batch ctx) 0) (%nursery-flush! ctx))
    (%spin-lock! slk)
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
              (begin
                ;; Dekker Step 1: publish has_waiter bit (seq_cst) BEFORE re-reading c_gen
                (%io-c-set-waiter-bit! pvec fd mask)
                ;; Dekker Step 2: check C-side monotonic readiness epoch (seq_cst)
                (if (not (fx= (%io-c-get-gen-seq pvec fd write?) seen-gen))
                    (begin
                      ;; Abort park: clear has_waiter ONLY if no other waiter remains parked!
                      (if (not (%io-slot-has-waiters? slot write?))
                          (%io-c-clear-waiter-bit! pvec fd mask))
                      (set! action 1))
                    (let* ((tc (%get-tc))
                           (fk (%alloc-fk! ctx raw-k tc #f)))
                      (if tc (%set-tc! #f))
                      (if (not (vector-ref slot fast-idx))
                          (vector-set! slot fast-idx fk)
                          (vector-set! slot idx (cons fk (vector-ref slot idx))))))))))
    (%spin-unlock! slk)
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
          ((fx= rc 1)
           (if (and (not (%wctx-lifo ctx))
                    (%dq-empty-rlx? (%wctx-dq ctx))
                    (not (fx= (fxand (%wctx-ticks ctx) 15) 15)))
               (%worker-dispatch ctx 0)
               (%sched-switch-next! ctx)))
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
         (idx (if write? 1 0))
         (mask (if write? 2 1))
         (pvec (%ior-ptr-vec ior))
         (slk (%io-stripe-lock ior fd))
         (action 0) ;; 0=parked, 1=retry(#t), 2=closed/err(#f)
         (entry #f)
         (fk #f)
         (tnode #f))
    (if (fx> (%wctx-nursery-batch ctx) 0) (%nursery-flush! ctx))
    (%spin-lock! slk)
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
              (begin
                (%io-c-set-waiter-bit! pvec fd mask)
                (if (not (fx= (%io-c-get-gen-seq pvec fd write?) seen-gen))
                    (begin
                      (if (not (%io-slot-has-waiters? slot write?))
                          (%io-c-clear-waiter-bit! pvec fd mask))
                      (set! action 1))
                    (let* ((tc (%get-tc))
                           (fk0 (%alloc-fk! ctx raw-k tc #f))
                           (est (%make-fxatom 0))
                           (e0 (vector est fk0 'io-timeout)))
                      (if tc (%set-tc! #f))
                      (set! fk fk0)
                      (set! entry e0)
                      (set! tnode (%timer-schedule! sched deadline 'timed-entry e0))
                      (vector-set! slot idx (cons e0 (vector-ref slot idx)))))))))
    (%spin-unlock! slk)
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

;; Park current fiber using persistent edge-triggered EV_CLEAR / EPOLLET with
;; monotonic readiness epoch `seen-gen` snapshotted before the EAGAIN syscall.
(define (%io-wait-fd-edge! sched fd write? seen-gen deadline #!optional (closed-atom #f))
  (let ((ior (%sched-ensure-io-reactor! sched)))
    (if deadline
        (let ((rem (- deadline (real-time))))
          (if (<= rem 0.0)
              #f
              (eq? (##continuation-capture
                    %io-park-edge-timeout-cont!
                    ior (vector fd write? seen-gen deadline closed-atom))
                   #t)))
        (let* ((ctx (%carrier-wctx))
               (fd-dir (fxior (fxarithmetic-shift-left fd 1) (if write? 1 0))))
          (if (and (%worker-ctx? ctx) (not (%wctx-fk-pool ctx)))
              (%free-fk! ctx (%make-fiber-k #f #f #f #f sched)))
          (eq? (##continuation-capture
                %io-park-edge-cont! fd-dir seen-gen closed-atom)
               #t)))))

;; Park current fiber until `fd` is readable (`write? = #f`) or writable (`write? = #t`),
;; or until `deadline` expires. Returns #t if ready, #f if timed out / closed.
(define (%io-wait-fd! fd write? deadline #!optional (closed-atom #f))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (ior (%sched-ensure-io-reactor! sched)))
    (if deadline
        (let ((rem (- deadline (real-time))))
          (if (<= rem 0.0)
              #f
              (let ((r (##continuation-capture
                        %io-park-timeout-cont! ior (vector fd write? deadline closed-atom))))
                (eq? r #t))))
        (eq? (##continuation-capture %io-park-cont! ior (vector fd write? closed-atom)) #t))))

;;;============================================================================

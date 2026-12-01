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

(define (%io-park-cont! raw-k ior info)
  (let* ((fd (vector-ref info 0))
         (write? (vector-ref info 1))
         (closed-atom (vector-ref info 2))
         (ctx (%current-wctx))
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

(define (%io-park-timeout-cont! raw-k ior info)
  (let* ((fd (vector-ref info 0))
         (write? (vector-ref info 1))
         (deadline (vector-ref info 2))
         (closed-atom (vector-ref info 3))
         (ctx (%current-wctx))
         (sched (%wctx-sched ctx))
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

;; Zero-allocation edge-triggered park continuation with striped FD locking,
;; 2-variable Dekker (has_waiter + C-side monotonic readiness epoch), and direct
;; r-fast/w-fast single-waiter slots.
(define (%io-park-edge-cont! raw-k fd-dir seen-gen closed-atom)
  (let* ((fd (fxarithmetic-shift-right fd-dir 1))
         (write? (not (fx= (fxand fd-dir 1) 0)))
         (idx (if write? 1 0))
         (fast-idx (if write? 7 6))
         (mask (if write? 2 1))
         (ctx (%current-wctx))
         (ior (%sched-io (%wctx-sched ctx)))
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

(define (%io-park-edge-timeout-cont! raw-k ior info)
  (let* ((fd (vector-ref info 0))
         (write? (vector-ref info 1))
         (seen-gen (vector-ref info 2))
         (deadline (vector-ref info 3))
         (closed-atom (vector-ref info 4))
         (idx (if write? 1 0))
         (mask (if write? 2 1))
         (ctx (%current-wctx))
         (sched (%wctx-sched ctx))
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
        (let ((fd-dir (fxior (fxarithmetic-shift-left fd 1) (if write? 1 0))))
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

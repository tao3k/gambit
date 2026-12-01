;;;============================================================================

;;; File: "io-reactor.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Scheduler-Owned 64-Stripe Async I/O Reactor, Dekker Parkers, Pipes & FD I/O

;; ============================================================================
;; Scheduler-Owned Lazy Async I/O Reactor
;; ============================================================================

;; Per-fd waiter slot (8 fields; readiness epochs & waiter bits live in C FD slab):
;;   #(r-waiters w-waiters r-sels w-sels closed? armed-mask r-fast w-fast)
(define-type %io-reactor
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000031
  constructor: %make-io-reactor
  predicate: %io-reactor?
  (ptr-vec   %ior-ptr-vec)
  (lock      %ior-lock)      ;; overflow table lock (fd >= 4096)
  (stripes   %ior-stripes)   ;; 64 cache-line-padded per-fd lock stripes
  (table     %ior-table)
  (fd-vec    %ior-fd-vec)
  (poll-bufs %ior-poll-bufs) ;; per-worker s32vector(128) [0..63]=fds [64..127]=masks
  (rx-bufs   %ior-rx-bufs))  ;; per-worker reusable 4096B u8vector for select chunk reads

(define (%io-stripe-lock ior fd)
  (##vector-ref (%ior-stripes ior) (fxand fd 63)))

(define (%io-find-slot-locked ior fd)
  (if (and (fx>= fd 0) (fx< fd 4096))
      (##vector-ref (%ior-fd-vec ior) fd)
      (let ((tl (%ior-lock ior)))
        (%spin-lock! tl)
        (let ((s (table-ref (%ior-table ior) fd #f)))
          (%spin-unlock! tl)
          s))))

(define (%io-get-slot-locked! ior fd)
  (let ((slot (%io-find-slot-locked ior fd)))
    (if slot
        slot
        (let ((ns (vector '() '() '() '() #f 0 #f #f)))
          (%io-c-ensure-fd-state! (%ior-ptr-vec ior) fd)
          (if (and (fx>= fd 0) (fx< fd 4096))
              (begin
                (%seq-cst-fence!)
                (##vector-set! (%ior-fd-vec ior) fd ns))
              (let ((tl (%ior-lock ior)))
                (%spin-lock! tl)
                (table-set! (%ior-table ior) fd ns)
                (%spin-unlock! tl)))
          ns))))

;; Lock-free acquire snapshot of the per-fd readiness epoch directly from the
;; dynamic C-side chunked FD slab (0 Scheme vector hops, works for all OS FDs).
(define (%io-peek-gen-acq sched fd write?)
  (let ((ior (%sched-io sched)))
    (if ior
        (%io-c-peek-gen-acq (%ior-ptr-vec ior) fd write?)
        -1)))

;; Pre-arm persistent EV_CLEAR / EPOLLET (mask=3 for TCP, mask=1 for pipe read-end).
(define (%io-prearm-fd-mask! sched fd mask)
  (let* ((ior (%sched-ensure-io-reactor! sched))
         (pvec (%ior-ptr-vec ior))
         (slk (%io-stripe-lock ior fd)))
    (%spin-lock! slk)
    (let* ((slot (%io-get-slot-locked! ior fd))
           (armed (vector-ref slot 5)))
      (if (not (fx= (fxand armed mask) mask))
          (let* ((new-mask (fxior armed mask))
                 (rc (%io-c-arm-edge! pvec fd new-mask)))
            (if (fx>= rc 0)
                (begin
                  (%vec-fx-store-seq! slot 5 new-mask)
                  (%io-c-set-armed! pvec fd new-mask))))))
    (%spin-unlock! slk)))

(define (%io-prearm-tcp-fd! sched fd)
  (%io-prearm-fd-mask! sched fd 3))

;; Dispatch one ready (fd, mask) event under its per-fd lock stripe, waking
;; direct r-fast/w-fast single waiters with zero list allocation and clearing
;; C-side has_waiter bits under stripe_lock.
(define (%io-dispatch-fd-event! ior fd mask)
  (let ((pvec (%ior-ptr-vec ior))
        (slk (%io-stripe-lock ior fd))
        (rf #f)
        (wf #f)
        (woken-fk '())
        (woken-sel '()))
    (%spin-lock! slk)
    (let ((slot (%io-find-slot-locked ior fd)))
      (if slot
          (begin
            (if (not (fx= (fxand mask 1) 0))
                (let ((f0 (vector-ref slot 6))
                      (rw (vector-ref slot 0))
                      (rs (vector-ref slot 2)))
                  (if f0
                      (begin
                        (vector-set! slot 6 #f)
                        (set! rf f0)))
                  (if (pair? rw)
                      (begin
                        (vector-set! slot 0 '())
                        (set! woken-fk (%drain-mixed-waiters! rw woken-fk))))
                  (if (pair? rs)
                      (begin
                        (vector-set! slot 2 '())
                        (set! woken-sel (append rs woken-sel))))
                  (%io-c-clear-waiter-bit! pvec fd 1)))
            (if (not (fx= (fxand mask 2) 0))
                (let ((f1 (vector-ref slot 7))
                      (ww (vector-ref slot 1))
                      (ws (vector-ref slot 3)))
                  (if f1
                      (begin
                        (vector-set! slot 7 #f)
                        (set! wf f1)))
                  (if (pair? ww)
                      (begin
                        (vector-set! slot 1 '())
                        (set! woken-fk (%drain-mixed-waiters! ww woken-fk))))
                  (if (pair? ws)
                      (begin
                        (vector-set! slot 3 '())
                        (set! woken-sel (append ws woken-sel))))
                  (%io-c-clear-waiter-bit! pvec fd 2))))
          (%io-c-clear-waiter-bit! pvec fd mask)))
    (%spin-unlock! slk)
    (if rf (begin (%fk-val-set! rf #t) (%wake-fk! rf)))
    (if wf (begin (%fk-val-set! wf #t) (%wake-fk! wf)))
    (if (pair? woken-fk) (%wake-waiter-list! woken-fk #t))
    (if (pair? woken-sel) (%wake-select-list! woken-sel))))

;; Cooperative in-band poll: runs trylock non-blocking kevent(0)/epoll_wait(0)
;; directly on the calling carrier thread using its private scratch s32vector(128).
(define (%io-poll-ready! ior ctx)
  (let* ((pvec (%ior-ptr-vec ior))
         (buf (##vector-ref (%ior-poll-bufs ior) (%wctx-wid ctx)))
         (nev (%io-c-poll-nowait! pvec buf)))
    (if (fx> nev 0)
        (let lp ((i 0))
          (if (fx< i nev)
              (begin
                (%io-dispatch-fd-event! ior (s32vector-ref buf i) (s32vector-ref buf (fx+ i 64)))
                (lp (fx+ i 1))))))))

;; Single-lease blocking driver park called from %worker-dispatch when a carrier
;; goes idle. Returns #t if this carrier acquired the driver lease and handled
;; the blocking wait (or aborted on visible work/exit), #f if another carrier
;; already owns the driver lease (caller sleeps on OS parker).
(define (%io-park-and-poll-driver! ior ctx sched)
  (let ((pvec (%ior-ptr-vec ior)))
    (if (%io-c-try-acquire-driver! pvec)
        (if (or (%sched-check-quiescent-or-exit! sched) (%sched-any-work-visible? sched))
            (begin
              (%io-c-abort-driver! pvec)
              #t)
            (let* ((buf (##vector-ref (%ior-poll-bufs ior) (%wctx-wid ctx)))
                   (nev (%io-c-wait-driver-ffi! (u64vector-ref pvec 0) 2000)))
              (%io-c-finish-driver! pvec buf nev)
              (if (fx> nev 0)
                  (begin
                    (let lp ((i 0))
                      (if (fx< i nev)
                          (begin
                            (%io-dispatch-fd-event! ior (s32vector-ref buf i) (s32vector-ref buf (fx+ i 64)))
                            (lp (fx+ i 1)))))
                    (if (fx> nev 1)
                        (%parker-wake-one! sched))))
              #t))
        #f)))

;; Compatibility wrapper draining ready events when called without ctx
(define (%io-drain-ready! ior)
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (%io-poll-ready! ior ctx))))

(define (%sched-ensure-io-reactor! sched)
  (let ((existing (%sched-io sched)))
    (if existing
        existing
        (let ((lock (%sched-io-lock sched))
              (res #f))
          (%spin-lock! lock)
          (let ((cur (%sched-io sched)))
            (if cur
                (set! res cur)
                (let* ((w (%sched-num-workers sched))
                       (stripes (let ((v (make-vector 64 #f)))
                                  (let lp ((i 0))
                                    (if (fx< i 64)
                                        (begin (##vector-set! v i (%make-padded-fxatom 0))
                                               (lp (fx+ i 1)))))
                                  v))
                       (pbufs (let ((v (make-vector w #f)))
                                (let lp ((i 0))
                                  (if (fx< i w)
                                      (begin (##vector-set! v i (make-s32vector 128 0))
                                             (lp (fx+ i 1)))))
                                v))
                       (rxbufs (let ((v (make-vector w #f)))
                                 (let lp ((i 0))
                                   (if (fx< i w)
                                       (begin (##vector-set! v i (make-u8vector 4096 0))
                                              (lp (fx+ i 1)))))
                                 v))
                       (pvec (%io-c-create (%sched-parker sched)))
                       (ior (%make-io-reactor pvec (%make-fxatom 0) stripes (make-table)
                                              (make-vector 4096 #f) pbufs rxbufs)))
                  (%seq-cst-fence!)
                  (%sched-io-set! sched ior)
                  (set! res ior))))
          (%spin-unlock! lock)
          res))))

(define (%io-shutdown! sched)
  (let ((ior (%sched-io sched)))
    (if ior
        (%io-c-destroy! (%ior-ptr-vec ior)))))

;; Close and drain ALL waiters & select registrations on `fd` under its lock
;; stripe before closing the OS file descriptor (zero orphaned waiters, ABA-safe).
(define (%io-close-fd! sched fd)
  (let ((ior (%sched-io sched)))
    (if ior
        (let ((slk (%io-stripe-lock ior fd))
              (rf #f)
              (wf #f)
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
                        (rw (vector-ref slot 0))
                        (ww (vector-ref slot 1))
                        (rs (vector-ref slot 2))
                        (ws (vector-ref slot 3)))
                    (vector-set! slot 6 #f)
                    (vector-set! slot 7 #f)
                    (vector-set! slot 0 '())
                    (vector-set! slot 1 '())
                    (vector-set! slot 2 '())
                    (vector-set! slot 3 '())
                    (set! rf f0)
                    (set! wf f1)
                    (set! woken-fk (%drain-mixed-waiters! rw woken-fk))
                    (set! woken-fk (%drain-mixed-waiters! ww woken-fk))
                    (set! woken-sel (append rs ws)))
                  (if (and (fx>= fd 0) (fx< fd 4096))
                      (##vector-set! (%ior-fd-vec ior) fd #f)
                      (let ((tl (%ior-lock ior)))
                        (%spin-lock! tl)
                        (table-set! (%ior-table ior) fd)
                        (%spin-unlock! tl))))))
          (%io-c-set-armed! (%ior-ptr-vec ior) fd 0)
          (%io-c-clear-waiter-bit! (%ior-ptr-vec ior) fd 3)
          (%io-c-disarm! (%ior-ptr-vec ior) fd)
          (%io-c-fd-close! fd)
          (%spin-unlock! slk)
          (if rf (begin (%fk-val-set! rf #f) (%wake-fk! rf)))
          (if wf (begin (%fk-val-set! wf #f) (%wake-fk! wf)))
          (if (pair? woken-fk) (%wake-waiter-list! woken-fk #f))
          (if (pair? woken-sel) (%wake-select-list! woken-sel)))
        (%io-c-fd-close! fd))))

;; Select registration/unregistration on `fd` (write? = #f for read, #t for write).
;; Preserves monotonic persistent EV_CLEAR / EPOLLET once armed (re-arms edge
;; mode to trigger immediately if already ready without downgrading to oneshot).
(define (%io-sel-register! sched fd write? entry)
  (let* ((ior (%sched-ensure-io-reactor! sched))
         (pvec (%ior-ptr-vec ior))
         (slk (%io-stripe-lock ior fd))
         (idx (if write? 3 2))
         (mask (if write? 2 1)))
    (%spin-lock! slk)
    (let* ((slot (%io-get-slot-locked! ior fd))
           (armed (vector-ref slot 5)))
      (vector-set! slot idx (cons entry (vector-ref slot idx)))
      (%io-c-set-waiter-bit! pvec fd mask)
      (if (fx= (fxand armed mask) 0)
          (%io-c-arm! pvec fd mask)
          (%io-c-arm-edge! pvec fd armed)))
    (%spin-unlock! slk)))

(define (%io-sel-unregister! sched fd write? entry)
  (let ((ior (%sched-io sched)))
    (if ior
        (let ((pvec (%ior-ptr-vec ior))
              (slk (%io-stripe-lock ior fd))
              (idx (if write? 3 2))
              (widx (if write? 1 0))
              (fidx (if write? 7 6))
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
                  (if (and (not (vector-ref slot fidx))
                           (null? (vector-ref slot widx))
                           (null? (vector-ref slot idx)))
                      (%io-c-clear-waiter-bit! pvec fd mask)))))
          (%spin-unlock! slk)))))

;; Unlink a timed waiter entry from fd slot on timeout
(define (%io-unlink-waiter! ior fd write? entry)
  (let ((pvec (%ior-ptr-vec ior))
        (slk (%io-stripe-lock ior fd))
        (idx (if write? 1 0))
        (sidx (if write? 3 2))
        (fidx (if write? 7 6))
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
            (if (and (not (vector-ref slot fidx))
                     (null? (vector-ref slot idx))
                     (null? (vector-ref slot sidx)))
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
         (sel-idx (if write? 3 2))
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
                      (if (and (not (vector-ref slot fast-idx))
                               (null? (vector-ref slot idx))
                               (null? (vector-ref slot sel-idx)))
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
         (sel-idx (if write? 3 2))
         (fast-idx (if write? 7 6))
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
                      (if (and (not (vector-ref slot fast-idx))
                               (null? (vector-ref slot idx))
                               (null? (vector-ref slot sel-idx)))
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

(define (fiber-io-fd-wait-readable! fd #!optional (timeout-secs #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-io-fd-wait-readable!: expected non-negative fixnum fd" fd))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-io-fd-wait-readable!: expected non-negative real timeout or #f" timeout-secs))
  (%io-wait-fd! fd #f (if timeout-secs (+ (real-time) timeout-secs) #f)))

(define (fiber-io-fd-wait-writable! fd #!optional (timeout-secs #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-io-fd-wait-writable!: expected non-negative fixnum fd" fd))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-io-fd-wait-writable!: expected non-negative real timeout or #f" timeout-secs))
  (%io-wait-fd! fd #t (if timeout-secs (+ (real-time) timeout-secs) #f)))

;; Non-blocking OS pipe pair `(cons read-fd write-fd)` + direct fd read/write/close
(define (fiber-pipe)
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (v (%io-c-pipe))
         (rfd (s32vector-ref v 0))
         (wfd (s32vector-ref v 1)))
    (if (fx< rfd 0)
        (error "fiber-pipe: failed to create pipe"))
    (%io-prearm-fd-mask! sched rfd 1)
    (cons rfd wfd)))

(define (fiber-fd-read! fd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-read!: expected non-negative fixnum fd" fd))
  (if (not (u8vector? u8))
      (error "fiber-fd-read!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-fd-read!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-fd-read!: expected non-negative real timeout or #f" timeout-secs))
    (if (fx= start e)
        0
        (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
              (sched (%wctx-sched (%current-wctx))))
          (let lp ()
            (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
                   (n (%io-c-fd-read-nb fd u8 start e)))
              (cond
                ((fx>= n 0) n)
                ((fx= n -1)
                 (if (%io-wait-fd-edge! sched fd #f seen-gen deadline)
                     (lp)
                     timeout-val))
                (else
                 (error "fiber-fd-read!: I/O error" (fx- -2 n))))))))))

(define (fiber-fd-write! fd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-write!: expected non-negative fixnum fd" fd))
  (if (not (u8vector? u8))
      (error "fiber-fd-write!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-fd-write!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-fd-write!: expected non-negative real timeout or #f" timeout-secs))
    (if (fx= start e)
        0
        (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
              (sched (%wctx-sched (%current-wctx))))
          (let lp ()
            (let* ((seen-gen (%io-peek-gen-acq sched fd #t))
                   (n (%io-c-fd-write-nb fd u8 start e)))
              (cond
                ((fx>= n 0) n)
                ((fx= n -1)
                 (if (%io-wait-fd-edge! sched fd #t seen-gen deadline)
                     (lp)
                     timeout-val))
                (else
                 (error "fiber-fd-write!: I/O error" (fx- -2 n))))))))))

(define (fiber-fd-read-exact! fd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-read-exact!: expected non-negative fixnum fd" fd))
  (if (not (u8vector? u8))
      (error "fiber-fd-read-exact!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-fd-read-exact!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-fd-read-exact!: expected non-negative real timeout or #f" timeout-secs))
    (if (fx= start e)
        0
        (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
              (sched (%wctx-sched (%current-wctx))))
          (let lp ((pos start))
            (if (fx>= pos e)
                (fx- pos start)
                (let* ((seen-gen (%io-peek-gen-acq sched fd #f))
                       (n (%io-c-fd-read-exact-nb fd u8 pos e)))
                  (cond
                    ((fx> n 0) (lp (fx+ pos n)))
                    ((fx= n 0) (fx- pos start))
                    ((fx= n -1)
                     (if (%io-wait-fd-edge! sched fd #f seen-gen deadline)
                         (lp pos)
                         timeout-val))
                    (else
                     (error "fiber-fd-read-exact!: I/O error" (fx- -2 n)))))))))))

(define (fiber-fd-write-all! fd u8 #!optional (start 0) (end #f) (timeout-secs #f) (timeout-val #f))
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-write-all!: expected non-negative fixnum fd" fd))
  (if (not (u8vector? u8))
      (error "fiber-fd-write-all!: expected u8vector" u8))
  (let* ((ulen (u8vector-length u8))
         (e (if end end ulen)))
    (if (or (not (fixnum? start)) (not (fixnum? e)) (fx< start 0) (fx> e ulen) (fx> start e))
        (error "fiber-fd-write-all!: invalid slice bounds" start e))
    (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
        (error "fiber-fd-write-all!: expected non-negative real timeout or #f" timeout-secs))
    (if (fx= start e)
        0
        (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
              (sched (%wctx-sched (%current-wctx))))
          (let lp ((pos start))
            (if (fx>= pos e)
                (fx- e start)
                (let* ((seen-gen (%io-peek-gen-acq sched fd #t))
                       (n (%io-c-fd-write-all-nb fd u8 pos e)))
                  (cond
                    ((fx> n 0) (lp (fx+ pos n)))
                    ((fx= n -1)
                     (if (%io-wait-fd-edge! sched fd #t seen-gen deadline)
                         (lp pos)
                         timeout-val))
                    ((fx= n 0)
                     (error "fiber-fd-write-all!: short zero write" fd))
                    (else
                     (error "fiber-fd-write-all!: I/O error" (fx- -2 n)))))))))))

(define (fiber-fd-close! fd)
  (if (or (not (fixnum? fd)) (fx< fd 0))
      (error "fiber-fd-close!: expected non-negative fixnum fd" fd))
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (%io-close-fd! (%wctx-sched ctx) fd)
        (%io-c-fd-close! fd)))
  #!void)

;;;============================================================================

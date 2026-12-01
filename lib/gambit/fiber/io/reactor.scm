;;;============================================================================

;;; File: "io/reactor.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Scheduler-Owned 64-Stripe Async I/O Reactor & 2-Level Chunked FD Directory
;;;
;;; Uses a unified 2-level lazy chunked Scheme FD directory (1024 chunks x 1024
;;; slots = 1,048,576 FDs) mirroring the C-side FD slab, eliminating hardcoded
;;; fixed-size FD ceilings and overflow hash-table dual truth.

;; Must match FIBER_IO_EVENT_BATCH in io/c-driver.scm.
(define %IO-EVENT-BATCH 128)

;; Per-fd waiter slot (9 fields; readiness epochs & waiter bits live in C FD slab):
;;   #(r-waiters w-waiters r-sels w-sels closed? armed-mask r-fast w-fast r-sel-fast)
(define-type %io-reactor
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000031
  constructor: %make-io-reactor
  predicate: %io-reactor?
  (ptr-vec   %ior-ptr-vec)
  (lock      %ior-lock)      ;; chunk-directory install spinlock (once per 1024-FD chunk)
  (stripes   %ior-stripes)   ;; 64 cache-line-padded per-fd lock stripes
  (fd-chunks %ior-fd-chunks) ;; 1024-slot directory of lazy 1024-slot FD chunks (1,048,576 FDs)
  (poll-bufs %ior-poll-bufs) ;; per-worker s32vector(2*BATCH) [0..B-1]=fds [B..2B-1]=masks
  (rx-bufs   %ior-rx-bufs)   ;; per-worker reusable 4096B u8vector for select chunk reads
  (peer-bufs %ior-peer-bufs));; per-worker reusable s32vector(6) [af(4|6), port, w0..w3] for zero-alloc IPv4/IPv6 UDP recv

(define (%io-stripe-lock ior fd)
  (##vector-ref (%ior-stripes ior) (fxand fd 63)))

;; Lock-free chunk-directory lookup under per-fd stripe lock.
(define (%io-find-slot-locked ior fd)
  (let ((ci (fxarithmetic-shift-right fd 10)))
    (if (or (fx< fd 0) (fx>= ci 1024))
        #f
        (let ((chunk (%dq-slot-load-acq (%ior-fd-chunks ior) ci)))
          (if chunk
              (##vector-ref chunk (fxand fd 1023))
              #f)))))

;; Get or lazily allocate the 8-field waiter slot for `fd` under its stripe lock.
(define (%io-get-slot-locked! ior fd)
  (let ((ci (fxarithmetic-shift-right fd 10)))
    (if (or (fx< fd 0) (fx>= ci 1024))
        (error "fiber async I/O: fd exceeds chunk directory capacity" fd))
    (let* ((chunks (%ior-fd-chunks ior))
           (chunk (let ((c (%dq-slot-load-acq chunks ci)))
                    (if c
                        c
                        (let ((tl (%ior-lock ior)))
                          (%spin-lock! tl)
                          (let ((c2 (##vector-ref chunks ci)))
                            (if c2
                                (begin (%spin-unlock! tl) c2)
                                (let ((fresh (make-vector 1024 #f)))
                                  (%seq-cst-fence!)
                                  (##vector-set! chunks ci fresh)
                                  (%spin-unlock! tl)
                                  fresh)))))))
           (off (fxand fd 1023))
           (slot (##vector-ref chunk off)))
      (if slot
          slot
          (let ((ns (vector '() '() '() '() #f 0 #f #f #f)))
            (%io-c-ensure-fd-state! (%ior-ptr-vec ior) fd)
            (%seq-cst-fence!)
            (##vector-set! chunk off ns)
            ns)))))

(define (%io-clear-slot-locked! ior fd)
  (let ((ci (fxarithmetic-shift-right fd 10)))
    (if (and (fx>= fd 0) (fx< ci 1024))
        (let ((chunk (%dq-slot-load-acq (%ior-fd-chunks ior) ci)))
          (if chunk
              (##vector-set! chunk (fxand fd 1023) #f))))))

;; Single source of truth for whether any direct or select waiter remains parked
;; on `slot` in direction `write?` (guards conditional C-slab has_waiter clearing).
(define (%io-slot-has-waiters? slot write?)
  (if write?
      (or (vector-ref slot 7)
          (pair? (vector-ref slot 1))
          (pair? (vector-ref slot 3)))
      (or (vector-ref slot 6)
          (vector-ref slot 8)
          (pair? (vector-ref slot 0))
          (pair? (vector-ref slot 2)))))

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
;; direct r-fast/w-fast/r-sel-fast single waiters quietly onto `ctx` (zero
;; per-event parker syscall storm) and returning count of locally queued tasks.
(define (%io-dispatch-fd-event! ior ctx fd mask)
  (let ((pvec (%ior-ptr-vec ior))
        (slk (%io-stripe-lock ior fd))
        (rf #f)
        (wf #f)
        (rsf #f)
        (woken-fk '())
        (woken-sel '()))
    (%spin-lock! slk)
    (let ((slot (%io-find-slot-locked ior fd)))
      (if slot
          (begin
            (if (not (fx= (fxand mask 1) 0))
                (let ((f0 (vector-ref slot 6))
                      (sf0 (vector-ref slot 8))
                      (rw (vector-ref slot 0))
                      (rs (vector-ref slot 2)))
                  (if f0
                      (begin
                        (vector-set! slot 6 #f)
                        (set! rf f0)))
                  (if sf0
                      (begin
                        (vector-set! slot 8 #f)
                        (set! rsf sf0)))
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
    (let ((woken 0))
      (if rf
          (begin
            (%fk-val-set! rf #t)
            (set! woken (fx+ woken (%wake-fk-quiet! ctx rf)))))
      (if wf
          (begin
            (%fk-val-set! wf #t)
            (set! woken (fx+ woken (%wake-fk-quiet! ctx wf)))))
      (if rsf (%ch-sel-wake-entry! rsf))
      (if (pair? woken-fk) (%wake-waiter-list! woken-fk #t))
      (if (pair? woken-sel) (%wake-select-list! woken-sel))
      woken)))

;; Cooperative in-band poll: runs trylock non-blocking kevent(0)/epoll_wait(0)
;; on the carrier's home shard (and optionally free sibling shards) using its
;; private scratch s32vector. Dispatches all ready events quietly and issues
;; ONE trailing wake_n call accounting for whether the carrier was already busy.
(define (%io-poll-ready! ior ctx scan-all?)
  (let* ((pvec (%ior-ptr-vec ior))
         (wid (%wctx-wid ctx))
         (buf (##vector-ref (%ior-poll-bufs ior) wid))
         (nev (%io-c-poll-nowait! pvec wid scan-all? buf)))
    (if (fx> nev 0)
        (let ((was-busy? (or (%wctx-lifo ctx) (not (%dq-empty-rlx? (%wctx-dq ctx))))))
          (let lp ((i 0) (woken 0))
            (if (fx< i nev)
                (lp (fx+ i 1)
                    (fx+ woken (%io-dispatch-fd-event!
                                ior ctx
                                (s32vector-ref buf i)
                                (s32vector-ref buf (fx+ i %IO-EVENT-BATCH)))))
                (let ((surplus (if was-busy? woken (fx- woken 1))))
                  (if (fx> surplus 0)
                      (%parker-wake-n! (%wctx-sched ctx) surplus)))))))))

;; Sharded blocking driver park called from %worker-dispatch when a carrier
;; goes idle. Claims the carrier's home shard (or any free sibling shard) and
;; blocks in kevent/epoll_wait inside ___BEGIN_BLOCKING_FFI. Returns #t if a
;; shard was acquired, #f if all shards are already owned (caller uses parker).
(define (%io-park-and-poll-driver! ior ctx sched)
  (let* ((pvec (%ior-ptr-vec ior))
         (wid (%wctx-wid ctx))
         (si (%io-c-try-acquire-driver! pvec wid)))
    (if (fx>= si 0)
        (if (or (%sched-check-quiescent-or-exit! sched) (%sched-any-work-visible? sched))
            (begin
              (%io-c-abort-driver! pvec si)
              #t)
            (let ((wait-us (%timer-earliest-wait-us sched 2000)))
              (if (fx= wait-us 0)
                  (begin
                    (%io-c-abort-driver! pvec si)
                    (%timer-poll-all-due! sched)
                    #t)
                  (let* ((buf (##vector-ref (%ior-poll-bufs ior) wid))
                         (nev (%io-c-wait-driver-ffi! (u64vector-ref pvec 0) si wait-us)))
                    (%io-c-finish-driver! pvec si buf nev)
                    (if (fx> nev 0)
                        (let lp ((i 0) (woken 0))
                          (if (fx< i nev)
                              (lp (fx+ i 1)
                                  (fx+ woken (%io-dispatch-fd-event!
                                              ior ctx
                                              (s32vector-ref buf i)
                                              (s32vector-ref buf (fx+ i %IO-EVENT-BATCH)))))
                              (if (fx> woken 1)
                                  (%parker-wake-n! sched (fx- woken 1))))))
                    (if (%sched-timer sched)
                        (%timer-poll-all-due! sched))
                    #t))))
        #f)))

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
                       (pbufs (let ((v (make-vector w #f))
                                    (blen (fxarithmetic-shift-left %IO-EVENT-BATCH 1)))
                                (let lp ((i 0))
                                  (if (fx< i w)
                                      (begin (##vector-set! v i (make-s32vector blen 0))
                                             (lp (fx+ i 1)))))
                                v))
                       (rxbufs (let ((v (make-vector w #f)))
                                 (let lp ((i 0))
                                   (if (fx< i w)
                                       (begin (##vector-set! v i (make-u8vector 4096 0))
                                              (lp (fx+ i 1)))))
                                 v))
                       (peerbufs (let ((v (make-vector w #f)))
                                   (let lp ((i 0))
                                     (if (fx< i w)
                                         (begin (##vector-set! v i (make-s32vector 6 0))
                                                (lp (fx+ i 1)))))
                                   v))
                       (pvec (%io-c-create (%sched-parker sched) w))
                       (ior (%make-io-reactor pvec (%make-fxatom 0) stripes
                                              (make-vector 1024 #f) pbufs rxbufs peerbufs)))
                  (%seq-cst-fence!)
                  (%sched-io-set! sched ior)
                  (set! res ior))))
          (%spin-unlock! lock)
          res))))

(define (%io-shutdown! sched)
  (let ((ior (%sched-io sched)))
    (if ior
        (%io-c-destroy! (%ior-ptr-vec ior)))))

;;;============================================================================

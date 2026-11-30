;;;============================================================================

;;; File: "select.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Multi-Channel Fair Select (fiber-select-ops / fiber-select)
;;;
;;; Uses fair rotating non-blocking polling first (zero allocation on fast hit),
;;; and on contention parks across all watched channels using single-lock-at-a-time
;;; Dekker registration + an atomic one-shot claim CAS (`0 -> 1`) so concurrent
;;; wakes across channels resume the fiber at most once with zero lost wakeups
;;; and exact waiter-count cleanup.

(define %SEL-EMPTY (list 'select-empty))
(define %select-rr-cursor (%make-fxatom 0))

;; Carrier-local fair rotation cursor: eliminates 12-core global atomic
;; cache-line bouncing on every fiber-select call inside run-fibers.
(define (%select-fast-start n)
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (let ((c (fxand (fx+ (%wctx-ticks ctx) 1) #x3fffffff)))
          (%wctx-ticks-set! ctx c)
          (cond
            ((fx= n 2) (fxand c 1))
            ((fx= n 4) (fxand c 3))
            (else (fxremainder c n))))
        (let ((c (fxand (%fxatom-add-acqrel! %select-rr-cursor 1) #x3fffffff)))
          (cond
            ((fx= n 2) (fxand c 1))
            ((fx= n 4) (fxand c 3))
            (else (fxremainder c n)))))))

;; Unified non-blocking receive helper for fiber-select fast-poll & slow-poll
;; supporting both bounded/unbuffered fiber-channel and fiber-unbounded-channel.
(define (%select-try-recv! ch empty)
  (if (fiber-channel? ch)
      (fiber-try-recv! ch empty)
      (fiber-unbounded-try-recv! ch empty)))

;; Dekker readiness probe after seq_cst registration on `ch`.
(define (%select-reg-ready? kind ch)
  (if (fiber-unbounded-channel? ch)
      (or (not (lf-queue-empty? (%uch-q ch)))
          (let ((s (%fxatom-load-seq (%uch-state ch))))
            (and (not (fx= (fxand s 1) 0))
                 (fx= (fxarithmetic-shift-right s 2) 0))))
      (if (%ch-closed-seq? ch)
          #t
          (let ((cap (%ch-cap ch)))
            (if (eq? kind 'recv)
                (if (fx> cap 0)
                    (fx> (fxarithmetic-shift-right (%fxatom-load-seq (%ch-tail ch)) 2)
                         (fxarithmetic-shift-right (%fxatom-load-seq (%ch-head ch)) 1))
                    (if (%wq-head-acq (%ch-send-waiters ch)) #t #f))
                (if (fx> cap 0)
                    (fx< (fx- (fxarithmetic-shift-right (%fxatom-load-seq (%ch-tail ch)) 2)
                              (fxarithmetic-shift-right (%fxatom-load-seq (%ch-head ch)) 1))
                         cap)
                    (if (%wq-head-acq (%ch-recv-waiters ch)) #t #f)))))))

;; Register `entry` = (state-atom . fk) on every unique (kind . ch) in `regs`
;; one channel lock at a time (deadlock-free) with seq_cst waiter increments
;; and waiter-bit publication.
(define (%select-register-all! regs entry)
  (let loop ((rs regs))
    (if (pair? rs)
        (let* ((reg (car rs))
               (kind (car reg))
               (ch (cdr reg)))
          (if (fiber-unbounded-channel? ch)
              (let ((lock (%uch-rx-lock ch)))
                (%spin-lock! lock)
                (%uch-sel-rx-set! ch (cons entry (%uch-sel-rx ch)))
                (%uch-set-rx-wait-bit! (%uch-state ch))
                (%spin-unlock! lock))
              (let ((lock (%ch-lock ch)))
                (%spin-lock! lock)
                (if (eq? kind 'recv)
                    (let ((rxw (%ch-rx-waiters ch)))
                      (%ch-sel-recv-waiters-set! ch (cons entry (%ch-sel-recv-waiters ch)))
                      (%fxatom-set-seq! rxw (fx+ (##vector-ref rxw 0) 1))
                      (%ch-set-rx-wait-bit! ch))
                    (let ((txw (%ch-tx-waiters ch)))
                      (%ch-sel-send-waiters-set! ch (cons entry (%ch-sel-send-waiters ch)))
                      (%fxatom-set-seq! txw (fx+ (##vector-ref txw 0) 1))
                      (%ch-set-tx-wait-bit! ch)))
                (%spin-unlock! lock)))
          (loop (cdr rs))))))

;; Remove `entry` from every channel in `regs` where it is still linked,
;; decrementing rx-waiters / tx-waiters or clearing rx_wait bit when empty.
(define (%select-unregister-all! regs entry)
  (let loop ((rs regs))
    (if (pair? rs)
        (let* ((reg (car rs))
               (kind (car reg))
               (ch (cdr reg)))
          (if (fiber-unbounded-channel? ch)
              (let ((lock (%uch-rx-lock ch)))
                (%spin-lock! lock)
                (let rm ((cur (%uch-sel-rx ch)) (prev #f))
                  (cond
                    ((null? cur) #!void)
                    ((eq? (car cur) entry)
                     (if prev
                         (set-cdr! prev (cdr cur))
                         (%uch-sel-rx-set! ch (cdr cur))))
                    (else (rm (cdr cur) cur))))
                (if (and (not (%uch-rx-head ch)) (null? (%uch-sel-rx ch)))
                    (%uch-clear-rx-wait-bit! (%uch-state ch)))
                (%spin-unlock! lock))
              (let ((lock (%ch-lock ch)))
                (%spin-lock! lock)
                (if (eq? kind 'recv)
                    (let rm ((cur (%ch-sel-recv-waiters ch)) (prev #f))
                      (cond
                        ((null? cur) #!void)
                        ((eq? (car cur) entry)
                         (if prev
                             (set-cdr! prev (cdr cur))
                             (%ch-sel-recv-waiters-set! ch (cdr cur)))
                         (let ((rxw (%ch-rx-waiters ch)))
                           (%fxatom-set-seq! rxw (fx- (##vector-ref rxw 0) 1))))
                        (else (rm (cdr cur) cur))))
                    (let rm ((cur (%ch-sel-send-waiters ch)) (prev #f))
                      (cond
                        ((null? cur) #!void)
                        ((eq? (car cur) entry)
                         (if prev
                             (set-cdr! prev (cdr cur))
                             (%ch-sel-send-waiters-set! ch (cdr cur)))
                         (let ((txw (%ch-tx-waiters ch)))
                           (%fxatom-set-seq! txw (fx- (##vector-ref txw 0) 1))))
                        (else (rm (cdr cur) cur)))))
                (%spin-unlock! lock)))
          (loop (cdr rs))))))

;; Multi-channel Dekker park continuation (4-state protocol):
;;   0 = REGISTERING  (registering across channels; wakers transition 0 -> 3 without waking fk)
;;   1 = PARKED       (all registrations complete; wakers CAS 1 -> 2 and call %wake-fk!)
;;   2 = CLAIMED      (fk woken exactly once)
;;   3 = EARLY_SIGNAL (signaled during registration; this fiber aborts & unregisters cleanly)
(define (%select-park-cont! raw-k regs entry timer-info)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (state (car entry))
         (deadline (and timer-info (car timer-info))))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (set-cdr! entry fk)
    (%select-register-all! regs entry)
    (if deadline
        (set-cdr! timer-info (%timer-schedule! (%wctx-sched ctx) deadline 'select entry)))
    (%seq-cst-fence!)
    (let rchk ((rs regs))
      (cond
        ((null? rs)
         (if (and deadline (>= (real-time) deadline))
             (begin
               (%fxatom-set-seq! state 3)
               (if (cdr timer-info)
                   (begin
                     (%timer-cancel! (cdr timer-info))
                     (set-cdr! timer-info #f)))
               (%select-unregister-all! regs entry)
               (%free-fk! ctx fk)
               (if tc (%set-tc! tc))
               (##continuation-return raw-k 'aborted))
             ;; Transition REGISTERING (0) -> PARKED (1). If a channel or timer
             ;; already set EARLY_SIGNAL (3) during registration, abort directly.
             (if (fx= (%fxatom-cas-seq! state 0 1) 0)
                 (%sched-switch-next! ctx)
                 (begin
                   (if (and timer-info (cdr timer-info))
                       (begin
                         (%timer-cancel! (cdr timer-info))
                         (set-cdr! timer-info #f)))
                   (%select-unregister-all! regs entry)
                   (%free-fk! ctx fk)
                   (if tc (%set-tc! tc))
                   (##continuation-return raw-k 'aborted)))))
        ((%select-reg-ready? (caar rs) (cdar rs))
         ;; Still in REGISTERING (0) or EARLY_SIGNAL (3) — no waker can call %wake-fk!
         (%fxatom-set-seq! state 3)
         (if (and timer-info (cdr timer-info))
             (begin
               (%timer-cancel! (cdr timer-info))
               (set-cdr! timer-info #f)))
         (%select-unregister-all! regs entry)
         (%free-fk! ctx fk)
         (if tc (%set-tc! tc))
         (##continuation-return raw-k 'aborted))
        (else
         (rchk (cdr rs)))))))

;; Fair rotating non-blocking poll across ops vector of length n (0 <= start < n).
;; Uses increment-and-wrap instead of hardware division.
;; Returns (values idx val) on hit, or (values -1 %SEL-EMPTY) if none ready.
(define (%select-try-poll! ops-vec n start)
  (let ((last (fx- n 1)))
    (let loop ((step 0) (idx start))
      (if (fx= step n)
          (values -1 %SEL-EMPTY)
          (let* ((op (vector-ref ops-vec idx))
                 (kind (car op))
                 (next-idx (if (fx= idx last) 0 (fx+ idx 1))))
            (if (eq? kind 'recv)
                (let* ((ch (cdr op))
                       (v (%select-try-recv! ch %SEL-EMPTY)))
                  (if (not (eq? v %SEL-EMPTY))
                      (values idx v)
                      (loop (fx+ step 1) next-idx)))
                (let* ((ch (cadr op))
                       (val (caddr op)))
                  (if (fiber-try-send! ch val)
                      (values idx #t)
                      (loop (fx+ step 1) next-idx)))))))))

;; Build deduplicated (kind . ch) registration list lazily (only when parking).
(define (%select-build-regs ops-vec n)
  (let loop ((i 0) (regs '()))
    (if (fx= i n)
        regs
        (let* ((op (vector-ref ops-vec i))
               (kind (car op))
               (ch (if (eq? kind 'recv) (cdr op) (cadr op))))
          (let dup ((rs regs))
            (cond
              ((null? rs) (loop (fx+ i 1) (cons (cons kind ch) regs)))
              ((and (eq? (caar rs) kind) (eq? (cdar rs) ch)) (loop (fx+ i 1) regs))
              (else (dup (cdr rs)))))))))

;; Procedural multi-channel select:
;;   ops: list of `(cons 'recv ch)` or `(list 'send ch val)`
;;   default-thunk (optional): invoked when no op is immediately ready
;;   timeout-secs (optional): non-negative real timeout in seconds
;;   timeout-thunk (optional): invoked when timeout expires (defaults to (values -2 #f))
;; Returns `(values idx val)` for the winning op (or default/timeout thunk result).
(define (fiber-select-ops ops
                          #!optional
                          (default-thunk #f)
                          (timeout-secs #f)
                          (timeout-thunk #f))
  (if (and default-thunk (not (procedure? default-thunk)))
      (error "fiber-select-ops: default-thunk must be a procedure or #f" default-thunk))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-select-ops: timeout-secs must be a non-negative real or #f" timeout-secs))
  (if (and timeout-thunk (not (procedure? timeout-thunk)))
      (error "fiber-select-ops: timeout-thunk must be a procedure or #f" timeout-thunk))
  (if (and default-thunk timeout-secs)
      (error "fiber-select-ops: cannot specify both default and timeout"))
  (if (null? ops)
      (cond
        (default-thunk (default-thunk))
        (timeout-secs
         (fiber-sleep! timeout-secs)
         (if timeout-thunk (timeout-thunk) (values -2 #f)))
        (else
         (error "fiber-select-ops: empty ops list without default or timeout")))
      ;; Validate ops and build compact vector (regs built lazily only on park)
      (let* ((n (length ops))
             (ops-vec (make-vector n #f)))
        (let vloop ((xs ops) (i 0))
          (if (pair? xs)
              (let ((op (car xs)))
                (if (not (pair? op))
                    (error "fiber-select-ops: invalid op descriptor" op))
                (let ((kind (car op)))
                  (cond
                    ((eq? kind 'recv)
                     (let ((ch (cdr op)))
                       (if (and (not (fiber-channel? ch))
                                (not (fiber-unbounded-channel? ch)))
                           (error "fiber-select-ops: recv op expected fiber-channel or fiber-unbounded-channel" ch))
                       (vector-set! ops-vec i op)))
                    ((eq? kind 'send)
                     (if (not (and (pair? (cdr op)) (pair? (cddr op)) (null? (cdddr op))))
                         (error "fiber-select-ops: send op must be (list 'send ch val)" op))
                     (let ((ch (cadr op)))
                       (if (not (fiber-channel? ch))
                           (error "fiber-select-ops: send op expected fiber-channel" ch))
                       (vector-set! ops-vec i op)))
                    (else
                     (error "fiber-select-ops: unknown op kind (expected 'recv or 'send)" kind))))
                (vloop (cdr xs) (fx+ i 1)))))
        (let ((start (%select-fast-start n)))
          ;; Fast path: single non-blocking poll pass (zero regs/timer/park allocation)
          (call-with-values
           (lambda () (%select-try-poll! ops-vec n start))
           (lambda (idx val)
             (if (fx>= idx 0)
                 (values idx val)
                 (cond
                   (default-thunk
                    (default-thunk))
                   ((and timeout-secs (<= timeout-secs 0))
                    (if timeout-thunk (timeout-thunk) (values -2 #f)))
                   (else
                    ;; Blocking path: lazily build deduplicated regs and park across channels
                    (let ((regs (%select-build-regs ops-vec n))
                          (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
                      (let ploop ((round 1) (aborts 0))
                        (let ((rstart (fxremainder (fx+ start round) n)))
                          (if (%worker-ctx? (%carrier-wctx))
                              (let* ((entry (cons (%make-fxatom 0) #f))
                                     (timer-info (if deadline (cons deadline #f) #f))
                                     (res (##continuation-capture %select-park-cont! regs entry timer-info)))
                                (if (and timer-info (cdr timer-info))
                                    (begin
                                      (%timer-cancel! (cdr timer-info))
                                      (set-cdr! timer-info #f)))
                                (if (not (eq? res 'aborted))
                                    (%select-unregister-all! regs entry))
                                (call-with-values
                                 (lambda () (%select-try-poll! ops-vec n rstart))
                                 (lambda (idx2 val2)
                                   (cond
                                     ((fx>= idx2 0) (values idx2 val2))
                                     ((and deadline (>= (real-time) deadline))
                                      (if timeout-thunk (timeout-thunk) (values -2 #f)))
                                     (else
                                      (let ((next-aborts (if (eq? res 'aborted) (fx+ aborts 1) 0)))
                                        (if (fx>= next-aborts 4)
                                            (begin
                                              (fiber-yield)
                                              (ploop (fx+ round 1) 0))
                                            (ploop (fx+ round 1) next-aborts))))))))
                              (begin
                                (thread-yield!)
                                (call-with-values
                                 (lambda () (%select-try-poll! ops-vec n rstart))
                                 (lambda (idx2 val2)
                                   (cond
                                     ((fx>= idx2 0) (values idx2 val2))
                                     ((and deadline (>= (real-time) deadline))
                                      (if timeout-thunk (timeout-thunk) (values -2 #f)))
                                     (else
                                      (ploop (fx+ round 1) 0)))))))))))))))))))

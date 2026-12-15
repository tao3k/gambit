;;;============================================================================

;;; File: "once.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Poison-Free Waiter-Bit Single-Initialization Cell (fiber-once)

;;;----------------------------------------------------------------------------
;;; Poison-Free Waiter-Bit Single-Initialization Cell (fiber-once)
;;;
;;; Single-word 4-state encoding in `state` (128B-padded atomic fixnum):
;;;   0 = UNINIT, 1 = RUNNING (no waiters), 2 = DONE, 3 = RUNNING_WAITERS
;;; Uncontended commit CAS(1 -> 2) and poison-free rollback CAS(1 -> 0) bypass
;;; `once.lock` completely; contended transitions from state 3 store the target
;;; state and wake all parked waiters under `once.lock`.

(define-type fiber-once
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000F
  constructor: %make-fiber-once
  predicate: fiber-once?
  (state   %fonce-state)
  (val     %fonce-val     %fonce-val-set!)
  (lock    %fonce-lock)
  (wait-q  %fonce-wait-q)
  (timed-q %fonce-timed-q %fonce-timed-q-set!))

(define (make-fiber-once)
  (%make-fiber-once
   (%make-padded-fxatom 0)
   #f
   (%make-fxatom 0)
   (%make-wait-q #f #f)
   '()))

(define (fiber-once-done? once)
  (if (not (fiber-once? once))
      (error "fiber-once-done?: expected fiber-once" once))
  (fx= (%fxatom-load-acq (%fonce-state once)) 2))

(define (fiber-once-try-get once #!optional (default #f))
  (if (not (fiber-once? once))
      (error "fiber-once-try-get: expected fiber-once" once))
  (if (fx= (%fxatom-load-acq (%fonce-state once)) 2)
      (%fonce-val once)
      default))

;; Uncontended release CAS(1 -> 2): returns #t when zero waiters were parked.
(define (%fonce-commit-fast-c! once)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___RESULT = (___atomic_word_cas(___p, ___FIX(1), ___FIX(2), 2) == ___FIX(1))
                 ? ___TRU : ___FAL;"
    once)
   (fx= (%fxatom-cas-seq! (%fonce-state once) 1 2) 1)))

;; Uncontended release CAS(1 -> 0): returns #t when zero waiters were parked.
(define (%fonce-rollback-fast-c! once)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___RESULT = (___atomic_word_cas(___p, ___FIX(1), ___FIX(0), 2) == ___FIX(1))
                 ? ___TRU : ___FAL;"
    once)
   (fx= (%fxatom-cas-seq! (%fonce-state once) 1 0) 1)))

(define (%once-finish-contended! once new-state wake-val)
  (let ((state (%fonce-state once))
        (lock (%fonce-lock once))
        (wq (%fonce-wait-q once))
        (woken '())
        (twoken '()))
    (%spin-lock! lock)
    (%fxatom-set-seq! state new-state)
    (let drain ()
      (if (not (%wq-empty? wq))
          (begin
            (set! woken (cons (%wq-pop! wq) woken))
            (drain))))
    (set! twoken (%fonce-timed-q once))
    (if (pair? twoken)
        (%fonce-timed-q-set! once '()))
    (%spin-unlock! lock)
    (let wake ((ws woken))
      (if (pair? ws)
          (let ((fk (car ws)))
            (%fk-val-set! fk wake-val)
            (%wake-fk! fk)
            (wake (cdr ws)))))
    (let twake ((ts twoken))
      (if (pair? ts)
          (let ((c (%timed-entry-claim! (car ts))))
            (if (%fiber-k? c)
                (begin
                  (%fk-val-set! c 'retry)
                  (%wake-fk! c)))
            (twake (cdr ts)))))))

(define (%once-unlink-timed! once entry)
  (let ((lock (%fonce-lock once)))
    (%spin-lock! lock)
    (let lp ((cur (%fonce-timed-q once)) (prev #f))
      (cond
        ((null? cur) #!void)
        ((eq? (car cur) entry)
         (if prev
             (set-cdr! prev (cdr cur))
             (%fonce-timed-q-set! once (cdr cur))))
        (else (lp (cdr cur) cur))))
    (%spin-unlock! lock)))

(define (%once-park-timeout-on-sched! ctx raw-k args)
  (let* ((once (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (state (%fonce-state once))
         (lock (%fonce-lock once))
         (park? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (cond
          ((fx= s 1)
           (if (fx= (%fxatom-cas-seq! state 1 3) 1)
               (set! park? #t)
               (loop)))
          ((fx= s 3)
           (set! park? #t))
          (else #!void))))
    (if park?
        (%fonce-timed-q-set! once (cons entry (%fonce-timed-q once))))
    (%spin-unlock! lock)
    (if (not park?)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k 'retry))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (not (fx= prev 3))
                      (%once-unlink-timed! once entry))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (if (fx= prev 3) 'retry 'timeout)))))))))

(define (%once-park-timeout-cont! raw-k once info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %once-park-timeout-on-sched! ctx raw-k (cons once info))))

(define (%once-park-on-sched! ctx raw-k once)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (state (%fonce-state once))
         (lock (%fonce-lock once))
         (wq (%fonce-wait-q once))
         (park? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (cond
          ((fx= s 1)
           (if (fx= (%fxatom-cas-seq! state 1 3) 1)
               (set! park? #t)
               (loop)))
          ((fx= s 3)
           (set! park? #t))
          (else #!void))))
    (if park?
        (begin
          (%wq-push! wq fk)
          (%spin-unlock! lock)
          (%sched-switch-next! ctx))
        (begin
          (%spin-unlock! lock)
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k 'retry)))))

(define (%once-park-cont! raw-k once)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %once-park-on-sched! ctx raw-k once)))

(define (fiber-once-call! once thunk)
  (if (not (fiber-once? once))
      (error "fiber-once-call!: expected fiber-once" once))
  (if (not (procedure? thunk))
      (error "fiber-once-call!: expected procedure" thunk))
  (let ((state (%fonce-state once)))
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (cond
          ((fx= s 2)
           (%fonce-val once))
          ((fx= s 0)
           (if (fx= (%fxatom-cas-acq! state 0 1) 0)
               (let ((committed? #f)
                     (res #f))
                 (with-finally
                  (lambda ()
                    (set! res (thunk))
                    (%fonce-val-set! once res)
                    (set! committed? #t)
                    (if (not (%fonce-commit-fast-c! once))
                        (%once-finish-contended! once 2 #t))
                    res)
                  (lambda ()
                    (if (not committed?)
                        (if (not (%fonce-rollback-fast-c! once))
                            (%once-finish-contended! once 0 #f))))))
               (loop)))
          (else
           (if (%worker-ctx? (%carrier-wctx))
               (##continuation-capture %once-park-cont! once)
               (thread-yield!))
           (loop)))))))

;; Timed poison-free single initialization: returns the committed value
;; immediately if DONE, runs `thunk` directly if UNINIT, or waits up to
;; `timeout-secs` for an in-progress initializer (sharing a single monotonic
;; deadline across rollback retries) before returning `timeout-val`.
(define (fiber-once-call-timeout! once thunk timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-once? once))
      (error "fiber-once-call-timeout!: expected fiber-once" once))
  (if (not (procedure? thunk))
      (error "fiber-once-call-timeout!: expected procedure" thunk))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-once-call-timeout!: expected non-negative real timeout" timeout-secs))
  (let ((state (%fonce-state once))
        (deadline #f))
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (cond
          ((fx= s 2)
           (%fonce-val once))
          ((fx= s 0)
           (if (fx= (%fxatom-cas-acq! state 0 1) 0)
               (let ((committed? #f)
                     (res #f))
                 (with-finally
                  (lambda ()
                    (set! res (thunk))
                    (%fonce-val-set! once res)
                    (set! committed? #t)
                    (if (not (%fonce-commit-fast-c! once))
                        (%once-finish-contended! once 2 #t))
                    res)
                  (lambda ()
                    (if (not committed?)
                        (if (not (%fonce-rollback-fast-c! once))
                            (%once-finish-contended! once 0 #f))))))
               (loop)))
          ((= timeout-secs 0)
           timeout-val)
          (else
           (if (not deadline)
               (set! deadline (+ (real-time) timeout-secs)))
           (if (<= (- deadline (real-time)) 0.0)
               timeout-val
               (if (%worker-ctx? (%carrier-wctx))
                   (let* ((entry (vector (%make-fxatom 0) #f 'timeout))
                          (tbox (cons #f #f))
                          (info (vector entry deadline tbox))
                          (res (##continuation-capture %once-park-timeout-cont! once info)))
                     (if (car tbox)
                         (begin
                           (%timer-cancel! (car tbox))
                           (set-car! tbox #f)))
                     (if (eq? res 'timeout)
                         (begin
                           (%once-unlink-timed! once entry)
                           timeout-val)
                         (loop)))
                   (begin
                     (thread-yield!)
                     (loop))))))))))

;;;============================================================================

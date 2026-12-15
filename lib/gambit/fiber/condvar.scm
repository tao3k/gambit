;;;============================================================================

;;; File: "condvar.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Fiber Condition Variable (5-State Unlock-Before-Park + Timeout)

;;;----------------------------------------------------------------------------
;;; Fiber Condition Variable (5-State Unlock-Before-Park + Optional Timeout)
;;;
;;; Entry layout: (state-fxatom . fk)
;;;   0 = REGISTERING   (enqueued on cv before mutex unlock)
;;;   1 = PARKED        (fiber parked; signal or timeout wins CAS 1 -> 2)
;;;   2 = CLAIMED       (fk woken at most once; fk.val = #t signal, #f timeout)
;;;   3 = EARLY_SIGNAL  (signaled before park completed -> return #t)
;;;   4 = EARLY_TIMEOUT (timed out before park completed -> return #f)

(define-type fiber-condvar
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000D
  constructor: %make-fiber-condvar
  predicate: fiber-condvar?
  (lock %fcv-lock)
  (head %fcv-head %fcv-head-set!)
  (tail %fcv-tail %fcv-tail-set!))

(define (make-fiber-condvar)
  (%make-fiber-condvar (%make-fxatom 0) #f #f))

(define (%cv-enqueue! cv entry)
  (let ((lock (%fcv-lock cv))
        (cell (cons entry #f)))
    (%spin-lock! lock)
    (let ((t (%fcv-tail cv)))
      (if t
          (set-cdr! t cell)
          (%fcv-head-set! cv cell))
      (%fcv-tail-set! cv cell))
    (%spin-unlock! lock)))

(define (%cv-unlink! cv entry)
  (let ((lock (%fcv-lock cv)))
    (%spin-lock! lock)
    (let lp ((cur (%fcv-head cv)) (prev #f))
      (cond
        ((not cur) #!void)
        ((eq? (car cur) entry)
         (let ((nxt (cdr cur)))
           (if prev
               (set-cdr! prev nxt)
               (%fcv-head-set! cv nxt))
           (if (not nxt)
               (%fcv-tail-set! cv prev))))
        (else (lp (cdr cur) cur))))
    (%spin-unlock! lock)))

(define (%cv-signal-entry! entry)
  (let ((state (car entry)))
    (let loop ()
      (let ((s (%fxatom-load-seq state)))
        (cond
          ((fx= s 1)
           (if (fx= (%fxatom-cas-seq! state 1 2) 1)
               (let ((fk (cdr entry)))
                 (%fk-val-set! fk #t)
                 (%wake-fk! fk)
                 #t)
               (loop)))
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! state 0 3) 0)
               #t
               (loop)))
          (else #f))))))

(define (%cv-timeout-entry! entry)
  (let ((state (car entry)))
    (let loop ()
      (let ((s (%fxatom-load-seq state)))
        (cond
          ((fx= s 1)
           (if (fx= (%fxatom-cas-seq! state 1 2) 1)
               (let ((fk (cdr entry)))
                 (%fk-val-set! fk #f)
                 (%wake-fk! fk)
                 #t)
               (loop)))
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! state 0 4) 0)
               #t
               (loop)))
          (else #f))))))

(define (%cv-wait-park-on-sched! ctx raw-k args)
  (let* ((cv (vector-ref args 0))
         (mtx (vector-ref args 1))
         (info (vector-ref args 2))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (car info))
         (timer-info (cdr info))
         (state (car entry))
         (deadline (and timer-info (car timer-info))))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (set-cdr! entry fk)
    ;; Enqueue entry (state=0) BEFORE unlocking mutex so no signal can be lost.
    (%cv-enqueue! cv entry)
    (%fmtx-unlock-fast! mtx)
    (if deadline
        (set-cdr! timer-info (%timer-schedule! (%wctx-sched ctx) deadline 'cv-timeout entry)))
    (let ((prev (%fxatom-cas-seq! state 0 1)))
      (if (fx= prev 0)
          (%sched-switch-next! ctx)
          (begin
            (if (and timer-info (cdr timer-info))
                (begin
                  (%timer-cancel! (cdr timer-info))
                  (set-cdr! timer-info #f)))
            (%cv-unlink! cv entry)
            (%free-fk! ctx fk)
            (if tc (%set-tc! tc))
            (%return-oneshot! raw-k (fx= prev 3)))))))

(define (%cv-wait-park-cont! raw-k cv mtx info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %cv-wait-park-on-sched! ctx raw-k (vector cv mtx info))))

;; Atomically release `mtx`, park on `cv` until signaled/broadcast (or optional
;; relative `timeout-secs` expires), and re-acquire `mtx` before returning.
;; Returns #t if woken by signal/broadcast, #f if timed out.
(define (fiber-condvar-wait! cv mtx #!optional (timeout-secs #f))
  (if (not (fiber-condvar? cv))
      (error "fiber-condvar-wait!: expected fiber-condvar" cv))
  (if (not (fiber-mutex? mtx))
      (error "fiber-condvar-wait!: expected fiber-mutex" mtx))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-condvar-wait!: expected non-negative real timeout or #f" timeout-secs))
  (if (fx= (%fxatom-load-acq (%fmtx-locked mtx)) 0)
      (error "fiber-condvar-wait!: mutex not locked" mtx))
  (cond
    ((and timeout-secs (= timeout-secs 0))
     (fiber-mutex-unlock! mtx)
     (if (%worker-ctx? (%carrier-wctx)) (fiber-yield) (thread-yield!))
     (fiber-mutex-lock! mtx)
     #f)
    ((%worker-ctx? (%carrier-wctx))
     (let* ((entry (cons (%make-fxatom 0) #f))
            (timer-info (if timeout-secs (cons (+ (real-time) timeout-secs) #f) #f))
            (info (cons entry timer-info))
            (signaled? (##continuation-capture %cv-wait-park-cont! cv mtx info)))
       (if (and timer-info (cdr timer-info))
           (begin
             (%timer-cancel! (cdr timer-info))
             (set-cdr! timer-info #f)))
       (if (not signaled?)
           (%cv-unlink! cv entry))
       (%fmtx-lock-fast! mtx)
       signaled?))
    (else
     (let* ((state (%make-fxatom 0))
            (entry (cons state #f))
            (deadline (if timeout-secs (+ (real-time) timeout-secs) #f)))
       (%cv-enqueue! cv entry)
       (fiber-mutex-unlock! mtx)
       (let spin ()
         (let ((s (%fxatom-load-acq state)))
           (cond
             ((fx= s 3)
              (fiber-mutex-lock! mtx)
              #t)
             ((and deadline (>= (real-time) deadline))
              (let ((prev (%fxatom-cas-seq! state 0 4)))
                (%cv-unlink! cv entry)
                (fiber-mutex-lock! mtx)
                (fx= prev 3)))
             (else
              (thread-yield!)
              (spin)))))))))

(define (fiber-condvar-signal! cv)
  (if (not (fiber-condvar? cv))
      (error "fiber-condvar-signal!: expected fiber-condvar" cv))
  (let ((lock (%fcv-lock cv)))
    (let loop ()
      (let ((entry #f))
        (%spin-lock! lock)
        (let ((h (%fcv-head cv)))
          (if h
              (let ((nxt (cdr h)))
                (set! entry (car h))
                (%fcv-head-set! cv nxt)
                (if (not nxt) (%fcv-tail-set! cv #f)))))
        (%spin-unlock! lock)
        (if entry
            (if (not (%cv-signal-entry! entry))
                (loop))))))
  #!void)

(define (fiber-condvar-broadcast! cv)
  (if (not (fiber-condvar? cv))
      (error "fiber-condvar-broadcast!: expected fiber-condvar" cv))
  (let ((lock (%fcv-lock cv))
        (all #f))
    (%spin-lock! lock)
    (set! all (%fcv-head cv))
    (%fcv-head-set! cv #f)
    (%fcv-tail-set! cv #f)
    (%spin-unlock! lock)
    (let wake ((cur all))
      (if cur
          (begin
            (%cv-signal-entry! (car cur))
            (wake (cdr cur))))))
  #!void)

;;;============================================================================

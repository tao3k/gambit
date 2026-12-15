;;;============================================================================

;;; File: "pool.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Structured Bounded Fiber Worker Pool (fiber-pool)

;;;----------------------------------------------------------------------------
;;; Structured Bounded Fiber Worker Pool (fiber-pool)
;;;
;;; Fixed-size worker pool with bounded queue backpressure, per-job fiber-task
;;; handles (directly awaitable with fiber-await / fiber-select), exception
;;; isolation (faulting jobs reject their task without killing the worker),
;;; and complete drain on fiber-pool-close! / with-fiber-pool.

(define %FPOOL-ERR-TAG (list 'fpool-err))
(define (%fpool-err-wrap e) (cons %FPOOL-ERR-TAG e))

(define-type fiber-pool
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000019
  constructor: %make-fiber-pool
  predicate: fiber-pool?
  (workers    %fpool-workers)     ;; fixnum >= 1
  (qch        %fpool-qch)         ;; bounded fiber-channel of (thunk . task)
  (state      %fpool-state)       ;; 128B-padded fxatom: (pending << 1) | closed
  (done-latch %fpool-done-latch)) ;; fiber-latch counting active workers

;; Lock-free LSE fetch_add (+2) admission with closed-bit rollback:
;; returns #t iff admitted (caller MUST call %fpool-release-pending!), #f if closed.
(define (%fpool-admit-c! pool)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[3], ___tVECTOR));
     if ((___INT(___atomic_word_load(___p, 0)) & 1) != 0) {
       ___RESULT = ___FAL;
     } else {
       ___WORD ___old = ___INT(___atomic_uword_fetch_add(___p, ___CAST(___WORD, ___FIX(2)), 4));
       if ((___old & 1) == 0) {
         ___RESULT = ___TRU;
       } else {
         ___atomic_uword_fetch_sub(___p, ___CAST(___WORD, ___FIX(2)), 4);
         ___RESULT = ___FAL;
       }
     }"
    pool)
   (let ((st (%fpool-state pool)))
     (let lp ()
       (let ((s (%fxatom-load-acq st)))
         (if (not (fx= (fxand s 1) 0))
             #f
             (if (fx= (%fxatom-cas-seq! st s (fx+ s 2)) s)
                 #t
                 (lp))))))))

(define (%fpool-release-pending! pool)
  (%fxatom-sub-acqrel! (%fpool-state pool) 2)
  #!void)

;; Atomically sets the closed bit (bit 0) on `pool.state`, returning #t only
;; to the single caller that transitions closed 0 -> 1.
(define (%fpool-close-cas-c! pool)
  (let ((st (%fpool-state pool)))
    (let lp ()
      (let ((s (%fxatom-load-acq st)))
        (if (not (fx= (fxand s 1) 0))
            #f
            (if (fx= (%fxatom-cas-seq! st s (fxior s 1)) s)
                #t
                (lp)))))))

(define (make-fiber-pool workers #!optional (queue-cap 64))
  (if (or (not (fixnum? workers)) (fx< workers 1))
      (error "make-fiber-pool: expected positive fixnum worker count" workers))
  (if (or (not (fixnum? queue-cap)) (fx< queue-cap 1))
      (error "make-fiber-pool: expected positive fixnum queue capacity" queue-cap))
  (%current-wctx)
  (let* ((qch (make-fiber-channel queue-cap))
         (state (%make-padded-fxatom 0))
         (latch (make-fiber-latch workers))
         (pool (%make-fiber-pool workers qch state latch)))
    (let spawn-loop ((i 0))
      (if (fx< i workers)
          (begin
            (fiber-spawn
             (lambda ()
               (with-finally
                (lambda ()
                  (let wloop ()
                    (let ((job (fiber-recv! qch)))
                      (if (not (eof-object? job))
                          (let* ((thunk (car job))
                                 (task (cdr job))
                                 (res (with-exception-catcher %fpool-err-wrap thunk)))
                            (if (and (pair? res) (eq? (car res) %FPOOL-ERR-TAG))
                                (%ftask-complete! task 4 (cdr res))
                                (%ftask-complete! task 3 res))
                            (wloop))))))
                (lambda ()
                  (fiber-latch-count-down! latch 1)))))
            (spawn-loop (fx+ i 1)))))
    pool))

(define %FPOOL-TIMEOUT (list 'fpool-timeout))

(define (fiber-pool-closed? pool)
  (if (not (fiber-pool? pool))
      (error "fiber-pool-closed?: expected fiber-pool" pool))
  (not (fx= (fxand (%fxatom-load-acq (%fpool-state pool)) 1) 0)))

(define (fiber-pool-submit! pool thunk)
  (if (not (fiber-pool? pool))
      (error "fiber-pool-submit!: expected fiber-pool" pool))
  (if (not (procedure? thunk))
      (error "fiber-pool-submit!: expected procedure" thunk))
  (if (not (%fpool-admit-c! pool))
      (error "fiber-pool-submit!: pool closed" pool))
  (let* ((task (%new-fiber-task))
         (job (cons thunk task))
         (qch (%fpool-qch pool)))
    ;; Fast non-blocking path: zero with-finally, zero closures!
    (if (fiber-try-send! qch job)
        (begin
          (%fpool-release-pending! pool)
          task)
        (begin
          (%with-finally-1
           (lambda () (fiber-send! qch job))
           %fpool-release-pending!
           pool)
          task))))

;; Non-blocking worker pool submission: returns a fiber-task if queue capacity
;; was available, returns `full-val` (default #f) when the queue is full, or
;; raises if the pool is already closed.
(define (fiber-pool-try-submit! pool thunk #!optional (full-val #f))
  (if (not (fiber-pool? pool))
      (error "fiber-pool-try-submit!: expected fiber-pool" pool))
  (if (not (procedure? thunk))
      (error "fiber-pool-try-submit!: expected procedure" thunk))
  (if (not (%fpool-admit-c! pool))
      (error "fiber-pool-try-submit!: pool closed" pool))
  (let* ((task (%new-fiber-task))
         (sent? (fiber-try-send! (%fpool-qch pool) (cons thunk task))))
    (%fpool-release-pending! pool)
    (if sent? task full-val)))

;; Timed worker pool submission: waits up to `timeout-secs` for queue capacity
;; via `fiber-send-timeout!`, returning a fiber-task on admission, `timeout-val`
;; (default #f) on expiration, or raising if the pool is closed. Guarantees
;; `pending` is decremented via `%with-finally-1` so `fiber-pool-close!` never blocks.
(define (fiber-pool-submit-timeout! pool thunk timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-pool? pool))
      (error "fiber-pool-submit-timeout!: expected fiber-pool" pool))
  (if (not (procedure? thunk))
      (error "fiber-pool-submit-timeout!: expected procedure" thunk))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-pool-submit-timeout!: expected non-negative real timeout" timeout-secs))
  (if (not (%fpool-admit-c! pool))
      (error "fiber-pool-submit-timeout!: pool closed" pool))
  (let* ((task (%new-fiber-task))
         (job (cons thunk task))
         (qch (%fpool-qch pool)))
    (if (fiber-try-send! qch job)
        (begin
          (%fpool-release-pending! pool)
          task)
        (let ((res (%with-finally-1
                    (lambda ()
                      (fiber-send-timeout! qch job timeout-secs %FPOOL-TIMEOUT))
                    %fpool-release-pending!
                    pool)))
          (if (eq? res %FPOOL-TIMEOUT)
              timeout-val
              task)))))

;; Batched worker pool submission: accepts a proper list or vector of thunks,
;; admits the entire batch under a single lock-free pending guard, and pushes
;; all jobs via `fiber-send-batch!`. Returns a list or vector of `fiber-task`
;; handles matching the input container type and order.
(define (fiber-pool-submit-batch! pool thunks)
  (if (not (fiber-pool? pool))
      (error "fiber-pool-submit-batch!: expected fiber-pool" pool))
  (let* ((is-vec? (vector? thunks))
         (count
          (if is-vec?
              (let ((n (vector-length thunks)))
                (let chk ((i 0))
                  (if (fx< i n)
                      (if (procedure? (vector-ref thunks i))
                          (chk (fx+ i 1))
                          (error "fiber-pool-submit-batch!: expected vector of procedures" thunks))
                      n)))
              (let chk ((xs thunks) (n 0))
                (cond
                  ((null? xs) n)
                  ((and (pair? xs) (procedure? (car xs)))
                   (chk (cdr xs) (fx+ n 1)))
                  (else
                   (error "fiber-pool-submit-batch!: expected proper list or vector of procedures" thunks)))))))
    (if (fx= count 0)
        (begin
          (if (not (fx= (fxand (%fxatom-load-acq (%fpool-state pool)) 1) 0))
              (error "fiber-pool-submit-batch!: pool closed" pool))
          (if is-vec? '#() '()))
        (begin
          (if (not (%fpool-admit-c! pool))
              (error "fiber-pool-submit-batch!: pool closed" pool))
          (let ((jobs (make-vector count #f))
                (tasks (make-vector count #f)))
            (if is-vec?
                (let fill ((i 0))
                  (if (fx< i count)
                      (let ((t (%new-fiber-task)))
                        (vector-set! tasks i t)
                        (vector-set! jobs i (cons (vector-ref thunks i) t))
                        (fill (fx+ i 1)))))
                (let fill ((xs thunks) (i 0))
                  (if (pair? xs)
                      (let ((t (%new-fiber-task)))
                        (vector-set! tasks i t)
                        (vector-set! jobs i (cons (car xs) t))
                        (fill (cdr xs) (fx+ i 1))))))
            (%with-finally-1
             (lambda ()
               (fiber-send-batch! (%fpool-qch pool) jobs 0 count))
             %fpool-release-pending!
             pool)
            (if is-vec?
                tasks
                (let to-list ((i (fx- count 1)) (acc '()))
                  (if (fx< i 0)
                      acc
                      (to-list (fx- i 1) (cons (vector-ref tasks i) acc))))))))))

(define (fiber-pool-close! pool)
  (if (not (fiber-pool? pool))
      (error "fiber-pool-close!: expected fiber-pool" pool))
  (if (%fpool-close-cas-c! pool)
      (let ((st (%fpool-state pool)))
        (let wait-pending ()
          (if (fx> (fxarithmetic-shift-right (%fxatom-load-acq st) 1) 0)
              (begin
                (fiber-yield)
                (wait-pending))))
        (fiber-channel-close! (%fpool-qch pool))))
  (fiber-latch-wait! (%fpool-done-latch pool))
  #!void)

(define (with-fiber-pool workers proc #!optional (queue-cap 64))
  (if (not (procedure? proc))
      (error "with-fiber-pool: expected procedure" proc))
  (let ((pool (make-fiber-pool workers queue-cap)))
    (with-finally
     (lambda () (proc pool))
     (lambda () (fiber-pool-close! pool)))))
;;;============================================================================

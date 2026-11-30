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

(define-type fiber-pool
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000019
  constructor: %make-fiber-pool
  predicate: fiber-pool?
  (workers    %fpool-workers)     ;; fixnum >= 1
  (qch        %fpool-qch)         ;; bounded fiber-channel of (thunk . task)
  (lock       %fpool-lock)        ;; fxatom spinlock guarding closed/pending
  (closed     %fpool-closed)      ;; fxatom: 0=open, 1=closed
  (pending    %fpool-pending)     ;; fxatom: in-flight submitters
  (done-latch %fpool-done-latch)) ;; fiber-latch counting active workers

(define (make-fiber-pool workers #!optional (queue-cap 64))
  (if (or (not (fixnum? workers)) (fx< workers 1))
      (error "make-fiber-pool: expected positive fixnum worker count" workers))
  (if (or (not (fixnum? queue-cap)) (fx< queue-cap 1))
      (error "make-fiber-pool: expected positive fixnum queue capacity" queue-cap))
  (%current-wctx)
  (let* ((qch (make-fiber-channel queue-cap))
         (lock (%make-fxatom 0))
         (closed (%make-fxatom 0))
         (pending (%make-fxatom 0))
         (latch (make-fiber-latch workers))
         (pool (%make-fiber-pool workers qch lock closed pending latch)))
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
                          (let ((thunk (car job))
                                (task (cdr job))
                                (ok? #f)
                                (out #f))
                            (with-exception-catcher
                             (lambda (e)
                               (%ftask-complete! task 2 e))
                             (lambda ()
                               (set! out (thunk))
                               (set! ok? #t)))
                            (if ok?
                                (%ftask-complete! task 1 out))
                            (wloop))))))
                (lambda ()
                  (fiber-latch-count-down! latch 1)))))
            (spawn-loop (fx+ i 1)))))
    pool))

(define %FPOOL-TIMEOUT (list 'fpool-timeout))

(define (fiber-pool-closed? pool)
  (if (not (fiber-pool? pool))
      (error "fiber-pool-closed?: expected fiber-pool" pool))
  (not (fx= (%fxatom-load-acq (%fpool-closed pool)) 0)))

(define (fiber-pool-submit! pool thunk)
  (if (not (fiber-pool? pool))
      (error "fiber-pool-submit!: expected fiber-pool" pool))
  (if (not (procedure? thunk))
      (error "fiber-pool-submit!: expected procedure" thunk))
  (let ((lock (%fpool-lock pool))
        (closed (%fpool-closed pool))
        (pending (%fpool-pending pool))
        (open? #f))
    (%spin-lock! lock)
    (if (fx= (%fxatom-load-rlx closed) 0)
        (begin
          (%fxatom-add-acqrel! pending 1)
          (set! open? #t)))
    (%spin-unlock! lock)
    (if (not open?)
        (error "fiber-pool-submit!: pool closed" pool))
    (let ((task (%new-fiber-task)))
      (with-finally
       (lambda ()
         (fiber-send! (%fpool-qch pool) (cons thunk task)))
       (lambda ()
         (%fxatom-sub-acqrel! pending 1)))
      task)))

;; Non-blocking worker pool submission: returns a fiber-task if queue capacity
;; was available, returns `full-val` (default #f) when the queue is full, or
;; raises if the pool is already closed.
(define (fiber-pool-try-submit! pool thunk #!optional (full-val #f))
  (if (not (fiber-pool? pool))
      (error "fiber-pool-try-submit!: expected fiber-pool" pool))
  (if (not (procedure? thunk))
      (error "fiber-pool-try-submit!: expected procedure" thunk))
  (let ((lock (%fpool-lock pool))
        (closed (%fpool-closed pool))
        (pending (%fpool-pending pool))
        (open? #f))
    (%spin-lock! lock)
    (if (fx= (%fxatom-load-rlx closed) 0)
        (begin
          (%fxatom-add-acqrel! pending 1)
          (set! open? #t)))
    (%spin-unlock! lock)
    (if (not open?)
        (error "fiber-pool-try-submit!: pool closed" pool))
    (let* ((task (%new-fiber-task))
           (sent? (with-finally
                   (lambda ()
                     (fiber-try-send! (%fpool-qch pool) (cons thunk task)))
                   (lambda ()
                     (%fxatom-sub-acqrel! pending 1)))))
      (if sent? task full-val))))

;; Timed worker pool submission: waits up to `timeout-secs` for queue capacity
;; via `fiber-send-timeout!`, returning a fiber-task on admission, `timeout-val`
;; (default #f) on expiration, or raising if the pool is closed. Guarantees
;; `pending` is decremented via `with-finally` so `fiber-pool-close!` never blocks.
(define (fiber-pool-submit-timeout! pool thunk timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-pool? pool))
      (error "fiber-pool-submit-timeout!: expected fiber-pool" pool))
  (if (not (procedure? thunk))
      (error "fiber-pool-submit-timeout!: expected procedure" thunk))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-pool-submit-timeout!: expected non-negative real timeout" timeout-secs))
  (let ((lock (%fpool-lock pool))
        (closed (%fpool-closed pool))
        (pending (%fpool-pending pool))
        (open? #f))
    (%spin-lock! lock)
    (if (fx= (%fxatom-load-rlx closed) 0)
        (begin
          (%fxatom-add-acqrel! pending 1)
          (set! open? #t)))
    (%spin-unlock! lock)
    (if (not open?)
        (error "fiber-pool-submit-timeout!: pool closed" pool))
    (let* ((task (%new-fiber-task))
           (res (with-finally
                 (lambda ()
                   (fiber-send-timeout! (%fpool-qch pool)
                                        (cons thunk task)
                                        timeout-secs
                                        %FPOOL-TIMEOUT))
                 (lambda ()
                   (%fxatom-sub-acqrel! pending 1)))))
      (if (eq? res %FPOOL-TIMEOUT)
          timeout-val
          task))))

;; Batched worker pool submission: accepts a proper list or vector of thunks,
;; admits the entire batch under a single pool-lock + pending guard, and pushes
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
                   (error "fiber-pool-submit-batch!: expected proper list or vector of procedures" thunks))))))
         (lock (%fpool-lock pool))
         (closed (%fpool-closed pool))
         (pending (%fpool-pending pool))
         (open? #f))
    (%spin-lock! lock)
    (if (fx= (%fxatom-load-rlx closed) 0)
        (begin
          (if (fx> count 0)
              (%fxatom-add-acqrel! pending 1))
          (set! open? #t)))
    (%spin-unlock! lock)
    (if (not open?)
        (error "fiber-pool-submit-batch!: pool closed" pool))
    (if (fx= count 0)
        (if is-vec? '#() '())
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
          (with-finally
           (lambda ()
             (fiber-send-batch! (%fpool-qch pool) jobs 0 count))
           (lambda ()
             (%fxatom-sub-acqrel! pending 1)))
          (if is-vec?
              tasks
              (let to-list ((i (fx- count 1)) (acc '()))
                (if (fx< i 0)
                    acc
                    (to-list (fx- i 1) (cons (vector-ref tasks i) acc)))))))))

(define (fiber-pool-close! pool)
  (if (not (fiber-pool? pool))
      (error "fiber-pool-close!: expected fiber-pool" pool))
  (let ((lock (%fpool-lock pool))
        (closed (%fpool-closed pool))
        (pending (%fpool-pending pool))
        (do-close? #f))
    (%spin-lock! lock)
    (if (fx= (%fxatom-load-rlx closed) 0)
        (begin
          (%fxatom-set-seq! closed 1)
          (set! do-close? #t)))
    (%spin-unlock! lock)
    (if do-close?
        (begin
          (let wait-pending ()
            (if (fx> (%fxatom-load-acq pending) 0)
                (begin
                  (fiber-yield)
                  (wait-pending))))
          (fiber-channel-close! (%fpool-qch pool))))
    (fiber-latch-wait! (%fpool-done-latch pool))
    #!void))

(define (with-fiber-pool workers proc #!optional (queue-cap 64))
  (if (not (procedure? proc))
      (error "with-fiber-pool: expected procedure" proc))
  (let ((pool (make-fiber-pool workers queue-cap)))
    (with-finally
     (lambda () (proc pool))
     (lambda () (fiber-pool-close! pool)))))
;;;============================================================================

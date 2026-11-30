;;;============================================================================

;;; File: "blocking.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Dedicated Lazy Bounded OS Blocking-Offload Pool
;;;
;;; Executes blocking C FFI, synchronous filesystem/DNS operations, or long
;;; uninterruptible work off the M:N fiber carrier threads without starving
;;; the work-stealing scheduler. Lazily allocates 0 threads until first use,
;;; spawns worker threads on demand up to `max-workers`, delivers results via
;;; standard `fiber-task` handles (compatible with `fiber-await`,
;;; `fiber-await-timeout`, and `fiber-select`), and drains all queued/in-flight
;;; jobs cleanly on `run-fibers` shutdown.

(define-type %blocking-pool
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000030
  constructor: %make-blocking-pool
  predicate: %blocking-pool?
  (mtx         %bp-mtx)
  (cv          %bp-cv)
  (head        %bp-head        %bp-head-set!)
  (tail        %bp-tail        %bp-tail-set!)
  (closed?     %bp-closed?     %bp-closed?-set!)
  (workers     %bp-workers     %bp-workers-set!)
  (busy        %bp-busy        %bp-busy-set!)
  (max-workers %bp-max-workers)
  (threads     %bp-threads     %bp-threads-set!))

(define (%bp-worker-loop bp)
  (let ((mtx (%bp-mtx bp))
        (cv (%bp-cv bp)))
    (let loop ()
      (mutex-lock! mtx)
      (let wait ()
        (cond
          ((%bp-head bp)
           (let* ((cell (%bp-head bp))
                  (nxt (cdr cell))
                  (job (car cell)))
             (%bp-head-set! bp nxt)
             (if (not nxt) (%bp-tail-set! bp #f))
             (%bp-busy-set! bp (fx+ (%bp-busy bp) 1))
             (mutex-unlock! mtx)
             ;; Execute job = #(thunk task nursery) outside mtx
             (let ((thunk (vector-ref job 0))
                   (task (vector-ref job 1))
                   (nursery (vector-ref job 2))
                   (ok? #f)
                   (out #f))
               (with-exception-catcher
                (lambda (e)
                  (%ftask-complete! task 2 e)
                  (if nursery
                      (%nursery-record-error! nursery e)))
                (lambda ()
                  (set! out (thunk))
                  (set! ok? #t)))
               (if ok?
                   (%ftask-complete! task 1 out))
               (if nursery
                   (%nursery-sub-active! nursery 1)))
             (mutex-lock! mtx)
             (%bp-busy-set! bp (fx- (%bp-busy bp) 1))
             (mutex-unlock! mtx)
             (loop)))
          ((%bp-closed? bp)
           (mutex-unlock! mtx)
           #!void)
          (else
           (mutex-unlock! mtx cv)
           (mutex-lock! mtx)
           (wait)))))))

(define (%sched-ensure-blocking-pool! sched)
  (let ((existing (%sched-blocking sched)))
    (if existing
        existing
        (let ((lock (%sched-blocking-lock sched))
              (res #f))
          (%spin-lock! lock)
          (let ((cur (%sched-blocking sched)))
            (if cur
                (set! res cur)
                (let* ((w (%sched-num-workers sched))
                       (max-w (max 4 (min 32 (fx* w 2))))
                       (bp (%make-blocking-pool
                            (make-mutex)
                            (make-condition-variable)
                            #f #f #f 0 0 max-w '())))
                  (%seq-cst-fence!)
                  (%sched-blocking-set! sched bp)
                  (set! res bp))))
          (%spin-unlock! lock)
          res))))

(define (%blocking-shutdown! sched)
  (let ((bp (%sched-blocking sched)))
    (if bp
        (let ((mtx (%bp-mtx bp))
              (cv (%bp-cv bp))
              (thrs '()))
          (mutex-lock! mtx)
          (%bp-closed?-set! bp #t)
          (set! thrs (%bp-threads bp))
          (condition-variable-broadcast! cv)
          (mutex-unlock! mtx)
          (let jlp ((ts thrs))
            (if (pair? ts)
                (begin
                  (thread-join! (car ts))
                  (jlp (cdr ts)))))))))

;; Offload `thunk` onto the scheduler's lazy bounded OS blocking pool, returning
;; a standard `fiber-task` handle (awaitable via `fiber-await`, `fiber-try-await`,
;; `fiber-await-timeout`, and `fiber-select`). Optional `nursery` tracks the
;; blocking job under structured concurrency.
(define (fiber-spawn-blocking thunk #!optional (nursery #f))
  (if (not (procedure? thunk))
      (error "fiber-spawn-blocking: expected procedure" thunk))
  (if (and nursery (not (nursery? nursery)))
      (error "fiber-spawn-blocking: expected nursery or #f" nursery))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (bp (%sched-ensure-blocking-pool! sched))
         (task (%new-fiber-task))
         (job (vector thunk task nursery))
         (cell (cons job #f))
         (mtx (%bp-mtx bp))
         (cv (%bp-cv bp))
         (spawn-thr #f))
    (if nursery
        (begin
          (%nursery-flush! ctx)
          (%fxatom-add-acqrel! (%nursery-active nursery) 1)))
    (mutex-lock! mtx)
    (if (%bp-closed? bp)
        (begin
          (mutex-unlock! mtx)
          (if nursery (%nursery-sub-active! nursery 1))
          (error "fiber-spawn-blocking: scheduler blocking pool is closed"))
        (let ((tl (%bp-tail bp)))
          (if tl
              (set-cdr! tl cell)
              (%bp-head-set! bp cell))
          (%bp-tail-set! bp cell)
          ;; Lazily spawn a worker thread if all existing workers are busy and below cap
          (let ((nw (%bp-workers bp))
                (busy (%bp-busy bp)))
            (if (and (fx< nw (%bp-max-workers bp))
                     (or (fx= nw 0) (fx>= busy nw)))
                (let ((t (make-thread (lambda () (%bp-worker-loop bp)))))
                  (%bp-workers-set! bp (fx+ nw 1))
                  (%bp-threads-set! bp (cons t (%bp-threads bp)))
                  (set! spawn-thr t))))
          (condition-variable-signal! cv)
          (mutex-unlock! mtx)
          (if spawn-thr (thread-start! spawn-thr))
          task))))

;; Synchronously await a blocking call off the fiber carrier threads (falls back
;; to direct execution if called outside `run-fibers`).
(define (fiber-blocking-call thunk)
  (if (not (procedure? thunk))
      (error "fiber-blocking-call: expected procedure" thunk))
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (fiber-await (fiber-spawn-blocking thunk))
        (thunk))))

;; Timed blocking call off the fiber carrier threads; returns `timeout-val` if
;; `timeout-secs` elapses before the offloaded work completes.
(define (fiber-blocking-call-timeout thunk timeout-secs #!optional (timeout-val #f))
  (if (not (procedure? thunk))
      (error "fiber-blocking-call-timeout: expected procedure" thunk))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-blocking-call-timeout: expected non-negative real timeout" timeout-secs))
  (let ((ctx (%carrier-wctx)))
    (if (%worker-ctx? ctx)
        (fiber-await-timeout (fiber-spawn-blocking thunk) timeout-secs timeout-val)
        (thunk))))

;;;============================================================================

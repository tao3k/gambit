;;;============================================================================

;;; File: "blocking.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Dedicated Lazy Bounded Lock-Free OS Blocking-Offload Pool
;;;
;;; Executes blocking C FFI, synchronous filesystem/DNS operations, or long
;;; uninterruptible work off the M:N fiber carrier threads without starving
;;; the work-stealing scheduler.
;;;   - Lock-free MPMC `lf-queue` fast path: submitting from a fiber carrier
;;;     NEVER blocks on a mutex when workers are already active, and workers
;;;     drain consecutive jobs with zero mutex/condvar overhead per job.
;;;   - Dekker `seq_cst` fence pairs `lf-queue-enqueue!` against worker `idle++`
;;;     re-checks so zero wakeups are ever lost under weak memory (ARM64/PSO).
;;;   - Lazily spawns 0 threads until first use, scales up to `max-workers`,
;;;     and drains all queued/in-flight jobs cleanly on `run-fibers` shutdown.

(define-type %blocking-pool
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000030
  constructor: %make-blocking-pool
  predicate: %blocking-pool?
  (q           %bp-q)                            ;; lock-free MPMC lf-queue
  (mtx         %bp-mtx)                          ;; slow-path mutex for cv park & spawn
  (cv          %bp-cv)                           ;; condition variable for idle workers
  (closed      %bp-closed)                       ;; fxatom: 0=open, 1=closed
  (pending     %bp-pending)                      ;; fxatom: queued + in-flight jobs
  (workers     %bp-workers)                      ;; fxatom: spawned worker threads
  (busy        %bp-busy)                         ;; fxatom: actively draining/running workers
  (idle        %bp-idle)                         ;; fxatom: workers parked on cv
  (max-workers %bp-max-workers)
  (threads     %bp-threads     %bp-threads-set!)
  (car-mtx     %bp-car-mtx)                      ;; Gambit mutex for VM-yielding carrier park
  (car-cv      %bp-car-cv)                       ;; Gambit condvar releasing VM procs to workers
  (car-waiters %bp-car-waiters)                  ;; padded fxatom count of parked carriers
  (car-woken   %bp-car-woken)                    ;; coalescing fxatom preventing car-mtx convoy
  (woken       %bp-woken)                        ;; coalescing fxatom preventing bp-mtx broadcast storm
  (busy-since  %bp-busy-since))                  ;; fxatom timestamp (us) when pending went 0 -> 1

(define (%bp-wake-one-carrier! bp)
  (if (and (fx> (%fxatom-load-seq (%bp-car-waiters bp)) 0)
           (fx= (%fxatom-cas-seq! (%bp-car-woken bp) 0 1) 0))
      (let ((cmtx (%bp-car-mtx bp)))
        (mutex-lock! cmtx)
        (condition-variable-signal! (%bp-car-cv bp))
        (mutex-unlock! cmtx))))

(define (%bp-wake-all-carriers! bp)
  (if (fx> (%fxatom-load-seq (%bp-car-waiters bp)) 0)
      (let ((cmtx (%bp-car-mtx bp)))
        (%fxatom-set-seq! (%bp-car-woken bp) 1)
        (mutex-lock! cmtx)
        (condition-variable-broadcast! (%bp-car-cv bp))
        (mutex-unlock! cmtx))))

;; Park an idle fiber carrier on Gambit's green-thread condvar while blocking
;; pool workers have active jobs, releasing the OS VM processor immediately to
;; run `%bp-worker-loop` threads at 100% core utilization and 0% idle CPU.
(define (%bp-carrier-park! bp sched)
  (let ((cmtx (%bp-car-mtx bp))
        (ccv (%bp-car-cv bp))
        (cw (%bp-car-waiters bp))
        (ctx (%carrier-wctx)))
    (mutex-lock! cmtx)
    (%fxatom-add-acqrel! cw 1)
    (%fxatom-set-seq! (%bp-car-woken bp) 0)
    (%seq-cst-fence!)
    (if (or (%sched-caller0-done? ctx sched)
            (%sched-check-quiescent-or-exit! sched)
            (%sched-any-work-visible? sched)
            (fx= (%fxatom-load-acq (%bp-pending bp)) 0)
            (and (fx= (%wctx-wid ctx) 0) (%timer-any-pending? sched)))
        (begin
          (%fxatom-sub-acqrel! cw 1)
          (mutex-unlock! cmtx))
        (begin
          (mutex-unlock! cmtx ccv)
          (%fxatom-sub-acqrel! cw 1)
          (%fxatom-set-seq! (%bp-car-woken bp) 0)))))

(define (%bp-run-job! bp job)
  (let ((thunk (vector-ref job 0))
        (task (vector-ref job 1))
        (nursery (vector-ref job 2))
        (ok? #f)
        (out #f))
    (with-exception-catcher
     (lambda (e)
       (%ftask-complete! task 4 e)
       (if nursery
           (%nursery-record-error! nursery e)))
     (lambda ()
       (set! out (thunk))
       (set! ok? #t)))
    (if ok?
        (%ftask-complete! task 3 out))
    (if nursery
        (%nursery-sub-active! nursery 1))
    (let ((new-pend (fx- (%fxatom-sub-acqrel! (%bp-pending bp) 1) 1)))
      (%seq-cst-fence!)
      (if (fx> (%fxatom-load-rlx (%bp-car-waiters bp)) 0)
          (if (fx<= new-pend 0)
              (%bp-wake-all-carriers! bp)
              (%bp-wake-one-carrier! bp))))))

(define (%bp-worker-loop bp)
  (let ((q (%bp-q bp))
        (mtx (%bp-mtx bp))
        (cv (%bp-cv bp))
        (closed (%bp-closed bp))
        (busy (%bp-busy bp))
        (idle (%bp-idle bp)))
    (%fxatom-add-acqrel! busy 1)
    (let drain ()
      (let ((job (lf-queue-try-dequeue-or! q #f)))
        (if job
            (begin
              (%bp-run-job! bp job)
              (drain))
            ;; Short adaptive spin catches burst submissions with 0 mutex/cv overhead
            (let spin ((k 64))
              (if (fx> k 0)
                  (begin
                    (%idle-pause-c! 1)
                    (let ((j2 (lf-queue-try-dequeue-or! q #f)))
                      (if j2
                          (begin
                            (%bp-run-job! bp j2)
                            (drain))
                          (spin (fx- k 1)))))
                  ;; Slow path: Dekker publish idle++ -> seq_cst fence -> recheck queue
                  (begin
                    (%fxatom-sub-acqrel! busy 1)
                    (mutex-lock! mtx)
                    (let park-loop ()
                      (%fxatom-add-acqrel! idle 1)
                      (%fxatom-set-seq! (%bp-woken bp) 0)
                      (%seq-cst-fence!)
                      (let ((j3 (lf-queue-try-dequeue-or! q #f)))
                        (cond
                          (j3
                           (%fxatom-sub-acqrel! idle 1)
                           (mutex-unlock! mtx)
                           (%fxatom-add-acqrel! busy 1)
                           (%bp-run-job! bp j3)
                           (drain))
                          ((not (fx= (%fxatom-load-acq closed) 0))
                           (%fxatom-sub-acqrel! idle 1)
                           (mutex-unlock! mtx)
                           #!void)
                          (else
                           (mutex-unlock! mtx cv)
                           (%fxatom-sub-acqrel! idle 1)
                           (let ((j4 (lf-queue-try-dequeue-or! q #f)))
                             (cond
                               (j4
                                (%fxatom-add-acqrel! busy 1)
                                (%bp-run-job! bp j4)
                                (drain))
                               ((not (fx= (%fxatom-load-acq closed) 0))
                                #!void)
                               (else
                                (mutex-lock! mtx)
                                (park-loop))))))))))))))))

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
                            (make-lf-queue)
                            (make-mutex)
                            (make-condition-variable)
                            (%make-fxatom 0)
                            (%make-padded-fxatom 0)
                            (%make-fxatom 0)
                            (%make-padded-fxatom 0)
                            (%make-padded-fxatom 0)
                            max-w
                            '()
                            (make-mutex)
                            (make-condition-variable)
                            (%make-padded-fxatom 0)
                            (%make-padded-fxatom 0)
                            (%make-padded-fxatom 0)
                            (%make-fxatom 0))))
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
          (%fxatom-set-seq! (%bp-closed bp) 1)
          (set! thrs (%bp-threads bp))
          (condition-variable-broadcast! cv)
          (mutex-unlock! mtx)
          (%bp-wake-all-carriers! bp)
          (let jlp ((ts thrs))
            (if (pair? ts)
                (begin
                  (thread-join! (car ts))
                  (jlp (cdr ts)))))))))

;; Offload `thunk` onto the scheduler's lazy bounded lock-free OS blocking pool,
;; returning a standard `fiber-task` handle (awaitable via `fiber-await`,
;; `fiber-try-await`, `fiber-await-timeout`, and `fiber-select`). Optional
;; `nursery` tracks the blocking job under structured concurrency.
(define (fiber-spawn-blocking thunk #!optional (nursery #f))
  (if (not (procedure? thunk))
      (error "fiber-spawn-blocking: expected procedure" thunk))
  (if (and nursery (not (nursery? nursery)))
      (error "fiber-spawn-blocking: expected nursery or #f" nursery))
  (let* ((ctx (%current-wctx))
         (sched (%wctx-sched ctx))
         (bp (%sched-ensure-blocking-pool! sched)))
    (if (not (fx= (%fxatom-load-acq (%bp-closed bp)) 0))
        (error "fiber-spawn-blocking: scheduler blocking pool is closed"))
    (let* ((task (%new-fiber-task))
           (job (vector thunk task nursery)))
      (if nursery
          (begin
            (%nursery-flush! ctx)
            (%fxatom-add-acqrel! (%nursery-active nursery) 1)))
      ;; Lock-free enqueue + Dekker seq_cst fence (zero mutex on active fast path!)
      (lf-queue-enqueue! (%bp-q bp) job)
      (let ((pend (fx+ (%fxatom-add-acqrel! (%bp-pending bp) 1) 1)))
        (%seq-cst-fence!)
        ;; Stamp burst start time on idle->busy transition. Carriers already parked
        ;; in OS __ulock_wait inside ___BEGIN_BLOCKING_FFI have already released
        ;; their VM processors and will be woken directly on task completion.
        (if (fx= pend 1)
            (%fxatom-set-rlx! (%bp-busy-since bp) (%timer-now-us)))
        (let ((idl (%fxatom-load-rlx (%bp-idle bp)))
              (nw (%fxatom-load-rlx (%bp-workers bp))))
          (if (and (fx> idl 0)
                   (fx= (%fxatom-cas-seq! (%bp-woken bp) 0 1) 0))
              (let ((mtx (%bp-mtx bp)))
                (mutex-lock! mtx)
                (condition-variable-broadcast! (%bp-cv bp))
                (mutex-unlock! mtx)))
          ;; Spawn additional worker up to max-w whenever demand exceeds total workers
          ;; (prevents starvation when a blocking job holds a mutex on p=1 while a
          ;;  previously-idle worker has not yet resumed).
          (if (and (fx< nw (%bp-max-workers bp))
                   (or (fx= nw 0)
                       (and (fx> pend nw)
                            (fx= (%fxatom-load-rlx (%bp-idle bp)) 0))
                       (fx> pend (fx+ nw idl))))
              (let ((mtx (%bp-mtx bp))
                    (spawn-thr #f))
                (mutex-lock! mtx)
                (let ((nw2 (%fxatom-load-rlx (%bp-workers bp))))
                  (if (and (fx= (%fxatom-load-rlx (%bp-closed bp)) 0)
                           (fx< nw2 (%bp-max-workers bp))
                           (or (fx= nw2 0)
                               (fx> (%fxatom-load-rlx (%bp-pending bp)) nw2)))
                      (let ((t (make-thread (lambda () (%bp-worker-loop bp)))))
                        (%fxatom-set-seq! (%bp-workers bp) (fx+ nw2 1))
                        (%bp-threads-set! bp (cons t (%bp-threads bp)))
                        (set! spawn-thr t))))
                (mutex-unlock! mtx)
                (if spawn-thr (thread-start! spawn-thr))))))
      task)))

;; Synchronously await a blocking call off the fiber carrier threads (falls back
;; to direct execution if called outside `run-fibers`).
(define (fiber-blocking-call thunk)
  (if (not (procedure? thunk))
      (error "fiber-blocking-call: expected procedure" thunk))
  (if (%worker-ctx? (%carrier-wctx))
      (fiber-await (fiber-spawn-blocking thunk))
      (thunk)))

;; Timed blocking call off the fiber carrier threads; returns `timeout-val` if
;; `timeout-secs` elapses before the offloaded work completes.
(define (fiber-blocking-call-timeout thunk timeout-secs #!optional (timeout-val #f))
  (if (not (procedure? thunk))
      (error "fiber-blocking-call-timeout: expected procedure" thunk))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-blocking-call-timeout: expected non-negative real timeout" timeout-secs))
  (if (%worker-ctx? (%carrier-wctx))
      (fiber-await-timeout (fiber-spawn-blocking thunk) timeout-secs timeout-val)
      (thunk)))

;;;============================================================================

;;;============================================================================

;;; File: "sync.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Structured Async Tasks (fiber-async / fiber-await), Lock-Free One-Shot
;;; Promise (fiber-promise), Structured Timeout Scope (with-nursery-timeout),
;;; and Structured Parallel Combinators (fiber-join-all / fiber-race).

;;;----------------------------------------------------------------------------
;;; Structured Async Tasks (Lazy Channel + Direct Single-Waiter Parking)
;;;
;;; Single-waiter `fiber-await` and `fiber-await-timeout` park directly in
;;; `waiter-fk` without ever allocating `done-ch` (timed waits use a 5-state
;;; entry with stale-waiter cleanup on timeout). Multi-waiter awaits and
;;; `fiber-task-channel` lazily materialize the broadcast `done-ch` on demand
;;; and close it immediately if the task is already complete.

(define-type fiber-task
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000008
  constructor: %make-fiber-task
  predicate: fiber-task?
  (state     %ftask-state)                           ;; fxatom: 0=RUNNING, 1=OK, 2=ERR
  (val       %ftask-val       %ftask-val-set!)       ;; result value or captured exception
  (lock      %ftask-lock)                            ;; fxatom spinlock for waiter-fk / done-ch / sel-rx
  (waiter-fk %ftask-waiter-fk %ftask-waiter-fk-set!) ;; single parked %fiber-k, #(est fk #f), or #f
  (done-ch   %ftask-done-ch   %ftask-done-ch-set!)   ;; lazily created broadcast channel or #f
  (sel-rx    %ftask-sel-rx    %ftask-sel-rx-set!))   ;; list of 4-state fiber-select entries

(define (%new-fiber-task)
  (%make-fiber-task (%make-fxatom 0) #f (%make-fxatom 0) #f #f '()))

(define (%ftask-complete! task new-state val)
  (%ftask-val-set! task val)
  (%fxatom-set-seq! (%ftask-state task) new-state)
  (let ((lock (%ftask-lock task))
        (wfk #f)
        (ch #f)
        (sels '()))
    (%spin-lock! lock)
    (set! wfk (%ftask-waiter-fk task))
    (if wfk (%ftask-waiter-fk-set! task #f))
    (set! ch (%ftask-done-ch task))
    (set! sels (%ftask-sel-rx task))
    (if (pair? sels) (%ftask-sel-rx-set! task '()))
    (%spin-unlock! lock)
    (if wfk
        (if (%fiber-k? wfk)
            (begin
              (%fk-val-set! wfk #t)
              (%wake-fk! wfk))
            (let ((c (%timed-entry-claim! wfk)))
              (if (%fiber-k? c)
                  (begin
                    (%fk-val-set! c #t)
                    (%wake-fk! c))))))
    (if ch
        (fiber-channel-close! ch))
    (let swake ((ss sels))
      (if (pair? ss)
          (begin
            (%ch-sel-wake-entry! (car ss))
            (swake (cdr ss)))))))

(define (fiber-async thunk #!optional (nursery #f))
  (if (not (procedure? thunk))
      (error "fiber-async: expected procedure" thunk))
  (if (and nursery (not (nursery? nursery)))
      (error "fiber-async: expected nursery or #f" nursery))
  (let ((task (%new-fiber-task)))
    (fiber-spawn
     (lambda ()
       (let ((ok? #f)
             (out #f))
         (with-exception-catcher
          (lambda (e)
            (%ftask-complete! task 2 e)
            (if nursery (raise e)))
          (lambda ()
            (set! out (thunk))
            (set! ok? #t)))
         (if ok?
             (%ftask-complete! task 1 out))))
     nursery)
    task))

(define (fiber-task-done? task)
  (if (not (fiber-task? task))
      (error "fiber-task-done?: expected fiber-task" task))
  (not (fx= (%fxatom-load-acq (%ftask-state task)) 0)))

(define (fiber-task-channel task)
  (if (not (fiber-task? task))
      (error "fiber-task-channel: expected fiber-task" task))
  (let ((lock (%ftask-lock task))
        (ch #f))
    (%spin-lock! lock)
    (set! ch (%ftask-done-ch task))
    (%spin-unlock! lock)
    (if ch
        ch
        (let ((fresh (make-fiber-channel 0))
              (done? #f))
          (if (not (fx= (%fxatom-load-acq (%ftask-state task)) 0))
              (fiber-channel-close! fresh))
          (%spin-lock! lock)
          (let ((cur (%ftask-done-ch task)))
            (if cur
                (set! ch cur)
                (begin
                  (set! ch fresh)
                  (%ftask-done-ch-set! task fresh))))
          (set! done? (not (fx= (%fxatom-load-acq (%ftask-state task)) 0)))
          (%spin-unlock! lock)
          (if done?
              (fiber-channel-close! ch))
          ch))))

(define (%ftask-park-cont! raw-k task)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%ftask-lock task))
         (state (%ftask-state task))
         (parked? #f)
         (done? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (cond
      ((not (fx= (%fxatom-load-acq state) 0))
       (set! done? #t))
      ((and (not (%ftask-waiter-fk task))
            (not (%ftask-done-ch task)))
       (%ftask-waiter-fk-set! task fk)
       (set! parked? #t))
      (else #!void))
    (%spin-unlock! lock)
    (if parked?
        (%sched-switch-next! ctx)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k done?)))))

(define (fiber-await task)
  (if (not (fiber-task? task))
      (error "fiber-await: expected fiber-task" task))
  (let ((st (%fxatom-load-acq (%ftask-state task))))
    (if (fx= st 0)
        (begin
          (if (%worker-ctx? (%carrier-wctx))
              (let ((already-done? (##continuation-capture %ftask-park-cont! task)))
                (if (not already-done?)
                    (fiber-recv! (fiber-task-channel task))))
              (fiber-recv! (fiber-task-channel task)))
          (set! st (%fxatom-load-acq (%ftask-state task)))))
    (if (fx= st 1)
        (%ftask-val task)
        (raise (%ftask-val task)))))

(define (fiber-try-await task #!optional (default #f))
  (if (not (fiber-task? task))
      (error "fiber-try-await: expected fiber-task" task))
  (let ((st (%fxatom-load-acq (%ftask-state task))))
    (cond
      ((fx= st 0) default)
      ((fx= st 1) (%ftask-val task))
      (else (raise (%ftask-val task))))))

(define (%ftask-park-timeout-cont! raw-k task info)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (lock (%ftask-lock task))
         (state (%ftask-state task))
         (parked? #f)
         (status 'fallback))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (cond
      ((not (fx= (%fxatom-load-acq state) 0))
       (set! status #t))
      ((and (not (%ftask-waiter-fk task))
            (not (%ftask-done-ch task)))
       (%ftask-waiter-fk-set! task entry)
       (set! parked? #t))
      (else #!void))
    (%spin-unlock! lock)
    (if (not parked?)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k status))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (not (fx= prev 3))
                      (begin
                        (%spin-lock! lock)
                        (if (eq? (%ftask-waiter-fk task) entry)
                            (%ftask-waiter-fk-set! task #f))
                        (%spin-unlock! lock)))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (fx= prev 3)))))))))

(define (fiber-await-timeout task timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-task? task))
      (error "fiber-await-timeout: expected fiber-task" task))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-await-timeout: expected non-negative real timeout" timeout-secs))
  (let ((st (%fxatom-load-acq (%ftask-state task))))
    (cond
      ((fx= st 1) (%ftask-val task))
      ((fx= st 2) (raise (%ftask-val task)))
      ((= timeout-secs 0) timeout-val)
      ((%worker-ctx? (%carrier-wctx))
       (let* ((deadline (+ (real-time) timeout-secs))
              (entry (vector (%make-fxatom 0) #f #f))
              (tbox (cons #f #f))
              (info (vector entry deadline tbox))
              (res (##continuation-capture %ftask-park-timeout-cont! task info)))
         (if (car tbox)
             (begin
               (%timer-cancel! (car tbox))
               (set-car! tbox #f)))
         (cond
           ((eq? res #t)
            (let ((st2 (%fxatom-load-acq (%ftask-state task))))
              (if (fx= st2 1)
                  (%ftask-val task)
                  (raise (%ftask-val task)))))
           ((eq? res #f)
            (let ((lock (%ftask-lock task)))
              (%spin-lock! lock)
              (if (eq? (%ftask-waiter-fk task) entry)
                  (%ftask-waiter-fk-set! task #f))
              (%spin-unlock! lock))
            timeout-val)
           (else
            (let ((st2 (%fxatom-load-acq (%ftask-state task))))
              (cond
                ((fx= st2 1) (%ftask-val task))
                ((fx= st2 2) (raise (%ftask-val task)))
                (else
                 (let ((rem (- deadline (real-time))))
                   (if (<= rem 0.0)
                       timeout-val
                       (let ((ch (fiber-task-channel task)))
                         (fiber-select
                           (recv: ch (_)
                             (let ((st3 (%fxatom-load-acq (%ftask-state task))))
                               (if (fx= st3 1)
                                   (%ftask-val task)
                                   (raise (%ftask-val task)))))
                           (timeout: rem timeout-val))))))))))))
      (else
       (let ((ch (fiber-task-channel task)))
         (fiber-select
           (recv: ch (_)
             (let ((st2 (%fxatom-load-acq (%ftask-state task))))
               (if (fx= st2 1)
                   (%ftask-val task)
                   (raise (%ftask-val task)))))
           (timeout: timeout-secs timeout-val)))))))

;; Run `thunk` asynchronously with a relative deadline of `seconds`:
;; uses a single cooperative LIFO yield fast path so non-blocking or cache-hot
;; thunks complete with zero channel allocation and zero timer registration,
;; falling back to `fiber-await-timeout` with remaining budget when still pending.
(define (fiber-timeout seconds thunk #!optional (timeout-val #f))
  (if (or (not (real? seconds)) (< seconds 0))
      (error "fiber-timeout: expected non-negative real seconds" seconds))
  (if (not (procedure? thunk))
      (error "fiber-timeout: expected procedure" thunk))
  (if (= seconds 0)
      timeout-val
      (let* ((deadline (+ (real-time) seconds))
             (task (fiber-async thunk))
             (st (%fxatom-load-acq (%ftask-state task))))
        (if (and (fx= st 0) (%worker-ctx? (%carrier-wctx)))
            (begin
              (fiber-yield)
              (set! st (%fxatom-load-acq (%ftask-state task)))))
        (cond
          ((fx= st 1) (%ftask-val task))
          ((fx= st 2) (raise (%ftask-val task)))
          (else
           (let ((rem (- deadline (real-time))))
             (if (<= rem 0.0)
                 timeout-val
                 (fiber-await-timeout task rem timeout-val))))))))

;;;----------------------------------------------------------------------------
;;; Lock-Free One-Shot Fiber Promise (Multi-Producer CAS + Lazy Channel)
;;;
;;; State encoding:
;;;   0 = PENDING, 1 = WRITING (unique CAS winner), 2 = FULFILLED_OK, 3 = FULFILLED_ERR

(define-type fiber-promise
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000E
  constructor: %make-fiber-promise
  predicate: fiber-promise?
  (state     %fprom-state)
  (val       %fprom-val       %fprom-val-set!)
  (lock      %fprom-lock)
  (waiter-fk %fprom-waiter-fk %fprom-waiter-fk-set!)
  (done-ch   %fprom-done-ch   %fprom-done-ch-set!)
  (sel-rx    %fprom-sel-rx    %fprom-sel-rx-set!))

(define (make-fiber-promise)
  (%make-fiber-promise (%make-fxatom 0) #f (%make-fxatom 0) #f #f '()))

(define (fiber-promise-fulfilled? p)
  (if (not (fiber-promise? p))
      (error "fiber-promise-fulfilled?: expected fiber-promise" p))
  (fx>= (%fxatom-load-acq (%fprom-state p)) 2))

(define (fiber-promise-channel p)
  (if (not (fiber-promise? p))
      (error "fiber-promise-channel: expected fiber-promise" p))
  (let ((lock (%fprom-lock p))
        (ch #f))
    (%spin-lock! lock)
    (set! ch (%fprom-done-ch p))
    (%spin-unlock! lock)
    (if ch
        ch
        (let ((fresh (make-fiber-channel 0))
              (done? #f))
          (if (fx>= (%fxatom-load-acq (%fprom-state p)) 2)
              (fiber-channel-close! fresh))
          (%spin-lock! lock)
          (let ((cur (%fprom-done-ch p)))
            (if cur
                (set! ch cur)
                (begin
                  (set! ch fresh)
                  (%fprom-done-ch-set! p fresh))))
          (set! done? (fx>= (%fxatom-load-acq (%fprom-state p)) 2))
          (%spin-unlock! lock)
          (if done?
              (fiber-channel-close! ch))
          ch))))

(define (%fprom-complete! p new-state val)
  (%fprom-val-set! p val)
  (%fxatom-set-seq! (%fprom-state p) new-state)
  (let ((lock (%fprom-lock p))
        (wfk #f)
        (ch #f)
        (sels '()))
    (%spin-lock! lock)
    (set! wfk (%fprom-waiter-fk p))
    (if wfk (%fprom-waiter-fk-set! p #f))
    (set! ch (%fprom-done-ch p))
    (set! sels (%fprom-sel-rx p))
    (if (pair? sels) (%fprom-sel-rx-set! p '()))
    (%spin-unlock! lock)
    (if wfk
        (if (%fiber-k? wfk)
            (begin
              (%fk-val-set! wfk #t)
              (%wake-fk! wfk))
            (let ((c (%timed-entry-claim! wfk)))
              (if (%fiber-k? c)
                  (begin
                    (%fk-val-set! c #t)
                    (%wake-fk! c))))))
    (if ch
        (fiber-channel-close! ch))
    (let swake ((ss sels))
      (if (pair? ss)
          (begin
            (%ch-sel-wake-entry! (car ss))
            (swake (cdr ss)))))))

(define (fiber-promise-deliver! p val)
  (if (not (fiber-promise? p))
      (error "fiber-promise-deliver!: expected fiber-promise" p))
  (if (fx= (%fxatom-cas-seq! (%fprom-state p) 0 1) 0)
      (begin
        (%fprom-complete! p 2 val)
        #t)
      #f))

(define (fiber-promise-fail! p exc)
  (if (not (fiber-promise? p))
      (error "fiber-promise-fail!: expected fiber-promise" p))
  (if (fx= (%fxatom-cas-seq! (%fprom-state p) 0 1) 0)
      (begin
        (%fprom-complete! p 3 exc)
        #t)
      #f))

(define (%fprom-park-cont! raw-k p)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%fprom-lock p))
         (state (%fprom-state p))
         (parked? #f)
         (done? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (cond
      ((fx>= (%fxatom-load-acq state) 2)
       (set! done? #t))
      ((and (not (%fprom-waiter-fk p))
            (not (%fprom-done-ch p)))
       (%fprom-waiter-fk-set! p fk)
       (set! parked? #t))
      (else #!void))
    (%spin-unlock! lock)
    (if parked?
        (%sched-switch-next! ctx)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k done?)))))

(define (fiber-promise-await p)
  (if (not (fiber-promise? p))
      (error "fiber-promise-await: expected fiber-promise" p))
  (let ((st (%fxatom-load-acq (%fprom-state p))))
    (if (fx< st 2)
        (begin
          (if (%worker-ctx? (%carrier-wctx))
              (let ((already-done? (##continuation-capture %fprom-park-cont! p)))
                (if (not already-done?)
                    (fiber-recv! (fiber-promise-channel p))))
              (fiber-recv! (fiber-promise-channel p)))
          (set! st (%fxatom-load-acq (%fprom-state p)))))
    (if (fx= st 2)
        (%fprom-val p)
        (raise (%fprom-val p)))))

(define (fiber-promise-try-await p #!optional (default #f))
  (if (not (fiber-promise? p))
      (error "fiber-promise-try-await: expected fiber-promise" p))
  (let ((st (%fxatom-load-acq (%fprom-state p))))
    (cond
      ((fx= st 2) (%fprom-val p))
      ((fx= st 3) (raise (%fprom-val p)))
      (else default))))

(define (%fprom-park-timeout-cont! raw-k p info)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (lock (%fprom-lock p))
         (state (%fprom-state p))
         (parked? #f)
         (status 'fallback))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (cond
      ((fx>= (%fxatom-load-acq state) 2)
       (set! status #t))
      ((and (not (%fprom-waiter-fk p))
            (not (%fprom-done-ch p)))
       (%fprom-waiter-fk-set! p entry)
       (set! parked? #t))
      (else #!void))
    (%spin-unlock! lock)
    (if (not parked?)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k status))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (not (fx= prev 3))
                      (begin
                        (%spin-lock! lock)
                        (if (eq? (%fprom-waiter-fk p) entry)
                            (%fprom-waiter-fk-set! p #f))
                        (%spin-unlock! lock)))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (fx= prev 3)))))))))

(define (fiber-promise-await-timeout p timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-promise? p))
      (error "fiber-promise-await-timeout: expected fiber-promise" p))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-promise-await-timeout: expected non-negative real timeout" timeout-secs))
  (let ((st (%fxatom-load-acq (%fprom-state p))))
    (cond
      ((fx= st 2) (%fprom-val p))
      ((fx= st 3) (raise (%fprom-val p)))
      ((= timeout-secs 0) timeout-val)
      ((%worker-ctx? (%carrier-wctx))
       (let* ((deadline (+ (real-time) timeout-secs))
              (entry (vector (%make-fxatom 0) #f #f))
              (tbox (cons #f #f))
              (info (vector entry deadline tbox))
              (res (##continuation-capture %fprom-park-timeout-cont! p info)))
         (if (car tbox)
             (begin
               (%timer-cancel! (car tbox))
               (set-car! tbox #f)))
         (cond
           ((eq? res #t)
            (let ((st2 (%fxatom-load-acq (%fprom-state p))))
              (if (fx= st2 2)
                  (%fprom-val p)
                  (raise (%fprom-val p)))))
           ((eq? res #f)
            (let ((lock (%fprom-lock p)))
              (%spin-lock! lock)
              (if (eq? (%fprom-waiter-fk p) entry)
                  (%fprom-waiter-fk-set! p #f))
              (%spin-unlock! lock))
            timeout-val)
           (else
            (let ((st2 (%fxatom-load-acq (%fprom-state p))))
              (cond
                ((fx= st2 2) (%fprom-val p))
                ((fx= st2 3) (raise (%fprom-val p)))
                (else
                 (let ((rem (- deadline (real-time))))
                   (if (<= rem 0.0)
                       timeout-val
                       (let ((ch (fiber-promise-channel p)))
                         (fiber-select
                           (recv: ch (_)
                             (let ((st3 (%fxatom-load-acq (%fprom-state p))))
                               (if (fx= st3 2)
                                   (%fprom-val p)
                                   (raise (%fprom-val p)))))
                           (timeout: rem timeout-val))))))))))))
      (else
       (let ((ch (fiber-promise-channel p)))
         (fiber-select
           (recv: ch (_)
             (let ((st2 (%fxatom-load-acq (%fprom-state p))))
               (if (fx= st2 2)
                   (%fprom-val p)
                   (raise (%fprom-val p)))))
           (timeout: timeout-secs timeout-val)))))))

;;;----------------------------------------------------------------------------
;;; Structured Timeout Scope (with-nursery-timeout)
;;;
;;; Arms a scheduler min-heap timer that calls `(nursery-cancel! n)` if the
;;; nursery (including all joined child fibers) has not completed within
;;; `seconds`, and disarms the timer in O(1) on normal or exceptional exit.

(define (with-nursery-timeout seconds proc)
  (if (or (not (real? seconds)) (< seconds 0))
      (error "with-nursery-timeout: expected non-negative real seconds" seconds))
  (if (not (procedure? proc))
      (error "with-nursery-timeout: expected procedure" proc))
  (let ((tnode #f))
    (with-finally
     (lambda ()
       (with-nursery
        (lambda (n)
          (if (= seconds 0)
              (nursery-cancel! n)
              (set! tnode (%timer-schedule! (%nursery-sched n)
                                            (+ (real-time) seconds)
                                            'cancel
                                            n)))
          (proc n))))
     (lambda ()
       (if tnode (%timer-cancel! tnode))))))

;;;----------------------------------------------------------------------------
;;; Structured Parallel Combinators (fiber-join-all / fiber-race)

;; Run a list of thunks concurrently inside a structured nursery and return
;; their results as a list in exact input order. First error cancels siblings
;; and propagates cleanly.
(define (fiber-join-all thunks)
  (let ((count
         (let chk ((xs thunks) (n 0))
           (cond
             ((null? xs) n)
             ((and (pair? xs) (procedure? (car xs)))
              (chk (cdr xs) (fx+ n 1)))
             (else
              (error "fiber-join-all: expected proper list of procedures" thunks))))))
    (if (fx= count 0)
        '()
        (let ((results (make-vector count #f)))
          (with-nursery
           (lambda (nurs)
             (let lp ((xs thunks) (i 0))
               (if (pair? xs)
                   (let ((fn (car xs))
                         (idx i))
                     (fiber-spawn
                      (lambda ()
                        (vector-set! results idx (fn)))
                      nurs)
                     (lp (cdr xs) (fx+ i 1)))))))
          (let to-list ((i (fx- count 1)) (acc '()))
            (if (fx< i 0)
                acc
                (to-list (fx- i 1) (cons (vector-ref results i) acc))))))))

;; Run a non-empty list of thunks concurrently inside a structured nursery,
;; returning the value of the first branch to succeed and automatically
;; signalling nursery cancellation to sibling branches. If every branch raises
;; an exception, re-raises the first captured error.
(define (fiber-race thunks)
  (let ((count
         (let chk ((xs thunks) (n 0))
           (cond
             ((null? xs) n)
             ((and (pair? xs) (procedure? (car xs)))
              (chk (cdr xs) (fx+ n 1)))
             (else
              (error "fiber-race: expected non-empty proper list of procedures" thunks))))))
    (if (fx= count 0)
        (error "fiber-race: expected non-empty proper list of procedures" thunks))
    (let ((won (%make-fxatom 0))
          (win-val #f)
          (err-set (%make-fxatom 0))
          (first-err #f))
      (with-nursery
       (lambda (nurs)
         (let lp ((xs thunks))
           (if (pair? xs)
               (let ((fn (car xs)))
                 (fiber-spawn
                  (lambda ()
                    (let ((ok? #f)
                          (val #f))
                      (with-exception-catcher
                       (lambda (e)
                         (if (fx= (%fxatom-cas-seq! err-set 0 1) 0)
                             (set! first-err e)))
                       (lambda ()
                         (set! val (fn))
                         (set! ok? #t)))
                      (if ok?
                          (if (fx= (%fxatom-cas-seq! won 0 1) 0)
                              (begin
                                (set! win-val val)
                                (nursery-cancel! nurs))))))
                  nurs)
                 (lp (cdr xs)))))))
      (if (fx= (%fxatom-load-acq won) 1)
          win-val
          (raise first-err)))))

;; Run a list of thunks concurrently with a relative deadline `timeout-secs`:
;; returns results as a list in exact input order if all finish in time,
;; re-raises the first exception immediately if any branch fails, or returns
;; `timeout-val` (default #f) if `timeout-secs` expires first.
(define (fiber-join-all-timeout thunks timeout-secs #!optional (timeout-val #f))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-join-all-timeout: expected non-negative real timeout" timeout-secs))
  (let ((count
         (let chk ((xs thunks) (n 0))
           (cond
             ((null? xs) n)
             ((and (pair? xs) (procedure? (car xs)))
              (chk (cdr xs) (fx+ n 1)))
             (else
              (error "fiber-join-all-timeout: expected proper list of procedures" thunks))))))
    (cond
      ((fx= count 0) '())
      ((= timeout-secs 0) timeout-val)
      (else
       (let ((results (make-vector count #f))
             (rem (%make-fxatom count))
             (done (make-fiber-promise)))
         (let lp ((xs thunks) (i 0))
           (if (pair? xs)
               (let ((fn (car xs))
                     (idx i))
                 (fiber-spawn
                  (lambda ()
                    (let ((ok? #f)
                          (val #f))
                      (with-exception-catcher
                       (lambda (e)
                         (fiber-promise-fail! done e))
                       (lambda ()
                         (set! val (fn))
                         (set! ok? #t)))
                      (if ok?
                          (begin
                            (vector-set! results idx val)
                            (if (fx= (%fxatom-sub-acqrel! rem 1) 1)
                                (fiber-promise-deliver!
                                 done
                                 (let to-list ((k (fx- count 1)) (acc '()))
                                   (if (fx< k 0)
                                       acc
                                       (to-list (fx- k 1) (cons (vector-ref results k) acc)))))))))))
                 (lp (cdr xs) (fx+ i 1)))))
         (let ((res (fiber-promise-await-timeout done timeout-secs %FPOOL-TIMEOUT)))
           (if (eq? res %FPOOL-TIMEOUT)
               timeout-val
               res)))))))

;; Race a non-empty list of thunks concurrently with a relative deadline
;; `timeout-secs`: returns the first succeeding branch's value immediately
;; (hedged: partial errors do not abort live siblings), re-raises the first
;; error iff all branches fail, or returns `timeout-val` on expiration.
(define (fiber-race-timeout thunks timeout-secs #!optional (timeout-val #f))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-race-timeout: expected non-negative real timeout" timeout-secs))
  (let ((count
         (let chk ((xs thunks) (n 0))
           (cond
             ((null? xs) n)
             ((and (pair? xs) (procedure? (car xs)))
              (chk (cdr xs) (fx+ n 1)))
             (else
              (error "fiber-race-timeout: expected non-empty proper list of procedures" thunks))))))
    (if (fx= count 0)
        (error "fiber-race-timeout: expected non-empty proper list of procedures" thunks))
    (if (= timeout-secs 0)
        timeout-val
        (let ((done (make-fiber-promise))
              (errs (%make-fxatom 0))
              (err-set (%make-fxatom 0))
              (first-err #f))
          (let lp ((xs thunks))
            (if (pair? xs)
                (let ((fn (car xs)))
                  (fiber-spawn
                   (lambda ()
                     (let ((ok? #f)
                           (val #f))
                       (with-exception-catcher
                        (lambda (e)
                          (if (fx= (%fxatom-cas-seq! err-set 0 1) 0)
                              (set! first-err e))
                          (if (fx= (fx+ (%fxatom-add-acqrel! errs 1) 1) count)
                              (fiber-promise-fail! done first-err)))
                        (lambda ()
                          (set! val (fn))
                          (set! ok? #t)))
                       (if ok?
                           (fiber-promise-deliver! done val)))))
                  (lp (cdr xs)))))
          (let ((res (fiber-promise-await-timeout done timeout-secs %FPOOL-TIMEOUT)))
            (if (eq? res %FPOOL-TIMEOUT)
                timeout-val
                res))))))

;; Apply `proc` concurrently to every element of proper list `lst` inside a
;; structured nursery, returning results in exact input order. Optional positive
;; fixnum `limit` bounds peak concurrent executions via a fiber-semaphore.
(define (fiber-map proc lst #!optional (limit #f))
  (if (not (procedure? proc))
      (error "fiber-map: expected procedure" proc))
  (if (and limit (or (not (fixnum? limit)) (fx< limit 1)))
      (error "fiber-map: expected positive fixnum limit or #f" limit))
  (let ((count
         (let chk ((xs lst) (n 0))
           (cond
             ((null? xs) n)
             ((pair? xs) (chk (cdr xs) (fx+ n 1)))
             (else (error "fiber-map: expected proper list" lst))))))
    (if (fx= count 0)
        '()
        (let ((results (make-vector count #f))
              (sem (if limit (make-fiber-semaphore limit) #f)))
          (with-nursery
           (lambda (nurs)
             (let lp ((xs lst) (i 0))
               (if (pair? xs)
                   (let ((item (car xs))
                         (idx i))
                     (fiber-spawn
                      (if sem
                          (lambda ()
                            (with-fiber-semaphore
                             sem
                             (lambda ()
                               (vector-set! results idx (proc item)))))
                          (lambda ()
                            (vector-set! results idx (proc item))))
                      nurs)
                     (lp (cdr xs) (fx+ i 1)))))))
          (let to-list ((i (fx- count 1)) (acc '()))
            (if (fx< i 0)
                acc
                (to-list (fx- i 1) (cons (vector-ref results i) acc))))))))

;; Apply `proc` concurrently for side effects to every element of proper list
;; `lst` inside a structured nursery with optional concurrency cap `limit`.
(define (fiber-for-each proc lst #!optional (limit #f))
  (if (not (procedure? proc))
      (error "fiber-for-each: expected procedure" proc))
  (if (and limit (or (not (fixnum? limit)) (fx< limit 1)))
      (error "fiber-for-each: expected positive fixnum limit or #f" limit))
  (let ((count
         (let chk ((xs lst) (n 0))
           (cond
             ((null? xs) n)
             ((pair? xs) (chk (cdr xs) (fx+ n 1)))
             (else (error "fiber-for-each: expected proper list" lst))))))
    (if (fx> count 0)
        (let ((sem (if limit (make-fiber-semaphore limit) #f)))
          (with-nursery
           (lambda (nurs)
             (let lp ((xs lst))
               (if (pair? xs)
                   (let ((item (car xs)))
                     (fiber-spawn
                      (if sem
                          (lambda ()
                            (with-fiber-semaphore sem (lambda () (proc item))))
                          (lambda ()
                            (proc item)))
                      nurs)
                     (lp (cdr xs)))))))))
    #!void))

;;;----------------------------------------------------------------------------
;;; Non-Accumulating Periodic Fiber Ticker (fiber-ticker)
;;;
;;; Delivers monotonic tick counts over a bounded cap=1 SPSC channel so slow
;;; consumers never accumulate unbounded backlog; fiber-ticker-stop! wakes the
;;; sleeping ticker immediately via fiber-select and closes the tick channel.

(define-type fiber-ticker
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000017
  constructor: %make-fiber-ticker
  predicate: fiber-ticker?
  (tick-ch %ftick-ch)
  (stop-ch %ftick-stop-ch)
  (stopped %ftick-stopped))

(define (make-fiber-ticker interval-secs)
  (if (or (not (real? interval-secs)) (<= interval-secs 0))
      (error "make-fiber-ticker: expected positive real interval" interval-secs))
  (%current-wctx)
  (let* ((tick-ch (make-fiber-spsc-channel 1))
         (stop-ch (make-fiber-channel 0))
         (stopped (%make-fxatom 0))
         (tk (%make-fiber-ticker tick-ch stop-ch stopped)))
    (fiber-spawn
     (lambda ()
       (let loop ((n 1))
         (if (fx= (%fxatom-load-acq stopped) 0)
             (let ((ev (fiber-select
                         (recv: stop-ch (_) 'stop)
                         (timeout: interval-secs 'tick))))
               (if (and (eq? ev 'tick) (fx= (%fxatom-load-acq stopped) 0))
                   (begin
                     (with-exception-catcher
                      (lambda (_) #!void)
                      (lambda () (fiber-try-send! tick-ch n)))
                     (loop (fx+ n 1)))))))
       (fiber-channel-close! tick-ch)))
    tk))

(define (fiber-ticker-channel tk)
  (if (not (fiber-ticker? tk))
      (error "fiber-ticker-channel: expected fiber-ticker" tk))
  (%ftick-ch tk))

(define (fiber-ticker-stopped? tk)
  (if (not (fiber-ticker? tk))
      (error "fiber-ticker-stopped?: expected fiber-ticker" tk))
  (not (fx= (%fxatom-load-acq (%ftick-stopped tk)) 0)))

;; Receive the next monotonic tick count directly from `tk` (returns #!eof when
;; stopped, or `timeout-val` if optional `timeout-secs` expires).
(define (fiber-ticker-tick! tk #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-ticker? tk))
      (error "fiber-ticker-tick!: expected fiber-ticker" tk))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-ticker-tick!: expected non-negative real timeout or #f" timeout-secs))
  (if timeout-secs
      (fiber-recv-timeout! (%ftick-ch tk) timeout-secs timeout-val)
      (fiber-recv! (%ftick-ch tk))))

(define (fiber-ticker-stop! tk)
  (if (not (fiber-ticker? tk))
      (error "fiber-ticker-stop!: expected fiber-ticker" tk))
  (if (fx= (%fxatom-cas-seq! (%ftick-stopped tk) 0 1) 0)
      (begin
        (fiber-channel-close! (%ftick-stop-ch tk))
        (fiber-channel-close! (%ftick-ch tk))))
  #!void)

;; Structured lexical ticker scope: guarantees `fiber-ticker-stop!` via
;; `with-finally` on normal or exceptional exit so background ticker fibers
;; never leak.
(define (with-fiber-ticker interval-secs proc)
  (if (not (procedure? proc))
      (error "with-fiber-ticker: expected procedure" proc))
  (let ((tk (make-fiber-ticker interval-secs)))
    (with-finally
     (lambda () (proc tk))
     (lambda () (fiber-ticker-stop! tk)))))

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

;;;----------------------------------------------------------------------------
;;; Structured Dynamic Task Set (fiber-join-set)
;;;
;;; Dynamically spawns an unbounded set of tasks, streams completed results in
;;; completion order via `fiber-join-set-join-next!` / `try-join-next!`, and
;;; guarantees zero-orphan cancellation + complete drain on `abort-all!` and
;;; `with-fiber-join-set` exit.

(define-type fiber-join-set
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000001B
  constructor: %make-fiber-join-set
  predicate: fiber-join-set?
  (lock       %fjs-lock)
  (pending    %fjs-pending)                       ;; fxatom: active + buffered done results
  (done-head  %fjs-done-head %fjs-done-head-set!) ;; FIFO head of ((tag . val) . next)
  (done-tail  %fjs-done-tail %fjs-done-tail-set!) ;; FIFO tail
  (whead      %fjs-whead     %fjs-whead-set!)     ;; FIFO list of %fiber-k or #(est fk 'timeout)
  (wtail      %fjs-wtail     %fjs-wtail-set!)
  (cancel-tok %fjs-cancel-tok)                    ;; fiber-cancel-token for abort-all!
  (sel-rx     %fjs-sel-rx    %fjs-sel-rx-set!))   ;; list of 4-state fiber-select entries

(define (make-fiber-join-set)
  (%make-fiber-join-set
   (%make-fxatom 0)
   (%make-fxatom 0)
   #f
   #f
   #f
   #f
   (make-fiber-cancel-token)
   '()))

(define (fiber-join-set-cancel-token js)
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-cancel-token: expected fiber-join-set" js))
  (%fjs-cancel-tok js))

(define (fiber-join-set-len js)
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-len: expected fiber-join-set" js))
  (%fxatom-load-acq (%fjs-pending js)))

(define (fiber-join-set-empty? js)
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-empty?: expected fiber-join-set" js))
  (fx= (%fxatom-load-acq (%fjs-pending js)) 0))

(define (%fjs-push-result! js tag val)
  (let ((lock (%fjs-lock js))
        (cell (cons (cons tag val) #f))
        (wfk #f)
        (sel #f)
        (early? #f))
    (%spin-lock! lock)
    (let ((t (%fjs-done-tail js)))
      (if t
          (set-cdr! t cell)
          (%fjs-done-head-set! js cell))
      (%fjs-done-tail-set! js cell))
    (let lp ()
      (let ((h (%fjs-whead js)))
        (if h
            (let ((item (car h))
                  (nxt (cdr h)))
              (%fjs-whead-set! js nxt)
              (if (not nxt) (%fjs-wtail-set! js #f))
              (if (%fiber-k? item)
                  (set! wfk item)
                  (let ((c (%timed-entry-claim! item)))
                    (cond
                      ((eq? c 'early) (set! early? #t))
                      ((%fiber-k? c) (set! wfk c))
                      (else (lp))))))
            (let ((sr (%fjs-sel-rx js)))
              (if (pair? sr)
                  (begin
                    (set! sel (car sr))
                    (%fjs-sel-rx-set! js (cdr sr))))))))
    (%spin-unlock! lock)
    (cond
      (wfk
       (%fk-val-set! wfk #t)
       (%wake-fk! wfk))
      (sel
       (let retry ((e sel))
         (if (not (%ch-sel-wake-entry! e))
             (let ((next-sel #f))
               (%spin-lock! lock)
               (let ((sr (%fjs-sel-rx js)))
                 (if (pair? sr)
                     (begin
                       (set! next-sel (car sr))
                       (%fjs-sel-rx-set! js (cdr sr)))))
               (%spin-unlock! lock)
               (if next-sel (retry next-sel)))))))))

(define (%fjs-wake-all! ws)
  (let lp ((xs ws))
    (if (pair? xs)
        (let ((item (car xs)))
          (if (%fiber-k? item)
              (begin
                (%fk-val-set! item #t)
                (%wake-fk! item))
              (%ch-sel-wake-entry! item))
          (lp (cdr xs))))))

(define (%fjs-unlink-entry! js entry)
  (let ((lock (%fjs-lock js)))
    (%spin-lock! lock)
    (let lp ((cur (%fjs-whead js)) (prev #f))
      (cond
        ((not cur) #!void)
        ((eq? (car cur) entry)
         (let ((nxt (cdr cur)))
           (if prev
               (set-cdr! prev nxt)
               (%fjs-whead-set! js nxt))
           (if (not nxt)
               (%fjs-wtail-set! js prev))))
        (else (lp (cdr cur) cur))))
    (%spin-unlock! lock)))

(define (%fjs-pop-locked! js)
  (let ((h (%fjs-done-head js)))
    (if h
        (let ((nxt (cdr h))
              (res (car h)))
          (%fjs-done-head-set! js nxt)
          (if (not nxt) (%fjs-done-tail-set! js #f))
          (let ((prev (%fxatom-sub-acqrel! (%fjs-pending js) 1)))
            (if (fx= prev 1)
                ;; Pending just hit 0: drain any concurrent join-next! & fiber-select waiters
                (let ((wh (%fjs-whead js))
                      (sels (%fjs-sel-rx js)))
                  (%fjs-whead-set! js #f)
                  (%fjs-wtail-set! js #f)
                  (if (pair? sels) (%fjs-sel-rx-set! js '()))
                  (let drain ((cur wh) (acc sels))
                    (if cur
                        (let ((item (car cur)))
                          (if (%fiber-k? item)
                              (drain (cdr cur) (cons item acc))
                              (let ((c (%timed-entry-claim! item)))
                                (if (%fiber-k? c)
                                    (drain (cdr cur) (cons c acc))
                                    (drain (cdr cur) acc)))))
                        (cons res acc))))
                (cons res '()))))
        #f)))

;; Non-blocking select helper for fiber-join-set: returns next completed result
;; (re-raising on task error), #!eof iff pending == 0, or `empty` if tasks remain
;; in flight with no buffered completion yet.
(define (%fjs-try-select-recv! js empty)
  (let ((lock (%fjs-lock js))
        (popped #f)
        (eof? #f))
    (%spin-lock! lock)
    (set! popped (%fjs-pop-locked! js))
    (if (and (not popped) (fx= (%fxatom-load-acq (%fjs-pending js)) 0))
        (set! eof? #t))
    (%spin-unlock! lock)
    (cond
      (popped
       (let ((res (car popped))
             (woken (cdr popped)))
         (if (pair? woken) (%fjs-wake-all! woken))
         (if (eq? (car res) 'ok)
             (cdr res)
             (raise (cdr res)))))
      (eof? #!eof)
      (else empty))))

(define (%fjs-select-ready? js)
  (let ((lock (%fjs-lock js))
        (ready? #f))
    (%spin-lock! lock)
    (if (or (%fjs-done-head js)
            (fx= (%fxatom-load-acq (%fjs-pending js)) 0))
        (set! ready? #t))
    (%spin-unlock! lock)
    ready?))

(define (fiber-join-set-spawn! js thunk)
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-spawn!: expected fiber-join-set" js))
  (if (not (procedure? thunk))
      (error "fiber-join-set-spawn!: expected procedure" thunk))
  (%current-wctx)
  (%fxatom-add-acqrel! (%fjs-pending js) 1)
  (fiber-spawn
   (lambda ()
     (let ((ok? #f)
           (out #f))
       (with-exception-catcher
        (lambda (e)
          (%fjs-push-result! js 'err e))
        (lambda ()
          (set! out (thunk))
          (set! ok? #t)))
       (if ok?
           (%fjs-push-result! js 'ok out)))))
  #!void)

;; Spawn a proper list or vector of thunks into `js`, reserving `pending += count`
;; with a single atomic add before launching tasks. Returns `count`.
(define (fiber-join-set-spawn-batch! js thunks)
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-spawn-batch!: expected fiber-join-set" js))
  (let* ((is-vec? (vector? thunks))
         (count
          (if is-vec?
              (let ((n (vector-length thunks)))
                (let chk ((i 0))
                  (if (fx< i n)
                      (if (procedure? (vector-ref thunks i))
                          (chk (fx+ i 1))
                          (error "fiber-join-set-spawn-batch!: expected vector of procedures" thunks))
                      n)))
              (let chk ((xs thunks) (n 0))
                (cond
                  ((null? xs) n)
                  ((and (pair? xs) (procedure? (car xs)))
                   (chk (cdr xs) (fx+ n 1)))
                  (else
                   (error "fiber-join-set-spawn-batch!: expected proper list or vector of procedures" thunks)))))))
    (if (fx> count 0)
        (begin
          (%current-wctx)
          (%fxatom-add-acqrel! (%fjs-pending js) count)
          (if is-vec?
              (let slp ((i 0))
                (if (fx< i count)
                    (let ((fn (vector-ref thunks i)))
                      (fiber-spawn
                       (lambda ()
                         (let ((ok? #f)
                               (out #f))
                           (with-exception-catcher
                            (lambda (e)
                              (%fjs-push-result! js 'err e))
                            (lambda ()
                              (set! out (fn))
                              (set! ok? #t)))
                           (if ok?
                               (%fjs-push-result! js 'ok out)))))
                      (slp (fx+ i 1)))))
              (let slp ((xs thunks))
                (if (pair? xs)
                    (let ((fn (car xs)))
                      (fiber-spawn
                       (lambda ()
                         (let ((ok? #f)
                               (out #f))
                           (with-exception-catcher
                            (lambda (e)
                              (%fjs-push-result! js 'err e))
                            (lambda ()
                              (set! out (fn))
                              (set! ok? #t)))
                           (if ok?
                               (%fjs-push-result! js 'ok out)))))
                      (slp (cdr xs))))))))
    count))

;; Non-blocking exception-safe batch drain of currently completed results in
;; completion order (up to optional `max-count`). Stops before an error node if
;; prior OK results were collected (preserving zero-loss order), or pops and
;; re-raises a leading error node.
(define (fiber-join-set-drain-ready! js #!optional (max-count #f))
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-drain-ready!: expected fiber-join-set" js))
  (if (and max-count (or (not (fixnum? max-count)) (fx< max-count 0)))
      (error "fiber-join-set-drain-ready!: expected non-negative fixnum max-count or #f" max-count))
  (cond
    ((and max-count (fx= max-count 0)) '())
    ((fx= (%fxatom-load-acq (%fjs-pending js)) 0) '())
    (else
     (let ((lock (%fjs-lock js))
           (acc '())
           (popped 0)
           (has-err? #f)
           (err-val #f)
           (woken '()))
       (%spin-lock! lock)
       (let lp ()
         (let ((h (%fjs-done-head js)))
           (if (and h (or (not max-count) (fx< popped max-count)))
               (let ((res (car h)))
                 (if (eq? (car res) 'ok)
                     (let ((nxt (cdr h)))
                       (%fjs-done-head-set! js nxt)
                       (if (not nxt) (%fjs-done-tail-set! js #f))
                       (set! acc (cons (cdr res) acc))
                       (set! popped (fx+ popped 1))
                       (lp))
                     (if (fx= popped 0)
                         (let ((nxt (cdr h)))
                           (%fjs-done-head-set! js nxt)
                           (if (not nxt) (%fjs-done-tail-set! js #f))
                           (set! has-err? #t)
                           (set! err-val (cdr res))
                           (set! popped 1))))))))
       (if (fx> popped 0)
           (let ((prev (%fxatom-sub-acqrel! (%fjs-pending js) popped)))
             (if (fx= prev popped)
                 (let ((wh (%fjs-whead js))
                       (sels (%fjs-sel-rx js)))
                   (%fjs-whead-set! js #f)
                   (%fjs-wtail-set! js #f)
                   (if (pair? sels) (%fjs-sel-rx-set! js '()))
                   (set! woken
                         (let drain ((cur wh) (wacc sels))
                           (if cur
                               (let ((item (car cur)))
                                 (if (%fiber-k? item)
                                     (drain (cdr cur) (cons item wacc))
                                     (let ((c (%timed-entry-claim! item)))
                                       (if (%fiber-k? c)
                                           (drain (cdr cur) (cons c wacc))
                                           (drain (cdr cur) wacc)))))
                               wacc)))))))
       (%spin-unlock! lock)
       (if (pair? woken) (%fjs-wake-all! woken))
       (if has-err?
           (raise err-val)
           (reverse acc))))))

(define (fiber-join-set-try-join-next! js #!optional (empty-val #f))
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-try-join-next!: expected fiber-join-set" js))
  (let ((lock (%fjs-lock js))
        (popped #f))
    (%spin-lock! lock)
    (set! popped (%fjs-pop-locked! js))
    (%spin-unlock! lock)
    (if popped
        (let ((res (car popped))
              (woken (cdr popped)))
          (if (pair? woken) (%fjs-wake-all! woken))
          (if (eq? (car res) 'ok)
              (cdr res)
              (raise (cdr res))))
        empty-val)))

(define (%fjs-park-cont! raw-k js)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%fjs-lock js))
         (popped #f)
         (empty? #f)
         (parked? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (set! popped (%fjs-pop-locked! js))
    (cond
      (popped #!void)
      ((fx= (%fxatom-load-acq (%fjs-pending js)) 0)
       (set! empty? #t))
      (else
       (let ((cell (cons fk #f))
             (t (%fjs-wtail js)))
         (if t
             (set-cdr! t cell)
             (%fjs-whead-set! js cell))
         (%fjs-wtail-set! js cell)
         (set! parked? #t))))
    (%spin-unlock! lock)
    (if parked?
        (%sched-switch-next! ctx)
        (begin
          (if (and popped (pair? (cdr popped)))
              (%fjs-wake-all! (cdr popped)))
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k (if empty? 'empty (cons 'res (car popped))))))))

(define (%fjs-park-timeout-cont! raw-k js info)
  (let* ((ctx (%current-wctx))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (lock (%fjs-lock js))
         (popped #f)
         (empty? #f)
         (parked? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (set! popped (%fjs-pop-locked! js))
    (cond
      (popped #!void)
      ((fx= (%fxatom-load-acq (%fjs-pending js)) 0)
       (set! empty? #t))
      (else
       (let ((cell (cons entry #f))
             (t (%fjs-wtail js)))
         (if t
             (set-cdr! t cell)
             (%fjs-whead-set! js cell))
         (%fjs-wtail-set! js cell)
         (set! parked? #t))))
    (%spin-unlock! lock)
    (if (not parked?)
        (begin
          (if (and popped (pair? (cdr popped)))
              (%fjs-wake-all! (cdr popped)))
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k (if empty? 'empty (cons 'res (car popped)))))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (not (fx= prev 3))
                      (%fjs-unlink-entry! js entry))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (if (fx= prev 3) #t 'timeout)))))))))

(define (fiber-join-set-join-next! js #!optional (done-val #!eof))
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-join-next!: expected fiber-join-set" js))
  (let ((lock (%fjs-lock js)))
    (let loop ()
      (let ((popped #f)
            (empty? #f))
        (%spin-lock! lock)
        (set! popped (%fjs-pop-locked! js))
        (if (and (not popped) (fx= (%fxatom-load-acq (%fjs-pending js)) 0))
            (set! empty? #t))
        (%spin-unlock! lock)
        (cond
          (popped
           (let ((res (car popped))
                 (woken (cdr popped)))
             (if (pair? woken) (%fjs-wake-all! woken))
             (if (eq? (car res) 'ok)
                 (cdr res)
                 (raise (cdr res)))))
          (empty? done-val)
          ((%worker-ctx? (%carrier-wctx))
           (let ((r (##continuation-capture %fjs-park-cont! js)))
             (cond
               ((eq? r 'empty) done-val)
               ((and (pair? r) (eq? (car r) 'res))
                (let ((res (cdr r)))
                  (if (eq? (car res) 'ok)
                      (cdr res)
                      (raise (cdr res)))))
               (else (loop)))))
          (else
           (thread-yield!)
           (loop)))))))

(define (fiber-join-set-join-next-timeout! js timeout-secs
                                           #!optional (done-val #!eof) (timeout-val #f))
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-join-next-timeout!: expected fiber-join-set" js))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-join-set-join-next-timeout!: expected non-negative real timeout" timeout-secs))
  (let ((lock (%fjs-lock js))
        (deadline (if (= timeout-secs 0) 0.0 (+ (real-time) timeout-secs))))
    (let loop ()
      (let ((popped #f)
            (empty? #f))
        (%spin-lock! lock)
        (set! popped (%fjs-pop-locked! js))
        (if (and (not popped) (fx= (%fxatom-load-acq (%fjs-pending js)) 0))
            (set! empty? #t))
        (%spin-unlock! lock)
        (cond
          (popped
           (let ((res (car popped))
                 (woken (cdr popped)))
             (if (pair? woken) (%fjs-wake-all! woken))
             (if (eq? (car res) 'ok)
                 (cdr res)
                 (raise (cdr res)))))
          (empty? done-val)
          ((= timeout-secs 0) timeout-val)
          ((<= (- deadline (real-time)) 0.0) timeout-val)
          ((%worker-ctx? (%carrier-wctx))
           (let* ((entry (vector (%make-fxatom 0) #f 'timeout))
                  (tbox (cons #f #f))
                  (info (vector entry deadline tbox))
                  (r (##continuation-capture %fjs-park-timeout-cont! js info)))
             (if (car tbox)
                 (begin
                   (%timer-cancel! (car tbox))
                   (set-car! tbox #f)))
             (cond
               ((eq? r 'empty) done-val)
               ((eq? r 'timeout)
                (%fjs-unlink-entry! js entry)
                timeout-val)
               ((and (pair? r) (eq? (car r) 'res))
                (let ((res (cdr r)))
                  (if (eq? (car res) 'ok)
                      (cdr res)
                      (raise (cdr res)))))
               (else (loop)))))
          (else
           (thread-yield!)
           (loop)))))))

(define (fiber-join-set-abort-all! js)
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-abort-all!: expected fiber-join-set" js))
  (fiber-cancel-token-cancel! (%fjs-cancel-tok js))
  (let ((sentinel (list 'fjs-done)))
    (let drain ()
      (let ((r (with-exception-catcher
                (lambda (_) 'ignored)
                (lambda () (fiber-join-set-join-next! js sentinel)))))
        (if (not (eq? r sentinel))
            (drain)))))
  #!void)

;; Drain all remaining tasks in `js` in completion order, returning a list of
;; all results (including #f), re-raising on task failure, or returning
;; `timeout-val` if optional relative `timeout-secs` expires first.
(define (fiber-join-set-join-all! js #!optional (timeout-secs #f) (timeout-val #f))
  (if (not (fiber-join-set? js))
      (error "fiber-join-set-join-all!: expected fiber-join-set" js))
  (if (and timeout-secs (or (not (real? timeout-secs)) (< timeout-secs 0)))
      (error "fiber-join-set-join-all!: expected non-negative real timeout or #f" timeout-secs))
  (let ((deadline (if timeout-secs (+ (real-time) timeout-secs) #f))
        (done-sent (list 'fjs-all-done))
        (to-sent (list 'fjs-all-to)))
    (let loop ((rev-acc '()))
      (let ((batch (fiber-join-set-drain-ready! js)))
        (let ((next-acc
               (let push ((bs batch) (a rev-acc))
                 (if (pair? bs)
                     (push (cdr bs) (cons (car bs) a))
                     a))))
          (cond
            ((fx= (%fxatom-load-acq (%fjs-pending js)) 0)
             (reverse next-acc))
            (deadline
             (let ((rem (- deadline (real-time))))
               (if (<= rem 0.0)
                   timeout-val
                   (let ((v (fiber-join-set-join-next-timeout! js rem done-sent to-sent)))
                     (cond
                       ((eq? v done-sent) (reverse next-acc))
                       ((eq? v to-sent) timeout-val)
                       (else (loop (cons v next-acc))))))))
            (else
             (let ((v (fiber-join-set-join-next! js done-sent)))
               (if (eq? v done-sent)
                   (reverse next-acc)
                   (loop (cons v next-acc)))))))))))

(define (with-fiber-join-set proc)
  (if (not (procedure? proc))
      (error "with-fiber-join-set: expected procedure" proc))
  (let ((js (make-fiber-join-set)))
    (with-finally
     (lambda () (proc js))
     (lambda () (fiber-join-set-abort-all! js)))))

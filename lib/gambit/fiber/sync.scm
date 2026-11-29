;;;============================================================================

;;; File: "sync.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Structured Async Tasks (fiber-async / fiber-await), Lock-Free One-Shot
;;; Promise (fiber-promise), Structured Timeout Scope (with-nursery-timeout),
;;; and Structured Parallel Combinators (fiber-join-all / fiber-race).

;;;----------------------------------------------------------------------------
;;; Structured Async Tasks (Broadcast Result/Exception Handle + Select Channel)

(define-type fiber-task
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000008
  constructor: %make-fiber-task
  predicate: fiber-task?
  (state   %ftask-state)                  ;; fxatom: 0=RUNNING, 1=OK, 2=ERR
  (val     %ftask-val %ftask-val-set!)    ;; result value or captured exception
  (done-ch %ftask-done-ch))               ;; unbuffered broadcast channel closed on finish

(define (fiber-async thunk #!optional (nursery #f))
  (if (not (procedure? thunk))
      (error "fiber-async: expected procedure" thunk))
  (if (and nursery (not (nursery? nursery)))
      (error "fiber-async: expected nursery or #f" nursery))
  (let* ((done-ch (make-fiber-channel 0))
         (state (%make-fxatom 0))
         (task (%make-fiber-task state #f done-ch)))
    (fiber-spawn
     (lambda ()
       (let ((ok? #f)
             (out #f))
         (with-exception-catcher
          (lambda (e)
            (%ftask-val-set! task e)
            (%fxatom-set-seq! state 2)
            (fiber-channel-close! done-ch)
            (if nursery (raise e)))
          (lambda ()
            (set! out (thunk))
            (set! ok? #t)))
         (if ok?
             (begin
               (%ftask-val-set! task out)
               (%fxatom-set-seq! state 1)
               (fiber-channel-close! done-ch)))))
     nursery)
    task))

(define (fiber-task-done? task)
  (if (not (fiber-task? task))
      (error "fiber-task-done?: expected fiber-task" task))
  (not (fx= (%fxatom-load-acq (%ftask-state task)) 0)))

(define (fiber-task-channel task)
  (if (not (fiber-task? task))
      (error "fiber-task-channel: expected fiber-task" task))
  (%ftask-done-ch task))

(define (fiber-await task)
  (if (not (fiber-task? task))
      (error "fiber-await: expected fiber-task" task))
  (let ((st (%fxatom-load-acq (%ftask-state task))))
    (if (fx= st 0)
        (begin
          (fiber-recv! (%ftask-done-ch task))
          (set! st (%fxatom-load-acq (%ftask-state task)))))
    (if (fx= st 1)
        (%ftask-val task)
        (raise (%ftask-val task)))))

;;;----------------------------------------------------------------------------
;;; Lock-Free One-Shot Fiber Promise (Multi-Producer CAS + Broadcast Await)
;;;
;;; State encoding:
;;;   0 = PENDING, 1 = WRITING (unique CAS winner), 2 = FULFILLED_OK, 3 = FULFILLED_ERR

(define-type fiber-promise
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000E
  constructor: %make-fiber-promise
  predicate: fiber-promise?
  (state   %fprom-state)
  (val     %fprom-val %fprom-val-set!)
  (done-ch %fprom-done-ch))

(define (make-fiber-promise)
  (%make-fiber-promise (%make-fxatom 0) #f (make-fiber-channel 0)))

(define (fiber-promise-fulfilled? p)
  (if (not (fiber-promise? p))
      (error "fiber-promise-fulfilled?: expected fiber-promise" p))
  (fx>= (%fxatom-load-acq (%fprom-state p)) 2))

(define (fiber-promise-channel p)
  (if (not (fiber-promise? p))
      (error "fiber-promise-channel: expected fiber-promise" p))
  (%fprom-done-ch p))

(define (fiber-promise-deliver! p val)
  (if (not (fiber-promise? p))
      (error "fiber-promise-deliver!: expected fiber-promise" p))
  (let ((st (%fprom-state p)))
    (if (fx= (%fxatom-cas-seq! st 0 1) 0)
        (begin
          (%fprom-val-set! p val)
          (%fxatom-set-seq! st 2)
          (fiber-channel-close! (%fprom-done-ch p))
          #t)
        #f)))

(define (fiber-promise-fail! p exc)
  (if (not (fiber-promise? p))
      (error "fiber-promise-fail!: expected fiber-promise" p))
  (let ((st (%fprom-state p)))
    (if (fx= (%fxatom-cas-seq! st 0 1) 0)
        (begin
          (%fprom-val-set! p exc)
          (%fxatom-set-seq! st 3)
          (fiber-channel-close! (%fprom-done-ch p))
          #t)
        #f)))

(define (fiber-promise-await p)
  (if (not (fiber-promise? p))
      (error "fiber-promise-await: expected fiber-promise" p))
  (let ((st (%fxatom-load-acq (%fprom-state p))))
    (if (fx< st 2)
        (begin
          (fiber-recv! (%fprom-done-ch p))
          (set! st (%fxatom-load-acq (%fprom-state p)))))
    (if (fx= st 2)
        (%fprom-val p)
        (raise (%fprom-val p)))))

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

(define (fiber-ticker-stop! tk)
  (if (not (fiber-ticker? tk))
      (error "fiber-ticker-stop!: expected fiber-ticker" tk))
  (if (fx= (%fxatom-cas-seq! (%ftick-stopped tk) 0 1) 0)
      (begin
        (fiber-channel-close! (%ftick-stop-ch tk))
        (fiber-channel-close! (%ftick-ch tk))))
  #!void)

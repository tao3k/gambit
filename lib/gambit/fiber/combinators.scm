;;;============================================================================

;;; File: "combinators.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Timeout Scopes, Parallel Combinators (join-all/race/map/for-each) & Periodic Ticker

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
;;;============================================================================

;;;============================================================================

;;; File: "smp_srfi226_conformance.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Multi-core SMP SRFI 226 conformance, concurrent GCxSATB stress,
;;; composable stream suspension, official PR #14 marks semantics, fluids,
;;; and lock-free one-shot continuation linearizability test.

(import (except (scheme base)
                call-with-current-continuation
                call/cc
                dynamic-wind
                with-exception-handler
                guard
                raise
                raise-continuable
                make-parameter
                parameterize)
        (scheme write)
        (srfi 226)
        (srfi 230))

(define (check label expected actual)
  (if (not (equal? expected actual))
      (begin
        (display "FAIL ") (display label)
        (display " expected=") (write expected)
        (display " actual=") (write actual)
        (newline)
        (exit 1))))

;;;----------------------------------------------------------------------------
;;; 1. Official SRFI 226 PR #14 & Composable Streams (for-each->stream)

(define stream-null (make-promise '()))
(define (stream-null? s) (null? (force s)))
(define (stream-car s) (force (car (force s))))
(define (stream-cdr s) (cdr (force s)))
(define-syntax stream-cons
  (syntax-rules ()
    ((stream-cons a b)
     (make-promise (cons (delay a) (delay (force b)))))))

(define (for-each->stream seq)
  (delay
    (force
     (reset
      (for-each
       (lambda (el)
         (shift next (stream-cons el (next))))
       seq)
      stream-null))))

(define (stream->list s)
  (if (stream-null? s)
      '()
      (cons (stream-car s) (stream->list (stream-cdr s)))))

(check "composable-stream" '(1 2 3 4 5) (stream->list (for-each->stream '(1 2 3 4 5))))

(let ((p (make-parameter 'init))
      (captured #f))
  (parameterize ((p 'outer))
    (call-with-continuation-prompt
     (lambda ()
       (call-with-composable-continuation (lambda (k) (set! captured k)))
       (p))))
  (check "pr14-param-marks" '(init inner)
         (list (captured)
               (parameterize ((p 'inner)) (captured)))))

;;;----------------------------------------------------------------------------
;;; 2. Fluids + Dynamic-Wind + Parameterization Interaction

(define-fluid f-acc 0)
(define-thread-fluid tf-tag 'main)

(check "fluid-ops"
       '(0 5 100 5)
       (list f-acc
             (begin (set! f-acc 5) f-acc)
             (fluid-let ((f-acc 100)) f-acc)
             f-acc))

;;;----------------------------------------------------------------------------
;;; 3. 4-Core SMP Multi-Thread Prompt, Marks, Fluid & GCxSATB Stress

(define (run-worker wid iters)
  (fluid-let ((tf-tag wid))
    (let ((tag (make-continuation-prompt-tag wid))
          (mk (make-continuation-mark-key wid))
          (sum 0))
      (let loop ((i 0))
        (if (< i iters)
            (begin
              ;; Exercise deep marks + composable continuations + minor/major GC churn
              (let* ((v (call-with-continuation-prompt
                         (lambda ()
                           (with-continuation-mark mk i
                             (+ (call-with-composable-continuation
                                 (lambda (k)
                                   (let ((m (continuation-mark-set-first #f mk #f tag))
                                         (junk (make-vector 32 i)))
                                     (+ (k 1) (k 2) (vector-ref junk 0) (if (eqv? m i) 0 100000))))
                                 tag)
                                10)))
                         tag))
                     ;; Exercise call-in-initial-continuation + exception memoization
                     (p (delay (if (= (modulo i 17) 0) (raise i) (* i 2))))
                     (pv (guard (c ((uncaught-exception-condition? c)
                                    (uncaught-exception-condition-reason c)))
                           (force p))))
                (set! sum (+ sum v pv (if (eqv? tf-tag wid) 0 999999))))
              (loop (+ i 1)))
            sum)))))

(let* ((nthreads 4)
       (iters 150)
       (expected-per-worker
        (let loop ((i 0) (acc 0))
          (if (< i iters)
              (let ((v (+ 11 12 i 10))
                    (pv (if (= (modulo i 17) 0) i (* i 2))))
                (loop (+ i 1) (+ acc v pv)))
              acc)))
       (threads
        (let loop ((w 0) (acc '()))
          (if (< w nthreads)
              (loop (+ w 1)
                    (cons (thread-start! (make-thread (lambda () (run-worker w iters)) w))
                          acc))
              (reverse acc))))
       (results (map thread-join! threads)))
  (for-each
   (lambda (r) (check "smp-worker-sum" expected-per-worker r))
   results))

;;;----------------------------------------------------------------------------
;;; 4. Lock-Free Cross-Thread One-Shot Continuation Race (Linearizability)
;;; Exactly ONE of 4 competing threads must win the CAS; the other 3 MUST
;;; receive consumed-continuation-error (zero double-resume, zero zombies).

(let ((rounds 40))
  (let rloop ((r 0))
    (if (< r rounds)
        (let* ((captured #f)
               (wins (make-atomic-fxbox 0))
               (consumed-errs (make-atomic-fxbox 0))
               (start-gate (make-atomic-fxbox 0)))
          (call-with-continuation-prompt
           (lambda ()
             (let ((x (srfi/226#call/1cc (lambda (k) (set! captured k) 'captured))))
               (if (not (eq? x 'captured))
                   (atomic-fxbox+/fetch! wins 1)))))
          (let* ((racers
                  (let loop ((i 0) (acc '()))
                    (if (< i 4)
                        (loop (+ i 1)
                              (cons
                               (thread-start!
                                (make-thread
                                 (lambda ()
                                   (let spin ()
                                     (if (= (atomic-fxbox-ref start-gate) 0)
                                         (begin (thread-yield!) (spin))))
                                   (call-with-continuation-prompt
                                    (lambda ()
                                      (guard (c ((srfi/226#consumed-continuation-error? c)
                                                 (atomic-fxbox+/fetch! consumed-errs 1)))
                                        (captured 'go)))))))
                               acc))
                        acc))))
            ;; Open gate for all 4 racers simultaneously
            (atomic-fxbox-set! start-gate 1)
            (for-each thread-join! racers)
            (check "oneshot-exact-1-winner" 1 (atomic-fxbox-ref wins))
            (check "oneshot-exact-3-consumed" 3 (atomic-fxbox-ref consumed-errs)))
          (rloop (+ r 1))))))

;;;----------------------------------------------------------------------------
;;; 5. Interrupt Deferral & Delivery Across Threads

(let* ((fired (make-atomic-fxbox 0))
       (mtx (make-mutex 'intr))
       (cv (make-condition-variable 'intr-cv))
       (entered #f)
       (proceed #f)
       (t (thread-start!
           (make-thread
            (lambda ()
              (with-interrupts-disabled
               (mutex-lock! mtx)
               (set! entered #t)
               (condition-variable-signal! cv)
               (let wait ()
                 (if (not proceed)
                     (begin
                       (mutex-unlock! mtx cv)
                       (mutex-lock! mtx)
                       (wait))))
               (mutex-unlock! mtx)
               ;; Interrupt must NOT have run while interrupts are disabled
               (check "intr-deferred" 0 (atomic-fxbox-ref fired)))
              ;; Wait briefly for interrupt delivery after leaving disabled section
              (let loop ((n 0))
                (if (and (< n 50) (= (atomic-fxbox-ref fired) 0))
                    (begin (thread-yield!) (loop (+ n 1)))))
              (atomic-fxbox-ref fired))))))
  (mutex-lock! mtx)
  (let wait ()
    (if (not entered)
        (begin
          (mutex-unlock! mtx cv)
          (mutex-lock! mtx)
          (wait))))
  (mutex-unlock! mtx)
  (thread-interrupt! t (lambda () (atomic-fxbox+/fetch! fired 1)))
  (mutex-lock! mtx)
  (set! proceed #t)
  (condition-variable-signal! cv)
  (mutex-unlock! mtx)
  (check "intr-delivered-after-enable" 1 (thread-join! t)))

;;;----------------------------------------------------------------------------
;;; 6. Terminated Thread Closure & Still-Payload Reclamation (Even While
;;;    SRFI 226 `thread` Handle Remains Retained by Caller)

(let ((base-still #f))
  (let wave ((w 1))
    (if (<= w 6)
        (let* ((big-payload (##make-u8vector 32768 (modulo w 251)))
               (t (thread-start!
                   (make-thread
                    (lambda ()
                      (+ (##u8vector-ref big-payload 0)
                         (##u8vector-ref big-payload 32767))))))
               (res (thread-join! t)))
          ;; Keep `t` live across GC: terminated thread MUST have severed its
          ;; native gthread/thunk closure so `big-payload` is reclaimed!
          (set! big-payload #f)
          (##gc)
          (##gc)
          (let ((cur-still (inexact->exact
                            (round (##f64vector-ref (##process-statistics) 19)))))
            (if (= w 2) (set! base-still cur-still))
            (if (= w 6)
                (check "terminated-thread-zero-still-leak"
                       #t
                       (and (thread? t)
                            (= res (* 2 (modulo w 251)))
                            (<= (- cur-still base-still) 32768)))))
          (wave (+ w 1))))))

(display "SMP_SRFI226_CONFORMANCE_PASS\n")

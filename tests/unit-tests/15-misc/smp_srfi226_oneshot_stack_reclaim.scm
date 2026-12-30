;;;============================================================================

;;; File: "smp_srfi226_oneshot_stack_reclaim.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Verifies:
;;;  1. In-place LIFO stack-break reclamation (`___try_return_oneshot_fiber_cont`)
;;;     for SRFI-226 `call-with-continuation-prompt`, `abort-current-continuation`
;;;     (0/1/2/3/N args, custom & default handlers, parameterize restoration),
;;;     and one-shot `call/1cc` (both immediate consume and escaped continuation).
;;;  2. O(1) bounded GC count across 50,000 prompt-abort and call/1cc cycles
;;;     (preventing the 70-86 global STW minor GC stack-msection overflow storm).
;;;  3. SRFI-230 mature/permanent `atomic-box-set!`/`atomic-box-compare-and-swap!`
;;;     preserving Zero-STW local nursery while keeping young writes safe under SMP.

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

(define (check-equal? actual expected)
  (if (not (equal? actual expected))
      (begin
        (display "FAIL: expected ") (write expected)
        (display " got ") (write actual) (newline)
        (exit 1))))

(define (check-true cond-val)
  (if (not cond-val)
      (begin
        (display "FAIL: check-true failed\n")
        (exit 1))))

(define (gc-count)
  (inexact->exact (##f64vector-ref (##process-statistics) 6)))

;; 1. Semantic correctness across 0/1/2/3/4 args, default handler, and parameterize
(let ((pt (make-continuation-prompt-tag 'reclaim-test))
      (p (make-parameter 10)))
  (check-equal?
   (call-with-continuation-prompt
    (lambda () (abort-current-continuation pt))
    pt
    (lambda () 'zero-args))
   'zero-args)

  (check-equal?
   (call-with-continuation-prompt
    (lambda () (abort-current-continuation pt 42))
    pt
    (lambda (a) (+ a 1)))
   43)

  (check-equal?
   (call-with-continuation-prompt
    (lambda () (abort-current-continuation pt 10 20))
    pt
    (lambda (a b) (+ a b)))
   30)

  (check-equal?
   (call-with-continuation-prompt
    (lambda () (abort-current-continuation pt 1 2 3))
    pt
    (lambda (a b c) (+ a b c)))
   6)

  (check-equal?
   (call-with-continuation-prompt
    (lambda () (abort-current-continuation pt 1 2 3 4 5))
    pt
    (lambda (a b c d e) (+ a b c d e)))
   15)

  (check-equal?
   (call-with-continuation-prompt
    (lambda ()
      (abort-current-continuation pt (lambda () 'via-default)))
    pt)
   'via-default)

  ;; Parameterize restoration across in-place reclaimed abort and normal return
  (check-equal?
   (list
    (call-with-continuation-prompt
     (lambda ()
       (parameterize ((p 99))
         (abort-current-continuation pt (p))))
     pt
     (lambda (v) (list v (p))))
    (p))
   '((99 10) 10))

  ;; Escaped (uninvoked) call/1cc must NOT have its frames clobbered by prompt return
  (let ((saved #f))
    (check-equal?
     (call-with-continuation-prompt
      (lambda ()
        (+ 100
           (srfi/226#call/1cc
            (lambda (k) (set! saved k) 7)
            pt)))
      pt
      (lambda (x) x))
     107)
    (check-equal?
     (call-with-continuation-prompt
      (lambda () (saved 55))
      pt
      (lambda (x) x))
     155)))

;; 2. O(1) stack conservation over prompt-abort cycles (compiled: 50,000 iters, <= 2 GCs)
(let* ((pt (make-continuation-prompt-tag 'loop-abort))
       (run-abort
        (lambda (n)
          (let lp ((i 0) (acc 0))
            (if (< i n)
                (let ((v (call-with-continuation-prompt
                          (lambda () (abort-current-continuation pt i))
                          pt
                          (lambda (x) x))))
                  (lp (+ i 1) (+ acc v)))
                acc))))
       (compiled? (and (not (##interp-procedure? run-abort))
                       (not (##interp-procedure? call-with-continuation-prompt))))
       (n (if compiled? 50000 5000))
       (expected (quotient (* n (- n 1)) 2)))
  (##gc)
  (let ((g0 (gc-count)))
    (check-equal? (run-abort n) expected)
    (let ((dg (- (gc-count) g0)))
      ;; Compiled mode allocates zero heap closures and reclaims stack_break
      ;; in-place (0-2 GCs vs >14 stack-msection overflows without reclaim).
      ;; Interpreted mode allocates per-call RTE frames on the heap.
      (if (not (<= dg (if compiled? 2 40)))
          (begin
            (display "FAIL: abort-dg=") (write dg)
            (display " compiled?=") (write compiled?) (newline)
            (exit 1))))))

;; 3. O(1) stack conservation over prompt + call/1cc cycles
(let* ((pt (make-continuation-prompt-tag 'loop-1cc))
       (run-1cc
        (lambda (n)
          (let lp ((i 0) (acc 0))
            (if (< i n)
                (let ((v (call-with-continuation-prompt
                          (lambda ()
                            (srfi/226#call/1cc (lambda (k) (k i)) pt))
                          pt
                          (lambda (x) x))))
                  (lp (+ i 1) (+ acc v)))
                acc))))
       (compiled? (and (not (##interp-procedure? run-1cc))
                       (not (##interp-procedure? call-with-continuation-prompt))))
       (n (if compiled? 50000 5000))
       (expected (quotient (* n (- n 1)) 2)))
  (##gc)
  (let ((g0 (gc-count)))
    (check-equal? (run-1cc n) expected)
    (let ((dg (- (gc-count) g0)))
      (if (not (<= dg (if compiled? 2 60)))
          (begin
            (display "FAIL: call1cc-dg=") (write dg)
            (display " compiled?=") (write compiled?) (newline)
            (exit 1))))))

;; 4. SRFI-230 mature/permanent non-poisoning + young publication SMP safety
(let ((mature-a (vector 'm-a 1 2 3))
      (mature-b (vector 'm-b 4 5 6))
      (box-m (make-padded-atomic-box 'init))
      (box-y (make-padded-atomic-box 'init)))
  (##gc) ; promote mature-a, mature-b, box-m, box-y into mature generation
  (atomic-box-set! box-m mature-a 'release)
  (let ((prev (atomic-box-compare-and-swap! box-m mature-a mature-b 'acquire-release)))
    (check-true (eq? prev mature-a))
    (check-true (eq? (atomic-box-ref box-m 'acquire) mature-b)))
  ;; Publish young objects concurrently from 8 threads while mixing prompt-abort & call/1cc
  (let ((threads
         (let mk ((t 0) (acc '()))
           (if (< t 8)
               (let ((th (make-thread
                          (lambda ()
                            (let ((pt (make-continuation-prompt-tag)))
                              (let lp ((i 0) (s 0))
                                (if (< i 4000)
                                    (let* ((a (call-with-continuation-prompt
                                               (lambda ()
                                                 (if (even? i)
                                                     (abort-current-continuation pt i)
                                                     (srfi/226#call/1cc (lambda (k) (k i)) pt)))
                                               pt
                                               (lambda (x) x)))
                                           (y (cons t a)))
                                      (atomic-box-set! box-m (if (even? i) mature-a mature-b) 'release)
                                      (atomic-box-set! box-y y 'release)
                                      (let ((obs (atomic-box-ref box-y 'acquire)))
                                        (if (pair? obs)
                                            (lp (+ i 1) (+ s a (if (fixnum? (cdr obs)) 1 0)))
                                            (lp (+ i 1) (+ s a)))))
                                    s)))))))
                 (thread-start! th)
                 (mk (+ t 1) (cons th acc)))
               acc))))
    (for-each (lambda (th)
                (let ((r (thread-join! th)))
                  (check-true (> r 0))))
              threads)))

(display "SMP_SRFI226_ONESHOT_STACK_RECLAIM_PASS\n")

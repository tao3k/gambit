;;;============================================================================

;;; File: "test.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Official SRFI 226 (Control Features) Library & 15-Sublibrary Test Suite.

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
        (srfi 226 prompt)
        (srfi 226 continuation)
        (srfi 226 shift-reset)
        (srfi 226 inspection)
        (srfi 226 continuation-mark)
        (srfi 226 parameter)
        (srfi 226 fluid)
        (srfi 226 call-in-initial-continuation)
        (srfi 226 promise)
        (srfi 226 exception)
        (srfi 226 condition)
        (srfi 226 time)
        (srfi 226 thread)
        (srfi 226 thread-local)
        (srfi 226 interrupt)
        (_test))

(test-begin "srfi-226")

;;; 1. Prompts & Continuation Violations
(define t1 (make-continuation-prompt-tag 't1))
(test-assert (continuation-prompt-tag? t1))
(test-assert (continuation-prompt-tag? (default-continuation-prompt-tag)))
(test-assert (continuation-prompt-available? (default-continuation-prompt-tag)))
(test-assert (not (continuation-prompt-available? t1)))

(test-equal
 42
 (guard (c ((continuation-violation? c)
            (if (eq? (continuation-violation-prompt-tag c) t1) 42 0)))
   (abort-current-continuation t1)))

(test-equal
 12
 (call-with-continuation-prompt
  (lambda ()
    (+ 1 (abort-current-continuation t1 10 2)))
  t1
  +))

;;; 2. Composable, Non-Composable & Shift/Reset
(test-equal
 '(4 5 9 17 25)
 (list (+ 1 (reset 3))
       (+ 1 (reset (* 2 (shift k 4))))
       (+ 1 (reset (* 2 (shift k (k 4)))))
       (+ 1 (reset (* 2 (shift k (k (k 4))))))
       (+ 1 (reset (* 2 (shift k1 (* 3 (shift k2 (k1 (k2 4))))))))))

(test-equal
 '((1 3 5) . 11)
 (let ((res '()))
   (define (put! x) (set! res (cons x res)))
   (define val
     (call-with-continuation-prompt
      (lambda ()
        (+ 1 (call-with-composable-continuation
              (lambda (k)
                (call-with-continuation-barrier
                 (lambda ()
                   (dynamic-wind
                    (lambda () (put! 1))
                    (lambda () (put! (k 2)) 10)
                    (lambda () (put! 5)))))))))))
   (cons (reverse res) val)))

;;; 3. Continuation Barriers & Inspection
(test-equal
 'barrier-blocked
 (call-with-continuation-prompt
  (lambda ()
    (call-with-current-continuation
     (lambda (k)
       (guard (c ((continuation-violation? c) 'barrier-blocked))
         (call-with-continuation-barrier
          (lambda ()
            (call-with-composable-continuation (lambda (ck) (ck 1)))))))))
  (default-continuation-prompt-tag)))

(test-equal
 '(#t #t #t #f)
 (call-with-continuation-prompt
  (lambda ()
    (let ((nc (call-with-current-continuation (lambda (k) k)))
          (cc (call-with-composable-continuation (lambda (k) k))))
      (list (continuation? nc)
            (non-composable-continuation? nc)
            (continuation? cc)
            (non-composable-continuation? cc))))))

;;; 4. Tail-Preserving Continuation Marks
(define mk1 (make-continuation-mark-key 'mk1))
(define mk2 (make-continuation-mark-key 'mk2))
(test-assert (continuation-mark-key? mk1))

(test-equal
 '((v2) (w1))
 (with-continuation-mark mk1 'v1
   (with-continuation-mark mk1 'v2
     (with-continuation-mark mk2 'w1
       (list (continuation-mark-set->list #f mk1)
             (continuation-mark-set->list #f mk2))))))

(test-equal
 #t
 (with-continuation-mark mk1 #t
   (with-exception-handler
    (lambda (e) #f)
    (lambda ()
      (call-with-immediate-continuation-mark mk1 values)))))

;;; 5. Parameterizations & PR #14 (Marks Semantics)
(define p1 (make-parameter 1))
(test-assert (parameter? p1))
(test-assert (parameterization? (current-parameterization)))

(test-equal
 '(1 3)
 (let ((c #f))
   (parameterize ((p1 2))
     (call-with-continuation-prompt
      (lambda ()
        (call-with-composable-continuation
         (lambda (k) (set! c k)))
        (p1))))
   (list (c)
         (parameterize ((p1 3)) (c)))))

;;; 6. Fluids (Variable Transformers)
(define-fluid fl-x 10)
(define-fluid fl-fn +)
(define-fluidified fl-p1 p1)
(test-equal '(10 42 99 42 7)
            (list fl-x
                  (begin (set! fl-x 42) fl-x)
                  (fluid-let ((fl-x 99)) fl-x)
                  fl-x
                  (fl-fn 3 4)))
(test-equal 777 (let ((fl-x 777)) fl-x))
(test-equal 123 (parameterize (((fluid-parameter fl-x) 123)) fl-x))
(test-equal '(10 20)
            (fluid-let* ((fl-x 10) (fl-p1 (+ fl-x 10)))
              (list fl-x fl-p1)))

;;; 7. Initial Continuations, Promises & Exceptions
(test-equal
 42
 (guard (c ((uncaught-exception-condition? c)
            (uncaught-exception-condition-reason c)))
   (call-in-initial-continuation (lambda () (raise 42)))))

(test-equal
 51
 (with-exception-handler
  (lambda (exc)
    (if (uncaught-exception-condition? exc)
        (uncaught-exception-condition-reason exc)
        (raise-continuable exc)))
  (lambda ()
    (+ 9 (force (delay (raise 42)))))))

(test-equal
 1000
 (force (delay (abort-current-continuation (default-continuation-prompt-tag)
                 (lambda () 1000)))))

;;; 8. Threads, Thread-Locals, Mutexes, Condition Variables & Interrupts
(define tl1 (make-thread-local 'init #t))
(test-assert (thread-local? tl1))
(test-assert (time? (current-time)))
(test-assert (thread? (current-thread)))

(let* ((mtx (make-mutex 'm))
       (cv (make-condition-variable 'cv))
       (ready #f))
  (test-assert (mutex? mtx))
  (test-assert (condition-variable? cv))
  (tlset! tl1 'parent-val)
  (let ((thr (make-thread
              (lambda ()
                (let ((inherited (tlref tl1)))
                  (tlset! tl1 'child-val)
                  (mutex-lock! mtx)
                  (set! ready #t)
                  (condition-variable-signal! cv)
                  (mutex-unlock! mtx)
                  (list inherited (tlref tl1)))))))
    (thread-start! thr)
    (mutex-lock! mtx)
    (let loop ()
      (if (not ready)
          (begin
            (mutex-unlock! mtx cv)
            (mutex-lock! mtx)
            (loop))))
    (mutex-unlock! mtx)
    (test-equal '(parent-val child-val) (thread-join! thr))
    (test-equal 'parent-val (tlref tl1))))

(test-equal
 '(0 1 2 0 1 0)
 (let ((a (current-interrupt-level)))
   (with-interrupts-disabled
    (let ((b (current-interrupt-level)))
      (with-interrupts-disabled
       (let ((c (current-interrupt-level)))
         (with-interrupts-enabled
          (let ((d (current-interrupt-level)))
            (disable-interrupts!)
            (let ((e (current-interrupt-level)))
              (enable-interrupts!)
              (list a b c d e (current-interrupt-level)))))))))))

;;; One-shot composable underflow reclaim & poisoned-break chain unwind tests
(let ((pt (make-continuation-prompt-tag 'oneshot-chain)))
  ;; 1. Repeated 5000-iteration O(1) tail-call composable 1cc cycle
  (test-equal
   5000
   (let lp ((i 0) (acc 0))
     (if (< i 5000)
         (let ((v (call-with-continuation-prompt
                   (lambda ()
                     (+ 1 (srfi/226#call-with-one-shot-composable-continuation
                           (lambda (k) (k i))
                           pt)))
                   pt)))
           (if (not (= v (+ i 2)))
               (error "bad composable chain result" v i))
           (lp (+ i 1) (+ acc 1)))
         acc)))

  ;; 2. Non-tail composable 1cc invocation (+ 2 (k i)) => (+ 1 (+ 2 (+ 1 10))) = 14
  (test-equal
   14
   (call-with-continuation-prompt
    (lambda ()
      (+ 1 (srfi/226#call-with-one-shot-composable-continuation
            (lambda (k) (+ 2 (k 10)))
            pt)))
    pt))

  ;; 3. Escaped unconsumed 1-shot composable continuation MUST NOT be poisoned
  (let ((escaped
         (call-with-continuation-prompt
          (lambda ()
            (+ 10 (srfi/226#call-with-one-shot-composable-continuation
                   (lambda (k)
                     (abort-current-continuation pt k))
                   pt)))
          pt
          (lambda (x) x))))
    (test-equal 52 (escaped 42)))

  ;; 4. Escaped unconsumed 1-shot via normal return out of prompt
  (let ((holder #f))
    (call-with-continuation-prompt
     (lambda ()
       (+ 5 (srfi/226#call-with-one-shot-composable-continuation
             (lambda (k) (set! holder k) 100)
             pt)))
     pt)
    (test-equal 12 (holder 7)))

  ;; 5. Promoted multi-shot composable continuation MUST NOT be poisoned
  (let ((promoted #f))
    (test-equal
     22
     (call-with-continuation-prompt
      (lambda ()
        (+ 1 (srfi/226#call-with-one-shot-composable-continuation
              (lambda (k)
                (srfi/226#promote-one-shot-continuation! k)
                (set! promoted k)
                (k 20))
              pt)))
      pt))
    (test-equal '(11 21 31)
                (list (promoted 10) (promoted 20) (promoted 30))))

  ;; 6. Nested live capture inside 1-shot composable replay MUST remain intact
  (let ((inner-k #f))
    (test-equal
     103
     (call-with-continuation-prompt
      (lambda ()
        (let ((x (srfi/226#call-with-one-shot-composable-continuation
                  (lambda (k) (k 100))
                  pt)))
          (+ 1 (if inner-k
                   x
                   (srfi/226#call-with-one-shot-composable-continuation
                    (lambda (k2) (set! inner-k k2) (+ x 1))
                    pt)))))
      pt))
    ;; inner-k captures both inner `(+ 1 [])` and enclosing underflow `(+ 1 [])` => 50 + 2 = 52
    (test-equal 52 (inner-k 50)))

  ;; 7. Abort out of 1-shot composable replay
  (test-equal
   'aborted-replay
   (call-with-continuation-prompt
    (lambda ()
      (let ((v (srfi/226#call-with-one-shot-composable-continuation
                (lambda (k) (k 'trigger))
                pt)))
        (if (eq? v 'trigger)
            (abort-current-continuation pt 'aborted-replay)
            v)))
    pt
    (lambda (x) x)))

  ;; 8. Double-invoke consumed error preserves exact continuation identity
  (let ((saved-k #f))
    (call-with-continuation-prompt
     (lambda ()
       (+ 1 (srfi/226#call-with-one-shot-composable-continuation
             (lambda (k) (set! saved-k k) (k 3))
             pt)))
     pt)
    (test-assert
     (call-with-current-continuation
      (lambda (esc)
        (with-exception-handler
         (lambda (e)
           (esc (and (srfi/226#consumed-continuation-error? e)
                     (eq? (srfi/226#consumed-continuation-error-continuation e) saved-k))))
         (lambda () (saved-k 99) #f)))))))

(test-end)

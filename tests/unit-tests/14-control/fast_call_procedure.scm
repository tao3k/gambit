(include "#.scm")

;; Without (extended-bindings), these are calls of the procedure ##fast-call.

(define (two a b) (list a b))
(define (closure x) (lambda (a b c d) (list x a b c d)))
(define (count-down n a b c)
  (if (= n 0) (list a b c) (##fast-call count-down (- n 1) a b c)))

(test-equal '() (##fast-call list))
(test-equal '(1) (##fast-call list 1))
(test-equal '(1 2) (##fast-call list 1 2))
(test-equal '(1 2 3) (##fast-call list 1 2 3))
(test-equal '(1 2 3 4) (##fast-call list 1 2 3 4))
(test-equal '(1 2 3 4 5 6 7) (##fast-call list 1 2 3 4 5 6 7))
(test-equal '(0 1 2 3 4) (##fast-call (closure 0) 1 2 3 4))
(test-equal '(1 2 3) (##fast-call ##fast-call ##fast-call list 1 2 3))
(test-equal '(1 2 3) (apply ##fast-call (list list 1 2 3)))
(test-equal '(1 2 3) (eval '(##fast-call list 1 2 3)))
(test-equal '(1 2 3) (count-down 100000 1 2 3))

(test-error-tail wrong-number-of-arguments-exception? (##fast-call two 1))
(test-error-tail wrong-number-of-arguments-exception? (##fast-call two 1 2 3))

(cond-expand
 ((compilation-target js)
  (test-error-tail nonprocedure-operator-exception? (##fast-call 5))
  (test-error-tail nonprocedure-operator-exception? (##fast-call 5 1 2 3 4)))
 (else))

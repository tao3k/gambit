(include "#.scm")

(test-eqv 1 (##fxmax 1))
(test-eqv 22 (##fxmax 1 11 22))
(test-eqv 11 (##fxmax 1 11 -22))

;; not constant, so that the compiler has to inline the calls
(define x 1)
(define y 11)
(define z -22)
(test-eqv 1 (##fxmax x))
(test-eqv 11 (##fxmax x y))
(test-eqv 11 (##fxmax x y z))
(test-eqv 11 (##fxmax y z x))
(test-eqv 11 (##fxmax z x y))
(test-eqv 11 (##fxmax x x z y))

(test-eqv 1 (fxmax 1))
(test-eqv 22 (fxmax 1 11 22))
(test-eqv 11 (fxmax 1 11 -22))

(test-error-tail wrong-number-of-arguments-exception? (fxmax))

(test-error-tail type-exception? (fxmax 1/2))
(test-error-tail type-exception? (fxmax 0.))
(test-error-tail type-exception? (fxmax .5))

(include "#.scm")

(test-eqv 1 (##fxmin 1))
(test-eqv 1 (##fxmin 1 11 22))
(test-eqv -22 (##fxmin 1 11 -22))

;; not constant, so that the compiler has to inline the calls
(define x 1)
(define y 11)
(define z -22)
(test-eqv 1 (##fxmin x))
(test-eqv 1 (##fxmin x y))
(test-eqv -22 (##fxmin x y z))
(test-eqv -22 (##fxmin y z x))
(test-eqv -22 (##fxmin z x y))
(test-eqv -22 (##fxmin x x z y))

(test-eqv 1 (fxmin 1))
(test-eqv 1 (fxmin 1 11 22))
(test-eqv -22 (fxmin 1 11 -22))

(test-error-tail wrong-number-of-arguments-exception? (fxmin))

(test-error-tail type-exception? (fxmin 1/2))
(test-error-tail type-exception? (fxmin 0.))
(test-error-tail type-exception? (fxmin .5))

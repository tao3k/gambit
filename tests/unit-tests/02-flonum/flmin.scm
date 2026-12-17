(include "#.scm")

(test-eqv -inf.0 (##flmin +inf.0 -inf.0))
(test-eqv  0.0   (##flmin -0.0 0.0))
(test-eqv  0.0   (##flmin 0.0))
(test-eqv  0.0   (##flmin 0.0 1.5))
(test-eqv -1.5   (##flmin 2.0 -1.5 0.5))
(test-eqv -3.0   (##flmin -3.0 2.0 1.5))

;; not constant, so that the compiler has to inline the calls
(define x 1.5)
(define y 11.5)
(define z -22.5)
(test-eqv 1.5 (##flmin x))
(test-eqv 1.5 (##flmin x y))
(test-eqv -22.5 (##flmin x y z))
(test-eqv -22.5 (##flmin y z x))
(test-eqv -22.5 (##flmin z x y))
(test-eqv -22.5 (##flmin x x z y))

(test-eqv -inf.0 (flmin +inf.0 -inf.0))
(test-eqv  0.0   (flmin -0.0 0.0))
(test-eqv  0.0   (flmin 0.0))
(test-eqv  0.0   (flmin 0.0 1.5))
(test-eqv -1.5   (flmin 2.0 -1.5 0.5))
(test-eqv -3.0   (flmin -3.0 2.0 1.5))

(test-error-tail wrong-number-of-arguments-exception? (flmin))

(test-error-tail type-exception? (flmin 1 1.0))
(test-error-tail type-exception? (flmin 1.0 1))
(test-error-tail type-exception? (flmin 1/2))


(define-prim&proc (fl+* (x flonum)
                        (y flonum)
                        (z flonum))
  (cond ((or (not (flfinite? x))
             (not (flfinite? y))
             (flzero? x)
             (flzero? y))
         ;; If one of x or y is not finite, then the answer is
         ;; infinite or NaN, as determined by the floating-point
         ;; operations.
         ;; If x or y is a signed zero, and the other is finite,
         ;; then the product will be a zero with the correct sign,
         ;; and the sum will be correct, even if z is a signed zero.
         (fl+ (fl* x y) z))
        ;; x and y are both finite and both nonzero
        ((flzero? z)
         ;; It doesn't matter whether z is +0. or -0.
         ;; this expression gives the same result as the
         ;; computation in the next cond clause.
         (fl* x y))
        ;; z is nonzero
        ((flfinite? z)
          (let ((x (exact x))
                (y (exact y))
                (z (exact z)))
            ;; if (+ (* x y) z) is zero, i.e., z = -(x*y), then
            ;; the result calculated here will be +0., which is correct.
            (inexact (+ (* x y) z))))
        (else
         ;; x and y are finite, so adding (* x y) to the
         ;; non-finite z is just z.
         z)))

(define-prim (##flabs x))
(define-prim (##iflabs x))

(define-prim-flonum (flabs x)
  (##flabs x))

(define-prim (##flnumerator x)
  (if (##flzero? x)
      x
      (##exact->inexact (##numerator (##flonum->exact x)))))

(define-prim (##iflnumerator x)
  (##flnumerator))

(define-prim-flonum (flnumerator x)
  (if (macro-flonum-rational? x)
      (##flnumerator x)
      (##fail-check-rational 1 flnumerator x)))

(define-prim (##fldenominator x)
  (##exact->inexact (##denominator (##flonum->exact x))))

(define-prim (##ifldenominator x)
  (##fldenominator x))

(define-prim-flonum (fldenominator x)
  (if (macro-flonum-rational? x)
      (##fldenominator x)
      (##fail-check-rational 1 fldenominator x)))

(define-prim (##flfloor x))
(define-prim (##iflfloor x))

(define-prim-flonum (flfloor x)
  (##flfloor x))

(define-prim (##flceiling x))
(define-prim (##iflceiling x))

(define-prim-flonum (flceiling x)
  (##flceiling x))

(define-prim (##fltruncate x))
(define-prim (##ifltruncate x))

(define-prim-flonum (fltruncate x)
  (##fltruncate x))

(define-prim (##flround x))
(define-prim (##iflround x))

(define-prim-flonum (flround x)
  (##flround x))

(define-prim (##flscalbn x n))
(define-prim (##iflscalbn x n))

(define-prim (flscalbn x n)
  (macro-force-vars (x n)
    (macro-check-flonum x 1 (flscalbn x n)
      (macro-check-fixnum n 2 (flscalbn x n)
        (##flscalbn x n)))))

(define-prim (##flilogb x))
(define-prim (##iflilogb x))

(define-prim-flonum (flilogb x)
  (##flilogb x))

(define-prim (##flexp x))
(define-prim (##iflexp x))

(define-prim-flonum (flexp x)
  (##flexp x))

(define-prim (##flexpm1 x))
(define-prim (##iflexpm1 x))

(define-prim-flonum (flexpm1 x)
  (##flexpm1 x))

(define-prim (##fllog x #!optional (y (macro-absent-obj)))
  (if (##eq? y (macro-absent-obj))
      (##fllog x)
      (##fllog x y)))

(define-prim (##ifllog x #!optional (y (macro-absent-obj)))
  (if (##eq? y (macro-absent-obj))
      (##ifllog x)
      (##ifllog x y)))

(define-prim (fllog x #!optional (y (macro-absent-obj)))
  (macro-force-vars (x y)
    (macro-check-flonum x 1 (fllog x y)
      (if (##eq? y (macro-absent-obj))
          (##fllog x)
          (macro-check-flonum y 2 (fllog x y)
            (##fllog x y))))))

(define-prim (##fllog1p x))
(define-prim (##ifllog1p x))

(define-prim-flonum (fllog1p x)
  (##fllog1p x))

(define-prim (##flsin x))
(define-prim (##iflsin x)
  (##flsin x))

(define-prim-flonum (flsin x)
  (##flsin x))

(define-prim (##flcos x))
(define-prim (##iflcos x))

(define-prim-flonum (flcos x)
  (##flcos x))

(define-prim (##fltan x))
(define-prim (##ifltan x))

(define-prim-flonum (fltan x)
  (##fltan x))

(define-prim (##flasin x))
(define-prim (##iflasin x))

(define-prim-flonum (flasin x)
  (##flasin x))

(define-prim (##flacos x))
(define-prim (##iflacos x))

(define-prim-flonum (flacos x)
  (##flacos x))

(define-prim (##flatan x #!optional (y (macro-absent-obj)))
  (if (##eq? y (macro-absent-obj))
      (##flatan x)
      (##flatan x y)))

(define-prim (##iflatan x #!optional (y (macro-absent-obj)))
  (if (##eq? y (macro-absent-obj))
      (##iflatan x)
      (##iflatan x y)))

(define-prim (flatan x #!optional (y (macro-absent-obj)))
  (macro-force-vars (x y)
    (macro-check-flonum x 1 (flatan x y)
      (if (##eq? y (macro-absent-obj))
          (##flatan x)
          (macro-check-flonum y 2 (flatan x y)
            (##flatan x y))))))

(define-prim (##flsinh x))
(define-prim (##iflsinh x))

(define-prim-flonum (flsinh x)
  (##flsinh x))

(define-prim (##flcosh x))
(define-prim (##iflcosh x))

(define-prim-flonum (flcosh x)
  (##flcosh x))

(define-prim (##fltanh x))
(define-prim (##ifltanh x))

(define-prim-flonum (fltanh x)
  (##fltanh x))

(define-prim (##flasinh x))
(define-prim (##iflasinh x))

(define-prim-flonum (flasinh x)
  (##flasinh x))

(define-prim (##flacosh x))
(define-prim (##iflacosh x))

(define-prim-flonum (flacosh x)
  (##flacosh x))

(define-prim (##flatanh x))
(define-prim (##iflatanh x))

(define-prim-flonum (flatanh x)
  (##flatanh x))

(define-prim (##flexpt x y))
(define-prim (##iflexpt x y))

(define-prim-flonum (flexpt x y)
  (##flexpt x y))

(define-prim (##flsqrt x))
(define-prim (##iflsqrt x))

(define-prim-flonum (flsqrt x)
  (##flsqrt x))

(define-prim (##flsquare x))
(define-prim (##iflsquare x))

(define-prim-flonum (flsquare x)
  (##flsquare x))

(define-prim-fixnum (fixnum->flonum x)
  (##fixnum->flonum x))

(define-prim (##flcopysign x y))
(define-prim (##iflcopysign x y))

(define-prim (##flhypot x y)

  #|
  This function is from

  Functions from
  Branch Cuts for Complex Elementary Functions
  or
  Much Ado About Nothing's Sign Bit
  by W. Kahan

  Full reference:

  Kahan, W: Branch cuts for complex elementary functions; or,
  Much ado about nothing's sign bit. In Iserles, A., and Powell, M. (eds.),
  The state of the art in numerical analysis. Clarendon Press (1987) pp 165-211.

  Code to compute the constants using my computable reals package.

  (load "exact-reals")
  (define r2-exact
    (computable-sqrt (exact->computable 2)))
  (define r2p1-exact
    (computable-+ r2-exact (exact->computable 1)))
  (define r2p1
    (computable->inexact r2p1-exact))
  (define t2p1-exact
    (computable-- r2p1-exact (exact->computable (inexact->exact r2p1))))
  (define r2
    (computable->inexact r2-exact))
  (define t2p1
    (computable->inexact t2p1-exact))
  (for-each pretty-print
            `((define r2 ,r2) (define r2p1 ,r2p1) (define t2p1 ,t2p1)))
  |#

  (define r2 1.4142135623730951)
  (define r2p1 2.414213562373095)
  (define t2p1 1.2537167179050217e-16)

  (let ((x (##flabs x))
        (y (##flabs y)))

    (define (continue x y)
      (let* ((x (if (##flinfinite? y) y x))
             (t (##fl- x y)))
        (if (and (##not (##fl= x +inf.0))
                 (##not (##fl= t x)))
            (if (##fl> t y)
                (let* ((s (##fl/ x y))
                       (s (##fl+ s (##flsqrt (##fl+ (macro-inexact-+1) (##fl* s s))))))
                  (##fl+ x (##fl/ y s)))
                (let* ((s (##fl/ t y))
                       (t (##fl* (##fl+ (macro-inexact-+2) s) s))
                       (s (##fl+ r2p1
                                 (##fl+ s
                                        (##fl+ t2p1
                                               (##fl/ t
                                                      (##fl+ r2 (##flsqrt (##fl+ (macro-inexact-+2) t)))))))))
                  (##fl+ x (##fl/ y s))))
            x)))

    (if (##fl< x y)
        (continue y x)
        (continue x y))))

(define-prim (##iflhypot x y)
  (##flhypot x y))

(define-prim-flonum (flhypot x y)
  (##flhypot x y))

(define-prim (##flonum->fixnum x))
(define-prim (##iflonum->fixnum x))

(define-prim (##fixnum->flonum x))
(define-prim (##fixnum->flonum-exact? x))

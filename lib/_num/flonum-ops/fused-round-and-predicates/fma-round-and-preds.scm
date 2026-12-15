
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


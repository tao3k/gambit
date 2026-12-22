(define-prim (##log2 x y)

  ;; Assumes x is not zero and y is not 0 or 1

  (define (positive-exact-real? x)
    (and (or (##fixnum? x)
             (macro-if-bignum (##bignum? x) #f)
             (macro-if-ratnum (##ratnum? x) #f))
         (##positive? x)))

  (define (num x)
    ;; assumes x is exact real
    (if (macro-if-ratnum (##ratnum? x) #f)
        (##ratnum-numerator x)
        x))

  (define (den x)
    ;; assumes x is exact real
    (if (macro-if-ratnum (##ratnum? x) #f)
        (##ratnum-denominator x)
        1))

  (define (log-2 n)
    ;; assumes n is positive exact integer power of 2
    (##fx- (##integer-length n) 1))

  (if (and (positive-exact-real? x)
           (positive-exact-real? y)
           (##power-of-two? (num x))
           (##power-of-two? (den x))
           (##power-of-two? (num y))
           (##power-of-two? (den y)))
      (##/ (##- (log-2 (num x))
                (log-2 (den x)))
           (##- (log-2 (num y))
                (log-2 (den y))))
      (##/ (##log x) (##log y))))

(define-prim (log x #!optional (y (macro-absent-obj)))
  (macro-force-vars (x)
    (if (##eq? y (macro-absent-obj))
        (##log x)
        (macro-force-vars (y)
          (cond ((##not (##number? x))
                 (##fail-check-number 1 log x y))
                ((##not (##number? y))
                 (##fail-check-number 2 log x y))
                ((##eqv? x 0)
                 (##raise-range-exception 1 log x y))
                ((##eqv? y 0)
                 (##raise-range-exception 2 log x y))
                ((##eqv? y 1)
                 (##raise-range-exception 2 log x y))
                (else
                 (##log2 x y)))))))

(define-prim (##sin x)

  (define (type-error)
    (##fail-check-number 1 sin x))

  (macro-number-dispatch x (type-error)
    (if (##fxzero? x)
        0
        (##flsin (##fixnum->flonum x)))
    (##flsin (##exact-int->flonum x))
    (##flsin (##ratnum->flonum x))
    (##flsin x)
    (let ((real (macro-cpxnum-real x))
          (imag (macro-cpxnum-imag x)))
      (if (and (##flonum? real)
               (##flonum? imag))
          ;; fast path for flonums case
          (macro-cpxnum-make (##fl* (##flsin real) (##flcosh imag))
                             (##fl* (##flcos real) (##flsinh imag)))
          (macro-cpxnum-make (##* (##sin real) (##cosh imag))      ;; imaginary part cannot be exact zero
                             (##* (##cos real) (##sinh imag)))))))

(define-prim (sin x)
  (macro-force-vars (x)
    (##sin x)))

(define-prim (##cos x)

  (define (type-error)
    (##fail-check-number 1 cos x))

  (macro-number-dispatch x (type-error)
    (if (##fxzero? x)
        1
        (##flcos (##fixnum->flonum x)))
    (##flcos (##exact-int->flonum x))
    (##flcos (##ratnum->flonum x))
    (##flcos x)
    (let ((real (macro-cpxnum-real x))
          (imag (macro-cpxnum-imag x)))
      (if (and (##flonum? real)
               (##flonum? imag))
          ;; fast path for flonums case
          (macro-cpxnum-make (##fl* (##flcos real) (##flcosh imag))
                             (##fl- (##fl* (##flsin real) (##flsinh imag))))
          (##make-rectangular (##* (##cos real) (##cosh imag))              ;; if real is exact 0, imaginary part is exact zero
                              (##negate (##* (##sin real) (##sinh imag))))))))

(define-prim (cos x)
  (macro-force-vars (x)
    (##cos x)))

(define-prim (##tan x)

  (define (type-error)
    (##fail-check-number 1 tan x))

  (macro-number-dispatch x (type-error)
    (if (##fxzero? x)
        0
        (##fltan (##fixnum->flonum x)))
    (##fltan (##exact-int->flonum x))
    (##fltan (##ratnum->flonum x))
    (##fltan x)
    ;; ##tanh is the basic function here.
    ;; Note that multiplying a purely imaginary argument
    ;; x by +i gives a purely real result, so we apply
    ;; ##tanh to (##* +i x), not ##ctanh.
    (##* -i (##tanh (##* +i x)))))

(define-prim (tan x)
  (macro-force-vars (x)
    (##tan x)))

(define-prim (##asin x)

  (define (type-error)
    (##fail-check-number 1 asin x))

  (define (range-error)
    (##raise-range-exception 1 asin x))

  (define (real-case x)
    (if (or (##< 1 x)
            (##< x -1))
        (macro-if-cpxnum
         (##casin x)
         (range-error))
        (##flasin (##exact->inexact x))))

  (macro-number-dispatch x (type-error)
    (if (##eqv? x 0)
        0
        (real-case x))
    (real-case x)
    (real-case x)
    (real-case x)
    (##casin x)))

(define-prim (asin x)
  (macro-force-vars (x)
    (##asin x)))

(define-prim (##acos x)

  (define (type-error)
    (##fail-check-number 1 acos x))

  (define (range-error)
    (##raise-range-exception 1 acos x))

  (define (real-case x)
    (if (or (##< 1 x)
            (##< x -1))
        (macro-if-cpxnum
         (##cacos x)
         (range-error))
        (##flacos (##exact->inexact x))))

  (macro-number-dispatch x (type-error)
    (if (##eqv? x 1)
        0
        (real-case x))
    (real-case x)
    (real-case x)
    (real-case x)
    (##cacos x)))

(define-prim (acos x)
  (macro-force-vars (x)
    (##acos x)))

(define-prim (##atan x #!optional (y (macro-absent-obj)))

  (define (type-error)
    (##fail-check-number 1 atan x))

  (define (range-error)
    (##raise-range-exception 1 atan x))

  (if (##eq? y (macro-absent-obj))
      (macro-number-dispatch x (type-error)
        (if (##fxzero? x)
            0
            (##flatan (##fixnum->flonum x)))
        (##flatan (##exact-int->flonum x))
        (##flatan (##ratnum->flonum x))
        (##flatan x)
        (let ((real (macro-cpxnum-real x))
              (imag (macro-cpxnum-imag x)))
          (if (and (##eqv? real 0)
                   (or (##eqv? imag 1)
                       (##eqv? imag -1)))
              (range-error)
              (##* -i (##atanh (##* +i x))))))
      (##atan2 x y)))

(define-prim (##atan2 y x)
  (cond ((or (and (##flonum? x) (##flnan? x))
             (and (##flonum? y) (##flnan? y)))
         (macro-inexact-+nan))
        ;; No NaNs
        ((##eqv? 0 y)
         (if (##exact? x)
             (if (##negative? x)
                 (macro-inexact-+pi)
                 0)
             (if (##negative? (##flcopysign (macro-inexact-+1) x))
                 (macro-inexact-+pi)
                 (macro-inexact-+0))))
        ;; y is not exact zero
        ((eqv? x 0)                  ;; match R7RS
         (cond ((##flonum? y)
                (##flcopysign (macro-inexact-+pi/2) y))
               ((##negative? y)
                (macro-inexact--pi/2))
               (else
                (macro-inexact-+pi/2))))
        ;; neither x nor y is exact zero
        ((and (##finite? x)
              (##finite? y))
         (let ((inexact-x (##exact->inexact x))
               (inexact-y (##exact->inexact y)))
           (if (and (or (##flonum? x)
                        (##flonum-full-precision? inexact-x)
                        (##= x inexact-x))
                    (or (##flonum? y)
                        (##flonum-full-precision? inexact-y)
                        (##= y inexact-y)))
               (##flatan inexact-y inexact-x)
               ;; at least one of x or y is nonzero
               ;; and at least one of them is not a flonum
               (let* ((exact-x (##inexact->exact x))
                      (exact-y (##inexact->exact y))
                      (max-arg (##max (##abs exact-x)
                                      (##abs exact-y)))
                      (normalizer (##expt 2 (##- (##integer-length (##denominator max-arg))
                                                 (##integer-length (##numerator   max-arg))))))
                 ;; now the largest argument will be about 1.
                 (##flatan (##exact->inexact (##* normalizer exact-y))
                           (##exact->inexact (##* normalizer exact-x)))))))
        ((and (##not (##finite? x))
              (##not (##finite? y)))
         (if (##positive? x)
             (##flcopysign (macro-inexact-+pi/4) y)
             (##flcopysign (macro-inexact-+3pi/4) y)))
        ;; only one of x or y is not finite
        ((##finite? x)
         ;; y is infinite
         (##flcopysign (macro-inexact-+pi/2) y))
        ;; x is infinite
        ((##flpositive? x)
         (cond ((##flonum? y)
                (##flcopysign (macro-inexact-+0) y))
               ((##negative? y)
                (macro-inexact--0))
               (else
                (macro-inexact-+0))))
        ;; x is -inf.0
        ((##flonum? y)
         (##flcopysign (macro-inexact-+pi) y))
        ;; y is exact
        (else
         (if (##negative? y)
             (macro-inexact--pi)
             (macro-inexact-+pi)))))

(define-prim (atan x #!optional (y (macro-absent-obj)))
  (macro-force-vars (x)
    (if (##eq? y (macro-absent-obj))
        (##atan x)
        (macro-force-vars (y)
          (cond ((##not (##real? x))
                 (##fail-check-real 1 atan x y))
                ((##not (##real? y))
                 (##fail-check-real 2 atan x y))
                (else
                 (##atan2 x y)))))))

;;; Hyperbolic functions

(define-prim (##sinh x)

  (define (type-error)
    (##fail-check-number 1 sinh x))

  (macro-number-dispatch x (type-error)
    (if (##fxzero? x)
        0
        (##flsinh (##fixnum->flonum x)))
    (##flsinh (##exact-int->flonum x))
    (##flsinh (##ratnum->flonum x))
    (##flsinh x)
    (let ((real (macro-cpxnum-real x))
          (imag (macro-cpxnum-imag x)))
      (if (and (##flonum? real) (##flonum? imag))
          ;; fast path for flonum case
          (macro-cpxnum-make (##fl* (##flsinh real) (##flcos imag))
                             (##fl* (##flcosh real) (##flsin imag)))
          (macro-cpxnum-make (##* (##sinh real) (##cos imag))
                             (##* (##cosh real) (##sin imag)))))))  ;; imaginary part can't be exact 0

(define-prim (sinh x)
  (macro-force-vars (x)
    (##sinh x)))

(define-prim (##cosh x)

  (define (type-error)
    (##fail-check-number 1 cosh x))

  (macro-number-dispatch x (type-error)
    (if (##fxzero? x)
        1
        (##flcosh (##fixnum->flonum x)))
    (##flcosh (##exact-int->flonum x))
    (##flcosh (##ratnum->flonum x))
    (##flcosh x)
    (let ((real (macro-cpxnum-real x))
          (imag (macro-cpxnum-imag x)))
      (if (and (##flonum? real) (##flonum? imag))
          ;; fast path for flonum case
          (macro-cpxnum-make (##fl* (##flcosh real) (##flcos imag))
                             (##fl* (##flsinh real) (##flsin imag)))
          (##make-rectangular (##* (##cosh real) (##cos imag))
                              (##* (##sinh real) (##sin imag))))))) ;; if real is exact 0, imaginary part is exact 0

(define-prim (cosh x)
  (macro-force-vars (x)
    (##cosh x)))

(define-prim (##tanh x)

  (define (type-error)
    (##fail-check-number 1 tanh x))

  (macro-number-dispatch x (type-error)
    (if (##fxzero? x)
        0
        (##fltanh (##fixnum->flonum x)))
    (##fltanh (##exact-int->flonum x))
    (##fltanh (##ratnum->flonum x))
    (##fltanh x)
    (let ((real (macro-cpxnum-real x))
          (imag (macro-cpxnum-imag x)))
      (if (##eqv? real 0)
          ;; the argument of the next ##tan is real
          ;; (##* +i (##tan (##* -i x)))
          (macro-cpxnum-make 0 (##tan imag)) ;; imaginary part can't be exact 0
          (##ctanh x)))))

(define-prim (tanh x)
  (macro-force-vars (x)
    (##tanh x)))

;;; Inverse hyperbolic functions

(define-prim (##asinh x)

  (define (type-error)
    (##fail-check-number 1 asinh x))

  (macro-number-dispatch x (type-error)
    (if (##fxzero? x)
        0
        (##flasinh (##fixnum->flonum x)))
    (##flasinh (##exact-int->flonum x))
    (##flasinh (##ratnum->flonum x))
    (##flasinh x)
    (##casinh x)))

(define-prim (asinh x)
  (macro-force-vars (x)
    (##asinh x)))

(define-prim (##acosh x)

  (define (type-error)
    (##fail-check-number 1 acosh x))

  (define (range-error)
    (##raise-range-exception 1 acosh x))

  (define (real-case x)
    (if (##< x 1)
        (macro-if-cpxnum
         (##cacosh x)
         (range-error))
        (##flacosh (##exact->inexact x))))

  (macro-number-dispatch x (type-error)
    (if (##fx= x 1)
        0
        (real-case x))
    (real-case x)
    (real-case x)
    (real-case x)
    (##cacosh x)))

(define-prim (acosh x)
  (macro-force-vars (x)
    (##acosh x)))

(define-prim (##atanh x)

  (define (type-error)
    (##fail-check-number 1 atanh x))

  (define (range-error)
    (##raise-range-exception 1 atanh x))

  (define (real-case x)
    (cond ((##< 1 x) ;; TODO: avoid calling real-case in non-tail position
           (##negate (real-case (##negate x))))
          ((##< x -1)
           (macro-if-cpxnum
            (macro-cpxnum-make  ;; imaginary part is not exact 0
             (##fl/ (if (or (##exact? x)
                            (not (##fl= x (##fl- x (macro-inexact-+1)))))
                        (let ((x (##inexact->exact x)))
                          (##log (##+ 1 (##/ (##* 4 x)
                                             (##square (##- x 1))))))
                        (##fllog1p (##fl/ (macro-inexact-+4) x)))
                    (macro-inexact-+4))
             (macro-inexact-+pi/2))
            (range-error)))
          ((##exact? x)
           (##* (macro-inexact-+1/2) (##log (##/ (##+ 1 x) (##- 1 x)))))
          (else
           (##flatanh x))))

  (macro-number-dispatch x (type-error)
    (case x
      ((0)
       0)
      ((-1 1)
       (range-error))
      (else
       (real-case x)))
    (real-case x)
    (real-case x)
    (real-case x)
    (##catanh x)))

(define-prim (atanh x)
  (macro-force-vars (x)
    (##atanh x)))

(##define-macro (macro-make-sr s r) `(##values ,s ,r))
(##define-macro (macro-sr-s sr)     `(##values-ref ,sr 0))
(##define-macro (macro-sr-r sr)     `(##values-ref ,sr 1))

(define-prim (##sqrt x)

  (define (type-error)
    (##fail-check-number 1 sqrt x))

  (define (range-error)
    (##raise-range-exception 1 sqrt x))

  (define (exact-int-sqrt x)
    (if (##negative? x)
        (macro-if-cpxnum
         (macro-cpxnum-make 0 (nonneg-exact-int-sqrt (##negate x)))  ;; imaginary part can't be exact zero
         (range-error))
        (nonneg-exact-int-sqrt x)))

  (define (nonneg-exact-int-sqrt x)
    (let ((y (##exact-int.sqrt x)))
      (cond ((##eqv? (macro-sr-r y) 0)
             (macro-sr-s y))
            ((##not (##exact-int.< (macro-flonum-+m-max-plus-1) x))
             ;; 0 <= x <= (macro-flonum-+m-max-plus-1), can be
             ;; converted to flonum exactly so avoids double
             ;; rounding in next expression. This has a relatively
             ;; fast path for small integers.
             (##flsqrt (##exact-int->flonum x)))
            ((##not (##< (macro-sr-s y) (macro-flonum-+m-max-plus-1)))
             ;; ##exact-int->flonum uses second argument correctly
             (##exact-int->flonum (macro-sr-s y) #t))
            (else
             ;; The integer part of y does not have enough bits accuracy
             ;; to round it correctly to a flonum, so to
             ;; make sure (macro-sr-s y) is big enough in the next call we
             ;; multiply by (expt 2 (macro-flonum-m-bits-plus-1*2)),
             ;; which is somewhat extravagant;
             ;; (expt 2 (+ 1 (macro-flonum-m-bits-plus-1))) should
             ;; work fine.
             (##fl* (macro-flonum-inverse-+m-max-plus-1-inexact)
                    (exact-int-sqrt
                     (##arithmetic-shift
                      x
                      (macro-flonum-m-bits-plus-1*2))))))))

  (define (ratnum-sqrt x)
    (if (##negative? x)
        (macro-if-cpxnum
         (macro-cpxnum-make 0 (nonneg-ratnum-sqrt (##negate x))) ;; imaginary part can't be exact zero
         (range-error))
        (nonneg-ratnum-sqrt x)))

  (define (nonneg-ratnum-sqrt x)
    (let ((p (macro-ratnum-numerator x))
          (q (macro-ratnum-denominator x)))
      (let ((sqrt-p (##exact-int.sqrt p))
            (sqrt-q (##exact-int.sqrt q)))
        (if (and (##zero? (macro-sr-r sqrt-p))
                 (##zero? (macro-sr-r sqrt-q)))
            ;; both (abs p) and q are perfect squares and
            ;; their square roots do not have any common factors
            (macro-ratnum-make (macro-sr-s sqrt-p)
                               (macro-sr-s sqrt-q))
            (let ((inexact-x (##exact->inexact x)))
              (if (##= x inexact-x)
                  (##flsqrt inexact-x)
                  (let ((wp (##integer-length p))
                        (wq (##integer-length q)))

                    ;; for IEEE 754 double precision, we need at least
                    ;; 53 or 54 (I can't seem to work it out) of the
                    ;; leading bits of (sqrt (/ p q)).  Here we get
                    ;; about 64 leading bits.  We just shift p (either
                    ;; right or left) until it is about 128 bits longer
                    ;; than q (shift must be even), then take the
                    ;; integer square root of the result.

                    (let* ((shift
                            (##fxarithmetic-shift-left
                             (##fxarithmetic-shift-right
                              (##fx- 128 (##fx- wp wq))
                              1)
                             1))
                           (leading-bits
                            (macro-sr-s
                             (##exact-int.sqrt
                              (##quotient
                               (##arithmetic-shift p shift)
                               q))))
                           (pre-rounded-result
                            (if (##fxnegative? shift)
                                (##arithmetic-shift
                                 leading-bits
                                 (##fx-
                                  (##fxarithmetic-shift-right
                                   shift
                                   1)))
                                (##ratnum.normalize
                                 leading-bits
                                 (##arithmetic-shift
                                  1
                                  (##fxarithmetic-shift-right
                                   shift
                                   1))))))
                      (if (##ratnum? pre-rounded-result)
                          (##ratnum->flonum pre-rounded-result #t)
                          (##exact-int->flonum  pre-rounded-result #t))))))))))

  (macro-number-dispatch x (type-error)
    (exact-int-sqrt x)
    (exact-int-sqrt x)
    (ratnum-sqrt x)
    (if (##flnegative? x)
        (macro-if-cpxnum
         (macro-cpxnum-make 0 (##flsqrt (##fl- x)))  ;; imaginary part is not exact zero
         (range-error))
        (##flsqrt x))
    (let ((real (##real-part x))
          (imag (##imag-part x)))
      (or (and (##exact? real)
               (##exact? imag)
               (let ((discriminant (##sqrt (##+ (##* real real)
                                                (##* imag imag)))))
                 (and (##exact? discriminant)
                      (let ((result-real (##sqrt (##/ (##+ real discriminant) 2))))
                        (and (##exact? result-real)
                             (macro-cpxnum-make result-real (##/ imag (##* 2 result-real)))))))) ;; imaginary part is not exact zero
          (##csqrt (##exact->inexact x))))))

(define-prim (sqrt x)
  (macro-force-vars (x)
    (##sqrt x)))

(define-prim (##power-of-two? n)
  ;; assumes n is a positive fixnum or bignum
  (if (macro-if-bignum (##fixnum? n) #t)
      (##fxzero? (##fxand n (##fx- n 1)))
      (##fx= (##fx+ (##first-set-bit n) 1)
             (##integer-length n))))

(define-prim (##expt x y)

  (define (type-error-on-x)
    (##fail-check-number 1 expt x y))

  (define (type-error-on-y)
    (##fail-check-number 2 expt x y))

  (define (range-error)
    (##raise-range-exception 1 expt x y))

  (define (exact-int-expt x y)

    ;; x is exact, y is an exact int

    (define (positive-int-expt x y)

      ;; x is an exact number and y is a positive exact integer

      (define (expt-aux x y)

        ;; x is an exact integer (not 0 or 1) and y is a nonzero exact integer

        (if (##eqv? y 1)
            x
            (let ((temp (##square (expt-aux x (##arithmetic-shift y -1)))))
              (if (##exact-int.odd? y)
                  (##* x temp)
                  temp))))

      (cond ((or (##eqv? x 0)
                 (##eqv? x 1))
             x)
            ((eqv? x -1)
             (if (##exact-int.odd? y)
                 -1
                 1))
            ((macro-if-ratnum (##ratnum? x) #f)
             (macro-ratnum-make
              (exact-int-expt (macro-ratnum-numerator   x) y)
              (exact-int-expt (macro-ratnum-denominator x) y)))
            (else
             (expt-aux x y))))

    (define (invert z)
      ;; z is exact
      (or (##inverse z)
          (range-error)))

    (if (##negative? y)
        (invert (positive-int-expt x (##negate y)))
        (positive-int-expt x y)))

  (define (complex-expt x y)
    (macro-if-cpxnum
     (if (and (##flonum? y)
              (##fl= y (macro-inexact-+1/2)))
         ;; complex sqrt gives a more accurate value
         ;; than the general formula
         (##inexact (##sqrt x))
         (##exp (##* (##log x) y)))
     (range-error)))

  (define (flonum-exact-int-expt x y)
    ;; x is a flonum, y is a nonzero exact-int
    (cond
     ;; The fast path
     ((##exact-int->flonum-exact? y)
      (flexpt x (inexact y)))
     ;; singular cases
     ((flnan? x)         x)
     ((flzero? x)
      (if (positive? y)
          (if (odd? y) x 0.)
          (if (odd? y) (fl/ x) +inf.0)))
     ((fl= (flabs x) 1.) (if (odd? y) x 1.))
     ;; extremely large exponents
     ((or (<= y (- (expt 2 63)))
          (<= (expt 2 63) y))
      ;; Only extreme values (+/- 0, infty) are possible
      ;; in IEEE double precision.
      ;; for future reference
      ;; (nextafter 1. +inf.0) => 1.0000000000000002
      ;; (nextafter 1. +.0   ) =>  .9999999999999999
      (if (eq? (fl< 1. (flabs x)) (positive? y))
          ;; result is an infinity
          (if (and (odd? y) (flnegative? x)) -inf.0 +inf.0)
          ;; result is a zero
          (if (and (odd? y) (flnegative? x)) -0. +0.)))
     (else
      (let* ((abs-big-y
              ;; remove the lowest 12 bits of (abs y)
              (arithmetic-shift (arithmetic-shift (abs y) -12) 12))
             (big-part-of-y
              (if (negative? y)
                  (- abs-big-y)
                  abs-big-y))
             (rest-of-y
              (- y big-part-of-y)))
        ;; y = big-part-of-y + rest-of-y, both terms on right are nonzero
        ;; because (abs y) <= 2^63 and it can't be converted exactly to a flonum,
        ;; so there are more than 53 upper bits of y.
        ;; big-part-of-y and rest-of-y can be converted to flonum without roundoff error.
        ;; y, big-part-of-y, and rest-of-y have the same sign, so the following
        ;; product is not an infinity times a zero.
        (fl* (flexpt x (inexact big-part-of-y))
             (flexpt x (inexact rest-of-y)))))))

  (define (ratnum-expt x y)
    ;; x is exact, y is ratnum
    (cond ((##eqv? x 0)
           (if (##negative? y)
               (range-error)
               0))
          ((##eqv? x 1)
           1)
          ((##negative? x)
           (macro-if-cpxnum
            ;; We'll do some nice multiples of angles of pi carefully
            (case (macro-ratnum-denominator y)
              ((2)
               (##* (##expt (##negate x) y)
                    (case (##modulo (macro-ratnum-numerator y) 4)
                      ((1)
                       (macro-cpxnum-+i))
                      (else ;; (3)
                       (macro-cpxnum--i)))))
              ((3)
               (##* (##expt (##negate x) y)
                    (case (##modulo (macro-ratnum-numerator y) 6)
                      ((1)
                       (macro-cpxnum-+1/2+sqrt3/2i))
                      ((2)
                       (macro-cpxnum--1/2+sqrt3/2i))
                      ((4)
                       (macro-cpxnum--1/2-sqrt3/2i))
                      (else ;; (5)
                       (macro-cpxnum-+1/2-sqrt3/2i)))))
              ((6)
               (##* (##expt (##negate x) y)
                    (case (##modulo (macro-ratnum-numerator y) 12)
                      ((1)
                       (macro-cpxnum-+sqrt3/2+1/2i))
                      ((5)
                       (macro-cpxnum--sqrt3/2+1/2i))
                      ((7)
                       (macro-cpxnum--sqrt3/2-1/2i))
                      (else ;; (11)
                       (macro-cpxnum-+sqrt3/2-1/2i)))))
              ;; otherwise, we punt
              (else
               (ratnum-complex-expt x y)))
            (range-error)))
          ((macro-exact-int? x)
           (let* ((y-den (macro-ratnum-denominator y))
                  (temp (##exact-int.nth-root x y-den)))
             (if (##= x (exact-int-expt temp y-den))
                 (exact-int-expt temp (macro-ratnum-numerator y))
                 (##flexpt (##exact-int->flonum x)
                           (##ratnum->flonum y)))))
          (else
           ;; x is a ratnum
           (let ((x-num (macro-ratnum-numerator   x))
                 (x-den (macro-ratnum-denominator x))
                 (y-num (macro-ratnum-numerator   y))
                 (y-den (macro-ratnum-denominator y)))
             (let ((temp-num (##exact-int.nth-root x-num y-den)))
               (if (##= (exact-int-expt temp-num y-den) x-num)
                   (let ((temp-den (##exact-int.nth-root x-den y-den)))
                     (if (##= (exact-int-expt temp-den y-den) x-den)
                         (exact-int-expt (macro-ratnum-make temp-num temp-den)
                                         y-num)
                         (##flexpt (##ratnum->flonum x)
                                   (##ratnum->flonum y))))
                   (##flexpt (##ratnum->flonum x)
                             (##ratnum->flonum y))))))))

  (define (ratnum-complex-expt x y)

    ;; y is ratnum, x is negative exact or complex

    (define (exact-dyadic-root? x n)
      (and (##exact? x)
           (or (and (##fxzero? n) x)
               (exact-dyadic-root? (##sqrt x)
                                   (##fx- n 1)))))

    (or (and (##power-of-two? (macro-ratnum-denominator y))
             (or (and (##eqv? (macro-ratnum-denominator y) 2)
                      (##eqv? (macro-ratnum-numerator y) 1)
                      (##sqrt x))
                 (let ((root? (exact-dyadic-root? x (##first-set-bit (macro-ratnum-denominator y)))))
                   (and root?
                        (##expt root? (macro-ratnum-numerator y))))))
        (complex-expt x y)))

  (macro-number-dispatch y (type-error-on-y)

    (macro-number-dispatch x (type-error-on-x) ;; y a fixnum
      (if (##fx= y 0)
          1
          (exact-int-expt x y))
      (if (##fx= y 0)
          1
          (exact-int-expt x y))
      (if (##fx= y 0)
          1
          (exact-int-expt x y))
      (if (##fx= y 0)
          1
          (flonum-exact-int-expt x y))
      (cond ((##fx= y 0)
             1)
            ((##fx= y 1)
             x)
            ((##exact? x)
             (exact-int-expt x y))
            (else
             (complex-expt x y))))

    (macro-number-dispatch x (type-error-on-x) ;; y a bignum
      (exact-int-expt x y)
      (exact-int-expt x y)
      (exact-int-expt x y)
      (flonum-exact-int-expt x y)
      (if (##exact? x)
          (exact-int-expt x y)
          (complex-expt x y)))

    (macro-number-dispatch x (type-error-on-x) ;; y a ratnum
      (ratnum-expt x y)
      (ratnum-expt x y)
      (ratnum-expt x y)
      (cond ((##flnan? x)
             x)
            ((##flnegative? x)
             (macro-if-cpxnum
              (if (##eqv? 2 (macro-ratnum-denominator y))
                  (let ((magnitude (##flexpt (##fl- x) (##ratnum->flonum y))))
                    (if (##eqv? 1 (##modulo (macro-ratnum-numerator y) 4))
                        ;; multiple of i
                        (macro-cpxnum-make 0 magnitude)            ;; imaginary part is not exact 0
                        ;; multiple of -i
                        (macro-cpxnum-make 0 (##fl- magnitude))))  ;; imaginary part is not exact 0
                  (complex-expt x y))
              (range-error)))
            (else
             (##flexpt x (##ratnum->flonum y))))
      (ratnum-complex-expt x y))

    (macro-number-dispatch x (type-error-on-x) ;; y a flonum
      (cond ((##eqv? x 1)
             1)
            ((##flnan? y)
             y)
            ((##eqv? x 0)
             (if (##flnegative? y)
                 (range-error)
                 (macro-inexact-+0)))
            ((or (##fxpositive? x)
                 (macro-flonum-int? y))
             (##flexpt (##fixnum->flonum x) y))
            (else
             (complex-expt x y)))
      (cond ((##flnan? y)
             y)
            ((or (##positive? x)
                 (macro-flonum-int? y))
             (##flexpt (##exact-int->flonum x) y))
            (else
             (complex-expt x y)))
      (cond ((##flnan? y)
             y)
            ((or (##positive? x)
                 (macro-flonum-int? y))
             (##flexpt (##ratnum->flonum x) y))
            (else
             (complex-expt x y)))
      (cond ((##flzero? y)
             (macro-inexact-+1))
            ((##fl= x (macro-inexact-+1))
             (macro-inexact-+1))
            ((##flnan? x)
             x)
            ((##flnan? y)
             y)
            ((or (##flpositive? x)
                 (macro-flonum-int? y))
             (##flexpt x y))
            (else
             (complex-expt x y)))
      (cond ((##flnan? y)
             y)
            (else
             (complex-expt x y))))

    (macro-number-dispatch x (type-error-on-x)  ;; y a cpxnum
      (if (##eqv? x 0)
          (let ((real (##real-part y)))
            (if (##positive? real)
                0
                ;; If we call (complex-expt 0 y),
                ;; we'll try to take (##log 0) in complex-expt,
                ;; so we raise the exception here.
                (range-error)))
          (complex-expt x y))
      (complex-expt x y)
      (complex-expt x y)
      (complex-expt x y)
      (complex-expt x y))))


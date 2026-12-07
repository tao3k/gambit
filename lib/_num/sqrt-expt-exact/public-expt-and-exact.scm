
(define-prim (expt x y)
  (macro-force-vars (x y)
    (##expt x y)))

(define-prim (##make-rectangular x y)
  (let ((real (##real-part x))
        (imag (##real-part y)))
    (if (##eqv? imag 0)
        real
        (macro-if-cpxnum
         (macro-cpxnum-make real imag)
         (##raise-range-exception 2 make-rectangular x y)))))

(define-prim (make-rectangular x y)
  (macro-force-vars (x y)
    (cond ((##not (##real? x))
           (##fail-check-real 1 make-rectangular x y))
          ((##not (##real? y))
           (##fail-check-real 2 make-rectangular x y))
          (else
           (##make-rectangular x y)))))

(define-prim (##make-polar x y)
  (##declare (mostly-flonum-fixnum))
  (cond ((##not (##real? x))
         (##fail-check-real 1 make-polar x y))
        ((##not (##real? y))
         (##fail-check-real 2 make-polar x y))
        (else
         (let ((real-x (##real-part x))
               (real-y (##real-part y)))
           (##make-rectangular (##* real-x (##cos real-y))
                               (##* real-x (##sin real-y)))))))

(define-prim (make-polar x y)
  (macro-force-vars (x y)
    (##make-polar x y)))

(define-prim (##real-part x)
  (macro-number-dispatch x x
    x x x x (macro-cpxnum-real x)))

(define-prim (real-part x)

  (define (type-error)
    (##fail-check-number 1 real-part x))

  (macro-force-vars (x)
    (macro-number-dispatch x (type-error)
      x x x x (macro-cpxnum-real x))))

(define-prim (##imag-part x)
  (macro-number-dispatch x 0
    0 0 0 0 (macro-cpxnum-imag x)))

(define-prim (imag-part x)

  (define (type-error)
    (##fail-check-number 1 imag-part x))

  (macro-force-vars (x)
    (macro-number-dispatch x (type-error)
      0 0 0 0 (macro-cpxnum-imag x))))

(define-prim (##magnitude x)

  (define (type-error)
    (##fail-check-number 1 magnitude x))

  (macro-number-dispatch x (type-error)
    (if (##fxnegative? x) (##negate x) x)
    (if (##bignum.negative? x) (##negate x) x)
    (if (##exact-int.negative? (macro-ratnum-numerator x))
        (macro-ratnum-make (##negate (macro-ratnum-numerator x))
                           (macro-ratnum-denominator x))
        x)
    (##flabs x)
    (let ((real (macro-cpxnum-real x))
          (imag (macro-cpxnum-imag x)))
      (cond ((and (##flonum? real) (##flonum? imag))
             (##flhypot real imag))
            ;; at least one of real or imag is exact
            ((and (##finite? real) (##finite? imag))
             (let ((possibly-exact-result
                    (##sqrt (##+ (##square (##inexact->exact real))
                                 (##square (##inexact->exact imag))))))
               (if (or (##flonum? real) (##flonum? imag))
                   (##exact->inexact possibly-exact-result)
                   possibly-exact-result)))
            ;; at least one of real or imag is not finite
            ((or (##infinite? real) (##infinite? imag))
             +inf.0)
            ;; At least one of real and imag is a NaN, and
            ;; if real or imag is a flonum then it is a NaN.
            ((##flonum? real)
             real)
            (else
             imag)))))

(define-prim (magnitude x)
  (macro-force-vars (x)
    (##magnitude x)))

(define-prim (##angle x)

  (define (type-error)
    (##fail-check-number 1 angle x))

  (macro-number-dispatch x (type-error)
    (if (##fxnegative? x)
        (macro-inexact-+pi)
        0)
    (if (##bignum.negative? x)
        (macro-inexact-+pi)
        0)
    (if (##negative? (macro-ratnum-numerator x))
        (macro-inexact-+pi)
        0)
    (if (##flnegative? (##flcopysign (macro-inexact-+1) x))
        (macro-inexact-+pi)
        (macro-inexact-+0))
    (##atan2 (macro-cpxnum-imag x) (macro-cpxnum-real x))))

(define-prim (angle x)
  (macro-force-vars (x)
    (##angle x)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; exact->inexact, inexact->exact

(define-prim (##exact->inexact x)

  (define (type-error)
    (##fail-check-number 1 exact->inexact x))

  (macro-number-dispatch x (type-error)
    (##fixnum->flonum x)
    (##exact-int->flonum x)
    (##ratnum->flonum x)
    x
    (macro-cpxnum-make (##exact->inexact (macro-cpxnum-real x))  ;; the imaginary part cannot be exact 0
                       (##exact->inexact (macro-cpxnum-imag x)))))

(define-prim (exact->inexact x)
  (macro-force-vars (x)
    (##exact->inexact x)))

(define-prim (##inexact x)

  (define (type-error)
    (##fail-check-number 1 inexact x))

  (macro-number-dispatch x (type-error)
    (##fixnum->flonum x)
    (##exact-int->flonum x)
    (##ratnum->flonum x)
    x
    (macro-cpxnum-make (##inexact (macro-cpxnum-real x))  ;; the imaginary part cannot be exact 0
                       (##inexact (macro-cpxnum-imag x)))))

(define-prim (inexact x)
  (macro-force-vars (x)
    (##inexact x)))

(define-prim (##inexact->exact x)

  (define (type-error)
    (##fail-check-number 1 inexact->exact x))

  (define (range-error)
    (##raise-range-exception 1 inexact->exact x))

  (macro-number-dispatch x (type-error)
    x
    x
    x
    (if (macro-flonum-rational? x)
        (##flonum->exact x)
        (range-error))
    (let ((real (macro-cpxnum-real x))
          (imag (macro-cpxnum-imag x)))
      (if (and (macro-noncpxnum-rational? real)
               (macro-noncpxnum-rational? imag))
          (##make-rectangular (##inexact->exact real)
                              (##inexact->exact imag))
          (range-error)))))

(define-prim (inexact->exact x)
  (macro-force-vars (x)
    (##inexact->exact x)))

(define-prim (##exact x)

  (define (type-error)
    (##fail-check-number 1 exact x))

  (define (range-error)
    (##raise-range-exception 1 exact x))

  (macro-number-dispatch x (type-error)
    x
    x
    x
    (if (macro-flonum-rational? x)
        (##flonum->exact x)
        (range-error))
    (let ((real (macro-cpxnum-real x))
          (imag (macro-cpxnum-imag x)))
      (if (and (macro-noncpxnum-rational? real)
               (macro-noncpxnum-rational? imag))
          (##make-rectangular (##exact real)
                              (##exact imag))
          (range-error)))))

(define-prim (exact x)
  (macro-force-vars (x)
    (##exact x)))


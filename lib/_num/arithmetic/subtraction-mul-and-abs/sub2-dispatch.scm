
(define-prim (##-2 x y)

  (##define-macro (type-error-on-x) `'(1))
  (##define-macro (type-error-on-y) `'(2))
  (##define-macro (fixnum-overflow) `#f)

  (define (int-rat int rat)
    (macro-ratnum-make
     (##- (##* (macro-ratnum-denominator rat)
               int)
          (macro-ratnum-numerator rat))
     (macro-ratnum-denominator rat)))

  (define (rat-int rat int)
    (macro-ratnum-make
     (##- (macro-ratnum-numerator rat)
          (##* (macro-ratnum-denominator rat)
               int))
     (macro-ratnum-denominator rat)))

  (define (flo-exact_real flo real)
    (if (or (##flinfinite? flo)
            (##flnan? flo))
        flo
        (let ((inexact-real (##inexact real)))
          (cond ((##flzero? flo)
                 (##fl- inexact-real))
                ((##flonum-full-precision? inexact-real)
                 (##fl- flo inexact-real)) ;; may incur double rounding
                (else
                 (##exact->inexact (##- (##inexact->exact flo) real)))))))

  (define (exact_real-flo real flo)
    (if (or (##flinfinite? flo)
            (##flnan? flo))
        (##fl- flo)
        (let ((inexact-real (##inexact real)))
          (cond ((##flzero? flo)
                 (##fl- inexact-real))
                ((##flonum-full-precision? inexact-real)
                 (##fl- inexact-real flo)) ;; may incur double rounding
                (else
                 (##exact->inexact (##- real (##inexact->exact flo))))))))

  (macro-number-dispatch x (type-error-on-x)

    (macro-number-dispatch y (type-error-on-y) ;; x = fixnum
      (or (##fx-? x y)
          (macro-if-bignum
           (##bignum.- (##fixnum->bignum x) (##fixnum->bignum y))
           (fixnum-overflow)))
      (##bignum.- (##fixnum->bignum x) y)
      (if (##fxzero? x)
          (##negate y)
          (int-rat x y))
      (if (and (macro-special-case-exact-zero?) (##fxzero? x))
          (##fl- y)
          (##fl- (##fixnum->flonum x) y))
      (##cpxnum.- (macro-noncpxnum->cpxnum x) y))

    (macro-number-dispatch y (type-error-on-y) ;; x = bignum
      (if (##fxzero? y)
          x
          (##bignum.- x (##fixnum->bignum y)))
      (##bignum.- x y)
      (int-rat x y)
      (exact_real-flo x y)
      (##cpxnum.- (macro-noncpxnum->cpxnum x) y))

    (macro-number-dispatch y (type-error-on-y) ;; x = ratnum
      (if (##fxzero? y)
          x
          (rat-int x y))
      (rat-int x y)
      (##ratnum.- x y)
      (exact_real-flo x y)
      (##cpxnum.- (macro-noncpxnum->cpxnum x) y))

    (macro-number-dispatch y (type-error-on-y) ;; x = flonum
      (if (and (macro-special-case-exact-zero?) (##fxzero? y))
          x
          (##fl- x (##fixnum->flonum y)))
      (flo-exact_real x y)
      (flo-exact_real x y)
      (##fl- x y)
      (##cpxnum.- (macro-noncpxnum->cpxnum x) y))

    (macro-number-dispatch y (type-error-on-y) ;; x = cpxnum
      (if (and (macro-special-case-exact-zero?) (##fxzero? y))
          x
          (##cpxnum.- x (macro-noncpxnum->cpxnum y)))
      (##cpxnum.- x (macro-noncpxnum->cpxnum y))
      (##cpxnum.- x (macro-noncpxnum->cpxnum y))
      (##cpxnum.- x (macro-noncpxnum->cpxnum y))
      (##cpxnum.- x y))))


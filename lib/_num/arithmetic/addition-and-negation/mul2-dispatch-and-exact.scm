(define-prim (##*2 x y)

  (##define-macro (type-error-on-x) `'(1))
  (##define-macro (type-error-on-y) `'(2))
  (##define-macro (fixnum-overflow) `#f)

  (define (int*rat int rat)
    (let* ((num (macro-ratnum-numerator rat))
           (den (macro-ratnum-denominator rat))
           (gcd (##gcd den int))
           (result-num (##* num (##quotient int gcd)))
           (result-den (##quotient den gcd)))
      (if (##eqv? result-den 1)
          result-num
          (macro-ratnum-make result-num result-den))))

  (define (complex*real complex real)
    ;; assumes that real is not exact zero
    (declare (mostly-fixnum-flonum))
    (if (macro-special-case-exact-zero?)
        (macro-cpxnum-make
         (##* (macro-cpxnum-real complex) real)
         (##* (macro-cpxnum-imag complex) real))
        (let ((a (macro-cpxnum-real complex))
              (b (macro-cpxnum-imag complex)))
          (##make-rectangular (##- (##* a real) (##* b 0))
                              (##+ (##* a 0)    (##* b real))))))

  (define (flo*exact_real flo real)
    (if (or (##flinfinite? flo)
            (##flzero? flo))
        (if (##negative? real)
            (##fl- flo) flo)
        (let ((inexact-real (##inexact real)))
          (if (##flonum-full-precision? inexact-real)
              (##fl* flo inexact-real) ;; may incur double rounding
              (##exact->inexact (##* real (##inexact->exact flo)))))))

  (macro-number-dispatch x (type-error-on-x)

    (macro-number-dispatch y (type-error-on-y) ;; x = fixnum
      (cond ((##fx= y 0)
             0)
            ((if (##fx= y -1)
                 (##fx-? x)
                 (##fx*? x y))
             => (lambda (result) result))
            (else
             (macro-if-bignum
              (##bignum.* (##fixnum->bignum x) (##fixnum->bignum y))
              (fixnum-overflow))))
      (cond ((##fxzero? x)
             0)
            ((##fx= x 1)
             y)
            ((##fx= x -1)
             (##negate y))
            (else
             (##bignum.* (##fixnum->bignum x) y)))
      (cond ((##fxzero? x)
             0)
            ((##fx= x 1)
             y)
            ((##fx= x -1)
             (##negate y))
            (else
             (int*rat x y)))
      (cond ((and (macro-special-case-exact-zero?)
                  (##fxzero? x))
             0)
            ((##fx= x 1)
             y)
            (else
             (##fl* (##fixnum->flonum x) y)))
      (cond ((and (macro-special-case-exact-zero?)
                  (##fxzero? x))
             0)
            ((##fx= x 1)
             y)
            (else
             (complex*real y x))))

    (macro-number-dispatch y (type-error-on-y) ;; x = bignum
      (cond ((##fx= y 0)
             0)
            ((##fx= y 1)
             x)
            ((##fx= y -1)
             (##negate x))
            (else
             (##bignum.* x (##fixnum->bignum y))))
      (##bignum.* x y)
      (int*rat x y)
      (flo*exact_real y x)
      (complex*real y x))

    (macro-number-dispatch y (type-error-on-y) ;; x = ratnum
      (cond ((##fxzero? y)
             0)
            ((##fx= y 1)
             x)
            ((##fx= y -1)
             (##negate x))
            (else
             (int*rat y x)))
      (int*rat y x)
      (##ratnum.* x y)
      (flo*exact_real y x)
      (complex*real y x))

    (macro-number-dispatch y (type-error-on-y) ;; x = flonum
      (cond ((and (macro-special-case-exact-zero?) (##fxzero? y))
             0)
            ((##fx= y 1)
             x)
            (else
             (##fl* x (##fixnum->flonum y))))
      (flo*exact_real x y)
      (flo*exact_real x y)
      (##fl* x y)
      (complex*real y x))

    (macro-number-dispatch y (type-error-on-y) ;; x = cpxnum
      (cond ((and (macro-special-case-exact-zero?) (##fxzero? y))
             0)
            ((##fx= y 1)
             x)
            (else
             (complex*real x y)))
      (complex*real x y)
      (complex*real x y)
      (complex*real x y)
      (##cpxnum.* x y))))


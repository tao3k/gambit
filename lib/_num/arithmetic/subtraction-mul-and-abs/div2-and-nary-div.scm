(define-prim (##/2 x y)

  (##define-macro (type-error-on-x) `'(1))
  (##define-macro (type-error-on-y) `'(2))

  (define (divide-by-zero-error) #f)

  (define (int/rat int rat)
    (let* ((num (macro-ratnum-numerator rat))
           (den (macro-ratnum-denominator rat))
           (gcd (##gcd num int))
           (result-num (##* den (##quotient int gcd)))
           (result-den (##quotient num gcd)))
      (cond ((##eqv? result-den 1)
           result-num)
          ((##eqv? result-den -1)
           (##negate result-num))
          ((##negative? result-den)
           (macro-ratnum-make (##negate result-num) (##negate result-den)))
          (else
           (macro-ratnum-make result-num result-den)))))

  (define (rat/int rat int)
    (let* ((num (macro-ratnum-numerator rat))
           (den (macro-ratnum-denominator rat))
           (gcd (##gcd num int))
           (result-num (##quotient num gcd))
           (result-den (##* den (##quotient int gcd))))  ;; |result-den|>1
      (if (##negative? result-den)
          (macro-ratnum-make (##negate result-num) (##negate result-den))
          (macro-ratnum-make result-num result-den))))

  (define (flo/exact_real flo real)
    (if (or (##flinfinite? flo)
              (##flzero? flo))
          (if (##negative? real)
              (##fl- flo) flo)
          (let ((inexact-real (##inexact real)))
            (if (##flonum-full-precision? inexact-real)
                (##fl/ flo inexact-real) ;; may incur double rounding
                (##exact->inexact (##/ (##inexact->exact flo) real))))))

  (define (exact_real/flo real flo)
    (if (or (##flzero? flo)
            (##flinfinite? flo))
        (if (##negative? real)
            (##fl- (##fl/ flo)) (##fl/ flo))
        (let ((inexact-real (##inexact real)))
          (if (##flonum-full-precision? inexact-real)
              (##fl/ inexact-real flo) ;; may incur double rounding
              (##exact->inexact (##/ real (##inexact->exact flo)))))))

  (define (divide-exact-ints)
    (macro-if-ratnum
     (##ratnum.normalize x y)
     (let ((qr (##exact-int.div x y)))
       (if (##eqv? (macro-qr-r qr) 0)
           (macro-qr-q qr)
           (##fl/ (##exact-int->flonum x) (##exact-int->flonum y))))))

  (macro-number-dispatch y (type-error-on-y)

    (macro-number-dispatch x (type-error-on-x) ;; y = fixnum
      (cond ((##fxzero? y)
             (divide-by-zero-error))
            ((##fx= y 1)
             x)
            ((##fx= y -1)
             (##negate x))
            ((##fxzero? x)
             0)
            ((##fx= x 1)
             (##inverse y))
            (else
             (divide-exact-ints)))
      (cond ((##fxzero? y)
             (divide-by-zero-error))
            ((##fx= y 1)
             x)
            ((##fx= y -1)
             (##negate x))
            (else
             (divide-exact-ints)))
      (cond ((##fxzero? y)
             (divide-by-zero-error))
            ((##fx= y 1)
             x)
            ((##fx= y -1)
             (##negate x))
            (else
             (rat/int x y)))
      (cond ((##fxzero? y)
             (divide-by-zero-error))
            ((##fx= y 1)
             x)
            (else
             (##fl/ x (##fixnum->flonum y))))
      (cond ((##fxzero? y)
             (divide-by-zero-error))
            ((##fx= y 1)
             x)
            (else
             (##cpxnum./ x (macro-noncpxnum->cpxnum y)))))

    (macro-number-dispatch x (type-error-on-x) ;; y = bignum
      (cond ((##fxzero? x)
             0)
            ((##fx= x 1)
             (##inverse y))
            (else
             (divide-exact-ints)))
      (divide-exact-ints)
      (rat/int x y)
      (flo/exact_real x y)
      (##cpxnum./ x (macro-noncpxnum->cpxnum y)))

    (macro-number-dispatch x (type-error-on-x) ;; y = ratnum
      (cond ((##fxzero? x)
             0)
            ((##fx= x 1)
             (##inverse y))
            (else
             (int/rat x y)))
      (int/rat x y)
      (##ratnum./ x y)
      (flo/exact_real x y)
      (##cpxnum./ x (macro-noncpxnum->cpxnum y)))

    (macro-number-dispatch x (type-error-on-x) ;; y = flonum, no error possible
      (if (and (macro-special-case-exact-zero?) (##fxzero? x))
          0
          (##fl/ (##fixnum->flonum x) y))
      (exact_real/flo x y)
      (exact_real/flo x y)
      (##fl/ x y)
      (##cpxnum./ x (macro-noncpxnum->cpxnum y)))

    (macro-number-dispatch x (type-error-on-x) ;; y = cpxnum
      (##cpxnum./ (macro-noncpxnum->cpxnum x) y)
      (##cpxnum./ (macro-noncpxnum->cpxnum x) y)
      (##cpxnum./ (macro-noncpxnum->cpxnum x) y)
      (##cpxnum./ (macro-noncpxnum->cpxnum x) y)
      (##cpxnum./ x y))))

(define-prim-nary (##/ x y)
  ()
  (##inverse x)
  (##/2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (/ x y)
  ()
  (##inverse x)
  (##/2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-number)
  (##not ##raise-divide-by-zero-exception))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; abs

(define-prim (##exact-int.negative? x)
  (macro-if-bignum
   (if (##fixnum? x)
       (##fxnegative? x)
       (##bignum.negative? x))
   (##fxnegative? x)))

(define-prim (##abs x)

  (define (type-error)
    (##fail-check-real 1 abs x))

  (macro-number-dispatch x (type-error)
    (if (##fxnegative? x) (##negate x) x)
    (if (##bignum.negative? x) (##negate x) x)
    (if (##exact-int.negative? (macro-ratnum-numerator x))
        (macro-ratnum-make (##negate (macro-ratnum-numerator x))
                           (macro-ratnum-denominator x))
        x)
    (##flabs x)
    (if (macro-cpxnum-real? x)
        (##make-rectangular (##abs (macro-cpxnum-real x))
                            (##abs (macro-cpxnum-imag x)))
        (type-error))))

(define-prim (abs x)
  (macro-force-vars (x)
    (##abs x)))

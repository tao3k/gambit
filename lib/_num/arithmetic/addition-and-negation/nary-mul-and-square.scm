(define-prim-nary (##* x y)
  1
  x
  (##*2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (* x y)
  1
  (if (##number? x) x '(1))
  (##*2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-number)
  (##not ##raise-fixnum-overflow-exception))

(define-prim (##exact-int.* x y)
  (macro-if-bignum
   (if (##fixnum? x)
       (if (##fixnum? y)
           (or (##fx*? x y)
               (##bignum.* (##fixnum->bignum x) (##fixnum->bignum y)))
           (##bignum.* (##fixnum->bignum x) y))
       (if (##fixnum? y)
           (##bignum.* x (##fixnum->bignum y))
           (##bignum.* x y)))
   (or (##fx*? x y)
       (##raise-fixnum-overflow-exception ##exact-int.* x y))))

(define-prim (##square x)

  (define (type-error)
    (##fail-check-number 1 square x))

  (define (fixnum-overflow)
    (##raise-fixnum-overflow-exception square x))

  (macro-number-dispatch x (type-error)
    (or (##fxsquare? x)
        (macro-if-bignum
         (let ((x (##fixnum->bignum x)))
           (##bignum.* x x))
         (fixnum-overflow)))
    (##bignum.* x x)
    (macro-ratnum-make (##square (macro-ratnum-numerator x))
                       (##square (macro-ratnum-denominator x)))
    (##fl* x x)
    (let ((real (macro-cpxnum-real x))
          (imag (macro-cpxnum-imag x)))
      (if (or (##eqv? real 0)
              (##exact? x))
          (##make-rectangular (##* (##- real imag) (##+ real imag))
                              (##* 2 (##* real imag)))
          (##csquare (##exact->inexact x))))))

(define-prim (square x)
  (macro-force-vars (x)
    (##square x)))

(define-prim (##exact-int.square x)
  (macro-if-bignum
   (if (##fixnum? x)
       (or (##fxsquare? x)
           (let ((x (##fixnum->bignum x)))
             (##bignum.* x x)))
       (##bignum.* x x))
   (or (##fxsquare? x)
       (##raise-fixnum-overflow-exception ##exact-int.square x))))

(define-prim (##negate x)

  (##define-macro (type-error) `'(1))
  (##define-macro (fixnum-overflow) `#f)

  (macro-number-dispatch x (type-error)
    (or (##fx-? x)
        (macro-if-bignum
         ##bignum.-min-fixnum
         (fixnum-overflow)))
    (##bignum.- (##fixnum->bignum 0) x)
    (macro-ratnum-make (##negate (macro-ratnum-numerator x))
                       (macro-ratnum-denominator x))
    (##fl- x)
    (macro-cpxnum-make (##negate (macro-cpxnum-real x))    ;; imaginary part can't be exact zero
                       (##negate (macro-cpxnum-imag x)))))

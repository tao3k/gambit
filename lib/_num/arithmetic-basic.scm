(define-prim-nary (##max x y)
  ()
  x
  (##max2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (max x y)
  ()
  (if (##real? x) x '(1))
  (##max2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-real))

(define-prim (##min2 x y)

  (##define-macro (type-error-on-x) `'(1))
  (##define-macro (type-error-on-y) `'(2))

  (macro-number-dispatch x (type-error-on-x)

    (macro-number-dispatch y (type-error-on-y) ;; x = fixnum
      (##fxmin x y)
      (if (##< x y) x y)
      (if (##< x y) x y)
      (##flmin (##fixnum->flonum x) y)
      (if (macro-cpxnum-real? y)
          (##min x (macro-cpxnum-real y))
          (type-error-on-y)))

    (macro-number-dispatch y (type-error-on-y) ;; x = bignum
      (if (##< x y) x y)
      (if (##< x y) x y)
      (if (##< x y) x y)
      (##flmin (##exact-int->flonum x) y)
      (if (macro-cpxnum-real? y)
          (##min x (macro-cpxnum-real y))
          (type-error-on-y)))

    (macro-number-dispatch y (type-error-on-y) ;; x = ratnum
      (if (##< x y) x y)
      (if (##< x y) x y)
      (if (##< x y) x y)
      (##flmin (##ratnum->flonum x) y)
      (if (macro-cpxnum-real? y)
          (##min x (macro-cpxnum-real y))
          (type-error-on-y)))

    (macro-number-dispatch y (type-error-on-y) ;; x = flonum
      (##flmin x (##fixnum->flonum y))
      (##flmin x (##exact-int->flonum y))
      (##flmin x (##ratnum->flonum y))
      (##flmin x y)
      (if (macro-cpxnum-real? y)
          (##min x (macro-cpxnum-real y))
          (type-error-on-y)))

    (if (macro-cpxnum-real? x) ;; x = cpxnum
        (macro-number-dispatch y (type-error-on-y)
          (##min (macro-cpxnum-real x) y)
          (##min (macro-cpxnum-real x) y)
          (##min (macro-cpxnum-real x) y)
          (##min (macro-cpxnum-real x) y)
          (if (macro-cpxnum-real? y)
              (##min (macro-cpxnum-real x) (macro-cpxnum-real y))
              (type-error-on-y)))
        (type-error-on-x))))

(define-prim-nary (##min x y)
  ()
  x
  (##min2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (min x y)
  ()
  (if (##real? x) x '(1))
  (##min2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-real))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; +, *, -, /

(define-prim (##+2 x y)

  (##define-macro (type-error-on-x) `'(1))
  (##define-macro (type-error-on-y) `'(2))
  (##define-macro (fixnum-overflow) `#f)

  (define (int+rat int rat)
    (macro-ratnum-make
     (##+ (##* (macro-ratnum-denominator rat)
               int)
          (macro-ratnum-numerator rat))
     (macro-ratnum-denominator rat)))

  (define (flo+exact_real flo real)
    (if (or (##flinfinite? flo)
            (##flnan? flo))
        flo
        (let ((inexact-real (##inexact real)))
          (cond ((##flzero? flo)
                 inexact-real)
                ((##flonum-full-precision? inexact-real)
                 (##fl+ flo inexact-real)) ;; may incur double rounding
                (else
                 (##exact->inexact (##+ real (##inexact->exact flo))))))))

  (define (complex+real c r)
    ;; adding a real to a complex leaves the imaginary
    ;; part of the complex nonzero,
    (declare (mostly-fixnum-flonum))
    (macro-cpxnum-make
     (##+ (macro-cpxnum-real c) r)
     (if (or (macro-special-case-exact-zero?)
             (not (##flonum? (macro-cpxnum-imag c))))
         (macro-cpxnum-imag c)
         (##+ (macro-cpxnum-imag c)
              (macro-inexact-+0)))))

  (macro-number-dispatch x (type-error-on-x)

    (macro-number-dispatch y (type-error-on-y) ;; x = fixnum
      (or (##fx+? x y)
          (macro-if-bignum
           (##bignum.+ (##fixnum->bignum x) (##fixnum->bignum y))
           (fixnum-overflow)))
      (if (##fxzero? x)
          y
          (##bignum.+ (##fixnum->bignum x) y))
      (if (##fxzero? x)
          y
          (int+rat x y))
      (if (and (macro-special-case-exact-zero?) (##fxzero? x))
          y
          (##fl+ (##fixnum->flonum x) y))
      (if (and (macro-special-case-exact-zero?) (##fxzero? x))
          y
          (complex+real y x)))

    (macro-number-dispatch y (type-error-on-y) ;; x = bignum
      (if (##fxzero? y)
          x
          (##bignum.+ x (##fixnum->bignum y)))
      (##bignum.+ x y)
      (int+rat x y)
      (flo+exact_real y x)
      (complex+real y x))

    (macro-number-dispatch y (type-error-on-y) ;; x = ratnum
      (if (##fxzero? y)
          x
          (int+rat y x))
      (int+rat y x)
      (##ratnum.+ x y)
      (flo+exact_real y x)
      (complex+real y x))

    (macro-number-dispatch y (type-error-on-y) ;; x = flonum
      (if (and (macro-special-case-exact-zero?) (##fxzero? y))
          x
          (##fl+ x (##fixnum->flonum y)))
      (flo+exact_real x y)
      (flo+exact_real x y)
      (##fl+ x y)
      (complex+real y x))

    (macro-number-dispatch y (type-error-on-y) ;; x = cpxnum
      (if (and (macro-special-case-exact-zero?) (##fxzero? y))
          x
          (complex+real x y))
      (complex+real x y)
      (complex+real x y)
      (complex+real x y)
      (##cpxnum.+ x y))))

(define-prim-nary (##+ x y)
  0
  x
  (##+2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (+ x y)
  0
  (if (##number? x) x '(1))
  (##+2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-number)
  (##not ##raise-fixnum-overflow-exception))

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

(define-prim-nary (##- x y)
  ()
  (##negate x)
  (##-2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (- x y)
  ()
  (##negate x)
  (##-2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-number)
  (##not ##raise-fixnum-overflow-exception))

(define-prim (##inverse x)

  (##define-macro (type-error) `'(1))

  (define (divide-by-zero-error) #f)

  (macro-number-dispatch x (type-error)
    (cond ((##eqv? x 0)
           (divide-by-zero-error))
          ((or (##eqv? x 1)
               (##eqv? x -1))
           x)
          (else
           (macro-if-ratnum
            (if (##fxnegative? x)
                (macro-ratnum-make -1 (##negate x))
                (macro-ratnum-make 1 x))
            (##fl/ (macro-inexact-+1) (##fixnum->flonum x)))))
    (if (##bignum.negative? x)
        (macro-ratnum-make -1 (##negate x))
        (macro-ratnum-make 1 x))
    (let ((num (macro-ratnum-numerator x))
          (den (macro-ratnum-denominator x)))
      (cond ((##fx= num 1)
             den)
            ((##fx= num -1)
             (##negate den))
            (else
             (if (##negative? num)
                 (macro-ratnum-make (##negate den) (##negate num))
                 (macro-ratnum-make den num)))))
    (##fl/ (macro-inexact-+1) x)
    (##cpxnum./ (macro-noncpxnum->cpxnum 1) x)))

(cond-expand
  (use-pairs-for-qr-structures
   (##define-macro (macro-make-qr q r) `(##cons ,q ,r))
   (##define-macro (macro-qr-q qr)     `(##car ,qr))
   (##define-macro (macro-qr-r qr)     `(##cdr ,qr)))
  (else
   (##define-macro (macro-make-qr q r) `(##values ,q ,r))
   (##define-macro (macro-qr-q qr)     `(##values-ref ,qr 0))
   (##define-macro (macro-qr-r qr)     `(##values-ref ,qr 1))))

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


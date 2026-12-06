(define-prim-nary-bool (##= x y)
  #t
  #t
  (##=2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (= x y)
  #t
  (if (##number? x) #t '(1))
  (##=2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-number))

(define-prim (##<2 x y #!optional (nan-result #f))

  (##define-macro (type-error-on-x) `'(1))
  (##define-macro (type-error-on-y) `'(2))

  (macro-number-dispatch x (type-error-on-x)

    (macro-number-dispatch y (type-error-on-y) ;; x = fixnum
      (##fx< x y)
      (##not (##bignum.negative? y))
      (##ratnum.< (macro-exact-int->ratnum x) y)
      (cond ((##flfinite? y)
             (macro-if-ratnum
              (if (##fixnum->flonum-exact? x)
                  (##fl< (##fixnum->flonum x) y)
                  (##ratnum.< (macro-exact-int->ratnum x) (##flonum->ratnum y)))
              (##fl< (##fixnum->flonum x) y)))
            ((##flnan? y)
             nan-result)
            (else
             (##flpositive? y)))
      (if (macro-cpxnum-real? y)
          (##< x (macro-cpxnum-real y) nan-result)
          (type-error-on-y)))

    (macro-number-dispatch y (type-error-on-y) ;; x = bignum
      (##bignum.negative? x)
      (##exact-int.< x y)
      (##ratnum.< (macro-exact-int->ratnum x) y)
      (cond ((##flfinite? y)
             (macro-if-ratnum
              (##ratnum.< (macro-exact-int->ratnum x) (##flonum->ratnum y))
              (##fl< (##exact-int->flonum x) y)))
            ((##flnan? y)
             nan-result)
            (else
             (##flpositive? y)))
      (if (macro-cpxnum-real? y)
          (##< x (macro-cpxnum-real y) nan-result)
          (type-error-on-y)))

    (macro-number-dispatch y (type-error-on-y) ;; x = ratnum
      (##ratnum.< x (macro-exact-int->ratnum y))
      (##ratnum.< x (macro-exact-int->ratnum y))
      (##ratnum.< x y)
      (cond ((##flfinite? y)
             (##ratnum.< x (##flonum->ratnum y)))
            ((##flnan? y)
             nan-result)
            (else
             (##flpositive? y)))
      (if (macro-cpxnum-real? y)
          (##< x (macro-cpxnum-real y) nan-result)
          (type-error-on-y)))

    (macro-number-dispatch y (type-error-on-y) ;; x = flonum
      (cond ((##flfinite? x)
             (macro-if-ratnum
              (if (##fixnum->flonum-exact? y)
                  (##fl< x (##fixnum->flonum y))
                  (##ratnum.< (##flonum->ratnum x) (macro-exact-int->ratnum y)))
              (##fl< x (##fixnum->flonum y))))
            ((##flnan? x)
             nan-result)
            (else
             (##flnegative? x)))
      (cond ((##flfinite? x)
             (macro-if-ratnum
              (##ratnum.< (##flonum->ratnum x) (macro-exact-int->ratnum y))
              (##fl< x (##exact-int->flonum y))))
            ((##flnan? x)
             nan-result)
            (else
             (##flnegative? x)))
      (cond ((##flfinite? x)
             (##ratnum.< (##flonum->ratnum x) y))
            ((##flnan? x)
             nan-result)
            (else
             (##flnegative? x)))
      (if (or (##flnan? x) (##flnan? y))
          nan-result
          (##fl< x y))
      (if (macro-cpxnum-real? y)
          (##< x (macro-cpxnum-real y) nan-result)
          (type-error-on-y)))

    (if (macro-cpxnum-real? x) ;; x = cpxnum
        (macro-number-dispatch y (type-error-on-y)
          (##< (macro-cpxnum-real x) y nan-result)
          (##< (macro-cpxnum-real x) y nan-result)
          (##< (macro-cpxnum-real x) y nan-result)
          (##< (macro-cpxnum-real x) y nan-result)
          (if (macro-cpxnum-real? y)
              (##< (macro-cpxnum-real x) (macro-cpxnum-real y) nan-result)
              (type-error-on-y)))
        (type-error-on-x))))

(define-prim-nary-bool (##< x y)
  #t
  #t
  (##<2 x y #f)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (< x y)
  #t
  (if (##real? x) #t '(1))
  (##<2 x y #f)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-real))

(define-prim-nary-bool (##> x y)
  #t
  #t
  (##<2 y x #f)
  macro-no-force
  macro-no-check)

(##define-macro (macro-public-greater2 x y)
  `(if (and (##fixnum? ,x) (##fixnum? ,y))
       (begin
         (##poll-point)
         (##fx< ,y ,x))
       (##<2 ,y ,x #f)))

(define-prim-nary-bool (> x y)
  #t
  (if (##real? x) #t '(1))
  (binary-case (macro-public-greater2 x y) (##<2 y x #f))
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-real))

(define-prim-nary-bool (##<= x y)
  #t
  #t
  (##not (##<2 y x #t))
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (<= x y)
  #t
  (if (##real? x) #t '(1))
  (##not (##<2 y x #t))
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-real))

(define-prim-nary-bool (##>= x y)
  #t
  #t
  (##not (##<2 x y #t))
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (>= x y)
  #t
  (if (##real? x) #t '(1))
  (##not (##<2 x y #t))
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-real))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; Numerical property predicates.

(define-prim (##zero? x)

  (define (type-error)
    (##fail-check-number 1 zero? x))

  (macro-number-dispatch x (type-error)
    (##fxzero? x)
    #f
    #f
    (##flzero? x)
    (and (let ((imag (macro-cpxnum-imag x)))
           (and (##flonum? imag) (##flzero? imag)))
         (let ((real (macro-cpxnum-real x)))
           (if (##flonum? real)
               (##flzero? real)
               (##eqv? real 0))))))

(define-prim (zero? x)
  (macro-force-vars (x)
    (##zero? x)))

(define-prim (##positive? x)

  (define (type-error)
    (##fail-check-real 1 positive? x))

  (macro-number-dispatch x (type-error)
    (##fxpositive? x)
    (##not (##bignum.negative? x))
    (##positive? (macro-ratnum-numerator x))
    (##flpositive? x)
    (if (macro-cpxnum-real? x)
        (##positive? (macro-cpxnum-real x))
        (type-error))))

(define-prim (positive? x)
  (macro-force-vars (x)
    (##positive? x)))

(define-prim (##negative? x)

  (define (type-error)
    (##fail-check-real 1 negative? x))

  (macro-number-dispatch x (type-error)
    (##fxnegative? x)
    (##bignum.negative? x)
    (##negative? (macro-ratnum-numerator x))
    (##flnegative? x)
    (if (macro-cpxnum-real? x)
        (##negative? (macro-cpxnum-real x))
        (type-error))))

(define-prim (negative? x)
  (macro-force-vars (x)
    (##negative? x)))


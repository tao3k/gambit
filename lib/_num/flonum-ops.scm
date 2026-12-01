;;;============================================================================

;;; File: "_num/flonum-ops.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2004-2026 by Brad Lucier, All Rights Reserved.

;;;============================================================================

;;;----------------------------------------------------------------------------

;;; Flonum operations
;;; -----------------

(##define-macro (define-prim-flonum form . special-body)
  (let ((body (if (null? special-body) form `(let () ,@special-body))))
    (cond ((= 1 (length (cdr form)))
           (let* ((name-fn (car form))
                  (name-param1 (cadr form)))
             `(define-prim ,form
                (macro-force-vars (,name-param1)
                  (macro-check-flonum
                    ,name-param1
                    1
                    ,form
                    ,body)))))
          ((= 2 (length (cdr form)))
           (let* ((name-fn (car form))
                  (name-param1 (cadr form))
                  (name-param2 (caddr form)))
             `(define-prim ,form
                (macro-force-vars (,name-param1 ,name-param2)
                  (macro-check-flonum
                    ,name-param1
                    1
                    ,form
                    (macro-check-flonum
                      ,name-param2
                      2
                      ,form
                      ,body))))))
          (else
           (error "define-prim-flonum supports only 1 or 2 parameter procedures")))))

(define-prim (flonum? obj)
  (macro-force-vars (obj)
    (##flonum? obj)))

(define-prim (##fleqv? x y))
(define-prim (##ifleqv? x y))

(define-prim-nary-bool (##fl= x y)
  #t
  #t
  (##fl= x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (##ifl= x y)
  #t
  #t
  (##ifl= x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (fl= x y)
  #t
  #t
  (##fl= x y)
  macro-force-vars
  macro-check-flonum)

(define-prim-nary-bool (##fl< x y)
  #t
  #t
  (##fl< x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (##ifl< x y)
  #t
  #t
  (##ifl< x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (fl< x y)
  #t
  #t
  (##fl< x y)
  macro-force-vars
  macro-check-flonum)

(define-prim-nary-bool (##fl> x y)
  #t
  #t
  (##fl> x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (##ifl> x y)
  #t
  #t
  (##ifl> x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (fl> x y)
  #t
  #t
  (##fl> x y)
  macro-force-vars
  macro-check-flonum)

(define-prim-nary-bool (##fl<= x y)
  #t
  #t
  (##fl<= x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (##ifl<= x y)
  #t
  #t
  (##ifl<= x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (fl<= x y)
  #t
  #t
  (##fl<= x y)
  macro-force-vars
  macro-check-flonum)

(define-prim-nary-bool (##fl>= x y)
  #t
  #t
  (##fl>= x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (##ifl>= x y)
  #t
  #t
  (##ifl>= x y)
  macro-no-force
  macro-no-check)

(define-prim-nary-bool (fl>= x y)
  #t
  #t
  (##fl>= x y)
  macro-force-vars
  macro-check-flonum)

(define-prim (##flinteger? x))
(define-prim (##iflinteger? x))

(define-prim-flonum (flinteger? x)
  (##flinteger? x))

(define-prim (##flzero? x))
(define-prim (##iflzero? x))

(define-prim-flonum (flzero? x)
  (##flzero? x))

(define-prim (##flpositive? x))
(define-prim (##iflpositive? x))

(define-prim-flonum (flpositive? x)
  (##flpositive? x))

(define-prim (##flnegative? x))
(define-prim (##iflnegative? x))

(define-prim-flonum (flnegative? x)
  (##flnegative? x))

(define-prim (##flodd? x))
(define-prim (##iflodd? x))

(define-prim-flonum (flodd? x)

  (define (type-error)
    (##fail-check-integer 1 flodd? x))

  (if (macro-flonum-int? x)
      (##flodd? x)
      (type-error)))

(define-prim (##fleven? x))
(define-prim (##ifleven? x))

(define-prim-flonum (fleven? x)

  (define (type-error)
    (##fail-check-integer 1 fleven? x))

  (if (macro-flonum-int? x)
      (##fleven? x)
      (type-error)))

(define-prim (##flfinite? x))
(define-prim (##iflfinite? x))

(define-prim-flonum (flfinite? x)
  (##flfinite? x))

(define-prim (##flinfinite? x))
(define-prim (##iflinfinite? x))

(define-prim-flonum (flinfinite? x)
  (##flinfinite? x))

(define-prim (##flnan? x))
(define-prim (##iflnan? x))

(define-prim-flonum (flnan? x)
  (##flnan? x))

(define-prim-nary (##flmax x y)
  ()
  x
  (##flmax x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (##iflmax x y)
  ()
  x
  (##iflmax x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (flmax x y)
  ()
  x
  (##flmax x y)
  macro-force-vars
  macro-check-flonum)

(define-prim-nary (##flmin x y)
  ()
  x
  (##flmin x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (##iflmin x y)
  ()
  x
  (##iflmin x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (flmin x y)
  ()
  x
  (##flmin x y)
  macro-force-vars
  macro-check-flonum)

(define-prim-nary (##fl+ x y)
  (macro-inexact-+0)
  x
  (##fl+ x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (##ifl+ x y)
  (macro-inexact-+0)
  x
  (##ifl+ x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (fl+ x y)
  (macro-inexact-+0)
  x
  (##fl+ x y)
  macro-force-vars
  macro-check-flonum)

(define-prim-nary (##fl* x y)
  (macro-inexact-+1)
  x
  (##fl* x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (##ifl* x y)
  (macro-inexact-+1)
  x
  (##ifl* x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (fl* x y)
  (macro-inexact-+1)
  x
  (##fl* x y)
  macro-force-vars
  macro-check-flonum)

(define-prim-nary (##fl- x y)
  ()
  (##fl- x)
  (##fl- x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (##ifl- x y)
  ()
  (##ifl- x)
  (##ifl- x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (fl- x y)
  ()
  (##fl- x)
  (##fl- x y)
  macro-force-vars
  macro-check-flonum)

(define-prim-nary (##fl/ x y)
  ()
  (##fl/ x)
  (##fl/ x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (##ifl/ x y)
  ()
  (##ifl/ x)
  (##ifl/ x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (fl/ x y)
  ()
  (##fl/ x)
  (##fl/ x y)
  macro-force-vars
  macro-check-flonum)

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

(macro-if-ratnum

(define-prim (##ratnum->flonum x #!optional (nonzero-fractional-part? #f))
  (let ((num (macro-ratnum-numerator x))
        (den (macro-ratnum-denominator x)))

    (define (f1 sn sd p)
      (if (##< sn sd) ;; n/(d*2^p) < 1 ?
          (f2 (##arithmetic-shift sn 1) sd (##fx- p 1))
          (f2 sn sd p)))

    (define (f2 a b p)
      ;; 1 <= a/b < 2  and  n/d = (2^p*a)/b  and  n/d < 2^(p+1)
      (let* ((shift
              (##fxmin (macro-flonum-m-bits)
                       (##fx- p (macro-flonum-e-min))))
             (normalized-result
              (##ratnum.normalize
               (##arithmetic-shift a shift)
               b))
             (abs-result
              (##fl*
               (##exact-int->flonum
                (if (##ratnum? normalized-result)
                    (##ratnum.round
                     normalized-result
                     nonzero-fractional-part?)
                    normalized-result))
               (##flonum-expt2 (##fx- p shift)))))
        (if (##negative? num)
            (##flcopysign abs-result (macro-inexact--1))
            abs-result)))

    (if (and (##fixnum? num)
             (##fixnum? den)
             (##fixnum->flonum-exact? num)
             (##fixnum->flonum-exact? den))

        (##fl/ (##fixnum->flonum num)
               (##fixnum->flonum den))

        (let* ((n (##abs num))
               (d den)
               (wn (##integer-length n)) ;; 2^(wn-1) <= n < 2^wn
               (wd (##integer-length d)) ;; 2^(wd-1) <= d < 2^wd
               (p (##fx- wn wd)))

          ;; 2^(p-1) <= n/d < 2^(p+1)
          ;; 1/2 <= n/(d*2^p) < 2  or equivalently  1/2 <= (n*2^-p)/d < 2

          (if (##fxnegative? p)
              (f1 (##arithmetic-shift n (##fx- p)) d p)
              (f1 n (##arithmetic-shift d p) p))))))

)

(define-prim (##exact-int->flonum-exact? x)
  (macro-exact-int-dispatch-no-error x
   (##fixnum->flonum-exact? x)             ;; x = fixnum
   (let ((len   (##integer-length x))      ;; x = bignum
         (first (##first-set-bit x)))
     (##not (or (##fx> len (macro-flonum-e-bias-plus-1))
                (##fx> (##fx- len first) (macro-flonum-m-bits-plus-1))
                (and (##fx= len first)
                     (##fx= len (macro-flonum-e-bias-plus-1))
                     (##bignum.negative? x)))))))

(define-prim (##exact-int->flonum x #!optional (nonzero-fractional-part? #f))

  (define (f1 x)
    (let* ((w ;; 2^(w-1) <= x < 2^w
            (##integer-length x))
           (p ;; 2^52 <= x/2^p < 2^53
            (##fx- w (macro-flonum-m-bits-plus-1))))
      (if (##fx< p 1)
          ;; it really should be an error here if
          ;; positive-fractional-part? is true because we can't
          ;; determine the value of the first discarded bit
          (f2 x)
          (let* ((q (##arithmetic-shift x (##fx- p)))
                 (next-bit-index (##fx- p 1)))
            (##fl*
             (##flonum-expt2 p)
             (f2 (if (and (##bit-set? next-bit-index x)
                          (or nonzero-fractional-part?
                              (##exact-int.odd? q)
                              (##fx< (##first-set-bit x)
                                     next-bit-index)))
                     (##+ q 1)
                     q)))))))

  (define (f2 x) ;; 0 <= x < 2^53
    (macro-exact-int-dispatch-no-error x
      (##fixnum->flonum x)
      (let ((n (##bignum.mdigit-length x)))
        (let loop ((i (##fx- n 1))
                   (result (macro-inexact-+0)))
          (if (##fx< i 0)
              result
              (let ((mdigit (##bignum.mdigit-ref x i)))
                (loop (##fx- i 1)
                      (##fl+ (##fl* result
                                    ##bignum.inexact-mdigit-base)
                             (##fixnum->flonum mdigit)))))))))

  (macro-exact-int-dispatch-no-error x
    (##fixnum->flonum x)
    (if (##negative? x)
        (##flcopysign (f1 (##negate x)) (macro-inexact--1))
        (f1 x))))

(define-prim (##flonum-expt2 n)
  (##flexpt (macro-inexact-+2) (##fixnum->flonum n)))

(define-prim (##flonum->exact-int x)
  (let loop1 ((z (##flabs x))
              (n 1))
    (if (##fl< ##bignum.inexact-mdigit-base z)
        (loop1 (##fl/ z ##bignum.inexact-mdigit-base)
               (##fx+ n 1))
        (let loop2 ((result 0)
                    (z z)
                    (i n))
          (if (##fx< 0 i)
              (let* ((inexact-floor-z
                      (##flfloor z))
                     (floor-z
                      (##flonum->fixnum inexact-floor-z))
                     (new-z
                      (##fl* (##fl- z inexact-floor-z)
                             ##bignum.inexact-mdigit-base)))
                (loop2 (##+ floor-z
                            (##arithmetic-shift result (##bignum.mdigit-width)))
                       new-z
                       (##fx- i 1)))
              (if (##flnegative? x)
                  (##negate result)
                  result))))))

(define-prim (##flonum->inexact-exponential-format x)

  (define (exp-form-pos x y i)
    (let ((i*2 (##fx+ i i)))
      (let ((z (if (and (##not (##fx< (macro-flonum-e-bias) i*2))
                        (##not (##fl< x y)))
                   (exp-form-pos x (##fl* y y) i*2)
                   (##vector x 0 1))))
        (let ((a (##vector-ref z 0)) (b (##vector-ref z 1)))
          (let ((i+b (##fx+ i b)))
            (if (and (##not (##fx< (macro-flonum-e-bias) i+b))
                     (##not (##fl< a y)))
                (begin
                  (##vector-set! z 0 (##fl/ a y))
                  (##vector-set! z 1 i+b)))
            z)))))

  (define (exp-form-neg x y i)
    (let ((i*2 (##fx+ i i)))
      (let ((z (if (and (##fx< i*2 (macro-flonum-e-bias-minus-1))
                        (##fl< x y))
                   (exp-form-neg x (##fl* y y) i*2)
                   (##vector x 0 1))))
        (let ((a (##vector-ref z 0)) (b (##vector-ref z 1)))
          (let ((i+b (##fx+ i b)))
            (if (and (##fx< i+b (macro-flonum-e-bias-minus-1))
                     (##fl< a y))
                (begin
                  (##vector-set! z 0 (##fl/ a y))
                  (##vector-set! z 1 i+b)))
            z)))))

  (define (exp-form x)
    (if (##fl< x (macro-inexact-+1))
        (let ((z (exp-form-neg x (macro-inexact-+1/2) 1)))
          (##vector-set! z 0 (##fl* (macro-inexact-+2) (##vector-ref z 0)))
          (##vector-set! z 1 (##fx- -1 (##vector-ref z 1)))
          z)
        (exp-form-pos x (macro-inexact-+2) 1)))

  (if (##flnegative? (##flcopysign (macro-inexact-+1) x))
      (let ((z (exp-form (##flcopysign x (macro-inexact-+1)))))
        (##vector-set! z 2 -1)
        z)
      (exp-form x)))

(define-prim (##flonum->exact-exponential-format x)
  (let ((z (##flonum->inexact-exponential-format x)))
    (let ((y (##vector-ref z 0)))
      (if (##not (##fl< y (macro-inexact-+2))) ;; +inf.0 or +nan.0?
          (begin
            (if (##fl< (macro-inexact-+0) y)
                (##vector-set! z 0 (macro-flonum-+m-min))  ;; +inf.0
                (##vector-set! z 0 (macro-flonum-+m-max))) ;; +nan.0
            (##vector-set! z 1 (macro-flonum-e-bias-plus-1)))
          (##vector-set! z 0
                         (##flonum->exact-int
                          (##fl* (##vector-ref z 0) (macro-flonum-m-min)))))
      (##vector-set! z 1 (##fx- (##vector-ref z 1) (macro-flonum-m-bits)))
      z)))

(define-prim (##flonum->exact x)
  (let ((y (##flonum->exact-exponential-format x)))
    (##exact-int.*-expt2
     (if (##fxnegative? (##vector-ref y 2))
         (##negate (##vector-ref y 0))
         (##vector-ref y 0))
     (##vector-ref y 1))))

(macro-if-ratnum

(define-prim (##flonum->ratnum x)
  (let ((y (##flonum->exact x)))
    (if (macro-exact-int? y)
        (macro-exact-int->ratnum y)
        y)))

)

;;;----------------------------------------------------------------------------

;;; IEEE-754 representation of floating point numbers.

(define (##flonum->ieee754-32 x)
  (##declare (not interrupts-enabled))
  (macro-case-target

   ((C)
    ((c-lambda (float32)
               unsigned-int32
      "___return(___F32_TO_U32(___arg1));")
     x))

   ((js)
    (##inline-host-declaration "

@flonum_to_ieee754_32@ = function (x) {
  var buf = new ArrayBuffer(4);
  (new Float32Array(buf))[0] = @scm2host@(x);
  return @u32_box@((new Uint32Array(buf))[0]);
};

")
    (##inline-host-expression "@flonum_to_ieee754_32@(@1@)" x))

   ((python)
    (##inline-host-declaration "

def @flonum_to_ieee754_32@(x):
    return @host2scm@(ctypes.c_uint32.from_buffer(ctypes.c_float(@scm2host@(x))).value)

")
    (##inline-host-expression "@flonum_to_ieee754_32@(@1@)" x))

   (else
    (println "unimplemented ##flonum->ieee754-32 called")
    0)))

(define (##ieee754-32->flonum n)
  (##declare (not interrupts-enabled))
  (macro-case-target

   ((C)
    ((c-lambda (unsigned-int32)
               float32
      "___return(___F32_FROM_U32(___arg1));")
     n))

   ((js)
    (##inline-host-declaration "

@flonum_from_ieee754_32@ = function (n) {
  var buf = new ArrayBuffer(4);
  (new Uint32Array(buf))[0] = n instanceof @Bignum@ ? Number(@bignum_to_bigint@(n)) : n;
  return new @Flonum@((new Float32Array(buf))[0]);
};

")
    (##inline-host-expression "@flonum_from_ieee754_32@(@1@)" n))

   ((python)
    (##inline-host-declaration "

def @flonum_from_ieee754_32@(n):
    return @Flonum@(ctypes.c_float.from_buffer(ctypes.c_uint32(@bignum_to_bigint@(n) if isinstance(n,@Bignum@) else n)).value)

")
    (##inline-host-expression "@flonum_from_ieee754_32@(@1@)" n))

   (else
    (println "unimplemented ##ieee754-32->flonum called")
    0.0)))

(define (##flonum->ieee754-64 x)
  (##declare (not interrupts-enabled))
  (macro-case-target

   ((C)
    ((c-lambda (float64)
               unsigned-int64
      "___return(___F64_TO_U64(___arg1));")
     x))

   ((js)
    (##inline-host-declaration "

@flonum_to_ieee754_64@ = function (x) {
  var buf = new ArrayBuffer(8);
  (new Float64Array(buf))[0] = @scm2host@(x);
  return @host2scm@(18446744073709551615n & (new BigInt64Array(buf))[0]);
};

")
    (##inline-host-expression "@flonum_to_ieee754_64@(@1@)" x))

   ((python)
    (##inline-host-declaration "

def @flonum_to_ieee754_64@(x):
    return @host2scm@(ctypes.c_uint64.from_buffer(ctypes.c_double(@scm2host@(x))).value)

")
    (##inline-host-expression "@flonum_to_ieee754_64@(@1@)" x))

   (else
    (println "unimplemented ##flonum->ieee754-64 called")
    0)))

(define (##ieee754-64->flonum n)
  (##declare (not interrupts-enabled))
  (macro-case-target

   ((C)
    ((c-lambda (unsigned-int64)
               float64
      "___return(___F64_FROM_U64(___arg1));")
     n))

   ((js)
    (##inline-host-declaration "

@flonum_from_ieee754_64@ = function (n) {
  var buf = new ArrayBuffer(8);
  (new BigInt64Array(buf))[0] = n instanceof @Bignum@ ? @bignum_to_bigint@(n) : BigInt(n);
  return new @Flonum@((new Float64Array(buf))[0]);
};

")
    (##inline-host-expression "@flonum_from_ieee754_64@(@1@)" n))

   ((python)
    (##inline-host-declaration "

def @flonum_from_ieee754_64@(n):
    return @Flonum@(ctypes.c_double.from_buffer(ctypes.c_uint64(@bignum_to_bigint@(n) if isinstance(n,@Bignum@) else n)).value)

")
    (##inline-host-expression "@flonum_from_ieee754_64@(@1@)" n))

   (else
    (println "unimplemented ##ieee754-64->flonum called")
    0.0)))


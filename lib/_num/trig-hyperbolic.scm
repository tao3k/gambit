;;;============================================================================

;;; File: "_num/trig-hyperbolic.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2004-2026 by Brad Lucier, All Rights Reserved.

;;;============================================================================

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; trigonometry and complex numbers

#|

The next functions are from

 Functions from
 Branch Cuts for Complex Elementary Functions
 or
 Much Ado About Nothing's Sign Bit
 by W. Kahan

Full reference:

Kahan, W: Branch cuts for complex elementary functions;
or, Much ado about nothing's sign bit. In Iserles, A., and Powell, M. (eds.),
The state of the art in numerical analysis. Clarendon Press (1987) pp 165-211.

Note that Kahan's paper contains two treatments of branch cuts---Section 4,
which deals with arithmetic with signed zeros (like IEEE arithmetic) and
Section 5, which deals with arithmetic with only unsigned zeros.
The codes in the paper are only for IEEE-style arithmetic.

Gambit Scheme is in a funny position, as it allows mixed-exactness
complex numbers.  We'll consider inexact real zeros (+0., -0.)
as signed (of course), but we'll interpret exact zero (0) as unsigned.

The branch cuts of all the functions considered here lie on the exact
real axis or the exact imaginary axis.

All of the inverse functions are defined in terms of log and sqrt, and
the side of the continuity at the branch cuts is determined by the sides
of continuity of those two functions.

I believe that this is the same as the continuity rules that the CLHS
gives for atan, asin, acos, etc., along branch cuts.

Thanks to Raymond Toy for email discussions and for the code for cmucl,
which gets this stuff right in the Common Lisp context.

See

http://140.177.205.23/InverseHyperbolicFunctions.html

for a discussion of branch cuts.

|#

(macro-if-cpxnum (begin

(define-prim (##carg z)
  (##angle z))

(define-prim (##csquare xi+ieta)
  (let ((xi  (macro-cpxnum-real xi+ieta))
        (eta (macro-cpxnum-imag xi+ieta)))
    (let ((x (##fl* (##fl- xi eta) (##fl+ xi eta)))
          (y (##fl* (macro-inexact-+2) xi eta)))
      (cond ((##flnan? x)
             (cond ((##flinfinite? y)
                    (macro-cpxnum-make (##flcopysign (macro-inexact-+0) xi) y))
                   ((##flinfinite? eta)
                    (macro-cpxnum-make (macro-inexact--inf) y))
                   ((##flinfinite? xi)
                    (macro-cpxnum-make (macro-inexact-+inf) y))
                   (else
                    (macro-cpxnum-make x y))))
            ((and (##flnan? y)
                  (##flinfinite? x))
             (macro-cpxnum-make x (##flcopysign (macro-inexact-+0) y)))
            (else
             (macro-cpxnum-make x y))))))

(define-prim (##cssqs x+iy)
  (let ((x (macro-cpxnum-real x+iy))
        (y (macro-cpxnum-imag x+iy)))
    (cond ((or (##flinfinite? x)
               (##flinfinite? y))
           (##cons (macro-inexact-+inf) 0))
          ((and (##flzero? x)
                (##flzero? y))
           (##cons (macro-inexact-+0) 0))
          (else
           ;; from now on, neither x nor y are infinite, and one is non-zero
           (let* ((x^2 (##flsquare x))
                  (y^2 (##flsquare y))
                  (rho (##fl+ x^2 y^2)))
             (if (or (##flinfinite? rho)     ;; false if rho is NaN
                     (and (or (##fl< x^2 (macro-flonum-min-normal)) ;; underflow?
                              (##fl< y^2 (macro-flonum-min-normal)))
                          (##fl< rho
                                 (##fl/
                                  (macro-flonum-min-normal) ;; false if rho is NaN
                                  (macro-inexact-epsilon)))))
                 ;; rho is not NaN, so x and y are not NaN,
                 ;; and x and y are not infinite.  Whew.
                 (let ((k (##flilogb (##flmax (##flabs x) (##flabs y)))))
                   (##cons (##fl+ (##flsquare (##flscalbn x (##fx- k)))
                                  (##flsquare (##flscalbn y (##fx- k))))
                           k))
                 (##cons rho 0)))))))

(define-prim (##csqrt x+iy)
  (let* ((x (macro-cpxnum-real x+iy))
         (y (macro-cpxnum-imag x+iy))
         (rho+ik (##cssqs x+iy))
         (rho (##car rho+ik))
         (k   (##cdr rho+ik))
         (rho (if (##flnan? x)
                  rho
                  (##fl+ (##flscalbn (##flabs x) (##fx- k))
                         (##flsqrt rho))))
         (rho (if (##fxodd? k)
                  (##flscalbn (##flsqrt rho) (##fxquotient (##fx- k 1) 2))
                  (##flscalbn (##flsqrt (##fl* (macro-inexact-+2) rho)) (##fx- (##fxquotient k 2) 1))))
         (xi rho)
         (eta y))
    (if (##not (##fl= rho (macro-inexact-+0)))
        (let ((eta (if (##not (##flinfinite? (##flabs eta)))
                       (##fl/ (##fl/ eta rho) (macro-inexact-+2))
                       eta)))
          (if (##flnegative? x)
              (macro-cpxnum-make (##flabs eta) (##flcopysign rho y))
              (macro-cpxnum-make xi eta)))
        (macro-cpxnum-make xi eta))))

(define-prim (##cacos z)

  ;; can be called with real z with abs(z)>1

  (##- (macro-inexact-+pi/2) (##casin z)))

(define-prim (##cacosh z)
  (let ((sqrt-z-1 (##sqrt (##- z 1)))
        (sqrt-z+1 (##sqrt (##+ z 1))))

    ;; if z is real and > 1, then the imaginary part of the next expression
    ;; can be inexact 0, but that's OK because this routine is not called
    ;; in this case.

    (##make-rectangular
     (##asinh (##real-part (##* (##conjugate sqrt-z-1) sqrt-z+1)))
     (##* 2 (##atan2 (##imag-part sqrt-z-1) (##real-part sqrt-z+1))))))

(define-prim (##casin z)

  ;; can be called with real z with abs(z)>1

  ;; if (##real-part z) is exact zero, then there is a correlation of
  ;; errors in sqrt-1-z and sqrt-1+z that allows the next substitution

  (let ((x (##real-part z)))
    (if (##eqv? x 0)
        (macro-cpxnum-make 0 (##asinh (##imag-part z)))   ;; imaginary part cannot be exact zero
        (let ((sqrt-1-z (##sqrt (##- 1 z)))
              (sqrt-1+z (##sqrt (##+ 1 z))))
          (##make-rectangular (if (and (##= (##abs x) (macro-inexact-+inf))
                                       (##finite? (##imag-part z)))
                                  (##flcopysign (macro-inexact-+pi/2) x)
                                  (##atan2 x (##real-part (##* sqrt-1-z sqrt-1+z))))
                              (##asinh (##imag-part (##* (##conjugate sqrt-1-z) sqrt-1+z))))))))

(define-prim (##casinh z)
  (##* -i (##casin (##* +i z))))

(define-prim (##catanh x+iy)

  (define (x/x^2+y^2 x y)
    (let ((abs-x (flabs x))
          (abs-y (flabs y)))
      (cond ((or (= abs-x (macro-inexact-+inf))
                 (= abs-y (macro-inexact-+inf)))
             (##flcopysign (macro-inexact-+0) x))
            ((or (nan? abs-x)
                 (nan? abs-y))
             (macro-inexact-+nan))
            ((fl< abs-y abs-x)
             (fl/ (macro-inexact-+1) (fl+ x (fl* (fl/ y x) y))))
            (else
             (let ((x/y (fl/ x y)))
               (fl/ x/y (fl+ (fl* x x/y) y)))))))

  (define (##->exact-sign x)
    ;; returns an exact number with the same sign as x, returns 1 if x is exact zero
    (if (##flonum? x)
        (##inexact->exact (##flcopysign (macro-inexact-+1) x))
        (if (##negative? x) -1 1)))

  (let* ((theta (##fl/ (##flsqrt (macro-flonum-max-normal)) (macro-inexact-+4)))
         (beta (##->exact-sign (##real-part x+iy))) ;; beta is exact
         (x+iy (##* beta (##conjugate x+iy)))
         (x (##real-part x+iy))
         (y (##imag-part x+iy))
         (inexact-x (##exact->inexact x))
         (inexact-y (##exact->inexact y))
         (abs-y (##flabs inexact-y))
         (zeta (cond ((or (##fl< theta inexact-x)
                          (##fl< theta abs-y))
                      (macro-cpxnum-make (##exact->inexact (x/x^2+y^2 inexact-x inexact-y))
                                         (##flcopysign (macro-inexact-+pi/2) inexact-y)))
                     ((##fl= inexact-x (macro-inexact-+1))
                      (macro-cpxnum-make

                       ;; Kahan's original formula is

                       ;; (##fllog (##fl/ (##flsqrt (##flsqrt (##fl+ (macro-inexact-+4) (##flsquare abs-y))))
                       ;;                 (##flsqrt abs-y)))

                       ;; First we rewrite Kahan's formula to have only two sources of roundoff,
                       ;; with the flexpt and the fllog1p

                       ;; When abs-y < 1e-8, then (##fl+ (macro-inexact-+4) (##flsquare abs-y)) is 4., so we
                       ;; rewrite it as the second branch.  When abs-y is not subnormal then
                       ;; the only source of roundoff is the fllog.

                       ;; Finally, when abs-y is subnormal then multiplying by 1/2 can lead to large
                       ;; (relative) roundoff error when the mantissa is odd; on the other hand, adding (log 1/2)
                       ;; can add another roundoff error. So we add (log 1/2) when there are < about
                       ;; 45 significant bits in the mantissa of abs-y and it's odd.

                       (let ((half-abs-y (##fl* (macro-inexact-+1/2) abs-y)))
                         (cond
                          ;; numbers bigger than 1e-8
                          ((##fl<= 1e-8 abs-y)
                           (##fl* (macro-inexact-+1/4)
                                  (##fllog1p (##flexpt half-abs-y -2.))))
                          ((or
                            ;; normal and large subnormals
                            (##fl<= (##flexpt (macro-inexact-+2) (##fl+ (macro-inexact-flonum-e-min) 45.))
                                    abs-y)
                            ;; subnormals with even mantissas
                            (##fl= abs-y (##fl* half-abs-y (macro-inexact-+2))))
                           (##fl* (macro-inexact--1/2)
                                  (##fllog half-abs-y)))
                          (else
                           ;; small subnormals with odd mantissas
                           (##fl* (macro-inexact--1/2)
                                  (##fl- (##fllog (##fl* (macro-inexact-+2) abs-y))
                                         (##fllog (macro-inexact-+4)))))))

                       (##fl* (##flcopysign (##fl+ (macro-inexact-+pi/2)
                                                   (##flatan (##fl* abs-y (macro-inexact-+1/2))))
                                            inexact-y)
                              (macro-inexact-+1/2))))
                     (else
                      (macro-cpxnum-make
                       (if (##eqv? x 0)
                           ;; if abs-y were exact in the next expression (no matter its value)
                           ;; then the argument to fllog1p would be exact 0, so the result would be exact 0.
                           0
                           (##fl* (##fllog1p (##fl/ (##fl* (macro-inexact-+4) inexact-x)   ;; was (##* 4 x) originally
                                                    (##fl+ (##flsquare (##fl- (macro-inexact-+1) inexact-x))
                                                           (##flsquare abs-y))))
                                  (macro-inexact-+1/4)))
                       (##fl* (##carg (macro-cpxnum-make (##fl- (##fl* (##fl- (macro-inexact-+1) inexact-x)
                                                                       (##fl+ (macro-inexact-+1) inexact-x))
                                                                (##flsquare abs-y))
                                                         (##fl* (macro-inexact-+2) inexact-y)))
                              (macro-inexact-+1/2)))))))
    (##* beta (##conjugate zeta))))

(define-prim (##ctanh xi+ieta)
  ;; we assume that neither xi nor eta can be exact 0
  (let* ((xi  (macro-cpxnum-real xi+ieta))
         (eta (macro-cpxnum-imag xi+ieta))
         (abs-xi (##abs xi)))
    ;; the first two clauses of the cond are slightly modified from Kahan, see the discussion
    ;; https://github.com/racket/racket/issues/3324
    (cond ((##< (##fl/ (##flasinh (macro-flonum-max-normal)) (macro-inexact-+2)) abs-xi)
           (macro-cpxnum-make
            (if (##flonum? xi)
                (##flcopysign (macro-inexact-+1) xi)   ;; xi cannot be exact 0
                (if (##negative? xi) (macro-inexact--1) (macro-inexact-+1)))
            (if (##flonum? eta)
                (##flcopysign (macro-inexact-+0) eta) ;; eta cannot be exact 0
                (if (##negative? eta) (macro-inexact--0) (macro-inexact-+0)))))
          ((##< (##fl/ (##flasinh (macro-flonum-max-normal)) (macro-inexact-+4)) abs-xi)
           ;; in this case we use the formula from
           ;; https://proofwiki.org/wiki/Hyperbolic_Tangent_of_Complex_Number/Formulation_4
           (macro-cpxnum-make
            (if (##flonum? xi)
                (##flcopysign (macro-inexact-+1) xi)   ;; xi cannot be exact 0
                (if (##negative? xi) (macro-inexact--1) (macro-inexact-+1)))
            (let* ((eta (##inexact eta))
                   (eta*2 (##fl* eta (macro-inexact-+2))))
              (cond ((##flfinite? eta*2)
                     (##fl/ (##flsin eta*2)
                            (##cosh (##* 2 xi))))
                    ((##flfinite? eta)
                     (##fl/ (##fl* (macro-inexact-+2) (##flsin eta) (##flcos eta))
                            (##cosh (##* 2 xi))))
                    (else
                     (##flcopysign (macro-inexact-+0) eta))))))     ;; inexact zero is better than NaN.
          (else
           (let* ((t (##tan eta))                                   ;; sin(eta)/cos(eta) can't be exact 0, so can't be exact
                  (beta (##fl+ (macro-inexact-+1) (##flsquare t)))  ;; 1/cos^2(eta), can't be exact
                  (s (##sinh xi))                                   ;; sinh(xi), can't be exact zero, so can't be exact
                  (rho (##flsqrt (##fl+ (macro-inexact-+1)          ;; cosh(xi), can't be exact
                                        (##flsquare s)))))
             (if (##infinite? t)                                    ;; if sin(eta)/cos(eta) = infinity (how, I don't know)
                 (macro-cpxnum-make (##fl/ rho s)
                                    (##fl/ t))
                 (let ((one+beta*s^2 (##fl+ (macro-inexact-+1) (##fl* beta (##flsquare s)))))
                   (macro-cpxnum-make (##fl/ (##fl* beta (##fl* rho s))
                                             one+beta*s^2)
                                      (##fl/ t
                                             one+beta*s^2)))))))))
))

;;; End of Kahan's functions

(define-prim (##conjugate x)

  (define (type-error)
    (##fail-check-number 1 conjugate x))

  (macro-number-dispatch x (type-error)
    x x x x (macro-cpxnum-make (macro-cpxnum-real x)
                               (##negate (macro-cpxnum-imag x)))))

(define-prim (conjugate x)
  (macro-force-vars (x)
    (##conjugate x)))

(define-prim (##exp x)

  (define (type-error)
    (##fail-check-number 1 exp x))

  (macro-number-dispatch x (type-error)
    (if (##fxzero? x)
        1
        (##flexp (##fixnum->flonum x)))
    (##flexp (##exact-int->flonum x))
    (##flexp (##ratnum->flonum x))
    (##flexp x)
    (##make-polar (##exp (macro-cpxnum-real x))
                  (macro-cpxnum-imag x))))

(define-prim (exp x)
  (macro-force-vars (x)
    (##exp x)))

(define-prim (##flonum-full-precision? x)
  (let ((y (##flabs x)))
    (and (##fl< y (macro-inexact-+inf))
         (##fl<= (macro-flonum-min-normal) y))))

(define-prim (##log x #!optional (y (macro-absent-obj)))

  (define (type-error)
    (##fail-check-number 1 log x))

  (define (range-error)
    (##raise-range-exception 1 log x))

  (define (negative-log)
    (macro-if-cpxnum
     (macro-cpxnum-make (##log (##negate x)) (macro-inexact-+pi)) ;; imaginary part is not exact 0
     (range-error)))

  (define (exact-log x)

    ;; x is positive, x is not 1.

    ;; There are three places where just converting to a flonum and
    ;; taking the flonum logarithm doesn't work well.
    ;; 1. Overflow in the conversion
    ;; 2. Underflow in the conversion (or even loss of precision
    ;;    because of a denormalized conversion result)
    ;; 3. When the number is close to 1.

    (let ((float-x (##exact->inexact x)))
      (cond ((##= x float-x)
             (##fllog float-x)) ;; first, we trust the builtin flonum log

            ((##not (##flonum-full-precision? float-x))

             ;; direct conversion to flonum could incur massive relative
             ;; rounding errors, or would just lead to an infinite result
             ;; so we tolerate more than one rounding error in the calculation

             (let* ((wn (##integer-length (##numerator x)))
                    (wd (##integer-length (##denominator x)))
                    (p  (##fx- wn wd))
                    (float-p (##fixnum->flonum p))
                    (partial-result (##fllog
                                     (##exact->inexact
                                      (##* x (##expt 2 (##fx- p)))))))
               (##fl+ (##fl* float-p
                             (macro-inexact-log-2))
                      partial-result)))

            ((or (##fl< (macro-inexact-exp-+1/2) float-x)
                 (##fl< float-x (macro-inexact-exp--1/2)))

             ;; here the absolute value of the logarithm is at least 0.5,
             ;; so there is less rounding error in the final result.

             (##fllog float-x))

            (else

             ;; use ln1p for arguments near one.

             (##fllog1p (##exact->inexact (##- x 1)))))))

  (define (complex-log-magnitude x)

    (define (log-mag a b)
      ;; both are finite, 0 < a <= b
      (let* ((c (##/ a b))
             (approx-mag (##* b (##sqrt (##+ 1 (##* c c))))))
        (if (or (##exact? approx-mag)
                (and (##flonum-full-precision? approx-mag)
                     (or (##fl< (macro-inexact-exp-+1/2) approx-mag)
                         (##fl< approx-mag (macro-inexact-exp--1/2)))))
            ;; log composed with magnitude will compute a relatively accurate answer
            (##log approx-mag)
            (let ((a (##inexact->exact a))
                  (b (##inexact->exact b)))
              (##* 1/2 (exact-log (##+ (##* a a) (##* b b))))))))

    (let ((abs-r (##abs (##real-part x)))
          (abs-i (##abs (##imag-part x))))

      ;; abs-i is not exact 0
      (cond ((or (and (##flonum? abs-r)
                      (##fl= abs-r (macro-inexact-+inf)))
                 (and (##flonum? abs-i)
                      (##fl= abs-i (macro-inexact-+inf))))
             (macro-inexact-+inf))
            ;; neither abs-r or abs-i is infinite
            ((and (##flonum? abs-r)
                  (##flnan? abs-r))
             abs-r)
            ;; abs-r is not a NaN
            ((and (##flonum? abs-i)
                  (##flnan? abs-i))
             abs-i)
            ;; abs-i is not a NaN
            ((##zero? abs-r)
             (let ((temp (##log abs-i)))
               (if (##eqv? abs-r 0)
                   temp
                   (##exact->inexact temp))))
            ;; abs-r is not zero
            ((##zero? abs-i)
             ;; abs-i is an inexact zero
             (##exact->inexact (##log abs-r)))
            ;; neither absi nor abs-r are zero
            (else
             (if (##< abs-r abs-i)
                 (log-mag abs-r abs-i)
                 (log-mag abs-i abs-r))))))

  (if (##eq? y (macro-absent-obj))
      (macro-number-dispatch x (type-error)
        (if (##fxzero? x)
            (range-error)
            (if (##fxnegative? x)
                (negative-log)
                (if (##eqv? x 1)
                    0
                    (exact-log x))))
        (if (##bignum.negative? x)
            (negative-log)
            (exact-log x))
        (if (##negative? (macro-ratnum-numerator x))
            (negative-log)
            (exact-log x))
        (if (or (##flnan? x)         ;; this treatment matches R7RS and SBCL
                (##not (##flnegative?
                        (##flcopysign (macro-inexact-+1) x))))
            (##fllog x)
            (negative-log))
        (##make-rectangular (complex-log-magnitude x) (##angle x)))
      (##log2 x y)))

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


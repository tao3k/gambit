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

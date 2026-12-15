;;;============================================================================

;;; File: "_num/arithmetic.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2004-2026 by Brad Lucier, All Rights Reserved.

;;;============================================================================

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


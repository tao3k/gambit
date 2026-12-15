;;;============================================================================

;;; File: "_num/exact-int-ops.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2004-2026 by Brad Lucier, All Rights Reserved.

;;;============================================================================

;;;----------------------------------------------------------------------------

;;; Exact integer operations
;;; ------------------------

(define (##exact-int.= x y)
  (##fx= 0 (##exact-int.compare x y)))

(define (##exact-int.< x y)
  (##fx= -1 (##exact-int.compare x y)))

(define (##exact-int.compare x y)

  ;; returns -1 if x < y, 0 if x = y, or 1 if x > y

  (define (compare x y x-smaller)
    (##declare (not interrupts-enabled))
    (let ((x-digits (##bignum.adigit-length x))
          (y-digits (##bignum.adigit-length y)))
      (cond ((##fx< x-digits y-digits) x-smaller)
            ((##fx< y-digits x-digits) (##fx- x-smaller))
            (else
             (let loop ((i (##fx- x-digits 1)))
               (cond ((##fx< i 0) 0)
                     ((##bignum.adigit-< x y i) -1)
                     ((##bignum.adigit-< y x i) 1)
                     (else
                      (loop (##fx- i 1)))))))))

  (macro-exact-int-dispatch-no-error x

    (macro-exact-int-dispatch-no-error y ;; x = fixnum
      (cond ((##fx< x y) -1)
            ((##fx= x y)  0)
            (else         1))
      (if (##bignum.negative? y) 1 -1))

    (macro-exact-int-dispatch-no-error y ;; x = bignum
      (if (##bignum.negative? x) -1 1)
      (if (##bignum.negative? x)
          (if (##bignum.negative? y) (compare x y 1) -1)
          (if (##bignum.negative? y) 1 (compare x y -1))))))

(define-prim (##exact-int.*-expt2 x y)
  (if (##fxnegative? y)
      (##/ x (##arithmetic-shift 1 (##fx- y)))
      (##arithmetic-shift x y)))

(define-prim (##exact-int.div x y #!optional (need-quotient? #t) (keep-dividend? #t))

  (define (big-quotient x y)
    (let* ((x-negative? (##negative? x))
           (abs-x (if x-negative?
                      (begin
                        ;; (##negate (##least-fixnum)) always returns the same bignum!
                        ;; So don't have ##bignum.div overwrite it!
                        (set! keep-dividend? (##eqv? x (##least-fixnum)))
                        (##negate x))
                      x))
           (y-negative? (##negative? y))
           (abs-y (if y-negative?
                      (##negate y)
                      y)))
      (if (##< abs-x abs-y)
          (macro-make-qr 0 x)

          ;; at least one of x and y is a bignum, so
          ;; here abs-x must be a bignum

          (let ((result (##bignum.div abs-x abs-y need-quotient? keep-dividend?)))

            (if (and need-quotient?
                     (##not (##eq? x-negative? y-negative?)))
                (macro-make-qr (##negate (macro-qr-q result))
                               (if x-negative?
                                   (##negate (macro-qr-r result))
                                   (macro-qr-r result)))
                (if x-negative?
                    (macro-make-qr (macro-qr-q result)
                                   (##negate (macro-qr-r result)))
                    result))))))

  (cond ((##eqv? y 1)
         (macro-make-qr x 0))
        ((##eqv? y -1)
         (macro-make-qr (##negate x) 0))
        ((##eq? x y)              ;; can come up in rational arithmetic
         (macro-make-qr 1 0))
        (else
         (macro-exact-int-dispatch-no-error x

           (macro-exact-int-dispatch-no-error y ;; x = fixnum
             (macro-make-qr (##fxquotient x y) ;; note: y can't be -1
                            (##fxremainder x y))
             (if (##fx< (macro-min-bignum-adigits) (##bignum.adigit-length y))
                 ;; y has at least enough adigits, so
                 ;; (abs y) > (abs x)
                 (macro-make-qr 0 x)
                 (big-quotient x y)))

           (macro-exact-int-dispatch-no-error y ;; x = bignum
             (big-quotient x y)
             (if (##fx< 1 (##fx- (##bignum.adigit-length y)
                                 (##bignum.adigit-length x)))
                 ;; x and y are bignums, and y has at least two more adigits
                 ;; than x, so (abs y) > (abs x)
                 (macro-make-qr 0 x)
                 (big-quotient x y)))))))


(define-prim (##exact-int.sqrt x)

  ;; Derived from the paper "Karatsuba Square Root" by Paul Zimmermann,
  ;; INRIA technical report RR-3805, 1999.  (Used in gmp 4.*)

  ;; Note that the statement of the theorem requires that
  ;; b/4 <= high-order digit of x < b which can be impossible when b is a
  ;; power of 2; the paper later notes that it is the lower bound that is
  ;; necessary, which we preserve.

  (macro-exact-int-dispatch-no-error x

    ;; Here we assume that we have at least as much precision as
    ;; IEEE double precision, that we round to nearest, and that
    ;; fixnums have no more than 64 bits.

    ;; Here's why this works.

    ;; The three functions ##fixnum->flonum, ##flsqrt, and
    ;; ##flonum->fixnum are all monotone, in that if the
    ;; argument is increased, the result does not decrease.
    ;; So for each fixnum i such that (* i i) and (+ (* i i) (* 2 i))
    ;; are fixnums, check that

    ;; (##exact-int.sqrt (* i i)) => i and
    ;; (##exact-int.sqrt (+ (* i i) (* 2 i))) => i

    ;; and this will be true of all fixnums in between.
    ;; And that is all fixnums.  So we ran a code to check this.

    (let* ((s (##flonum->fixnum (##flsqrt (##fixnum->flonum x))))
           (s^2? (##fxsquare? s)))
      ;; if ##fixnum->flonum rounded up, then s^2 may not be a
      ;; fixnum, so we need to check for that here
      (if s^2?
          (let ((r (##fx- x s^2?)))
            (if (##fxnegative? r)
                (macro-make-sr (##fx- s 1)
                               (##fx+ r (##fx* s 2) -1))
                (macro-make-sr s r)))
          (let* ((s (##fx- s 1))
                 (r (##fx- x (##fxsquare s))))
            (macro-make-sr s r))))

    (let ((length/4
           (##fxarithmetic-shift-right
            (##fx+ (##integer-length x) 1)
            2)))
      (let* ((s-prime&r-prime
              (##exact-int.sqrt
               (##arithmetic-shift
                x
                (##fx- (##fxarithmetic-shift-left length/4 1)))))
             (s-prime
              (macro-sr-s s-prime&r-prime))
             (r-prime
              (macro-sr-r s-prime&r-prime)))
        (let* ((qu
                (##exact-int.div
                 (##+ (##arithmetic-shift r-prime length/4)
                      (##extract-bit-field length/4 length/4 x))
                 (##arithmetic-shift s-prime 1)
                 #t           ;; need-quotient?
                 #f))         ;; keep-dividend?
               (q
                (macro-qr-q qu))
               (u
                (macro-qr-r qu)))
          (let ((s
                 (##+ (##arithmetic-shift s-prime length/4) q))
                (r
                 (##- (##+ (##arithmetic-shift u length/4)
                           (##extract-bit-field length/4 0 x))
                      (##* q q))))
            (if (##negative? r)
                (macro-make-sr (##- s 1)
                               (##+ r
                                    (##- (##arithmetic-shift s 1) 1)))
                (macro-make-sr s
                               r))))))))

(define-prim (##integer-sqrt x)

  (define (type-error)
    (##fail-check-exact-integer 1 integer-sqrt x))

  (define (range-error)
    (##raise-range-exception 1 integer-sqrt x))

  (if (macro-exact-int? x)
      (if (##negative? x)
          (range-error)
          (macro-sr-s (##exact-int.sqrt x)))
      (type-error)))

(define-prim (integer-sqrt x)
  (macro-force-vars (x)
    (##integer-sqrt x)))

(define-prim (##exact-integer-sqrt x)

  (define (type-error)
    (##fail-check-exact-integer 1 exact-integer-sqrt x))

  (define (range-error)
    (##raise-range-exception 1 exact-integer-sqrt x))

  (if (macro-exact-int? x)
      (if (##negative? x)
          (range-error)
          (##exact-int.sqrt x))
      (type-error)))

(define-prim (exact-integer-sqrt x)
  (macro-force-vars (x)
    (##exact-integer-sqrt x)))


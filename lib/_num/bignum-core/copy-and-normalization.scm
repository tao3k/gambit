(define-prim (##bignum.copy x)
  (##bignum.make (##bignum.adigit-length x) x #f))

(define-prim (##bignum.make-zeros n)
  (##bignum.make n #f #f))

;;; Bignum addition and subtraction.

(define-prim (##bignum.+ x y)

  ;; x is an unnormalized bignum, y is an unnormalized bignum

  (define (add x x-length y y-length)
    (let* ((result-length
            (##fx+ y-length
                   (if (##eq? (##bignum.negative? x)
                              (##bignum.negative? y))
                       1
                       0)))
           (result
            (##bignum.make result-length y #f)))

      (##declare (not interrupts-enabled))

      (let loop ((i 0)
                 (carry 0))
        (if (##fx< i x-length)
            (loop (##fx+ i 1)
                  (##bignum.adigit-add! result i x i carry))
            (##bignum.propagate-carry-and-normalize!
             result
             result-length
             x-length
             (##bignum.negative? x)
             (##fxzero? carry))))))

  (let ((x-length (##bignum.adigit-length x))
        (y-length (##bignum.adigit-length y)))
    (if (##fx< x-length y-length)
        (add x x-length y y-length)
        (add y y-length x x-length))))

(define-prim (##bignum.- x y)

  ;; x is an unnormalized bignum, y is an unnormalized bignum

  (let ((x-length (##bignum.adigit-length x))
        (y-length (##bignum.adigit-length y)))
    (if (##fx< x-length y-length)

        (let* ((result-length
                (##fx+ y-length
                       (if (##eq? (##bignum.negative? x)
                                  (##bignum.negative? y))
                           0
                           1)))
               (result
                (##bignum.make result-length y #t)))

          (##declare (not interrupts-enabled))

          (let loop1 ((i 0)
                      (carry 1))
            (if (##fx< i x-length)
                (loop1 (##fx+ i 1)
                       (##bignum.adigit-add! result i x i carry))
                (##bignum.propagate-carry-and-normalize!
                 result
                 result-length
                 x-length
                 (##bignum.negative? x)
                 (##fxzero? carry)))))

        (let* ((result-length
                (##fx+ x-length
                       (if (##eq? (##bignum.negative? x)
                                  (##bignum.negative? y))
                           0
                           1)))
               (result
                (##bignum.make result-length x #f)))

          (##declare (not interrupts-enabled))

          (let loop2 ((i 0)
                      (borrow 0))
            (if (##fx< i y-length)
                (loop2 (##fx+ i 1)
                       (##bignum.adigit-sub! result i y i borrow))
                (##bignum.propagate-carry-and-normalize!
                 result
                 result-length
                 y-length
                 (##not (##bignum.negative? y))
                 (##not (##fxzero? borrow)))))))))

(define-prim (##bignum.propagate-carry-and-normalize!
              result
              result-length
              i
              borrow?
              propagate?)

  (##declare (not interrupts-enabled))

  (if (##eq? borrow? propagate?)
      (if borrow?

          (let loop1 ((i i)
                      (borrow 1))
            (if (and (##not (##fxzero? borrow))
                     (##fx< i result-length))
                (loop1 (##fx+ i 1)
                       (##bignum.adigit-dec! result i))
                (##bignum.normalize! result)))

          (let loop2 ((i i)
                      (carry 1))
            (if (and (##not (##fxzero? carry))
                     (##fx< i result-length))
                (loop2 (##fx+ i 1)
                       (##bignum.adigit-inc! result i))
                (##bignum.normalize! result))))

      (##bignum.normalize! result)))

(define-prim (##bignum->fixnum? bn)
  (let* ((i
          (##fx- (##bignum.mdigit-length bn) 1))
         (n
          (##bignum.mdigit-ref bn i))
         (bias
          (if (##fx< (##fx* 2 n) ##bignum.mdigit-base)
              0
              ##bignum.mdigit-base-minus-1)))
    (let loop ((n (##fx- n bias))
               (i (##fx- i 1)))
      (if (##fx< i 0)
          (if (##fx= 0 bias)
              n
              (##fx+? n -1))
          (let ((n1 (##fx*? n ##bignum.mdigit-base)))
            (and n1
                 (let ((n2 (##fx+? n1 (##fx- (##bignum.mdigit-ref bn i) bias))))
                   (and n2
                        (loop n2
                              (##fx- i 1))))))))))

(define-prim (##bignum.normalize! result)

  (##declare (not interrupts-enabled))

  (or (##bignum->fixnum? result)

      (let ((n (##fx- (##bignum.adigit-length result) 1)))

        (cond ((##bignum.adigit-zero? result n)

               ;; result is a bignum of the form:
               ;;   0000 abcd .... efgh (adigits in binary)
               ;;    n   n-1        0   (adigit index)

               ;; we know result represents a nonnegative integer
               ;; must check if adigits abcd .... are also 0000

               (let loop1 ((i (##fx- n 1)))
                 (cond ((##fx< i 0)
                        ;; all adigits are 0000
                        0)
                       ((##bignum.adigit-zero? result i)
                        ;; continue skipping top adigits that are 0000
                        (loop1 (##fx- i 1)))
                       ((##bignum.adigit-negative? result i)
                        ;; result is a bignum of the form:
                        ;;   0000 .... 0000 1bcd .... efgh (adigits in binary)
                        ;;    n         i+1  i         0   (adigit index)
                        ;; so we must include adigit i+1 to avoid result
                        ;; being interpreted as a negative integer
                        (##bignum.adigit-shrink! result (##fx+ i 2)))
                       (else
                        ;; result is a bignum of the form:
                        ;;   0000 .... 0000 0bcd .... efgh (adigits in binary)
                        ;;    n         i+1  i         0   (adigit index)
                        ;; with 0bcd != 0000, so the top 0000 adigits can
                        ;; be removed without changing the sign of result
                        (##bignum.adigit-shrink! result (##fx+ i 1))))))

              ((##bignum.adigit-ones? result n)

               ;; result is a bignum of the form:
               ;;   1111 abcd .... efgh (adigits in binary)
               ;;    n   n-1        0   (adigit index)

               ;; we know result represents a negative integer
               ;; must check if adigits abcd .... are also 1111

               (let loop2 ((i (##fx- n 1)))
                 (cond ((##fx< i 0)
                        ;; all adigits are 1111
                        -1)
                       ((##bignum.adigit-ones? result i)
                        ;; continue skipping top adigits that are 1111
                        (loop2 (##fx- i 1)))
                       ((##not (##bignum.adigit-negative? result i))
                        ;; result is a bignum of the form:
                        ;;   1111 .... 1111 0bcd .... efgh (adigits in binary)
                        ;;    n         i+1  i         0   (adigit index)
                        ;; so we must include adigit i+1 to avoid result
                        ;; being interpreted as a nonnegative integer
                        (##bignum.adigit-shrink! result (##fx+ i 2)))
                       (else
                        ;; result is a bignum of the form:
                        ;;   1111 .... 1111 1bcd .... efgh (adigits in binary)
                        ;;    n         i+1  i         0   (adigit index)
                        ;; with 1bcd != 1111, so the top 1111 adigits can
                        ;; be removed without changing the sign of result
                        (##bignum.adigit-shrink! result (##fx+ i 1))))))

              (else
               result)))))

(macro-if-enable-assert-normalized-exact-int

 (define-prim (##bignum.normalized? x)
   (let ((n (##fx- (##bignum.adigit-length x) 1)))
     (and (##fx>= n 0)
          (cond ((##bignum.adigit-zero? x n)
                 (and (##fx> n 0)
                      (##bignum.adigit-negative? x (##fx- n 1))))
                ((##bignum.adigit-ones? x n)
                 (and (##fx> n 0)
                      (##not (##bignum.adigit-negative? x (##fx- n 1)))))
                (else
                 #t))))))


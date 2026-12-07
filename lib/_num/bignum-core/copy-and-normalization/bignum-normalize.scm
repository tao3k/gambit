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


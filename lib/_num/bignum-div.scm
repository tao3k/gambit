;;;============================================================================

;;; File: "_num/bignum-div.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2004-2026 by Brad Lucier, All Rights Reserved.

;;;============================================================================

;;; Bignum division.

(cond-expand
  (use-pairs-for-rb-structures
   (##define-macro (macro-make-rb r b) `(##cons ,r ,b))
   (##define-macro (macro-rb-r rb)     `(##car ,rb))
   (##define-macro (macro-rb-b rb)     `(##cdr ,rb)))
  (else
   (##define-macro (macro-make-rb r b) `(##values ,r ,b))
   (##define-macro (macro-rb-r rb)     `(##values-ref ,rb 0))
   (##define-macro (macro-rb-b rb)     `(##values-ref ,rb 1))))

(define ##reciprocal-cache (##make-table-aux 0 #f #t #f ##eq?))

(define ##bignum.mdigit-width/2
  (##fxquotient (##bignum.mdigit-width) 2))

(define ##bignum.mdigit-base*16
  (##fx* ##bignum.mdigit-base 16))

(define-prim (##bignum.div u v #!optional (need-quotient? #t) (keep-dividend? #t))

  ;; u is an unnormalized bignum, v is a normalized exact-int
  ;; 0 < v <= u

  (define (reciprocal v bits)

    ;; computes an approximation to the reciprocal of
    ;; .v1 v2 v3 ...
    ;; where v1 is the highest set bit of v; the reciprocal is of the form
    ;; xx . xxxxxxxxxxxxxxxxxxx where there are bits + 1 bits to the
    ;; right of the binary point. The reciprocal is always <= 2.
    ;; See Knuth, volume 2, Algorithm R in Section 4.3.3

    ;; this procedure returns a rb structure containing the reciprocal
    ;; in the r field and the number of bits in the b field

    (let ((cached-rb (##table-ref ##reciprocal-cache v #f)))
      (if (and cached-rb
               (##not (##fx< (macro-rb-b cached-rb) bits)))
          cached-rb
          (let ((v-length (##integer-length v)))

            (define (recip v bits)
              (cond ((and cached-rb
                          (##not (##fx< (macro-rb-b cached-rb) bits)))
                     cached-rb)
                    ((##fx<= bits ##bignum.mdigit-width/2)
                     (macro-make-rb
                      (##fxquotient
                       ##bignum.mdigit-base*16
                       (##arithmetic-shift
                        v
                        (##fx- ##bignum.mdigit-width/2 -3 v-length)))
                      ##bignum.mdigit-width/2))
                    (else
                     (let* ((high-bits
                             (##fxarithmetic-shift-right
                              (##fx+ bits 1)
                              1))
                            (z-bits      ;; >= high-bits + 1 to right of point
                             (recip v high-bits))
                            (z           ;; high-bits + 1 to right of point
                             (##arithmetic-shift
                              (macro-rb-r z-bits)
                              (##fx- high-bits (macro-rb-b z-bits))))
                            (v-bits      ;; bits + 3 to right of point
                             (##arithmetic-shift
                              v
                              (##fx- (##fx+ bits 3)
                                     v-length)))
                            (v*z*z       ;; 2 * high-bits + bits + 5 to right
                             (##* v-bits (##exact-int.square z)))
                            (two-z       ;; 2 * high-bits + bits + 5 to right
                             (##arithmetic-shift
                              z
                              (##fx+ high-bits (##fx+ bits 5))))
                            (temp
                             (##- two-z v*z*z))
                            (bits-to-shift
                             (##fx+ 4 (##fx+ high-bits high-bits)))
                            (shifted-temp
                             (##arithmetic-shift
                              temp
                              (##fx- bits-to-shift))))
                       (if (##fx< (##first-set-bit temp) bits-to-shift)
                           (macro-make-rb (##+ shifted-temp 1) bits)
                           (macro-make-rb shifted-temp bits))))))

            (let ((rb (recip v bits)))
              (##table-set! ##reciprocal-cache v rb)
              rb)))))

  (define (naive-div u v)

    ;; u is a normalized bignum, v is a possibly unnormalized bignum
    ;; u >= v >= ##bignum.mdigit-base
    ;; Based on Algorithm D of Knuth, Volume 2, Section 4.3.1

    (define (estimate-q-hat top-bits-of-u v_n-1 v_n-2)
      (let ((q-hat
             (##bignum.mdigit-quotient top-bits-of-u 2 v_n-1))
            (u_n+j-2
             (##bignum.mdigit-ref top-bits-of-u 0 )))
        (let ((r-hat
               (##bignum.mdigit-remainder top-bits-of-u 2 v_n-1 q-hat)))
          (if (or (##fx= q-hat ##bignum.mdigit-base)
                  (##bignum.mdigit-test? q-hat v_n-2 r-hat u_n+j-2))
              (let ((q-hat
                     (##fx- q-hat 1))
                    (r-hat
                     (##fx+ r-hat v_n-1)))
                (if (and (##fx< r-hat ##bignum.mdigit-base)
                         (or (##fx= q-hat ##bignum.mdigit-base)
                             (##bignum.mdigit-test? q-hat v_n-2 r-hat u_n+j-2)))
                    (##fx- q-hat 1)
                    q-hat))
              q-hat))))

    (define (subtract-multiple-of-v u v q-hat n j)
      ;; subtracts q-hat * v from u, starting at mdigit j, returns final q-hat
      (##declare (not interrupts-enabled))
      (if (##fx= q-hat 0)
          q-hat
          (let loop4 ((i j)
                      (k 0)
                      (borrow 0))
            (if (##fx< k n)
                (loop4 (##fx+ i 1)
                       (##fx+ k 1)
                       (##bignum.mdigit-div! u i v k q-hat borrow))
                (let* ((borrow  (if (or (##fxzero? borrow)
                                        (##fx= i (##bignum.mdigit-length u))
                                        (##fx= (##bignum.mdigit-ref u i) 0))
                                    borrow
                                    (##bignum.mdigit-div! u i ##bignum.adigit-zeros 0 q-hat borrow))))
                  (if (##fx< borrow 0)
                      (let loop5 ((i j)
                                  (l 0)
                                  (carry 0))
                        (if (##fx< l n)
                            (loop5 (##fx+ i 1)
                                   (##fx+ l 1)
                                   (##bignum.mdigit-mul! u i v l 1 carry))
                            (begin
                              (if (and (##fx= carry 1)
                                       (not (or (##fx= i (##bignum.mdigit-length u))
                                                (##fx= (##bignum.mdigit-ref u i) 0))))
                                  (##bignum.mdigit-mul! u i ##bignum.adigit-zeros 0 1 carry))
                              (##fx- q-hat 1))))
                      q-hat))))))


    (let ((u-bits
           (##integer-length u))
          (v-bits
           (##integer-length v)))
      (let* ((n
              (##bignum.mdigit-div (fx+ v-bits (##bignum.mdigit-width) -1)))
             (temp
              ;; need three mdigits for top-bits-of-u
              (##bignum.make-zeros
               (##bignum.adigit-div (##fx+ (##fx* 3 (##bignum.mdigit-width))
                                           (##bignum.adigit-width)
                                           -1))))
             (top-2*mdigit-width-bits-of-v
              (##bignum.arithmetic-shift-into! v (##fx- (##fx* (##bignum.mdigit-width) 2) v-bits) temp))
             (v_n-1
              (##bignum.mdigit-ref top-2*mdigit-width-bits-of-v 1))
             (v_n-2
              (##bignum.mdigit-ref top-2*mdigit-width-bits-of-v 0)))

        ;; Knuth says to simplify things by shifting u and v so that
        ;; the top nonzero mdigit of v is >= mdigit-base/2

        ;; We're not going to do the shift, but we're going to use that idea.

        ;; This strategy does a bit more work, but generates less garbage.

        (let* ((q-bits                             ;; maximum number of possible bits in q
                (##fx+ (##fx- u-bits v-bits) 2))   ;; 1 is not always sufficient...
               (q-adigits
                (##bignum.adigit-div (fx+ q-bits (##bignum.adigit-width) -1)))
               (q-mdigits
                (##bignum.mdigit-div (fx+ q-bits (##bignum.mdigit-width) -1)))
               (q
                (and need-quotient?
                     (##fx> q-mdigits 1) ;; result might be bignum
                     (##bignum.make-zeros q-adigits)))
               (u
                (if keep-dividend?
                    ;; copy u
                    (##bignum.copy u)
                    ;; overwrite u with remainder
                    u)))
          (if (##fx= q-mdigits 1)
              ;; final result can't be bignum
              (let* ((top-bits-of-u
                      (##bignum.arithmetic-shift-into!
                       u
                       (##fx- (##fx* 2 (##bignum.mdigit-width)) v-bits)
                       temp))
                     (q-hat-estimate
                      (estimate-q-hat top-bits-of-u v_n-1 v_n-2))
                     (q-hat
                      (subtract-multiple-of-v u v q-hat-estimate n 0)))
                (macro-make-qr (and need-quotient? q-hat)
                               (##bignum.normalize! u)))
              ;; final result may be bignum
              (let loop3 ((j (##fx- q-mdigits 1)))
                (if (##not (##fx< j 0))
                    (let* ((top-bits-of-u
                            (##bignum.arithmetic-shift-into!
                             u
                             (##fx- (##fx* (##fx- 2 j) (##bignum.mdigit-width)) v-bits)
                             temp))
                           (q-hat-estimate
                            (estimate-q-hat top-bits-of-u v_n-1 v_n-2))
                           (q-hat
                            (subtract-multiple-of-v u v q-hat-estimate n j)))
                      (and need-quotient? (##bignum.mdigit-set! q j q-hat))
                      (loop3 (##fx- j 1)))
                    (macro-make-qr (and need-quotient? (##bignum.normalize! q))
                                   (##bignum.normalize! u)))))))))

  (define (div-one u v)
    (let ((m
           (let loop6 ((i (##fx- (##bignum.mdigit-length u) 1)))
             (if (##fx< 0 (##bignum.mdigit-ref u i))
                 (##fx+ i 1)
                 (loop6 (##fx- i 1))))))
      (let ((work-u
             (##bignum.make-zeros
              (##bignum.adigit-div (##fx+ (##fx* 2 (##bignum.mdigit-width))
                                          (##bignum.adigit-width)
                                          -1))))
            (q
             (and need-quotient?
                  (##bignum.make-zeros (##bignum.adigit-length u)))))

        (##declare (not interrupts-enabled))

        (let loop7 ((i m)
                    (r-hat 0))
          (##bignum.mdigit-set!
           work-u
           1
           r-hat)
          (##bignum.mdigit-set!
           work-u
           0
           (##bignum.mdigit-ref u (##fx- i 1)))
          (let ((q-hat (##bignum.mdigit-quotient work-u 1 v)))
            (let ((r-hat (##bignum.mdigit-remainder work-u 1 v q-hat)))
              (and need-quotient? (##bignum.mdigit-set! q (##fx- i 1) q-hat))
              (if (##fx< 1 i)
                  (loop7 (##fx- i 1)
                         r-hat)
                  (let ()
                    (##declare (interrupts-enabled))
                    (macro-make-qr (and need-quotient? (##bignum.normalize! q))
                                   r-hat)))))))))

  (define (big-divide u v)

    ;; u and v are positive bignums

    (let ((v-length (##integer-length v))
          (v-first-set-bit (##first-set-bit v)))
      ;; first we check whether it may be beneficial to shift out
      ;; low-order zero bits of v
      (if (##fx>= v-first-set-bit
                  (##fxarithmetic-shift-right v-length 1))
          (let ((reduced-quotient
                 (##exact-int.div
                  (##bignum.arithmetic-shift u (##fx- v-first-set-bit))
                  (##bignum.arithmetic-shift v (##fx- v-first-set-bit))
                  #t          ;; need-quotient?
                  #f          ;; keep-dividend?
                  ))
                (extra-remainder
                 (##extract-bit-field v-first-set-bit 0 u)))
            (macro-make-qr (macro-qr-q reduced-quotient)
                           (##+ (##arithmetic-shift
                                 (macro-qr-r reduced-quotient)
                                 v-first-set-bit)
                                extra-remainder)))
          (if (##fx< v-length ##bignum.fft-mul-min-width)
              (naive-div u v)
              (let* ((u-length (##integer-length u))
                     (length-difference (##fx- u-length v-length)))
                (if (##fx< length-difference ##bignum.fft-mul-min-width)
                    (naive-div u v)
                    (let* ((z-bits (reciprocal v length-difference))
                           (z (macro-rb-r z-bits))
                           (bits (macro-rb-b z-bits)))
                      (let ((test-quotient
                             (##bignum.arithmetic-shift
                              (##* (##bignum.arithmetic-shift
                                    u
                                    (##fx- length-difference
                                           (##fx- u-length 2)))
                                   (##bignum.arithmetic-shift
                                    z
                                    (##fx- length-difference bits)))
                              (##fx- -3 length-difference))))
                        (let ((rem (##- u (##* test-quotient v))))
                          ;; I believe, and I haven't found any counterexamples in my tests
                          ;; to disprove it, that test-quotient can be off by at most +-1.
                          ;; I can't prove this, however, so we put in the following loops.

                          ;; Especially note that our reciprocal does not satisfy the
                          ;; error bounds in Knuth's volume 2 in perhaps a vain effort to
                          ;; save some computations. perhaps this should be fixed.  blah.

                          (cond ((##negative? rem)
                                 (let loop ((test-quotient test-quotient)
                                            (rem rem))
                                   (let ((test-quotient (##- test-quotient 1))
                                         (rem (##+ rem v)))
                                     (if (##negative? rem)
                                         (loop test-quotient rem)
                                         (macro-make-qr test-quotient rem)))))
                                ((##< rem v)
                                 (macro-make-qr test-quotient
                                                rem))
                                (else
                                 (let loop ((test-quotient test-quotient)
                                            (rem rem))
                                   (let ((test-quotient (##+ test-quotient 1))
                                         (rem (##- rem v)))
                                     (if (##< rem v)
                                         (macro-make-qr test-quotient rem)
                                         (loop test-quotient rem)))))))))))))))

  (macro-exact-int-dispatch-no-error v
    (if (##fx< v ##bignum.mdigit-base)
        (div-one u v)
        (begin
          ;; here it's probably not worth the extra cycles to check whether
          ;; a subtraction would be sufficient, i.e., we don't call
          ;; short-divisor-or-quotient-divide
          (naive-div u (##fixnum->bignum v))))
    (if (use-fast-bignum-algorithms)
        (big-divide u v)
        (naive-div u v))))


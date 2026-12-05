;;;============================================================================

;;; File: "_num/gcd-round.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2004-2026 by Brad Lucier, All Rights Reserved.

;;;============================================================================

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; gcd, lcm

(define-primitive (gcd2 x y)

  ;; We're going to write this assuming that every
  ;; other routine like ##abs, ##negate, ##exact->inexact,
  ;; etc, return #f if, e.g., bignums don't exist and an
  ;; operation would otherwise return a bignum.

  (##define-macro (type-error-on-x) `'(1))
  (##define-macro (type-error-on-y) `'(2))
  (##define-macro (fixnum-overflow) `#f)

  (define (fast-gcd u v)

    ;; See the paper "Fast Reduction and Composition of Binary
    ;; Quadratic Forms" by Arnold Schoenhage.  His algorithm and proof
    ;; are derived from, and basically the same for, his Controlled
    ;; Euclidean Descent algorithm for gcd, which is outlined in
    ;; Section 7.2.1 of the following book:
    ;; @book {MR1290996,
    ;;     AUTHOR = {Sch\"{o}nhage, Arnold and Grotefeld, Andreas F. W. and Vetter,
    ;;               Ekkehart},
    ;;      TITLE = {Fast algorithms},
    ;;       NOTE = {A multitape Turing machine implementation},
    ;;  PUBLISHER = {Bibliographisches Institut, Mannheim},
    ;;       YEAR = {1994},
    ;;      PAGES = {x+297},
    ;;       ISBN = {3-411-16891-9},
    ;;    MRCLASS = {68Q05 (11Y16 68Q25)},
    ;;   MRNUMBER = {1290996},
    ;; MRREVIEWER = {Jeffrey O. Shallit},
    ;; }
    ;; This algorithm has complexity log N times a
    ;; constant times the complexity of a multiplication of the same
    ;; size.  We don't use it until we get to about 6800 bits.  Note
    ;; that this is the same place that we start using FFT
    ;; multiplication and fast division with Newton's method for
    ;; finding inverses.

    ;; Niels Mo"ller has written two papers about an improved version
    ;; of this algorithm that he wrote for GMP.

    ;; assumes u and v are nonnegative exact ints

    (define (make-gcd-matrix A_11 A_12
                             A_21 A_22)
      (##vector A_11 A_12
                A_21 A_22))

    (define (gcd-matrix_11 A)
      (##vector-ref A 0))

    (define (gcd-matrix_12 A)
      (##vector-ref A 1))

    (define (gcd-matrix_21 A)
      (##vector-ref A 2))

    (define (gcd-matrix_22 A)
      (##vector-ref A 3))

    (define (make-gcd-vector v_1 v_2)
      (##vector v_1 v_2))

    (define (gcd-vector_1 v)
      (##vector-ref v 0))

    (define (gcd-vector_2 v)
      (##vector-ref v 1))

    (define gcd-matrix-identity '#(1 0
                                   0 1))

    (define (gcd-matrix-multiply A B)
      (cond ((##eq? A gcd-matrix-identity)
             B)
            ((##eq? B gcd-matrix-identity)
             A)
            (else
             (let ((A_11 (gcd-matrix_11 A)) (A_12 (gcd-matrix_12 A))
                   (A_21 (gcd-matrix_21 A)) (A_22 (gcd-matrix_22 A))
                   (B_11 (gcd-matrix_11 B)) (B_12 (gcd-matrix_12 B))
                   (B_21 (gcd-matrix_21 B)) (B_22 (gcd-matrix_22 B)))
               (make-gcd-matrix (##+ (##* A_11 B_11)
                                     (##* A_12 B_21))
                                (##+ (##* A_11 B_12)
                                     (##* A_12 B_22))
                                (##+ (##* A_21 B_11)
                                     (##* A_22 B_21))
                                (##+ (##* A_21 B_12)
                                     (##* A_22 B_22)))))))

    (define (gcd-matrix-multiply-strassen A B)
      ;; from http://mathworld.wolfram.com/StrassenFormulas.html
      (cond ((##eq? A gcd-matrix-identity)
             B)
            ((##eq? B gcd-matrix-identity)
             A)
            (else
             (let ((A_11 (gcd-matrix_11 A)) (A_12 (gcd-matrix_12 A))
                   (A_21 (gcd-matrix_21 A)) (A_22 (gcd-matrix_22 A))
                   (B_11 (gcd-matrix_11 B)) (B_12 (gcd-matrix_12 B))
                   (B_21 (gcd-matrix_21 B)) (B_22 (gcd-matrix_22 B)))
               (let ((Q_1 (##* (##+ A_11 A_22) (##+ B_11 B_22)))
                     (Q_2 (##* (##+ A_21 A_22) B_11))
                     (Q_3 (##* A_11 (##- B_12 B_22)))
                     (Q_4 (##* A_22 (##- B_21 B_11)))
                     (Q_5 (##* (##+ A_11 A_12) B_22))
                     (Q_6 (##* (##- A_21 A_11) (##+ B_11 B_12)))
                     (Q_7 (##* (##- A_12 A_22) (##+ B_21 B_22))))
                 (make-gcd-matrix (##+ (##+ Q_1 Q_4) (##- Q_7 Q_5))
                                  (##+ Q_3 Q_5)
                                  (##+ Q_2 Q_4)
                                  (##+ (##+ Q_1 Q_3) (##- Q_6 Q_2))))))))

    (define (gcd-matrix-solve A y)
      (let ((y_1 (gcd-vector_1 y))
            (y_2 (gcd-vector_2 y)))
        (make-gcd-vector (##- (##* y_1 (gcd-matrix_22 A))
                              (##* y_2 (gcd-matrix_12 A)))
                         (##- (##* y_2 (gcd-matrix_11 A))
                              (##* y_1 (gcd-matrix_21 A))))))

    (define (x>=2^n x n)
      (##fx< n (##integer-length x)))

    (define (determined-minimal? u v s)
      ;; assumes  2^s <= u , v; s>= 0 fixnum
      ;; returns #t if we can determine that |u-v|<2^s
      ;; at least one of u and v is a bignum
      (let ((u (if (##fixnum? u) (##fixnum->bignum u) u))
            (v (if (##fixnum? v) (##fixnum->bignum v) v)))
        (let ((u-length (##bignum.mdigit-length u)))
          (and (##fx= u-length (##bignum.mdigit-length v))
               (let loop ((i (##fx- u-length 1)))
                 (let ((v-digit (##bignum.mdigit-ref v i))
                       (u-digit (##bignum.mdigit-ref u i)))
                   (if (and (##fxzero? u-digit)
                            (##fxzero? v-digit))
                       (loop (##fx- i 1))
                       (and (##fx= (##bignum.mdigit-div s)
                                   i)
                            (##fx< (##fxmax (##fx- u-digit v-digit)
                                            (##fx- v-digit u-digit))
                                   (##fxarithmetic-shift-left
                                    1
                                    (##bignum.mdigit-mod s)))))))))))

    (define (gcd-small-step cont M u v s)
      ;;  u, v >= 2^s
      ;; M is the matrix product of the partial sums of
      ;; the continued fraction representation of a/b so far
      ;; returns updated M, u, v, and a truth value
      ;;  u, v >= 2^s and
      ;; if last return value is #t, we know that
      ;; (- (max u v) (min u v)) < 2^s, i.e, u, v are minimal above 2^s

      (define (gcd-matrix-multiply-low M q)
        (let ((M_11 (gcd-matrix_11 M))
              (M_12 (gcd-matrix_12 M))
              (M_21 (gcd-matrix_21 M))
              (M_22 (gcd-matrix_22 M)))
          (make-gcd-matrix (##+ M_11 (##* q M_12))  M_12
                           (##+ M_21 (##* q M_22))  M_22)))

      (define (gcd-matrix-multiply-high M q)
        (let ((M_11 (gcd-matrix_11 M))
              (M_12 (gcd-matrix_12 M))
              (M_21 (gcd-matrix_21 M))
              (M_22 (gcd-matrix_22 M)))
          (make-gcd-matrix M_11  (##+ (##* q M_11) M_12)
                           M_21  (##+ (##* q M_21) M_22))))

      (if (or (##bignum? u)
              (##bignum? v))

          ;; if u and v are nearly equal bignums, the two ##<
          ;; following this condition could take O(N) time to compute.
          ;; When this happens, however, it will be likely that
          ;; determined-minimal? will return true.

          (cond ((determined-minimal? u v s)
                 (cont M
                       u
                       v
                       #t))
                ((##< u v)
                 (let* ((qr (##exact-int.div v u))
                        (q (macro-qr-q qr))
                        (r (macro-qr-r qr)))
                   (cond ((x>=2^n r s)
                          (cont (gcd-matrix-multiply-low M q)
                                u
                                r
                                #f))
                         ((##eqv? q 1)
                          (cont M
                                u
                                v
                                #t))
                         (else
                          (cont (gcd-matrix-multiply-low M (##- q 1))
                                u
                                (##+ r u)
                                #t)))))
                ((##< v u)
                 (let* ((qr (##exact-int.div u v))
                        (q (macro-qr-q qr))
                        (r (macro-qr-r qr)))
                   (cond ((x>=2^n r s)
                          (cont (gcd-matrix-multiply-high M q)
                                r
                                v
                                #f))
                         ((##eqv? q 1)
                          (cont M
                                u
                                v
                                #t))
                         (else
                          (cont (gcd-matrix-multiply-high M (##- q 1))
                                (##+ r v)
                                v
                                #t)))))
                (else
                 (cont M
                       u
                       v
                       #t)))
          ;; here u and v are fixnums, so 2^s, which is <= u and v, is
          ;; also a fixnum
          (let ((two^s (##fxarithmetic-shift-left 1 s)))
            (if (##fx< u v)
                (if (##fx< (##fx- v u) two^s)
                    (cont M
                          u
                          v
                          #t)
                    (let ((r (##fxremainder v u))
                          (q (##fxquotient  v u)))
                      (if (##fx>= r two^s)
                          (cont (gcd-matrix-multiply-low M q)
                                u
                                r
                                #f)
                          ;; the case when q is one and the remainder is < two^s
                          ;; is covered in the first test
                          (cont (gcd-matrix-multiply-low M (##fx- q 1))
                                u
                                (##fx+ r u)
                                #t))))
                ;; here u >= v, but the case u = v is covered by the first test
                (if (##fx< (##fx- u v) two^s)
                    (cont M
                          u
                          v
                          #t)
                    (let ((r (##fxremainder u v))
                          (q (##fxquotient  u v)))
                      (if (##fx>= r two^s)
                          (cont (gcd-matrix-multiply-high M q)
                                r
                                v
                                #f)
                          ;; the case when q is one and the remainder is < two^s
                          ;; is covered in the first test
                          (cont (gcd-matrix-multiply-high M (##fx- q 1))
                                (##fx+ r v)
                                v
                                #t))))))))

    (define (gcd-middle-step cont a b h m-prime cont-needs-M?)
      ((lambda (cont)
         (if (and (x>=2^n a h)
                  (x>=2^n b h))
             (MR cont a b h cont-needs-M?)
             (cont gcd-matrix-identity a b)))
       (lambda (M x y)
         (let loop ((M M)
                    (x x)
                    (y y))
           (if (or (x>=2^n x h)
                   (x>=2^n y h))
               ((lambda (cont) (gcd-small-step cont M x y m-prime))
                (lambda (M x y minimal?)
                  (if minimal?
                      (cont M x y)
                      (loop M x y))))
               ((lambda (cont) (MR cont x y m-prime cont-needs-M?))
                (lambda (M-prime alpha beta)
                  (cont (if cont-needs-M?
                            (if (##fx> (##fx- h m-prime) 1024)
                                ;; here we trade off 1 multiplication
                                ;; for 21 additions
                                (gcd-matrix-multiply-strassen M M-prime)
                                (gcd-matrix-multiply          M M-prime))
                            gcd-matrix-identity)
                        alpha
                        beta))))))))

    (define (MR cont a b m cont-needs-M?)
      ((lambda (cont)
         (if (and (x>=2^n a (##fx+ m 2))
                  (x>=2^n b (##fx+ m 2)))
             (let ((n (##fx- (##fxmax (##integer-length a)
                                      (##integer-length b))
                             m)))
               ((lambda (cont)
                  (if (##fx<= m n)
                      (cont m 0)
                      (cont n (##fx- (##fx+ m 1) n))))
                (lambda (m-prime p)
                  (let ((h (##fx+ m-prime (##fxquotient n 2))))
                    (if (##fx< 0 p)
                        (let ((a   (##arithmetic-shift a (##fx- p)))
                              (b   (##arithmetic-shift b (##fx- p)))
                              (a_0 (##extract-bit-field p 0 a))
                              (b_0 (##extract-bit-field p 0 b)))
                          ((lambda (cont)
                             (gcd-middle-step cont a b h m-prime #t))
                           (lambda (M alpha beta)
                             (let ((M-inverse-v_0 (gcd-matrix-solve M (make-gcd-vector a_0 b_0))))
                               (cont (if cont-needs-M? M gcd-matrix-identity)
                                     (##+ (##arithmetic-shift alpha p)
                                          (gcd-vector_1 M-inverse-v_0))
                                     (##+ (##arithmetic-shift beta p)
                                          (gcd-vector_2 M-inverse-v_0)))))))
                        (gcd-middle-step cont a b h m-prime cont-needs-M?))))))
             (cont gcd-matrix-identity
                   a
                   b)))
       (lambda (M alpha beta)
         (let loop ((M M)
                    (alpha alpha)
                    (beta beta)
                    (minimal? #f))
           (if minimal?
               (cont M alpha beta)
               (gcd-small-step loop M alpha beta m))))))

    ;; Beginning of body of fast-gcd; requires a and b to be
    ;; overwriteable (i.e., newly allocated).

    ((lambda (cont)
       (if (and (use-fast-bignum-algorithms)
                (x>=2^n u ##bignum.fast-gcd-size)
                (x>=2^n v ##bignum.fast-gcd-size))
           (MR cont u v ##bignum.fast-gcd-size #f)
           (cont 0 u v)))
     (lambda (M a b)
       (general-base a b))))

  (define (general-base a b)
    (if (##eqv? b 0)
        a
        (let ((r (macro-qr-r (##exact-int.div a  ;; calculate (remainder a b)
                                              b
                                              #f ;; need-quotient?
                                              #f ;; keep-dividend?
                                              ))))
          (if (##fixnum? b)
              (fixnum-base b r)
              (general-base b r)))))

  (define (fixnum-base a b)

    ;; Note that (remainder a b) has the same
    ;; sign as a with absolute value < |b|, so we allow
    ;; these fixnums to be negative, which allows
    ;; us to handle (##least-fixnum) gracefully when there
    ;; are no bignums unless the result itself is (##least-fixnum).

    (##declare (not interrupts-enabled))
    (if (##eqv? b 0)
        (##abs a)
        (let ((a b)
              (b (##fxremainder a b)))
          (if (##eqv? b 0)
              (##abs a)
              (fixnum-base b (##fxremainder a b))))))

  (define (bignums-case x new-x? y new-y?)
    (let* ((x-negative?     (##bignum.negative? x))
           (y-negative?     (##bignum.negative? y))
           (x-first-bit     (##first-set-bit x))
           (y-first-bit     (##first-set-bit y))
           (x-length        (##integer-length x))
           (y-length        (##integer-length y))

           ;; We need to decide whether to shift out lower zero bits.
           ;; There are two algorithms for GCD, a naive one that's
           ;; O(N^2), and a "fast" one that's O(N (\log N)^2). A shift
           ;; takes O(N) time.  N is the size of the arguments in bits.

           ;; To do our very naive analysis, we'll assume that all
           ;; constants are 1, so the algorithms take N^2, N(\log N)^2,
           ;; and N time, respectively, and logarithms are base 2.

           ;; If the arguments are small enough that we use the naive
           ;; algorithm, then shifting out K low-order zero bits
           ;; reduces the run time to
           ;; (N-K)^2 = N^2 - 2NK + K^2,
           ;; which always pays for the cost of the shift.

           ;; If both arguments are large, then shifting out K
           ;; low-order zero bits results in a runtime of
           ;; (N-K) (\log (N-K))^2 \approx N (\log N)^2 - K (\log N)^2
           ;; so for the reduction to be greater than N, the shift cost,
           ;; N < K(\log N)^2 or K > N/(log N)^2.

           (use-fast-gcd-algorithm?
            (and (use-fast-bignum-algorithms)
                 (##fx>= (##fx- x-length x-first-bit)
                         ##bignum.fast-gcd-size)
                 (##fx>= (##fx- y-length y-first-bit)
                         ##bignum.fast-gcd-size)))
           (N
            (##fxmin x-length y-length))
           (shift-zero-bits?
            (if use-fast-gcd-algorithm?
                (##fx> (##fxmax x-first-bit y-first-bit)
                       (##fxquotient N (##fxsquare (##fxlength N))))
                (##fxpositive? (##fxmax x-first-bit y-first-bit))))

           ;; We'll rename x and y for simplicity.  Both are nonzero.

           (x
            (##abs (if shift-zero-bits?
                       (##arithmetic-shift x (##fx- x-first-bit))
                       x)))
           (y
            (##abs (if shift-zero-bits?
                       (##arithmetic-shift y (##fx- y-first-bit))
                       y))))

      (##arithmetic-shift
       (macro-exact-int-dispatch y #f

         (macro-exact-int-dispatch x #f                ;; y = fixnum
           (fixnum-base x y)
           (fixnum-base y (##remainder x y)))

         (macro-exact-int-dispatch x #f                ;; y = bignum
           (fixnum-base x (##remainder y x))

           ;; fast-gcd requires that its bignum arguments
           ;; are newly allocated.

           (fast-gcd
            (if (or new-x?
                    x-negative?
                    (and shift-zero-bits?
                         (##fxpositive? x-first-bit)))
                x
                (##bignum.copy x))
            (if (or new-y?
                    y-negative?
                    (and shift-zero-bits?
                         (##fxpositive? y-first-bit)))
                y
                (##bignum.copy y)))))
       (if shift-zero-bits?
           (##fxmin x-first-bit y-first-bit)
           0))))

  ;; Beginning of body of top-level routine.

  (macro-number-dispatch y (type-error-on-y)

    (macro-number-dispatch x (type-error-on-x)        ;; y = fixnum
      (fixnum-base x y)
      (cond ((##eqv? y 0)
             (##abs x))
            ((or (##eqv? y 1)
                 (##eqv? y -1))
             1)
            (else
             (fixnum-base y (##remainder x y))))
      (type-error-on-x)
      (if (##flinteger? x)
          (cond ((##eqv? y 0)
                 (##flabs x))
                ((or (##eqv? y 1)
                     (##eqv? y -1))
                 (macro-inexact-+1))
                (else
                 (let ((exact-x (##inexact->exact x)))
                   (and exact-x
                        (##exact->inexact
                         (fixnum-base y (##remainder exact-x y)))))))
          (type-error-on-x))
      (type-error-on-x))

    (macro-number-dispatch x (type-error-on-x)       ;; y = bignum
      (cond ((##eqv? x 0)
             (##abs y))
            ((or (##eqv? x 1)
                 (##eqv? x -1))
             1)
            (else
             (fixnum-base x (##remainder y x))))
      (if (##= x y)
          (##abs x)
          (bignums-case x  #f y #f))
      (type-error-on-x)
      (if (##flinteger? x)
          (cond ((##flzero? x)
                 (##flabs (##exact->inexact y)))
                ((##fl= (##flabs x) (macro-inexact-+1))
                 (macro-inexact-+1))
                (else
                 ;; bignums exist, so exact-x is not #f
                 (let ((exact-x (##inexact->exact x)))
                   (##exact->inexact
                    (if (##fixnum? exact-x)
                        (fixnum-base exact-x (##remainder y exact-x))
                        (bignums-case exact-x #t y #f))))))
          (type-error-on-x))
      (type-error-on-x))

    (type-error-on-y)                                ;; y = ratnum

    (if (##flinteger? y)                             ;; y = flonum
          (macro-number-dispatch x (type-error-on-x)
            (cond ((##eqv? x 0)                ;; x = fixnum
                   (##flabs y))
                  ((or (##eqv? x 1)
                       (##eqv? x -1))
                   (macro-inexact-+1))
                  (else
                   (let ((exact-y (##inexact->exact y)))
                     (and exact-y
                          (##exact->inexact
                           (fixnum-base x (##remainder exact-y x)))))))
            ;; In the following, bignums exist,
            ;; so exact-y is not #f
            (cond ((##flzero? y)               ;; x = bignum
                   (##flabs (##exact->inexact x)))
                  ((##fl= (##flabs y) (macro-inexact-+1))
                   (macro-inexact-+1))
                  (else
                   (##exact->inexact
                    (let ((exact-y (##inexact->exact y)))
                      (if (##fixnum? exact-y)
                          (fixnum-base exact-y (##remainder x exact-y))
                          (bignums-case x #f exact-y #t))))))
            (type-error-on-x)                  ;; x = ratnum
            (if (##flinteger? x)               ;; x = flonum
                (cond ((##fl= (##flabs x) (##flabs y))
                       (##flabs x))
                      ((##flzero? x)
                       (##flabs y))
                      ((##flzero? y)
                       (##flabs x))
                      ((or (##fl= (##flabs x) (macro-inexact-+1))
                           (##fl= (##flabs y) (macro-inexact-+1)))
                       (macro-inexact-+1))
                      (else
                       (let ((exact-x (##inexact->exact x))
                             (exact-y (##inexact->exact y)))
                         (and exact-x
                              exact-y
                              (##exact->inexact
                               (macro-exact-int-dispatch exact-x #f
                                 (macro-exact-int-dispatch exact-y #f        ;; exact-x = fixnum
                                   (fixnum-base exact-x exact-y)
                                   (fixnum-base exact-x (##remainder exact-y exact-x)))
                                 (macro-exact-int-dispatch exact-y #f        ;; exact-x = bignum
                                   (fixnum-base exact-y (##remainder exact-x exact-y))
                                   (bignums-case exact-x #t exact-y #t))))))))
                (type-error-on-x))
            (type-error-on-x))               ;; x = cpxnum
          (type-error-on-y))

    (type-error-on-y)))                              ;; y = cpxnum

(define-prim-nary (##gcd x y)
  0
  (##abs x)
  (##gcd2 x y)
  macro-force-vars
  macro-no-check)

(define-prim-nary (gcd x y)
  0
  (if (##integer? x) (##abs x) '(1))
  (##gcd2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-integer))

(define-prim (##lcm2 x y)

  (##define-macro (type-error-on-x) `'(1))
  (##define-macro (type-error-on-y) `'(2))

  (define (exact-lcm x y)
    (##abs (##* (##quotient x (##gcd x y))
                y)))

  (define (inexact-lcm x y)
    (##exact->inexact
     (exact-lcm (##inexact->exact x)
                (##inexact->exact y))))

  (cond ((##not (##integer? x))
         (type-error-on-x))
        ((##not (##integer? y))
         (type-error-on-y))
        ((or (##eqv? x 0)
             (##eqv? y 0))
         0)
        ((or (and (##flonum? x) (##flzero? x))
             (and (##flonum? y) (##flzero? y)))
         ;; one is an inexact zero
         0.)
        (else
         (if (and (##exact? x) (##exact? y))
             (exact-lcm x y)
             (inexact-lcm x y)))))

(define-prim-nary (##lcm x y)
  1
  (##abs x)
  (##lcm2 x y)
  macro-force-vars
  macro-no-check)

(define-prim-nary (lcm x y)
  1
  (if (##integer? x) (##abs x) '(1))
  (##lcm2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-integer))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; numerator, denominator

(define-prim (##numerator x)

  (define (type-error)
    (##fail-check-rational 1 numerator x))

  (macro-number-dispatch x (type-error)
    x
    x
    (macro-ratnum-numerator x)
    (cond ((##flzero? x)
           x)
          ((macro-flonum-rational? x)
           (##exact->inexact (##numerator (##flonum->exact x))))
          (else
           (type-error)))
    (if (macro-cpxnum-rational? x)
        (##numerator (macro-cpxnum-real x))
        (type-error))))

(define-prim (numerator x)
  (macro-force-vars (x)
    (##numerator x)))

(define-prim (##denominator x)

  (define (type-error)
    (##fail-check-rational 1 denominator x))

  (macro-number-dispatch x (type-error)
    1
    1
    (macro-ratnum-denominator x)
    (if (macro-flonum-rational? x)
        (##exact->inexact (##denominator (##flonum->exact x)))
        (type-error))
    (if (macro-cpxnum-rational? x)
        (##denominator (macro-cpxnum-real x))
        (type-error))))

(define-prim (denominator x)
  (macro-force-vars (x)
    (##denominator x)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; floor, ceiling, truncate, round

(define-prim (##floor x)

  (define (type-error)
    (##fail-check-finite-real 1 floor x))

  (macro-number-dispatch x (type-error)
    x
    x
    (let ((num (macro-ratnum-numerator x))
          (den (macro-ratnum-denominator x)))
      ;; Here we allow x to not be normalized,
      ;; but assume den is positive.
      (if (##negative? num)
          (##quotient (##- num (##- den 1)) den)
          (##quotient num den)))
    (if (##flfinite? x)
        (##flfloor x)
        (type-error))
    (if (macro-cpxnum-real? x)
        (##floor (macro-cpxnum-real x))
        (type-error))))

(define-prim (floor x)
  (macro-force-vars (x)
    (##floor x)))

(define-prim (##ceiling x)

  (define (type-error)
    (##fail-check-finite-real 1 ceiling x))

  (macro-number-dispatch x (type-error)
    x
    x
    (let ((num (macro-ratnum-numerator x))
          (den (macro-ratnum-denominator x)))
      (if (##negative? num)
          (##quotient num den)
          (##quotient (##+ num (##- den 1)) den)))
    (if (##flfinite? x)
        (##flceiling x)
        (type-error))
    (if (macro-cpxnum-real? x)
        (##ceiling (macro-cpxnum-real x))
        (type-error))))

(define-prim (ceiling x)
  (macro-force-vars (x)
    (##ceiling x)))

(define-prim (##truncate x)

  (define (type-error)
    (##fail-check-finite-real 1 truncate x))

  (macro-number-dispatch x (type-error)
    x
    x
    (##quotient (macro-ratnum-numerator x)
                (macro-ratnum-denominator x))
    (if (##flfinite? x)
        (##fltruncate x)
        (type-error))
    (if (macro-cpxnum-real? x)
        (##truncate (macro-cpxnum-real x))
        (type-error))))

(define-prim (truncate x)
  (macro-force-vars (x)
    (##truncate x)))

(define-prim (##round x)

  (define (type-error)
    (##fail-check-finite-real 1 round x))

  (macro-number-dispatch x (type-error)
    x
    x
    (##ratnum.round x)
    (if (##flfinite? x)
        (##flround x)
        (type-error))
    (if (macro-cpxnum-real? x)
        (##round (macro-cpxnum-real x))
        (type-error))))

(define-prim (round x)
  (macro-force-vars (x)
    (##round x)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; rationalize

(define-prim (##rationalize x y)

  (define (simplest-rational1 x y)
    (if (##< y x)
        (simplest-rational2 y x)
        (simplest-rational2 x y)))

  (define (simplest-rational2 x y)
    (cond ((##not (##< x y))
           x)
          ((##positive? x)
           (simplest-rational3 x y))
          ((##negative? y)
           (##negate (simplest-rational3 (##negate y) (##negate x))))
          (else
           0)))

  (define (simplest-rational3 x y)
    (let ((fx (##floor x))
          (fy (##floor y)))
      (cond ((##not (##< fx x))
             fx)
            ((##= fx fy)
             (##+ fx
                  (##inverse
                   (simplest-rational3
                    (##inverse (##- y fy))
                    (##inverse (##- x fx))))))
            (else
             (##+ fx 1)))))

  (cond ((##not (##rational? x))
         (##fail-check-finite-real 1 rationalize x y))
        ((and (##flonum? y)
              (##fl= y (macro-inexact-+inf)))
         (macro-inexact-+0))
        ((##not (##rational? y))
         (##fail-check-real 2 rationalize x y))
        ((##negative? y)
         (##raise-range-exception 2 rationalize x y))
        ((and (##exact? x) (##exact? y))
         (simplest-rational1 (##- x y) (##+ x y)))
        (else
         (let ((exact-x (##inexact->exact x))
               (exact-y (##inexact->exact y)))
           (##exact->inexact
            (simplest-rational1 (##- exact-x exact-y)
                                (##+ exact-x exact-y)))))))

(define-prim (rationalize x y)
  (macro-force-vars (x y)
    (##rationalize x y)))


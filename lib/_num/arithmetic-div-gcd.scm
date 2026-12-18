(define-prim-nary (/ x y)
  ()
  (##inverse x)
  (##/2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-number)
  (##not ##raise-divide-by-zero-exception))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; abs

(define-prim (##exact-int.negative? x)
  (macro-if-bignum
   (if (##fixnum? x)
       (##fxnegative? x)
       (##bignum.negative? x))
   (##fxnegative? x)))

(define-prim (##abs x)

  (define (type-error)
    (##fail-check-real 1 abs x))

  (macro-number-dispatch x (type-error)
    (if (##fxnegative? x) (##negate x) x)
    (if (##bignum.negative? x) (##negate x) x)
    (if (##exact-int.negative? (macro-ratnum-numerator x))
        (macro-ratnum-make (##negate (macro-ratnum-numerator x))
                           (macro-ratnum-denominator x))
        x)
    (##flabs x)
    (if (macro-cpxnum-real? x)
        (##make-rectangular (##abs (macro-cpxnum-real x))
                            (##abs (macro-cpxnum-imag x)))
        (type-error))))

(define-prim (abs x)
  (macro-force-vars (x)
    (##abs x)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; division operators

(define-prim (##division x y operation)

  ;; The last two bits of operation determine which of
  ;; quotient and remainder (of whatever flavor) you
  ;; *don't* want:
  ;; 00: return both quotient and remainder
  ;; 10: return remainder
  ;; 01: return quotient
  ;; 11: not used

  ;; The upper bits determine which division operation we want:
  ;; 0: truncate
  ;; 1: floor
  ;; 2: ceiling
  ;; 3: round
  ;; 4: euclidean
  ;; 5: balanced

  ;; Then there are the classical three procedures, which operate
  ;; identically to some of the new ones but with different names:

  ;; (+ (* 6 4) 1) = 25: quotient, same as truncate-quotient
  ;; (+ (* 6 4) 2) = 26: remainder, same as truncate-remainder
  ;; (+ (* 7 4) 2) = 30: modulo, same as floor-remainder

  (define-macro (return-quotient?)
    `(fxzero? (fxand operation 2)))

  (define-macro (return-remainder?)
    `(fxzero? (fxand operation 1)))

  (define-macro (define-proc)

    (define (suffix operation)
      (case (fxand operation 3)
        ((0) "/")
        ((1) "-quotient")
        (else ;; (2)
         "-remainder")))

    (define (prefix operation)
      (case (fxarithmetic-shift-right operation 2)
        ((0) "truncate")
        ((1) "floor")
        ((2) "ceiling")
        ((3) "round")
        ((4) "euclidean")
        (else ;; (5)
         "balanced")))

    (define (make-name operation)
      (string->symbol (string-append (prefix operation)
                                     (suffix operation))))

    (let ((result
           `(define (proc)
              (case operation
                ,@(apply append (map (lambda (main-operation)
                                       (map (lambda (sub-operation)
                                              (let ((operation (+ (* 4 main-operation) sub-operation)))
                                                `((,operation)
                                                  ,(make-name operation))))
                                            (iota 3)))
                                     (iota 6)))
                ,@'(((25) quotient)
                    ((26) remainder)
                    ((30) modulo))))))
      result))

  (define-proc)

  (define (fixnum-overflow)
    (##raise-fixnum-overflow-exception (proc) x))

  (define (return quo rem)
    (case (fxand operation 3)
      ((0) (values quo rem))
      ((1) quo)
      (else ;; (2)
       rem)))

  (define (inexactify quo rem require-inexact?)
    ;; quo and rem are each either #f or an exact integer
    (return (if (and require-inexact? quo) (exact->inexact quo) quo)
            (if (and require-inexact? rem) (exact->inexact rem) rem)))

  (define (type-error-on-x)
    (##fail-check-integer 1 (proc) x y))

  (define (type-error-on-y)
    (##fail-check-integer 2 (proc) x y))

  (define (divide-by-zero-error)
    (##raise-divide-by-zero-exception (proc) x y))

  (define (fixnum-fixnum-case x y require-inexact?)
    (if (and (fx= y -1)           ;; neither is likely, check cheaper one first
             (fx= x (##least-fixnum)))
        (inexactify (and (fxzero? (fxand operation 2)) ;; return bignum quo only if necessary
                         (macro-if-bignum
                          ##bignum.-min-fixnum
                          (fixnum-overflow)))
                    0
                    require-inexact?)
        (let ((quo (fxquotient x y))
              (rem (fxremainder x y)))
          (if (fxzero? rem)
              (inexactify quo rem require-inexact?)
              ;; neither y nor rem is zero
              (let ((op (fxarithmetic-shift-right operation 2)))
                (case op
                  ((0 6) ;; truncate, quotient, and remainder
                   (inexactify quo rem require-inexact?))
                  ((1 7) ;; floor modulo
                   (if (eq? (fxpositive? y) (fxpositive? rem))
                       (inexactify quo rem require-inexact?)
                       (inexactify (fx- quo 1) (fx+ rem y) require-inexact?)))
                  ((2) ;; ceiling
                   (if (eq? (fxpositive? y) (fxnegative? rem))
                       (inexactify quo rem require-inexact?)
                       (inexactify (fx+ quo 1) (fx- rem y) require-inexact?)))
                  ((3) ;; round
                   (let ((abs-y/2 (if (fxnegative? y)
                                      (fxabs (fxarithmetic-shift-right (fx+ y 1) 1))
                                      (fxarithmetic-shift-right y 1))))
                     (cond ((and (fxeven? y)
                                 (fxodd? quo)
                                 (fx= (fxabs rem) abs-y/2))
                            ;; we need to fix this very special case of round
                            (if (eq? (fxpositive? rem) (fxpositive? y))
                                (inexactify (fx+ quo 1) (fx- rem y) require-inexact?)
                                (inexactify (fx- quo 1) (fx+ rem y) require-inexact?)))
                           ((fx< abs-y/2 rem)
                            (if (fxnegative? y)               ;; avoid (abs (##least-fixnum))
                                (inexactify (fx- quo 1) (fx+ rem y) require-inexact?)
                                (inexactify (fx+ quo 1) (fx- rem y) require-inexact?)))
                           ((fx< rem (fx- abs-y/2))
                            (if (fxnegative? y)               ;; avoid (abs (##least-fixnum))
                                (inexactify (fx+ quo 1) (fx- rem y) require-inexact?)
                                (inexactify (fx- quo 1) (fx+ rem y) require-inexact?)))
                           (else
                            (inexactify quo rem require-inexact?)))))
                  ((4) ;; euclidean
                   (if (fxnegative? rem)
                       (if (fxnegative? y)                    ;; avoid (abs (##least-fixnum))
                           (inexactify (fx+ quo 1) (fx- rem y) require-inexact?)
                           (inexactify (fx- quo 1) (fx+ rem y) require-inexact?))
                       (inexactify quo rem require-inexact?)))
                  (else ;; balanced
                   (let ((abs-y/2 (if (fxnegative? y)
                                      (fxabs (fxarithmetic-shift-right (fx+ y 1) 1))
                                      (fxarithmetic-shift-right y 1))))
                     (cond ((if (fxeven? y)
                                (fx<= abs-y/2 rem)
                                (fx<  abs-y/2 rem))
                            (if (fxnegative? y)               ;; avoid (abs (##least-fixnum))
                                (inexactify (fx- quo 1) (fx+ rem y) require-inexact?)
                                (inexactify (fx+ quo 1) (fx- rem y) require-inexact?)))
                           ((fx< rem (fx- abs-y/2))
                            (if (fxnegative? y)               ;; avoid (abs (##least-fixnum))
                                (inexactify (fx+ quo 1) (fx- rem y) require-inexact?)
                                (inexactify (fx- quo 1) (fx+ rem y) require-inexact?)))
                           (else
                            (inexactify quo rem require-inexact?)))))))))))

  (define (general-case x y require-inexact?)

    (declare (mostly-fixnum))

    (define-macro (inc-quotient x)
      ;; possibly increment x
      `(and (return-quotient?) (+ ,x 1)))

    (define-macro (dec-quotient x)
      ;; possibly decrement x
      `(and (return-quotient?) (- ,x 1)))

    (define-macro (inc-remainder x y)
      ;; possibly increment x
      `(and (return-remainder?) (+ ,x ,y)))

    (define-macro (dec-remainder x y)
      ;; possibly decrement x
      `(and (return-remainder?) (- ,x ,y)))

    (let* ((q+r (##exact-int.div x y
                                 (or (fxzero? (fxand operation 2))
                                     ;; In round, the remainder you return depends on the quotient
                                     (fx= (fxarithmetic-shift-right operation 2) 3))
                                 #t))
           (quo (macro-qr-q q+r))
           (rem (macro-qr-r q+r)))
      (if (eqv? rem 0)
          (inexactify quo rem require-inexact?)
          ;; neither y nor rem is zero
          (let ((op (fxarithmetic-shift-right operation 2)))
            (case op
              ((0 6) ;; truncate, quotient, remainder
               (inexactify quo rem require-inexact?))
              ((1 7) ;; floor, modulo
               (if (eq? (positive? y) (positive? rem))
                   (inexactify quo rem require-inexact?)
                   (inexactify (dec-quotient quo) (inc-remainder rem y) require-inexact?)))
              ((2) ;; ceiling
               (if (eq? (positive? y) (negative? rem))
                   (inexactify quo rem require-inexact?)
                   (inexactify (inc-quotient quo) (dec-remainder rem y) require-inexact?)))
              ((3) ;; round
               (let ((abs-y/2 (arithmetic-shift (abs y) -1)))
                 (cond ((and (even? y)
                             (odd? quo)
                             (= (abs rem) abs-y/2))
                        ;; we need to fix this very special case of round
                        (if (eq? (positive? rem) (positive? y))
                            (inexactify (inc-quotient quo) (dec-remainder rem y) require-inexact?)
                            (inexactify (dec-quotient quo) (inc-remainder rem y) require-inexact?)))
                       ((< abs-y/2 rem)
                        (if (negative? y)
                            (inexactify (dec-quotient quo) (inc-remainder rem y) require-inexact?)
                            (inexactify (inc-quotient quo) (dec-remainder rem y) require-inexact?)))
                       ((< rem (- abs-y/2))
                        (if (negative? y)
                            (inexactify (inc-quotient quo) (dec-remainder rem y) require-inexact?)
                            (inexactify (dec-quotient quo) (inc-remainder rem y) require-inexact?)))
                       (else
                        (inexactify quo rem require-inexact?)))))
              ((4) ;; euclidean
               (if (negative? rem)
                   (if (negative? y)
                       (inexactify (inc-quotient quo) (dec-remainder rem y) require-inexact?)
                       (inexactify (dec-quotient quo) (inc-remainder rem y) require-inexact?))
                   (inexactify quo rem require-inexact?)))
              (else ;; balanced
               (let ((abs-y/2 (arithmetic-shift (abs y) -1)))
                 (cond ((if (even? y)
                            (<= abs-y/2 rem)
                            (<  abs-y/2 rem))
                        (if (negative? y)
                            (inexactify (dec-quotient quo) (inc-remainder rem y) require-inexact?)
                            (inexactify (inc-quotient quo) (dec-remainder rem y) require-inexact?)))
                       ((< rem (- abs-y/2))
                        (if (negative? y)
                            (inexactify (inc-quotient quo) (dec-remainder rem y) require-inexact?)
                            (inexactify (dec-quotient quo) (inc-remainder rem y) require-inexact?)))
                       (else
                        (inexactify quo rem require-inexact?))))))))))

  (define (inexact-case x y)
    (let ((exact-x (inexact->exact x))
          (exact-y (inexact->exact y)))
      (cond ((eqv? exact-y 0)
             (divide-by-zero-error))
            ((and (fixnum? exact-x)
                  (fixnum? exact-y))
             (fixnum-fixnum-case exact-x exact-y #t))
            (else
             (macro-if-bignum
              (general-case exact-x exact-y #t)
              (fixnum-overflow))))))

  (macro-number-dispatch y (type-error-on-y)

    (macro-number-dispatch x (type-error-on-x) ;; y = fixnum
      (cond ((##fx= y 0)
             (divide-by-zero-error))
            (else
             (fixnum-fixnum-case x y #f)))
      (cond ((##fx= y 0)
             (divide-by-zero-error))
            (else
             (general-case x y #f)))
      (type-error-on-x)
      (if (macro-flonum-int? x)
          (inexact-case x y)
          (type-error-on-x))
      (if (macro-cpxnum-int? x)
          (inexact-case x y)
          (type-error-on-x)))

    (macro-number-dispatch x (type-error-on-x) ;; y = bignum
      (general-case x y #f)
      (general-case x y #f)
      (type-error-on-x)
      (if (macro-flonum-int? x)
          (inexact-case x y)
          (type-error-on-x))
      (if (macro-cpxnum-int? x)
          (inexact-case x y)
          (type-error-on-x)))

    (type-error-on-y) ;; y = ratnum

    (macro-number-dispatch x (type-error-on-x) ;; y = flonum
      (if (macro-flonum-int? y)
          (if (and (macro-special-case-exact-zero?)
                   (##fxzero? x)
                   (##not (##flzero? y)))
              (return 0 0)
              (inexact-case x y))
          (type-error-on-y))
      (if (macro-flonum-int? y)
          (inexact-case x y)
          (type-error-on-y))
      (type-error-on-x)
      (if (macro-flonum-int? x)
          (if (macro-flonum-int? y)
              (inexact-case x y)
              (type-error-on-y))
          (type-error-on-x))
      (if (macro-cpxnum-int? x)
          (if (macro-flonum-int? y)
              (inexact-case x y)
              (type-error-on-y))
          (type-error-on-x)))

    (if (macro-cpxnum-int? y) ;; y = cpxnum
        (macro-number-dispatch x (type-error-on-x)
          (if (and (macro-special-case-exact-zero?)
                   (##fxzero? x)
                   (##not (##zero? y)))
              (return 0 0)
              (inexact-case x y))
          (inexact-case x y)
          (type-error-on-x)
          (if (macro-flonum-int? x)
              (inexact-case x y)
              (type-error-on-x))
          (if (macro-cpxnum-int? x)
              (inexact-case x y)
              (type-error-on-x)))
        (type-error-on-y))))

(define-macro (define-most-division-operators)

  (define (suffix operation)
    (case (fxand operation 3)
      ((0) "/")
      ((1) "-quotient")
      (else ;; (2)
       "-remainder")))

  (define (prefix operation)
    (case (fxarithmetic-shift-right operation 2)
      ((0) "truncate")
      ((1) "floor")
      ((2) "ceiling")
      ((3) "round")
      ((4) "euclidean")
      (else ;; (5)
       "balanced")))

  (define (make-name operation)
    (string->symbol (string-append (prefix operation)
                                   (suffix operation))))

  (define (make-##name operation)
    (string->symbol (string-append "##"
                                   (prefix operation)
                                   (suffix operation))))

  (let ((result
         `(begin
            ,@(apply append (map (lambda (main-operation)
                                   (apply append
                                          (map (lambda (sub-operation)
                                                 (let ((operation (+ (* 4 main-operation) sub-operation)))
                                                   `((define-prim (,(make-##name operation) x y)
                                                       (##division x y ,operation))
                                                     (define-prim (,(make-name operation) x y)
                                                       (macro-force-vars (x y)
                                                         (##division x y ,operation))))))
                                               (iota 3))))
                                (iota 6))))))
    result))

(define-most-division-operators)

;; Then there are the classical three procedures, which operate
;; identically to some of the new ones but with different names:

;; (+ (* 6 4) 1) = 25: quotient, same as truncate-quotient
;; (+ (* 6 4) 2) = 26: remainder, same as truncate-remainder
;; (+ (* 7 4) 2) = 30: modulo, same as floor-remainder

(define-macro (define-r4rs-division-operators)
  (define (hashify name)
    (string->symbol (string-append "##" (symbol->string name))))
  (let ((result
         `(begin
            ,@(apply append (map (lambda (name operation)
                                   `((define-prim (,(hashify name) x y)
                                       (##division x y ,operation))
                                     (define-prim (,name x y)
                                       (macro-force-vars (x y)
                                         (##division x y ,operation)))))
                                 '(quotient remainder modulo)
                                 '(25 26 30))))))
    result))

(define-r4rs-division-operators)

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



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


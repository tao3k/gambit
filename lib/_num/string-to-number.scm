(define-prim (##string->number str #!optional (rad 10) (check-only? #f))
  (if (and (##fx= rad 10) (##not check-only?))
      (or (macro-string->number-decimal-fast-path str)
          (##string->number-slow-path str rad check-only?))
      (##string->number-slow-path str rad check-only?)))

(define-prim (string->number str #!optional (r (macro-absent-obj)))
  (macro-force-vars (str r)
    (macro-check-string str 1 (string->number str r)
      (let ((rad (if (##eq? r (macro-absent-obj)) 10 r)))
        (if (macro-exact-int? rad)
            (if (or (##eqv? rad 2)
                    (##eqv? rad 8)
                    (##eqv? rad 10)
                    (##eqv? rad 16))
                (##string->number str rad #f)
                (##raise-range-exception 2 string->number str r))
            (##fail-check-exact-integer 2 string->number str r))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; Bitwise operations.

(define-prim (##bitwise-ior2 x y)

  (##define-macro (type-error-on-x) `'(1))
  (##define-macro (type-error-on-y) `'(2))

  (define (bignum-bitwise-ior-loop x result n)
    (##declare (not interrupts-enabled))
    (let loop ((i (##fx- n 1)))
      (if (##fx< i 0)
          (##bignum.normalize! result)
          (begin
            (##bignum.adigit-bitwise-ior! result i x i)
            (loop (##fx- i 1))))))

  (define (bignum-bitwise-ior x x-length y y-length)
    ;; x-length <= y-length
    (if (##bignum.negative? x)
        (bignum-bitwise-ior-loop y (##bignum.copy x) x-length)
        (bignum-bitwise-ior-loop x (##bignum.copy y) x-length)))

  (macro-exact-int-dispatch x (type-error-on-x)

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = fixnum
      (##fxior x y)
      (let* ((x-bignum (##fixnum->bignum x))
             (x-length (##bignum.adigit-length x-bignum))
             (y-length (##bignum.adigit-length y)))
        (bignum-bitwise-ior x-bignum x-length y y-length)))

    (let ((x-length (##bignum.adigit-length x))) ;; x = bignum
      (macro-exact-int-dispatch y (type-error-on-y)
        (let* ((y-bignum (##fixnum->bignum y))
               (y-length (##bignum.adigit-length y-bignum)))
          (bignum-bitwise-ior y-bignum y-length x x-length))
        (let ((y-length (##bignum.adigit-length y)))
          (if (##fx< x-length y-length)
              (bignum-bitwise-ior x x-length y y-length)
              (bignum-bitwise-ior y y-length x x-length)))))))

(define-prim-nary (##bitwise-ior x y)
  0
  x
  (##bitwise-ior2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (bitwise-ior x y)
  0
  (if (macro-exact-int? x) x '(1))
  (##bitwise-ior2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-exact-integer))

(define-prim (##bitwise-xor2 x y)

  (##define-macro (type-error-on-x) `'(1))
  (##define-macro (type-error-on-y) `'(2))

  (define (bignum-bitwise-xor x x-length y y-length)
    (let ((result (##bignum.copy y)))
      (##declare (not interrupts-enabled))
      (let loop1 ((i 0))
        (if (##fx< i x-length)
            (begin
              (##bignum.adigit-bitwise-xor! result i x i)
              (loop1 (##fx+ i 1)))
            (if (##bignum.negative? x)
                (let loop2 ((i i))
                  (if (##fx< i y-length)
                      (begin
                        (##bignum.adigit-bitwise-not! result i)
                        (loop2 (##fx+ i 1)))
                      (##bignum.normalize! result)))
                (##bignum.normalize! result))))))

  (macro-exact-int-dispatch x (type-error-on-x)

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = fixnum
      (##fxxor x y)
      (let* ((x-bignum (##fixnum->bignum x))
             (x-length (##bignum.adigit-length x-bignum))
             (y-length (##bignum.adigit-length y)))
        (bignum-bitwise-xor x-bignum x-length y y-length)))

    (let ((x-length (##bignum.adigit-length x))) ;; x = bignum
      (macro-exact-int-dispatch y (type-error-on-y)
        (let* ((y-bignum (##fixnum->bignum y))
               (y-length (##bignum.adigit-length y-bignum)))
          (bignum-bitwise-xor y-bignum y-length x x-length))
        (let ((y-length (##bignum.adigit-length y)))
          (if (##fx< x-length y-length)
              (bignum-bitwise-xor x x-length y y-length)
              (bignum-bitwise-xor y y-length x x-length)))))))

(define-prim-nary (##bitwise-xor x y)
  0
  x
  (##bitwise-xor2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (bitwise-xor x y)
  0
  (if (macro-exact-int? x) x '(1))
  (##bitwise-xor2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-exact-integer))

(define-prim (##bitwise-and2 x y)

  (##define-macro (type-error-on-x) `'(1))
  (##define-macro (type-error-on-y) `'(2))

  (define (bignum-bitwise-and-loop x result n)
    (##declare (not interrupts-enabled))
    (let loop ((i (##fx- n 1)))
      (if (##fx< i 0)
          (##bignum.normalize! result)
          (begin
            (##bignum.adigit-bitwise-and! result i x i)
            (loop (##fx- i 1))))))

  (define (bignum-bitwise-and x x-length y y-length)
    ;; x-length <= y-length
    (if (##bignum.negative? x)
        (bignum-bitwise-and-loop x (##bignum.copy y) x-length)
        (bignum-bitwise-and-loop y (##bignum.copy x) x-length)))

  (macro-exact-int-dispatch x (type-error-on-x)

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = fixnum
      (##fxand x y)
      (let* ((x-bignum (##fixnum->bignum x))
             (x-length (##bignum.adigit-length x-bignum))
             (y-length (##bignum.adigit-length y)))
        (bignum-bitwise-and x-bignum x-length y y-length)))

    (let ((x-length (##bignum.adigit-length x))) ;; x = bignum
      (macro-exact-int-dispatch y (type-error-on-y)
        (let* ((y-bignum (##fixnum->bignum y))
               (y-length (##bignum.adigit-length y-bignum)))
          (bignum-bitwise-and y-bignum y-length x x-length))
        (let ((y-length (##bignum.adigit-length y)))
          (if (##fx< x-length y-length)
              (bignum-bitwise-and x x-length y y-length)
              (bignum-bitwise-and y y-length x x-length)))))))

(define-prim-nary (##bitwise-and x y)
  -1
  x
  (##bitwise-and2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (bitwise-and x y)
  -1
  (if (macro-exact-int? x) x '(1))
  (##bitwise-and2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-exact-integer))

(define-prim (##bitwise-not x)

  (define (type-error)
    (##fail-check-exact-integer 1 bitwise-not x))

  (macro-exact-int-dispatch x (type-error)
    (##fxnot x)
    (##bignum.make (##bignum.adigit-length x) x #t)))  ;; don't copy, bitwise invert

(define-prim (bitwise-not x)
  (macro-force-vars (x)
    (##bitwise-not x)))

(define-prim (##bitwise-andc1 x y)

  (define (type-error-on-x)
    (##fail-check-exact-integer 1 bitwise-andc1 x y))

  (define (type-error-on-y)
    (##fail-check-exact-integer 2 bitwise-andc1 x y))

  (define (bignum-case x y)
    ;; TODO: compute using a single loop over the arguments
    (##bitwise-and2 (##bitwise-not x) y))

  (macro-exact-int-dispatch x (type-error-on-x)

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = fixnum
      (##fxandc1 x y)
      (bignum-case x y))

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = bignum
      (bignum-case x y)
      (bignum-case x y))))

(define-prim (bitwise-andc1 x y)
  (macro-force-vars (x y)
    (##bitwise-andc1 x y)))

(define-prim (##bitwise-andc2 x y)

  (define (type-error-on-x)
    (##fail-check-exact-integer 1 bitwise-andc2 x y))

  (define (type-error-on-y)
    (##fail-check-exact-integer 2 bitwise-andc2 x y))

  (define (bignum-case x y)
    ;; TODO: compute using a single loop over the arguments
    (##bitwise-and2 x (##bitwise-not y)))

  (macro-exact-int-dispatch x (type-error-on-x)

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = fixnum
      (##fxandc2 x y)
      (bignum-case x y))

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = bignum
      (bignum-case x y)
      (bignum-case x y))))

(define-prim (bitwise-andc2 x y)
  (macro-force-vars (x y)
    (##bitwise-andc2 x y)))

(define-prim (##bitwise-nand x y)

  (define (type-error-on-x)
    (##fail-check-exact-integer 1 bitwise-nand x y))

  (define (type-error-on-y)
    (##fail-check-exact-integer 2 bitwise-nand x y))

  (define (bignum-case x y)
    ;; TODO: compute using a single loop over the arguments
    (##bitwise-not (##bitwise-and2 x y)))

  (macro-exact-int-dispatch x (type-error-on-x)

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = fixnum
      (##fxnand x y)
      (bignum-case x y))

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = bignum
      (bignum-case x y)
      (bignum-case x y))))

(define-prim (##bitwise-eqv2 x y)

  (##define-macro (type-error-on-x) `'(1))
  (##define-macro (type-error-on-y) `'(2))

  (define (bignum-case x y)
    ;; TODO: compute using a single loop over the arguments
    (##bitwise-not (##bitwise-xor2 x y)))

  (macro-exact-int-dispatch x (type-error-on-x)

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = fixnum
      (##fxeqv x y)
      (bignum-case x y))

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = bignum
      (bignum-case x y)
      (bignum-case x y))))

(define-prim-nary (##bitwise-eqv x y)
  -1
  x
  (##bitwise-eqv2 x y)
  macro-no-force
  macro-no-check)

(define-prim-nary (bitwise-eqv x y)
  -1
  (if (macro-exact-int? x) x '(1))
  (##bitwise-eqv2 x y)
  macro-force-vars
  macro-no-check
  (##pair? ##fail-check-exact-integer))

(define-prim (bitwise-nand x y)
  (macro-force-vars (x y)
    (##bitwise-nand x y)))

(define-prim (##bitwise-nor x y)

  (define (type-error-on-x)
    (##fail-check-exact-integer 1 bitwise-nor x y))

  (define (type-error-on-y)
    (##fail-check-exact-integer 2 bitwise-nor x y))

  (define (bignum-case x y)
    ;; TODO: compute using a single loop over the arguments
    (##bitwise-not (##bitwise-ior2 x y)))

  (macro-exact-int-dispatch x (type-error-on-x)

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = fixnum
      (##fxnor x y)
      (bignum-case x y))

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = bignum
      (bignum-case x y)
      (bignum-case x y))))

(define-prim (bitwise-nor x y)
  (macro-force-vars (x y)
    (##bitwise-nor x y)))

(define-prim (##bitwise-orc1 x y)

  (define (type-error-on-x)
    (##fail-check-exact-integer 1 bitwise-orc1 x y))

  (define (type-error-on-y)
    (##fail-check-exact-integer 2 bitwise-orc1 x y))

  (define (bignum-case x y)
    ;; TODO: compute using a single loop over the arguments
    (##bitwise-ior2 (##bitwise-not x) y))

  (macro-exact-int-dispatch x (type-error-on-x)

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = fixnum
      (##fxorc1 x y)
      (bignum-case x y))

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = bignum
      (bignum-case x y)
      (bignum-case x y))))

(define-prim (bitwise-orc1 x y)
  (macro-force-vars (x y)
    (##bitwise-orc1 x y)))

(define-prim (##bitwise-orc2 x y)

  (define (type-error-on-x)
    (##fail-check-exact-integer 1 bitwise-orc2 x y))

  (define (type-error-on-y)
    (##fail-check-exact-integer 2 bitwise-orc2 x y))

  (define (bignum-case x y)
    ;; TODO: compute using a single loop over the arguments
    (##bitwise-ior2 x (##bitwise-not y)))

  (macro-exact-int-dispatch x (type-error-on-x)

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = fixnum
      (##fxorc2 x y)
      (bignum-case x y))

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = bignum
      (bignum-case x y)
      (bignum-case x y))))

(define-prim (bitwise-orc2 x y)
  (macro-force-vars (x y)
    (##bitwise-orc2 x y)))

(define-prim (##arithmetic-shift x y)

  (define (type-error-on-x)
    (##fail-check-exact-integer 1 arithmetic-shift x y))

  (define (type-error-on-y)
    (##fail-check-exact-integer 2 arithmetic-shift x y))

  (define (fixnum-overflow)
    (##raise-fixnum-overflow-exception arithmetic-shift x y))

  (define (overflow)
    (##raise-heap-overflow-exception)
    (##arithmetic-shift x y))

  (define (general-fixnum-fixnum-case)
    (macro-if-bignum
     (##bignum.arithmetic-shift (##fixnum->bignum x) y)
     (fixnum-overflow)))

  (macro-exact-int-dispatch x (type-error-on-x)

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = fixnum
      (cond ((##fxzero? y)
             x)
            ((##fxnegative? y) ;; right shift
             (if (##fx< (##fx- (##fixnum-width)) y)
                 (##fxarithmetic-shift-right x (##fx- y))
                 (if (##fxnegative? x)
                     -1
                     0)))
            (else ;; left shift
             (or (and (##fx< y (##fixnum-width))
                      (##fxarithmetic-shift-left? x y))
                 (general-fixnum-fixnum-case))))
      (cond ((##fxzero? x)
             0)
            ((##bignum.negative? y)
             (if (##fxnegative? x)
                 -1
                 0))
            (else
             (overflow))))

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = bignum
      (cond ((##fxzero? y)
             x)
            (else
             (##bignum.arithmetic-shift x y)))
      (cond ((##bignum.negative? y)
             (if (##bignum.negative? x)
                 -1
                 0))
            (else
             (overflow))))))

(define-prim (arithmetic-shift x y)
  (macro-force-vars (x y)
    (##arithmetic-shift x y)))

(define-prim (##bit-count x)

  (define (type-error)
    (##fail-check-exact-integer 1 bit-count x))

  (macro-exact-int-dispatch x (type-error)
    (##fxbit-count x)
    (let ((x-length (##bignum.mdigit-length x)))
      (let loop ((i (##fx- x-length 1))
                 (n 0))
        (if (##fx< i 0)
            (if (##bignum.negative? x)
                (##fx- (##fx* x-length (##bignum.mdigit-width)) n)
                n)
            (loop (##fx- i 1)
                  (##fx+ n (##fxbit-count (##bignum.mdigit-ref x i)))))))))

(define-prim (bit-count x)
  (macro-force-vars (x)
    (##bit-count x)))

(define-prim (##integer-length x)

  (define (type-error)
    (##fail-check-exact-integer 1 integer-length x))

  (macro-exact-int-dispatch x (type-error)
    (##fxlength x)
    (let ((x-length (##bignum.mdigit-length x)))
      (if (##bignum.negative? x)
          (let loop1 ((i (##fx- x-length 1)))
            (let ((mdigit (##bignum.mdigit-ref x i)))
              (if (##fx= mdigit ##bignum.mdigit-base-minus-1)
                  (loop1 (##fx- i 1))
                  (##fx+
                   (##fxlength (##fx- ##bignum.mdigit-base-minus-1 mdigit))
                   (##fx* i (##bignum.mdigit-width))))))
          (let loop2 ((i (##fx- x-length 1)))
            (let ((mdigit (##bignum.mdigit-ref x i)))
              (if (##fx= mdigit 0)
                  (loop2 (##fx- i 1))
                  (##fx+
                   (##fxlength mdigit)
                   (##fx* i (##bignum.mdigit-width))))))))))

(define-prim (integer-length x)
  (macro-force-vars (x)
    (##integer-length x)))

(define-prim (##bitwise-merge x y z)
  (##bitwise-ior2 (##bitwise-and2 (##bitwise-not x) y)
                  (##bitwise-and2 x z)))

(define-prim (bitwise-merge x y z)
  (macro-force-vars
   (x y z)
   (macro-check-exact-integer
    x 1 (bitwise-merge x y z)
    (macro-check-exact-integer
     y 2 (bitwise-merge x y z)
     (macro-check-exact-integer
      z 3 (bitwise-merge x y z)
      (##bitwise-merge x y z))))))

(define-prim (##bit-set? x y)

  (define (type-error-on-x)
    (##fail-check-exact-integer 1 bit-set? x y))

  (define (type-error-on-y)
    (##fail-check-exact-integer 2 bit-set? x y))

  (define (range-error)
    (##raise-range-exception 1 bit-set? x y))

  (macro-exact-int-dispatch x (type-error-on-x)

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = fixnum
      (if (##fxnegative? x)
          (range-error)
          (if (##fx< x (##fixnum-width))
              (##fxodd? (##fxarithmetic-shift-right y x))
              (##fxnegative? y)))
      (if (##fxnegative? x)
          (range-error)
          (let ((i (##bignum.mdigit-div x)))
            (if (##fx< i (##bignum.mdigit-length y))
                (##fxodd?
                 (##fxarithmetic-shift-right
                  (##bignum.mdigit-ref y i)
                  (##bignum.mdigit-mod x)))
                (##bignum.negative? y)))))

    (macro-exact-int-dispatch y (type-error-on-y) ;; x = bignum
      (if (##bignum.negative? x)
          (range-error)
          (##fxnegative? y))
      (if (##bignum.negative? x)
          (range-error)
          (##bignum.negative? y)))))

(define-prim (bit-set? x y)
  (macro-force-vars (x y)
    (##bit-set? x y)))

(define-prim (##any-bits-set? x y)
  (##not (##eqv? (##bitwise-and2 x y) 0)))

(define-prim (any-bits-set? x y)
  (macro-force-vars
   (x y)
   (macro-check-exact-integer
    x 1 (any-bits-set? x y)
    (macro-check-exact-integer
     y 2 (any-bits-set? x y)
     (##any-bits-set? x y)))))

(define-prim (##all-bits-set? x y)
  (##= x (##bitwise-and2 x y)))

(define-prim (all-bits-set? x y)
  (macro-force-vars
   (x y)
   (macro-check-exact-integer
    x 1 (all-bits-set? x y)
    (macro-check-exact-integer
     y 2 (all-bits-set? x y)
     (##all-bits-set? x y)))))

(define-prim (##first-set-bit x)

  (define (type-error)
    (##fail-check-exact-integer 1 first-set-bit x))

  (macro-exact-int-dispatch x (type-error)
    (##fxfirst-set-bit x)
    (let ((x-length (##bignum.mdigit-length x)))
      (let loop ((i 0))
        (let ((mdigit (##bignum.mdigit-ref x i)))
          (if (##fx= mdigit 0)
              (loop (##fx+ i 1))
              (##fx+
               (##fxfirst-set-bit mdigit)
               (##fx* i (##bignum.mdigit-width)))))))))

(define-prim (first-set-bit x)
  (macro-force-vars (x)
    (##first-set-bit x)))

(define (##bignum.extract-bit-field size position n)

  ;; n is a (possibly unnormalized) nonzero bignum, size and position are nonnegative exact integers

  (let* ((result-bit-length
          (cond ((##positive? n)
                 (##fx+ 1 (##min size (##max 0 (##- (##integer-length n) position)))))
                ((##not (and (##fixnum? size)
                             (##fx< size (##greatest-fixnum))))
                 (##raise-heap-overflow-exception))
                (else
                 (##fx+ 1 size))))
         (result-word-length
          (##bignum.adigit-div (##fx+ result-bit-length (##bignum.adigit-width) -1)))
         (result
          (##bignum.arithmetic-shift-into!
           n (##max (##least-fixnum) (##- position)) (##bignum.make-zeros result-word-length))))
    ;; zero top bits of result and normalize
    (let ((size-words (##bignum.mdigit-div size))
          (size-bits  (##bignum.mdigit-mod size)))
      (##declare (not interrupts-enabled))
      (let loop ((i (##fx- (##bignum.mdigit-length result) 1)))
        (if (##fx< size-words i)
            (begin
              (##bignum.mdigit-set! result i 0)
              (loop (##fx- i 1)))
            (if (##fx= size-words i)
                (##bignum.mdigit-set!
                 result i
                 (##fxand
                  (##bignum.mdigit-ref result i)
                  (##fxnot (##fxarithmetic-shift-left -1 size-bits))))))
        (##bignum.normalize! result)))))

(define-prim&proc (extract-bit-field (size     nonnegative-exact-integer)
                                     (position nonnegative-exact-integer)
                                     (n        exact-integer))

  (define (fixnum-overflow)
    (##raise-fixnum-overflow-exception extract-bit-field size position n))

  (define (general-fixnum-case)
    (macro-if-bignum
     (##bignum.extract-bit-field size position (##fixnum->bignum n))
     (fixnum-overflow)))

  (cond ((##eqv? size 0)
         0)
        ;; The next case can come up in Karatsuba multiplication,
        ;; (##eq? (##arithmetic-shift n 0) n) => #t
        ((and (##not (##negative? n))
              (##< (##- (##integer-length n) size) ;; a fixnum, if size is a fixnum
                   position))
         (##arithmetic-shift n (##- position)))
        (else
         (macro-exact-int-dispatch-no-error
          n
          ;; The next bit is a bit tricky, since it still has to work
          ;; if size and/or position are bignums.
          (cond ((##< size (##fixnum-width))
                 (##fxand (##bit-mask size) (##arithmetic-shift n (##- position))))
                ((##fxnegative? n)
                 (general-fixnum-case))
                (else
                 (##arithmetic-shift n (##- position))))
          (##bignum.extract-bit-field size position n)))))

(define-prim&proc (test-bit-field? (size     nonnegative-exact-integer)
                                   (position nonnegative-exact-integer)
                                   (n        exact-integer))

  (define (general-case)
    (##not (##eqv? 0 (##extract-bit-field size position n))))

  (and (##not (##eqv? 0 size))
       (##not (##eqv? 0 n))
       (if (##negative? n)
           (or (##< (##- (##integer-length n) size) ;; a fixnum, if size is a fixnum
                    position)
               (general-case))
           (and (##< position (##integer-length n))
                (general-case)))))

(define-prim&proc (clear-bit-field (size     nonnegative-exact-integer)
                                   (position nonnegative-exact-integer)
                                   (n        exact-integer))
  (##replace-bit-field size position 0 n))

(define-prim&proc (replace-bit-field (size     nonnegative-exact-integer)
                                     (position nonnegative-exact-integer)
                                     (newfield exact-integer)
                                     (n        exact-integer))
  (let ((m (##bit-mask size)))
    (##bitwise-ior2
     (##bitwise-and2 n (##bitwise-not (##arithmetic-shift m position)))
     (##arithmetic-shift (##bitwise-and2 newfield m) position))))

(define-prim&proc (copy-bit-field (size     nonnegative-exact-integer)
                                  (position nonnegative-exact-integer)
                                  (from     exact-integer)
                                  (to       exact-integer))
  (##bitwise-merge
   (##arithmetic-shift (##bit-mask size) position)
   to
   from))

(define-prim (##bit-mask size)
  (##bitwise-not (##arithmetic-shift -1 size)))

(define-procedure (bits . (bool boolean))
  (let loop ((lst bool) (pow2 1) (result 0))
    (if (pair? lst)
        (let ((elem (car lst)))
          (macro-check-boolean elem (integer-length pow2) ((%procedure%) . bool)
            (loop (cdr lst)
                  (arithmetic-shift pow2 1)
                  (if elem
                      (+ result pow2)
                      result))))
        result)))


;;;============================================================================

;;; File: "_num/bitwise.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.
;;; Copyright (c) 2004-2026 by Brad Lucier, All Rights Reserved.

;;;============================================================================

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

(define-prim (##bitwise-not-public-slow x)
  (##bitwise-not x))

(define-prim (bitwise-not x)
  (macro-force-vars (x)
    (if (##fixnum? x)
        (##fxnot x)
        (##bitwise-not-public-slow x))))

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

(define-prim (##arithmetic-shift-public-slow x y)
  (##arithmetic-shift x y))

(define-prim (arithmetic-shift x y)
  (macro-force-vars (x y)
    (if (and (##fixnum? x) (##fixnum? y))
        (cond ((##fxzero? y)
               x)
              ((##fxnegative? y)
               (if (##fx< (##fx- (##fixnum-width)) y)
                   (##fxarithmetic-shift-right x (##fx- y))
                   (if (##fxnegative? x)
                       -1
                       0)))
              ((##fx< y (##fixnum-width))
               (let ((res (##fxarithmetic-shift-left? x y)))
                 (if res
                     res
                     (##arithmetic-shift-public-slow x y))))
              (else
               (##arithmetic-shift-public-slow x y)))
        (##arithmetic-shift-public-slow x y))))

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
    (if (##fixnum? x)
        (##fxbit-count x)
        (##bit-count x))))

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
    (if (##fixnum? x)
        (##fxlength x)
        (##integer-length x))))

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
    (if (and (##fixnum? x) (##fixnum? y) (##not (##fxnegative? x)))
        (if (##fx< x (##fixnum-width))
            (##fxodd? (##fxarithmetic-shift-right y x))
            (##fxnegative? y))
        (##bit-set? x y))))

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
    (if (##fixnum? x)
        (##fxfirst-set-bit x)
        (##first-set-bit x))))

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

(define-procedure (list->bits (list list))
  (let loop ((lst list) (pow2 1) (result 0))
    (if (pair? lst)
        (let ((elem (car lst)))
          (macro-check-boolean-list-boolean elem '(1 . list) ((%procedure%) list)
            (loop (cdr lst)
                  (arithmetic-shift pow2 1)
                  (if elem
                      (+ result pow2)
                      result))))
        (macro-check-proper-list-null* lst list '(1 . list) ((%procedure%) list)
          result))))

(define-procedure (vector->bits (vector boolean-vector))
  (let ((len (vector-length vector)))
    (let loop ((i (fx- len 1)) (result 0))
      (if (fx< i 0)
          result
          (let ((elem (vector-ref vector i)))
            (macro-check-boolean-vector-boolean elem '(1 . vector) ((%procedure%) vector)
              (let ((result*2 (arithmetic-shift result 1)))
                (loop (fx- i 1)
                      (if elem
                          (+ result*2 1)
                          result*2)))))))))

(define-procedure (bits->list (i   exact-integer)
                              (len index (integer-length i)))
  (let loop ((j (fx- len 1)) (result '()))
    (if (fx< j 0)
        result
        (loop (fx- j 1)
              (cons (bit-set? j i) result)))))

(define-procedure (bits->vector (i   exact-integer)
                                (len index (integer-length i)))
  (let ((vect (make-vector len #f)))
    (let loop ((j (fx- len 1)))
      (if (fx< j 0)
          vect
          (begin
            (if (bit-set? j i)
                (vector-set! vect j #t))
            (loop (fx- j 1)))))))

;;;---------------------------------------------------------------------------
;;;===========================================================================
;;;
;;; Bitwise Operations
;;;
;;;===========================================================================
;;;
;;;---------------------------------------------------------------------------
;;; These operations are listed in the same way as in
;;; https://srfi.schemers.org/srfi-151/srfi-151.html
;;; Code for procedures already in _num.scm is not included here.
;;;
;;; bitwise-not
;;; bitwise-and   bitwise-ior
;;; bitwise-xor   bitwise-eqv
;;; bitwise-nand  bitwise-nor
;;; bitwise-andc1 bitwise-andc2
;;; bitwise-orc1  bitwise-orc2
;;;
;;; arithmetic-shift bit-count
;;; integer-length bitwise-if
;;;---------------------------------------------------------------------------


(define-prim&proc (bitwise-if (x exact-integer)
                              (y exact-integer)
                              (z exact-integer))
  (##bitwise-ior2 (##bitwise-and2 x y)
                  (##bitwise-and2 (##bitwise-not x) z)))

;;;---------------------------------------------------------------------------
;;; bit-set? copy-bit bit-swap
;;;---------------------------------------------------------------------------

(define-prim&proc (copy-bit (ind  index)
                            (i    exact-integer)
                            (bool boolean))

  (define (fixnum-overflow)
    (##raise-fixnum-overflow-exception copy-bit ind i bool))

  (define (general-case)
    (macro-if-bignum
     (##bitwise-xor2 i (##arithmetic-shift 1 ind))
     (fixnum-overflow)))

  (if (##eq? bool (##bit-set? ind i))
      i
      (macro-exact-int-dispatch-no-error
       i
       ;; i a fixnum
       (if (##< ind (##fixnum-width))
           (##fxxor i (##fxarithmetic-shift-left 1 ind))
           (general-case))
       ;; i a bignum
       (general-case))))

(define-prim&proc (bit-swap (ind1 index)
                            (ind2 index)
                            (i exact-integer))
  (define (fixnum-overflow)
    (##raise-fixnum-overflow-exception bit-swap ind i bool))

  (define (general-case)
    (macro-if-bignum
     (##bitwise-xor2 (##bitwise-ior2 (##arithmetic-shift 1 ind1)
                                     (##arithmetic-shift 1 ind2))
                    i)
     (fixnum-overflow)))

  (if (##eq? (##bit-set? ind1 i)
             (##bit-set? ind2 i))
      i
      (macro-exact-int-dispatch-no-error
       i
       (if (and (##fx< ind1 (##fixnum-width))
                (##fx< ind2 (##fixnum-width)))
           (##fxxor (##fxior (##fxarithmetic-shift-left 1 ind1)
                             (##fxarithmetic-shift-left 1 ind2))
                    i)
           (general-case))
       (general-case))))

;;;---------------------------------------------------------------------------
;;; any-bit-set? every-bit-set?
;;;---------------------------------------------------------------------------

(define-prim&proc (any-bit-set? (test-bits exact-integer)
                                (i         exact-integer))
  (##not (##eqv? (##bitwise-and2 test-bits i) 0)))

(define-prim&proc (every-bit-set? (test-bits exact-integer)
                                  (i         exact-integer))
  (##eqv? (##bitwise-and2 test-bits i) test-bits))

;;;---------------------------------------------------------------------------
;;; first-set-bit
;;;
;;; bit-field bit-field-any? bit-field-every?
;;;---------------------------------------------------------------------------

(define-prim&proc (bit-field (i     exact-integer)
                             (start index)
                             (end   index))
  (if (##fx> start end)
      (##raise-range-exception end bit-field i start end)
      (let ((size (##- end start)))

        (define (fixnum-overflow)
          (##raise-fixnum-overflow-exception bit-field i start end))

        (define (general-fixnum-case)
          (macro-if-bignum
           (##extract-bit-field size start (##fixnum->bignum i))
           (fixnum-overflow)))

        (cond ((##eqv? size 0)
               0)
              ((and (##not (##negative? i))
                    (##fx< (##fx- (##integer-length i) size)
                           start))
               (##arithmetic-shift i (##- start)))
              (else
               (macro-exact-int-dispatch-no-error
                i
                (cond ((##fx< size (##fixnum-width))
                       (##fxand (##bit-mask size) (##fxarithmetic-shift-right i start)))
                      ((##fxnegative? i)
                       (general-fixnum-case))
                      (else
                       (##fxarithmetic-shift-right i start)))
                (##extract-bit-field size start i)))))))

(define-prim&proc (bit-field-any? (i     exact-integer)
                                  (start index)
                                  (end   index))
  (if (##fx> start end)
      (##raise-range-exception end bit-field-any? i start end)
      (let ((size (##- end start)))
        (if (##eqv? size 0)
            #f
            (macro-exact-int-dispatch-no-error
             i
             ;; fixnum
             (##not
              ;; seems easier to check that no bits are set
              (if (##fx< size (##fixnum-width))
                  (##eqv? 0 (##fxand (##bit-mask size)
                                     (##arithmetic-shift i (##- start))))
                  (##eqv? 0 (##arithmetic-shift i (##- start)))))
             ;; bignum
             (##not (##eqv? 0 (##bitwise-and2 (##bit-mask size)
                                             (##arithmetic-shift i (##- start))))))))))

(define-prim&proc (bit-field-every? (i     exact-integer)
                                    (start index)
                                    (end   index))
  (if (##fx> start end)
      (##raise-range-exception end bit-field-any? i start end)
      (let ((size (##- end start)))
        (if (##eqv? size 0)
            #t
            (macro-exact-int-dispatch-no-error
             i
             ;; fixnum
             (if (##fx< size (##fixnum-width))
                 (let ((mask (##bit-mask size)))
                   (##eqv? mask (##fxand mask (##arithmetic-shift i (##- start)))))
                 (##eqv? -1 (##arithmetic-shift i (##- start))))
             ;; bignum
             (let ((mask (##bit-mask size)))
               (##eqv? mask (##bitwise-and2 mask (##arithmetic-shift i (##- start))))))))))

;;;---------------------------------------------------------------------------
;;; bit-field-clear bit-field-set
;;;---------------------------------------------------------------------------

(define-prim&proc (bit-field-clear (i     exact-integer)
                                   (start index)
                                   (end   index))

  (define (fixnum-overflow)
    (##raise-fixnum-overflow-exception bit-field-clear i start end))

  (define (general-case size)
    (macro-if-bignum
     (##bitwise-and2 i (##bitwise-not (##fxarithmetic-shift-left (##bit-mask size) start)))
     (fixnum-overflow)))

  (if (##fx> start end)
      (##raise-range-exception end bit-field-clear i start end)
      (let ((size (##- end start)))
        (if (##eqv? size 0)
            i
            (macro-exact-int-dispatch-no-error
             i
             (cond ((##fx< end (##fixnum-width))
                    (##fxand i (##fxnot (##fxarithmetic-shift-left (##bit-mask size) start))))
                   ((##fxnegative? i)
                    (general-case size))
                   ((##fx< start (##fixnum-width))
                    (##fxand i (##fxnot (##fxarithmetic-shift-left -1 start))))
                   (else
                    i))
             (general-case size))))))

(define-prim&proc (bit-field-set (i     exact-integer)
                                 (start index)
                                 (end   index))

  (define (fixnum-overflow)
    (##raise-fixnum-overflow-exception bit-field-set i start end))

  (define (general-case size)
    (macro-if-bignum
     (##bitwise-ior2 i (##fxarithmetic-shift-left (##bit-mask size) start))
     (fixnum-overflow)))

  (if (##fx> start end)
      (##raise-range-exception end bit-field-set i start end)
      (let ((size (##- end start)))
        (if (##eqv? size 0)
            i
            (macro-exact-int-dispatch-no-error
             i
             (cond ((##< end (##fixnum-width))
                    (##fxior i (##fxarithmetic-shift-left (##bit-mask size) start)))
                   ((##not (##fxnegative? i))
                    (general-case size))
                   ((##< start (##fixnum-width))
                    (##fxior i (##fxarithmetic-shift-left -1 start)))
                   (else
                    i))
             (general-case size))))))

;;;---------------------------------------------------------------------------
;;; bit-field-replace bit-field-replace-same
;;;---------------------------------------------------------------------------


(define-prim&proc (bit-field-replace (dest   exact-integer)
                                     (source exact-integer)
                                     (start  index)
                                     (end    index))

  (if (##fx> start end)
      (##raise-range-exception end bit-field-replace dest source start end)
      (let ((size (##- end start)))
        (if (##eqv? size 0)
            dest
            (##replace-bit-field size start source dest)))))

(define-prim&proc (bit-field-replace-same (dest   exact-integer)
                                          (source exact-integer)
                                          (start  index)
                                          (end    index))
  (##if (##fx> start end)
        (##raise-range-exception end bit-field-replace-same dest source start end)
        (let ((size (##- end start)))
          (if (##eqv? size 0)
              dest
              (##copy-bit-field size start source dest)))))

;;;---------------------------------------------------------------------------
;;; bit-field-rotate bit-field-reverse
;;;---------------------------------------------------------------------------

(define-prim&proc (bit-field-rotate (n     exact-integer)
                                    (count exact-integer); can be neg
                                    (start index)
                                    (end   index))
  (if (##< end start)
      (##raise-range-exception end bit-field-rotate n count start end)
      (let ((width (##fx- end start)))
        (if (##eqv? 0 width)
            n
            (let* ((count (##modulo count width))
                   (mask  (##bit-mask width))
                   (zn    (##bitwise-and2 mask (##arithmetic-shift n (##- start)))))
              (##bitwise-ior2
               (##arithmetic-shift
                (##bitwise-ior2
                 (##bitwise-and2
                  mask
                  (##arithmetic-shift zn count))
                 (##arithmetic-shift zn (##fx- count width)))
                start)
               (##bitwise-and2
                (##bitwise-not (##arithmetic-shift mask start))
                n)))))))

(define ##fdigits-per-adigit
  (##fxquotient (##bignum.adigit-width) (##bignum.fdigit-width)))

(macro-case-target
 ((C)
  (define-macro (macro-bit-reverse-table)

    (define (bit-reverse i)
      ;; 0 <= i <= (- ##bignum.fdigit-base 1)
      (let loop ((i i)
                 (result 0)
                 (bit 8))
        (if (eqv? bit 0)
            result
            (loop (fxarithmetic-shift-right i 1)
                  (fxior (fxarithmetic-shift-left result 1)
                         (fxand i 1))
                  (fx- bit 1)))))

    `',(list->vector
        (map bit-reverse (iota 256)))))
 (else
  (define-macro (macro-bit-reverse-table)

    (define (bit-reverse i)
      ;; 0 <= i <= (- ##bignum.fdigit-base 1)
      (let loop ((i i)
                 (result 0)
                 (bit 7))
        (if (eqv? bit 0)
            result
            (loop (fxarithmetic-shift-right i 1)
                  (fxior (fxarithmetic-shift-left result 1)
                         (fxand i 1))
                  (fx- bit 1)))))

    `',(list->vector
        (map bit-reverse (iota 128))))))

(define-prim&proc (bit-field-reverse (i     exact-integer)
                                     (start index)
                                     (end   index))

  (define (bit-reverse i)

    ;; 0 <= i <= (- bignum.fdigit-base 1)

    (define bit-reverse-table (macro-bit-reverse-table))

    (vector-ref bit-reverse-table i))

  (if (##fx< end start)
      (##raise-range-exception end bit-field-reverse i start end)
      (let ((width (##fx- end start)))
        (if (##eqv? width 0)
            i
            (let ((reversed-field
                   (let* ((field
                           (##bit-field i start end))
                          (field-fdigit-size
                           (##fxquotient (fx+ (##bignum.fdigit-width) width -1)
                                         (##bignum.fdigit-width)))
                          (field-bit-size
                           (##fx* field-fdigit-size (##bignum.fdigit-width))))
                     (if (##< field-bit-size (##fixnum-width))
                         ;; fixnum loop
                         (let loop ((f field)
                                    (s field-fdigit-size)
                                    (result 0))
                           (if (##eqv? s 0)
                               (##fxarithmetic-shift-right result (##fx- field-bit-size width))
                               (loop (##fxarithmetic-shift-right f (##bignum.fdigit-width))
                                     (##fx- s 1)
                                     (##fxior (##fxarithmetic-shift-left result (##bignum.fdigit-width))
                                              (bit-reverse (##fxand ##bignum.fdigit-mask f))))))
                         ;; bignum loop
                         (let* ((big-field
                                 (if (##fixnum? field)
                                     (##fixnum->bignum field)
                                     field))
                                (big-field-adigits   ;; want a zero adigit up top
                                 (##fx+ (##fxquotient (##fx+ field-fdigit-size ##fdigits-per-adigit -1)
                                                      ##fdigits-per-adigit)
                                        1))
                                (big-field-fdigits
                                 (##fx* big-field-adigits ##fdigits-per-adigit))
                                (result
                                 (##bignum.make big-field-adigits big-field #f)))
                           (let loop ((low 0)
                                      (high (##fx- big-field-fdigits 1)))
                             (if (##fx<= low high)
                                 (let ((temp (##bignum.fdigit-ref result low)))
                                   ;; redundant but correct when low = high
                                   (##bignum.fdigit-set! result low  (bit-reverse (##bignum.fdigit-ref result high)))
                                   (##bignum.fdigit-set! result high (bit-reverse temp))
                                   (loop (##fx+ low 1)
                                         (##fx- high 1)))
                                 (##arithmetic-shift (##bignum.normalize! result) (##fx- width (##fx* big-field-adigits (##bignum.adigit-width)))))))))))
              (##bit-field-replace i reversed-field start end))))))

;;;---------------------------------------------------------------------------
;;; bits->list list->bits bits->vector vector->bits
;;; bits
;;; bitwise-fold bitwise-for-each bitwise-unfold
;;;---------------------------------------------------------------------------

(define-prim&proc (bitwise-fold (proc procedure)
                                (seed object)
                                (i    exact-integer))
  (macro-exact-int-dispatch-no-error
   i
   (let loop ((result seed)
              (i i)
              (N (##integer-length i)))
     (if (##eqv? N 0)
         result
         (loop (proc (##fxodd? i) result)
               (##fxarithmetic-shift-right i 1)
               (##fx- N 1))))
   ;; bignum; a linear algorithm in (integer-length i)
   (let ((N (##integer-length i)))
     (let loop ((k 0)
                (result seed))
       (if (##fx= k N)
           result
           (loop (##fx+ k 1)
                 (proc (##bit-set? k i) result)))))))

(define-prim&proc (bitwise-for-each (proc procedure)
                                    (i    exact-integer))
  (macro-exact-int-dispatch-no-error
   i
   ;; fixnum
   (let loop ((i i)
              (N (##integer-length i)))
     (if (##< 0 N)
         (begin
           (proc (##fxodd? i))
           (loop (##fxarithmetic-shift-right i 1)
                 (##fx- N 1)))))
   ;; bignum, a linear algorithm in (integer-legnth i)
   (let ((N (##integer-length i)))
     (let loop ((k 0))
       (if (##fx< k N)
           (begin
             (proc (##bit-set? k i))
             (loop (##fx+ k 1))))))))

(define-prim&proc (bitwise-unfold (stop?     procedure)
                                  (mapper    procedure)
                                  (successor procedure)
                                  (seed      object))

  (define (fixnum-overflow)
    (##raise-fixnum-overflow-exception bitwise-unfold stop? mapper successor seed))

  (let loop ((indices '())      ;; indices of 1 bits in result, in decreasing order
             (index 0)          ;; a bignum here is OK as long as no entries of indices are bignums
             (state seed))
    (if (stop? state)
        (if (or (null? indices)
                (< (car indices)              ;; largest index
                   (fx- (##fixnum-width) 1))) ;; (expt 2 (- (##fixnum-width) 1)) is not a fixnum
            ;; result is a fixnum
            (let inner ((result 0)
                        (indices indices))
              (if (null? indices)
                  result
                  (inner (fxior result
                                (fxarithmetic-shift-left 1 (car indices)))
                         (cdr indices))))
            ;; result is a bignum
            (macro-if-bignum
             (let* ((needed-bits
                     (+ (car indices)
                        (##bignum.adigit-width)
                        -1))
                    (result
                     (if (fixnum? needed-bits)
                         ;; ##bignum.make requires a fixnum argument, and so does
                         ;; ##bignum.adigit-div.
                         (##bignum.make-zeros (##bignum.adigit-div needed-bits))
                         ;; can't make a bignum this big.
                         (##raise-heap-overflow-exception))))
               (for-each (lambda (index)
                           (let ((mdigit-index  (##bignum.mdigit-div index))
                                 (mdigit-offset (##bignum.mdigit-mod index)))
                             (##bignum.mdigit-set! result
                                                   mdigit-index
                                                   (fxior (##bignum.mdigit-ref result mdigit-index)
                                                          (fxarithmetic-shift-left 1 mdigit-offset)))))
                         indices)
               (##bignum.normalize! result))
             (fixnum-overflow)))
        (loop (if (mapper state)
                  (cons index indices)
                  indices)
              (+ index 1)
              (successor state)))))

;;;---------------------------------------------------------------------------
;;; make-bitwise-generator
;;;---------------------------------------------------------------------------

(define-prim&proc (make-bitwise-generator (i exact-integer))
  (let ((index 0))
    (lambda ()
      (let ((result (##bit-set? index i)))
        (set! index (##+ index 1))  ;;; this could be a bignum
        result))))

;;;---------------------------------------------------------------------------
;;; END
;;;---------------------------------------------------------------------------



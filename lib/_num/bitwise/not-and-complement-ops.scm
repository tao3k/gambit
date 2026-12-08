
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

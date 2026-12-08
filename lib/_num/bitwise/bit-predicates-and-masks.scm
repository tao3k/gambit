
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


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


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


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



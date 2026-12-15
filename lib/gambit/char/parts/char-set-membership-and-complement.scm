(define-prim&proc (char-set-contains? (char-set char-set) (char char))
  (primitive (char-set-contains?-code char-set (char->integer char))))

(define-primitive (char-set-contains?-code (char-set char-set) (code fixnum))
  (let ((hi-lo-complement (macro-char-set-hi-lo-complement char-set)))
    (if (fx> hi-lo-complement 1)

        ;; class range representation
        (fxodd?
         (if (fx< code (u8vector-length ##unicode-class))
             (let ((class (u8vector-ref ##unicode-class code)))
               (if (and (fx< class
                             (fxarithmetic-shift-right hi-lo-complement 9))
                        (fx>= class
                              (fxand
                               (fxarithmetic-shift-right hi-lo-complement 1)
                               255)))
                   (fxxor 1 hi-lo-complement)
                   hi-lo-complement))
             hi-lo-complement))

        ;; in-out boundaries representation
        (fxodd?
         (fxxor
          (primitive
           (char-set-boundaries-lookup
            (macro-char-set-boundaries char-set)
            code))
          hi-lo-complement)))))

(define-primitive (char-set-boundaries-lookup boundaries code)
  (let loop ((lo 0) (hi (fx- (macro-boundaries-length boundaries) 1)))
    (if (fx<= lo hi)
        (let ((mid (fxarithmetic-shift-right (fx+ lo hi) 1)))
          (if (fx<= (macro-boundaries-ref boundaries mid) code)
              (loop (fx+ mid 1) hi)
              (loop lo (fx- mid 1))))
        lo)))

(define-prim&proc (char-set-every (pred procedure) (char-set char-set))
  (let loop ((cursor (primitive (char-set-cursor char-set))))
    (if (macro-end-of-char-set? cursor)
        #t
        (and (pred (macro-char-set-ref char-set cursor))
             (loop (macro-char-set-cursor-next char-set cursor))))))

(define-prim&proc (char-set-any (pred procedure) (char-set char-set))
  (let loop ((cursor (primitive (char-set-cursor char-set))))
    (if (macro-end-of-char-set? cursor)
        #f
        (or (pred (macro-char-set-ref char-set cursor))
            (loop (macro-char-set-cursor-next char-set cursor))))))

;;;----------------------------------------------------------------------------

;;; Character-set algebra

(define-prim&proc (char-set-adjoin
                   (char-set char-set)
                   (char char) ...)
  (let ((code-list (primitive (char-list->code-list char))))
    (if (fixnum? code-list)
        (macro-fail-check-char code-list ((%procedure%) char-set . char))
        (primitive
         (char-set-union2
          char-set
          (primitive (code-list->char-set code-list)))))))

(define-prim&proc (char-set-delete
                   (char-set char-set)
                   (char char) ...)
  (let ((code-list (primitive (char-list->code-list char))))
    (if (fixnum? code-list)
        (macro-fail-check-char code-list ((%procedure%) char-set . char))
        (primitive
         (char-set-difference2
          char-set
          (primitive (code-list->char-set code-list)))))))

(define-prim&proc (char-set-adjoin!
                   (char-set (and char-set mutable))
                   (char char) ...)
  (let ((code-list (primitive (char-list->code-list char))))
    (if (fixnum? code-list)
        (macro-fail-check-char code-list ((%procedure%) char-set . char))
        (primitive
         (char-set-union2
          char-set
          (primitive (code-list->char-set code-list)))))))

(define-prim&proc (char-set-delete!
                   (char-set (and char-set mutable))
                   (char char) ...)
  (let ((code-list (primitive (char-list->code-list char))))
    (if (fixnum? code-list)
        (macro-fail-check-char code-list ((%procedure%) char-set . char))
        (primitive
         (char-set-difference2
          char-set
          (primitive (code-list->char-set code-list)))))))

(define-prim&proc (char-set-complement (char-set char-set))
  (macro-make-char-set
   (macro-char-set-boundaries char-set)
   (fxxor 1 (macro-char-set-hi-lo-complement char-set)))) ;; flip complement

(define-prim&proc (char-set-complement! (char-set (and char-set mutable)))
  (macro-char-set-hi-lo-complement-set!
   char-set
   (fxxor 1 (macro-char-set-hi-lo-complement char-set))) ;; flip complement
  char-set)

(define-primitive (char-set-merge-boundaries
                   boundaries1
                   boundaries2
                   complement1
                   complement2)

  ;;(##namespace ("" pp))

  (define (merge-i-i i1 i2 result)
    ;;(pp (list 'merge-i-i i1 i2 result))
    (cond ((fx< i1 0)
           (complement result))
          ((fx< i2 0)
           (complement result))
          (else
           (let ((b1 (macro-boundaries-ref boundaries1 i1))
                 (b2 (macro-boundaries-ref boundaries2 i2)))
             (if (fx<= b1 b2)
                 (merge-i-o i1
                            (fx- i2 1) ;; b2 is redundant
                            result)
                 (merge-o-i (fx- i1 1) ;; b1 is redundant
                            i2
                            result))))))

  (define (merge-i-o i1 i2 result)
    ;;(pp (list 'merge-i-o i1 i2 result))
    (cond ((fx< i1 0)
           (complement result))
          ((fx< i2 0)
           (prepend-i boundaries1 i1 result))
          (else
           (let ((b1 (macro-boundaries-ref boundaries1 i1))
                 (b2 (macro-boundaries-ref boundaries2 i2)))
             (if (fx<= b1 b2)
                 (merge-i-i i1
                            (fx- i2 1) ;; b2 is redundant
                            result)
                 (merge-o-o (fx- i1 1) ;; b1 is a boundary
                            i2
                            (cons b1 result)))))))

  (define (merge-o-i i1 i2 result)
    ;;(pp (list 'merge-o-i i1 i2 result))
    (cond ((fx< i1 0)
           (prepend-i boundaries2 i2 result))
          ((fx< i2 0)
           (complement result))
          (else
           (let ((b1 (macro-boundaries-ref boundaries1 i1))
                 (b2 (macro-boundaries-ref boundaries2 i2)))
             (if (fx<= b2 b1)
                 (merge-i-i (fx- i1 1) ;; b1 is redundant
                            i2
                            result)
                 (merge-o-o i1
                            (fx- i2 1) ;; b2 is a boundary
                            (cons b2 result)))))))

  (define (merge-o-o i1 i2 result)
    ;;(pp (list 'merge-o-o i1 i2 result))
    (cond ((fx< i1 0)
           (prepend-o boundaries2 i2 result))
          ((fx< i2 0)
           (prepend-o boundaries1 i1 result))
          (else
           (let ((b1 (macro-boundaries-ref boundaries1 i1))
                 (b2 (macro-boundaries-ref boundaries2 i2)))
             (if (fx<= b1 b2)
                 (merge-o-i i1
                            (fx- i2 1) ;; b2 is a boundary
                            (cons b2 result))
                 (merge-i-o (fx- i1 1) ;; b1 is a boundary
                            i2
                            (cons b1 result)))))))

  (define (prepend-i boundaries i result)
    ;;(pp (list 'prepend-i i result))
    (if (fx< i 0)
        (complement result)
        (prepend-o boundaries
                   (fx- i 1)
                   (cons (macro-boundaries-ref boundaries i) result))))

  (define (prepend-o boundaries i result)
    ;;(pp (list 'prepend-o i result))
    (if (fx< i 0)
        result
        (prepend-i boundaries
                   (fx- i 1)
                   (cons (macro-boundaries-ref boundaries i) result))))

  (define (complement result)
    ;;(pp (list 'complement result))
    (if (and (pair? result) (eqv? 0 (car result)))
        (cdr result)
        (cons 0 result)))

  (let ((i1 (fx- (macro-boundaries-length boundaries1) 1))
        (i2 (fx- (macro-boundaries-length boundaries2) 1)))
    (if (fxodd? (fxxor i2
                       complement2))
        (if (fxodd? (fxxor i1
                           complement1))
            (merge-o-o i1 i2 '())
            (merge-i-o i1 i2 '()))
        (if (fxodd? (fxxor i1
                           complement1))
            (merge-o-i i1 i2 '())
            (merge-i-i i1 i2 '())))))

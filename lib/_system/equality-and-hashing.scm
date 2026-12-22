(define-prim (equal? obj1 obj2)
  (##equal? obj1 obj2))

;;;----------------------------------------------------------------------------

;;; Object hashing.

;;;----------------------------------------------------------------------------

(define-prim (##symbol-hash sym))

(define-prim (symbol-hash sym)
  (macro-force-vars (sym)
    (macro-check-symbol sym 1 (symbol-hash sym)
      (##symbol-hash sym))))

(define-prim (##keyword-hash key))

(define-prim (keyword-hash key)
  (macro-force-vars (key)
    (macro-check-keyword key 1 (keyword-hash key)
      (##keyword-hash key))))

(define-prim (##string=?-hash str)

  ;; for all str2 we must have that (##string=? str str2) implies that
  ;; (= (##string=?-hash str) (##string=?-hash str2))

  ;; FNV1a hash function adapted to fixnums fitting in 32 bit words

  (let loop ((h (macro-fnv1a-offset-basis-fixnum32))
             (i 0))
    (if (##fx< i (##string-length str))
        (loop (macro-hash-combine
               h
               (##char->integer (##string-ref str i)))
              (##fx+ i 1))
        h)))

(define-prim (string=?-hash str)
  (macro-force-vars (str)
    (macro-check-string str 1 (string=?-hash str)
      (##string=?-hash str))))

(define-prim (##string-ci=?-hash str)

  ;; for all str2 we must have that (##string-ci=? str str2) implies that
  ;; (= (##string-ci=?-hash str) (##string-ci=?-hash str2))

  ;; FNV1a hash function adapted to fixnums fitting in 32 bit words

  (let ((str (##string-foldcase str)))
    (let loop ((h (macro-fnv1a-offset-basis-fixnum32))
               (i 0))
      (if (##fx< i (##string-length str))
          (loop (macro-hash-combine
                 h
                 (##char->integer (##string-ref str i)))
                (##fx+ i 1))
          h))))

(define-prim (string-ci=?-hash str)
  (macro-force-vars (str)
    (macro-check-string str 1 (string-ci=?-hash str)
      (##string-ci=?-hash str))))

(define-prim (##generic-hash obj)
  0)

(define-prim (##eq?-hash obj)

  ;; for all obj2 we must have that (##eq? obj obj2) implies that
  ;; (= (##eq?-hash obj) (##eq?-hash obj2))

  (define (portable-eq?-hash obj)
    (cond ((##symbol? obj)
           (##symbol-hash obj))
          ((##keyword? obj)
           (##keyword-hash obj))
          (else
           (##fxand
            (##object->serial-number obj) ;; always a nonnegative fixnum
            (macro-max-fixnum32)))))

  (macro-case-target

   ((C)
    (if (##mem-allocated? obj)
        (portable-eq?-hash obj)
        (##fxand
         (##type-cast obj (macro-type-fixnum))
         (macro-max-fixnum32))))

   (else
    (portable-eq?-hash obj))))

(define-prim (eq?-hash obj)
  (macro-force-vars (obj)
    (##eq?-hash obj)))

(define-prim (##eqv?-hash obj)

  ;; for all obj2 we must have that (##eqv? obj obj2) implies that
  ;; (= (##eqv?-hash obj) (##eqv?-hash obj2))

  (define (hash obj)
    (macro-number-dispatch obj
      (##eq?-hash obj) ;; obj = not a number
      (macro-hash-combine ;; obj = fixnum
       obj
       (macro-fnv1a-offset-basis-fixnum32))
      (let ((len (##bignum.mdigit-length obj))) ;; obj = bignum
        (let loop ((h (macro-fnv1a-offset-basis-fixnum32))
                   (i (##fx- len 1)))
          (if (##fx< i 0)
              h
              (loop (macro-hash-combine h (##bignum.mdigit-ref obj i))
                    (##fx- i 1)))))
      (macro-hash-combine (hash (macro-ratnum-numerator obj)) ;; obj = ratnum
                          (hash (macro-ratnum-denominator obj)))
      (##fleqv?-hash obj)
      (macro-hash-combine (hash (macro-cpxnum-real obj)) ;; obj = cpxnum
                          (hash (macro-cpxnum-imag obj)))))

  (hash obj))

(define-prim (eqv?-hash obj)
  (macro-force-vars (obj)
    (##eqv?-hash obj)))

(define-prim (##fleqv?-hash obj)
  (##declare (not interrupts-enabled))
  (macro-case-target

   ((C)
    ((c-lambda (float64)
               scheme-object
       "
#define ___HASH_ADD(a,b)((0x01000193 * ((a) ^ (b))) & ___MAX_FIX32)
___U64 n = ___F64_TO_U64(___arg1);
___U32 hi = ___U64_hi32(n);
___U32 lo = ___U64_lo32(n);
___return(___FIX(___HASH_ADD(___HASH_ADD(___HASH_ADD(hi>>16, hi&0xffff), lo>>16), lo&0xffff)));
")
     obj))

   (else
    0)))

(define-prim (##equal?-hash obj)

  ;; for all obj2 we must have that (##equal? obj obj2) implies that
  ;; (= (##equal?-hash obj) (##equal?-hash obj2))

  (##define-macro (bank0) `31)
  (##define-macro (bk x) `(##fxand ,x 31))
  (##define-macro (hb h b) `(##fx+ (##fxwraparithmetic-shift-left ,h 5) ,b))
  (##define-macro (hc x) `(##fxand (##fxarithmetic-shift-right ,x 5) ,(- (expt 2 (- 32 2 5)) 1)))
  (##define-macro (split b) `(##fxquotient (##fx+ ,b 2) 3))

  (define pair-salt      171863262)
  (define vector-salt    314126733)
  (define table-salt     381975548)
  (define structure-salt 473043521)
  (define box-salt       502140387)
  (define bvector-salt   219820757)

  (define (hash obj bank)
    (macro-force-vars (obj)
      (cond ((##pair? obj)
             (if (##fx= bank 0)
                 (hb pair-salt
                     0)
                 (let* ((b (##fx- bank 1))
                        (b1 (split b))
                        (h1 (hash (##car obj)
                                  b1))
                        (h2 (hash (##cdr obj)
                                  (##fx+ (##fx- b b1) (bk h1))))
                        (h (macro-hash-combine (hc h1) (hc h2))))
                   (if (##fx= bank (bank0))
                       h
                       (hb h
                           (bk h2))))))
            ((##vector? obj)
             (let ((len (##vector-length obj)))
               (if (or (##fx= bank 0) (##fx= len 0))
                   (hb (macro-hash-combine vector-salt len)
                       bank)
                   (let loop ((i 0)
                              (h vector-salt)
                              (b (##fx- bank 1)))
                     (if (##fx< i (##vector-length obj))
                         (let* ((b1 (split b))
                                (h1 (hash (##vector-ref obj i) b1)))
                           (loop (##fx+ i 1)
                                 (macro-hash-combine h (hc h1))
                                 (##fx+ (##fx- b b1) (bk h1))))
                         (if (##fx= bank (bank0))
                             h
                             (hb h
                                 b)))))))
            ((macro-table? obj)
             (table-hash obj bank))
            ((macro-char-set? obj)
             (##char-set-hash obj))
            ((##structure? obj)
             (let* ((type
                     (##structure-type obj))
                    (type-id
                     (##type-id type)))
               (if (##not (##fx= ;; opaque?
                           (##fxand
                            (##type-flags type)
                            1)
                           0))
                   (##eq?-hash obj)
                   (let ((h
                          (macro-hash-combine
                           structure-salt
                           (##eq?-hash type-id)))
                         (len
                          (##structure-length obj)))
                     (if (##fx= bank 0)
                         (hb (macro-hash-combine h len)
                             0)
                         (structure-hash obj
                                         type
                                         len
                                         h
                                         (##fx- bank 1)
                                         bank))))))
            ((##box? obj)
             (if (##fx= bank 0)
                 (hb box-salt
                     0)
                 (let* ((b1 (##fx- bank 1))
                        (h1 (hash (##unbox obj)
                                  b1))
                        (h (macro-hash-combine box-salt (hc h1))))
                   (if (##fx= bank (bank0))
                       h
                       (hb h
                           (bk h1))))))
            (else
             (let ((h (cond ((##symbol? obj)
                             (##symbol-hash obj))
                            ((##keyword? obj)
                             (##keyword-hash obj))
                            ((bvector? obj)
                             (cond ((##string? obj)
                                    (##string=?-hash obj))
                                   ((or (##flonum? obj)
                                        (macro-if-bignum
                                         (##bignum? obj)
                                         #f))
                                    (##eqv?-hash obj))
                                   (else
                                    ;; TODO: hash bytevectors in a portable way
                                    (bvector-hash obj))))
                            (else
                             (##eqv?-hash obj)))))
               (if (##fx= bank (bank0))
                   h
                   (hb h
                       bank)))))))

  (define (table-hash obj bank)
    (macro-case-target

     ((C)
      (let* ((len (##table-length obj))
             (h0 (macro-hash-combine
                  table-salt
                  (macro-hash-combine
                   (macro-table-flags obj)
                   (macro-hash-combine
                    (##eq?-hash (macro-table-test obj))
                    (macro-hash-combine
                     (if (macro-table-test obj)
                         (##eq?-hash (macro-table-hash obj))
                         0)
                     len))))))
        (if (or (##fx= bank 0) (##fx= len 0))
            (hb h0
                bank)
            (let* ((b (##fx- bank 1))
                   (b1 (##fxquotient b len))
                   (h
                    (##table-foldl
                     (lambda (x y)
                       ;; must be associative and commutative because
                       ;; end result must not depend on item ordering
                       (##fxxor x y))
                     h0
                     (lambda (key val)
                       (let ((h1 (hash val b1)))
                         (macro-hash-combine
                          (hc h1)
                          (if (macro-table-test obj)
                              (let ((f (macro-table-hash obj)))
                                (if (##eq? f ##equal?-hash)
                                    (hc (hash key (##fx- b1 (bk h1))))
                                    (f key)))
                              0))))
                     obj)))
              (if (##fx= bank (bank0))
                  h
                  (hb h
                      (##fx- b (##fx* b1 len))))))))

     (else
      ;; only use what ##equal? compares on all targets
      (hb (macro-hash-combine
           table-salt
           (macro-hash-combine
            (macro-table-flags obj)
            (macro-hash-combine
             (##eq?-hash (macro-table-test obj))
             (##table-length obj))))
          bank))))

  (define (bvector? obj)
    (macro-case-target

     ((C)
      (and (##subtyped? obj)
           (macro-subtype-bvector? (##subtype obj))))

     (else
      (or (##string? obj)
          (##u8vector? obj)
          (macro-if-s8vector (##s8vector? obj) #f)
          (macro-if-u16vector (##u16vector? obj) #f)
          (macro-if-s16vector (##s16vector? obj) #f)
          (macro-if-u32vector (##u32vector? obj) #f)
          (macro-if-s32vector (##s32vector? obj) #f)
          (macro-if-u64vector (##u64vector? obj) #f)
          (macro-if-s64vector (##s64vector? obj) #f)
          (macro-if-f32vector (##f32vector? obj) #f)
          (##f64vector? obj)))))

  (define (bvector-hash obj)
    (macro-case-target

     ((C)
      (let ()

       (define (u16vect-hash h i)
         (if (##fx< i 0)
             h
             (let ((x
                    (macro-if-u16vector
                     (##u16vector-ref obj i)
                     (let ((j (##fx* i 2)))
                       (##fx+ (##fxarithmetic-shift-left (##u8vector-ref obj j) 8)
                              (##u8vector-ref obj (##fx+ j 1)))))))
               (u16vect-hash (macro-hash-combine x h)
                             (##fx- i 1)))))

       (let ((len (##u8vector-length obj)))
         (u16vect-hash (##fxxor
                        (if (##fxodd? len)
                            (##u8vector-ref obj (##fx- len 1))
                            256)
                        (##fx+ len
                               (##fxarithmetic-shift-left
                                (##subtype obj)
                                20)))
                       (##fx- (##fxwraplogical-shift-right len 1) 1)))))

     (else
      (if (##u8vector? obj)
          (let loop ((h bvector-salt)
                     (i (##fx- (##u8vector-length obj) 1)))
            (if (##fx< i 0)
                h
                (loop (macro-hash-combine h (##u8vector-ref obj i))
                      (##fx- i 1))))
          bvector-salt))))

  (define (structure-hash obj type len h b bank)
    (if (##not type) ;; stop when we reach root of inheritance chain
        (if (##fx= bank (bank0))
            h
            (hb h
                b))
        (let ((fields (##type-fields type)))
          (let loop ((h h)
                     (b b)
                     (len len)
                     (i*3 (##fx- (##vector-length fields) 3)))
            (if (##fx< i*3 0)
                (structure-hash obj (##type-super type) len h b bank)
                (let ((field-attributes
                       (##vector-ref fields (##fx+ i*3 1)))
                      (len-1
                       (##fx- len 1)))
                  (if (##not (##fx= ;; equality-skip flag set?
                              (##fxand field-attributes 4)
                              0))
                      (loop h ;; don't hash this field
                            b
                            len-1
                            (##fx- i*3 3))
                      (let* ((b1
                              (split b))
                             (h1
                              (hash (##unchecked-structure-ref
                                     obj
                                     len-1
                                     type
                                     #f)
                                    b1)))
                           (loop (macro-hash-combine h (hc h1))
                                 (##fx+ (##fx- b b1) (bk h1))
                                 len-1
                                 (##fx- i*3 3))))))))))

  (hash obj (bank0)))

(define-prim (equal?-hash obj)
  (macro-force-vars (obj)
    (##equal?-hash obj)))

;;;----------------------------------------------------------------------------

;;; Tables.

;;; imports:
;;; from _kernel.scm
;;;    (##extract-procedure-and-arguments ...)
;;;    (##raise-type-exception ...)
;;; from _equal.scm
;;;    (##equal? ...)
;;; from _std.scm
;;;    (##length ...)
;;;    (##map ...)
;;;    (##fail-check-procedure ...)

;;; exports:
;;;    (##fail-check-table ...)
;;;    (##fail-check-unbound-key-exception ...)
;;;    (##list->table-aux ...)
;;;    (##make-table-aux ...)
;;;    (##raise-unbound-key-exception ...)
;;;    (##table->list ...)
;;;    (##table-copy ...)
;;;    (##table-length ...)
;;;    (##table-ref ...)
;;;    (##table-search ...)
;;;    (##table-set! ...)
;;;    (list->table ...)
;;;    (make-table ...)
;;;    (table->list ...)
;;;    (table-copy ...)
;;;    (table-length ...)
;;;    (table-ref ...)
;;;    (table-set! ...)
;;;    (table? ...)
;;;    (unbound-key-exception-arguments ...)
;;;    (unbound-key-exception-procedure ...)
;;;    (unbound-key-exception? ...)

;;;----------------------------------------------------------------------------

(implement-type-table)

(define-fail-check-type table (macro-type-table))

(define-check-type table (macro-type-table)
  macro-table?)

(implement-library-type-invalid-hash-number-exception)

(implement-library-type-unbound-key-exception)

(define-prim (##raise-unbound-key-exception proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   #f
   #f
   #f
   (lambda (procedure arguments dummy1 dummy2 dummy3)
     (macro-raise
      (macro-make-unbound-key-exception
       procedure
       arguments)))))

(define-prim (##table? obj)
  (macro-table? obj))

(define-prim (table? obj)
  (macro-table? obj))

;;;----------------------------------------------------------------------------


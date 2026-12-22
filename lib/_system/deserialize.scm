(define-prim (object->u8vector
              obj
              #!optional
              (transform (macro-absent-obj)))
  (macro-force-vars (transform)
    (if (eq? transform (macro-absent-obj))
        (##object->u8vector obj)
        (macro-check-procedure transform 2 (object->u8vector obj transform)
          (##object->u8vector obj transform)))))

(define-prim (##u8vector->object
              u8vect
              #!optional
              (transform (macro-absent-obj)))

  (define (err)
    (error "deserialization error"))

  (define state
    (vector 0
            u8vect
            0
            (make-vector 64)
            (if (eq? transform (macro-absent-obj))
                (lambda (x) x)
                transform)))

  (define (read-u8)
    (let ((ptr (vector-ref state 0))
          (u8vect (vector-ref state 1)))
      (if (fx< ptr (u8vector-length u8vect))
          (begin
            (vector-set! state 0 (fx+ ptr 1))
            (u8vector-ref u8vect ptr))
          (err))))

  (define (eof?)
    (let ((ptr (vector-ref state 0))
          (u8vect (vector-ref state 1)))
      (fx= ptr (u8vector-length u8vect))))

  (define (alloc! obj)
    (let* ((n (vector-ref state 2))
           (vect (vector-ref state 3))
           (len (vector-length vect)))
      (vector-set! state 2 (fx+ n 1))
      (if (fx= n len)
          (let* ((new-len (fx+ (fxwraplogical-shift-right (fx* len 3) 1) 1))
                 (new-vect (make-vector new-len)))
            (vector-set! state 3 new-vect)
            (subvector-move! vect 0 n new-vect 0)
            (vector-set! new-vect n obj))
          (vector-set! vect n obj))
      n))

  (define (shared-ref i)
    (let* ((n (vector-ref state 2))
           (vect (vector-ref state 3)))
      (if (fx< i n)
          (vector-ref vect i)
          (err))))

  (define (deserialize-nonneg-fixnum! n shift)
    (let loop ((n n)
               (shift shift)
               (range (fxwraplogical-shift-right (greatest-fixnum) shift)))
      (if (fx= range 0)
          (err)
          (let ((x (read-u8)))
            (if (fx< x #x80)
                (if (fx< range x)
                    (err)
                    (fxior n (fxarithmetic-shift-left x shift)))
                (let ((b (fxand x #x7f)))
                  (if (fx< range b)
                      (err)
                      (loop (fxior n (fxarithmetic-shift-left b shift))
                            (fx+ shift 7)
                            (fxwraplogical-shift-right range 7)))))))))

  (define (deserialize-flonum-32!)
    (let ((n (deserialize-nonneg-exact-int-of-length! 4)))
      (##ieee754-32->flonum n)))

  (define (deserialize-flonum-64!)
    (let ((n (deserialize-nonneg-exact-int-of-length! 8)))
      (##ieee754-64->flonum n)))

  (define (deserialize-nonneg-exact-int-of-length! len)
    (if (fx<= len 3) ;; result fits in a 32 bit fixnum?
        (let ((a (read-u8)))
          (if (fx= len 1)
              a
              (fx+ a
                   (fxarithmetic-shift-left
                    (let ((b (read-u8)))
                      (if (fx= len 2)
                          b
                          (fx+ b
                               (fxarithmetic-shift-left
                                (let ((c (read-u8)))
                                  c)
                                8))))
                    8))))
        (let* ((len/2 (fxwraplogical-shift-right len 1))
               (a (deserialize-nonneg-exact-int-of-length! len/2))
               (b (deserialize-nonneg-exact-int-of-length! (fx- len len/2))))
          (bitwise-ior a (arithmetic-shift b (fx* 8 len/2))))))

  (define (deserialize-exact-int-of-length! len)
    (let ((n (deserialize-nonneg-exact-int-of-length! len)))
      (if (bit-set? (fx- (fx* 8 len) 1) n)
          (+ n (arithmetic-shift -1 (fx* 8 len)))
          n)))

  (define (deserialize-string! x mask)
    (deserialize-string-of-length!
     (let ((lo (fxand x mask)))
       (if (fx< lo mask)
           lo
           (deserialize-nonneg-fixnum! 0 0)))))

  (define (deserialize-string-of-length! len)
    (let ((obj (make-string len)))
      (let loop ((i 0))
        (if (fx< i len)
            (let ((n (deserialize-nonneg-fixnum! 0 0)))
              (if (fx<= n (max-char-code))
                  (begin
                    (string-set! obj i (integer->char n))
                    (loop (fx+ i 1)))
                  (err)))
            obj))))

  (define (deserialize-vector-like! x make-vect vect-set!)
    (let* ((len (fxand x #x0f)))
      (if (fx< len #x0f)
          (deserialize-vector-like-fill! len make-vect vect-set!)
          (deserialize-vector-like-long! make-vect vect-set!))))

  (define (deserialize-vector-like-long! make-vect vect-set!)
    (let ((len (deserialize-nonneg-fixnum! 0 0)))
      (deserialize-vector-like-fill! len make-vect vect-set!)))

  (define (deserialize-vector-like-fill! len make-vect vect-set!)
    (let ((obj (make-vect len)))
      (alloc! obj)
      (let loop ((i 0))
        (if (fx< i len)
            (begin
              (vect-set! obj i (deserialize!))
              (loop (fx+ i 1)))
            obj))))

  (define (deserialize-homintvector! make-vect vect-set! elem-len signed? len)
    (let ((obj (make-vect len)))
      (let loop ((i 0))
        (if (fx< i len)
            (begin
              (vect-set!
               obj
               i
               (if signed?
                   (deserialize-exact-int-of-length! elem-len)
                   (deserialize-nonneg-exact-int-of-length! elem-len)))
              (loop (fx+ i 1)))
            (begin
              (alloc! obj)
              obj)))))

  (define (deserialize-homfloatvector! make-vect vect-set! len f32?)
    (let ((obj (make-vect len)))
      (let loop ((i 0))
        (if (fx< i len)
            (begin
              (vect-set!
               obj
               i
               (if f32?
                   (deserialize-flonum-32!)
                   (deserialize-flonum-64!)))
              (loop (fx+ i 1)))
            (begin
              (alloc! obj)
              obj)))))

  (define (deserialize-subprocedure!)
    (let ((x (read-u8)))
      (if (fx>= x (shared-tag))
          (shared-ref
           (deserialize-nonneg-fixnum! (fxand x #x7f) 7))
          (let ((subproc-id
                 (let ((id (fxand x #x7f)))
                   (if (fx< id #x7f)
                       id
                       (deserialize-nonneg-fixnum! 0 0)))))
            (deserialize-subprocedure-with-id! subproc-id)))))

  (define (deserialize-subprocedure-with-id! subproc-id)

    (define (get-subprocedure proc err parent-name subproc-id)
      (let ((obj (proc parent-name subproc-id)))
        ;;(##display parent-name ##stdout-port)
        ;;(##newline ##stdout-port)
        (if obj
          (begin
            (alloc! obj)
            obj)
          (err))))

    (let ((v (deserialize!)))
      (if (not (eqv? v (##system-version)))
          (err)
          (let* ((x
                  (read-u8))
                 (parent-name
                  (if (fx>= x (shared-tag))
                      (let ((name
                             (shared-ref
                              (deserialize-nonneg-fixnum!
                               (fxand x #x7f)
                               7))))
                        (if #f #;(not (symbol? name))
                            (err)
                            name))
                      (let ((name
                             (string->symbol (deserialize-string! x #x7f))))
                        (alloc! name)
                        name))))

            (get-subprocedure
              ##get-subprocedure-from-name-and-id
              (lambda ()
                (get-subprocedure
                  ##unknown-procedure-handler
                  err
                  parent-name
                  subproc-id))
              parent-name
              subproc-id)))))

  (define (create-global-var-if-needed sym)
    (let ((x (read-u8)))
      (if (fx= x 1)
          (##make-global-var sym))))

  (define (deserialize!)
    (let ((x (read-u8)))
      (if (fx>= x (shared-tag))

          (shared-ref
           (deserialize-nonneg-fixnum! (fxand x #x7f) 7))

          ((vector-ref state 4) ;; transform
           (cond ((fx>= x (false-tag))
                  (cond ((fx= x (false-tag))
                         #f)

                        ((fx= x (true-tag))
                         #t)

                        ((fx= x (nil-tag))
                         '())

                        ((fx= x (eof-tag))
                         #!eof)

                        ((fx= x (void-tag))
                         #!void)

                        ((fx= x (absent-tag))
                         (macro-absent-obj))

                        ((fx= x (unbound-tag))
                         #!unbound)

                        ((fx= x (unbound2-tag))
                         #!unbound2)

                        ((fx= x (optional-tag))
                         #!optional)

                        ((fx= x (key-tag))
                         #!key)

                        ((fx= x (rest-tag))
                         #!rest)

                        ((fx= x (missing-argument-tag))
                         (macro-missing-argument-obj))

                        ((fx= x (promise-tag))
                         (let ((obj (make-delay-promise #f)))
                           (alloc! obj)
                           (let ((state (deserialize!)))
                             (promise-state-set! obj state)
                             obj)))

                        ((macro-case-target ((c C) #t) (else #f))
                         (cond ((fx= x (unused-tag))
                                (macro-unused-obj))
                               ((fx= x (deleted-tag))
                                (macro-deleted-obj))
                               (else
                                (err))))

                        (else
                         (err))))

                 ((fx>= x (character-tag))
                  (cond ((fx= x (character-tag))
                         (let ((n (deserialize-nonneg-fixnum! 0 0)))
                           (if (fx<= n (max-char-code))
                               (integer->char n)
                               (err))))

                        ((fx= x (flonum-tag))
                         (let ((obj (deserialize-flonum-64!)))
                           (alloc! obj)
                           obj))

                        ((macro-if-ratnum (fx= x (ratnum-tag)) #f)
                         (let* ((num (deserialize!))
                                (den (deserialize!)))
                           (if #f #;(or (and (fixnum? den)
                                             (fx<= den 1))
                                        (and (bignum? den)
                                             (negative? den))
                                        (not (eqv? 1 (gcd num den))))
                           (err)
                           (let ((obj (macro-ratnum-make num den)))
                             (alloc! obj)
                             obj))))

                        ((macro-if-cpxnum (fx= x (cpxnum-tag)) #f)
                         (let* ((real (deserialize!))
                                (imag (deserialize!)))
                           (if #f #;(or (not (real? real))
                               (not (real? imag)))
                               (err)
                               (let ((obj (macro-cpxnum-make real imag)))
                                 (alloc! obj)
                                 obj))))

                        ((fx= x (pair-tag))
                         (let ((obj (cons #f #f)))
                           (alloc! obj)
                           (let* ((a (deserialize!))
                                  (d (deserialize!)))
                             (set-car! obj a)
                             (set-cdr! obj d)
                             obj)))

                        ((fx= x (continuation-tag))
                         (let ((obj
                                (make-continuation (macro-end-of-cont-marker) #f)))
                           (alloc! obj)
                           (let* ((frame (deserialize!))
                                  (denv (deserialize!)))
                             (if #f #;(not (frame? frame)) ;; should also check denv
                                 (err)
                                 (begin
                                   (continuation-frame-set! obj frame)
                                   (continuation-denv-set! obj denv)
                                   obj)))))

                        ((fx= x (boxvalues-tag))
                         (let ((len (deserialize-nonneg-fixnum! 0 0)))
                           (if (fx= len 1)
                               (let ((obj (box #f)))
                                 (alloc! obj)
                                 (set-box! obj (deserialize!))
                                 obj)
                               (let ((obj (make-values len)))
                                 (alloc! obj)
                                 (let loop ((i 0))
                                   (if (fx< i len)
                                       (begin
                                         (values-set! obj i (deserialize!))
                                         (loop (fx+ i 1)))
                                       obj))))))

                        ((fx= x (ui-symbol-tag))
                         (let* ((y (read-u8))
                                (name (deserialize-string! y #xff))
                                (hash (deserialize-exact-int-of-length! 4))
                                (obj (##make-uninterned-symbol name hash)))
                           (create-global-var-if-needed obj)
                           (alloc! obj)
                           obj))

                        ((fx= x (keyword-tag))
                         (let* ((name (deserialize-string! 0 0))
                                (obj (string->keyword name)))
                           (alloc! obj)
                           obj))

                        ((fx= x (ui-keyword-tag))
                         (let* ((y (read-u8))
                                (name (deserialize-string! y #xff))
                                (hash (deserialize-exact-int-of-length! 4))
                                (obj (##make-uninterned-keyword name hash)))
                           (alloc! obj)
                           obj))

                        ((fx= x (closure-tag))
                         (let ((subproc (deserialize-subprocedure!)))
                           (if #f ;;;;;;;not subprocedure
                               (err)
                               (let ((nb-closed
                                      (subprocedure-nb-closed subproc)))
                                 (if #f ;;;;; nb-closed < 0
                                     (err)
                                     (let ((obj (make-closure subproc nb-closed)))
                                       (alloc! obj)
                                       (let loop ((i 1))
                                         (if (fx<= i nb-closed)
                                             (let ((x (deserialize!)))
                                               (closure-set! obj i x)
                                               (loop (fx+ i 1)))
                                             obj))))))))

                        ((fx= x (frame-tag))
                         (let ((subproc (deserialize-subprocedure!)))
                           (if #f #;(not (##return? subproc))
                               (err)
                               (let* ((obj (make-frame subproc))
                                      (fs (frame-fs obj)))
                                 (alloc! obj)
                                 (let loop ((i 1))
                                   (if (fx<= i fs)
                                       (begin
                                         (frame-set!
                                          obj
                                          i
                                          (if (frame-slot-live? obj i)
                                              (deserialize!)
                                              0))
                                         (loop (fx+ i 1)))
                                       obj))))))

                        ((and (macro-case-target ((c C) #t) (else #f))
                              (fx= x (gchashtable-tag)))
                         (let* ((size (deserialize-nonneg-fixnum! 0 0))
                                (flags (deserialize-nonneg-fixnum! 0 0))
                                (count (deserialize-nonneg-fixnum! 0 0))
                                (min-count (deserialize-nonneg-fixnum! 0 0))
                                (free (deserialize-nonneg-fixnum! 0 0)))
                           (if #f ;;;;;;;;parameters OK?
                               (err)
                               ;;TODO: update to new gcht primitives
                               (let ((obj (##gc-hash-table-make 0 count min-count free size)))
                                 (alloc! obj)
                                 (let loop ((i (macro-gc-hash-table-key0)))
                                   (if (fx< i (##gc-hash-table-length obj))
                                       (let ((key (deserialize!)))
                                         (if (not (eq? key (macro-unused-obj)))
                                             (let ((val (deserialize!)))
                                               (##gc-hash-table-field-set!
                                                obj
                                                i
                                                key)
                                               (##gc-hash-table-field-set!
                                                obj
                                                (fx+ i 1)
                                                val)
                                               (loop (fx+ i 2)))
                                             (begin
                                               (macro-gc-hash-table-flags-set!
                                                obj
                                                (fxior ;; force rehash at next access!
                                                 flags
                                                 (fx+ (macro-gc-hash-table-flag-key-moved)
                                                      (macro-gc-hash-table-flag-need-rehash))))
                                               obj)))
                                       (err)))))))

                        ((fx= x (homvector-tag))
                         (let* ((len/type
                                 (deserialize-nonneg-fixnum! 0 0))
                                (len
                                 (fxwraplogical-shift-right len/type 4))
                                (type
                                 (fxand len/type #x0f)))
                           (cond ((fx= type (u8vector-tag))
                                  (deserialize-homintvector!
                                   (lambda (n) (make-u8vector n))
                                   (lambda (v i n) (u8vector-set! v i n))
                                   1
                                   #f
                                   len))
                                 ((macro-if-s8vector (fx= type (s8vector-tag)) #f)
                                  (deserialize-homintvector!
                                   (lambda (n) (make-s8vector n))
                                   (lambda (v i n) (s8vector-set! v i n))
                                   1
                                   #t
                                   len))
                                 ((macro-if-u16vector (fx= type (u16vector-tag)) #f)
                                  (deserialize-homintvector!
                                   (lambda (n) (make-u16vector n))
                                   (lambda (v i n) (u16vector-set! v i n))
                                   2
                                   #f
                                   len))
                                 ((macro-if-s16vector (fx= type (s16vector-tag)) #f)
                                  (deserialize-homintvector!
                                   (lambda (n) (make-s16vector n))
                                   (lambda (v i n) (s16vector-set! v i n))
                                   2
                                   #t
                                   len))
                                 ((macro-if-u32vector (fx= type (u32vector-tag)) #f)
                                  (deserialize-homintvector!
                                   (lambda (n) (make-u32vector n))
                                   (lambda (v i n) (u32vector-set! v i n))
                                   4
                                   #f
                                   len))
                                 ((macro-if-s32vector (fx= type (s32vector-tag)) #f)
                                  (deserialize-homintvector!
                                   (lambda (n) (make-s32vector n))
                                   (lambda (v i n) (s32vector-set! v i n))
                                   4
                                   #t
                                   len))
                                 ((macro-if-u64vector (fx= type (u64vector-tag)) #f)
                                  (deserialize-homintvector!
                                   (lambda (n) (make-u64vector n))
                                   (lambda (v i n) (u64vector-set! v i n))
                                   8
                                   #f
                                   len))
                                 ((macro-if-s64vector (fx= type (s64vector-tag)) #f)
                                  (deserialize-homintvector!
                                   (lambda (n) (make-s64vector n))
                                   (lambda (v i n) (s64vector-set! v i n))
                                   8
                                   #t
                                   len))
                                 ((macro-if-f32vector (fx= type (f32vector-tag)) #f)
                                  (deserialize-homfloatvector!
                                   (lambda (n) (make-f32vector n))
                                   (lambda (v i n) (f32vector-set! v i n))
                                   len
                                   #t))
                                 ((fx= type (f64vector-tag))
                                  (deserialize-homfloatvector!
                                   (lambda (n) (make-f64vector n))
                                   (lambda (v i n) (f64vector-set! v i n))
                                   len
                                   #f))
                                 (else
                                  (err)))))

                        (else
                         (err))))

                 ((fx>= x (exact-int-tag))
                  (let ((lo (fxand x #x0f)))
                    (if (fx< lo #x0b)
                        lo
                        (let* ((len
                                (if (fx= lo #x0f)
                                    (deserialize-nonneg-fixnum! 0 0)
                                    (fx- #x0f lo)))
                               (n
                                (deserialize-exact-int-of-length! len)))
                          (if (fx= lo #x0e)
                              n
                              (begin
                                (alloc! n)
                                n))))))

                 ((fx>= x (subprocedure-tag))
                  (let ((subproc-id
                         (let ((id (fxand x #x0f)))
                           (if (fx< id #x0f)
                               id
                               (deserialize-nonneg-fixnum! 0 0)))))
                    (deserialize-subprocedure-with-id! subproc-id)))

                 ((fx>= x (structure-tag))
                  (deserialize-vector-like!
                   x
                   (lambda (len)
                     (##make-structure
                      (macro-type-partially-initialized-structure)
                      len))
                   (lambda (obj i val)
                     (##unchecked-structure-set! obj val i #f #f))))

                 ((fx>= x (vector-tag))
                  (deserialize-vector-like!
                   x
                   (lambda (len)
                     (##make-vector len))
                   (lambda (obj i val)
                     (##vector-set! obj i val))))

                 ((fx>= x (string-tag))
                  (let ((obj (deserialize-string! x #x0f)))
                    (alloc! obj)
                    obj))

                 (else ;; symbol-tag
                  (let* ((name (deserialize-string! x #x0f))
                         (obj (string->symbol name)))
                    (create-global-var-if-needed obj)
                    (alloc! obj)
                    obj)))))))

  (let ((obj (deserialize!)))
    (if (eof?)
        obj
        (err))))

(define-prim (u8vector->object
              u8vect
              #!optional
              (transform (macro-absent-obj)))
  (macro-force-vars (u8vect transform)
    (macro-check-u8vector u8vect 1 (u8vector->object u8vect transform)
      (if (eq? transform (macro-absent-obj))
          (##u8vector->object u8vect)
          (macro-check-procedure transform 2 (u8vector->object u8vect transform)
            (##u8vector->object u8vect transform))))))

(define-prim (##get-subprocedure-from-name-and-id name subproc-id)
  (let ((parent (##global-var-primitive-ref
                 (##make-global-var name))))
    (and (procedure? parent)
         (##make-subprocedure parent subproc-id))))

(define-prim (##unknown-procedure-handler name subproc-id)
  #f)

(define-prim (##unknown-procedure-handler-set! x)
  (set! ##unknown-procedure-handler x))

(##namespace (""
 structure?
 gc-hash-table?
 fixnum?
 subvector-move!
 continuation?
 make-continuation
 continuation-frame
 continuation-frame-set!
 continuation-denv
 continuation-denv-set!
 continuation-fs
 continuation-ret
 continuation-link
 continuation-slot-live?
 continuation-ref
 continuation-set!
 continuation-next
 frame?
 make-frame
 frame-ret
 frame-fs
 frame-ref
 frame-set!
 frame-slot-live?
 subprocedure-parent-name
 subprocedure-id
 subprocedure-nb-closed
 closure?
 make-closure
 closure-code
 closure-ref
 closure-set!
 make-delay-promise
 promise-state
 promise-state-set!
 box?
 box
 unbox
 set-box!
 values?
 make-values
 values-length
 values-ref
 values-set!
 extract-bit-field
 bignum?
 subtyped?
 flonum?
 ratnum?
 cpxnum?
 promise?
 make-string
 string?
 string-length
 string-ref
 string-set!
 make-vector
 vector?
 vector-length
 vector-ref
 vector-set!
 make-s8vector
 s8vector?
 s8vector-length
 s8vector-ref
 s8vector-set!
 s8vector-shrink!
 make-u8vector
 u8vector?
 u8vector-length
 u8vector-ref
 u8vector-set!
 u8vector-shrink!
 fifo->u8vector
 make-s16vector
 s16vector?
 s16vector-length
 s16vector-ref
 s16vector-set!
 s16vector-shrink!
 make-u16vector
 u16vector?
 u16vector-length
 u16vector-ref
 u16vector-set!
 u16vector-shrink!
 make-s32vector
 s32vector?
 s32vector-length
 s32vector-ref
 s32vector-set!
 s32vector-shrink!
 make-u32vector
 u32vector?
 u32vector-length
 u32vector-ref
 u32vector-set!
 u32vector-shrink!
 make-s64vector
 s64vector?
 s64vector-length
 s64vector-ref
 s64vector-set!
 s64vector-shrink!
 make-u64vector
 u64vector?
 u64vector-length
 u64vector-ref
 u64vector-set!
 u64vector-shrink!
 make-f32vector
 f32vector?
 f32vector-length
 f32vector-ref
 f32vector-set!
 f32vector-shrink!
 make-f64vector
 f64vector?
 f64vector-length
 f64vector-ref
 f64vector-set!
 f64vector-shrink!
 symbol?
 symbol->string
 string->symbol
 keyword?
 keyword->string
 string->keyword
 integer-length
 table-ref
 table-set!
 uninterned-keyword?
 uninterned-symbol?
 char->integer
 integer->char
 vector
 cons
 pair?
 car
 cdr
 set-car!
 set-cdr!
 procedure?
 char?
 real?
 not
 eq?
 eqv?
 fx+
 fx-
 fx*
 fx<
 fx>
 fx=
 fx<=
 fx>=
 fxand
 fxior
 fxarithmetic-shift-left
 fxwraplogical-shift-right
 negative?
 +
 arithmetic-shift
 bit-set?
 bitwise-ior
 extract-bit-field
 gcd
 ))

;;;============================================================================

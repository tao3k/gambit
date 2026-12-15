(define (univ-emit-box? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'boxp) expr))

    (else
     (^instanceof (^type 'box) (^cast*-scmobj expr)))))

(define (univ-emit-box ctx expr)
  (^new 'box expr))

(define (univ-emit-unbox ctx expr)
  (^field 'val (^cast* 'box expr)))

(define (univ-emit-setbox ctx expr1 expr2)
  (^assign (^field 'val expr1) expr2))

(define (univ-emit-values-box ctx expr)
  (case (univ-values-representation ctx)

    ((class)
     (^new 'values expr))

    (else
     expr)))

(define (univ-emit-values-unbox ctx expr)
  (case (univ-values-representation ctx)

    ((class)
     (^field 'vals (^cast* 'values expr)))

    (else
     expr)))

(define (univ-emit-values? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'valuesp) expr))

    (else
     (case (univ-values-representation ctx)

       ((class)
        (^instanceof (^type 'values) (^cast*-scmobj expr)))

       (else
        (^array? expr))))))

(define (univ-emit-values-length ctx expr)
  (^array-length (^values-unbox expr)))

(define (univ-emit-values-ref ctx expr1 expr2)
  (^array-index (^values-unbox expr1) expr2))

(define (univ-emit-values-set! ctx expr1 expr2 expr3)
  (^assign (^array-index (^values-unbox expr1) expr2) expr3))

(define (univ-emit-vect-box ctx type expr)
  (case type
    ((scmobj) (univ-emit-vector-box ctx expr))
    ((u8)     (univ-emit-u8vector-box ctx expr))
    ((u16)    (univ-emit-u16vector-box ctx expr))
    ((u32)    (univ-emit-u32vector-box ctx expr))
    ((u64)    (univ-emit-u64vector-box ctx expr))
    ((s8)     (univ-emit-s8vector-box ctx expr))
    ((s16)    (univ-emit-s16vector-box ctx expr))
    ((s32)    (univ-emit-s32vector-box ctx expr))
    ((s64)    (univ-emit-s64vector-box ctx expr))
    ((f32)    (univ-emit-f32vector-box ctx expr))
    ((f64)    (univ-emit-f64vector-box ctx expr))
    (else
     (compiler-internal-error
      "univ-emit-vect-box, type not implemented"))))

(define (univ-emit-vect-unbox ctx type expr)
  (case type
    ((scmobj) (univ-emit-vector-unbox ctx expr))
    ((u8)     (univ-emit-u8vector-unbox ctx expr))
    ((u16)    (univ-emit-u16vector-unbox ctx expr))
    ((u32)    (univ-emit-u32vector-unbox ctx expr))
    ((u64)    (univ-emit-u64vector-unbox ctx expr))
    ((s8)     (univ-emit-s8vector-unbox ctx expr))
    ((s16)    (univ-emit-s16vector-unbox ctx expr))
    ((s32)    (univ-emit-s32vector-unbox ctx expr))
    ((s64)    (univ-emit-s64vector-unbox ctx expr))
    ((f32)    (univ-emit-f32vector-unbox ctx expr))
    ((f64)    (univ-emit-f64vector-unbox ctx expr))
    (else
     (compiler-internal-error
      "univ-emit-vect-unbox, type not implemented"))))

(define (univ-emit-vect? ctx type expr)
  (case type
    ((scmobj) (univ-emit-vector? ctx expr))
    ((u8)     (univ-emit-u8vector? ctx expr))
    ((u16)    (univ-emit-u16vector? ctx expr))
    ((u32)    (univ-emit-u32vector? ctx expr))
    ((u64)    (univ-emit-u64vector? ctx expr))
    ((s8)     (univ-emit-s8vector? ctx expr))
    ((s16)    (univ-emit-s16vector? ctx expr))
    ((s32)    (univ-emit-s32vector? ctx expr))
    ((s64)    (univ-emit-s64vector? ctx expr))
    ((f32)    (univ-emit-f32vector? ctx expr))
    ((f64)    (univ-emit-f64vector? ctx expr))
    (else
     (compiler-internal-error
      "univ-emit-vect?, type not implemented"))))

(define (univ-emit-vector-box ctx expr)
  (case (univ-vector-representation ctx 'scmobj)

    ((class)
     (^new 'vector expr))

    (else
     expr)))

(define (univ-emit-vector-unbox ctx expr)
  (case (univ-vector-representation ctx 'scmobj)

    ((class)
     (^field 'elems (^cast* 'vector expr)))

    (else
     (^downcast* '(array scmobj) expr))))

(define (univ-emit-vector? ctx expr)
  (if (univ-compactness>=? ctx 9)
      (^call-prim (^rts-method-use 'vectorp) expr)
      (univ-emit-vector?-inline ctx expr)))

(define (univ-emit-vector?-inline ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'vectorp) expr))

    (else
     (case (univ-vector-representation ctx 'scmobj)

       ((class)
        (^instanceof (^type 'vector) (^cast*-scmobj expr)))

       (else
        (^array? expr))))))

(define (univ-emit-vector-length ctx expr)
  (^array-length (^vector-unbox expr)))

(define (univ-emit-vector-shrink! ctx expr1 expr2)
  (^array-shrink! (^vector-unbox expr1) expr2))

(define (univ-emit-vector-ref ctx expr1 expr2)
  (^array-index (^vector-unbox expr1) expr2))

(define (univ-emit-vector-set! ctx expr1 expr2 expr3)
  (^assign (^array-index (^vector-unbox expr1) expr2) expr3))

(define (univ-emit-u8vector-box ctx expr)
  (case (univ-vector-representation ctx 'u8)

    ((class)
     (^new 'u8vector expr))

    (else
     expr)))

(define (univ-emit-u8vector-unbox ctx expr)
  (case (univ-vector-representation ctx 'u8)

    ((class)
     (^field 'elems (^cast* 'u8vector expr)))

    (else
     (^downcast* '(array u8) expr))))

(define (univ-emit-u8vector? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'u8vectorp) expr))

    (else
     (case (univ-vector-representation ctx 'u8)

       ((class)
        (^instanceof (^type 'u8vector) (^cast*-scmobj expr)))

       (else
        (^instanceof (^type '(array u8)) expr))))))

(define (univ-emit-u8vector-length ctx expr)
  (^array-length (^u8vector-unbox expr)))

(define (univ-shrink-by-copying-elems! ctx type expr1 expr2)
  (^assign (^field 'elems (^cast* type expr1))
           (case (target-name (ctx-target ctx))

             ((js)
              (^call-prim (^member (^field 'elems (^cast* type expr1))
                                   'subarray)
                          (^int 0)
                          expr2))

             (else
              (^subarray (^field 'elems (^cast* type expr1))
                         0
                         expr2)))))

(define (univ-emit-u8vector-shrink! ctx expr1 expr2)
  (case (univ-vector-representation ctx 'u8)

    ((class)
     (univ-shrink-by-copying-elems! ctx 'u8vector expr1 expr2))

    (else
     (^array-shrink! (^u8vector-unbox expr1) expr2))))

(define (univ-emit-u8vector-ref ctx expr1 expr2)
  (let ((code (^array-index (^u8vector-unbox expr1) expr2)))
    (case (target-name (ctx-target ctx))
      ((java) (^parens (^bitand (^int #xff) code)))
      (else   code))))

(define (univ-emit-u8vector-set! ctx expr1 expr2 expr3)
  (^assign (^array-index (^u8vector-unbox expr1) expr2) expr3))

(define (univ-emit-u16vector-box ctx expr)
  (case (univ-vector-representation ctx 'u16)

    ((class)
     (^new 'u16vector expr))

    (else
     (^downcast* '(array u16) expr))))

(define (univ-emit-u16vector-unbox ctx expr)
  (case (univ-vector-representation ctx 'u16)

    ((class)
     (^field 'elems (^cast* 'u16vector expr)))

    (else
     expr)))

(define (univ-emit-u16vector? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'u16vectorp) expr))

    (else
     (case (univ-vector-representation ctx 'u16)

       ((class)
        (^instanceof (^type 'u16vector) (^cast*-scmobj expr)))

       (else
        (^instanceof (^type '(array u16)) expr))))))

(define (univ-emit-u16vector-length ctx expr)
  (^array-length (^u16vector-unbox expr)))

(define (univ-emit-u16vector-shrink! ctx expr1 expr2)
  (case (univ-vector-representation ctx 'u16)

    ((class)
     (univ-shrink-by-copying-elems! ctx 'u16vector expr1 expr2))

    (else
     (^array-shrink! (^u16vector-unbox expr1) expr2))))

(define (univ-emit-u16vector-ref ctx expr1 expr2)
  (let ((code (^array-index (^u16vector-unbox expr1) expr2)))
    (case (target-name (ctx-target ctx))
      ((java) (^parens (^bitand (^int #xffff) code)))
      (else   code))))

(define (univ-emit-u16vector-set! ctx expr1 expr2 expr3)
  (^assign (^array-index (^u16vector-unbox expr1) expr2) expr3))

(define (univ-emit-u32vector-box ctx expr)
  (case (univ-vector-representation ctx 'u32)

    ((class)
     (^new 'u32vector expr))

    (else
     expr)))

(define (univ-emit-u32vector-unbox ctx expr)
  (case (univ-vector-representation ctx 'u32)

    ((class)
     (^field 'elems (^cast* 'u32vector expr)))

    (else
     (^downcast* '(array u32) expr))))

(define (univ-emit-u32vector? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'u32vectorp) expr))

    (else
     (case (univ-vector-representation ctx 'u32)

       ((class)
        (^instanceof (^type 'u32vector) (^cast*-scmobj expr)))

       (else
        (^instanceof (^type '(array u32)) expr))))))

(define (univ-emit-u32vector-length ctx expr)
  (^array-length (^u32vector-unbox expr)))

(define (univ-emit-u32vector-shrink! ctx expr1 expr2)
  (case (univ-vector-representation ctx 'u32)

    ((class)
     (univ-shrink-by-copying-elems! ctx 'u32vector expr1 expr2))

    (else
     (^array-shrink! (^u32vector-unbox expr1) expr2))))

(define (univ-emit-u32vector-ref ctx expr1 expr2)
  (^array-index (^u32vector-unbox expr1) expr2))

(define (univ-emit-u32vector-set! ctx expr1 expr2 expr3)
  (^assign (^array-index (^u32vector-unbox expr1) expr2) expr3))

(define (univ-emit-u64vector-box ctx expr)
  (case (univ-vector-representation ctx 'u64)

    ((class)
     (^new 'u64vector expr))

    (else
     expr)))

(define (univ-emit-u64vector-unbox ctx expr)
  (case (univ-vector-representation ctx 'u64)

    ((class)
     (^field 'elems (^cast* 'u64vector expr)))

    (else
     (^downcast* '(array u64) expr))))

(define (univ-emit-u64vector? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'u64vectorp) expr))

    (else
     (case (univ-vector-representation ctx 'u64)

       ((class)
        (^instanceof (^type 'u64vector) (^cast*-scmobj expr)))

       (else
        (^instanceof (^type '(array u64)) expr))))))

(define (univ-emit-u64vector-length ctx expr)
  (^array-length (^u64vector-unbox expr)))

(define (univ-emit-u64vector-shrink! ctx expr1 expr2)
  (case (univ-vector-representation ctx 'u64)

;;    ((class)
;;     (univ-shrink-by-copying-elems! ctx 'u64vector expr1 expr2))

    (else
     (^array-shrink! (^u64vector-unbox expr1) expr2))))

(define (univ-emit-u64vector-ref ctx expr1 expr2)
  (^array-index (^u64vector-unbox expr1) expr2))

(define (univ-emit-u64vector-set! ctx expr1 expr2 expr3)
  (^assign (^array-index (^u64vector-unbox expr1) expr2) expr3))

(define (univ-emit-s8vector-box ctx expr)
  (case (univ-vector-representation ctx 's8)

    ((class)
     (^new 's8vector expr))

    (else
     expr)))

(define (univ-emit-s8vector-unbox ctx expr)
  (case (univ-vector-representation ctx 's8)

    ((class)
     (^field 'elems (^cast* 's8vector expr)))

    (else
     (^downcast* '(array s8) expr))))

(define (univ-emit-s8vector? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 's8vectorp) expr))

    (else
     (case (univ-vector-representation ctx 's8)

       ((class)
        (^instanceof (^type 's8vector) (^cast*-scmobj expr)))

       (else
        (^instanceof (^type '(array s8)) expr))))))

(define (univ-emit-s8vector-length ctx expr)
  (^array-length (^s8vector-unbox expr)))

(define (univ-emit-s8vector-shrink! ctx expr1 expr2)
  (case (univ-vector-representation ctx 's8)

    ((class)
     (univ-shrink-by-copying-elems! ctx 's8vector expr1 expr2))

    (else
     (^array-shrink! (^s8vector-unbox expr1) expr2))))

(define (univ-emit-s8vector-ref ctx expr1 expr2)
  (^array-index (^s8vector-unbox expr1) expr2))

(define (univ-emit-s8vector-set! ctx expr1 expr2 expr3)
  (^assign (^array-index (^s8vector-unbox expr1) expr2) expr3))

(define (univ-emit-s16vector-box ctx expr)
  (case (univ-vector-representation ctx 's16)

    ((class)
     (^new 's16vector expr))

    (else
     expr)))

(define (univ-emit-s16vector-unbox ctx expr)
  (case (univ-vector-representation ctx 's16)

    ((class)
     (^field 'elems (^cast* 's16vector expr)))

    (else
     (^downcast* '(array s16) expr))))

(define (univ-emit-s16vector? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 's16vectorp) expr))

    (else
     (case (univ-vector-representation ctx 's16)

       ((class)
        (^instanceof (^type 's16vector) (^cast*-scmobj expr)))

       (else
        (^instanceof (^type '(array s16)) expr))))))

(define (univ-emit-s16vector-length ctx expr)
  (^array-length (^s16vector-unbox expr)))

(define (univ-emit-s16vector-shrink! ctx expr1 expr2)
  (case (univ-vector-representation ctx 's16)

    ((class)
     (univ-shrink-by-copying-elems! ctx 's16vector expr1 expr2))

    (else
     (^array-shrink! (^s16vector-unbox expr1) expr2))))

(define (univ-emit-s16vector-ref ctx expr1 expr2)
  (^array-index (^s16vector-unbox expr1) expr2))

(define (univ-emit-s16vector-set! ctx expr1 expr2 expr3)
  (^assign (^array-index (^s16vector-unbox expr1) expr2) expr3))

(define (univ-emit-s32vector-box ctx expr)
  (case (univ-vector-representation ctx 's32)

    ((class)
     (^new 's32vector expr))

    (else
     expr)))

(define (univ-emit-s32vector-unbox ctx expr)
  (case (univ-vector-representation ctx 's32)

    ((class)
     (^field 'elems (^cast* 's32vector expr)))

    (else
     (^downcast* '(array s32) expr))))

(define (univ-emit-s32vector? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 's32vectorp) expr))

    (else
     (case (univ-vector-representation ctx 's32)

       ((class)
        (^instanceof (^type 's32vector) (^cast*-scmobj expr)))

       (else
        (^instanceof (^type '(array s32)) expr))))))

(define (univ-emit-s32vector-length ctx expr)
  (^array-length (^s32vector-unbox expr)))

(define (univ-emit-s32vector-shrink! ctx expr1 expr2)
  (case (univ-vector-representation ctx 's32)

    ((class)
     (univ-shrink-by-copying-elems! ctx 's32vector expr1 expr2))

    (else
     (^array-shrink! (^s32vector-unbox expr1) expr2))))

(define (univ-emit-s32vector-ref ctx expr1 expr2)
  (^array-index (^s32vector-unbox expr1) expr2))

(define (univ-emit-s32vector-set! ctx expr1 expr2 expr3)
  (^assign (^array-index (^s32vector-unbox expr1) expr2) expr3))

(define (univ-emit-s64vector-box ctx expr)
  (case (univ-vector-representation ctx 's64)

    ((class)
     (^new 's64vector expr))

    (else
     expr)))

(define (univ-emit-s64vector-unbox ctx expr)
  (case (univ-vector-representation ctx 's64)

    ((class)
     (^field 'elems (^cast* 's64vector expr)))

    (else
     (^downcast* '(array s64) expr))))

(define (univ-emit-s64vector? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 's64vectorp) expr))

    (else
     (case (univ-vector-representation ctx 's64)

       ((class)
        (^instanceof (^type 's64vector) (^cast*-scmobj expr)))

       (else
        (^instanceof (^type '(array s64)) expr))))))

(define (univ-emit-s64vector-length ctx expr)
  (^array-length (^s64vector-unbox expr)))

(define (univ-emit-s64vector-shrink! ctx expr1 expr2)
  (case (univ-vector-representation ctx 's64)

;;    ((class)
;;     (univ-shrink-by-copying-elems! ctx 's64vector expr1 expr2))

    (else
     (^array-shrink! (^s64vector-unbox expr1) expr2))))

(define (univ-emit-s64vector-ref ctx expr1 expr2)
  (^array-index (^s64vector-unbox expr1) expr2))

(define (univ-emit-s64vector-set! ctx expr1 expr2 expr3)
  (^assign (^array-index (^s64vector-unbox expr1) expr2) expr3))

(define (univ-emit-f32vector-box ctx expr)
  (case (univ-vector-representation ctx 'f32)

    ((class)
     (^new 'f32vector expr))

    (else
     expr)))

(define (univ-emit-f32vector-unbox ctx expr)
  (case (univ-vector-representation ctx 'f32)

    ((class)
     (^field 'elems (^cast* 'f32vector expr)))

    (else
     (^downcast* '(array f32) expr))))

(define (univ-emit-f32vector? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'f32vectorp) expr))

    (else
     (case (univ-vector-representation ctx 'f32)

       ((class)
        (^instanceof (^type 'f32vector) (^cast*-scmobj expr)))

       (else
        (^instanceof (^type '(array f32)) expr))))))

(define (univ-emit-f32vector-length ctx expr)
  (^array-length (^f32vector-unbox expr)))

(define (univ-emit-f32vector-shrink! ctx expr1 expr2)
  (case (univ-vector-representation ctx 'f32)

    ((class)
     (univ-shrink-by-copying-elems! ctx 'f32vector expr1 expr2))

    (else
     (^array-shrink! (^f32vector-unbox expr1) expr2))))

(define (univ-emit-f32vector-ref ctx expr1 expr2)
  (^array-index (^f32vector-unbox expr1) expr2))

(define (univ-emit-f32vector-set! ctx expr1 expr2 expr3)
  (^assign (^array-index (^f32vector-unbox expr1) expr2) expr3))


(define (univ-emit-f64vector-box ctx expr)
  (case (univ-vector-representation ctx 'f64)

    ((class)
     (^new 'f64vector expr))

    (else
     expr)))

(define (univ-emit-f64vector-unbox ctx expr)
  (case (univ-vector-representation ctx 'f64)

    ((class)
     (^field 'elems (^cast* 'f64vector expr)))

    (else
     (^downcast* '(array f64) expr))))

(define (univ-emit-f64vector? ctx expr)
  (case (univ-vector-representation ctx 'f64)

    ((class)
     (^instanceof (^type 'f64vector) (^cast*-scmobj expr)))

    (else
     (case (target-name (ctx-target ctx))

       ((go)
        (^call-prim (^rts-method-use 'f64vectorp) expr))

       (else
        (^instanceof (^type '(array f64)) expr))))))

(define (univ-emit-f64vector-length ctx expr)
  (^array-length (^f64vector-unbox expr)))

(define (univ-emit-f64vector-shrink! ctx expr1 expr2)
  (case (univ-vector-representation ctx 'f64)

    ((class)
     (univ-shrink-by-copying-elems! ctx 'f64vector expr1 expr2))

    (else
     (^array-shrink! (^f64vector-unbox expr1) expr2))))

(define (univ-emit-f64vector-ref ctx expr1 expr2)
  (^array-index (^f64vector-unbox expr1) expr2))

(define (univ-emit-f64vector-set! ctx expr1 expr2 expr3)
  (^assign (^array-index (^f64vector-unbox expr1) expr2) expr3))

(define (univ-emit-structure-box ctx expr)
  (case (univ-structure-representation ctx)

    ((class)
     (^new 'structure expr))

    (else
     (compiler-internal-error
      "univ-emit-structure-box, host representation not implemented"))))

(define (univ-emit-structure-unbox ctx expr)
  (case (univ-structure-representation ctx)

    ((class)
     (^field 'slots (^cast* 'structure expr)))

    (else
     (compiler-internal-error
      "univ-emit-structure-unbox, host representation not implemented"))))

(define (univ-emit-structure? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'structurep) expr))

    (else
     (case (univ-structure-representation ctx)

       ((class)
        (^instanceof (^type 'structure) (^cast*-scmobj expr)))

       (else
        (compiler-internal-error
         "univ-emit-structure?, host representation not implemented"))))))

(define (univ-emit-structure-ref ctx expr1 expr2)
  (^array-index (^structure-unbox expr1) expr2))

(define (univ-emit-structure-set! ctx expr1 expr2 expr3)
  (^assign (^array-index (^structure-unbox expr1) expr2) expr3))


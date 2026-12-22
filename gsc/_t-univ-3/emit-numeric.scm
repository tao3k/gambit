(define (univ-emit-float-mod ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js java)
     (^ expr1 " % " expr2))

    ((php)
     (^ "fmod(" expr1 "," expr2 ")"))

    ((python)
     (^ "math.fmod(" expr1 "," expr2 ")"))

    ((ruby)
     (^ expr1 ".remainder(" expr2 ")"))

    ((go)
     (^ "~~~TODO3:univ-emit-float-mod~~~"))

    (else
     (compiler-internal-error
      "univ-emit-float-fmod, unknown target"))))

(define (univ-emit-float-exp ctx expr)
  (^float-math 'exp expr))

(define (univ-emit-float-expm1 ctx expr)
  (case (target-name (ctx-target ctx))

    ((js python php java)
     (^float-math 'expm1 expr))

    ((go)
     (^ "~~~TODO3:univ-emit-float-expm1~~~"))

    (else
     (^call-prim (^rts-method-use 'expm1) expr))))

(define (univ-emit-float-log ctx expr)
  (^float-math 'log expr))

(define (univ-emit-float-log1p ctx expr)
  (case (target-name (ctx-target ctx))

    ((js python php java)
     (^float-math 'log1p expr))

    ((go)
     (^ "~~~TODO3:univ-emit-float-log1p~~~"))

    (else
     (^call-prim (^rts-method-use 'log1p) expr))))

(define (univ-emit-float-sin ctx expr)
  (^float-math 'sin expr))

(define (univ-emit-float-cos ctx expr)
  (^float-math 'cos expr))

(define (univ-emit-float-tan ctx expr)
  (^float-math 'tan expr))

(define (univ-emit-float-asin ctx expr)
  (^float-math 'asin expr))

(define (univ-emit-float-acos ctx expr)
  (^float-math 'acos expr))

(define (univ-emit-float-atan ctx expr)
  (^float-math 'atan expr))

(define (univ-emit-float-atan2 ctx expr1 expr2)
  (^float-math 'atan2 expr1 expr2))

(define (univ-emit-float-sinh ctx expr)
  (^float-math 'sinh expr))

(define (univ-emit-float-cosh ctx expr)
  (^float-math 'cosh expr))

(define (univ-emit-float-tanh ctx expr)
  (^float-math 'tanh expr))

(define (univ-emit-float-asinh ctx expr)
  (case (target-name (ctx-target ctx))

    ((js python php ruby)
     (^float-math 'asinh expr))

    ((go)
     (^ "~~~TODO3:univ-emit-float-asinh~~~"))

    (else
     (^call-prim (^rts-method-use 'asinh) expr))))

(define (univ-emit-float-acosh ctx expr)
  (case (target-name (ctx-target ctx))

    ((js php)
     (^float-math 'acosh expr))

    ((go)
     (^ "~~~TODO3:univ-emit-float-acosh~~~"))

    (else
     (^call-prim (^rts-method-use 'acosh) expr))))

(define (univ-emit-float-atanh ctx expr)
  (case (target-name (ctx-target ctx))

    ((js php)
     (^float-math 'atanh expr))

    ((go)
     (^ "~~~TODO3:univ-emit-float-atanh~~~"))

    (else
     (^call-prim (^rts-method-use 'atanh) expr))))

(define (univ-emit-float-hypot ctx expr1 expr2)
  (^float-math 'hypot expr1 expr2))

(define (univ-emit-float-expt ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js)
     (^call-prim (^rts-method-use 'pow) expr1 expr2))

    ((python php java)
     (^float-math 'pow expr1 expr2))

    ((ruby)
     (^ expr1 " ** " expr2))

    ((go)
     (^ "~~~TODO3:univ-emit-float-expt~~~"))

    (else
     (compiler-internal-error
      "univ-emit-float-expt, unknown target"))))

(define (univ-emit-float-sqrt ctx expr)
  (^float-math 'sqrt expr))

(define (univ-emit-float-scalbn ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ;; scalbn(x,n) = x * FLT_RADIX^n
    ;; If FLT_RADIX is 2, scalbn is equivalent to ldexp
    ((js)
     (^call-prim (^rts-method-use 'ldexp) expr1 expr2))

    ((python)
     (^call-prim (^member 'math 'ldexp) expr1 expr2))

    ;; TODO : possible loss of precision here
    ((ruby)
     (^parens (^ expr1 " * 2 **" expr2)))

    ((java)
     (^parens (^ expr1 " * Math.pow(2, " expr2 ")")))

    ((php)
     (^parens (^ expr1 " * pow(2, " expr2 ")")))

    ((go)
     (^ "~~~TODO3:univ-emit-float-scalbn~~~"))

    (else
     (compiler-internal-error
      "univ-emit-float-scalbn, unknown target"))))

;; Integer exponent of a floating-point value
(define (univ-emit-float-ilogb ctx expr)
  (case (target-name (ctx-target ctx))

    ((js)
     (^call-prim (^rts-method-use 'ilogb) expr))

    ;; Since FLT_RADIX = 2, ilogb is one less than the exponent returned by frexp
    ((python)
     (^parens (^ "math.frexp(" (^float-abs expr) ")[1] - 1")))

    ;; Most of the time, ilogb(expr) is equivalent to (int) floor(log2(abs(expr)))
    ;; FIXME : doesn't work with maximum double
    ((php)
     (^call-prim 'floor (^call-prim 'log (^float-abs expr) 2)))

    ((ruby)
     (^float-toint (^call-prim (^member 'Math 'log2) (^float-abs expr))))

    ((java)
     (^cast 'int
            (^/ (^call-prim (^member 'Math 'log) (^float-abs expr))
                (^call-prim (^member 'Math 'log) (^float 2.0)))))

    ((go)
     (^ "~~~TODO3:univ-emit-float-ilogb~~~"))

    (else
     (compiler-internal-error
      "univ-emit-float-ilogb, unknown target"))))
#;
(
;; PHP Math functions
abs
acos
acosh
asin
asinh
atan2
atan
atanh
base_ convert
bindec
ceil
cos
cosh
decbin
dechex
decoct
deg2rad
exp
expm1
floor
fmod
getrandmax
hexdec
hypot
is_finite
is_infinite
is_nan
lcg_value
log10
log1p
log
max
min
mt_ getrandmax
mt_ rand
mt_ srand
octdec
pi
pow
rad2deg
rand
round
sin
sinh
sqrt
srand
tan
tanh
)

(define (univ-emit-float-integer? ctx expr)
  (^&& (^not (^parens (^float-infinite? expr)))
       (^= expr (^float-floor expr))))

(define (univ-emit-float-finite? ctx expr)
  (case (target-name (ctx-target ctx))

    ((php)
     (^call-prim "is_finite" expr))

    ((ruby)
     (^call-prim (^member expr 'finite?)))

    (else
     ;;TODO: move constants elsewhere
     (^&& (^>= expr (^float -1.7976931348623157e308))
          (^<= expr (^float 1.7976931348623157e308))))))

(define (univ-emit-float-infinite? ctx expr)
  (case (target-name (ctx-target ctx))

    ((php)
     (^call-prim "is_infinite" expr))

    (else
     ;;TODO: move constants elsewhere
     (^or (^< expr (^float -1.7976931348623157e308))
          (^> expr (^float 1.7976931348623157e308))))))

(define (univ-emit-float-nan? ctx expr)
  (case (target-name (ctx-target ctx))

    ((php)
     (^call-prim "is_nan" expr))

    ((ruby)
     (^call-prim (^member expr 'nan?)))

    (else
     (^!= expr expr))))

(define (univ-emit-float-copysign ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((java)
     (^float-math 'copySign expr1 expr2))

    (else
     (^float-math 'copysign expr1 expr2))))

(define (univ-float-has-negative-sign? ctx expr)
  (^parens
   (^or (^parens (^< expr
                     (^float targ-inexact-+0)))
        (^parens (^< (^/ (^float targ-inexact-+1)
                         expr)
                     (^float targ-inexact-+0))))))

(define (univ-floats-have-same-sign? ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((python java)
     (^= (^float-copysign
          (^float targ-inexact-+1)
          expr1)
         (^float-copysign
          (^float targ-inexact-+1)
          expr2)))

     ((ruby)
      ;; 0.0.angle => 0.0, -0.0.angle => 3.1415...
      (^= (^call-prim (^member expr1 'angle))
          (^call-prim (^member expr2 'angle))))

     (else
      (^= (univ-float-has-negative-sign? ctx expr1)
          (univ-float-has-negative-sign? ctx expr2)))))

(define (univ-emit-float-eqv? ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js)
     (^call-prim (^member "Object" 'is) expr1 expr2))

    ((php)
     (^eq? (^call-prim "strval" expr1)
           (^call-prim "strval" expr2)))

    (else
     (^parens
      (^if-expr 'f64
                (^= expr1 expr2)
                (univ-floats-have-same-sign? ctx expr1 expr2)
                (^and (^float-nan? expr1)
                      (^float-nan? expr2)))))))

(define (univ-emit-flonum-box ctx expr)
  (if (univ-compactness>=? ctx 9)

      (univ-box
       (^call-prim (^rts-method-use 'flonumbox) expr)
       expr)

      (univ-emit-flonum-box-inline ctx expr)))

(define (univ-emit-flonum-box-inline ctx expr)
  (case (univ-flonum-representation ctx)

    ((class)
     (univ-box
      (^new 'flonum expr)
      expr))

    (else
     expr)))

(define (univ-emit-flonum-unbox ctx expr)
  (or (univ-unbox expr)
      (case (univ-flonum-representation ctx)

        ((class)
         (^field 'val (^cast* 'flonum expr)))

        (else
         (^downcast* 'float expr)))))

(define (univ-emit-flonum? ctx expr)
  (if (univ-compactness>=? ctx 9)
      (^call-prim (^rts-method-use 'flonump) expr)
      (univ-emit-flonum?-inline ctx expr)))

(define (univ-emit-flonum?-inline ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'flonump) expr))

    (else
     (case (univ-flonum-representation ctx)

       ((class)
        (^instanceof (^type 'flonum) (^cast*-scmobj expr)))

       (else
        (^float? expr))))))

(define (univ-emit-cpxnum-make ctx expr1 expr2)
  (^new 'cpxnum expr1 expr2))

(define (univ-emit-cpxnum? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'cpxnump) expr))

    (else
     (^instanceof (^type 'cpxnum) (^cast*-scmobj expr)))))

(define (univ-emit-ratnum-make ctx expr1 expr2)
  (^new 'ratnum expr1 expr2))

(define (univ-emit-ratnum? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'ratnump) expr))

    (else
     (^instanceof (^type 'ratnum) (^cast*-scmobj expr)))))

(define (univ-emit-bignum ctx expr1)
  (^new 'bignum expr1))

(define (univ-emit-bignum? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'bignump) expr))

    (else
     (^instanceof (^type 'bignum) (^cast*-scmobj expr)))))

(define (univ-emit-bignum-digits ctx val)
  (^field 'digits (^cast* 'bignum val)))

(define (univ-emit-u32-box ctx n)
  (^call-prim (^rts-method-use 'u32_box) n))

(define (univ-emit-u32-unbox ctx n)
  (^call-prim (^rts-method-use 'u32_unbox) n))

(define (univ-emit-s32-box ctx n)
  (^call-prim (^rts-method-use 's32_box) n))

(define (univ-emit-s32-unbox ctx n)
  (^call-prim (^rts-method-use 's32_unbox) n))

(define (univ-emit-u64-box ctx n)
  n)

(define (univ-emit-u64-unbox ctx n)
  n)

(define (univ-emit-s64-box ctx n)
  n)

(define (univ-emit-s64-unbox ctx n)
  n)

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


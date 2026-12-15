(define (univ-emit-float ctx val)
  ;; TODO: generate correct syntax
  (univ-constant
   (cond
    ((not (finite? val))

     (cond ((nan? val)
            (case (target-name (ctx-target ctx))
              ((js)     "Number.NaN")
              ((java)   "Double.NaN")
              ((php)    "NAN")
              ((python) "float('nan')")
              ((ruby)   "Float::NAN")
              ((go)     "math.NaN")
              (else
               (compiler-internal-error
                "univ-emit-float, unknown target"))))

           ((positive? val)
            (case (target-name (ctx-target ctx))
              ((js)     "Number.POSITIVE_INFINITY")
              ((java)   "Double.POSITIVE_INFINITY")
              ((php)    "INF")
              ((python) "float('inf')")
              ((ruby)   "Float::INFINITY")
              ((go)     "math.Inf(+1)")
              (else
               (compiler-internal-error
                "univ-emit-float, unknown target"))))

           (else
            (case (target-name (ctx-target ctx))
              ((js)     "Number.NEGATIVE_INFINITY")
              ((java)   "Double.NEGATIVE_INFINITY")
              ((php)    "(-INF)")
              ((python) "(-float('inf'))")
              ((ruby)   "(-Float::INFINITY)")
              ((go)     "math.Inf(-1)")
              (else
               (compiler-internal-error
                "univ-emit-float, unknown target"))))))

    ((eqv? val -0.0)
     (case (target-name (ctx-target ctx))
       ((php) "(0.0*-1)") ;; in PHP -0.0 doesn't give negative zero
       ((go)  "math.Copysign(0,-1)")
       (else  "-0.0")))

    (else
     (let ((str (number->string (abs val))))
       (string-append
        (if (negative? val) "-" "")
        (if (char=? (string-ref str 0) #\.) "0" "") ;; .17 => 0.17
        str
        (if (char=? (string-ref str (- (string-length str) 1)) #\.) "0" ""))))))) ;; 22. => 22.0

(define (univ-emit-float-fromint ctx expr)
  (case (target-name (ctx-target ctx))

    ((js)
     expr)

    ((php)
     (^ "(float)(" expr ")"))

    ((python)
     (^ "float(" expr ")"))

    ((ruby)
     (^ expr ".to_f"))

    ((java)
     (^cast* 'f64 expr))

    ((go)
     (^ "~~~TODO3:univ-emit-float-fromint~~~"))

    (else
     (compiler-internal-error
      "univ-emit-float-fromint, unknown target"))))

(define (univ-emit-float-toint ctx expr)
  (case (target-name (ctx-target ctx))

    ((js)
     (^float-truncate expr))

    ((php)
     (^ "(int)(" expr ")"))

    ((python)
     (^ "int(" expr ")"))

    ((ruby)
     (^ expr ".to_i"))

    ((java)
     (^cast* 'int expr))

    ((go)
     (^ "~~~TODO3:univ-emit-float-toint~~~"))

    (else
     (compiler-internal-error
      "univ-emit-float-toint, unknown target"))))

(define (univ-emit-float-math ctx fn . params)
  (univ-emit-call-prim-aux
   ctx
   (case (target-name (ctx-target ctx))

     ((js ruby java)
      (^member 'Math fn))

     ((python)
      (^member 'math fn))

     ((php)
      fn)

     ((go)
      (^ "~~~TODO3:univ-emit-float-math~~~"))

     (else
      (compiler-internal-error
       "univ-emit-float-math, unknown target")))
   params))

(define (univ-emit-float-abs ctx expr)
  (case (target-name (ctx-target ctx))

    ((js java php)
     (^float-math 'abs expr))

    ((python)
     (^float-math 'fabs expr))

    ((ruby)
     (^call-prim (^member expr 'abs)))

    ((go)
     (^ "~~~TODO3:univ-emit-float-abs~~~"))

    (else
     (compiler-internal-error
      "univ-emit-float-abs, unknown target"))))

(define (univ-emit-float-floor ctx expr)
  (case (target-name (ctx-target ctx))

    ((js java php)
     (^float-math 'floor expr))

    ((python)
     (^parens
      (univ-ident-when-special-float
       ctx
       expr
       (^float-math 'floor expr))))

    ((ruby)
     (^parens
      (univ-ident-when-special-float
       ctx
       expr
       (^float-fromint (^call-prim (^member expr 'floor))))))

    ((go)
     (^ "~~~TODO3:univ-emit-float-floor~~~"))

    (else
     (compiler-internal-error
      "univ-emit-float-floor, unknown target"))))

(define (univ-emit-float-ceiling ctx expr)
  (case (target-name (ctx-target ctx))

    ((js java php)
     (^float-math 'ceil expr))

    ((python)
     (^if-expr 'f64
               (^and (^float-finite? expr)
                     (^!= expr (^float targ-inexact-+0)))
               (^float-math 'ceil expr)
               expr))

    ((ruby)
     (^if-expr 'f64
               (^and (^float-finite? expr)
                     (^!= expr (^float targ-inexact-+0)))
               (^float-fromint (^call-prim (^member expr 'ceil)))
               expr))

    ((go)
     (^ "~~~TODO3:univ-emit-float-ceiling~~~"))

    (else
     (compiler-internal-error
      "univ-emit-float-ceiling, unknown target"))))

(define (univ-ident-when-special-float ctx expr1 expr2)
  (^if-expr 'f64
            (^and (^float-finite? expr1)
                  (^!= expr1 (^float targ-inexact-+0)))
            expr2
            expr1))

(define (univ-emit-float-truncate ctx expr)
  (case (target-name (ctx-target ctx))

    ((js)
     (univ-ident-when-special-float
      ctx
      expr
      (^parens
       (^+ (^float-math 'trunc expr)
           (^float targ-inexact-+0))))) ;; avoid negative zero

    ((php java python)
     (univ-ident-when-special-float
      ctx
      expr
      (^parens
       (^if-expr 'f64
                 (^< expr (^float targ-inexact-+0))
                 (^float-math 'ceil expr)
                 (^float-math 'floor expr)))))

    ((ruby)
     (univ-ident-when-special-float
      ctx
      expr
      (^float-fromint (^call-prim (^member expr 'truncate)))))

    ((go)
     (^ "~~~TODO3:univ-emit-float-truncate~~~"))

    (else
     (compiler-internal-error
      "univ-emit-float-truncate, unknown target"))))

(define (univ-emit-float-round-half-up ctx expr)
  (case (target-name (ctx-target ctx))

    ((js java)
     (^float-math 'round expr))

    ((go)
     (^ "~~~TODO3:univ-emit-float-round-half-up~~~"))

    (else
     (compiler-internal-error
      "univ-emit-float-round-half-up, unknown target"))))

(define (univ-emit-float-round-half-towards-0 ctx expr)
  (case (target-name (ctx-target ctx))

    ((php python)
     ;; python v2 rounds towards 0
     (^call-prim 'round expr))

    ((ruby)
     (^call-prim (^member expr 'round)))

    ((go)
     (^ "~~~TODO3:univ-emit-float-round-half-towards-0~~~"))

    (else
     (compiler-internal-error
      "univ-emit-float-round-half-towards-0, unknown target"))))

(define (univ-emit-float-round-half-to-even ctx expr)

  (define (use-round-half-up)
    (^- (^float-round-half-up expr)
        (^parens
         (^if-expr 'f64
                   (^&& (^!= (^float-mod expr (^float targ-inexact-+2))
                             (^float targ-inexact-+1/2))
                        (^!= (^float-mod expr (^float targ-inexact-+2))
                             (^float -1.5))) ;;;;;;;;;;;;;;;;
                   (^float targ-inexact-+0)
                   (^float targ-inexact-+1)))))

  (define (use-round-half-towards-0)
    (^+ (^float-round-half-towards-0 expr)
        (^- (^parens
             (^if-expr 'f64
                       (^= (^float-mod expr (^float targ-inexact-+2))
                           (^float (- targ-inexact-+1/2))) ;;;;;;;;;;;;;;;;;
                       (^float targ-inexact-+1)
                       (^float targ-inexact-+0)))
            (^parens
             (^if-expr 'f64
                       (^= (^float-mod expr (^float targ-inexact-+2))
                           (^float targ-inexact-+1/2))
                       (^float targ-inexact-+1)
                       (^float targ-inexact-+0))))))

  (case (target-name (ctx-target ctx))

    ((js)
     (use-round-half-up))

    ((java)
     (univ-ident-when-special-float
      ctx
      expr
      (use-round-half-up)))

    ((php ruby)
     (univ-ident-when-special-float
      ctx
      expr
      (use-round-half-towards-0)))

    ((python)
     (univ-ident-when-special-float
      ctx
      expr
      (if (univ-python-pre3? ctx)
          (use-round-half-towards-0)
          (^call-prim 'round expr))))

    ((go)
     (^ "~~~TODO3:use-round-half-towards-0~~~"))

    (else
     (compiler-internal-error
      "univ-emit-float-round-half-to-even, unknown target"))))

#|
JS:
for (var i=-8; i<=8; i++) print(i*0.5," ",(i*0.5)%2," ",Math.round(i*0.5));
-4    0   -4
-3.5 -1.5 -3 -1
-3   -1   -3
-2.5 -0.5 -2
-2    0   -2
-1.5 -1.5 -1 -1
-1   -1   -1
-0.5 -0.5  0
0     0    0
0.5   0.5  1 -1
1     1    1
1.5   1.5  2
2     0    2
2.5   0.5  3 -1
3     1    3
3.5   1.5  4
4     0    4

PHP:
i*0.5, fmod(i*0.5,2), round(i*0.5)
-4    0   -4
-3.5 -1.5 -4
-3   -1   -3
-2.5 -0.5 -3 +1
-2    0   -2
-1.5 -1.5 -2
-1   -1   -1
-0.5 -0.5 -1 +1
0     0    0
0.5   0.5  1 -1
1     1    1
1.5   1.5  2
2     0    2
2.5   0.5  3 -1
3     1    3
3.5   1.5  4
4     0    4

Python:
for i in range(-8,8):
  print '%f %f %f' % ((i*0.5),math.fmod(i*0.5,2),round(i*0.5))
-4    0   -4
-3.5 -1.5 -4
-3   -1   -3
-2.5 -0.5 -3 +1
-2    0   -2
-1.5 -1.5 -2
-1   -1   -1
-0.5 -0.5 -1 +1
0     0    0
0.5   0.5  1 -1
1     1    1
1.5   1.5  2
2     0    2
2.5   0.5  3 -1
3     1    3
3.5   1.5  4
4     0    4

Ruby:
(-8..8).each {|i| puts (i*0.5),(i*0.5).remainder(2),(i*0.5).round}
-4.0 -0.0 -4
-3.5 -1.5 -4
-3.0 -1.0 -3
-2.5 -0.5 -3 +1
-2.0 -0.0 -2
-1.5 -1.5 -2
-1.0 -1.0 -1
-0.5 -0.5 -1 +1
 0.0  0.0  0
 0.5  0.5  1 -1
 1.0  1.0  1
 1.5  1.5  2
 2.0  0.0  2
 2.5  0.5  3 -1
 3.0  1.0  3
 3.5  1.5  4
 4.0  0.0  4
|#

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

    ((js python php java)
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
     (^&& (^>= expr (^float -1.7976931348623151e308))
          (^<= expr (^float 1.7976931348623151e308))))))

(define (univ-emit-float-infinite? ctx expr)
  (case (target-name (ctx-target ctx))

    ((php)
     (^call-prim "is_infinite" expr))

    (else
     ;;TODO: move constants elsewhere
     (^or (^< expr (^float -1.7976931348623151e308))
          (^> expr (^float 1.7976931348623151e308))))))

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


(define (univ-emit-dict-key-exists? ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js php python ruby)
     (^prop-index-exists? expr1 expr2))

    ((java)
     (^call-prim
      (^member expr1 'containsKey)
      expr2))

    ((go)
     (^ "~~~TODO3:univ-emit-dict-key-exists?~~~"))

    (else
     (compiler-internal-error
      "univ-emit-dict-key-exists?, unknown target"))))

(define (univ-emit-dict-get ctx type expr1 expr2 expr3)
  (case (target-name (ctx-target ctx))

    ((js php python ruby go)
     (^prop-index type expr1 expr2 expr3))

    ((java)
     (if (and expr3
              (not (equal? expr3 (^null))))
         (if (univ-java-pre7? ctx)
             (^if-expr type
                       (^dict-key-exists? expr1 expr2)
                       (^dict-get type expr1 expr2)
                       expr3)
             (^call-prim (^member expr1 'getOrDefault) expr2 expr3))
         (^call-prim (^member expr1 'get) expr2)))

    (else
     (compiler-internal-error
      "univ-emit-dict-get, unknown target"))))

(define (univ-emit-dict-get-or-null ctx type expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((go)
     (^prop-index-or-null type expr1 expr2))

    (else
     (^prop-index type expr1 expr2 (^null)))))

(define (univ-emit-dict-set ctx type expr1 expr2 expr3)
  (case (target-name (ctx-target ctx))

    ((js php python ruby go)
     (^assign (^prop-index type expr1 expr2) expr3))

    ((java)
     (^expr-statement (^call-prim (^member expr1 'put) expr2 expr3)))

    (else
     (compiler-internal-error
      "univ-emit-dict-set, unknown target"))))

(define (univ-emit-dict-delete ctx expr1 expr2)
  (^expr-statement
   (case (target-name (ctx-target ctx))
     ((js)
      (^ "delete " (^prop-index 'scmobj expr1 expr2)))

     ((python)
      (^ "del " (^prop-index 'scmobj expr1 expr2)))

     ((ruby)
      (^call-member expr1 'delete expr2))

     ((php)
      (^call-prim 'unset (^prop-index 'scmobj expr1 expr2)))

     ((java)
      (^call-member expr1 'remove expr2))

     ((go)
      (^ "~~~TODO3:univ-emit-dict-delete~~~"))

     (else
      (compiler-internal-error
       "univ-emit-dict-delete, unknown target")))))

(define (univ-emit-dict-length ctx expr)
  (case (target-name (ctx-target ctx))

    ((js)
     (^array-length (^call-prim (^member 'Object 'keys) expr)))

    ((python ruby php)
     (^array-length expr))

    ((java)
     (^call-member expr 'size))

    ((go)
     (^ "~~~TODO3:univ-emit-dict-length~~~"))

    (else
     (compiler-internal-error
      "univ-emit-dict-length, unknown target"))))

(define (univ-emit-member ctx expr name)
  (case (target-name (ctx-target ctx))

    ((js python)
     ;; After a number, "." would be read as a part of the number.
     (^ (if (and (univ-box? expr) (number? (cadr expr)))
            (^parens expr)
            expr)
        "."
        name))

    ((php)
     (^ expr "->" name))

    ((ruby)
     (cond ((eq? expr (^this)) ;; optimize access to "self"
            (^ "@" name))
           ((eq? expr 'self-class) ;; for univ-emit-class-declaration
            (^ "@@" name))
           (else
            (^ expr "." name))))

    ((java)
     (cond ((eq? expr (^this)) ;; optimize access to "this"
            name)
           (else
            (^ expr "." name))))

    ((go)
     (^ expr "." name))

    (else
     (compiler-internal-error
      "univ-emit-member, unknown target"))))

(define (univ-emit-field ctx name expr)
  (^member expr (^public (univ-field-rename ctx name))))

(define (univ-emit-public ctx name)
  (case (target-name (ctx-target ctx))
    ((go)
     (^ "G_" name)) ;; exported names must start with a capital letter
    (else
     name)))

(define (univ-with-ctrlpt-attribs ctx assign? ctrlpt thunk)
  (case (univ-procedure-representation ctx)

    ((class)
     (thunk))

    ((struct)
     (thunk))

    (else
     (case (target-name (ctx-target ctx))

       ((js python ruby)
        (thunk))

       ((php)
        (let ((attribs-var
               (^ ctrlpt "_attribs"))
              (attribs-array
               (^ "new ReflectionFunction(" ctrlpt ")")))
          (^ (if assign?
                 (^assign attribs-var attribs-array)
                 (^var-declaration 'object attribs-var attribs-array))
             (^assign attribs-var (^ attribs-var "->getStaticVariables()"))
             (thunk))))

       (else
        (compiler-internal-error
         "univ-with-ctrlpt-attribs, unknown target"))))))

(define (univ-get-ctrlpt-attrib ctx ctrlpt attrib)
  (case (univ-procedure-representation ctx)

    ((class struct)
     (^field attrib ctrlpt))

    (else
     (case (target-name (ctx-target ctx))

       ((js python ruby)
        (^field attrib ctrlpt))

       ((php)
        (let ((attribs-var (^ ctrlpt "_attribs")))
          (^prop-index 'scmobj attribs-var (^str attrib))))

       (else
        (compiler-internal-error
         "univ-get-ctrlpt-attrib, unknown target"))))))

(define (univ-set-ctrlpt-attrib ctx ctrlpt attrib val)
  (case (univ-procedure-representation ctx)

    ((class)
     (^assign (^field attrib ctrlpt) val))

    ((struct)
     (^assign (^field attrib (cdr ctrlpt)) val))

    (else
     (case (target-name (ctx-target ctx))

       ((js python ruby)
        (^assign (^field attrib ctrlpt) val))

       ((php)
        (let ((attribs-var (^ ctrlpt "_attribs")))
          (^assign (^prop-index 'scmobj attribs-var (^str attrib)) val)))

       (else
        (compiler-internal-error
         "univ-set-ctrlpt-attrib, unknown target"))))))

(define (univ-call-with-ctrlpt-attrib ctx expr type-name attrib return)
  (let ((ctrlpt (^local-var (univ-gensym ctx 'ctrlpt))))
    (^ (^var-declaration
        type-name
        ctrlpt
        (^cast* type-name expr))
       (univ-with-ctrlpt-attribs
        ctx
        #f
        ctrlpt
        (lambda ()
          (return
           (univ-get-ctrlpt-attrib ctx ctrlpt attrib)))))))

(define (univ-emit-pair? ctx expr)
  (if (univ-compactness>=? ctx 9)
      (^call-prim (^rts-method-use 'pairp) expr)
      (univ-emit-pair?-inline ctx expr)))

(define (univ-emit-pair?-inline ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'pairp) expr))

    (else
     (^instanceof (^type 'pair) (^cast*-scmobj expr)))))

(define (univ-emit-cons ctx expr1 expr2)
  (if (univ-compactness>=? ctx 9)
      (^call-prim (^rts-method-use 'cons) expr1 expr2)
      (univ-emit-cons-inline ctx expr1 expr2)))

(define (univ-emit-cons-inline ctx expr1 expr2)
  (^new 'pair expr1 expr2))

(define (univ-emit-getcar ctx expr)
  (^field 'car (^cast* 'pair expr)))

(define (univ-emit-getcdr ctx expr)
  (^field 'cdr (^cast* 'pair expr)))

(define (univ-emit-setcar ctx expr1 expr2)
  (^assign (^field 'car (^cast* 'pair expr1)) expr2))

(define (univ-emit-setcdr ctx expr1 expr2)
  (^assign (^field 'cdr (^cast* 'pair expr1)) expr2))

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


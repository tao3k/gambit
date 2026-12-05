(define (univ-emit-expr-statement ctx expr)
  (case (target-name (ctx-target ctx))

    ((js php java)
     (^ expr ";\n"))

    ((python ruby go)
     (^ expr "\n"))

    (else
     (compiler-internal-error
      "univ-emit-expr-statement, unknown target"))))

(define (univ-emit-if ctx test true #!optional (false #f))
  (case (target-name (ctx-target ctx))

    ((js php java)
     (^ "if (" test ") {\n"
        (^indent true)
        (if false
            (^ "} else {\n"
               (^indent false))
            (^))
        "}\n"))

    ((python)
     (^ "if " test ":\n"
        (^indent true)
        (if false
            (^ "else:\n"
                  (^indent false))
            (^))))

    ((ruby)
     (^ "if " test "\n"
        (^indent true)
        (if false
            (^ "else\n"
               (^indent false))
            (^))
        "end\n"))

    ((go)
     (^ "if " test " {\n"
        (^indent true)
        (if false
            (^ "} else {\n"
               (^indent false))
            (^))
        "}\n"))

    (else
     (compiler-internal-error
      "univ-emit-if, unknown target"))))

(define (univ-emit-if-expr ctx type expr1 expr2 expr3)
  (case (target-name (ctx-target ctx))

    ((js ruby java)
     (^ expr1 " ? " expr2 " : " expr3))

    ((php)
     (^parens (^ expr1 " ? " expr2 " : " expr3)))

    ((python)
     (^ expr2 " if " expr1 " else " expr3))

    ((go)
     (^apply (univ-emit-fn-decl
              ctx
              #f
              type
              '()
              (^if expr1
                   (^return expr2)
                   (^return expr3)))
             '()))

    (else
     (compiler-internal-error
      "univ-emit-if-expr, unknown target"))))

(define (univ-emit-if-instanceof ctx class expr true false)
  (case (target-name (ctx-target ctx))

    ((go)
     (^ "switch " expr ".(type) {\n"
        "case " class ":\n"
        (^indent true)
        (if false
            (^ "default:\n"
               (^indent false)
               "}\n")
            "}\n")))

    (else
     (^if (^instanceof class expr) true false))))

(define (univ-emit-while ctx test body)
  (case (target-name (ctx-target ctx))

    ((js php java)
     (^ "while (" test ") {\n"
        (^indent body)
        "}\n"))

    ((python)
     (^ "while " test ":\n"
        (^indent body)))

    ((ruby)
     (^ "while " test "\n"
        (^indent body)
        "end\n"))

    ((go)
     (^ "for " test " {\n"
        (^indent body)
        "}\n"))

    (else
     (compiler-internal-error
      "univ-emit-while, unknown target"))))

(define (univ-emit-try-catch ctx body var catch-body)
  (case (target-name (ctx-target ctx))

    ((js)
     (^ "try {\n"
        (^indent body)
        "} catch (" var ") {\n"
        (^indent catch-body)
        "}\n"))

    ((python)
     (^ "try:\n"
        (^indent body)
        "except Exception as " var ":\n"
        (^indent catch-body)))

    ;; TODO: implement for other languages... for now just assume no
    ;; exception is raised so just execute the body
    (else
     body)))

(define (univ-emit-eq? ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js php)
     (^ expr1 " === " expr2))

    ((python)
     (^ expr1 " is " expr2))

    ((ruby)
     (^ expr1 ".equal?(" expr2 ")"))

    ((java go)
     (^ expr1 " == " expr2))

    (else
     (compiler-internal-error
      "univ-emit-eq?, unknown target"))))

(define (univ-emit-+ ctx expr1 #!optional (expr2 #f))
  (case (target-name (ctx-target ctx))

    ((js php python ruby java go)
     (if expr2
         (^ expr1 " + " expr2)
         (^ "+ " expr1)))

    (else
     (compiler-internal-error
      "univ-emit-+, unknown target"))))

(define (univ-emit-- ctx expr1 #!optional (expr2 #f))
  (case (target-name (ctx-target ctx))

    ((js php python ruby java go)
     (if expr2
         (^ expr1 " - " expr2)
         (^ "- " expr1)))

    (else
     (compiler-internal-error
      "univ-emit--, unknown target"))))

(define (univ-emit-* ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js php python ruby java go)
     (^ expr1 " * " expr2))

    (else
     (compiler-internal-error
      "univ-emit-*, unknown target"))))

(define (univ-emit-/ ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js php python ruby java go)
     (^ expr1 " / " expr2))

    (else
     (compiler-internal-error
      "univ-emit-/, unknown target"))))

(define (univ-wrap ctx expr)
  (case (target-name (ctx-target ctx))

    ((js java)
     (^>> (^<< (^parens expr)
               (^int univ-tag-bits))
          (^int univ-tag-bits)))

    ((python)
     (^>> (^member (^call-prim
                    "ctypes.c_int32"
                    (^<< (^parens expr)
                         (^int univ-tag-bits)))
                   'value)
          (^int univ-tag-bits)))

    ((ruby php)
     (^- (^parens (^bitand (^parens (^+ (^parens expr)
                                        (^int univ-fixnum-max+1)))
                           (^int univ-fixnum-max*2+1)))
         (^int univ-fixnum-max+1)))

    ((go)
     (^ "~~~TODO1:univ-wrap~~~"))

    (else
     (compiler-internal-error
      "univ-wrap, unknown target"))))

(define (univ-wrap+ ctx expr1 expr2)
  (univ-wrap ctx (^+ expr1 expr2)))

(define (univ-wrap- ctx expr1 #!optional (expr2 #f))
  (univ-wrap ctx (if expr2
                     (^- expr1 expr2)
                     (^- expr1))))

(define (univ-wrap* ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js)
     (univ-wrap ctx
                (^+ (^* (^parens (^bitand expr1 #xffff))
                        expr2)
                    (^* (^parens (^bitand expr1 #xffff0000))
                        (^parens (^bitand expr2 #xffff))))))

    ((php python ruby java)
     (univ-wrap ctx (^* expr1 expr2)))

    ((go)
     (^ "~~~TODO1:univ-wrap*~~~"))

    (else
     (compiler-internal-error
      "univ-wrap*, unknown target"))))

(define (univ-wrap/ ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

   ((python php ruby)
    ;; The default behavior is to round down, but it should round toward 0
    (univ-wrap ctx (^float-toint (^parens (^/ expr1 (^float-fromint expr2))))))

   ((go)
    (^ "~~~TODO1:univ-wrap/~~~"))

   (else (univ-wrap ctx (^/ expr1 expr2)))))

(define (univ-emit-<< ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js php python ruby java go)
     (^ expr1 " << " expr2))

    (else
     (compiler-internal-error
      "univ-emit-<<, unknown target"))))

(define (univ-emit->> ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js php python ruby java go)
     (^ expr1 " >> " expr2))

    (else
     (compiler-internal-error
      "univ-emit->>, unknown target"))))

(define (univ-emit->>> ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js java)
     (^ expr1 " >>> " expr2))

    ((python ruby php)
     ;; These targets don't need >>>, but just in case...
     (^bitand
      (^>> expr1
           expr2)
      (^- (^parens
           (^<< (^int 1)
                (^- (^int univ-word-bits) expr2)))
          (^int 1))))

    ((go)
     (^ "~~~TODO1:univ-emit->>>~~~"))

    (else
     (compiler-internal-error
      "univ-emit->>>, unknown target"))))

(define (univ-emit-bitnot ctx expr)
  (case (target-name (ctx-target ctx))

    ((js php python ruby java)
     (^ "~ " expr))

    ((go)
     (^ "^ " expr))

    (else
     (compiler-internal-error
      "univ-emit-bitnot, unknown target"))))

(define (univ-emit-bitand ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js php python ruby java go)
     (^ expr1 " & " expr2))

    (else
     (compiler-internal-error
      "univ-emit-bitand, unknown target"))))

(define (univ-emit-bitior ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js php python ruby java go)
     (^ expr1 " | " expr2))

    (else
     (compiler-internal-error
      "univ-emit-bitior, unknown target"))))

(define (univ-emit-bitxor ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js php python ruby java go)
     (^ expr1 " ^ " expr2))

    (else
     (compiler-internal-error
      "univ-emit-bitxor, unknown target"))))

(define (univ-emit-= ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js)
     (^ expr1 " === " expr2))

    ((python ruby php java go)
     (^ expr1 " == " expr2))

    (else
     (compiler-internal-error
      "univ-emit-=, unknown target"))))

(define (univ-emit-!= ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js)
     (^ expr1 " !== " expr2))

    ((python ruby php java go)
     (^ expr1 " != " expr2))

    (else
     (compiler-internal-error
      "univ-emit-!=, unknown target"))))

(define (univ-emit-< ctx expr1 expr2)
  (univ-emit-comparison ctx " < " expr1 expr2))

(define (univ-emit-<= ctx expr1 expr2)
  (univ-emit-comparison ctx " <= " expr1 expr2))

(define (univ-emit-> ctx expr1 expr2)
  (univ-emit-comparison ctx " > " expr1 expr2))

(define (univ-emit->= ctx expr1 expr2)
  (univ-emit-comparison ctx " >= " expr1 expr2))

(define (univ-emit-comparison ctx comp expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js python ruby php java go)
     (^ expr1 comp expr2))

    (else
     (compiler-internal-error
      "univ-emit-comparison, unknown target"))))

(define (univ-emit-not ctx expr)
  (case (target-name (ctx-target ctx))

    ((js php ruby java go)
     (^ "!" expr))

    ((python)
     (^ "not " expr))

    (else
     (compiler-internal-error
      "univ-emit-not, unknown target"))))

(define (univ-emit-&& ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js ruby php java go)
     (^ expr1 " && " expr2))

    ((python)
     (^ expr1 " and " expr2))

    (else
     (compiler-internal-error
      "univ-emit-&&, unknown target"))))

(define (univ-emit-and ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js ruby java go)
     (^ expr1 " && " expr2))

    ((python)
     (^ expr1 " and " expr2))

    ((php)
     (^ expr1 " ? " expr2 " : false"))

    (else
     (compiler-internal-error
      "univ-emit-and, unknown target"))))

(define (univ-emit-or ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js ruby php java go)
     (^ expr1 " || " expr2)) ;; TODO: PHP || operator always yields a boolean

    ((python)
     (^ expr1 " or " expr2))

    (else
     (compiler-internal-error
      "univ-emit-or, unknown target"))))

(define (univ-emit-concat ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js python ruby java go)
     (^ expr1 " + " expr2))

    ((php)
     (^ expr1 " . " expr2))

    (else
     (compiler-internal-error
      "univ-emit-concat, unknown target"))))

(define (univ-emit-tostr ctx expr)
  (case (target-name (ctx-target ctx))

    ((js java)
     (^ expr ".toString()"))

    ((python)
     (^ "str(" expr ")"))

    ((php)
     (^ "(string)" expr))

    ((ruby)
     (^ expr ".to_s"))

    ((go)
     (univ-add-module-import ctx "fmt")
     (^call-prim (^member 'fmt 'Sprintf) (^str "%v") expr))

    (else
     (compiler-internal-error
      "univ-emit-tostr, unknown target"))))

(define (univ-emit-conv* ctx type-name expr)
  (case (target-name (ctx-target ctx))
    ((go)
     (^ (^type type-name) (^parens expr)))
    (else
     (^cast* type-name expr))))

(define (univ-emit-cast ctx type expr)
  (case (target-name (ctx-target ctx))
    ((java)
     (^parens (^ (^parens type) (^parens expr))))
    ((go)
     (^member expr (^parens type)))
    (else
     expr)))

(define (univ-emit-cast* ctx type-name expr)
  (case (target-name (ctx-target ctx))
    ((java go)
     (^cast (^type type-name) expr))
    (else
     expr)))

(define (univ-emit-cast*-scmobj ctx expr)
  (^cast* 'scmobj expr))

(define (univ-emit-cast*-jumpable ctx expr)
  (^cast* 'jumpable expr))

(define (univ-emit-upcast* ctx from-type-name to-type-name expr)
  (case (target-name (ctx-target ctx))
    ((go)
     ;; expr must be a pointer to a struct inheriting the type
     (if (eq? from-type-name to-type-name)
         expr
         (^ "&" (^member (if (and (pair? expr) (equal? (car expr) "&"))
                             (cdr expr)
                             (^parens expr))
                         (univ-rts-type-alias ctx to-type-name)))))
    (else
     (^cast* to-type-name expr))))

(define (univ-emit-downcast* ctx type-name expr)
  (case (target-name (ctx-target ctx))
    ((go)
     ;; expr must be an interface type
     (^member expr (^parens (^type type-name))))
    (else
     (^cast* type-name expr))))

(define (univ-emit-downupcast* ctx down-type-name up-type-name expr)
  (^upcast* down-type-name up-type-name (^downcast* down-type-name  expr)))

(define (univ-emit-seq ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js java)
     (^parens (^ expr1 " , " expr2)))

    ((ruby)
     (^parens (^ expr1 " ; " expr2)))

    ((go)
     (^ "~~~TODO1:univ-emit-seq~~~"))

    (else
     (compiler-internal-error
      "univ-emit-seq, unknown target"))))

(define (univ-emit-parens ctx expr)
  (case (target-name (ctx-target ctx))

    ((js ruby php python java go)
     (^ "(" expr ")"))

    (else
     (compiler-internal-error
      "univ-emit-parens, unknown target"))))

(define (univ-emit-parens-php ctx expr)
  (if (eq? (target-name (ctx-target ctx)) 'php)
      (^parens expr)
      expr))

(define (univ-emit-local-var ctx name)
  (case (target-name (ctx-target ctx))

    ((js python ruby java go)
     name)

    ((php)
     (^ "$" name))

    (else
     (compiler-internal-error
      "univ-emit-local-var, unknown target"))))

(define (univ-emit-global-var ctx name)
  (case (target-name (ctx-target ctx))

    ((js python java go)
     name)

    ((php ruby)
     (^ "$" name))

    (else
     (compiler-internal-error
      "univ-emit-global-var, unknown target"))))

(define (univ-emit-global-function ctx name)
  (case (target-name (ctx-target ctx))

    ((js python java go)
     name)

    ((php ruby) name);;TODO: added
#;
    ((php ruby)
     (^ "$" name))

    (else
     (compiler-internal-error
      "univ-emit-global-function, unknown target"))))

(define (univ-emit-this-mod-field ctx name public?)
  (univ-emit-mod-field ctx (ctx-module-name ctx) name public?))

(define (univ-emit-this-mod-method ctx name public?)
  (univ-emit-mod-method ctx (ctx-module-name ctx) name public?))

(define (univ-emit-this-mod-jumpable ctx name public?)
  (univ-emit-mod-jumpable ctx (ctx-module-name ctx) name public?))

(define (univ-emit-mod-member ctx mod-name name)
  (if (and (case (target-name (ctx-target ctx))
             ((js)
              #f)
             ((python)
              (not (eq? (univ-module-representation ctx) 'class)))
             (else
              #t))
           (eq? (ctx-module-name ctx) mod-name)) ;; optimize access to self
      (tt"AAA"name)
      (case (target-name (ctx-target ctx))

        ((js python ruby java go)
         (tt"BBB"(^member mod-name name)))

        ((php)
         (tt"BBB"(^ mod-name "::" name)))

        (else
         (compiler-internal-error
          "univ-emit-mod-member, unknown target")))))

(define (univ-emit-mod-field ctx mod-name name public?)
  (case (univ-module-representation ctx)

    ((class package)
     (tt"CCC"(univ-emit-mod-member ctx mod-name (^prefix name public?))))

    (else
     (tt"CCC"(^global-var (^prefix name public?))))))

(define (univ-emit-mod-method ctx mod-name name public?)
  (case (univ-module-representation ctx)

    ((class package)
     (tt"DDD"(univ-emit-mod-member ctx mod-name (^prefix name public?))))

    (else
     (tt"DDD"(^global-function (^prefix name public?))))))

(define (univ-mod-jumpable-is-field? ctx)
  (eq? (target-name (ctx-target ctx)) 'ruby))

(define (univ-emit-mod-jumpable ctx mod-name name public?)
  (^id-to-jumpable
   (case (univ-procedure-representation ctx)
     ((class)
      (let ((x (univ-emit-mod-field ctx mod-name name public?)))
        (use-global ctx x)
        x))
     ((struct)
      (univ-emit-mod-field ctx mod-name name public?))
     (else
      (if (univ-mod-jumpable-is-field? ctx)
          (univ-emit-mod-field ctx mod-name name public?)
          (univ-method-reference
           ctx
           (univ-emit-mod-method ctx mod-name name public?)))))))

;;obsolete
#;
(define (univ-emit-mod-class ctx mod-name name)
  (case (univ-module-representation ctx)

    ((class package)
     (tt"EEE"(univ-emit-mod-member ctx mod-name name)))

    (else
     (tt"EEE"(^prefix-class name)))))

(define (univ-emit-id-to-jumpable ctx name)
  (case (target-name (ctx-target ctx))
    ((go) (^ "&" name))
    (else name)))

(define (univ-emit-rts-method ctx name public?)
  (case (univ-module-representation ctx)

    ((class)
     (tt"FFF"name))

    ((package)
     (tt"FFF"(^prefix name public?)))

    (else
     (tt"FFF"(^global-function (^prefix name))))))

(define (univ-emit-rts-method-ref ctx name public?)
  (case (univ-module-representation ctx)

    ((class)
     (tt"GGG"(univ-emit-mod-member ctx (ctx-rts-module-name ctx) name)))

    ((package)
     (tt"GGG"(univ-emit-mod-member ctx (ctx-rts-module-name ctx) (^prefix name public?))))

    (else
     (tt"GGG"(^global-function (^prefix name))))))

(define (univ-emit-rts-method-use ctx name public?)
  (univ-use-rtlib ctx name)
  (univ-emit-rts-method-ref
   ctx
   (univ-rts-method-low-level-name ctx name)
   public?))

(define (univ-emit-rts-field ctx name public?)
  (case (univ-module-representation ctx)

    ((class)
     (tt"HHH"name))

    ((package)
     (tt"HHH"(^prefix name #t)))

    (else
     (tt"HHH"(^global-var (^prefix name))))))

(define (univ-emit-rts-field-ref ctx name public?)
  (case (univ-module-representation ctx)

    ((class)
     (tt"III"(univ-emit-mod-member ctx (ctx-rts-module-name ctx) name)))

    ((package)
     (tt"III"(univ-emit-mod-member ctx (ctx-rts-module-name ctx) (^prefix name public?))))

    (else
     (tt"III"(^global-var (^prefix name))))))

(define (univ-emit-rts-field-use ctx name public?)
  (univ-use-rtlib ctx name)
  (let ((x (univ-emit-rts-field-ref
            ctx
            (univ-rts-field-low-level-name ctx name)
            public?)))
    (use-global ctx x)
    x))

(define (univ-emit-rts-jumpable-use ctx name)
  (univ-use-rtlib ctx name)
  (univ-emit-mod-jumpable ctx (ctx-rts-module-name ctx) name #f))

(define (univ-emit-rts-class ctx name public?)
  (let ((real-name (univ-rts-type-alias ctx name)))
    (case (univ-module-representation ctx)

      ((class package)
       (tt"JJJ"(univ-emit-mod-member ctx (ctx-rts-module-name ctx) real-name)))

      (else
       (tt"JJJ"(^prefix-class real-name))))))

(define (univ-emit-rts-class-ref ctx name public?)
  (let ((real-name (univ-rts-type-alias ctx name)))
    (case (univ-module-representation ctx)

      ((class package)
       (tt"KKK"(univ-emit-mod-member ctx (ctx-rts-module-name ctx) real-name)))

      (else
       (tt"KKK"(^prefix-class real-name))))))

(define (univ-emit-rts-class-use ctx name public?)
  (univ-use-rtlib ctx name)
  (univ-emit-rts-class-ref ctx name public?))

(define (univ-rts-module-name ctx)
  (case (target-name (ctx-target ctx))

    ((js php python ruby java go)
     "RTS")

    (else
     (compiler-internal-error
      "univ-rts-module-name, unknown target"))))

(define (univ-emit-prefix ctx name public?)
  (case (univ-module-representation ctx)

    ((class)
     (tt"LLL"name))

    ((package)
     (tt"LLL"(^ (if public? "G_" "") name)))

    (else
     (tt"LLL"(^ (ctx-ns-prefix ctx) name)))))

(define (univ-emit-prefix-class ctx name public?)
  (case (univ-module-representation ctx)

;    ((class package)
;     (tt"MMM"name))

    (else
     (tt"MMM"(^ (ctx-ns-prefix-class ctx) name)))))


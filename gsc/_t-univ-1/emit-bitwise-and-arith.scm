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

(define (univ-emit-assign-expr ctx loc expr)
  (^ loc " = " expr))

(define (univ-emit-assign ctx loc expr)
  (^expr-statement
   (^assign-expr loc expr)))

(define (univ-emit-inc-by ctx loc expr #!optional (embed #f))

  (define (embed-read x)
    (if embed
        (embed x)
        (^)))

  (define (embed-expr x parens?)
    (if embed
        (embed (if parens? (^parens x) x))
        (^expr-statement x)))

  (define (inc-general loc expr)
    (if (and (number? expr) (< expr 0))
        (^ loc " -= " (- expr))
        (^ loc " += " expr)))

  (if (equal? expr 0)

      (embed-read loc)

      (case (target-name (ctx-target ctx))

        ((js php java)
         (cond ((equal? expr 1)
                (embed-expr (^ "++" loc) #f))
               ((equal? expr -1)
                (embed-expr (^ "--" loc) #f))
               (else
                (embed-expr (inc-general loc expr)
                            (eq? (target-name (ctx-target ctx)) 'php)))))

        ((python go)
         (^ (^expr-statement (inc-general loc expr))
            (embed-read loc)))

        ((ruby)
         (embed-expr (inc-general loc expr) #t))

        (else
         (compiler-internal-error
          "univ-emit-inc-by, unknown target")))))

(define (univ-emit-alias ctx expr)
  (case (target-name (ctx-target ctx))

    ((js python ruby java go)
     expr)

    ((php)
     (^ "&" expr))

    (else
     (compiler-internal-error
      "univ-emit-alias, unknown target"))))

(define (univ-emit-unalias ctx expr)
  (case (target-name (ctx-target ctx))

    ((js python ruby java go)
     (^))

    ((php)
     (^expr-statement
      (^ "unset(" expr ")")))

    (else
     (compiler-internal-error
      "univ-emit-unalias, unknown target"))))

(define (univ-emit-array? ctx expr)
  (case (target-name (ctx-target ctx))

    ((js ruby)
     (^instanceof "Array" expr))

    ((php)
     (^call-prim "is_array" expr))

    ((python)
     (^instanceof "list" expr))

    ((java)
     (^ expr ".getClass().isArray()"))

    ((go)
     (^ "~~~TODO1:univ-emit-array?~~~"))

    (else
     (compiler-internal-error
      "univ-emit-array?, unknown target"))))

(define (univ-emit-array-length ctx expr)
  (case (target-name (ctx-target ctx))

    ((js ruby java)
     (^ expr ".length"))

    ((php)
     (^ "count" (^parens expr)))

    ((python go)
     (^ "len" (^parens expr)))

    (else
     (compiler-internal-error
      "univ-emit-array-length, unknown target"))))

(define (univ-emit-array-push! ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js)
     (^expr-statement
      (^call-prim (^member expr1 'push) expr2)))

    ((python)
     (^expr-statement
      (^call-prim (^member expr1 'append) expr2)))

    (else
     (compiler-internal-error
      "univ-emit-array-push!, unknown target"))))

(define (univ-emit-array-shrink! ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js)
     (^assign (^ expr1 ".length") expr2))

    ((php)
     (^expr-statement
      (^call-prim 'array_splice expr1 expr2)))

    ((python)
     (^expr-statement
      (^ expr1 "[" expr2 ":] = []")))

    ((ruby)
     (^expr-statement
      (^ expr1 ".slice!(" expr2 "," expr1 ".length)")))

    ((java go)
     ;; assumes expr1 is an lvalue, and creates a copy of the array
     (^assign expr1 (^subarray expr1 0 expr2)))

    (else
     (compiler-internal-error
      "univ-emit-array-shrink!, unknown target"))))


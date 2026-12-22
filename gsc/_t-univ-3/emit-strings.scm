(define (univ-emit-str-index-code ctx str i)
  (case (target-name (ctx-target ctx))

    ((js)
     (^call-prim (^member str 'charCodeAt) i))

    ((php)
     (^call-prim "ord" (^call-prim "substr" str i (^int 1))));;TODO fix for unicode characters

    ((python)
     (^call-prim "ord" (^ str "[" i "]")))

    ((ruby)
     (^ str "[" i "]" ".ord"))

    ((java)
     (^call-prim (^member str 'codePointAt) i))

    ((go)
     (^ str "[" i "]"))

    (else
     (compiler-internal-error
      "univ-emit-str-index-code, unknown target"))))

(define (univ-emit-string-obj ctx obj force-var?)
  (case (univ-string-representation ctx)

    ((class)
     (let ((x (univ-str-to-num-array-constant ctx obj)))
       (univ-obj-use
        ctx
        obj
        force-var?
        (lambda ()
          (^string-box x)))))

    (else
     (case (target-name (ctx-target ctx))

       ((go)
        (univ-str-to-num-array-constant ctx obj))

       (else
        (^str obj))))))

(define (univ-emit-string-box ctx expr)
  (case (univ-string-representation ctx)

    ((class)
     (^new 'string expr))

    (else
     expr)))

(define (univ-emit-string-unbox ctx expr)
  (case (univ-string-representation ctx)

    ((class)
     (^field 'codes (^cast* 'string expr)))

    (else
     (case (target-name (ctx-target ctx))

       ((go)
        (^downcast* '(array unicode) expr))

       (else
        expr)))))

(define (univ-emit-string? ctx expr)
  (if (univ-compactness>=? ctx 9)
      (^call-prim (^rts-method-use 'stringp) expr)
      (univ-emit-string?-inline ctx expr)))

(define (univ-emit-string?-inline ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'stringp) expr))

    (else
     (case (univ-string-representation ctx)

       ((class)
        (^instanceof (^type 'string) (^cast*-scmobj expr)))

       (else
        (^str? expr))))))

(define (univ-emit-string-length ctx expr)
  (case (univ-string-representation ctx)

    ((class)
     (^array-length (^string-unbox expr)))

    (else
     (compiler-internal-error
      "univ-emit-string-length, host representation not implemented"))))

(define (univ-emit-string-shrink! ctx expr1 expr2)
  (case (univ-string-representation ctx)

    ((class)
     (^array-shrink! (^string-unbox expr1) expr2))

    (else
     (compiler-internal-error
      "univ-emit-string-shrink!, host representation not implemented"))))

(define (univ-emit-string-ref ctx expr1 expr2)
  (case (univ-string-representation ctx)

    ((class)
     (^array-index expr1 expr2))

    (else
     (^str-index-code expr1 expr2))))

(define (univ-emit-string-set! ctx expr1 expr2 expr3)
  (case (univ-string-representation ctx)

    ((class)
     (^assign (^array-index expr1 expr2) expr3))

    (else
     ;; mutable strings do not exist in js, php, python and ruby
     (compiler-internal-error
      "univ-emit-string-set!, host representation not implemented"))))

(define (univ-emit-substring ctx expr1 expr2 expr3)
  (case (target-name (ctx-target ctx))

    ((js python ruby)
     (^subarray expr1 expr2 expr3))

    ((php)
     (^call-prim 'substr expr1 expr2 expr3))

    ;; TODO : Java

    ((go)
     (^ "~~~TODO3:univ-emit-substring~~~"))

    (else
     (compiler-internal-error
      "univ-emit-substring, unknown target"))))

(define (univ-emit-str-toint ctx expr)
  (case (target-name (ctx-target ctx))

    ((js php)
     (^ "+" expr))

    ((python)
     (^call-prim 'int expr))

    ((ruby)
     (^call-member expr 'to_i))

    ((java)
     (^call-member 'Integer 'parseInt expr))

    ((go)
     (^ "~~~TODO3:univ-emit-str-toint~~~"))

    (else
     (compiler-internal-error
      "univ-emit-str-toint, unknown target"))))

(define (univ-emit-str-tofloat ctx expr)
  (case (target-name (ctx-target ctx))

    ((js php)
     (^ "+" expr))

    ((python)
     (^call-prim 'float expr))

    ((ruby)
     (^call-member expr 'to_f))

    ((java)
     (^call-member 'Float 'parseFloat expr))

    ((go)
     (^ "~~~TODO3:univ-emit-str-tofloat~~~"))

    (else
     (compiler-internal-error
      "univ-emit-str-tofloat, unknown target"))))

(define (univ-emit-symbol-obj ctx obj force-var?)
  (case (univ-symbol-representation ctx)

    ((class)
     (let ((x (^str (symbol->string obj))))
       (univ-box
        (univ-obj-use
         ctx
         obj
         force-var?
         (lambda ()
           (^symbol-box x)))
        x)))

    (else
     (case (target-name (ctx-target ctx))

       ((js php python)
        (^str (symbol->string obj)))

       ((ruby)
        (univ-constant (^ ":" (^str (symbol->string obj)))))

       ((go)
        (^ "~~~TODO3:univ-emit-symbol-obj~~~"))

       (else
        (compiler-internal-error
         "univ-emit-symbol-obj, unknown target"))))))

(define (univ-emit-symbol-box ctx hname)
  (case (univ-symbol-representation ctx)

    ((class)
     (univ-box
      (^call-prim
       (^rts-method-use 'make_interned_symbol)
       hname)
      hname))

    (else
     (^symbol-box-uninterned hname (^str->string hname) #f))))

(define (univ-emit-symbol-box-uninterned ctx hname name hash)
  (case (univ-symbol-representation ctx)

    ((class)
     (univ-box
      (^new 'symbol hname name hash (^obj #f))
      hname))

    (else
     (case (target-name (ctx-target ctx))

       ((js php python)
        hname)

       ((ruby)
        (^ hname ".to_sym"))

       (else
        (compiler-internal-error
         "univ-emit-symbol-box-uninterned, unknown target"))))))

(define (univ-emit-symbol-unbox ctx expr)
  (or (univ-unbox expr)
      (case (univ-symbol-representation ctx)

        ((class)
         (^field 'hname (^cast* 'symbol expr)))

        (else
         (case (target-name (ctx-target ctx))

           ((js php python)
            expr)

           ((ruby)
            (^ expr ".to_s"))

           ((go)
            (^ "~~~TODO3:univ-emit-symbol-unbox~~~"))

           (else
            (compiler-internal-error
             "univ-emit-symbol-unbox, unknown target")))))))

(define (univ-emit-symbol? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'symbolp) expr))

    (else
     (case (univ-symbol-representation ctx)

       ((class)
        (^instanceof (^type 'symbol) (^cast*-scmobj expr)))

       (else
        (case (target-name (ctx-target ctx))

          ((js)
           (^typeof "string" expr))

          ((php)
           (^call-prim "is_string" expr))

          ((python)
           (^instanceof "str" expr))

          ((ruby)
           (^instanceof "Symbol" expr))

          (else
           (compiler-internal-error
            "univ-emit-symbol?, unknown target"))))))))

(define (univ-emit-keyword-obj ctx obj force-var?)
  (case (univ-keyword-representation ctx)

    ((class)
     (let ((x (^str (keyword->string obj))))
       (univ-box
        (univ-obj-use
         ctx
         obj
         force-var?
         (lambda ()
           (^keyword-box x)))
        x)))

    (else
     (compiler-internal-error
      "univ-emit-keyword-box, host representation not implemented"))))

(define (univ-emit-keyword-box ctx hname)
  (case (univ-keyword-representation ctx)

    ((class)
     (univ-box
      (^call-prim
       (^rts-method-use 'make_interned_keyword)
       hname)
      hname))

    (else
     (^keyword-box-uninterned hname (^str->string hname) #f))))

(define (univ-emit-keyword-box-uninterned ctx hname name hash)
  (case (univ-keyword-representation ctx)

    ((class)
     (univ-box
      (^new 'keyword hname name hash (^obj #f))
      hname))

    (else
     (case (target-name (ctx-target ctx))

       ((js php python)
        hname)

       ((ruby)
        (^ hname ".to_sym"))

       (else
        (compiler-internal-error
         "univ-emit-keyword-box-uninterned, unknown target"))))))

(define (univ-emit-keyword-unbox ctx expr)
  (or (univ-unbox expr)
      (case (univ-keyword-representation ctx)

        ((class)
         (^field 'hname (^cast* 'keyword expr)))

        (else
         (compiler-internal-error
          "univ-emit-keyword-unbox, host representation not implemented")))))

(define (univ-emit-keyword? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'keywordp) expr))

    (else
     (case (univ-keyword-representation ctx)

       ((class)
        (^instanceof (^type 'keyword) (^cast*-scmobj expr)))

       (else
        (compiler-internal-error
         "univ-emit-keyword?, host representation not implemented"))))))

(define (univ-emit-frame-box ctx expr)
  (case (univ-frame-representation ctx)

    ((class)
     (univ-box
      (^new 'frame expr)
      expr))

    (else
     expr)))

(define (univ-emit-frame-unbox ctx expr)
  (or (univ-unbox expr)
      (case (univ-frame-representation ctx)

        ((class)
         (^field 'slots (^cast* 'frame expr)))

        (else
         (^downcast* 'frm expr)))))

(define (univ-emit-frame-slots ctx expr)
  (or (univ-unbox expr)
      (case (univ-frame-representation ctx)

        ((class)
         (^field 'slots expr))

        (else
         expr))))

(define (univ-emit-frame? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'framep) expr))

    (else
     (case (univ-frame-representation ctx)

       ((class)
        (^instanceof (^type 'frame) (^cast*-scmobj expr)))

       (else
        (^array? expr))))))

(define (univ-emit-new-continuation ctx expr1 expr2)
  (^new 'continuation expr1 expr2))

(define (univ-emit-continuation? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'continuationp) expr))

    (else
     (^instanceof (^type 'continuation) (^cast*-scmobj expr)))))

(define (univ-emit-function? ctx expr)
  (case (target-name (ctx-target ctx))

   ((js)
    (^typeof "function" expr))

   ((php)
    (^call-prim "is_callable" expr))

   ((python)
    (^ "hasattr(" expr ", '__call__')"))

   ((ruby)
    (^instanceof "Proc" expr))

   ((go)
    (^ "~~~TODO3:univ-emit-function?~~~"))

   (else
    (compiler-internal-error
       "univ-emit-function?, unknown target"))))

(define (univ-emit-procedure? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'procedurep) expr))

    (else
     (case (univ-procedure-representation ctx)

       ((class)
        ;; this accounts for procedure control-points and closures
        (^instanceof (^type 'jumpable) (^cast*-scmobj expr)))

       (else
        (^and (^function? expr)
              (case (target-name (ctx-target ctx))

                ((js)
                 (^not (^prop-index-exists?
                        expr
                        (^str (symbol->string (univ-field-rename ctx 'fs))))))

                ((python)
                 (^not
                  (^call-prim
                   "hasattr"
                   expr
                   (^str (symbol->string (univ-field-rename ctx 'fs))))))

                (else
                 (^bool #f))))))))) ;;TODO: implement

(define (univ-emit-return? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'returnp) expr))

    (else
     (case (univ-procedure-representation ctx)

       ((class)
        (^instanceof (^type 'returnpt) (^cast*-scmobj expr)))

       (else
        (^and (^function? expr)
              (case (target-name (ctx-target ctx))

                ((js)
                 (^prop-index-exists?
                  expr
                  (^str (symbol->string (univ-field-rename ctx 'fs)))))

                ((python)
                 (^call-prim
                  "hasattr"
                  expr
                  (^str (symbol->string (univ-field-rename ctx 'fs)))))

                (else
                 (^bool #f))))))))) ;;TODO: implement

(define (univ-emit-closure? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'closurep) expr))

    (else
     (case (univ-procedure-representation ctx)

       ((class)
        (^instanceof (^type 'closure) (^cast*-scmobj expr)))

       (else
        (case (target-name (ctx-target ctx))

          ((js)
           (^not (^prop-index-exists?
                  expr
                  (^str (symbol->string (univ-field-rename ctx 'id))))))

          ((php)
           (^instanceof (^type 'closure) expr))

          ((python)
           (^not
            (^call-prim
             "hasattr"
             expr
             (^str (symbol->string (univ-field-rename ctx 'id))))))

          ((ruby)
           (^= (^ expr ".instance_variables.length") (^int 0)))

          (else
           (compiler-internal-error
            "univ-emit-closure?, unknown target"))))))))

(define (univ-emit-closure-length ctx expr)
  (^array-length (univ-clo-slots ctx expr)))

(define (univ-emit-closure-code ctx expr)
  (^array-index (univ-clo-slots ctx expr) 0))

(define (univ-emit-closure-ref ctx expr1 expr2)
  (^array-index (univ-clo-slots ctx expr1) expr2))

(define (univ-emit-closure-set! ctx expr1 expr2 expr3)
  (^assign (^array-index (univ-clo-slots ctx expr1) expr2) expr3))

(define (univ-emit-new-delay-promise ctx expr)
  (^call-prim
   (^rts-method-use 'make_delay_promise)
   (^cast* 'entrypt expr)))

(define (univ-emit-promise? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'promisep) expr))

    (else
     (^instanceof (^type 'promise) (^cast*-scmobj expr)))))

(define (univ-emit-new-will ctx expr1 expr2)
  (^new 'will expr1 expr2))

(define (univ-emit-will? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'willp) expr))

    (else
     (^instanceof (^type 'will) (^cast*-scmobj expr)))))

(define (univ-emit-new-foreign ctx expr1 expr2)
  (^new 'foreign expr1 expr2))

(define (univ-emit-foreign? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'foreignp) expr))

    (else
     (^instanceof (^type 'foreign) (^cast*-scmobj expr)))))

(define (univ-emit-new-scheme ctx expr1)
  (^new 'scheme expr1))

(define (univ-emit-scheme? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'schemep) expr))

    (else
     (^instanceof (^type 'scheme) (^cast*-scmobj expr)))))

(define (univ-emit-call-prim ctx expr . params)
  (univ-emit-call-prim-aux ctx expr params))

(define (univ-emit-call-member ctx expr fct . params)
  (let ((name
         (case (target-name (ctx-target ctx))
           ((ruby)
            ;; Avoid (^member (^this) fct) => @fct
            (^ expr "." fct))
           (else (^member expr fct)))))
    (univ-emit-call-prim-aux ctx name params)))

(define (univ-emit-call-prim-aux ctx expr params)
  (if (and (null? params)
           (eq? (target-name (ctx-target ctx)) 'ruby))
      expr
      (univ-emit-apply-aux ctx expr params "(" ")")))

(define (univ-emit-jump ctx proc . params)
  (case (univ-procedure-representation ctx)

    ((class struct)
     (univ-emit-call-prim-aux ctx (^field 'jump (^parens proc)) params))

    (else
     (univ-emit-call-aux ctx proc params))))


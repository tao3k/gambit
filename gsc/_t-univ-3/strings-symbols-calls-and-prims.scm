(define (univ-emit-str ctx val)
  (univ-constant
   (case (target-name (ctx-target ctx))

     ((js java go)
      (cdr (univ-convert-string val #\" #\")))

     ((php)
      (let ((val-utf8
             (list->string
              (map integer->char
                   (u8vector->list
                    (call-with-output-u8vector
                     (list init: '#u8() char-encoding: 'UTF-8)
                     (lambda (port) (univ-display val port))))))))
        (cdr (univ-convert-string val-utf8 #\" #\$))))

     ((python)
      (let ((x (univ-convert-string val #\" #\")))
        (if (car x) (cons "u" (cdr x)) (cdr x))))

     ((ruby)
      (cdr (univ-convert-string val #\" #\#)))

     (else
      (compiler-internal-error
       "univ-emit-str, unknown target")))))

(define (univ-convert-string str delim special)
  (let ((unicode? #f))
    (let loop ((i 0) (j 0) (rev-chunks (list (string delim))))

      (define (done rev-chunks)
        (cons unicode? (reverse (cons (string delim) rev-chunks))))

      (define (add i j)
        (if (= i j)
            rev-chunks
            (cons (substring str i j) rev-chunks)))

      (if (= j (string-length str))
          (done (add i j))
          (let ((next-j (+ j 1))
                (c (string-ref str j)))
            (if (or (char=? c #\\)
                    (char=? c delim)
                    (char=? c special))
                (loop next-j
                      next-j
                      (cons (string #\\ c)
                            (add i j)))
                (let ((n (char->integer c)))
                  (cond ((< n #x100)
                         (if (or (< n 32) (>= n 127))
                             (let ((x (number->string (+ #x100 n) 16)))
                               (loop next-j
                                     next-j
                                     (cons (string-append "\\x"
                                                          (substring x 1 3))
                                           (add i j))))
                             (loop i
                                   (+ j 1)
                                   rev-chunks)))
                        ((< n #x10000)
                         (let ((x (number->string (+ #x10000 n) 16)))
                           (set! unicode? #t)
                           (loop next-j
                                 next-j
                                 (cons (string-append "\\u"
                                                      (substring x 1 5))
                                       (add i j)))))
                        (else
                         (let* ((hi (quotient (- n #x10000) #x400))
                                (lo (modulo n #x400))
                                (hi-x (number->string (+ #xd800 hi) 16))
                                (lo-x (number->string (+ #xdc00 lo) 16)))
                           (set! unicode? #t)
                           (loop next-j
                                 next-j
                                 (cons (string-append "\\u" hi-x "\\u" lo-x)
                                       (add i j)))))))))))))

(define (univ-emit-str-to-codes ctx str)
  (case (univ-string-representation ctx)

    ((class)
     (^call-prim
      (^rts-method-use 'str2codes)
      str))

    (else
     str)))

(define (univ-str-to-num-array-constant ctx str)
  (univ-num-array-constant
   ctx
   'unicode
   (map char->integer (string->list str))))

(define (univ-emit-str-length ctx str)
  (case (target-name (ctx-target ctx))

    ((js ruby)
     (^ str ".length"))

    ((php)
     (^ "strlen(" str ")"))

    ((python go)
     (^ "len(" str ")"))

    ((java)
     (^ str ".length()"))

    (else
     (compiler-internal-error
      "univ-emit-str-length, unknown target"))))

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

(define (univ-emit-call-aux ctx expr params)
  (if (eq? (target-name (ctx-target ctx)) 'ruby)
      (univ-emit-apply-aux ctx expr params "[" "]")
      (univ-emit-apply-aux ctx expr params "(" ")")))

(define (univ-emit-apply ctx expr params)
  (univ-emit-apply-aux ctx expr params "(" ")"))

(define (univ-emit-apply-aux ctx expr params open close)
  (^ expr
     open
     (univ-separated-list "," params)
     close))

(define (univ-emit-this ctx)
  (case (target-name (ctx-target ctx))

    ((js java go)
     "this") ;; this is a normal identifier in go

    ((php)
     "$this")

    ((python ruby)
     "self")

    (else
     (compiler-internal-error
      "univ-emit-this, unknown target"))))

(define (univ-emit-new ctx type . params)
  (univ-emit-new* ctx (^type (list 'nonptr type)) params))

(define (univ-emit-new* ctx class params)
  (case (target-name (ctx-target ctx))

    ((go)
     (^ "&" (^construct* class params)))

    (else
     (^construct* class params))))

(define (univ-emit-construct ctx type . params)
  (univ-emit-construct* ctx (^type (list 'nonptr type)) params))

(define (univ-emit-construct* ctx class params)
  (case (target-name (ctx-target ctx))

    ((js php java)
     (^parens-php (^ "new " (^apply class params))))

    ((python)
     (^apply class params))

    ((ruby)
     (^apply (^ class ".new") params))

    ((go)
     (^ class "{" (univ-separated-list "," params) "}"))

    (else
     (compiler-internal-error
      "univ-emit-consruct*, unknown target"))))

(define (univ-emit-typeof ctx type expr)
  (case (target-name (ctx-target ctx))

    ((js)
     (^= (^ "typeof " expr) (^str type)))

    (else
     (compiler-internal-error
      "univ-emit-typeof, unknown target"))))

(define (univ-emit-instanceof ctx class expr)
  (case (target-name (ctx-target ctx))

    ((js java)
     (^ expr " instanceof " class))

    ((php)
     ;; PHP raises a syntax error when expr is a constant, so this case
     ;; is handled specially by generating (0?0:expr) which fools the compiler
     (^ (if (univ-box? expr)
            (^if-expr 'int (^int 0) (^int 0) expr)
            expr)
        " instanceof "
        class))

    ((python)
     (^call-prim "isinstance" expr class))

    ((ruby)
     (^ expr ".kind_of?(" class ")"))

    ((go)
     (^ "~~~TODO3:univ-emit-instanceof~~~"))

    (else
     (compiler-internal-error
      "univ-emit-instanceof, unknown target"))))

(define (univ-emit-host-primitive? ctx expr)
  (case (target-name (ctx-target ctx))

    ((python)
     (^ "(type(" expr ") == int or type(" expr ") == float or type(" expr ") == bool or " expr " is None)"))

    ((php)
     (^not
      (^call-prim 'is_object expr)))

    (else
     (compiler-internal-error
      "univ-emit-host-primitive?, unknown target"))))

(define (univ-throw ctx expr)
  (case (target-name (ctx-target ctx))

    ((js php)
     (^ "throw " expr ";\n"))

    ((python)
     (^ "raise Exception(" expr ")\n"))

    ((ruby)
     (^ "raise " expr "\n"))

    ((go)
     (^ "~~~TODO3:univ-throw~~~"))

    (else
     (compiler-internal-error
      "univ-throw, unknown target"))))

(define (univ-fxquotient ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js)
     (^ (^parens (^/ expr1 expr2)) " | 0"))

    ((php)
     (^float-toint (^/ expr1 expr2)))

    ((python ruby)
     (^float-toint (^parens (^/ (^float-fromint expr1) (^float-fromint expr2)))))

    ((java)
     (^/ expr1 expr2))

    ((go)
     (^ "~~~TODO3:univ-fxquotient~~~"))

    (else
     (compiler-internal-error
      "univ-fxquotient, unknown target"))))

(define (univ-fxmodulo ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js php java)
     (^ (^parens (^ (^parens (^ expr1 " % " expr2)) " + " expr2)) " % " expr2))

    ((python ruby)
     (^ expr1 " % " expr2))

    ((go)
     (^ "~~~TODO3:univ-fxmodulo~~~"))

    (else
     (compiler-internal-error
      "univ-fxmodulo, unknown target"))))

(define (univ-fxremainder ctx expr1 expr2)
  (case (target-name (ctx-target ctx))

    ((js php java)
     (^ expr1 " % " expr2))

    ((python)
     (^- expr1
         (^* (^call-prim "int" (^/ (^call-prim "float" expr1)
                                   (^call-prim "float" expr2)))
             expr2)))

    ((ruby)
     (^ expr1 ".remainder(" expr2 ")"))

    ((go)
     (^ "~~~TODO3:univ-fxremainder~~~"))

    (else
     (compiler-internal-error
      "univ-fxremainder, unknown target"))))

(define (univ-define-prim
         name-or-names
         proc-safe?
         apply-gen
         #!optional
         (ifjump-gen #f)
         (jump-gen #f))

  (define (def-prim name)
    (let ((prim (univ-prim-info* (string->canonical-symbol name))))

      (if apply-gen
          (begin

            (proc-obj-inlinable?-set!
             prim
             (lambda (env)
               (or proc-safe?
                   (not (safe? env)))))

            (proc-obj-inline-set! prim apply-gen)))

      (if ifjump-gen
          (begin

            (proc-obj-testable?-set!
             prim
             (lambda (env)
               (or proc-safe?
                   (not (safe? env)))))

            (proc-obj-test-set! prim ifjump-gen)))

      (if jump-gen
          (begin

            (proc-obj-jump-inlinable?-set!
             prim
             (lambda (env)
               #t))

            (proc-obj-jump-inline-set!
             prim
             jump-gen)))))

  (if (pair? name-or-names)
      (for-each def-prim name-or-names)
      (def-prim name-or-names)))

(define (univ-define-prim-bool name-or-names proc-safe? ifjump-gen)
  (univ-define-prim
   name-or-names
   proc-safe?
   (lambda (ctx return . opnds)
     (apply ifjump-gen
            (cons ctx
                  (cons (lambda (result)
                          (return
                           (^boolean-box
                            (if (or (eq? result #f) (eq? result #t))
                                (^bool result)
                                result))))
                        opnds))))
   ifjump-gen))

;; =============================================================================

;;; Primitive procedures

;; TODO move elsewhere
(define (univ-fold-left
         op0
         op1
         op2
         #!optional
         (unbox (lambda (ctx x) x))
         (box (lambda (ctx x) x)))
  (make-translated-operand-generator
   (lambda (ctx return . args)
     (return
      (cond ((null? args)
             (box ctx (op0 ctx)))
            ((null? (cdr args))
             (box ctx (op1 ctx (unbox ctx (car args)))))
            (else
             (let loop ((lst (cddr args))
                        (res (op2 ctx
                                  (unbox ctx (car args))
                                  (unbox ctx (cadr args)))))
               (if (null? lst)
                   (box ctx res)
                   (loop (cdr lst)
                         (op2 ctx
                              (^parens res)
                              (unbox ctx (car lst))))))))))))

(define (univ-fold-left-compare
         op0
         op1
         op2
         #!optional
         (unbox (lambda (ctx x) x))
         (box (lambda (ctx x) x)))
  (make-translated-operand-generator
   (lambda (ctx return . args)
     (return
      (cond ((null? args)
             (box ctx (op0 ctx)))
            ((null? (cdr args))
             (box ctx (op1 ctx (unbox ctx (car args)))))
            (else
             (let loop ((lst (cdr args))
                        (res (op2 ctx
                                  (unbox ctx (car args))
                                  (unbox ctx (cadr args)))))
               (let ((rest (cdr lst)))
                 (if (null? rest)
                     (box ctx res)
                     (loop rest
                           (^&& (^parens res)
                                (op2 ctx
                                     (unbox ctx (car lst))
                                     (unbox ctx (car rest))))))))))))))

(define (make-translated-operand-generator proc)
  (lambda (ctx return opnds)
    (apply proc (cons ctx (cons return (univ-emit-getopnds ctx opnds))))))

;;;============================================================================

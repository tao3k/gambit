(define (univ-emit-str->string ctx expr)
  (^string-box (^str-to-codes expr)))

(define (univ-emit-string->str ctx expr)
  (case (univ-string-representation ctx)

    ((class)
     (^tostr  expr))

    ((host)
     expr)))

(define (univ-emit-void-obj? ctx expr)
  (case (univ-void-representation ctx)

    ((class)
     (^instanceof (^type 'void) expr))

    (else
     (case (target-name (ctx-target ctx))
      ((js) (^void? expr))
      (else (^null? expr))))))

(define (univ-emit-str? ctx expr)
  (case (target-name (ctx-target ctx))

    ((js)
     (^typeof "string" expr))

    ((php)
     (^call-prim "is_string" expr))

    ((python)
     (^instanceof "str" expr))

    ((ruby)
     (^instanceof "String" expr))

    (else
     (compiler-internal-error
       "univ-emit-str?, unknown target"))))

(define (univ-emit-js-number? ctx expr)
  (if (univ-compactness>=? ctx 9)
      (^call-prim (^rts-method-use 'jsnumberp) expr)
      (univ-emit-js-number?-inline ctx expr)))

(define (univ-emit-js-number?-inline ctx expr)
  (^typeof "number" expr))

(define (univ-emit-js-bigint? ctx expr)
  (^typeof "bigint" expr))

(define (univ-emit-float? ctx expr)
  (case (target-name (ctx-target ctx))

    ((js)
     (univ-emit-js-number? ctx expr))

    ((php)
     (^ "is_float(" expr ")"))

    ((python)
     (^ "isinstance(" expr ", float)"))

    ((ruby)
     (^ expr ".instance_of?(Float)"))

    (else
     (compiler-internal-error
       "univ-emit-float?, unknown target"))))

(define (univ-emit-int? ctx expr)
  (case (target-name (ctx-target ctx))

   ((js)
    (univ-emit-js-number? ctx expr))

   ((php)
    (^call-prim "is_int" expr))

   ((python)
    (^and (^instanceof "int" expr)
          (^not (^instanceof "bool" expr))))

   ((ruby)
    (^instanceof "Fixnum" expr))

   (else
    (compiler-internal-error
     "univ-emit-int?, unknown target"))))

(define (univ-emit-eof ctx)
  (case (univ-eof-representation ctx)

    ((class)
     (^rts-field-use 'eof_obj))

    (else
     (compiler-internal-error
      "univ-emit-eof, host representation not implemented"))))

(define (univ-emit-absent ctx)
  (case (univ-absent-representation ctx)

    ((class)
     (^rts-field-use 'absent_obj))

    (else
     (compiler-internal-error
      "univ-emit-absent, host representation not implemented"))))

(define (univ-emit-deleted ctx)
  (case (univ-deleted-representation ctx)

    ((class)
     (^rts-field-use 'deleted_obj))

    (else
     (compiler-internal-error
      "univ-emit-deleted, host representation not implemented"))))

(define (univ-emit-unused ctx)
  (case (univ-unused-representation ctx)

    ((class)
     (^rts-field-use 'unused_obj))

    (else
     (compiler-internal-error
      "univ-emit-unused, host representation not implemented"))))

(define (univ-emit-unbound1 ctx)
  (case (univ-unbound-representation ctx)

    ((class)
     (^rts-field-use 'unbound1_obj))

    (else
     (compiler-internal-error
      "univ-emit-unbound1, host representation not implemented"))))

(define (univ-emit-unbound2 ctx)
  (case (univ-unbound-representation ctx)

    ((class)
     (^rts-field-use 'unbound2_obj))

    (else
     (compiler-internal-error
      "univ-emit-unbound2, host representation not implemented"))))

(define (univ-emit-unbound? ctx expr)
  (case (univ-unbound-representation ctx)

    ((class)
     (^instanceof (^type 'unbound) (^cast*-scmobj expr)))

    (else
     (compiler-internal-error
      "univ-emit-unbound?, host representation not implemented"))))

(define (univ-emit-optional ctx)
  (case (univ-optional-representation ctx)

    ((class)
     (^rts-field-use 'optional_obj))

    (else
     (compiler-internal-error
      "univ-emit-optional, host representation not implemented"))))

(define (univ-emit-key ctx)
  (case (univ-key-representation ctx)

    ((class)
     (^rts-field-use 'key_obj))

    (else
     (compiler-internal-error
      "univ-emit-key, host representation not implemented"))))

(define (univ-emit-rest ctx)
  (case (univ-rest-representation ctx)

    ((class)
     (^rts-field-use 'rest_obj))

    (else
     (compiler-internal-error
      "univ-emit-rest, host representation not implemented"))))

(define (univ-emit-bool ctx val)
  (case (target-name (ctx-target ctx))

    ((js)
     (if (univ-compactness>=? ctx 5)
         (univ-constant (if val "!0" "!1"))
         (univ-constant (if val "true" "false"))))

    ((ruby php java go)
     (univ-constant (if val "true" "false")))

    ((python)
     (univ-constant (if val "True" "False")))

    (else
     (compiler-internal-error
      "univ-emit-bool, unknown target"))))

(define (univ-emit-bool? ctx expr)
  (case (target-name (ctx-target ctx))

   ((js)
    (^typeof "boolean" expr))

   ((php)
    (^call-prim "is_bool" expr))

   ((python)
    (^instanceof "bool" expr))

   ((ruby)
    (^or (^instanceof "FalseClass" expr)
         (^instanceof "TrueClass" expr)))

   (else
    (compiler-internal-error
     "univ-emit-bool?, unknown target"))))

(define (univ-emit-boolean-obj ctx obj)
  (case (univ-boolean-representation ctx)

    ((class)
     (univ-box
      (^rts-field-use (if obj 'true_obj 'false_obj))
      (^bool obj)))

    (else
     (^bool obj))))

(define (univ-emit-boolean-box ctx expr)
  (case (univ-boolean-representation ctx)

    ((class)
     (univ-box
      (^if-expr 'scmobj
                expr
                (^boolean-obj #t)
                (^boolean-obj #f))
      expr))

    (else
     expr)))

(define (univ-emit-boolean-unbox ctx expr)
  (or (univ-unbox expr)
      (case (univ-boolean-representation ctx)

        ((class)
         (^field 'val (^cast* 'boolean expr)))

        (else
         (^downcast* 'bool expr)))))

(define (univ-emit-boolean? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'booleanp) expr))

    (else
     (case (univ-boolean-representation ctx)

       ((class)
        (^instanceof (^type 'boolean) (^cast*-scmobj expr)))

       (else
        (^bool? expr))))))

(define (univ-emit-chr ctx val)
  (univ-constant (char->integer val)))

(define (univ-emit-char-obj ctx obj force-var?)
  (case (univ-char-representation ctx)

    ((class)
     (let ((x (^chr obj)))
       (univ-box
        (univ-obj-use
         ctx
         obj
         force-var?
         (lambda ()
           (^char-box x)))
        x)))

    (else
     (compiler-internal-error
      "univ-emit-char-obj, host representation not implemented"))))

(define (univ-emit-char-box ctx expr)
  (case (univ-char-representation ctx)

    ((class)
     (univ-box
      (^call-prim
       (^rts-method-use 'make_interned_char)
       expr)
      expr))

    (else
     (^char-box-uninterned expr))))

(define (univ-emit-char-box-uninterned ctx expr)
  (case (univ-char-representation ctx)

    ((class)
     (^new 'char expr))

    (else
     expr)))

(define (univ-emit-char-unbox ctx expr)
  (or (univ-unbox expr)
      (case (univ-char-representation ctx)

        ((class)
         (^field 'code (^cast* 'char expr)))

        (else
         (^downcast* 'chr expr)))))

(define (univ-emit-chr-fromint ctx expr)
  (case (target-name (ctx-target ctx))

    ((js php python ruby)
     expr)

    ((java)
     (^cast* 'unicode expr))

    ((go)
     (^conv* 'rune expr))

    (else
     (compiler-internal-error
      "univ-emit-chr-fromint, unknown target"))))

(define (univ-emit-chr-toint ctx expr)
  (case (target-name (ctx-target ctx))

    ((js php python ruby)
     expr)

    ((java)
     (^cast* 'int expr))

    ((go)
     (^conv* 'int expr))

    (else
     (compiler-internal-error
      "univ-emit-chr-toint, unknown target"))))

(define (univ-emit-chr-tostr ctx expr)
  (case (target-name (ctx-target ctx))

    ((js)
     (^call-prim (^member "String" 'fromCodePoint) expr))

    ((php)
     (^call-prim "chr" expr))

    ((python)
     (^call-prim "unichr" expr))

    ((ruby)
     (^ expr ".chr"))

    ((java)
     (^call-prim (^member 'String 'valueOf) expr))

    ((go)
     (^conv* 'str expr))

    (else
     (compiler-internal-error
      "univ-emit-chr-tostr, unknown target"))))

(define (univ-emit-char? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'charp) expr))

    (else
     (case (univ-char-representation ctx)

       ((class)
        (^instanceof (^type 'char) (^cast*-scmobj expr)))

       (else
        (compiler-internal-error
         "univ-emit-char?, host representation not implemented"))))))

(define (univ-emit-int ctx val)
  (univ-constant val))

(define (univ-emit-num-of-type ctx type val)
  (declare (generic))
  (case (target-name (ctx-target ctx))

    ((java)
     (case type
       ((f32)
        (^cast* 'f32 (^float val)))
       ((f64)
        (^float val))
       ((s8 s16 s32)
        (^int val))
       ((u8)
        (^int
         (if (>= val 128)
             (- val 256)
             val)))
       ((u16)
        (^int
         (if (>= val 32768)
             (- val 65536)
             val)))
       ((u32)
        (^int
         (if (>= val 32768)
             (- val 4294967296)
             val)))
;;       ((u64)
;;        (^int
;;         (if (>= val 9223372036854775808)
;;             (- val 18446744073709551616)
;;             val)))
       (else
        (univ-emit-obj* ctx val #f))))

    (else
     (case type
       ((f32)
        (^cast* 'f32 (^float val)))
       ((f64)
        (^float val))
       ((s8 s16 s32 u8 u16 u32)
        (^int val))
       (else
        (univ-emit-obj* ctx val #f))))))

(define (univ-emit-fixnum-box ctx expr)
  (case (univ-fixnum-representation ctx)

    ((class)
     (univ-box
      (^call-prim
       (^rts-method-use 'make_fixnum)
       expr)
      expr))

    (else
     expr)))

(define (univ-emit-fixnum-unbox ctx expr)
  (or (univ-unbox expr)
      (case (univ-fixnum-representation ctx)

        ((class)
         (^field 'val (^cast* 'fixnum expr)))

        (else
         (^downcast* 'int expr)))))

(define (univ-emit-fixnum? ctx expr)
  (case (target-name (ctx-target ctx))

    ((go)
     (^call-prim (^rts-method-use 'fixnump) expr))

    (else
     (case (univ-fixnum-representation ctx)

       ((class)
        (^instanceof (^type 'fixnum) (^cast*-scmobj expr)))

       (else
        (^int? expr))))))

(define (univ-emit-empty-dict ctx type)
  (case (target-name (ctx-target ctx))

    ((js python ruby)
     (^ "{}"))

    ((php)
     (^ "array()"))

    ((java)
     (^new type))

    ((go)
     (^ (^type type) "{}"))

    (else
     (compiler-internal-error
      "univ-emit-empty-dict, unknown target"))))

;;TODO:remove
#;
(define (univ-emit-dict ctx alist)

  (define (dict alist sep open close)
    (^ open
       (univ-separated-list
        ","
        (map (lambda (x) (^ (^str (car x)) sep (cdr x))) alist))
       close))

  (case (target-name (ctx-target ctx))

    ((js python)
     (dict alist ":" "{" "}"))

    ((php)
     (dict alist "=>" "array(" ")"))

    ((ruby)
     (dict alist "=>" "{" "}"))

    ((go)
     (^ (^type type) (dict alist ":" "{" "}")))

    (else
     (compiler-internal-error
      "univ-emit-dict, unknown target"))))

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
     (^ expr "." name))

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


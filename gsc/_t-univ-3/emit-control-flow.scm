(define (univ-emit-return-poll ctx expr poll? call?)

  (define direct?
    (or call? (univ-always-return-jump? ctx)))

  (define (ret)
    (if direct?
        (^return-jump expr)
        (^return expr)))

  (if (eq? poll? 'return)

      ;; poll? is the symbol return when there is no poll but the calls of
      ;; return points must not nest without limit.  Once in a while the
      ;; return point is returned to the trampoline, which unwinds the stack
      ;; of the host.  This has its own counter so that the polls of the
      ;; program are not delayed.

      (if direct?
          (^ (^inc-by (gvm-state-returncount-use ctx 'rdwr)
                      -1
                      (lambda (inc)
                        (^if (^= inc (^int 0))
                             (^ (^assign (gvm-state-returncount-use ctx 'wr)
                                         (^int univ-return-interval))
                                (^return expr))
                             (ret)))))
          (ret))

      (univ-emit-poll-or-continue ctx expr poll? ret)))

(define (univ-emit-poll-or-continue ctx expr poll? cont)

  ;; poll? is the symbol unwind when interrupts are disabled, in which case
  ;; the stack of the host must be unwound but no interrupt can be handled

  (define meth (if (eq? poll? 'unwind) 'unwind 'poll))

  (if poll?
      (if (univ-compactness>=? ctx 9)
          (^return-call-prim
           (^rts-method-use meth)
           expr)
          (^inc-by (gvm-state-pollcount-use ctx 'rdwr)
                   -1
                   (lambda (inc)
                     (^if (^= inc (^int 0))
                          (^return-call-prim
                           (^rts-method-use meth)
                           expr) ;;(^upcast* '??? 'ctrlpt expr)
                          (cont)))))
      (cont)))

(define (univ-emit-return-call-prim ctx expr . params)
  (^return
   (apply univ-emit-call-prim (cons ctx (cons expr params)))))

(define (univ-emit-return-jump ctx expr)
  (^return
   (if (not (univ-never-return-jump? ctx))
       (^jump (univ-unstringify-method expr))
       expr)))

(define (univ-emit-return ctx expr)
  (case (target-name (ctx-target ctx))

    ((js php java)
     (^ "return " expr ";\n"))

    ((python ruby go)
     (^ "return " expr "\n"))

    (else
     (compiler-internal-error
      "univ-emit-return, unknown target"))))

(define (univ-emit-null ctx)
  ;; generates a null reference
  (case (target-name (ctx-target ctx))

    ((js java)
     (univ-constant "null"))

    ((python)
     (univ-constant "None"))

    ((ruby go)
     (univ-constant "nil"))

    ((php)
     (univ-constant "NULL"))

    (else
     (compiler-internal-error
      "univ-emit-null, unknown target"))))

(define (univ-emit-null? ctx expr)
  (^eq? expr (^null)))

(define (univ-emit-null-obj ctx)
  (case (univ-null-representation ctx)

    ((class)
     (^rts-field-use 'null_obj))

    (else
     (^null))))

(define (univ-emit-null-obj? ctx expr)
  (case (univ-null-representation ctx)

    ((class)
     (^instanceof (^type 'null) expr))

    (else
     (^null? expr))))

(define (univ-emit-void ctx)
  (case (target-name (ctx-target ctx))

    ((js)
     (univ-constant "void 0")) ;; JavaScript's "undefined" value

    (else
     (^null))))

(define (univ-emit-void? ctx expr)
  (^eq? expr (^void)))

(define (univ-emit-void-obj ctx)
  (case (univ-void-representation ctx)

    ((class)
     (^rts-field-use 'void_obj))

    (else
     (^void))))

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

(define (univ-emit-missing-argument ctx)
  (case (univ-missing-argument-representation ctx)

    ((class)
     (^rts-field-use 'missing_argument_obj))

    (else
     (compiler-internal-error
      "univ-emit-missing-argument, host representation not implemented"))))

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

    ((js)
     ;; The names of symbols and keywords can be any string, and in an
     ;; object with a prototype "__proto__" is not an ordinary property.
     (if (member type '((dict str symbol) (dict str keyword)))
         (^ "Object.create(null)")
         (^ "{}")))

    ((python ruby)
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


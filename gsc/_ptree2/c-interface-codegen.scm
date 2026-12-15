(define (pt-c-lambda source env use)
  (let ((name
         (build-c-lambda
           (c-lambda-param-types source)
           (c-lambda-result-type source)
           (source-code (c-lambda-proc-name source)))))
    (new-ref source
             env
             (env-lookup-global-var env (string->symbol name)))))

(define (c-lambda-param-types source)
  (source-code (cadr (source-code source))))

(define (c-lambda-result-type source)
  (caddr (source-code source)))

(define (c-lambda-proc-name source)
  (cadddr (source-code source)))

(define (number-from-1 lst)
  (let loop ((i 1) (lst1 lst) (lst2 '()))
    (if (pair? lst1)
      (loop (+ i 1) (cdr lst1) (cons (cons (car lst1) i) lst2))
      (reverse lst2))))

(define (c-type-converter to-scmobj? typ from to)

  (define (err)
    (compiler-internal-error "c-type-converter, unknown C type"))

  (define (convert kind name tag id)
    (let ((tag-str
           (if (false-object? tag)
             (string-append c-id-prefix "FAL")
             (let* ((tag-list (if (symbol-object? tag) (list tag) tag))
                    (name (and (symbol-object? (car tag-list))
                               (string-append
                                c-id-prefix
                                "C_TAG_"
                                (scheme-id->c-id
                                 (symbol->string (car tag-list)))))))
               (add-c-obj name tag-list)))))
      (if to-scmobj?

        (string-append
         (cond ((eq? kind pointer-sym)
                "POINTER_TO_SCMOBJ(")
               ((eq? kind nonnull-pointer-sym)
                "NONNULLPOINTER_TO_SCMOBJ(")
               (else
                (string-append
                 (cond ((eq? kind struct-sym)
                        "STRUCT_TO_SCMOBJ(")
                       ((eq? kind union-sym)
                        "UNION_TO_SCMOBJ(")
                       (else
                        "TYPE_TO_SCMOBJ("))
                 name
                 ",")))
         from "_voidstar," tag-str ","
         (if (false-object? id)
           (if (or (eq? kind pointer-sym)
                   (eq? kind nonnull-pointer-sym))
             (string-append
              c-id-prefix
              "RELEASE_POINTER")
             (let* ((descr
                     (cons kind name))
                    (x
                     (assoc descr c-interface-release-fns)))
               (if x
                 (cdr x)
                 (let* ((i
                         c-interface-release-fn-count)
                        (release-fn
                         (string-append
                          c-id-prefix
                          "release_fn"
                          (number->string i))))
                   (set! c-interface-release-fn-count
                     (+ i 1))
                   (set! c-interface-release-fns
                     (cons (cons descr release-fn)
                           c-interface-release-fns))
                   (add-c-decl
                    (string-append
                     c-id-prefix
                     (cond ((eq? kind struct-sym)
                            "DEF_RELEASE_FN_STRUCT(")
                           ((eq? kind union-sym)
                            "DEF_RELEASE_FN_UNION(")
                           (else
                            "DEF_RELEASE_FN_TYPE("))
                     name
                     ","
                     release-fn
                     ")"))
                   release-fn))))
           id)
         "," to)

        (string-append
         (cond ((eq? kind pointer-sym)
                "SCMOBJ_TO_POINTER(")
               ((eq? kind nonnull-pointer-sym)
                "SCMOBJ_TO_NONNULLPOINTER(")
               (else
                (string-append
                 (cond ((eq? kind struct-sym)
                        "SCMOBJ_TO_STRUCT(")
                       ((eq? kind union-sym)
                        "SCMOBJ_TO_UNION(")
                       (else
                        "SCMOBJ_TO_TYPE("))
                 name
                 ",")))
         from "," to "_voidstar," tag-str))))

  (let ((t (source-code typ)))
    (cond ((pair? t)
           (let ((head (source-code (car t)))
                 (len (length (cdr t))))
             (cond ((or (eq? head struct-sym)
                        (eq? head union-sym)
                        (eq? head type-sym)
                        (eq? head pointer-sym)
                        (eq? head nonnull-pointer-sym))
                    (convert
                     head
                     (source-code (cadr t))
                     (if (>= len 2)
                       (source->expression (caddr t))
                       (string->symbol (c-type-decl typ "")))
                     (if (>= len 3)
                       (source-code (cadddr t))
                       false-object)))
                   ((or (eq? head function-sym)
                        (eq? head nonnull-function-sym))
                    (if to-scmobj?
                      (string-append
                       (if (eq? head function-sym)
                         "FUNCTION_TO_SCMOBJ("
                         "NONNULLFUNCTION_TO_SCMOBJ(")
                       from "_voidstar," to)
                      (let ((converter
                             (fn-param-converter typ)))
                        (string-append
                         (if (eq? head function-sym)
                           "SCMOBJ_TO_FUNCTION("
                           "SCMOBJ_TO_NONNULLFUNCTION(")
                         from "," converter "," to "_voidstar"))))
                   (else
                    (err)))))
          ((string? t)
           (convert
            type-sym
            t
            false-object
            false-object))
          ((symbol-object? t)
           (let ((x (assq t c-interface-types)))
             (if x
               (let ((def (cdr x)))
                 (case (vector-ref def 0)
                   ((c-type)
                    (if to-scmobj?
                      (string-append
                       (vector-ref def 2)
                       "(" from "," to)
                      (string-append
                       (vector-ref def 3)
                       "(" from "," to)))
                   (else
                    (c-type-converter
                      to-scmobj?
                      (vector-ref def 1)
                      from
                      to))))
               (err))))
          (else
           (err)))))

(define nl-str (string #\newline))

(define (c-preproc-define id params val body)
  (string-append
    "#define " id params " " val nl-str
    body
    "#undef " id nl-str))

(define (c-preproc-define-default-empty id body)
  (string-append
    "#undef " id nl-str
    body
    "#ifndef " id nl-str
    "#define " id nl-str
    "#endif" nl-str))

(define (c-result sfun? scheme-side?)
  (string-append
    c-id-prefix
    (if scheme-side?
      (if sfun? "SFUN_RESULT" "CFUN_RESULT")
      "result")))

(define (c-argument scheme-side? numbered-typ)
  (let ((i (number->string (cdr numbered-typ))))
    (string-append
      c-id-prefix
      (if scheme-side? "ARG" "arg")
      i)))

(define (c-declare-argument sfun? numbered-typ body)
  (let* ((c-id (c-argument #f numbered-typ))
         (scm-id (c-argument #t numbered-typ))
         (typ (car numbered-typ))
         (i (number->string (cdr numbered-typ)))
         (scmobj? (scmobj-type? typ))
         (indirect-access (type-accessed-indirectly? typ)))
    (string-append
      c-id-prefix
      (if scmobj?
        (if sfun? "BEGIN_SFUN_ARG_SCMOBJ(" "BEGIN_CFUN_ARG_SCMOBJ(")
        (if sfun? "BEGIN_SFUN_ARG(" "BEGIN_CFUN_ARG("))
      i
      (if scmobj?
        ""
        (string-append
         ","
         (if sfun?
           scm-id
           (if indirect-access
             (string-append "void* " c-id "_voidstar")
             (c-type-decl typ c-id)))))
      ")" nl-str
      (if indirect-access
        (if sfun?
          (if (vector-ref indirect-access 1)
            (let ((tail
                   (string-append
                    (vector-ref indirect-access 0)
                    "("
                    (vector-ref indirect-access 1)
                    ","
                    c-id "_voidstar,"
                    c-id
                    ")" nl-str)))
              (string-append
               c-id-prefix "BEGIN_SFUN_COPY_" tail
               body
               c-id-prefix "END_SFUN_COPY_" tail))
            (c-preproc-define
             (string-append c-id "_voidstar")
             ""
             (string-append c-id-prefix "SFUN_CAST(void*," c-id ")")
             body))
          (c-preproc-define
           c-id
           ""
           (string-append
            c-id-prefix
            (if (vector-ref indirect-access 1)
              (string-append
               "CFUN_CAST_AND_DEREF("
               (c-type-decl typ "*"))
              (string-append
               "CFUN_CAST("
               (c-type-decl typ "")))
            ","
            c-id "_voidstar)")
           body))
        body)
      c-id-prefix
      (if scmobj?
        (if sfun? "END_SFUN_ARG_SCMOBJ(" "END_CFUN_ARG_SCMOBJ(")
        (if sfun? "END_SFUN_ARG(" "END_CFUN_ARG("))
      i ")" nl-str)))

(define (c-convert-representation sfun? to-scmobj? typ from to i body)
  (let ((tail
         (string-append
          (c-type-converter to-scmobj? typ from to)
          (if i (string-append "," i) "")
          ")" nl-str)))
    (string-append
     c-id-prefix (if sfun? "BEGIN_SFUN_" "BEGIN_CFUN_") tail
     body
     c-id-prefix (if sfun? "END_SFUN_" "END_CFUN_") tail)))

(define (c-convert-argument sfun? numbered-typ body)
  (let* ((typ
          (car numbered-typ))
         (from
          (c-argument (not sfun?) numbered-typ))
         (to
          (c-argument sfun? numbered-typ))
         (i
          (number->string (cdr numbered-typ)))
         (decl
          (c-declare-argument
            sfun?
            numbered-typ
            (if (scmobj-type? typ)
              (c-preproc-define to "" from body)
              (c-convert-representation sfun? sfun? typ from to i body)))))
    (if sfun?
      decl
      (c-preproc-define
        from
        ""
        (string-append
          c-id-prefix
          "CFUN_ARG("
          i
          ")")
        decl))))

(define (c-set-result sfun? result-typ)
  (cond ((void-type? result-typ)
         (string-append
           c-id-prefix
           (if sfun? "SFUN_SET_RESULT_VOID" "CFUN_SET_RESULT_VOID")
           nl-str))
        ((scmobj-type? result-typ)
         (string-append
           c-id-prefix
           (if sfun? "SFUN_SET_RESULT_SCMOBJ" "CFUN_SET_RESULT_SCMOBJ")
           nl-str))
        (else
         (c-convert-representation
           sfun?
           (not sfun?)
           result-typ
           (c-result sfun? sfun?)
           (c-result sfun? (not sfun?))
           #f
           (string-append
             c-id-prefix
             (if sfun? "SFUN_SET_RESULT" "CFUN_SET_RESULT")
             nl-str)))))

(define (c-make-function sfun? name param-typs result-typ make-body)
  (let ((cleanup?
         (not (every? (lambda (t) (not (type-needs-cleanup? t)))
                      param-typs))))

    (define (convert-param-list)

      (define (scmobj-typ? numbered-typ)
        (scmobj-type? (car numbered-typ)))

      (define (not-scmobj-typ? numbered-typ)
        (not (scmobj-typ? numbered-typ)))

      (let ((numbered-param-typs (number-from-1 param-typs)))
        (let convert ((numbered-typs
                        (append (keep scmobj-typ? numbered-param-typs)
                                (keep not-scmobj-typ? numbered-param-typs))))
          (if (null? numbered-typs)
            (make-body (c-set-result sfun? result-typ) cleanup?)
            (c-convert-argument
              sfun?
              (car numbered-typs)
              (convert (cdr numbered-typs)))))))

    ;; Before the first collecting conversion or marker allocation, every raw
    ;; Scheme argument is registered in the owning root domain. Converted
    ;; non-Scheme arguments retain the existing still-object conversion holds.
    (define (root-arguments)
      (apply string-append
        (map (lambda (numbered-typ)
               (if (scmobj-type? (car numbered-typ))
                   (string-append c-id-prefix "SFUN_ROOT_ARG("
                                  (number->string (cdr numbered-typ)) ","
                                  (c-argument #f numbered-typ) ")")
                   ""))
             (number-from-1 param-typs))))

    (c-preproc-define

      (string-append c-id-prefix "NARGS")

      ""

      (number->string (length param-typs))

      (if (void-type? result-typ)

        (string-append
          c-id-prefix
          (if sfun?
            (string-append
             "BEGIN_SFUN_VOID("
             sfun? "," (root-arguments)
             ")")
            (string-append
             "BEGIN_CFUN_VOID("
             name
             ")"))
          nl-str
          (convert-param-list)
          c-id-prefix
          (if sfun?
            "SFUN_ERROR_VOID"
            (if cleanup? "CFUN_ERROR_CLEANUP_VOID" "CFUN_ERROR_VOID"))
          nl-str
          (if sfun?
            (c-set-result sfun? result-typ)
            "")
          c-id-prefix
          (if sfun? "END_SFUN_VOID" "END_CFUN_VOID") nl-str)

        (let* ((c-id
                (c-result sfun? #f))
               (scmobj-result?
                (scmobj-type? result-typ))
               (indirect-access-result
                (type-accessed-indirectly? result-typ))
               (body
                (string-append
                  c-id-prefix
                  (if scmobj-result?
                    (if sfun?
                      (string-append
                       "BEGIN_SFUN_SCMOBJ("
                       sfun? "," (root-arguments)
                       ")")
                      (string-append
                       "BEGIN_CFUN_SCMOBJ("
                       name
                       ")"))
                    (string-append
                      (if sfun?
                        (string-append
                          "BEGIN_SFUN("
                          sfun? "," (root-arguments)
                          ",")
                        (string-append
                          "BEGIN_CFUN("
                          name
                          ","))
                      (if indirect-access-result
                        (string-append "void* " c-id "_voidstar"
                                       (if sfun? " = 0" ""))
                        (c-type-decl result-typ c-id))
                      ")"))
                  nl-str
                  (convert-param-list)
                  c-id-prefix
                  (if scmobj-result?
                    (if sfun?
                      "SFUN_ERROR_SCMOBJ"
                      (if cleanup? "CFUN_ERROR_CLEANUP_SCMOBJ" "CFUN_ERROR_SCMOBJ"))
                    (if sfun?
                      "SFUN_ERROR"
                      (if cleanup? "CFUN_ERROR_CLEANUP" "CFUN_ERROR")))
                  nl-str
                  (if sfun?
                    (c-set-result sfun? result-typ)
                    "")
                  c-id-prefix
                  (if scmobj-result?
                    (if sfun? "END_SFUN_SCMOBJ" "END_CFUN_SCMOBJ")
                    (if sfun? "END_SFUN" "END_CFUN"))
                  nl-str
                  (if sfun?
                    (string-append "return " c-id ";" nl-str) ;
                    ""))))
               (if indirect-access-result

                   (c-preproc-define
                    c-id
                    ""
                    (string-append
                     c-id-prefix
                     (if sfun? "SFUN_CAST_AND_DEREF(" "CFUN_CAST_AND_DEREF(")
                     (c-type-decl result-typ "*")
                     ","
                     (if (vector-ref indirect-access-result 1)
                         ""
                         "&")
                     c-id "_voidstar)")
                    body)

                   body))))))

(define (comma-separated strs)
  (if (null? strs)
      ""
      (string-append
       (car strs)
       (apply string-append
              (map (lambda (s) (string-append "," s)) (cdr strs))))))

(define (c-type-decl typ inner)

  (define (err)
    (compiler-internal-error "c-type-decl, unknown C type"))

  (define (prefix-inner str)
    (if (and (> (string-length inner) 0)
             (c-id-subsequent? (string-ref inner 0)))
        (string-append str " " inner)
        (string-append str inner)))

  (let ((t (source-code typ)))
    (cond ((pair? t)
           (let ((head (source-code (car t))))
             (cond ((eq? head struct-sym)
                    (prefix-inner
                     (string-append "struct " (source-code (cadr t)))))
                   ((eq? head union-sym)
                    (prefix-inner
                     (string-append "union " (source-code (cadr t)))))
                   ((eq? head type-sym)
                    (prefix-inner
                     (source-code (cadr t))))
                   ((or (eq? head pointer-sym)
                        (eq? head nonnull-pointer-sym))
                    (c-type-decl (cadr t)
                                 (string-append "*" inner)))
                   ((or (eq? head function-sym)
                        (eq? head nonnull-function-sym))
                    (c-type-decl (caddr t)
                                 (string-append
                                  "(*" inner ") "
                                  (c-param-list-with-types
                                   (source-code (cadr t))))))
                   (else
                    (err)))))
          ((string? t)
           (prefix-inner t))
          ((symbol-object? t)
           (let ((x (assq t c-interface-types)))
             (if x
                 (let ((def (cdr x)))
                   (case (vector-ref def 0)
                     ((c-type)
                      (prefix-inner (vector-ref def 1)))
                     (else
                      (c-type-decl (vector-ref def 1) inner))))
                 (err))))
          (else
           (err)))))

(define (c-param-list-with-types typs)
  (if (null? typs)
      (string-append c-id-prefix "PVOID")
      (string-append
       c-id-prefix
       "P(("
       (comma-separated (map (lambda (typ) (c-type-decl typ "")) typs))
       "),())")))

(define (c-param-id numbered-typ)
  (c-argument #f numbered-typ))

(define (c-param-list-with-ids numbered-typs)
  (if (null? numbered-typs)
      (string-append c-id-prefix "PVOID")
      (string-append
       c-id-prefix
       "P(("
       (comma-separated
        (map (lambda (t) (c-type-decl (car t) (c-param-id t)))
             numbered-typs))
       "),("
       (comma-separated (map c-param-id numbered-typs))
       ")"
       (apply string-append
              (map (lambda (t)
                     (string-append
                      nl-str
                      (c-type-decl (car t) (c-param-id t))
                      ";"))
                   numbered-typs))
       ")")))

(define (c-function-decl param-typs result-typ id scope body)
  (let ((numbered-typs (number-from-1 param-typs)))
    (let ((function-decl
           (c-type-decl result-typ
                        (string-append
                         id
                         " "
                         (if body
                             (c-param-list-with-ids numbered-typs)
                             (c-param-list-with-types param-typs))))))
      (if body
          (string-append
           scope " "
           function-decl nl-str
           "{" nl-str body "}" nl-str)
          (string-append
           function-decl ";" nl-str)))))

(define (c-function param-typs result-typ proc-name c-defined? scope)
  (let ((proc-val
         (if c-defined?
             (string-append
              c-id-prefix "MLBL(" c-id-prefix "C_LBL_" proc-name ")")
             (string-append
              c-id-prefix "FAL"))))

    (define (make-body set-result-code cleanup?)
      (string-append
       c-id-prefix "BEGIN_SFUN_BODY" nl-str
       (let convert ((numbered-typs (number-from-1 param-typs)))
         (if (null? numbered-typs)
             (string-append
              c-id-prefix
              (cond ((void-type? result-typ)
                     "SFUN_CALL_VOID")
                    ((scmobj-type? result-typ)
                     "SFUN_CALL_SCMOBJ")
                    (else
                     "SFUN_CALL"))
              nl-str)
             (let ((numbered-typ (car numbered-typs)))
               (string-append
                c-id-prefix
                "SFUN_ARG("
                (number->string (cdr numbered-typ))
                ","
                (c-argument #t numbered-typ)
                ")" nl-str
                (convert (cdr numbered-typs))))))
       set-result-code
       c-id-prefix "END_SFUN_BODY" nl-str))

    (add-c-decl
     (c-function-decl param-typs
                      result-typ
                      proc-name
                      scope
                      (c-make-function proc-val
                                       #f
                                       param-typs
                                       result-typ
                                       make-body)))))

(define (fn-param-converter typ)
  (let ((function-c-type (c-type-decl typ "")))
    (cond ((assoc function-c-type c-interface-converters)
           =>
           cdr)
          (else
           (let* ((t
                   (source-code typ))
                  (param-typs
                   (source-code (cadr t)))
                  (result-typ
                   (caddr t))
                  (i
                   c-interface-converter-count)
                  (converter
                   (string-append
                    c-id-prefix
                    "converter"
                    (number->string i))))
             (set! c-interface-converter-count
                   (+ i 1))
             (set! c-interface-converters
                   (cons (cons function-c-type converter)
                         c-interface-converters))
             (c-function
              param-typs
              result-typ
              converter
              #f
              (string-append c-id-prefix "LOCAL"))
             converter)))))

(define (build-c-define param-typs result-typ proc-name scope)
  (c-function param-typs result-typ proc-name #t scope))

(define (strip-param-typs param-typs)
  param-typs) ;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;;

(define (build-c-lambda param-typs result-typ proc-name)
  (let* ((index
          (number->string c-interface-proc-count))
         (scheme-name
          (string-append (symbol->string c-interface-module-ref) "#" index))
         (c-name
          (string-append c-id-prefix (scheme-id->c-id scheme-name)))
         (arity
          (length param-typs))
         (stripped-param-typs
          (strip-param-typs param-typs)))

    (define (make-body set-result-code cleanup?)
      (string-append
       c-id-prefix
       (if cleanup? "BEGIN_CFUN_BODY_CLEANUP" "BEGIN_CFUN_BODY")
       nl-str
       (c-preproc-define-default-empty
        (string-append c-id-prefix "AT_END")
        (let ((c-id
               (c-result #f #f))
              (indirect-access-result
               (type-accessed-indirectly? result-typ)))

          (define (assign-result result)
            (cond ((void-type? result-typ)
                   (string-append result ";"))
                  (indirect-access-result
                   (if (vector-ref indirect-access-result 1)
                       (string-append
                        c-id-prefix
                        "CFUN_ASSIGN_"
                        (vector-ref indirect-access-result 0)
                        "("
                        (vector-ref indirect-access-result 1)
                        ","
                        c-id "_voidstar,"
                        result
                        ")")
                       (string-append
                        c-id-prefix
                        "CFUN_ASSIGN_"
                        (vector-ref indirect-access-result 0)
                        "("
                        c-id "_voidstar,"
                        result
                        ")")))
                  (else
                   (string-append
                    c-id-prefix
                    "CFUN_ASSIGN("
                    c-id ","
                    result
                    ")"))))

          (if (valid-c-or-c++-function-id? proc-name)

              (string-append
               (assign-result
                (string-append
                 proc-name "("
                 (comma-separated
                  (map c-param-id (number-from-1 stripped-param-typs)))
                 ")"))
               nl-str)

              (let ((end-of-code
                     (string-append c-id-prefix
                                    "return_"
                                    (scheme-id->c-id scheme-name))))
                (if (void-type? result-typ)
                    (c-preproc-define
                     (string-append c-id-prefix "return")
                     ""
                     (string-append
                      "goto " end-of-code)
                     (string-append
                      proc-name nl-str
                      end-of-code ":;" nl-str))
                    (c-preproc-define
                     (string-append c-id-prefix "return")
                     (string-append "(" c-id-prefix "val" ")")
                     (string-append
                      "do { " (assign-result (string-append c-id-prefix "val"))
                      " goto " end-of-code "; } while (0)")
                     (string-append
                      proc-name nl-str
                      end-of-code ":;" nl-str)))))))

       set-result-code
       c-id-prefix
       (if cleanup? "END_CFUN_BODY_CLEANUP" "END_CFUN_BODY")
       nl-str))

    (add-c-proc
     (make-c-proc scheme-name
                  c-name
                  arity
                  (c-make-function #f
                                   c-name
                                   stripped-param-typs
                                   result-typ
                                   make-body)))
    scheme-name))

(define (nonneg-integer->c-id n)

  (declare (generic))

  ;; With the parameters below, n must be in 0..3002032123531 (~41 bit int).

  ;; For n in 0..51 (a lowercase or uppercase ASCII letter) the result is a
  ;; one character string.
  ;;
  ;; For n in 52..259 (which covers the rest of the latin-1 characters) the
  ;; result is a two character string.
  ;;
  ;; For n in 260..3483 the result is a three character string. Etc.

  (define nb-initial 52) ;; upper and lowercase letters
  (define nb-subseq  10) ;; digits 0..9
  (define nb-bicodes  3) ;; integer in 0..9
  (define nb-digits  62) ;; (+ nb-initial nb-subseq)
  (define digits
    "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

  (define (digit d)
    (string-ref digits d))

  (if (< n nb-initial)
      (string (digit n))
      (let* ((n (- n nb-initial))
             (q (quotient n nb-initial)))
        (if (< q nb-bicodes)
            (string (digit (modulo n nb-initial))
                    (digit (+ q nb-initial)))
            (let ((n (- n (* nb-bicodes nb-initial))))
              (let loop1 ((m n)
                          (len 1))
                (let ((range (* nb-initial (expt nb-digits (- len 1)))))
                  (if (>= m range)
                      (and (< len (- nb-subseq nb-bicodes))
                           (loop1 (- m range)
                                  (+ len 1)))
                      (let loop2 ((i 1)
                                  (n (quotient m nb-initial))
                                  (lst (list (digit (modulo m nb-initial)))))
                        (if (< i len)
                            (loop2 (+ i 1)
                                   (quotient n nb-digits)
                                   (cons (digit (modulo n nb-digits)) lst))
                            (list->string
                             (let ((x (+ len nb-initial nb-bicodes -1)))
                               (reverse (cons (digit x) lst))))))))))))))

(define (char->c-id c)
  (nonneg-integer->c-id
   (let ((n (char->integer c)))
     (if (<= n 90)            ;; #\Z
         (if (>= n 65)        ;; #\A
             (+ n (+ 26 -65)) ;; #\A
             (+ n 52))
         (if (<= n 122)    ;; #\z
             (if (>= n 97) ;; #\a
                 (+ n -97) ;; #\a
                 (+ n 26))
             n)))))

(define (string->c-id str)
  (let loop ((i (- (string-length str) 1)) (lst '()))
    (if (>= i 0)
        (loop (- i 1)
              (cons (char->c-id (string-ref str i)) lst))
        (string-concatenate lst))))

(define (scheme-id->c-id s)
  (let loop1 ((i (- (string-length s) 1)) (lst '()))
    (if (>= i 0)
        (let ((c (string-ref s i)))
          (cond ((char=? c #\_)
                 (loop1 (- i 1) (cons c (cons c lst))))
                ((c-id-subsequent? c)
                 (loop1 (- i 1) (cons c lst)))
                (else
                 (let ((n (character->unicode c)))
                   (if (= n 0)
                       (loop1 (- i 1) (cons #\_ (cons #\0 (cons #\_ lst))))
                       (let loop2 ((n n) (lst (cons #\_ lst)))
                         (if (> n 0)
                             (loop2 (quotient n 16)
                                    (cons (string-ref "0123456789abcdef"
                                                      (modulo n 16))
                                          lst))
                             (loop1 (- i 1) (cons #\_ lst)))))))))
        (list->str lst))))

(define (c-id-initial? c) ; c is one of #\A..#\Z, #\a..#\z, #\_
  (let ((n (character->unicode c)))
    (or (and (>= n 65) (<= n 90))
        (and (>= n 97) (<= n 122))
        (= n 95))))

(define (c-id-subsequent? c) ; c is one of #\A..#\Z, #\a..#\z, #\_, #\0..#\9
  (let ((n (character->unicode c)))
    (or (and (>= n 65) (<= n 90))
        (and (>= n 97) (<= n 122))
        (= n 95)
        (and (>= n 48) (<= n 57)))))

(define (valid-c-id? id type?)
  (let ((n (string-length id)))
    (and (> n 0)
         (c-id-initial? (string-ref id 0))
         (let loop ((i 1) (depth 0))
           (if (< i n)
               (let ((c (string-ref id i)))
                 (cond ((and (< (+ i 2) n)
                             (char=? #\: c)
                             (char=? #\: (string-ref id (+ i 1)))
                             (c-id-initial? (string-ref id (+ i 2))))
                        (loop (+ i 3) depth))
                       ((and type?
                             (< (+ i 1) n)
                             (char=? #\< c)
                             (c-id-initial? (string-ref id (+ i 1))))
                        (loop (+ i 2) (+ depth 1)))
                       ((and (< (+ i 1) n)
                             (char=? #\, c)
                             (c-id-initial? (string-ref id (+ i 1)))
                             (> depth 0))
                        (loop (+ i 2) depth))
                       ((and (char=? #\> c)
                             (> depth 0))
                        (loop (+ i 1) (- depth 1)))
                       ((c-id-subsequent? c)
                        (loop (+ i 1) depth))
                       (else
                        #f)))
               (= depth 0))))))

(define (valid-c-or-c++-function-id? id)
  (valid-c-id? id #f))

(define (valid-c-or-c++-type-id? id)
  (valid-c-id? id #t))

;;;============================================================================

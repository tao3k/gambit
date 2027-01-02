(define (parse-program program env module-ref proc)

  (define (parse-exprs exprs env lst cont)
    (if (null? exprs)
      (cont env lst)
      (let ((source (car exprs)))

        (cond ((macro-expr? source env)
               (parse-exprs
                 (cons (macro-expand source env) (cdr exprs))
                 env
                 lst
                 cont))

              ((**begin-cmd-or-expr? source env)
               (parse-exprs
                 (append (begin-body source) (cdr exprs))
                 env
                 lst
                 cont))

              ((**define-expr? source env)
               (let* ((var-source (definition-name source env))
                      (var (source-code var-source))
                      (v (env-lookup-var env var var-source)))

                 (if *ptree-port*
                   (begin
                     (display "  " *ptree-port*)
                     (write (var-name v) *ptree-port*)
                     (newline *ptree-port*)))

                 (let ((node (pt (definition-value source) env 'true)))
                   (set-prc-names! (list v) (list node))
                   (parse-exprs
                     (cdr exprs)
                     env
                     (cons (new-def source env v node)
                           lst)
                     cont))))

              ((**define-values-expr? source env)
               (let* ((formals-src (define-values-formals source))
                      (body-src (define-values-body source)))
                 (extract-values-formals
                  formals-src
                  env
                  '()
                  (lambda (pattern-and-vars seen)
                    (let* ((pattern (car pattern-and-vars))
                           (vars-source (cdr pattern-and-vars)))
                      (gen-bind-multiple
                       pattern
                       (map (lambda (var-source)
                              (let ((var (source-code var-source)))
                                (env-lookup-var env var var-source)))
                            vars-source)
                       body-src
                       env
                       (lambda (env cont)
                         (let* ((values-var-name
                                 (new-temp-variable-name '##define-values-temp))
                                (values-var
                                 (env-lookup-var env values-var-name body-src)))
                           (cont values-var
                                 env)))
                       (lambda (bind-values-var bind-normal-vars)
                         (let ((bind-vars
                                (if bind-values-var
                                    (cons bind-values-var bind-normal-vars)
                                    bind-normal-vars)))
                           (let loop ((bind-vars bind-vars)
                                      (lst lst))
                             (if (pair? bind-vars)
                                 (let* ((var-gen-val (car bind-vars))
                                        (v (vector-ref var-gen-val 0))
                                        (gen-val (vector-ref var-gen-val 1))
                                        (node
                                         (if (and bind-values-var
                                                  (null? (cdr bind-vars)))
                                             ;; for space safety, the last
                                             ;; binding clears the global
                                             ;; variable containing the values
                                             (let ((temp (new-temp-variable source 'last-values-temp)))
                                               (new-call* source env
                                                 (new-prc source env #f #f (list temp) '() #f #f
                                                   (new-seq source env
                                                     (new-set source env
                                                       (vector-ref bind-values-var 0)
                                                       (new-cst source env void-object))
                                                     (new-ref source env temp)))
                                                 (list (gen-val))))
                                             (gen-val))))

                                   (if *ptree-port*
                                     (begin
                                       (display "  " *ptree-port*)
                                       (write (var-name v) *ptree-port*)
                                       (newline *ptree-port*)))

                                   (set-prc-names! (list v) (list node))
                                   (loop (cdr bind-vars)
                                         (cons (new-def source env v node)
                                               lst)))
                                 (parse-exprs
                                  (cdr exprs)
                                  env
                                  lst
                                  cont)))))))))))

              ((or (**define-macro-expr? source env)
                   (**define-syntax-expr? source env))

               (if *ptree-port*
                 (begin
                   (display "  \"macro\"" *ptree-port*)
                   (newline *ptree-port*)))

               (parse-exprs
                 (cdr exprs)
                 (add-macro source env)
                 lst
                 cont))

              ((**include-expr? source env)

               (if *ptree-port*
                 (display "  " *ptree-port*))

               (let ((x (include-expr->source source *ptree-port*)))

                 (if *ptree-port*
                   (newline *ptree-port*))

                 (parse-exprs
                   (cons x (cdr exprs))
                   env
                   lst
                   cont)))

              ((**declare-expr? source env)

               (if *ptree-port*
                 (begin
                   (display "  \"declare\"" *ptree-port*)
                   (newline *ptree-port*)))

               (parse-exprs
                 (cdr exprs)
                 (add-declarations source env)
                 lst
                 cont))

              ((**namespace-expr? source env)

               (if *ptree-port*
                 (begin
                   (display "  \"namespace\"" *ptree-port*)
                   (newline *ptree-port*)))

               (parse-exprs
                 (cdr exprs)
                 (add-namespace source env)
                 lst
                 cont))

              ((**declare-scope-expr? source env)
               (let ((save (env-decl-ref env)))
                 (parse-exprs
                   (declare-scope-body source)
                   env
                   lst
                   (lambda (env lst)
                     (parse-exprs
                       (cdr exprs)
                       (env-decl-set env save)
                       lst
                       cont)))))

              ((**namespace-scope-expr? source env)
               (let ((save (env-namespace-ref env)))
                 (parse-exprs
                   (namespace-scope-body source)
                   env
                   lst
                   (lambda (env lst)
                     (parse-exprs
                       (cdr exprs)
                       (env-namespace-set env save)
                       lst
                       cont)))))

              ((**macro-scope-expr? source env)
               (let ((save (env-macros-ref env)))
                 (parse-exprs
                   (macro-scope-body source)
                   env
                   lst
                   (lambda (env lst)
                     (parse-exprs
                       (cdr exprs)
                       (env-macros-set env save)
                       lst
                       cont)))))

              ((**c-define-type-expr? source env)
               (let ((name (source-code (c-type-definition-name source)))
                     (type (c-type-definition-type source)))

                 (if *ptree-port*
                   (begin
                     (display "  \"c-define-type\"" *ptree-port*)
                     (newline *ptree-port*)))

                 (add-c-type name type)

                 (parse-exprs
                   (cdr exprs)
                   env
                   lst
                   cont)))

              ((**c-declare-expr? source env)
               (let ((body (source-code (c-declaration-body source))))

                 (if *ptree-port*
                   (begin
                     (display "  \"c-declare\"" *ptree-port*)
                     (newline *ptree-port*)))

                 (add-c-decl body)

                 (parse-exprs
                   (cdr exprs)
                   env
                   lst
                   cont)))

              ((**c-initialize-expr? source env)
               (let ((body (source-code (c-initialization-body source))))

                 (if *ptree-port*
                   (begin
                     (display "  \"c-initialize\"" *ptree-port*)
                     (newline *ptree-port*)))

                 (add-c-init body)

                 (parse-exprs
                   (cdr exprs)
                   env
                   lst
                   cont)))

              ((**c-define-expr? source env)
               (let* ((var-source (c-definition-name source))
                      (var (source-code var-source))
                      (v (env-lookup-var env var var-source))
                      (param-types (c-definition-param-types source))
                      (result-type (c-definition-result-type source))
                      (proc-name-source (c-definition-proc-name source))
                      (proc-name (source-code proc-name-source))
                      (scope-source (c-definition-scope source))
                      (scope (source-code scope-source)))

                 (if *ptree-port*
                   (begin
                     (display "  " *ptree-port*)
                     (write (var-name v) *ptree-port*)
                     (newline *ptree-port*)))

                 (build-c-define param-types result-type proc-name scope)

                 (let ((node (pt (c-definition-value source) env 'true)))
                   (set-prc-names! (list v) (list node))
                   (prc-c-name-set! node proc-name)
                   (parse-exprs
                     (cdr exprs)
                     env
                     (cons (new-def source env v node)
                           lst)
                     cont))))

              (else

               (if *ptree-port*
                 (begin
                   (display "  \"expr\"" *ptree-port*)
                   (newline *ptree-port*)))

               (parse-exprs
                 (cdr exprs)
                 env
                 (cons (pt source env 'true) lst)
                 cont))))))

  (if *ptree-port*
    (begin
      (display "Parsing:" *ptree-port*)
      (newline *ptree-port*)))

  (c-interface-begin module-ref)

  (parse-exprs
    (list program)
    env
    '()
    (lambda (env lst)

      (if *ptree-port*
        (newline *ptree-port*))

      (check-global-defs env)

      (proc (if (null? lst)
              (list (new-cst (expression->source false-object #f) env
                      false-object))
              (reverse lst))
            env
            (c-interface-end)))))

(define (check-global-defs env)
  (let ((global-vars (env-global-variables env)))
    (for-each
     (lambda (var)
       (let* ((defs (keep def? (ptset->list (var-sets var))))
              (nb-defs (length defs)))
         (for-each
          (lambda (def)
            (let ((env (node-env def)))
              (if (warnings? env)
                  (let ((name (var-name var)))
                    (if (standard-proc-obj (target.prim-info name) name env)
                        (compiler-user-warning
                         (source-locat (node-source def))
                         "Definition of standardly bound global variable"
                         name))
                    (if (> nb-defs 1)
                        (compiler-user-warning
                         (source-locat (node-source def))
                         "More than one 'define' of global variable"
                         name))))))
          defs)))
     (reverse global-vars))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; (pt source env use) returns the parse tree for the Scheme source expression
;; 'source' in the environment 'env'.  If 'source' is not syntactically
;; correct, an error is signaled.  The value of 'use' determines what the
;; expression's value will be used for; it must be one of the following:
;;
;;  true  : the true value of the expression is needed
;;  pred  : the value is used as a predicate
;;  none  : the value is not needed (but its side effect might)

(define (pt-syntax-error source msg . args)
  (apply compiler-user-error
         (cons (source-locat source)
               (cons msg
                     args))))

(define (pt source env use)
  (cond
   ((macro-expr? source env)            (pt (macro-expand source env) env use))
   ((var-macro-expr? source env)        (pt (var-macro-expand source env) env use))
   ((self-eval-expr? source env)        (pt-self-eval source env use))
   ((**quote-expr? source env)          (pt-quote source env use))
   ((**quasiquote-expr? source env)     (pt-quasiquote source env use))
   ((var-expr? source env)              (pt-var source env use))
   ((**set!-expr? source env)           (pt-set! source env use))
   ((**lambda-expr? source env)         (pt-lambda source env use))
   ((**if-expr? source env)             (pt-if source env use))
   ((**cond-expr? source env)           (pt-cond source env use))
   ((**and-expr? source env)            (pt-and source env use))
   ((**or-expr? source env)             (pt-or source env use))
   ((**case-expr? source env)           (pt-case source env use))
   ((**let-expr? source env)            (pt-let source env use))
   ((**let*-expr? source env)           (pt-let* source env use))
   ((**letrec-expr? source env)         (pt-letrec source env use #f))
   ((**letrec*-expr? source env)        (pt-letrec source env use #t))
   ((**let-values-expr? source env)     (pt-let-values source env use #f))
   ((**let*-values-expr? source env)    (pt-let-values source env use #t))
   ((**begin-expr? source env)          (pt-begin source env use))
   ((**do-expr? source env)             (pt-do source env use))
   ((**guard-expr? source env)          (pt-guard source env use #f))
   ((**r7rs-guard-expr? source env)     (pt-guard source env use #t))
   ((**delay-expr? source env)          (pt-delay source env use))
   ((**future-expr? source env)         (pt-future source env use))
   ((**define-expr? source env)
    (pt-syntax-error source "Ill-placed 'define'"))
   ((**define-values-expr? source env)
    (pt-syntax-error source "Ill-placed 'define-values'"))
   ((**define-macro-expr? source env)
    (pt-syntax-error source "Ill-placed 'define-macro'"))
   ((**define-syntax-expr? source env)
    (pt-syntax-error source "Ill-placed 'define-syntax'"))
   ((**include-expr? source env)
    (pt-syntax-error source "Ill-placed 'include'"))
   ((**declare-expr? source env)
    (pt-syntax-error source "Ill-placed 'declare'"))
   ((**namespace-expr? source env)
    (pt-syntax-error source "Ill-placed 'namespace'"))
   ((**declare-scope-expr? source env)
    (pt-syntax-error source "Ill-placed 'declare-scope'"))
   ((**namespace-scope-expr? source env)
    (pt-syntax-error source "Ill-placed 'namespace-scope'"))
   ((**macro-scope-expr? source env)
    (pt-syntax-error source "Ill-placed 'macro-scope'"))
   ((**c-define-type-expr? source env)
    (pt-syntax-error source "Ill-placed 'c-define-type'"))
   ((**c-declare-expr? source env)
    (pt-syntax-error source "Ill-placed 'c-declare'"))
   ((**c-initialize-expr? source env)
    (pt-syntax-error source "Ill-placed 'c-initialize'"))
   ((**c-lambda-expr? source env)       (pt-c-lambda source env use))
   ((**c-define-expr? source env)
    (pt-syntax-error source "Ill-placed 'c-define'"))
   ((combination-expr? source env)      (pt-combination source env use))
   (else
    (pt-syntax-error source "Ill-formed expression"))))

(define (macro-expand source env)
  (let* ((code (source-code source))
         (descr (env-lookup-macro env (source-code (car code))))
         (def-syn (**macro-descr-def-syntax? descr)))
    (if (and (symbol? def-syn)
             (not (eq? def-syn 'identifier)))
        ;; Built-in syntactic alias: only replaces head symbol on an
        ;; already-deeply-sourcified source tree; skip O(N) sourcify-deep.
        (let ((locat (source-locat source)))
          (make-source
           (cons (make-source def-syn locat)
                 (cdr code))
           locat))
        (let ((expander (**macro-descr-expander descr)))
          (sourcify-deep
           (if def-syn
               (expander source)
               (apply expander (cdr (source->expression source))))
           source)))))

(define (var-macro-expr? source env)
  (let ((code (source-code source)))
    (and (symbol-object? code)
         (let ((descr (env-lookup-macro env code)))
           (and descr (eq? (**macro-descr-def-syntax? descr) 'identifier))))))

(define (var-macro-expand source env)
  (let* ((descr (env-lookup-macro env (source-code source)))
         (expander (**macro-descr-expander descr)))
    (sourcify-deep (expander source) source)))

(define (pt-self-eval source env use)
  (let ((val (source->expression source)))
    (if (eq? use 'none)
      (new-cst source env void-object)
      (new-cst source env val))))

(define (pt-quote source env use)
  (let ((code (source-code source)))
    (if (eq? use 'none)
      (new-cst source env void-object)
      (new-cst source env (source->expression (cadr code))))))

(define (pt-quasiquote source env use)
  (let ((code (source-code source)))
    (pt-quasiquotation (cadr code) 1 env)))

(define (pt-quasiquotation form level env)
  (cond ((= level 0)
         (pt form env 'true))
        ((quasiquote-expr? form)
         (pt-quasiquotation-list form (source-code form) (+ level 1) env))
        ((unquote-expr? form)
         (if (= level 1)
           (pt (cadr (source-code form)) env 'true)
           (pt-quasiquotation-list form (source-code form) (- level 1) env)))
        ((unquote-splicing-expr? form)
         (if (= level 1)
           (pt-syntax-error form "Ill-placed 'unquote-splicing'")
           (pt-quasiquotation-list form (source-code form) (- level 1) env)))
        ((pair? (source-code form))
         (pt-quasiquotation-list form (source-code form) level env))
        ((vector-object? (source-code form))
         (let ((lst (vect->list (source-code form))))
           (vector-form
             form
             (pt-quasiquotation-list form lst level env)
             env)))
        (else
         (new-cst form env (source->expression form)))))

(define (pt-quasiquotation-list form l level env)
  (cond ((pair? l)
         (if (and (unquote-splicing-expr? (car l)) (= level 1))
           (let ((x (pt (cadr (source-code (car l))) env 'true)))
             (if (null? (cdr l))
               x
               (append-form (car l)
                            x
                            (pt-quasiquotation-list form (cdr l) 1 env)
                            env)))
           (cons-form form
                      (pt-quasiquotation (car l) level env)
                      (pt-quasiquotation-list form (cdr l) level env)
                      env)))
        ((null? l)
         (new-cst form env '()))
        (else
         (pt-quasiquotation l level env))))

(define (append-form source ptree1 ptree2 env)

  (define (call oper-sym args)
    (new-call* source (add-not-safe env)
      (new-ref-extended-bindings source oper-sym env)
      args))

  (cond ((and (cst? ptree1) (cst? ptree2))
         (new-cst source env
           (append (cst-val ptree1) (cst-val ptree2))))
        ((and (cst? ptree2) (null? (cst-val ptree2)))
         ptree1)
        (else
         (call **quasi-append-sym (list ptree1 ptree2)))))

(define (cons-form source ptree1 ptree2 env)

  (define (call oper-sym args)
    (new-call* source (add-not-safe env)
      (new-ref-extended-bindings source oper-sym env)
      args))

  (cond ((and (cst? ptree1) (cst? ptree2))
         (new-cst source env
           (cons (cst-val ptree1) (cst-val ptree2))))
        ((and (cst? ptree2) (null? (cst-val ptree2)))
         (call **quasi-list-sym (list ptree1)))
        ((and (app? ptree2)
              (app->specialized-proc ptree2))
         =>
         (lambda (proc)
           (if (eq? proc **quasi-list-proc-obj)
               (call **quasi-list-sym (cons ptree1 (app-args ptree2)))
               (call **quasi-cons-sym (list ptree1 ptree2)))))
        (else
         (call **quasi-cons-sym (list ptree1 ptree2)))))

(define (vector-form source ptree env)

  (define (call oper-sym args)
    (new-call* source (add-not-safe env)
      (new-ref-extended-bindings source oper-sym env)
      args))

  (cond ((cst? ptree)
         (new-cst source env
           (list->vect (cst-val ptree))))
        ((list-construction? source ptree env)
         =>
         (lambda (elems)
           (call **quasi-vector-sym elems)))
        (else
         (call **quasi-list->vector-sym (list ptree)))))

(define (list-construction? source ptree env)
  (cond ((cst? ptree)
         (let ((val (cst-val ptree)))
           (if (proper-length val)
               (map (lambda (elem-val)
                      (new-cst source env
                        elem-val))
                    val)
               #f)))
        ((and (app? ptree)
              (app->specialized-proc ptree))
         =>
         (lambda (proc)
           (cond ((eq? proc **quasi-cons-proc-obj)
                  (let ((args (app-args ptree)))
                    (and (eqv? 2 (proper-length args))
                         (let* ((arg1 (car args))
                                (arg2 (cadr args))
                                (x (list-construction? source arg2 env)))
                           (and x
                                (cons arg1 x))))))
                 ((eq? proc **quasi-list-proc-obj)
                  (app-args ptree))
                 (else
                  #f))))
        (else
         #f)))

(define (pt-var source env use)
  (if (eq? use 'none)
    (new-cst source env void-object)
    (new-ref source env
      (env-lookup-var env (source-code source) source))))

(define (pt-set! source env use)
  (let* ((code (source-code source))
         (var (cadr code)))
    (if (var-macro-expr? var env)
      (let* ((descr (env-lookup-macro env (source-code var)))
             (expander (**macro-descr-expander descr)))
        (pt (sourcify-deep (expander source) source) env use))
      (begin
        (if (not (var-expr? var env))
          (pt-syntax-error var "Identifier expected"))
        (new-set source env
          (env-lookup-var env (source-code var) var)
          (pt (caddr code) env 'true))))))

(define (pt-lambda source env use)

  (define (check-none-result node)
    (if (eq? use 'none)
      (new-cst source env void-object)
      node))

  (define (bind-default-bindings default-bindings env)
    (if (null? default-bindings)
      (pt-body source (cddr (source-code source)) env 'true)
      (let* ((binding (car default-bindings))
             (var1 (vector-ref binding 0))
             (var2 (vector-ref binding 1))
             (val (vector-ref binding 2))
             (parm-source (vector-ref binding 3))
             (vars (list var2)))
        (new-call* parm-source env
          (new-prc parm-source env #f #f vars '() #f #f
            (bind-default-bindings
              (cdr default-bindings)
              (env-frame env vars)))
          (list (new-tst parm-source env
                  (new-call* parm-source env
                    (new-ref-extended-bindings
                      parm-source
                      **eq?-sym
                      env)
                    (list (new-ref parm-source env var1)
                          (new-cst parm-source env absent-object)))
                  val
                  (new-ref parm-source env var1)))))))

  (define (split-default-bindings parms env cont)
    (let loop ((lst parms)
               (rev-vars '())
               (rev-defaults '())
               (rev-bindings '())
               (env env))
      (if (null? lst)

        (cont (reverse rev-vars)
              (reverse rev-defaults)
              (reverse rev-bindings)
              env)

        (let* ((parameter
                (car lst))
               (parm-source
                (parameter-source parameter))
               (val-source
                (parameter-default-source parameter))
               (var1
                (new-variable parm-source))
               (val
                (if val-source
                  (pt val-source env 'true)
                  (new-cst parm-source env
                    false-object))))
          (if (cst? val)
            (loop (cdr lst)
                  (cons var1 rev-vars)
                  (cons (cst-val val) rev-defaults)
                  rev-bindings
                  (env-frame env (list var1)))
            (let ((var2 (new-variable parm-source)))
              (loop (cdr lst)
                    (cons var1 rev-vars)
                    (cons absent-object rev-defaults)
                    (cons (vector var1 var2 val parm-source)
                          rev-bindings)
                    (env-frame env (list var2)))))))))

  (let* ((code
          (source-code source))
         (all-parms
          (extract-parameters (source->parms (cadr code)) env))
         (required-parameters
          (vector-ref all-parms 0))
         (optional-parameters
          (vector-ref all-parms 1))
         (rest-parameter
          (vector-ref all-parms 2))
         (dsssl-style-rest?
          (vector-ref all-parms 3))
         (key-parameters
          (vector-ref all-parms 4))
         (required-vars
          (new-variables (map parameter-source required-parameters)))
         (rest-vars
          (if rest-parameter
            (list (new-variable (parameter-source rest-parameter)))
            '())))

    (check-none-result
     (split-default-bindings
      (or optional-parameters '())
      (env-frame env required-vars)
      (lambda (opt-vars opt-defaults opt-bindings opt-env)
        (split-default-bindings
         (or key-parameters '())
         (if dsssl-style-rest? (env-frame opt-env rest-vars) opt-env)
         (lambda (key-vars key-defaults key-bindings key-env)
           (let ((keys
                  (and key-parameters
                       (map (lambda (x)
                              (cons (string->keyword-object
                                     (symbol->string (var-name (car x))))
                                    (cdr x)))
                            (pair-up key-vars key-defaults))))
                 (outer-vars
                  (append required-vars opt-vars key-vars rest-vars)))
             (let* ((body-node
                     (bind-default-bindings
                      (append opt-bindings key-bindings)
                      (env-frame env outer-vars)))
                    (prc-env
                     (if (eq? (zero-gc? (node-env body-node)) (zero-gc? env))
                         env
                         (env-declare env (list zero-gc-sym
                                                (zero-gc? (node-env body-node)))))))
               (new-prc source prc-env #f #f outer-vars opt-defaults keys
                 (and rest-parameter
                      (if dsssl-style-rest? 'dsssl #t))
                 body-node))))))))))


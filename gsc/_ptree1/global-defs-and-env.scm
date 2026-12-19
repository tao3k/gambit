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
  (let ((code (source-code source)))
    (let* ((descr (env-lookup-macro env (source-code (car code))))
           (expander (**macro-descr-expander descr)))
      (sourcify-deep
       (if (**macro-descr-def-syntax? descr)
           (expander source)
           (apply expander (cdr (source->expression source))))
       source))))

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
    (if (not (var-expr? var env))
      (pt-syntax-error var "Identifier expected"))
    (new-set source env
      (env-lookup-var env (source-code var) var)
      (pt (caddr code) env 'true))))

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

(define (parameter-name parm)
  (vector-ref parm 0))

(define (parameter-source parm)
  (vector-ref parm 1))

(define (parameter-default-source parm)
  (vector-ref parm 2))

(define (extract-parameters param-list env)

  (define (parm-expected-err source)
    (pt-syntax-error source "Identifier expected"))

  (define (parm-or-default-binding-expected-err source)
    (pt-syntax-error source "Parameter must be an identifier or default binding"))

  (define (duplicate-parm-err source)
    (pt-syntax-error source "Duplicate parameter in parameter list"))

  (define (duplicate-rest-parm-err source)
    (pt-syntax-error source "Duplicate rest parameter in parameter list"))

  (define (rest-parm-expected-err source)
    (pt-syntax-error source "#!rest must be followed by a parameter"))

  (define (rest-parm-must-be-last-err source)
    (pt-syntax-error source "Rest parameter must be last"))

  (define (default-binding-err source)
    (pt-syntax-error source "Ill-formed default binding"))

  (define (optional-illegal-err source)
    (pt-syntax-error source "Ill-placed #!optional"))

  (define (key-illegal-err source)
    (pt-syntax-error source "Ill-placed #!key"))

  (define (key-expected-err source)
    (pt-syntax-error source "#!key expected after rest parameter"))

  (define (default-binding-illegal-err source)
    (pt-syntax-error source "Ill-placed default binding"))

  (let loop ((lst param-list)
             (rev-required-parms '())
             (rev-optional-parms #f)
             (rest-parm #f)
             (rev-key-parms #f)
             (state 1)) ; 1 = required parms or #!optional/#!rest/#!key
                        ; 2 = optional parms or #!rest/#!key
                        ; 3 = #!key
                        ; 4 = key parms (or #!rest if rest-parm=#f)

    (define (done rest-parm2)
      (vector (reverse rev-required-parms)
              (and rev-optional-parms (reverse rev-optional-parms))
              rest-parm2
              (and rest-parm (= state 4))
              (if (or (not rev-key-parms)
                      (and (null? rev-key-parms) (not rest-parm2)))
                #f
                (reverse rev-key-parms))))

    (define (parm-exists? parm lst)
      (and lst
           (not (null? lst))
           (or (eq? parm (vector-ref (car lst) 0))
               (parm-exists? parm (cdr lst)))))

    (define (check-if-duplicate parm parm-source)
      (if (or (parm-exists? parm rev-required-parms)
              (parm-exists? parm rev-optional-parms)
              (and rest-parm (eq? parm (vector-ref rest-parm 0)))
              (parm-exists? parm rev-key-parms))
        (duplicate-parm-err parm-source)))

    (cond ((null? lst)
           (done rest-parm))
          ((pair? lst)
           (let* ((parm-source (car lst))
                  (parm (source-code parm-source)))
             (cond ((optional-object? parm)
                    (if (not (= state 1))
                      (optional-illegal-err parm-source))
                    (loop (cdr lst)
                          rev-required-parms
                          '()
                          rest-parm
                          rev-key-parms
                          2))
                   ((rest-object? parm)
                    (if rest-parm
                      (duplicate-rest-parm-err parm-source))
                    (if (pair? (cdr lst))
                      (let* ((parm-source (cadr lst))
                             (parm (source-code parm-source)))
                        (if (bindable-var? parm-source env)
                          (begin
                            (check-if-duplicate parm parm-source)
                            (if (= state 4)
                              (if (null? (cddr lst))
                                (done (vector parm parm-source))
                                (rest-parm-must-be-last-err parm-source))
                              (loop (cddr lst)
                                    rev-required-parms
                                    rev-optional-parms
                                    (vector parm parm-source)
                                    rev-key-parms
                                    3)))
                          (parm-expected-err parm-source)))
                      (rest-parm-expected-err parm-source)))
                   ((key-object? parm)
                    (if (= state 4)
                      (key-illegal-err parm-source))
                    (loop (cdr lst)
                          rev-required-parms
                          rev-optional-parms
                          rest-parm
                          '()
                          4))
                   ((= state 3)
                    (key-expected-err parm-source))
                   ((bindable-var? parm-source env)
                    (check-if-duplicate parm parm-source)
                    (case state
                      ((1)
                       (loop (cdr lst)
                             (cons (vector parm parm-source)
                                   rev-required-parms)
                             rev-optional-parms
                             rest-parm
                             rev-key-parms
                             state))
                      ((2)
                       (loop (cdr lst)
                             rev-required-parms
                             (cons (vector parm parm-source #f)
                                   rev-optional-parms)
                             rest-parm
                             rev-key-parms
                             state))
                      (else
                       (loop (cdr lst)
                             rev-required-parms
                             rev-optional-parms
                             rest-parm
                             (cons (vector parm parm-source #f)
                                   rev-key-parms)
                             state))))
                   ((pair? parm)
                    (if (not (or (= state 2) (= state 4)))
                      (default-binding-illegal-err parm-source))
                    (let ((length (proper-length parm)))
                      (if (not (eqv? length 2))
                        (default-binding-err parm-source)))
                    (let* ((parm-source (car parm))
                           (val-source (cadr parm))
                           (parm (source-code parm-source)))
                      (if (bindable-var? parm-source env)
                        (begin
                          (check-if-duplicate parm parm-source)
                          (case state
                            ((2)
                             (loop (cdr lst)
                                   rev-required-parms
                                   (cons (vector parm parm-source val-source)
                                         rev-optional-parms)
                                   rest-parm
                                   rev-key-parms
                                   state))
                            (else
                             (loop (cdr lst)
                                   rev-required-parms
                                   rev-optional-parms
                                   rest-parm
                                   (cons (vector parm parm-source val-source)
                                         rev-key-parms)
                                   state))))
                        (parm-expected-err parm-source))))
                   (else
                    (if (not (= state 1))
                      (parm-or-default-binding-expected-err parm-source)
                      (parm-expected-err parm-source))))))
          (else
           (let* ((parm-source lst)
                  (parm (source-code parm-source)))
             (if (bindable-var? parm-source env)
               (begin
                 (if rest-parm
                   (duplicate-rest-parm-err parm-source))
                 (check-if-duplicate parm parm-source)
                 (done (vector parm parm-source)))
               (parm-expected-err parm-source)))))))

(define (source->parms source)
  (let ((x (source-code source)))
    (if (or (pair? x) (null? x)) x source)))

(define (pt-body source body env use)

  (define (extract-defs defs non-defs exprs env cont)
    (cond ((null? exprs)
           (cont defs
                 non-defs
                 env))
          ((not (null? non-defs))
           (extract-defs defs
                         (cons (vector (car exprs) env)
                               non-defs)
                         (cdr exprs)
                         env
                         cont))
          ((macro-expr? (car exprs) env)
           (extract-defs defs
                         non-defs
                         (cons (macro-expand (car exprs) env)
                               (cdr exprs))
                         env
                         cont))
          ((**begin-cmd-or-expr? (car exprs) env)
           (extract-defs defs
                         non-defs
                         (append (begin-body (car exprs))
                                 (cdr exprs))
                         env
                         cont))
          ((**define-expr? (car exprs) env)
           (let* ((var-source (definition-name (car exprs) env))
                  (var (source-code var-source))
                  (v (env-define-var env var var-source)))
             (extract-defs (cons (vector v
                                         (lambda ()
                                           (pt (definition-value (car exprs))
                                               env
                                               'true)))
                                 defs)
                           non-defs
                           (cdr exprs)
                           env
                           cont)))
          ((**define-values-expr? (car exprs) env)
           (let* ((formals-src (define-values-formals (car exprs)))
                  (body-src (define-values-body (car exprs))))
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
                            (env-define-var env var var-source)))
                        vars-source)
                   body-src
                   env
                   (lambda (env cont)
                     (let ((values-var
                            (new-temp-variable body-src 'values-temp)))
                       (cont values-var
                             (env-frame env (list values-var)))))
                   (lambda (bind-values-var bind-normal-vars)
                     (let ((bind-vars
                            (if bind-values-var
                                (cons bind-values-var bind-normal-vars)
                                bind-normal-vars)))
                       (extract-defs (append (reverse bind-vars) defs)
                                     non-defs
                                     (cdr exprs)
                                     env
                                     cont)))))))))
          ((or (**define-macro-expr? (car exprs) env)
               (**define-syntax-expr? (car exprs) env))
           (extract-defs defs
                         non-defs
                         (cdr exprs)
                         (add-macro (car exprs) env)
                         cont))
          ((**include-expr? (car exprs) env)
           (if *ptree-port*
             (display "  " *ptree-port*))
           (let ((x (include-expr->source (car exprs) *ptree-port*)))
             (if *ptree-port*
               (newline *ptree-port*))
             (extract-defs defs
                           non-defs
                           (cons x (cdr exprs))
                           env
                           cont)))
          ((**declare-expr? (car exprs) env)
           (extract-defs defs
                         non-defs
                         (cdr exprs)
                         (add-declarations (car exprs) env)
                         cont))
          ((**namespace-expr? (car exprs) env)
           (extract-defs defs
                         non-defs
                         (cdr exprs)
                         (add-namespace (car exprs) env)
                         cont))
          ((**declare-scope-expr? (car exprs) env)
           (let ((save (env-decl-ref env)))
             (extract-defs defs
                           non-defs
                           (declare-scope-body (car exprs))
                           env
                           (lambda (defs non-defs env)
                             (extract-defs defs
                                           non-defs
                                           (cdr exprs)
                                           (env-decl-set env save)
                                           cont)))))
          ((**namespace-scope-expr? (car exprs) env)
           (let ((save (env-namespace-ref env)))
             (extract-defs defs
                           non-defs
                           (namespace-scope-body (car exprs))
                           env
                           (lambda (defs non-defs env)
                             (extract-defs defs
                                           non-defs
                                           (cdr exprs)
                                           (env-namespace-set env save)
                                           cont)))))
          ((**macro-scope-expr? (car exprs) env)
           (let ((save (env-macros-ref env)))
             (extract-defs defs
                           non-defs
                           (macro-scope-body (car exprs))
                           env
                           (lambda (defs non-defs env)
                             (extract-defs defs
                                           non-defs
                                           (cdr exprs)
                                           (env-macros-set env save)
                                           cont)))))
          ((**c-declare-expr? (car exprs) env)
           (let ((body (source-code (c-declaration-body (car exprs)))))
             (add-c-decl body)
             (extract-defs defs
                           non-defs
                           (cdr exprs)
                           env
                           cont)))
          ((**c-initialize-expr? (car exprs) env)
           (let ((body (source-code (c-initialization-body (car exprs)))))
             (add-c-init body)
             (extract-defs defs
                           non-defs
                           (cdr exprs)
                           env
                           cont)))
          (else
           (extract-defs defs
                         (cons (vector (car exprs) env)
                               non-defs)
                         (cdr exprs)
                         env
                         cont))))

  (extract-defs '()
                '()
                body
                (env-frame env '())
                (lambda (defs non-defs env)
                  (cond ((null? non-defs)
                         (pt-syntax-error
                          source
                          "Body must contain at least one expression"))
                        ((null? defs)
                         (pt-non-def-sequence source
                                              (reverse non-defs)
                                              use))
                        (else
                         (let loop ((lst defs)
                                    (vars '())
                                    (vals '()))
                           (if (pair? lst)
                               (let* ((var-gen-val (car lst))
                                      (var (vector-ref var-gen-val 0))
                                      (gen-val (vector-ref var-gen-val 1)))
                                 (loop (cdr lst)
                                       (cons var vars)
                                       (cons (gen-val) vals)))
                               (pt-recursive-let
                                 source
                                 vars
                                 vals
                                 (lambda ()
                                   (pt-non-def-sequence source
                                                        (reverse non-defs)
                                                        use))
                                 env
                                 use
                                 #t))))))))


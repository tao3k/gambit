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

(define (pt-non-def-sequence source seq use)
  (let* ((first (car seq))
         (val (vector-ref first 0))
         (env (vector-ref first 1)))
    (if (length? seq 1)
        (pt val env use)
        (new-seq source env
          (pt val env 'none)
          (pt-non-def-sequence source (cdr seq) use)))))

(define (pt-sequence source seq env use)
  (cond ;; ((length? seq 0)
        ;; ;; treat empty sequence as constant evaluating to the void object
        ;; (new-cst source env void-object))
        ((length? seq 1)
         (pt (car seq) env use))
        (else
         (new-seq source env
           (pt (car seq) env 'none)
           (pt-sequence source (cdr seq) env use)))))

(define (pt-if source env use)
  (let ((code (source-code source)))
    (new-tst source env
      (pt (cadr code) env 'pred)
      (pt (caddr code) env use)
      (if (length? code 3)
        (new-cst source env void-object)
        (pt (cadddr code) env use)))))

(define (pt-cond source env use)
  (pt-cond-clauses
   source
   env
   use
   (cdr (source-code source))
   (lambda (source env)
     (new-cst source env void-object))))

(define (pt-cond-clauses source env use clauses fallthrough)
  (if (length? clauses 0)
      (fallthrough source env)
      (let* ((clause-source (car clauses))
             (clause (source-code clause-source)))
        (cond ((eq? (source-code (car clause)) else-sym)
               (pt-sequence clause-source (cdr clause) env use))
              ((length? clause 1)
               (new-disj clause-source env
                         (pt (car clause) env (if (eq? use 'true) 'true 'pred))
                         (pt-cond-clauses source env use (cdr clauses) fallthrough)))
              ((eq? (source-code (cadr clause)) =>-sym)
               (new-disj-call clause-source env
                              (pt (car clause) env 'true)
                              (pt (caddr clause) env 'true)
                              (pt-cond-clauses source env use (cdr clauses) fallthrough)))
              (else
               (new-tst clause-source env
                        (pt (car clause) env 'pred)
                        (pt-sequence clause-source (cdr clause) env use)
                        (pt-cond-clauses source env use (cdr clauses) fallthrough)))))))

(define (pt-cond-clauses-else? clauses)
  (if (length? clauses 0)
      #f
      (let* ((clause-source (car clauses))
             (clause (source-code clause-source)))
        (cond ((eq? (source-code (car clause)) else-sym)
               #t)
              (else
               (pt-cond-clauses-else? (cdr clauses)))))))

(define (pt-and source env use)

  (define (pt-exprs exprs)
    (cond ((length? exprs 0)
           (new-cst source env #t))
          ((length? exprs 1)
           (pt (car exprs) env use))
          (else
           (new-conj (car exprs) env
             (pt (car exprs) env (if (eq? use 'true) 'true 'pred))
             (pt-exprs (cdr exprs))))))

  (pt-exprs (cdr (source-code source))))

(define (pt-or source env use)

  (define (pt-exprs exprs)
    (cond ((length? exprs 0)
           (new-cst source env false-object))
          ((length? exprs 1)
           (pt (car exprs) env use))
          (else
           (new-disj (car exprs) env
             (pt (car exprs) env (if (eq? use 'true) 'true 'pred))
             (pt-exprs (cdr exprs))))))

  (pt-exprs (cdr (source-code source))))

(define (pt-case source env use)
  (let ((code (source-code source))
        (temp (new-temp-variable source 'case-temp)))

    (define (pt-clauses clauses)
      (if (length? clauses 0)
        (new-cst source env void-object)
        (let* ((clause-source (car clauses))
               (clause (source-code clause-source)))

          (define (pt-inlined-memv constants)
            (let ((test
                    (new-call*
                      clause-source
                      (add-not-safe env)
                      (new-ref-extended-bindings clause-source **eqv?-sym env)
                      (list (new-ref clause-source env
                              temp)
                            (new-cst (car clause) env
                              (car constants))))))
              (if (null? (cdr constants))
                test
                (new-disj clause-source env
                  test
                  (pt-inlined-memv (cdr constants))))))


          (if (eq? (source-code (car clause)) else-sym)
            (pt-sequence clause-source (cdr clause) env use)
            (new-tst clause-source env
              (pt-inlined-memv (source->expression (car clause)))
              (pt-sequence clause-source (cdr clause) env use)
              (pt-clauses (cdr clauses)))))))

    (new-call* source env
      (new-prc source env #f #f (list temp) '() #f #f
        (pt-clauses (cddr code)))
      (list (pt (cadr code) env 'true)))))

(define (pt-let source env use)
  (let ((code (source-code source)))
    (if (bindable-var? (cadr code) env)
      (let* ((self
              (list (new-variable (cadr code))))
             (bindings
              (map source-code (source-code (caddr code))))
             (vars
              (new-variables (map car bindings)))
             (vals
              (map (lambda (x) (pt (cadr x) env 'true)) bindings))
             (inner-env1
              (env-frame env vars))
             (inner-env2
              (env-frame inner-env1 self))
             (self-proc
              (list (new-prc source inner-env1
                      #f
                      #f
                      vars
                      '()
                      #f
                      #f
                      (pt-body source (cdddr code) inner-env2 use)))))
        (set-prc-names! self self-proc)
        (set-prc-names! vars vals)
        (new-call* source env
          (new-prc source env #f #f self '() #f #f
            (new-call* source inner-env1
              (new-ref source inner-env1 (car self))
              vals))
          self-proc))
      (if (null? (source-code (cadr code)))
        (pt-body source (cddr code) env use)
        (let* ((bindings
                (map source-code (source-code (cadr code))))
               (vars
                (new-variables (map car bindings)))
               (vals
                (map (lambda (x) (pt (cadr x) env 'true)) bindings))
               (inner-env
                (env-frame env vars)))
          (set-prc-names! vars vals)
          (new-call* source env
            (new-prc source env
              #f
              #f
              vars
              '()
              #f
              #f
              (pt-body source (cddr code) inner-env use))
            vals))))))

(define (pt-let* source env use)
  (let ((code (source-code source)))

    (define (pt-bindings bindings env use)
      (if (null? bindings)
        (pt-body source (cddr code) env use)
        (let* ((binding-source
                (car bindings))
               (binding
                (source-code binding-source))
               (vars
                (list (new-variable (car binding))))
               (vals
                (list (pt (cadr binding) env 'true)))
               (inner-env
                (env-frame env vars)))
          (set-prc-names! vars vals)
          (new-call* binding-source env
            (new-prc binding-source env #f #f vars '() #f #f
              (pt-bindings (cdr bindings) inner-env use))
            vals))))

    (pt-bindings (source-code (cadr code)) env use)))

(define (pt-letrec source env use *?)
  (let* ((code
          (source-code source))
         (bindings
          (map source-code (source-code (cadr code))))
         (vars*
          (new-variables (map car bindings)))
         (env*
          (env-frame env vars*)))
    (pt-recursive-let
      source
      vars*
      (map (lambda (x) (pt (cadr x) env* 'true)) bindings)
      (lambda () (pt-body source (cddr code) env* use))
      env*
      use
      *?)))


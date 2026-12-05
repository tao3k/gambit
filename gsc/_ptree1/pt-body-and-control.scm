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
                                         (definition-value (car exprs))
                                         env)
                                 defs)
                           non-defs
                           (cdr exprs)
                           env
                           cont)))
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
           (let ((body (c-declaration-body (car exprs))))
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
                               (let* ((var-val-env (car lst))
                                      (var (vector-ref var-val-env 0))
                                      (val (vector-ref var-val-env 1))
                                      (env (vector-ref var-val-env 2)))
                                 (loop (cdr lst)
                                       (cons var vars)
                                       (cons (pt val env 'true) vals)))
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

(define (pt-recursive-let source vars vals body env use *?)

  (define vars-vals (pair-up vars vals))

  (define (val-of var)
    (cdr (assq var vars-vals)))

  (define (dependency-graph)
    (let ((var-set (list->varset vars)))
      (let loop ((vars-vals vars-vals)
                 (must-precede-vars (varset-empty))
                 (dgraph '()))
        (if (pair? vars-vals)

            (let* ((var-val (car vars-vals))
                   (var (car var-val))
                   (val (cdr var-val))
                   (deps (varset-intersection
                          var-set
                          (bound-free-variables val))))
              (if (and *? ;; must preserve evaluation order?
                       (not (side-effects-impossible? val)))

                  (loop (cdr vars-vals)
                        (varset-adjoin must-precede-vars var)
                        (cons (make-gnode var
                                          (varset-union deps
                                                        must-precede-vars))
                              dgraph))

                  (loop (cdr vars-vals)
                        must-precede-vars
                        (cons (make-gnode var
                                          deps)
                              dgraph))))

            dgraph))))

  (define (bind-in-order order)
    (if (null? order)

      (body)

      ; get vars to be bound and vars to be assigned

      (let* ((vars (car order))
             (vars-set (list->varset vars)))
        (let loop1 ((rvars (reverse vars))
                    (vars-b '())
                    (vals-b '())
                    (vars-a '())
                    (vals-a '()))
          (if (not (null? rvars))

            (let* ((var (car rvars))
                   (val (val-of var)))
              (if (or (prc? val)
                      (not (varset-intersects? (bound-free-variables val)
                                               vars-set)))
                (loop1 (cdr rvars)
                       (cons var vars-b)
                       (cons val vals-b)
                       vars-a
                       vals-a)
                (loop1 (cdr rvars)
                       vars-b
                       vals-b
                       (cons var vars-a)
                       (cons val vals-a))))

            (let* ((result1
                     (let loop2 ((vars vars-a)
                                 (vals vals-a))
                       (if (not (null? vars))

                         (let* ((var (car vars))
                                (val (car vals)))
                           (new-seq source env
                             (new-set source env var val)
                             (loop2 (cdr vars)
                                    (cdr vals))))

                         (bind-in-order (cdr order)))))

                   (result2
                     (if (null? vars-b)
                       result1
                       (new-call* source env
                         (new-prc source env
                           #f
                           #f
                           vars-b
                           '()
                           #f
                           #f
                           result1)
                         vals-b)))

                   (result3
                     (if (null? vars-a)
                       result2
                       (new-call* source env
                         (new-prc source env
                           #f
                           #f
                           vars-a
                           '()
                           #f
                           #f
                           result2)
                         (map (lambda (var)
                                (new-cst source env
                                  void-object))
                              vars-a)))))

              result3))))))

  (set-prc-names! vars vals)

  (let ((order
         (map varset->list
              (topological-sort
               (transitive-closure
                (dependency-graph))))))
    (bind-in-order order)))

(define (pt-begin source env use)
  (pt-sequence source (begin-body source) env use))

(define (pt-do source env use)
  (let* ((code
          (source-code source))
         (loop
          (new-temp-variable source 'do-temp))
         (bindings
          (map source-code (source-code (cadr code))))
         (vars
          (new-variables (map car bindings)))
         (init
          (map (lambda (x) (pt (cadr x) env 'true)) bindings))
         (inner-env1
          (env-frame env (list loop)))
         (inner-env2
          (env-frame inner-env1 vars))
         (step
          (map (lambda (x)
                 (pt (if (length? x 2) (car x) (caddr x)) inner-env2 'true))
               bindings))
         (exit
          (source-code (caddr code))))
    (set-prc-names! vars init)
    (new-call* source env
      (new-prc source env #f #f (list loop) '() #f #f
        (new-call* source inner-env1
          (new-ref source inner-env1
            loop)
          init))
      (list
        (new-prc source env #f #f vars '() #f #f
          (new-tst source inner-env2
            (pt (car exit) inner-env2 'pred)
            (if (length? exit 1)
              (new-cst (caddr code) inner-env2 void-object)
              (pt-sequence (caddr code) (cdr exit) inner-env2 use))
            (if (length? code 3)
              (new-call* source inner-env2
                (new-ref source inner-env2 loop)
                step)
              (new-seq source inner-env2
                (pt-sequence source (cdddr code) inner-env2 'none)
                (new-call* source inner-env2
                  (new-ref source inner-env2
                    loop)
                  step)))))))))

(define (pt-guard source env use r7rs-guard?)
  (let* ((code (source-code source))
         (var-and-clauses (source-code (cadr code)))
         (clauses (cdr var-and-clauses))
         (extra-handler-parms
          (if (and r7rs-guard? (not (pt-cond-clauses-else? clauses)))
              (list (new-temp-variable source 'reraise-cont))
              '()))
         (exc-var
          (new-variable (car var-and-clauses)))
         (handler-parms
          (cons exc-var extra-handler-parms))
         (env-catcher
          (env-frame env handler-parms))
         (body-ptree
          (pt-cond-clauses
           source
           env-catcher
           use
           clauses
           (lambda (source env)
             (new-call* source (add-not-safe env)
               (new-ref-extended-bindings
                source
                (if (null? extra-handler-parms)
                    **raise-sym
                    **r7rs-reraise-sym)
                env)
               (map (lambda (v) (new-ref source env v)) handler-parms)))))
         (handler-ptree
          (new-prc source env #f #f handler-parms '() #f #f
            body-ptree))
         (thunk-ptree
          (new-prc source env #f #f '() '() #f #f
            (pt-sequence source (cddr code) env use))))
    (new-call* source (add-not-safe env)
      (new-ref-extended-bindings
       source
       (if (null? extra-handler-parms)
           **with-exception-catcher-sym
           **r7rs-with-exception-catcher-sym)
       env)
      (list handler-ptree
            thunk-ptree))))

(define (pt-combination source env use)
  (let* ((code (source-code source))
         (oper (pt (car code) env 'true)))
    (new-call* source env
      oper
      (map (lambda (x) (pt x env 'true)) (cdr code)))))

(define (pt-delay source env use)
  (let ((code (source-code source)))
    (new-call* source (add-not-safe env)
      (new-ref-extended-bindings source **make-delay-promise-sym env)
      (list (new-prc source env #f #f '() '() #f #f
              (pt (cadr code) env 'true))))))

(define (pt-future source env use)
  (let ((code (source-code source)))
    (new-fut source env
      (pt (cadr code) env 'true))))

;; Expression identification predicates and syntax checking.


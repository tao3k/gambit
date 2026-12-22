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

            (reverse dgraph)))))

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
         (cycle-tolerant-topological-sort (dependency-graph))))
    (bind-in-order order)))

(define (pt-let-values source env use *?)
  (let* ((code (source-code source))
         (all-bindings (extract-bindings source (cadr code) 'list *? env)))

    (define (pt-bindings bindings env use)
      (if (null? bindings)

          (pt-body source
                   (cddr code)
                   (if *?
                       env
                       (env-frame env
                                  (apply append
                                         (map (lambda (binding)
                                                (cdr (car binding)))
                                              all-bindings))))
                   use)

          (let* ((binding (car bindings))
                 (pattern-and-vars (car binding))
                 (pattern (car pattern-and-vars))
                 (vars (cdr pattern-and-vars))
                 (val (cdr binding)))
            (gen-bind-multiple
             pattern
             vars
             val
             env
             (lambda (env cont)
               (let ((values-var
                      (new-temp-variable val 'values-temp)))
                 (cont values-var
                       (env-frame env (list values-var)))))
             (lambda (bind-values-var bind-normal-vars)

               (define (inner env3)
                 (pt-bindings (cdr bindings) (if *? env3 env) use))

               (define (gen-bind-normal env2)
                 (if (pair? bind-normal-vars)
                     (let* ((normal-vars
                             (map (lambda (mb) (vector-ref mb 0))
                                  bind-normal-vars))
                            (normal-vals
                             (map (lambda (mb) ((vector-ref mb 1)))
                                  bind-normal-vars)))
                       (new-call* val env2
                         (new-prc val env2 #f #f normal-vars '() #f #f
                           (inner (env-frame env2 normal-vars)))
                         normal-vals))
                     (inner env2)))

               (define (gen-bind-values env1)
                 (let* ((values-var (vector-ref bind-values-var 0))
                        (values-vars (list values-var)))
                   (new-call* val env1
                     (new-prc val env1 #f #f values-vars '() #f #f
                       (gen-bind-normal (env-frame env1 values-vars)))
                     (list ((vector-ref bind-values-var 1))))))

               (if bind-values-var
                   (gen-bind-values env)
                   (gen-bind-normal env)))))))

    (pt-bindings all-bindings env use)))

(define (gen-bind-multiple pattern vars val env new-temp-var cont)

  (define (gen-values val env gen-check)
    (if (and gen-check (safe? env))
        (let* ((values-var (new-temp-variable val 'values-temp))
               (inner-env (env-frame env (list values-var))))
          (new-call* val env
            (new-prc val env #f #f (list values-var) '() #f #f
              (new-seq val inner-env
                (gen-check values-var inner-env)
                (new-ref val inner-env values-var)))
            (list (pt val env 'true))))
        (pt val env 'true)))

  (cond ((< pattern 0)

         (cond ((= pattern -1)
                (cont
                 #f
                 (list
                  (vector
                   (car vars)
                   (lambda ()
                     (gen-call-prim-notsafe val env
                       **values->list-sym
                       (list (gen-values val env #f))))))))

               ((= pattern -2)
                (new-temp-var
                 env
                 (lambda (values-var env2)
                   (cont
                    (vector
                     values-var
                     (lambda ()
                       (gen-values
                        val
                        env
                        (lambda (values-var2 env3)
                          (new-conj val env3
                            (gen-call-prim-notsafe val env3
                              **values?-sym
                              (list (new-ref val env3 values-var2)))
                            (new-conj val env3
                              (gen-call-prim-notsafe val env3
                                **fx=-sym
                                (list (gen-call-prim-notsafe val env3
                                        **values-length-sym
                                        (list (new-ref val env3 values-var2)))
                                      (new-cst val env3 0)))
                              (gen-call-prim-notsafe val env3
                                **raise-wrong-number-of-values-exception-sym
                                (list (new-ref val env3 values-var2)))))))))
                    (list
                     (vector
                      (car vars)
                      (lambda ()
                        (new-tst val env2
                          (gen-call-prim-notsafe val env2
                            **values?-sym
                            (list (new-ref val env2 values-var)))
                          (gen-call-prim-notsafe val env2
                            **values-ref-sym
                            (list (new-ref val env2 values-var)
                                  (new-cst val env2 0)))
                          (new-ref val env2 values-var))))
                     (vector
                      (cadr vars)
                      (lambda ()
                        (new-tst val env2
                          (gen-call-prim-notsafe val env2
                            **values?-sym
                            (list (new-ref val env2 values-var)))
                          (gen-call-prim-notsafe val env2
                            **values->list-sym
                            (list (new-ref val env2 values-var)
                                  (new-cst val env2 1)))
                          (new-cst val env2 '())))))))))

               (else
                (new-temp-var
                 env
                 (lambda (values-var env2)
                   (let ((n (length vars)))
                     (cont
                      (vector
                       values-var
                       (lambda ()
                         (gen-values
                          val
                          env
                          (lambda (values-var2 env3)
                            (new-disj val env3
                              (new-conj val env3
                                (gen-call-prim-notsafe val env3
                                  **values?-sym
                                  (list (new-ref val env3 values-var2)))
                                (gen-call-prim-notsafe val env3
                                  **fx>=-sym
                                  (list (gen-call-prim-notsafe val env3
                                          **values-length-sym
                                          (list (new-ref val env3 values-var2)))
                                        (new-cst val env3 (- -1 pattern)))))
                              (gen-call-prim-notsafe val env3
                                **raise-wrong-number-of-values-exception-sym
                                (list (new-ref val env3 values-var2))))))))
                      (map-index (lambda (var i)
                                   (vector
                                    var
                                    (lambda ()
                                      (gen-call-prim-notsafe val env2
                                        (if (= i (- n 1))
                                            **values->list-sym
                                            **values-ref-sym)
                                        (list (new-ref val env2 values-var)
                                              (new-cst val env2 i))))))
                                 vars))))))))

        ((= pattern 1)
         (cont
          #f
          (list
           (vector
            (car vars)
            (lambda ()
              (gen-values
               val
               env
               (lambda (values-var2 env2)
                 (new-conj val env2
                   (gen-call-prim-notsafe val env2
                     **values?-sym
                     (list (new-ref val env2 values-var2)))
                   (gen-call-prim-notsafe val env2
                     **raise-wrong-number-of-values-exception-sym
                     (list (new-ref val env2 values-var2)))))))))))

        (else
         (new-temp-var
          env
          (lambda (values-var env2)
            (cont
             (vector
              values-var
              (lambda ()
                (gen-values
                 val
                 env
                 (lambda (values-var2 env3)
                   (new-disj val env3
                     (new-conj val env3
                       (gen-call-prim-notsafe val env3
                         **values?-sym
                         (list (new-ref val env3 values-var2)))
                       (gen-call-prim-notsafe val env3
                         **fx=-sym
                         (list (gen-call-prim-notsafe val env3
                                 **values-length-sym
                                 (list (new-ref val env3 values-var2)))
                               (new-cst val env3 pattern))))
                     (gen-call-prim-notsafe val env3
                       **raise-wrong-number-of-values-exception-sym
                       (list (new-ref val env3 values-var2))))))))
             (map-index (lambda (var i)
                          (vector
                           var
                           (lambda ()
                             (gen-call-prim-notsafe val env2
                               **values-ref-sym
                               (list (new-ref val env2 values-var)
                                     (new-cst val env2 i))))))
                        vars)))))))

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

(define (self-eval-expr? source env)
  (let ((code (source-code source)))
    (self-evaluating? code)))

(define (self-evaluating? code)
  (or (number? code)
      (string? code)
      (char? code)
      (keyword-object? code)
      (false-object? code)
      (eq? code #t)
      (end-of-file-object? code)
      (void-object? code)
      (unbound1-object? code)
      (unbound2-object? code)
      (optional-object? code)
      (key-object? code)
      (rest-object? code)
      (missing-argument-object? code)
;;      (body-object? code)
      (vector-object? code)
      (u8vect? code)
      (s8vect? code)
      (u16vect? code)
      (s16vect? code)
      (u32vect? code)
      (s32vect? code)
      (u64vect? code)
      (s64vect? code)
      (f32vect? code)
      (f64vect? code)
      ))

(define (**quote-expr? source env)
  (match **quote-sym 2 source env))

(define (**quasiquote-expr? source env)
  (match **quasiquote-sym 2 source env))

(define (quasiquote-expr? source)
  (match quasiquote-sym 2 source #f))

(define (unquote-expr? source)
  (match unquote-sym 2 source #f))

(define (unquote-splicing-expr? source)
  (match unquote-splicing-sym 2 source #f))

(define (var-expr? source env)
  (let ((code (source-code source)))
    (and (symbol-object? code)
         (not-macro source env code))))

(define (not-macro source env name)
  (if (env-lookup-macro env name)
    (pt-syntax-error source "Macro name can't be used as a variable:" name)
    #t))

(define (bindable-var? source env)
  (let ((code (source-code source)))
    (symbol-object? code)))

(define (**set!-expr? source env)
  (match **set!-sym 3 source env))

(define (**lambda-expr? source env)
  (match **lambda-sym -3 source env))

(define (lambda-expr? source env)
  (match lambda-sym -3 source env))

(define (**if-expr? source env)
  (and (match **if-sym -3 source env)
       (or (<= (length (source-code source)) 4)
           (ill-formed-special-form source))))

(define (**cond-expr? source env)
  (and (match **cond-sym -2 source env)
       (proper-cond/guard-clauses? source (cdr (source-code source)) 'cond)))

(define (**and-expr? source env)
  (match **and-sym -1 source env))

(define (**or-expr? source env)
  (match **or-sym -1 source env))

(define (**case-expr? source env)
  (and (match **case-sym -3 source env)
       (proper-case-clauses? source)))

(define (**let-expr? source env)
  (and (match **let-sym -3 source env)
       (let ((code (source-code source)))
         (if (bindable-var? (cadr code) env)
           (and (proper-bindings? (caddr code) #t env)
                (or (> (length code) 3)
                    (ill-formed-special-form source)))
           (proper-bindings? (cadr code) #t env)))))

(define (**let*-expr? source env)
  (and (match **let*-sym -3 source env)
       (proper-bindings? (cadr (source-code source)) #f env)))

(define (**letrec-expr? source env)
  (and (match **letrec-sym -3 source env)
       (proper-bindings? (cadr (source-code source)) #t env)))

(define (**letrec*-expr? source env)
  (and (match **letrec*-sym -3 source env)
       (proper-bindings? (cadr (source-code source)) #t env)))

(define (**let-values-expr? source env)
  (match **let-values-sym -3 source env))

(define (**let*-values-expr? source env)
  (match **let*-values-sym -3 source env))

(define (**do-expr? source env)
  (and (match **do-sym -3 source env)
       (proper-do-bindings? source env)
       (proper-do-exit? source)))

(define (**guard-expr? source env)
  (and (match **guard-sym -3 source env)
       (proper-guard? source env 'guard)))

(define (**r7rs-guard-expr? source env)
  (and (match **r7rs-guard-sym -3 source env)
       (proper-guard? source env 'r7rs-guard)))

(define (proper-guard? source env form-name)
  (let* ((var-and-clauses (source-code (cadr (source-code source))))
         (length (proper-length var-and-clauses)))
    (if (not (and length (>= length 2)))
        (pt-syntax-error
         source
         (string-append
          "Ill-formed '"
          (symbol->string form-name)
          "' clause"))
        (let ((var (car var-and-clauses)))
          (if (bindable-var? var env)
              (proper-cond/guard-clauses? source (cdr var-and-clauses) form-name)
              (pt-syntax-error
               var
               "Identifier expected"))))))

(define (combination-expr? source env)
  (let ((code (source-code source)))
    (and (pair? code)
         (let ((length (proper-length code)))
           (if length
             (or (> length 0)
                 (pt-syntax-error source "Ill-formed procedure call"))
             (pt-syntax-error source "Ill-formed procedure call"))))))

(define (**delay-expr? source env)
  (and (not (eq? (scheme-dialect env) ieee-scheme-sym))
       (match **delay-sym 2 source env)))

(define (**future-expr? source env)
  (and (eq? (scheme-dialect env) multilisp-sym)
       (match **future-sym 2 source env)))

(define (macro-expr? source env)
  (let ((code (source-code source)))
    (and (pair? code)
         (symbol-object? (source-code (car code)))
         (let ((descr (env-lookup-macro env (source-code (car code)))))
           (and descr
                (let ((len (proper-length code)))
                  (if len
                    (let ((size (**macro-descr-size descr)))
                      (or (if (> size 0) (= len size) (>= len (- size)))
                          (ill-formed-special-form source)))
                    (ill-formed-special-form source))))))))

(define (**begin-cmd-or-expr? source env)
  (match **begin-sym -1 source env))

(define (**begin-expr? source env)
  (match **begin-sym -2 source env))


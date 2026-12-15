;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; Dialect info.

(define (standard-proc-obj proc name env)
  (and proc
       (standard-procedure?
        proc
        (standard-binding? name env)
        (extended-binding? name env)
        (scheme-dialect env))
       proc))

(define (standard-procedure? proc std? ext? dialect)
  (let ((standard (proc-obj-standard proc)))
    (if (eq? standard 'extended)
      ext?
      (and std?
           (or (eq? standard 'ieee)
               (and (not (eq? dialect ieee-scheme-sym))
                    (or (eq? standard 'r4rs)
                        (and (not (eq? dialect r4rs-scheme-sym))
                             (or (eq? standard 'r5rs)
                                 (not (eq? dialect r5rs-scheme-sym)))))))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; (parse-program program env module-ref proc) returns a (non-empty)
;; list of parse trees, one for each top-level expression in the program.
;; An artificial reference of the constant #f is added to the program
;; if it is otherwise empty.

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
               (let ((body (c-declaration-body source)))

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


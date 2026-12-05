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

(define (**define-expr? source env)
  (match **define-sym -2 source env))

(define (**define-macro-expr? source env)
  (match **define-macro-sym -3 source env))

(define (**define-syntax-expr? source env)
  (match **define-syntax-sym 3 source env))

(define (**include-expr? source env)
  (and (match **include-sym 2 source env)
       (let ((filename (cadr (source-code source))))
         (if (not (string? (source-code filename)))
           (pt-syntax-error filename "Filename expected"))
         #t)))

(define (**declare-expr? source env)
  (match **declare-sym -1 source env))

(define (**namespace-expr? source env)
  (match **namespace-sym -1 source env))

(define (**declare-scope-expr? source env)
  (match **declare-scope-sym -1 source env))

(define (declare-scope-body source)
  (cdr (source-code source)))

(define (**namespace-scope-expr? source env)
  (match **namespace-scope-sym -1 source env))

(define (namespace-scope-body source)
  (cdr (source-code source)))

(define (**macro-scope-expr? source env)
  (match **macro-scope-sym -1 source env))

(define (macro-scope-body source)
  (cdr (source-code source)))

(define (match head size source env)
  (let ((code (source-code source)))

    (define (check name)
      (and (eq? name head)
           (let ((length (proper-length code)))
             (if length
                 (or (if (> size 0) (= length size) (>= length (- size)))
                     (ill-formed-special-form source))
                 (ill-formed-special-form source)))))

    (and (pair? code)
         (let ((first (source-code (car code))))
           (and (symbol? first)
                (if env
                    (env-lookup
                     env
                     first
                     #f
                     (lambda (env name x)
                       (and (not x)
                            (check name))))
                    (check first)))))))

(define (ill-formed-special-form source)
  (pt-syntax-error
   source
   "Ill-formed special form:"
   (let* ((code (source-code source))
          (head (source-code (car code)))
          (name (symbol->string head))
          (len (string-length name)))
     (if (and (< 2 len)
              (char=? #\# (string-ref name 0))
              (char=? #\# (string-ref name 1)))
         (string->symbol (substring name 2 len))
         head))))

(define (proper-length l)
  (define (length l n)
    (cond ((pair? l) (length (cdr l) (+ n 1)))
          ((null? l) n)
          (else      #f)))
  (length l 0))

(define (definition-name source env)
  (let* ((code (source-code source))
         (head-source (car code))
         (head (source-code head-source))
         (pattern-source (cadr code))
         (pattern (source-code pattern-source))
         (len (proper-length code)))
    (if (not (cond ((and (eq? head **define-sym)
                         (not (pair? pattern)))
                    (or (= len 2)
                        (= len 3)))
                   ((or (eq? head **define-syntax-sym)
                        (and (eq? head **define-macro-sym)
                             (not (pair? pattern))))
                    (= len 3))
                   (else
                    (>= len 3))))
      (ill-formed-special-form source))
    (let* ((name-source
            (if (and (not (eq? head **define-syntax-sym))
                     (pair? pattern))
              (car pattern)
              pattern-source))
           (name
            (source-code name-source)))
      (if (not (symbol-object? name))
        (pt-syntax-error name-source "Identifier expected"))
      name-source)))

(define (definition-value source)
  (let ((code (source-code source))
        (loc (source-locat source)))
    (cond ((pair? (source-code (cadr code)))
           (make-source
             (cons (make-source **lambda-sym loc)
                   (cons (parms->source (cdr (source-code (cadr code))) loc)
                         (cddr code)))
             loc))
          ((null? (cddr code))
           (make-source
             (list (make-source **quote-sym loc)
                   (make-source void-object loc))
             loc))
          (else
           (caddr code)))))

(define (parms->source parms loc)
  (if (or (pair? parms) (null? parms))
    (make-source parms loc)
    parms))

(define (proper-cond/guard-clauses? source clauses form-name)

  (define (proper-clauses clauses)
    (or (null? clauses)
        (let* ((clause-source (car clauses))
               (clause (source-code clause-source))
               (length (proper-length clause)))
          (if length
            (if (>= length 1)
              (if (eq? (source-code (car clause)) else-sym)
                (cond ((= length 1)
                       (pt-syntax-error
                        clause-source
                        (string-append
                         "Else clause in '"
                         (symbol->string form-name)
                         "' must have a body")))
                      ((not (null? (cdr clauses)))
                       (pt-syntax-error
                        clause-source
                        (string-append
                         "Else clause in '"
                         (symbol->string form-name)
                         "' must be last")))
                      (else
                       (proper-clauses (cdr clauses))))
                (if (and (>= length 2)
                         (eq? (source-code (cadr clause)) =>-sym)
                         (not (= length 3)))
                  (pt-syntax-error
                    (cadr clause)
                    "'=>' must be followed by a single expression")
                  (proper-clauses (cdr clauses))))
              (pt-syntax-error
               clause-source
               (string-append
                "Ill-formed '"
                (symbol->string form-name)
                "' clause")))
            (pt-syntax-error
             clause-source
             (string-append
              "Ill-formed '"
              (symbol->string form-name)
              "' clause"))))))

  (proper-clauses clauses))

(define (proper-case-clauses? source)

  (define (proper-case-clauses clauses)
    (or (null? clauses)
        (let* ((clause-source (car clauses))
               (clause (source-code clause-source))
               (length (proper-length clause)))
          (if length
            (if (>= length 2)
              (if (eq? (source-code (car clause)) else-sym)
                (if (not (null? (cdr clauses)))
                  (pt-syntax-error
                    clause-source
                    "Else clause in 'case' must be last")
                  (proper-case-clauses (cdr clauses)))
                (begin
                  (proper-selector-list? (car clause))
                  (proper-case-clauses (cdr clauses))))
              (pt-syntax-error
                clause-source
                "A 'case' clause must have a selector list and a body"))
            (pt-syntax-error clause-source "Ill-formed 'case' clause")))))

  (proper-case-clauses (cddr (source-code source))))

(define (proper-selector-list? source)
  (let* ((code (source-code source))
         (length (proper-length code)))
    (if length
      (or (>= length 1)
          (pt-syntax-error
            source
            "Selector list must contain at least one element"))
      (pt-syntax-error source "Ill-formed selector list"))))

(define (proper-bindings? bindings check-dupl? env)

  (define (proper-bindings l seen)
    (cond ((pair? l)
           (let* ((binding-source (car l))
                  (binding (source-code binding-source)))
             (if (eqv? (proper-length binding) 2)
               (let ((var (car binding)))
                 (if (bindable-var? var env)
                   (if (and check-dupl? (memq (source-code var) seen))
                     (pt-syntax-error var "Duplicate variable in bindings")
                     (proper-bindings (cdr l)
                                      (cons (source-code var) seen)))
                   (pt-syntax-error var "Identifier expected")))
               (pt-syntax-error binding-source "Ill-formed binding"))))
          ((null? l)
           #t)
          (else
           (pt-syntax-error bindings "Ill-formed binding list"))))

   (proper-bindings (source-code bindings) '()))

(define (extract-bindings src bindings-src binding-style allow-dups? env)

  ;; binding-style can be:
  ;;
  ;; #f     simple var-value syntax e.g. (let ((a X) (b Y)) ...)
  ;; #t     variables in a sequence e.g. (let ((a b c X) (d Y)) ...)
  ;; list   variables in a list e.g. (let-values (((a b c) X) ((d . e) Y)) ...)
  ;; step   variable + value + optional step e.g. (do ((i 0 (+ i 1))) ...)

  (define (ill-formed-binding-list)
    (pt-syntax-error src "Ill-formed binding list"))

  (define (duplicate-variable-binding src)
    (pt-syntax-error src "Duplicate variable binding"))

  (define (variable src)
    (if (not (bindable-var? src env))
        (pt-syntax-error src "Identifier expected")))

  (let loop1 ((lst1 (source-code bindings-src))
              (rev-bindings '())
              (seen '()))

    (cond ((null? lst1)
           (reverse rev-bindings))

          ((pair? lst1)
           (let* ((binding-src
                   (sourcify (car lst1) src))
                  (binding
                   (source-code binding-src))
                  (len-binding
                   (proper-length binding)))

             (cond ((eq? binding-style 'step)
                    (case len-binding
                      ((2 3)
                       (let* ((var-src
                               (sourcify (car binding) binding-src))
                              (var
                               (source-code var-src)))
                         (variable var-src)
                         (if (memq var seen)
                             (duplicate-variable-binding var-src)
                             (loop1 (cdr lst1)
                                    (cons (cons var (cdr binding))
                                          rev-bindings)
                                    (cons var seen)))))
                      (else
                       (ill-formed-binding-list))))

                   ((eq? binding-style 'list)
                    (if (eqv? 2 len-binding)
                        (let* ((vars-src
                                (sourcify (car binding) binding-src))
                               (vars
                                (source-code vars-src)))
                          (if (or (pair? vars)
                                  (null? vars))
                              (let loop2 ((lst2 vars)
                                          (n 0)
                                          (rev-vars '())
                                          (seen (if allow-dups? '() seen)))
                                (cond ((null? lst2)
                                       (loop1 (cdr lst1)
                                              (cons
                                               (cons
                                                (cons n
                                                      (reverse rev-vars))
                                                (cadr binding))
                                               rev-bindings)
                                              seen))
                                      ((pair? lst2)
                                       (let* ((var-src
                                               (sourcify (car lst2)
                                                         vars-src))
                                              (var
                                               (source-code var-src))
                                              (rest
                                               (cdr lst2)))
                                         (variable var-src)
                                         (if (memq var seen)
                                             (duplicate-variable-binding
                                              var-src)
                                             (loop2 rest
                                                    (+ n 1)
                                                    (cons var rev-vars)
                                                    (cons var seen)))))
                                      (else
                                       (let* ((var-src
                                               (sourcify lst2 binding-src))
                                              (var
                                               (source-code var-src)))
                                         (variable var-src)
                                         (if (memq var seen)
                                             (duplicate-variable-binding
                                              var-src)
                                             (loop1 (cdr lst1)
                                                    (cons
                                                     (cons
                                                      (cons (- -1 n)
                                                            (reverse
                                                             (cons var
                                                                   rev-vars)))
                                                      (cadr binding))
                                                     rev-bindings)
                                                    (cons var seen)))))))
                              (let* ((var-src
                                      vars-src)
                                     (var
                                      (source-code var-src)))
                                (variable var-src)
                                (if (memq var seen)
                                    (duplicate-variable-binding
                                     var-src)
                                    (loop1 (cdr lst1)
                                           (cons
                                            (cons
                                             (cons -1
                                                   (list var))
                                             (cadr binding))
                                            rev-bindings)
                                           (cons var seen))))))
                        (ill-formed-binding-list)))

                   (else
                    (if (if binding-style
                            (and len-binding (>= len-binding 2))
                            (eqv? 2 len-binding))
                        (let loop3 ((lst2 binding)
                                    (n 0)
                                    (rev-vars '())
                                    (seen (if allow-dups? '() seen)))
                          (if (not (pair? lst2))
                              (ill-formed-binding-list)
                              (let ((first-src
                                     (sourcify (car lst2) binding-src))
                                    (rest
                                     (cdr lst2)))
                                (if (null? rest)
                                    (if (or (not (eq? binding-style #f))
                                            (and (pair? rev-vars)
                                                 (null? (cdr rev-vars))))
                                        (loop1 (cdr lst1)
                                               (cons
                                                (cons
                                                 (cons n
                                                       (reverse rev-vars))
                                                 first-src)
                                                rev-bindings)
                                               seen)
                                        (ill-formed-binding-list))
                                    (let ((first
                                           (source-code first-src)))
                                      (variable first-src)
                                      (if (memq first seen)
                                          (duplicate-variable-binding first-src)
                                          (loop3 rest
                                                 (+ n 1)
                                                 (cons first rev-vars)
                                                 (cons first seen))))))))
                        (ill-formed-binding-list))))))

          (else
           (ill-formed-binding-list)))))

(define (proper-do-bindings? source env)
  (let ((bindings (cadr (source-code source))))

    (define (proper-bindings l seen)
      (cond ((pair? l)
             (let* ((binding-source (car l))
                    (binding (source-code binding-source))
                    (length (proper-length binding)))
               (if (or (eqv? length 2) (eqv? length 3))
                 (let ((var (car binding)))
                   (if (bindable-var? var env)
                     (if (memq (source-code var) seen)
                       (pt-syntax-error var "Duplicate variable in bindings")
                       (proper-bindings (cdr l)
                                        (cons (source-code var) seen)))
                     (pt-syntax-error
                       var
                       "Identifier expected")))
                 (pt-syntax-error binding-source "Ill-formed binding"))))
            ((null? l)
             #t)
            (else
             (pt-syntax-error bindings "Ill-formed binding list"))))

     (proper-bindings (source-code bindings) '())))

(define (proper-do-exit? source)
  (let* ((exit-source (caddr (source-code source)))
         (exit (source-code exit-source))
         (length (proper-length exit)))
    (if (and length (> length 0))
      #t
      (pt-syntax-error exit-source "Ill-formed exit clause"))))

(define (begin-body source)
  (cdr (source-code source)))

(define (length? l n)
  (cond ((null? l) (= n 0))
        ((> n 0)   (length? (cdr l) (- n 1)))
        (else      #f)))


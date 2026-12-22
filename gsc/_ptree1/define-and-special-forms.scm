(define (**define-expr? source env)
  (match **define-sym -2 source env))

(define (**define-values-expr? source env)
  (match **define-values-sym 3 source env))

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

(define (define-values-formals source)
  (let ((code (source-code source)))
    (cadr code)))

(define (define-values-body source)
  (let ((code (source-code source)))
    (caddr code)))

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
                                    (cons (cons (new-variable var-src)
                                                (cdr binding))
                                          rev-bindings)
                                    (cons var
                                          seen)))))
                      (else
                       (ill-formed-binding-list))))

                   ((eq? binding-style 'list)
                    (if (eqv? 2 len-binding)

                        (let ((formals-src
                               (sourcify (car binding) binding-src)))
                          (extract-values-formals
                           formals-src
                           env
                           (if allow-dups? '() seen)
                           (lambda (pattern-and-vars seen2)
                             (loop1 (cdr lst1)
                                    (cons
                                     (cons (cons (car pattern-and-vars)
                                                 (map new-variable
                                                      (cdr pattern-and-vars)))
                                           (cadr binding))
                                     rev-bindings)
                                    seen2))))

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
                                                 (cons (new-variable first-src)
                                                       rev-vars)
                                                 (cons first
                                                       seen))))))))
                        (ill-formed-binding-list))))))

          (else
           (ill-formed-binding-list)))))

(define (extract-values-formals formals-src env seen cont)

  (define (duplicate-variable-binding src)
    (pt-syntax-error src "Duplicate variable binding"))

  (define (variable src)
    (if (not (bindable-var? src env))
        (pt-syntax-error src "Identifier expected")))

  (let ((formals
         (source-code formals-src)))
    (if (or (pair? formals)
            (null? formals))

        (let loop ((lst formals)
                   (n 0)
                   (rev-vars '())
                   (seen seen))
          (cond ((null? lst)
                 (cont (cons n
                             (reverse rev-vars))
                       seen))
                ((pair? lst)
                 (let* ((var-src
                         (sourcify (car lst)
                                   formals-src))
                        (var
                         (source-code var-src))
                        (rest
                         (cdr lst)))
                   (variable var-src)
                   (if (memq var seen)
                       (duplicate-variable-binding
                        var-src)
                       (loop rest
                             (+ n 1)
                             (cons var-src
                                   rev-vars)
                             (cons var
                                   seen)))))
                (else
                 (let* ((var-src
                         (sourcify lst formals-src))
                        (var
                         (source-code var-src)))
                   (variable var-src)
                   (if (memq var seen)
                       (duplicate-variable-binding
                        var-src)
                       (cont (cons (- -1 n)
                                   (reverse
                                    (cons var-src
                                          rev-vars)))
                             (cons var
                                   seen)))))))

        (let* ((var-src
                formals-src)
               (var
                (source-code var-src)))
          (variable var-src)
          (if (memq var seen)
              (duplicate-variable-binding
               var-src)
              (cont (cons -1
                          (list var-src))
                    (cons var
                          seen)))))))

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

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; Declaration handling:
;; --------------------

;; A declaration has the form: (##declare <item1> <item2> ...)
;;
;; an <item> can be one of 6 types:
;;
;; - flag declaration           : (<id>)
;; - parameterized declaration  : (<id> <parameter>)
;; - boolean declaration        : (<id>)  or  (not <id>)
;; - namable declaration        : (<id> <name>...)
;; - namable boolean declaration: (<id> <name>...)  or  (not <id> <name>...)

(define (transform-declaration source)
  (let ((code (source-code source)))
    (if (not (pair? code))
      (pt-syntax-error source "Ill-formed declaration")
      (let* ((pos (not (eq? (source-code (car code)) not-sym)))
             (x (if pos code (cdr code))))
        (if (not (pair? x))
          (pt-syntax-error source "Ill-formed declaration")
          (let* ((id-source (car x))
                 (id (source-code id-source)))

            (cond ((not (symbol-object? id))
                   (pt-syntax-error
                     id-source
                     "Declaration name must be an identifier"))

                  ((assq id flag-declarations)
                   =>
                   (lambda (decl)
                     (cond ((not pos)
                            (pt-syntax-error
                             id-source
                             "Declaration can't be negated"))
                           ((null? (cdr x))
                            (flag-decl
                             source
                             (cdr decl)
                             id))
                           (else
                            (pt-syntax-error source
                                             "Ill-formed declaration")))))

                  ((assq id parameterized-declarations)
                   =>
                   (lambda (decl)
                     (cond ((not pos)
                            (pt-syntax-error
                             id-source
                             "Declaration can't be negated"))
                           ((eqv? (proper-length x) 2)
                            (let ((parm (source->expression (cadr x)))
                                  (allow-boolean (cdr decl)))
                              (if (or (and (boolean? parm) allow-boolean)
                                      (and (integer? parm) (exact? parm)))
                                  (parameterized-decl source id parm)
                                  (pt-syntax-error
                                   source
                                   (if allow-boolean
                                       "Exact integer or boolean expected"
                                       "Exact integer expected")))))
                           (else
                            (pt-syntax-error source
                                             "Ill-formed declaration")))))

                  ((memq id boolean-declarations)
                   (if (null? (cdr x))
                     (boolean-decl source id pos)
                     (pt-syntax-error source "Ill-formed declaration")))

                  ((assq id namable-declarations)
                   =>
                   (lambda (decl)
                     (cond ((not pos)
                            (pt-syntax-error
                             id-source
                             "Declaration can't be negated"))
                           (else
                            (namable-decl
                             source
                             (cdr decl)
                             id
                             (extract-names source (cdr x)))))))

                  ((memq id namable-boolean-declarations)
                   (namable-boolean-decl
                     source
                     id
                     pos
                     (extract-names source (cdr x))))

                  ((eq? id zero-gc-sig-sym)
                   (cond ((not pos)
                          (pt-syntax-error
                           id-source
                           "Declaration can't be negated"))
                         ((null? (cdr x))
                          (pt-syntax-error
                           source
                           "zero-gc-sig requires at least one signature"))
                         (else
                          (cons zero-gc-sig-sym
                                (map parse-zero-gc-sig-entry
                                     (cdr x))))))

                  ((eq? id zero-gc-struct-sym)
                   (cond ((not pos)
                          (pt-syntax-error
                           id-source
                           "Declaration can't be negated"))
                         ((null? (cdr x))
                          (pt-syntax-error
                           source
                           "zero-gc-struct requires at least one struct definition"))
                         (else
                          (cons zero-gc-struct-sym
                                (map parse-zero-gc-struct-entry
                                     (cdr x))))))

                  ((eq? id zero-gc-bare-import-sym)
                   (cond ((not pos)
                          (pt-syntax-error
                           id-source
                           "Declaration can't be negated"))
                         ((null? (cdr x))
                          (pt-syntax-error
                           source
                           "zero-gc-bare-import requires at least one header path"))
                         (else
                          (cons zero-gc-bare-import-sym
                                (map (lambda (h-src)
                                       (let ((h (source-code h-src)))
                                         (if (string? h)
                                             h
                                             (pt-syntax-error h-src "String header path expected"))))
                                     (cdr x))))))

                  ((eq? id zero-gc-const-sym)
                   (cond ((not pos)
                          (pt-syntax-error
                           id-source
                           "Declaration can't be negated"))
                         ((null? (cdr x))
                          (pt-syntax-error
                           source
                           "zero-gc-const requires at least one (name type) entry"))
                         (else
                          (cons zero-gc-const-sym
                                (map parse-zero-gc-const-entry
                                     (cdr x))))))

                  ((eq? id zero-gc-disjoint-sym)
                   (cond ((not pos)
                          (pt-syntax-error
                           id-source
                           "Declaration can't be negated"))
                         ((null? (cdr x))
                          (pt-syntax-error
                           source
                           "zero-gc-disjoint requires at least one (fn p1 p2 ...) entry"))
                         (else
                          (cons zero-gc-disjoint-sym
                                (map parse-zero-gc-disjoint-entry
                                     (cdr x))))))

                  ((eq? id zero-gc-max-stack-sym)
                   (cond ((not pos)
                          (pt-syntax-error
                           id-source
                           "Declaration can't be negated"))
                         ((or (null? (cdr x)) (pair? (cddr x)))
                          (pt-syntax-error
                           source
                           "zero-gc-max-stack requires exactly one positive byte limit"))
                         (else
                          (let ((lim (source-code (cadr x))))
                            (if (and (integer? lim) (exact? lim) (> lim 0))
                                (cons zero-gc-max-stack-sym lim)
                                (pt-syntax-error
                                 (cadr x)
                                 "Positive exact integer byte limit expected"))))))

                  (else
                   (pt-syntax-error id-source "Unknown declaration")))))))))

(define (extract-names source lst)

  (define (extract lst)
    (cond ((pair? lst)
           (let* ((name-source (car lst))
                  (name (source-code name-source)))
             (if (symbol-object? name)
               (cons name (extract (cdr lst)))
               (pt-syntax-error name-source "Identifier expected"))))
          ((null? lst)
           '())
          (else
           (pt-syntax-error source "Ill-formed declaration"))))

  (extract lst))

(define (add-declarations source env)
  (let loop ((lst (cdr (source-code source))) (env env))
    (if (pair? lst)
      (loop (cdr lst)
            (env-declare env (transform-declaration (car lst))))
      env)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; Namespace handling:
;; ------------------

(define (add-namespace source env)
  (let ((code (cdr (source-code source))))
    (let loop ((lst code) (env env))
      (if (pair? lst)
        (let* ((form-source (car lst))
               (form (source-code form-source)))
          (if (not (pair? form))
            (pt-syntax-error source "Ill-formed namespace")
            (let* ((space-source (car form))
                   (space (source-code space-source)))
              (cond ((not (string? space))
                     (pt-syntax-error source "Ill-formed namespace"))
                    ((not (namespace-valid? space))
                     (pt-syntax-error space-source "Illegal namespace"))
                    (else
                     (let ()

                       (define (extract lst)
                         (cond ((pair? lst)
                                (let* ((alias-source (car lst))
                                       (alias (source-code alias-source)))
                                  (if (not (or (symbol-object? alias)
                                               (and (pair? alias)
                                                    (pair? (cdr alias))
                                                    (null? (cddr alias))
                                                    (symbol-object?
                                                     (source-code (car alias)))
                                                    (symbol-object?
                                                     (source-code (cadr alias))))))
                                      (pt-syntax-error source "Ill-formed namespace")
                                      (cons (if (symbol-object? alias)
                                                (cons alias alias)
                                                (cons (source-code (car alias))
                                                      (source-code (cadr alias))))
                                            (extract (cdr lst))))))
                               ((null? lst)
                                '())
                               (else
                                (pt-syntax-error source "Ill-formed namespace"))))

                       (loop (cdr lst)
                             (env-namespace
                              env
                              (cons space (extract (cdr form)))))))))))
        env))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; Macro handling:
;; --------------

(define (add-macro source env)
  (let ((def-syntax? (**define-syntax-expr? source env)))

    (define (form-size parms)
      (let loop ((lst parms) (n 1))
        (cond ((pair? lst)
               (let ((parm (source-code (car lst))))
                 (if (or (optional-object? parm)
                         (key-object? parm)
                         (rest-object? parm))
                     (- n)
                     (loop (cdr lst)
                           (+ n 1)))))
              ((null? lst)
               n)
              (else
               (- n)))))

    (define (error-proc . msgs)
      (apply compiler-user-error
             (cons (source-locat source)
                   (cons "(in macro body)" msgs))))

    (define (make-descr var proc size)
      (let ((expander
             (scheme-global-eval (source->expression proc)
                                 error-proc)))
        (if (not (procedure? expander))
            (pt-syntax-error proc "Macro expander must be a procedure")
            (env-macro env
                       (source-code var)
                       (**make-macro-descr def-syntax? size expander proc)))))

    (let* ((var (definition-name source env))
           (proc (definition-value source)))
      (if def-syntax?
          (make-descr var
                      proc
                      -1)
          (if (or (**lambda-expr? proc #f) ;; check for ##lambda or lambda
                  (lambda-expr? proc #f))  ;; not sensitive to compile env
              (make-descr var
                          proc
                          (form-size
                           (source->parms (cadr (source-code proc)))))
              (pt-syntax-error proc "Macro value must be a lambda expression"))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (ptree.begin! info-port) ; initialize module
  (set! *ptree-port* info-port)
  (set! next-node-stamp (make-counter 0))
  (set! temp-variable-stamp (make-counter 0))
  '())

(define (ptree.end!) ; finalize module
  (set! next-node-stamp #f)
  (set! temp-variable-stamp #f)
  '())

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; Stuff local to the module:

(define *ptree-port* '())

;;;============================================================================

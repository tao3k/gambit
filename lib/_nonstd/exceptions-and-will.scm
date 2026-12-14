;;; Implementation of exceptions.

(implement-library-type-error-exception)

(define-prim (##raise-error-exception message parameters)
  (macro-raise
   (macro-make-error-exception
    message
    parameters)))

(implement-library-type-unbound-os-environment-variable-exception)

(define-prim (##raise-unbound-os-environment-variable-exception proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   #f
   #f
   #f
   (lambda (procedure arguments dummy1 dummy2 dummy3)
     (macro-raise
      (macro-make-unbound-os-environment-variable-exception
       procedure
       arguments)))))

;;;----------------------------------------------------------------------------

;;; Define type checking procedures.

(define-fail-check-type string-or-nonnegative-fixnum
  'string-or-nonnegative-fixnum)

(define-fail-check-type will
  'will)

(define-fail-check-type box
  'box)

;;;----------------------------------------------------------------------------

;;; Non-standard procedures and special forms

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (##deconstruct-call src size proc)
  (let* ((code (##source-strip src))
         (n (##proper-length code)))
    (if (or (##not n)
            (if (##fx< 0 size)
                (##not (##fx= n size))
                (##fx< n (##fx- 0 size))))
        (##raise-ill-formed-special-form src)
        (##apply proc (##cdr code)))))

(define-prim (##expand-source-template src template)
  (let ((locat (##source-locat src)))

    (define (expand template)
      (cond ((##source? template)
             template)
            ((##pair? template)
             (##make-source
              (expand-list template)
              locat))
            ((##vector? template)
             (##make-source
              (##list->vector (expand-list (##vector->list template)))
              locat))
            (else
             (##make-source
              template
              locat))))

    (define (expand-list template)
      (cond ((or (##source? template)
                 (##null? template))
             template)
            ((##pair? template)
             (##cons (expand (##car template))
                     (expand-list (##cdr template))))
            (else
             (##make-source
              template
              locat))))

    (expand template)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (##error message . parameters)
  (##raise-error-exception message parameters))

(define-prim (error message . parameters)
  (##raise-error-exception message parameters))

(define-prim (error-object? obj)
  (macro-error-exception? obj))

(define-prim (error-object-message err-obj)
  (macro-check-error-exception
    err-obj
    1
    (error-object-message err-obj)
    (macro-error-exception-message err-obj)))

(define-prim (error-object-irritants err-obj)
  (macro-check-error-exception
    err-obj
    1
    (error-object-irritants err-obj)
    (macro-error-exception-parameters err-obj)))

(define-runtime-syntax ##syntax-error
  (lambda (src)
    (##deconstruct-call
     src
     -2
     (lambda args
       (##apply ##raise-syntax-error
                (##cons src (##map ##desourcify args)))))))

(define-prim (##raise-syntax-error src message . args)
  (if (##string? message)
      (##apply ##raise-expression-parsing-exception
               (##cons message (##cons src args)))
      (##raise-ill-formed-special-form src)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##expand-supply-or-demand-module supply? src)
  (##deconstruct-call
   src
   2
   (lambda (sym-src)
     (let ((sym (##desourcify sym-src)))

       (if (##not (##symbol? sym))
           (##raise-ill-formed-special-form src))

       (if supply?
           (##compilation-supply-modules-add! sym)
           (##compilation-demand-modules-add! sym)))

     (##expand-source-template
      src
      `(##begin)))))

(define-runtime-syntax ##supply-module
  (lambda (src)
    (##expand-supply-or-demand-module #t src)))

(define-runtime-syntax ##demand-module
  (lambda (src)
    (##expand-supply-or-demand-module #f src)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##expand-meta-info src)
  (##deconstruct-call
   src
   -2
   (lambda (key-src . rest)
     (let ((key (##source-strip key-src)))
       (if (##not (##symbol? key))
           (##deconstruct-call src 1 ##list) ;; signal a syntax error
           (let ((attribs (##map ##desourcify rest)))
             (##for-each
              (lambda (attrib)
                (##compilation-meta-info-add! key attrib))
              attribs)
             (##expand-source-template
              src
              `(##begin))))))))

(define-runtime-syntax ##meta-info
  (lambda (src)
    (##expand-meta-info src)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-runtime-syntax ##parameterize
  (lambda (src)
    (##deconstruct-call
     src
     -2
     (lambda (bindings . body)
       (##expand-source-template
        src
        (##parameterize-build
         src
         bindings
         body))))))

(define-prim (##parameterize-build src bindings body)

  (define (build bindings rev-params-vals)
    (cond ((##pair? bindings)
           (let ((binding (##source-strip (##car bindings))))
             (##shape src (##sourcify binding src) 2)
             (let* ((param (##source-strip (##car binding)))
                    (val (##source-strip (##cadr binding))))
               (build (##cdr bindings)
                      (##cons (##cons (##cons (##gensym) param)
                                      (##cons (##gensym) val))
                              rev-params-vals)))))
          ((##null? bindings)
           (if (##null? rev-params-vals)
               (##cons 'let (##cons '() body))
               (let ((params-vals (##reverse rev-params-vals)))

                 (define (bind params-vals)
                   (if (##null? params-vals)
                       (##cons 'let (##cons '() body))
                       (let* ((param-val (##car params-vals))
                              (param (##car param-val))
                              (val (##cdr param-val)))
                         (##list '##parameterize1
                                 (##car param)
                                 (##car val)
                                 (##list 'lambda
                                         '()
                                         (bind (##cdr params-vals)))))))

                 (##list 'let
                         (let loop ((lst rev-params-vals) (bs '()))
                           (if (##null? lst)
                               bs
                               (let* ((param-val (##car lst))
                                      (param (##car param-val))
                                      (val (##cdr param-val)))
                                 (loop (##cdr lst)
                                       (##cons (##list (##car param)
                                                       (##cdr param))
                                               (##cons (##list (##car val)
                                                               (##cdr val))
                                                       bs))))))
                         (bind params-vals)))))
          (else
           (##raise-expression-parsing-exception
            'ill-formed-binding-list
            src))))

  (build (##source-strip bindings)
         '()))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-runtime-syntax ##this-source-file
  (lambda (src)
    (let ((path (##source-path src)))
      (if path
          (##make-source path (##source-locat src))
          (##raise-expression-parsing-exception
           'unknown-location
           src)))))

(define-runtime-syntax ##from-source-location
  (lambda (src)

    (define (syntax-err)
      (##raise-ill-formed-special-form src))

    (##deconstruct-call
     src
     3
     (lambda (location-src expr-src)
       (let ((loc (##desourcify location-src)))
         (if (##not (##pair? loc))
             (syntax-err)
             (let ((path
                    (let ((path (##car loc)))
                      (set! loc (##cdr loc))
                      path))
                   (start-line
                    (let ((start-line (if (##pair? loc) (##car loc) '())))
                      (if (##fixnum? start-line)
                          (begin
                            (set! loc (##cdr loc))
                            start-line)
                          1)))
                   (start-col
                    (let ((start-col (if (##pair? loc) (##car loc) '())))
                      (if (##fixnum? start-col)
                          (begin
                            (set! loc (##cdr loc))
                            start-col)
                          1)))
                   (end-line
                    (let ((end-line (if (##pair? loc) (##car loc) '())))
                      (if (##fixnum? end-line)
                          (begin
                            (set! loc (##cdr loc))
                            end-line)
                          #f)))
                   (end-col
                    (let ((end-col (if (##pair? loc) (##car loc) '())))
                      (if (##fixnum? end-col)
                          (begin
                            (set! loc (##cdr loc))
                            end-col)
                          #f)))
                   (deep?
                    (let ((deep? (if (##pair? loc) (##car loc) '())))
                      (if (##boolean? deep?)
                          (begin
                            (set! loc (##cdr loc))
                            deep?)
                          #f))))
               (if (and (##null? loc)
                        (##string? path)
                        (##fx> start-line 0)
                        (##fx> start-col 0))
                   (let* ((container
                           (##path->container path))
                          (start-filepos
                           (##make-filepos (##fx- start-line 1)
                                           (##fx- start-col 1)
                                           0)))

                     (define (done locat)
                       (##make-source
                        (if deep?
                            (##desourcify expr-src)
                            (##source-strip expr-src))
                        locat))

                     (cond ((and (##not end-line) (##not end-col))
                            (done
                             (##make-locat container start-filepos #f)))
                           ((and (##fixnum? end-line)
                                 (##fixnum? end-col)
                                 (##fx>= end-line start-line)
                                 (##fx> end-col
                                        (if (##fx= end-line start-line)
                                            start-col
                                            0)))
                            (let ((end-filepos
                                   (##make-filepos (##fx- end-line 1)
                                                   (##fx- end-col 1)
                                                   0)))
                              (done
                               (##make-locat container
                                             start-filepos
                                             end-filepos))))
                           (else
                            (syntax-err))))
                   (syntax-err)))))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-runtime-syntax ##cond-expand
  (lambda (src)
    (##deconstruct-call
     src
     -1
     (lambda clauses
       (##expand-source-template
        src
        (##cond-expand-build
         src
         clauses))))))

(define-prim (##cond-expand-build src clauses)

  (define (satisfied? feature-requirement)
    (cond ((##symbol? feature-requirement)
           (if (##member feature-requirement (##cond-expand-features))
               #t
               #f))
          ((##pair? feature-requirement)
           (let ((first (##source-strip (##car feature-requirement))))
             (cond ((##eq? first 'not)
                    (##shape src (##sourcify feature-requirement src) 2)
                    (##not (satisfied? (##source-strip (##cadr feature-requirement)))))
                   ((or (##eq? first 'and) (##eq? first 'or))
                    (##shape src (##sourcify feature-requirement src) -1)
                    (let loop ((lst (##cdr feature-requirement)))
                      (if (##pair? lst)
                          (let ((x (##source-strip (##car lst))))
                            (if (##eq? (satisfied? x) (##eq? first 'and))
                                (loop (##cdr lst))
                                (##not (##eq? first 'and))))
                          (##eq? first 'and))))
                   ((##eq? first 'library)
                    (##shape src (##sourcify feature-requirement src) 2)
                    (let* ((lib-src (##cadr feature-requirement))
                           (modref (##parse-module-ref lib-src)))
                      (if (##not modref)
                          (##raise-ill-formed-special-form src)
                          (##call-with-values
                           (lambda ()
                             (##find-mod-info src lib-src))
                           (lambda (mod-info module-ref)
                             (if (##not mod-info)
                                 #f
                                 (let ((port
                                        (##vector-ref mod-info 4)))
                                   (if port
                                       (##close-port port))
                                   #t)))))))
                   ((##eq? first 'compilation-target)
                    (let ((fr (##sourcify feature-requirement src)))
                      (##shape src fr -1)
                      (let ((ct (##compilation-target)))
                        (let loop ((lst (##cdr (##source-strip fr))))
                          (and (##pair? lst)
                               (let ((t (##desourcify (##car lst))))
                                 (or (if (##pair? t)
                                         (and (##pair? ct)
                                              (##null? (##cdr ct))
                                              (##null? (##cdr t))
                                              (let ((x (##car t)))
                                                (or (##eq? x '_)
                                                    (##eq? x (##car ct)))))
                                         (##eq? t ct))
                                     (loop (##cdr lst)))))))))
                   (else
                    (macro-raise
                     (macro-make-expression-parsing-exception
                      'ill-formed-cond-expand
                      src
                      '()))))))
          (else
           (macro-raise
            (macro-make-expression-parsing-exception
             'ill-formed-cond-expand
             src
             '())))))

  (define (build clauses)
    (if (##pair? clauses)
        (let ((clause (##source-strip (##car clauses))))
          (##shape src (##sourcify clause src) -1)
          (let ((feature-requirement (##source-strip (##car clause))))
            (if (or (and (##eq? feature-requirement 'else)
                         (##null? (##cdr clauses)))
                    (satisfied? feature-requirement))
                (##cons 'begin (##cdr clause))
                (build (##cdr clauses)))))
        (macro-raise
         (macro-make-expression-parsing-exception
          'unfulfilled-cond-expand
          src
          '()))))

  (build clauses))

(##define-macro (generate-cond-expand-features)

  (define gambits '(gambit GAMBIT Gambit))

  (define (split sym)
    (let* ((str (symbol->string sym))
           (len (string-length str))
           (x (memv #\- (string->list str)))
           (i (if x (- len (length x)) len)))
      (cons (substring str 0 i)
            (substring str i len))))

  (define (keep-disable/enable syms) ;; extract enable/disable features
    (let loop ((seen '()) (lst syms))
      (if (pair? lst)
          (loop (let* ((sym (car lst))
                       (x (split sym)))
                  (if (and (member (car x) '("enable" "disable"))
                           (not (assoc (cdr x) seen))) ;; keep most recent
                      (cons (cons (cdr x) sym) seen)
                      seen))
                (cdr lst))
          (reverse (map cdr seen)))))

  `'(;; propagate disable/enable features that are used for compilation
     ,@(keep-disable/enable (##cond-expand-features))
     ,@gambits
     srfi-0 SRFI-0
     srfi-4 SRFI-4
     srfi-6 SRFI-6
     srfi-8 SRFI-8
     srfi-9 SRFI-9
     srfi-16 SRFI-16
     srfi-18 SRFI-18
     srfi-21 SRFI-21
     srfi-22 SRFI-22
     srfi-23 SRFI-23
     srfi-27 SRFI-27
     srfi-30 SRFI-30
;;;     srfi-38 SRFI-38
     srfi-39 SRFI-39
     srfi-62 SRFI-62
     srfi-88 SRFI-88
;;;     srfi-89 SRFI-89
;;;     srfi-90 SRFI-90
;;;     srfi-91 SRFI-91
     srfi-193 SRFI-193

     exact-closed
     exact-complex
     ieee-float
     full-unicode
     ratios
     ))

(define ##cond-expand-features
  (##make-parameter (generate-cond-expand-features)))

(define (##add-cond-expand-features lst features)
  (let loop ((lst lst)
             (features features))
    (if (##pair? lst)
        (loop (##cdr lst)
              (let ((f (##car lst)))
                (if (##not (##symbol? f))
                    features
                    (##cons
                     f
                     (let ((s (##symbol->string f)))
                       (let ((e (##string-prefix-strip "enable-" s)))
                         (if e
                             (##remq (##string->symbol
                                      (##string-append "disable-" e))
                                     features)
                             (let ((d (##string-prefix-strip "disable-" s)))
                               (if d
                                   (##remq (##string->symbol
                                            (##string-append "enable-" d))
                                           features)
                                   features)))))))))
        features)))

(define-runtime-macro (define-cond-expand-feature . features)
  (##cond-expand-features
   (##add-cond-expand-features features
                               (##cond-expand-features)))
  `(##begin))

(define features
  ##cond-expand-features)

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-runtime-syntax ##case-lambda
  (lambda (src)

    (define (formals-count formals)
      (let loop ((lst formals) (n 0))
        (cond ((##pair? lst) (loop (##cdr lst) (##fx+ n 1)))
              ((##null? lst) n)
              (else          (##fx- -1 n)))))

    (define (gen-var)
      (##gensym))

    (define (gen-vars n)
      (if (##fx> n 0)
          (##cons (gen-var) (gen-vars (##fx- n 1)))
          '()))

    (define (gen-absent-obj)
      (##cons '##quote (##cons (macro-absent-obj) '())))

    (define (extended-bindings var)
      `(##let () (##declare (extended-bindings ,var)) ,var))

    (##shape src src -2)

    (let loop ((clauses (##cdr (##source-code src)))
               (rev-cases '()) ;; reverse list of cases
               (covered 0) ;; set of cases covered by clauses
               (req-param-count #f)
               (req-and-opt-param-count #f)
               (need-rest-param? #f))
      (if (##pair? clauses)
          (let* ((clause-src
                  (##sourcify (##car clauses) src))
                 (clause
                  (##source-code clause-src)))

            (##shape src clause-src -2)

            (let* ((formals
                    (##source-code (##sourcify (##car clause) src)))
                   (body
                    (##cdr clause))
                   (nparams
                    (formals-count formals))
                   (nparams*
                    (if (##fx< nparams 0)
                        (##fx- -1 nparams)
                        nparams))
                   (params-covered
                    (if (##fx< nparams 0)
                        (##arithmetic-shift -1 nparams*)
                        (##arithmetic-shift 1 nparams)))
                   (trigger
                    (##bitwise-and params-covered
                                   (##bitwise-not covered))))
              (if (##eqv? trigger 0)
                  (begin
                    ;; this case already covered by previous clauses
                    (loop (##cdr clauses)
                          rev-cases
                          covered
                          req-param-count
                          req-and-opt-param-count
                          need-rest-param?))
                  (begin
                    ;; this case not covered by previous clauses
                    (loop (##cdr clauses)
                          (##cons (##vector nparams '() formals body)
                                  rev-cases)
                          (##bitwise-ior trigger covered)
                          (if req-param-count
                              (##fxmin req-param-count nparams*)
                              nparams*)
                          (if req-and-opt-param-count
                              (##fxmax req-and-opt-param-count nparams*)
                              nparams*)
                          (or need-rest-param?
                              (##fx< nparams 0)))))))

          (let* ((cases
                  (##reverse rev-cases))
                 (req-params
                  (gen-vars req-param-count))
                 (opt-params
                  (gen-vars (##fx- req-and-opt-param-count
                                   req-param-count)))
                 (rest-param
                  (if need-rest-param?
                      (gen-var)
                      '()))
                 (params
                  (##list->vector
                   (##append req-params opt-params)))
                 (proc-var
                  (##gensym))
                 (need-proc-var?
                  #f))

            (define (find-case i)
              (let loop ((lst cases))
                (if (##pair? lst)
                    (let* ((c (##car lst))
                           (nparams (##vector-ref c 0)))
                      (if (if (##fx< nparams 0)
                              (##fx>= i (##fx- -1 nparams))
                              (##fx= i nparams))
                          c
                          (loop (##cdr lst))))
                    #f)))

            (define (flatten-formals formals)
              (cond ((##pair? formals)
                     (let* ((rest (##cdr formals))
                            (flat-rest (flatten-formals rest)))
                       (if (##eq? rest flat-rest)
                           formals
                           (##cons (##car formals)
                                   flat-rest))))
                    ((##null? formals)
                     formals)
                    (else
                     (##cons formals
                             '()))))

            (define (gen-branch i case-i)
              (let ((branch
                     `(#f ;; placeholder for lambda expression or variable
                       ,@(gen-arguments i case-i))))
                (##vector-set! case-i
                               1
                               (##cons branch (##vector-ref case-i 1)))
                branch))

            (define (gen-params i)
              (##vector->list
               (##subvector params 0 i)))

            (define (gen-arguments i case-i)
              (let ((nparams (##vector-ref case-i 0)))
                (if (##fx< nparams 0) ;; has rest parameter?
                    (let ((nreq (##fx- -1 nparams)))
                      (let loop ((j (##fx- (##fxmin req-and-opt-param-count i) 1))
                                 (rest-arg rest-param))
                        (if (##fx< j nreq)
                            (##append (##vector->list
                                       (##subvector params 0 nreq))
                                      (##list rest-arg))
                            (loop (##fx- j 1)
                                  `(,(extended-bindings '##cons)
                                    ,(##vector-ref params j)
                                    ,rest-arg)))))
                    (gen-params i))))

            (define (gen-dispatch i)
              (let* ((case-i (find-case i))
                     (nparams (if case-i (##vector-ref case-i 0) i)))
                (cond ((and (##fx< nparams 0) ;; case with rest parameter
                            (##fx>= i req-and-opt-param-count))
                       (gen-branch i case-i))
                      ((and (##not need-rest-param?)
                            (##fx= i req-and-opt-param-count))
                       (gen-branch i case-i))
                      (else
                       `(##if ,(if (##fx= i req-and-opt-param-count)
                                   `(,(extended-bindings '##null?)
                                     ,rest-param)
                                   `(,(extended-bindings '##eq?)
                                     ,(##vector-ref params i)
                                     ,(gen-absent-obj)))
                              ,(if case-i
                                   (gen-branch i case-i)
                                   (begin
                                     (set! need-proc-var? #t)
                                     `(,(extended-bindings '##raise-wrong-number-of-arguments-exception-nary)
                                       ,proc-var
                                       ,@(gen-params i))))
                              ,(gen-dispatch (##fx+ i 1)))))))

            (let ((dispatch (gen-dispatch req-param-count)))
              (let loop ((lst cases) (rev-defs '()))
                (if (##pair? lst)
                    (let* ((c (##car lst))
                           (calls (##vector-ref c 1)))
                      (if (##pair? calls)
                          (let* ((formals (##vector-ref c 2))
                                 (body (##vector-ref c 3))
                                 (branch
                                  `(##lambda ,(flatten-formals formals)
                                             ,@body)))
                            (if (##null? (##cdr calls))
                                (begin
                                  (##set-car! (##car calls) branch)
                                  (loop (##cdr lst)
                                        rev-defs))
                                (let ((var (gen-var)))
                                  (##for-each (lambda (x)
                                                (##set-car! x var))
                                              calls)
                                  (loop (##cdr lst)
                                        (##cons (##list var branch)
                                                rev-defs)))))
                          (loop (##cdr lst)
                                rev-defs)))
                    (let ((lambda-expr
                           `(##lambda
                             ,(##append
                               req-params
                               (if (##pair? opt-params)
                                   (##cons '#!optional
                                           (##append
                                            (##map (lambda (p)
                                                     (##cons
                                                      p
                                                      (##cons
                                                       (gen-absent-obj)
                                                       '())))
                                                   opt-params)
                                            rest-param))
                                   rest-param))
                             ,(if (##pair? rev-defs)
                                  `(##let ,(##reverse rev-defs)
                                          ,dispatch)
                                  dispatch))))
                      (##expand-source-template
                       src
                       (if need-proc-var?
                           `(##letrec ((,proc-var ,lambda-expr)) ,proc-var)
                           lambda-expr)))))))))))


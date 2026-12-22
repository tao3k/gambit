(define (##source->parms src)
  (let ((x (##source-code src)))
    (if (or (##pair? x) (##null? x)) x src)))

(define (##comp-body cte src tail? body)

  (define (internal-defs cte rev-vars rev-gen-vals body)

    (define (check-unique-variable name-src name)
      (##variable name-src)
      (if (##memq name rev-vars)
          (##raise-expression-parsing-exception
           'duplicate-variable-definition
           name-src))
      name)

    (if (##pair? body)

        (let* ((src (##sourcify (##car body) src))
               (code (##source-code src)))
          (if (##not (##pair? code))
              (internal-defs-done cte rev-vars rev-gen-vals body)
              (let* ((first-src (##sourcify (##car code) src))
                     (descr (##macro-lookup cte (##source-code first-src))))
                (if (vector? descr)
                    (internal-defs cte
                                   rev-vars
                                   rev-gen-vals
                                   (##cons
                                    (##macro-expand cte src descr)
                                    (##cdr body)))
                    (case descr
                      ((##begin)
                       (##shape src src -1)
                       (internal-defs cte
                                      rev-vars
                                      rev-gen-vals
                                      (##append (##cdr code) (##cdr body))))
                      ((##define)
                       (let* ((name-src (##definition-name src))
                              (name (##source-code name-src)))
                         (##variable name-src)
                         (if (##memq name rev-vars)
                             (##raise-expression-parsing-exception
                              'duplicate-variable-definition
                              name-src))
                         (let ((val (##definition-value src)))
                           (internal-defs cte
                                          (##cons name rev-vars)
                                          (##cons
                                           (lambda (cte)
                                             (##comp-subexpr cte (##sourcify val src) #f))
                                           rev-gen-vals)
                                          (##cdr body)))))
                      ((##define-values)
                       (let* ((names (##define-values-names src))
                              (pattern (##car names))
                              (vars-src (##cdr names))
                              (vals (##define-values-vals src))
                              (new-rev-vars
                               (##cons (macro-values-var)
                                       (##append-names-checking-duplicates
                                        rev-vars
                                        vars-src)))
                              (new-rev-gen-vals
                               (let loop ((rev-gen-vals
                                           rev-gen-vals)
                                          (lst
                                           vars-src))
                                 (if (##pair? lst)
                                     (let* ((var-src (##car lst))
                                            (last? (##null? (##cdr lst))))
                                       (loop (##cons
                                              (lambda (cte)
                                                (macro-gen ##gen-cst-no-step var-src
                                                  '#!unbound))
                                              rev-gen-vals)
                                             (##cdr lst)))
                                     (##cons
                                      (lambda (cte)
                                        (macro-gen ##gen-loc-def-vals src
                                          (##comp-subexpr cte vals #f)
                                          pattern
                                          (##fx+ 1 (##length rev-gen-vals))))
                                      rev-gen-vals)))))
                         (internal-defs cte
                                        new-rev-vars
                                        new-rev-gen-vals
                                        (##cdr body))))
                      ((##define-macro ##define-syntax)
                       (let* ((def-syntax? (##eq? descr '##define-syntax))
                              (name-src (##definition-name src))
                              (name (##source-code name-src))
                              (val (##definition-value src)))
                         (internal-defs (##cte-macro
                                         cte
                                         name
                                         (##macro-descr val def-syntax?))
                                        rev-vars
                                        rev-gen-vals
                                        (##cdr body))))
                      ((##include ##include-ci)
                       (##shape src src -2)
                       (internal-defs cte
                                      rev-vars
                                      rev-gen-vals
                                      (##cons
                                       (##include-file-as-a-begin-expr src)
                                       (##cdr body))))
                      ((##declare)
                       (##shape src src -1)
                       (internal-defs (##cte-process-declare cte src)
                                      rev-vars
                                      rev-gen-vals
                                      (##cdr body)))
                      ((##namespace)
                       (##shape src src -1)
                       (internal-defs (##cte-process-namespace cte src)
                                      rev-vars
                                      rev-gen-vals
                                      (##cdr body)))
;;                      ((##declare-scope)
;;                       (##shape src src -1)
;;                       ;;............
;;                       (internal-defs cte
;;                                      rev-vars
;;                                      rev-gen-vals
;;                                      (##cdr body)))
;;                      ((##namespace-scope)
;;                       (##shape src src -1)
;;                       ;;............
;;                       (internal-defs cte
;;                                      rev-vars
;;                                      rev-gen-vals
;;                                      (##cdr body)))
;;                      ((##macro-scope)
;;                       (##shape src src -1)
;;                       ;;............
;;                       (internal-defs cte
;;                                      rev-vars
;;                                      rev-gen-vals
;;                                      (##cdr body)))
                      (else
                       (internal-defs-done cte rev-vars rev-gen-vals body)))))))

        (##raise-expression-parsing-exception
         'empty-body
         src)))

  (define (internal-defs-done cte rev-vars rev-gen-vals body)
    (if (##pair? rev-vars)
        (let* ((vars
                (##reverse rev-vars))
               (gen-vals
                (##reverse rev-gen-vals))
               (new-cte
                (##cte-frame-i cte vars))
               (vals*
                (##map (lambda (gen-val)
                         (gen-val new-cte))
                       gen-vals))
               (body*
                (##comp-seq new-cte src tail? #t body)))
          (macro-gen ##gen-let src
            vars
            vals*
            body*
            '*))
        (##comp-seq cte src tail? #t body)))

  (internal-defs cte '() '() body))

(define (##definition-name src)
  (##shape src src -2)
  (let* ((code (##source-code src))
         (head-src (##sourcify (##car code) src))
         (head (##source-code head-src))
         (pattern-src (##sourcify (##cadr code) src))
         (pattern (##source-code pattern-src)))
    (##shape src
             src
             (cond ((and (##eq? head '##define)
                         (##not (##pair? pattern)))
                    (if (##not (##pair? (##cddr code)))
                        2
                        3))
                   ((or (##eq? head '##define-syntax)
                        (and (##eq? head '##define-macro)
                             (##not (##pair? pattern))))
                    3)
                   (else
                    -3)))
    (let* ((name-src
            (if (and (##not (##eq? head '##define-syntax))
                     (##pair? pattern))
                (##sourcify (##car pattern) src)
                pattern-src))
           (name
            (##source-code name-src)))
      (if (##not (##symbol? name))
          (##raise-expression-parsing-exception
           'id-expected
           name-src))
      name-src)))

(define (##definition-value src)
  (let* ((code (##source-code src))
         (pattern-src (##sourcify (##cadr code) src))
         (pattern (##source-code pattern-src))
         (locat (##source-locat src)))
    (cond ((##pair? pattern)
           (let ((parms (##cdr pattern)))
             (##make-source
              (##cons (##make-source '##lambda locat)
                      (##cons (if (##source? parms) ;; rest parameter?
                                  parms
                                  (##make-source parms locat))
                              (##cddr code)))
              locat)))
          ((##pair? (##cddr code))
           (##sourcify (##caddr code) src))
          (else
           (##make-source
            (##list (##make-source '##quote locat)
                    (##make-source (##void) locat))
            locat)))))

(define (##define-values-names src)
  (##shape src src 3)
  (let* ((code (##source-code src))
         (names-src (##sourcify (##cadr code) src))
         (names (##source-code names-src)))
    (if (or (##pair? names)
            (##null? names))
        (let loop ((lst names)
                   (rev-names '())
                   (pattern 0))
          (cond ((##pair? lst)
                 (let ((name-src (##car lst)))
                   (##variable name-src)
                   (loop (##cdr lst)
                         (##cons name-src rev-names)
                         (##fx+ pattern 1))))
                ((##null? lst)
                 (##cons pattern (##reverse rev-names)))
                (else
                 (##variable lst)
                 (##cons (##fx- -1 pattern)
                         (##reverse (##cons lst rev-names))))))
        (begin
          (##variable names-src)
          (##list -1 names-src)))))

(define (##define-values-vals src)
  (let ((code (##source-code src)))
    (##sourcify (##caddr code) src)))

(define (##append-names-checking-duplicates names names-src)
  (let loop ((names names) (lst names-src))
    (if (##pair? lst)
        (let* ((name-src (##car lst))
               (name (##source-code name-src)))
          (if (##memq name names)
              (##raise-expression-parsing-exception
               'duplicate-variable-definition
               name-src))
          (loop (##cons name names)
                (##cdr lst)))
        names)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-if cte src tail?)
  (##shape src src -3)
  (let* ((code (##source-code src))
         (pre-src (##sourcify (##cadr code) src))
         (con-src (##sourcify (##caddr code) src)))
    (if (##pair? (##cdddr code))
        (let ((alt-src (##sourcify (##cadddr code) src)))
          (##shape src src 4)
          (macro-gen ##gen-if3 src
            (##comp-subexpr cte pre-src #f)
            (##comp-subexpr cte con-src tail?)
            (##comp-subexpr cte alt-src tail?)))
        (begin
          (##shape src src 3)
          (macro-gen ##gen-if2 src
            (##comp-subexpr cte pre-src #f)
            (##comp-subexpr cte con-src tail?))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-cond cte src tail?)
  (##shape src src -2)
  (let* ((code (##source-code src))
         (clauses (##cdr code)))
    (##comp-cond-clauses
     cte
     src
     tail?
     clauses
     (lambda ()
       (macro-gen ##gen-cst-no-step src
         (##void))))))

(define (##comp-cond-clauses cte src tail? clauses inner)
  (if (##pair? clauses)
      (let* ((clause-src (##sourcify (##car clauses) src))
             (clause (##source-code clause-src)))
        (##shape src clause-src -1)
        (let* ((first-src (##sourcify (##car clause) clause-src))
               (first (##source-code first-src)))
          (cond ((##eq? first 'else)
                 (##shape src clause-src -2)
                 (if (##not (##null? (##cdr clauses)))
                     (##raise-expression-parsing-exception
                      'else-clause-not-last
                      clause-src))
                 (##comp-seq cte src tail? #t (##cdr clause)))
                ((##not (##pair? (##cdr clause)))
                 (macro-gen ##gen-cond-or src
                   (##comp-subexpr cte first-src #f)
                   (##comp-cond-clauses cte src tail? (##cdr clauses) inner)))
                (else
                 (let* ((second-src (##sourcify (##cadr clause) clause-src))
                        (second (##source-code second-src)))
                   (if (##eq? second '=>)
                       (begin
                         (##shape src clause-src 3)
                         (let ((third-src
                                (##sourcify (##caddr clause) clause-src)))
                           (macro-gen ##gen-cond-send src
                             (##comp-subexpr cte first-src #f)
                             (##comp-subexpr cte third-src #f)
                             (##comp-cond-clauses cte src tail? (##cdr clauses) inner))))
                       (macro-gen ##gen-cond-if src
                         (##comp-subexpr cte first-src #f)
                         (##comp-seq cte src tail? #t (##cdr clause))
                         (##comp-cond-clauses cte src tail? (##cdr clauses) inner))))))))
      (inner)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-guard cte src tail?)
  (##shape src src -3)
  (let* ((code (##source-code src))
         (first-src (##sourcify (##cadr code) src)))
    (##shape src first-src -1)
    (let* ((first (##source-code first-src))
           (var-src (##sourcify (##car first) src)))
      (##variable var-src)
      (let* ((var
              (##source-code var-src))
             (r7rs-guard?
              (##eq? (##source-code (##sourcify (##car code) src))
                     '##r7rs-guard))
             (handler
              (let* ((cte
                      (##cte-frame-i cte
                                     (##cons var
                                             (##cons (macro-guard-exc-var)
                                                     (if r7rs-guard?
                                                         (##list (macro-guard-cont-var ))
                                                         '()))))))
                (##comp-cond-clauses
                 cte
                 src
                 tail?
                 (##cdr first)
                 (lambda ()
                   (macro-gen ##gen-reraise src r7rs-guard?)))))
             (body
              (##comp-body cte src tail? (##cddr code))))
        (macro-gen ##gen-guard src
          body
          handler
          r7rs-guard?)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-and cte src tail?)
  (##shape src src -1)
  (let* ((code (##source-code src))
         (rest (##cdr code)))
    (if (##pair? rest)
        (##comp-and-aux cte src tail? rest)
        (macro-gen ##gen-cst src
          #t))))

(define (##comp-and-aux cte src tail? lst)
  (let ((first-src (##sourcify (##car lst) src))
        (rest (##cdr lst)))
    (if (##pair? rest)
        (macro-gen ##gen-and first-src
          (##comp-subexpr cte first-src #f)
          (##comp-and-aux cte src tail? rest))
        (##comp-subexpr cte first-src tail?))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-or cte src tail?)
  (##shape src src -1)
  (let* ((code (##source-code src))
         (rest (##cdr code)))
    (if (##pair? rest)
        (##comp-or-aux cte src tail? rest)
        (macro-gen ##gen-cst src
          #f))))

(define (##comp-or-aux cte src tail? lst)
  (let ((first-src (##sourcify (##car lst) src))
        (rest (##cdr lst)))
    (if (##pair? rest)
        (macro-gen ##gen-or first-src
          (##comp-subexpr cte first-src #f)
          (##comp-or-aux cte src tail? rest))
        (##comp-subexpr cte first-src tail?))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-case cte src tail?)
  (##shape src src -3)
  (let* ((code (##source-code src))
         (first-src (##sourcify (##cadr code) src))
         (val (##comp-subexpr cte first-src #f))
         (clauses (##cddr code)))
    (macro-gen ##gen-case src
      val
      (let ((cte (##cte-frame-i cte (##list (macro-selector-var)))))
        (##comp-case-clauses cte src tail? clauses)))))

(define (##comp-case-clauses cte src tail? clauses)
  (if (##pair? clauses)

      (let* ((clause-src (##sourcify (##car clauses) src))
             (clause (##source-code clause-src)))
        (##shape src clause-src -2)
        (let* ((first-src (##sourcify (##car clause) clause-src))
               (first (##source-code first-src)))

          (if (##not (or (##eq? first 'else)
                         (##proper-length first)))
              (##raise-expression-parsing-exception
               'ill-formed-selector-list
               first-src))

          (if (and (##eq? first 'else)
                   (##not (##null? (##cdr clauses))))
              (##raise-expression-parsing-exception
               'else-clause-not-last
               clause-src))

          (let* ((second-src (##sourcify (##cadr clause) clause-src))
                 (second (##source-code second-src)))
            (if (##eq? second '=>)

                (begin
                  (##shape src clause-src 3)
                  (let ((third-src
                         (##sourcify (##caddr clause) clause-src)))
                    (macro-gen ##gen-case-send clause-src
                      (if (##eq? first 'else) #f (##desourcify first-src))
                      (##comp-subexpr cte third-src #f)
                      (##comp-case-clauses cte src tail? (##cdr clauses)))))

                (if (##eq? first 'else)
                    (macro-gen ##gen-case-else clause-src
                      (##comp-seq cte src tail? #t (##cdr clause)))
                    (macro-gen ##gen-case-list clause-src
                      (##desourcify first-src)
                      (##comp-seq cte src tail? #t (##cdr clause))
                      (##comp-case-clauses cte src tail? (##cdr clauses))))))))

      (macro-gen ##gen-case-else src
        (macro-gen ##gen-cst-no-step src
          (##void)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##allow-multi-var-bindings? #t)

(define (##allow-multi-var-bindings?-set! x)
  (set! ##allow-multi-var-bindings? x))

(define (##comp-let cte src tail?)
  (##shape src src -3)
  (let* ((code (##source-code src))
         (first-src (##sourcify (##cadr code) src))
         (first (##source-code first-src)))
    (if (##symbol? first)

        (begin
          (##shape src src -4)
          (let* ((bindings-src (##sourcify (##caddr code) src))
                 (bindings (##extract-bindings src bindings-src #f #f))
                 (vars (##map ##cadar bindings))
                 (vals (##map ##cdr bindings))
                 (tail? (##tail-call? cte tail?)))
            (macro-gen ##gen-app-no-step src
              (let ((inner-cte (##cte-frame-i cte (##list first)))
                    (tail? #f))
                (macro-gen ##gen-let src
                  (##list first)
                  (let ((cte inner-cte))
                    (##list (macro-gen ##gen-prc-req-no-step src
                              vars
                              (##comp-body (##cte-frame-i
                                            cte
                                            (##cons (macro-self-var) vars))
                                           src
                                           #t
                                           (##cdddr code)))))
                  (let ((cte inner-cte))
                    (macro-gen ##gen-loc-ref-no-step src ;; fetch loop variable
                      0
                      1))
                  #t))
              (##comp-vals cte src vals))))

        (##comp-let-like-form cte src tail? ##allow-multi-var-bindings? #f #f))))

(define (##comp-let* cte src tail?)
  (##shape src src -3)
  (##comp-let-like-form cte src tail? ##allow-multi-var-bindings? #t #f))

(define (##comp-let-values cte src tail?)
  (##shape src src -3)
  (##comp-let-like-form cte src tail? 'list #f #f))

(define (##comp-let*-values cte src tail?)
  (##shape src src -3)
  (##comp-let-like-form cte src tail? 'list #t #f))

(define (##comp-letrec cte src tail?)
  (##shape src src -3)
  (##comp-let-like-form cte src tail? ##allow-multi-var-bindings? #f #t))

(define (##comp-letrec* cte src tail?)
  (##shape src src -3)
  (##comp-let-like-form cte src tail? ##allow-multi-var-bindings? #f '*))

(define (##comp-letrec-values cte src tail?)
  (##shape src src -3)
  (##comp-let-like-form cte src tail? 'list #f #t))

(define (##comp-letrec*-values cte src tail?)
  (##shape src src -3)
  (##comp-let-like-form cte src tail? 'list #f '*))

(define (##comp-let-like-form cte src tail? binding-style nested? rec?)
  (let* ((code (##source-code src))
         (first-src (##sourcify (##cadr code) src))
         (first (##source-code first-src))
         (bindings (##extract-bindings src first-src binding-style nested?)))

    (define (nonest cte bindings inner)
      (if (##pair? bindings)

          (let loop ((lst (##reverse bindings))
                     (vars '())
                     (vals '())
                     (patterns-list '())
                     (mv? (and (##eq? binding-style 'list)
                               (##not ##optimize-single-var-bind-values?))))
            (if (##pair? lst)
                (let* ((b (##car lst))
                       (v (##car b))
                       (b-pat (##car v))
                       (b-vars (##cdr v))
                       (b-val (##cdr b)))
                  (loop (##cdr lst)
                        (##append b-vars vars)
                        (##cons b-val vals)
                        (##cons b-pat patterns-list)
                        (or mv? (##not (##fx= b-pat 1)))))
                (let* ((new-cte
                        (##cte-frame-i cte vars))
                       (vals*
                        (##comp-vals (if rec?
                                         new-cte
                                         (##cte-parent-cte new-cte))
                                     src
                                     vals))
                       (body
                        (inner new-cte)))
                  (if mv?
                      (let ((patterns
                             (##list->vector
                              (##cons (##length vars) patterns-list))))
                        (macro-gen ##gen-let-values src
                          vars
                          vals*
                          body
                          patterns
                          rec?))
                      (macro-gen ##gen-let src
                        vars
                        vals*
                        body
                        rec?)))))

          (inner cte)))

    (define (nest cte bindings inner)
      (if (##pair? bindings)
          (nonest cte
                  (##list (##car bindings))
                  (lambda (cte)
                    (nest cte
                          (##cdr bindings)
                          inner)))
          (inner cte)))

    (define (body cte)
      (##comp-body cte src tail? (##cddr code)))

    (if nested?
        (nest cte bindings body)
        (nonest cte bindings body))))

(define (##comp-vals cte src lst)
  (if (##pair? lst)
      (##cons (##comp-subexpr cte (##sourcify (##car lst) src) #f)
              (##comp-vals cte src (##cdr lst)))
      '()))

(define (##extract-bindings src bindings-src binding-style allow-dups?)

  ;; binding-style can be:
  ;;
  ;; #f     simple var-value syntax e.g. (let ((a X) (b Y)) ...)
  ;; #t     variables in a sequence e.g. (let ((a b c X) (d Y)) ...)
  ;; list   variables in a list e.g. (let-values (((a b c) X) ((d . e) Y)) ...)
  ;; step   variable + value + optional step e.g. (do ((i 0 (+ i 1))) ...)

  (define (ill-formed-binding-list)
    (##raise-expression-parsing-exception
     'ill-formed-binding-list
     bindings-src))

  (define (duplicate-variable-binding src)
    (##raise-expression-parsing-exception
     'duplicate-variable-binding
     src))

  (let loop1 ((lst1 (##source-code bindings-src))
              (rev-bindings '())
              (seen '()))

    (cond ((##null? lst1)
           (##reverse rev-bindings))

          ((##pair? lst1)
           (let* ((binding-src
                   (##sourcify (##car lst1) src))
                  (binding
                   (##source-code binding-src))
                  (len-binding
                   (##proper-length binding)))

             (cond ((##eq? binding-style 'step)
                    (case len-binding
                      ((2 3)
                       (let* ((var-src
                               (##sourcify (##car binding) binding-src))
                              (var
                               (##source-code var-src)))
                         (##variable var-src)
                         (if (##memq var seen)
                             (duplicate-variable-binding var-src)
                             (loop1 (##cdr lst1)
                                    (##cons (##cons var (##cdr binding))
                                            rev-bindings)
                                    (##cons var seen)))))
                      (else
                       (ill-formed-binding-list))))

                   ((##eq? binding-style 'list)
                    (if (##eqv? 2 len-binding)
                        (let* ((vars-src
                                (##sourcify (##car binding) binding-src))
                               (vars
                                (##source-code vars-src)))
                          (if (or (##pair? vars)
                                  (##null? vars))
                              (let loop2 ((lst2 vars)
                                          (n 0)
                                          (rev-vars '())
                                          (seen (if allow-dups? '() seen)))
                                (cond ((##null? lst2)
                                       (loop1 (##cdr lst1)
                                              (##cons
                                               (##cons
                                                (##cons n
                                                        (##reverse rev-vars))
                                                (##cadr binding))
                                               rev-bindings)
                                              seen))
                                      ((##pair? lst2)
                                       (let* ((var-src
                                               (##sourcify (##car lst2)
                                                           vars-src))
                                              (var
                                               (##source-code var-src))
                                              (rest
                                               (##cdr lst2)))
                                         (##variable var-src)
                                         (if (##memq var seen)
                                             (duplicate-variable-binding
                                              var-src)
                                             (loop2 rest
                                                    (##fx+ n 1)
                                                    (##cons var rev-vars)
                                                    (##cons var seen)))))
                                      (else
                                       (let* ((var-src
                                               (##sourcify lst2 binding-src))
                                              (var
                                               (##source-code var-src)))
                                         (##variable var-src)
                                         (if (##memq var seen)
                                             (duplicate-variable-binding
                                              var-src)
                                             (loop1 (##cdr lst1)
                                                    (##cons
                                                     (##cons
                                                      (##cons (##fx- -1 n)
                                                              (##reverse
                                                               (##cons var
                                                                       rev-vars)))
                                                             (##cadr binding))
                                                     rev-bindings)
                                                    (##cons var seen)))))))
                              (let* ((var-src
                                      vars-src)
                                     (var
                                      (##source-code var-src)))
                                (##variable var-src)
                                (if (##memq var seen)
                                    (duplicate-variable-binding
                                     var-src)
                                    (loop1 (##cdr lst1)
                                           (##cons
                                            (##cons
                                             (##cons -1
                                                     (##list var))
                                             (##cadr binding))
                                            rev-bindings)
                                           (##cons var seen))))))
                        (ill-formed-binding-list)))

                   (else
                    (if (if binding-style
                            (and len-binding (##fx>= len-binding 2))
                            (##eqv? 2 len-binding))
                        (let loop3 ((lst2 binding)
                                    (n 0)
                                    (rev-vars '())
                                    (seen (if allow-dups? '() seen)))
                          (if (##not (##pair? lst2))
                              (ill-formed-binding-list)
                              (let ((first-src
                                     (##sourcify (##car lst2) binding-src))
                                    (rest
                                     (##cdr lst2)))
                                (if (##null? rest)
                                    (if (or (##not (##eq? binding-style #f))
                                            (and (##pair? rev-vars)
                                                 (##null? (##cdr rev-vars))))
                                        (loop1 (##cdr lst1)
                                               (##cons
                                                (##cons
                                                 (##cons n
                                                         (##reverse rev-vars))
                                                 first-src)
                                                rev-bindings)
                                               seen)
                                        (ill-formed-binding-list))
                                    (let ((first
                                           (##source-code first-src)))
                                      (##variable first-src)
                                      (if (##memq first seen)
                                          (duplicate-variable-binding first-src)
                                          (loop3 rest
                                                 (##fx+ n 1)
                                                 (##cons first rev-vars)
                                                 (##cons first seen))))))))
                        (ill-formed-binding-list))))))

          (else
           (ill-formed-binding-list)))))


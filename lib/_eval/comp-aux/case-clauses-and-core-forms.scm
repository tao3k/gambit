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

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-do cte src tail?)
  (##shape src src -3)
  (let* ((outer-cte cte)
         (code (##source-code src))
         (bindings-src (##sourcify (##cadr code) src))
         (exit-src (##sourcify (##caddr code) src))
         (exit (##source-code exit-src)))
    (##shape src exit-src -1)
    (let* ((bindings (##extract-bindings src bindings-src 'step #f))
           (vars (##map ##car bindings))
           (do-loop-vars (##list (macro-do-loop-var)))
           (inner-cte (##cte-frame-i cte do-loop-vars)))
      (macro-gen ##gen-let src
        do-loop-vars
        (##list
         (let ((cte inner-cte)
               (tail? #f))
           (macro-gen ##gen-prc-req-no-step src
             vars
             (let ((cte (##cte-frame-i cte (##cons (macro-self-var) vars)))
                   (tail? #t))
               (macro-gen ##gen-if3 src
                 (##comp-subexpr cte (##sourcify (##car exit) src) #f)
                 (##comp-seq cte src tail? #t (##cdr exit))
                 (let ((call
                        (let ((tail? (##tail-call? outer-cte tail?)))
                          (macro-gen ##gen-app-no-step src
                            (let ((tail? #f))
                              (macro-gen ##gen-loc-ref-no-step src ;; fetch do-loop-var
                                1
                                1))
                            (##comp-vals
                             cte
                             src
                             (##map (lambda (binding)
                                      (if (##pair? (##cddr binding))
                                          (##caddr binding)
                                          (##sourcify (##car binding) src)))
                                    bindings))))))
                   (if (##null? (##cdddr code))
                       call
                       (macro-gen ##gen-seq src
                         (##comp-seq cte src #f #t (##cdddr code))
                         call))))))))
        (let ((cte inner-cte)
              (tail? (##tail-call? outer-cte tail?)))
          (macro-gen ##gen-app-no-step src
            (let ((tail? #f))
              (macro-gen ##gen-loc-ref-no-step src ;; fetch do-loop-var
                0
                1))
            (##comp-vals cte src (##map ##cadr bindings))))
        #t))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-app cte src tail?)
  (let* ((code (##source-code src))
         (len (##proper-length code)))
    (if len
        (let ((tail? (##tail-call? cte tail?)))
          (macro-gen ##gen-app src
            (##comp-subexpr cte (##sourcify (##car code) src) #f)
            (##comp-vals cte src (##cdr code))))
        (##raise-expression-parsing-exception
         'ill-formed-call
         src))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-delay cte src tail?)
  (##shape src src 2)
  (let ((code (##source-code src)))
    (macro-gen ##gen-delay src
      (##comp-subexpr cte (##sourcify (##cadr code) src) #t))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-future cte src tail?)
  (##shape src src 2)
  (let ((code (##source-code src)))
    (macro-gen ##gen-future src
      (##comp-subexpr cte (##sourcify (##cadr code) src) #t))))

;;;============================================================================

;;; Code generation procedures


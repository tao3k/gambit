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

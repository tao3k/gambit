(define (##source->parms src)
  (let ((x (##source-code src)))
    (if (or (##pair? x) (##null? x)) x src)))

(define (##comp-body cte src tail? body)

  (define (internal-defs cte rev-vars rev-vals body)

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
              (internal-defs-done cte rev-vars rev-vals body)
              (let* ((first-src (##sourcify (##car code) src))
                     (descr (##macro-lookup cte (##source-code first-src))))
                (if (vector? descr)
                    (internal-defs cte
                                   rev-vars
                                   rev-vals
                                   (##cons
                                    (##macro-expand cte src descr)
                                    (##cdr body)))
                    (case descr
                      ((##begin)
                       (##shape src src -1)
                       (internal-defs cte
                                      rev-vars
                                      rev-vals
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
                                          (##cons val rev-vals)
                                          (##cdr body)))))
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
                                        rev-vals
                                        (##cdr body))))
                      ((##include ##include-ci)
                       (##shape src src -2)
                       (internal-defs cte
                                      rev-vars
                                      rev-vals
                                      (##cons
                                       (##include-file-as-a-begin-expr src)
                                       (##cdr body))))
                      ((##declare)
                       (##shape src src -1)
                       (internal-defs (##cte-process-declare cte src)
                                      rev-vars
                                      rev-vals
                                      (##cdr body)))
                      ((##namespace)
                       (##shape src src -1)
                       (internal-defs (##cte-process-namespace cte src)
                                      rev-vars
                                      rev-vals
                                      (##cdr body)))
;;                      ((##declare-scope)
;;                       (##shape src src -1)
;;                       ;;............
;;                       (internal-defs cte
;;                                      rev-vars
;;                                      rev-vals
;;                                      (##cdr body)))
;;                      ((##namespace-scope)
;;                       (##shape src src -1)
;;                       ;;............
;;                       (internal-defs cte
;;                                      rev-vars
;;                                      rev-vals
;;                                      (##cdr body)))
;;                      ((##macro-scope)
;;                       (##shape src src -1)
;;                       ;;............
;;                       (internal-defs cte
;;                                      rev-vars
;;                                      rev-vals
;;                                      (##cdr body)))
                      (else
                       (internal-defs-done cte rev-vars rev-vals body)))))))

        (##raise-expression-parsing-exception
         'empty-body
         src)))

  (define (internal-defs-done cte rev-vars rev-vals body)
    (if (##pair? rev-vars)
        (let* ((vars
                (##reverse rev-vars))
               (vals
                (##reverse rev-vals))
               (new-cte
                (##cte-frame-i cte vars))
               (vals*
                (##comp-vals new-cte src vals))
               (body*
                (##comp-seq new-cte src tail? #t body)))
          (macro-gen ##gen-let src
            vars
            vals*
            body*
            '*))
        (##comp-seq cte src tail? #t body)))

  (internal-defs cte '() '() body))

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
  (let* ((code (##source-code src))
         (names-src (##sourcify (##cadr code) src))
         (names (##source-code names-src)))
    (if (or (##pair? names)
            (##null? names))
        (let loop ((lst names)
                   (rev-names '()))
          (cond ((##pair? lst)
                 (let ((name-src (##car lst)))
                   (##variable name-src)
                   (loop (##cdr lst)
                         (##cons name-src rev-names))))
                ((##null? lst)
                 (##cons #f (##reverse rev-names)))
                (else
                 (##variable lst)
                 (##cons #t (##reverse (##cons lst rev-names))))))
        (begin
          (##variable names-src)
          (##list #t names-src)))))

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


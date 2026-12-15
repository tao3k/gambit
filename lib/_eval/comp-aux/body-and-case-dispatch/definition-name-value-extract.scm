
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

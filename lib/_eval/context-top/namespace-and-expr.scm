
;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-top-namespace top-cte src tail?)
  (##shape src src -1)
  (let ((cte (##cte-top-cte top-cte)))
    (##top-cte-process-namespace! top-cte src)
    #f))

;;;----------------------------------------------------------------------------

(define (##comp-inner cte src tail?)
  (##comp-expr cte src tail? #f))

(define (##comp-subexpr cte src tail?)
  (##comp-expr cte src tail? #t))

(define (##comp-expr cte src tail? subexpr?)
  (let ((code (##source-code src)))
    (if (##pair? code)
        (let ((first-src (##sourcify (##car code) src)))
          (if (##eq? (##source-code first-src) ##internal-expr-marker)
              (##comp-internal-expr cte src tail? subexpr?)
              (let ((descr (##macro-lookup cte (##source-code first-src))))
                (if (vector? descr)
                    (##comp-expr cte
                                 (##macro-expand cte src descr)
                                 tail?
                                 subexpr?)
                    (case descr
                      ((##begin)
                       (##comp-begin cte src tail? subexpr?))
                      ((##define)
                       (##comp-define cte src tail? subexpr?))
                      ((##define-values)
                       (##raise-expression-parsing-exception
                        'ill-placed-define-values
                        src))
                      ((##define-macro)
                       (##raise-expression-parsing-exception
                        'ill-placed-define-macro
                        src))
                      ((##define-syntax)
                       (##raise-expression-parsing-exception
                        'ill-placed-define-syntax
                        src))
                      ((##include ##include-ci)
                       (##raise-expression-parsing-exception
                        'ill-placed-include
                        src))
                      ((##declare)
                       (##raise-expression-parsing-exception
                        'ill-placed-declare
                        src))
                      ((##namespace)
                       (##raise-expression-parsing-exception
                        'ill-placed-namespace
                        src))
;;                      ((##declare-scope)
;;                       (##raise-expression-parsing-exception
;;                        'ill-placed-declare-scope
;;                        src))
;;                      ((##namespace-scope)
;;                       (##raise-expression-parsing-exception
;;                        'ill-placed-namespace-scope
;;                        src))
;;                      ((##macro-scope)
;;                       (##raise-expression-parsing-exception
;;                        'ill-placed-macro-scope
;;                        src))
                      (else
                       (##comp-aux cte src tail? descr)))))))
        (##comp-simple cte src tail?))))

(define (##comp-simple cte src tail?)
  (let ((code (##source-code src)))
    (cond ((##symbol? code)
           (##comp-ref cte src tail?))
          ((##self-eval? code)
           (##comp-cst cte src tail?))
          (else
           (##raise-expression-parsing-exception
            'ill-formed-expression
            src)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-define cte src tail? subexpr?)
  (let* ((name (##definition-name src))
         (val (##definition-value src))
         (ind (##var-lookup cte name)))
    (if (or subexpr?
            (##not ##allow-inner-global-define?)
            (##not (glo-access? ind)))
      (##raise-expression-parsing-exception
       'ill-placed-define
       src)
      (begin
        (##variable name)
        (if (##not (##eq? ##allow-inner-global-define? #t))
            (##repl
             (lambda (first port)
               (##write-string "*** WARNING -- defining global variable: " port)
               (##write (##source-code name) port)
               (##newline port)
               #t)))
        (macro-gen ##gen-glo-def src
          ind
          (##comp-subexpr cte val #f))))))

(define ##allow-inner-global-define? 'warn)

(define-prim (##allow-inner-global-define?-set! x)
  (set! ##allow-inner-global-define? x))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-begin cte src tail? subexpr?)
  (##shape src src -2)
  (let ((code (##source-code src)))
    (##comp-seq cte src tail? subexpr? (##cdr code))))

(define (##comp-seq cte src tail? subexpr? seq)
  (if (##pair? seq)
      (##comp-seq-aux cte src tail? subexpr? seq)
      (macro-gen ##gen-cst-no-step src
        (##void))))

(define (##comp-seq-aux cte src tail? subexpr? seq)
  (let ((first-src (##sourcify (##car seq) src))
        (rest (##cdr seq)))
    (if (##pair? rest)
        (let ((code (##source-code first-src)))
          (macro-gen ##gen-seq first-src
            (##comp-expr cte first-src #f subexpr?)
            (##comp-seq-aux cte src tail? subexpr? rest)))
        (##comp-expr cte first-src tail? subexpr?))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##internal-expr-marker '#(internal-expr))

(define (##make-internal-expr src kind . data)
  (let ((locat (##source-locat src)))
    (##make-source
     (##cons (##make-source ##internal-expr-marker locat)
             (##cons kind
                     data))
     locat)))

(define (##comp-internal-expr cte src tail? subexpr?)
  (let* ((code (##source-code src))
         (kind (##cadr code)))
    (cond ((##eq? kind '##cst-no-step)
           (let ((val (##caddr code)))
             (macro-gen ##gen-cst-no-step src
               val)))
          ((##eq? kind '##loc-define-values)
           (let* ((names-src (##caddr code))
                  (expr (##cadddr code))
                  (overs
                   (##list->vector
                    (##map (lambda (name-src)
                             ;; only keep over (up always = 0)
                             (loc-access-over
                              (##var-lookup cte name-src)))
                           names-src))))
             (macro-gen ##gen-loc-define-values-no-step src
               overs
               (##comp-expr cte expr tail? subexpr?))))
          (else
           (##comp-expr cte 12345 tail? subexpr?)))))


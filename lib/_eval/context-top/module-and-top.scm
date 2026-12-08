
(define (##add-to-set-ordered! ordered-set obj)
  (if (##pair? ordered-set)
      (let loop ((lst ordered-set))
        (if (##not (##equal? (##car lst) obj))
            (let ((rest (##cdr lst)))
              (if (##pair? rest)
                  (loop rest)
                  (begin
                    ;; obj not in ordered set, so add it at end of list
                    (##set-cdr! lst (##list obj))
                    ordered-set)))
            ordered-set)) ;; obj already in the ordered set
      (##list obj))) ;; ordered set was empty, so create singleton set

(define (##compilation-module-ref-set! module-ref)
  (let ((ctx (##compilation-ctx)))
    (if (##not ctx)
        (##raise-not-in-compilation-context-exception
         ##compilation-module-ref-set!
         module-ref)
        (macro-compilation-ctx-module-ref-set! ctx module-ref))))

;;;----------------------------------------------------------------------------

(define (##comp-top top-cte src tail?)
  (or (##comp-top* top-cte src tail?)
      (let ((cte (##cte-top-cte top-cte)))
        (macro-gen ##gen-cst-no-step src
          (##void)))))

(define (##comp-top* top-cte src tail?)
  (let ((code (##source-code src))
        (cte (##cte-top-cte top-cte)))
    (if (##pair? code)
        (let* ((first-src (##sourcify (##car code) src))
               (descr (##macro-lookup cte (##source-code first-src))))
          (if (vector? descr)
              (##comp-top* top-cte (##macro-expand cte src descr) tail?)
              (case descr
                ((##begin)
                 (##comp-top-begin top-cte src tail?))
                ((##define)
                 (##comp-top-define top-cte src tail?))
                ((##define-values)
                 (##comp-top-define-values top-cte src tail?))
                ((##define-macro)
                 (##comp-top-define-macro top-cte src tail?))
                ((##define-syntax)
                 (##comp-top-define-syntax top-cte src tail?))
                ((##include ##include-ci)
                 (##comp-top-include top-cte src tail?))
                ((##declare)
                 (##comp-top-declare top-cte src tail?))
                ((##namespace)
                 (##comp-top-namespace top-cte src tail?))
;;                ((##declare-scope)   (##comp-top-declare-scope top-cte src tail?))
;;                ((##namespace-scope) (##comp-top-namespace-scope top-cte src tail?))
;;                ((##macro-scope)     (##comp-top-macro-scope top-cte src tail?))
                (else                (##comp-aux cte src tail? descr)))))
        (##comp-simple cte src tail?))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-top-begin top-cte src tail?)
  (##shape src src -1)
  (let ((code (##source-code src)))
    (##comp-top-seq top-cte src tail? (##cdr code))))

(define (##comp-top-seq top-cte src tail? seq)
  (if (##pair? seq)
      (##comp-top-seq-aux top-cte src tail? seq)
      #f))

(define (##comp-top-seq-aux top-cte src tail? seq)
  (let ((first-src (##sourcify (##car seq) src))
        (rest (##cdr seq)))
    (if (##pair? rest)
        (let ((cte (##cte-top-cte top-cte)))
          (let* ((code1 (##comp-top* top-cte first-src #f))
                 (code2 (##comp-top-seq-aux top-cte src tail? rest)))
            (cond ((##not code1)
                   code2)
                  (code2
                   (macro-gen ##gen-seq first-src
                     code1
                     code2))
                  (else
                   code1))))
        (##comp-top* top-cte first-src tail?))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-top-define top-cte src tail?)
  (let ((name (##definition-name src)))
    (##variable name)
    (let* ((cte (##cte-top-cte top-cte))
           (ind (##var-lookup cte name))
           (val (##definition-value src)))
      (macro-gen ##gen-glo-def src
        ind
        (##comp-subexpr cte val #f)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-top-define-values top-cte src tail?)
  (let* ((names (##define-values-names src))
         (vars-src (##cdr names)))
    (##append-names-checking-duplicates '() vars-src)
    (let* ((cte
            (##cte-top-cte top-cte))
           (inds
            (##list->vector
             (##map (lambda (var-src)
                      (##var-lookup cte var-src))
                    vars-src)))
           (vals
            (##comp-subexpr cte (##define-values-vals src) #f))
           (rest?
            (##car names)))

      ;; optimize single var case (caveat: no error when not 1 value)
      (if (and ##optimize-single-var-bind-values?
               (##not rest?)
               (##fx= (##vector-length inds) 1))

          (macro-gen ##gen-glo-def src
            (##vector-ref inds 0)
            vals)

          (if rest?
              (macro-gen ##gen-glo-define-values-rest src
                inds
                vals)
              (macro-gen ##gen-glo-define-values src
                inds
                vals))))))

(define ##optimize-single-var-bind-values? #t)

(define (##optimize-single-var-bind-values?-set! x)
  (set! ##optimize-single-var-bind-values? x))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-top-include top-cte src tail?)
  (##shape src src -2)
  (##comp-top* top-cte
               (##include-file-as-a-begin-expr src)
               tail?))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-top-define-macro top-cte src tail?)
  (##comp-top-define-macro-or-syntax top-cte src tail? #f))

(define (##comp-top-define-syntax top-cte src tail?)
  (##comp-top-define-macro-or-syntax top-cte src tail? #t))

(define (##comp-top-define-macro-or-syntax top-cte src tail? def-syntax?)
  (let* ((cte (##cte-top-cte top-cte))
         (name (##definition-name src))
         (val (##definition-value src)))
    (##top-cte-add-macro!
     top-cte
     (##source-code name)
     (##macro-descr val def-syntax?))
    #f))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##comp-top-declare top-cte src tail?)
  (##shape src src -1)
  (let ((cte (##cte-top-cte top-cte)))
    (##top-cte-process-declare! top-cte src)
    #f))

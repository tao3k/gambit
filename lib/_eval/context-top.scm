;;;----------------------------------------------------------------------------

;;; Handling of compilation context.

(define ##compilation-scope;;TODO: deprecated interface
  (##make-parameter #f))

(define ##compilation-ctx
  (##make-parameter #f))

(##define-macro (macro-interpreter-target)
  (let ((target (##compilation-target)))
    `'(,target)))

(define (##compile-in-new-compilation-ctx cte src tail? proc)
  (##call-with-values
   (lambda ()
     (##in-new-compilation-ctx
      (macro-interpreter-target)
      (lambda ()
        (proc cte (##expand-source src) tail?))))
   (lambda (code comp-ctx)
     (##values (##convert-source-to-locat! code)
               comp-ctx))))

(define (##convert-source-to-locat! code)

  (define (convert! container code)
    (let ((locat (##source-locat (macro-code-locat code)))) ;; get location
      (if (##locat? locat)
          (let ((new-container (##locat-container locat)))
            (if (##eq? container new-container)
                (convert2! container
                           (let ((start-position (##locat-start-position locat))
                                 (end-position (##locat-end-position locat)))
                             (if end-position
                                 (##cons start-position end-position)
                                 start-position))
                           code)
                (convert2! new-container
                           locat
                           code)))
          (convert2! container #f code))))

  (define (convert2! container locat-or-positions code)
    (macro-code-locat-set! code locat-or-positions)
    (let ((n (macro-code-length code)))
      (let loop ((i 0))
        (if (##fx< i n)
            (let ((x (macro-code-ref code i)))
              (if (macro-is-child-code? x code)
                  (begin
                    (convert! container x)
                    (loop (##fx+ i 1)))))))))

  (convert! #f code)
  code)

(define (##in-new-compilation-ctx target thunk)
  (let* ((comp-scope;;TODO: deprecated interface
          (##make-table-aux 0 (macro-absent-obj) #f #f ##eq?))
         (comp-ctx
          (macro-make-compilation-ctx target))
         (result
          (##parameterize1
           ##compilation-scope;;TODO: deprecated interface
           comp-scope
           (lambda ()
             (##parameterize1
              ##compilation-ctx
              comp-ctx
              thunk)))))
    (##values result
              comp-ctx)))

(define (##compilation-supply-modules-add! module-ref)
  (let ((ctx (##compilation-ctx)))
    (if (##not ctx)
        (##raise-not-in-compilation-context-exception
         ##compilation-supply-modules-add!
         module-ref)
        (macro-compilation-ctx-supply-modules-set!
         ctx
         (##add-to-set-ordered!
          (macro-compilation-ctx-supply-modules ctx)
          module-ref)))))

(define (##compilation-demand-modules-add! module-ref)
  (let ((ctx (##compilation-ctx)))
    (if (##not ctx)
        (##raise-not-in-compilation-context-exception
         ##compilation-demand-modules-add!
         module-ref)
        (macro-compilation-ctx-demand-modules-set!
         ctx
         (##add-to-set-ordered!
          (macro-compilation-ctx-demand-modules ctx)
          module-ref)))))

(define (##compilation-meta-info-add! key val)
  (let ((ctx (##compilation-ctx)))
    (if (##not ctx)
        (##raise-not-in-compilation-context-exception
         ##compilation-meta-info-add!
         key
         val)
        (let ((meta-info (macro-compilation-ctx-meta-info ctx)))
          (##meta-info-add! meta-info key val)))))

(define (##compilation-module-aliases-add! alias)
  (let ((ctx (##compilation-ctx)))
    (if (##not ctx)
        (##raise-not-in-compilation-context-exception
         ##compilation-module-aliases-add!
         alias)
        (let ((module-aliases (macro-compilation-ctx-module-aliases ctx)))
          (macro-compilation-ctx-module-aliases-set!
           ctx
           (##extend-module-aliases alias module-aliases))))))

(define (##compilation-target)
  (let ((ctx (##compilation-ctx)))
    (if (##not ctx)
        (##raise-not-in-compilation-context-exception
         compilation-target)
        (macro-compilation-ctx-target ctx))))

(define (compilation-target)
  (##compilation-target))

(define (##compilation-extra-info)
  (let ((ctx (##compilation-ctx)))
    (if (##not ctx)
        (##raise-not-in-compilation-context-exception
         ##compilation-extra-info)
        (macro-compilation-ctx-extra-info ctx))))

(define (##make-extra-info)
  (##make-table-aux 0 (macro-absent-obj) #f #f ##eq?))

(define (##make-import-cache)
  (##make-table-aux 0 (macro-absent-obj) #f #f ##eq?))

(define ##default-module-aliases '())

(define (##default-module-aliases-set! x)
  (set! ##default-module-aliases x))

(define (##extend-module-aliases alias module-aliases)
  (##cons alias module-aliases))

(define (##make-meta-info)
  (##make-table-aux 0 (macro-absent-obj) #f #f ##eq?))

(define (##meta-info->alist meta-info)
  (##table->list meta-info)) ;; TODO: sort the list

(define (##meta-info-add! meta-info key val)
  (##table-set! meta-info key (##meta-info-combine! meta-info key val)))

(define (##meta-info-combine! meta-info key val)
  (case key
    ((script-line)
     ;; just keep the last value
     (##list val))
    ((cc-options ld-options ld-options-prelude pkg-config pkg-config-path)
     ;; the meta-info is an ordered-set
     (##add-to-set-ordered! (##table-ref meta-info key '()) val))
    (else
     ;; the default is to accumulate all the meta-info in a list
     (##add-to-tail! (##table-ref meta-info key '()) val))))

(define (##add-to-tail! lst obj)
  (if (##pair? lst)
      (begin
        (##set-cdr! (##last-pair lst) (##list obj))
        lst)
      (##list obj)))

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


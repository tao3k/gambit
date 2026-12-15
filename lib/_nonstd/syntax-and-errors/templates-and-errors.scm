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

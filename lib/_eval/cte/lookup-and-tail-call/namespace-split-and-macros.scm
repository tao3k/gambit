
(define (##full-name? sym) ;; full name if it contains a namespace separator
  (##fx>= (##namespace-separator-index (##symbol->string sym)) 0))

(define (##namespace-split sym)
  (let* ((str (##symbol->string sym))
         (i (##fx+ 1 (##namespace-separator-index str))))
    (##cons (##substring str 0 i)
            (##string->symbol
             (##substring str i (##string-length str))))))

(define (##make-full-name prefix sym)
  (if (##fx= (##string-length prefix) 0)
      sym
      (##string->symbol (##string-append prefix (##symbol->string sym)))))

(define (##namespace-valid? str)

  ;; non-null name followed by a namespace separator at end is
  ;; valid as is the special prefix ""

  (let ((len (##string-length str)))
    (or (##fx= len 0)
        (and (##not (##fx< len 2))
             (##memq (##string-ref str (##fx- len 1))
                     ##namespace-separators)))))

(define (##var-lookup cte src)
  (let* ((name (##source-code src))
         (ind (##cte-lookup cte name)))
    (case (##vector-ref ind 0)
      ((not-found)
       (let ((var (##vector-ref ind 1)))
         (mk-glo-access src var)))
      ((var)
       (let ((var (##vector-ref ind 1))
             (up (##vector-ref ind 2))
             (over (##vector-ref ind 3)))
         (mk-loc-access src var up over)))
      (else
       (##raise-expression-parsing-exception
        'macro-used-as-variable
        src
        name)))))

(define (##make-macro-descr def-syntax? size expander expander-src)
  (##vector def-syntax? size expander expander-src))

(define (##macro-descr-def-syntax? descr)
  (##vector-ref descr 0))

(define (##macro-descr-size descr)
  (##vector-ref descr 1))

(define (##macro-descr-expander descr)
  (##vector-ref descr 2))

(define (##macro-descr-expander-src descr)
  (##vector-ref descr 3))

(define-prim (##macro-lookup cte name)
  (and (##symbol? name)
       (let ((ind (##cte-lookup cte name)))
         (case (##vector-ref ind 0)
           ((not-found)
            (##vector-ref ind 1))
           ((macro)
            (##vector-ref ind 2))
           (else
            name)))))

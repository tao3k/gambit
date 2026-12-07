
(define-prim (##cond-expand-build src clauses)

  (define (satisfied? feature-requirement)
    (cond ((##symbol? feature-requirement)
           (if (##member feature-requirement (##cond-expand-features))
               #t
               #f))
          ((##pair? feature-requirement)
           (let ((first (##source-strip (##car feature-requirement))))
             (cond ((##eq? first 'not)
                    (##shape src (##sourcify feature-requirement src) 2)
                    (##not (satisfied? (##source-strip (##cadr feature-requirement)))))
                   ((or (##eq? first 'and) (##eq? first 'or))
                    (##shape src (##sourcify feature-requirement src) -1)
                    (let loop ((lst (##cdr feature-requirement)))
                      (if (##pair? lst)
                          (let ((x (##source-strip (##car lst))))
                            (if (##eq? (satisfied? x) (##eq? first 'and))
                                (loop (##cdr lst))
                                (##not (##eq? first 'and))))
                          (##eq? first 'and))))
                   ((##eq? first 'library)
                    (##shape src (##sourcify feature-requirement src) 2)
                    (let* ((lib-src (##cadr feature-requirement))
                           (modref (##parse-module-ref lib-src)))
                      (if (##not modref)
                          (##raise-ill-formed-special-form src)
                          (##call-with-values
                           (lambda ()
                             (##find-mod-info src lib-src))
                           (lambda (mod-info module-ref)
                             (if (##not mod-info)
                                 #f
                                 (let ((port
                                        (##vector-ref mod-info 4)))
                                   (if port
                                       (##close-port port))
                                   #t)))))))
                   ((##eq? first 'compilation-target)
                    (let ((fr (##sourcify feature-requirement src)))
                      (##shape src fr -1)
                      (let ((ct (##compilation-target)))
                        (let loop ((lst (##cdr (##source-strip fr))))
                          (and (##pair? lst)
                               (let ((t (##desourcify (##car lst))))
                                 (or (if (##pair? t)
                                         (and (##pair? ct)
                                              (##null? (##cdr ct))
                                              (##null? (##cdr t))
                                              (let ((x (##car t)))
                                                (or (##eq? x '_)
                                                    (##eq? x (##car ct)))))
                                         (##eq? t ct))
                                     (loop (##cdr lst)))))))))
                   (else
                    (macro-raise
                     (macro-make-expression-parsing-exception
                      'ill-formed-cond-expand
                      src
                      '()))))))
          (else
           (macro-raise
            (macro-make-expression-parsing-exception
             'ill-formed-cond-expand
             src
             '())))))

  (define (build clauses)
    (if (##pair? clauses)
        (let ((clause (##source-strip (##car clauses))))
          (##shape src (##sourcify clause src) -1)
          (let ((feature-requirement (##source-strip (##car clause))))
            (if (or (and (##eq? feature-requirement 'else)
                         (##null? (##cdr clauses)))
                    (satisfied? feature-requirement))
                (##cons 'begin (##cdr clause))
                (build (##cdr clauses)))))
        (macro-raise
         (macro-make-expression-parsing-exception
          'unfulfilled-cond-expand
          src
          '()))))

  (build clauses))

(##define-macro (generate-cond-expand-features)

  (define gambits '(gambit GAMBIT Gambit))

  (define (split sym)
    (let* ((str (symbol->string sym))
           (len (string-length str))
           (x (memv #\- (string->list str)))
           (i (if x (- len (length x)) len)))
      (cons (substring str 0 i)
            (substring str i len))))

  (define (keep-disable/enable syms) ;; extract enable/disable features
    (let loop ((seen '()) (lst syms))
      (if (pair? lst)
          (loop (let* ((sym (car lst))
                       (x (split sym)))
                  (if (and (member (car x) '("enable" "disable"))
                           (not (assoc (cdr x) seen))) ;; keep most recent
                      (cons (cons (cdr x) sym) seen)
                      seen))
                (cdr lst))
          (reverse (map cdr seen)))))

  `'(;; propagate disable/enable features that are used for compilation
     ,@(keep-disable/enable (##cond-expand-features))
     ,@gambits
     srfi-0 SRFI-0
     srfi-4 SRFI-4
     srfi-6 SRFI-6
     srfi-8 SRFI-8
     srfi-9 SRFI-9
     srfi-16 SRFI-16
     srfi-18 SRFI-18
     srfi-21 SRFI-21
     srfi-22 SRFI-22
     srfi-23 SRFI-23
     srfi-27 SRFI-27
     srfi-30 SRFI-30
;;;     srfi-38 SRFI-38
     srfi-39 SRFI-39
     srfi-62 SRFI-62
     srfi-88 SRFI-88
;;;     srfi-89 SRFI-89
;;;     srfi-90 SRFI-90
;;;     srfi-91 SRFI-91
     srfi-193 SRFI-193

     exact-closed
     exact-complex
     ieee-float
     full-unicode
     ratios
     ))

(define ##cond-expand-features
  (##make-parameter (generate-cond-expand-features)))

(define (##add-cond-expand-features lst features)
  (let loop ((lst lst)
             (features features))
    (if (##pair? lst)
        (loop (##cdr lst)
              (let ((f (##car lst)))
                (if (##not (##symbol? f))
                    features
                    (##cons
                     f
                     (let ((s (##symbol->string f)))
                       (let ((e (##string-prefix-strip "enable-" s)))
                         (if e
                             (##remq (##string->symbol
                                      (##string-append "disable-" e))
                                     features)
                             (let ((d (##string-prefix-strip "disable-" s)))
                               (if d
                                   (##remq (##string->symbol
                                            (##string-append "enable-" d))
                                           features)
                                   features)))))))))
        features)))

(define-runtime-macro (define-cond-expand-feature . features)
  (##cond-expand-features
   (##add-cond-expand-features features
                               (##cond-expand-features)))
  `(##begin))

(define features
  ##cond-expand-features)


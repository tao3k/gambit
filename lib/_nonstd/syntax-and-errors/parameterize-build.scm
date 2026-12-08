
(define-prim (##parameterize-build src bindings body)

  (define (build bindings rev-params-vals)
    (cond ((##pair? bindings)
           (let ((binding (##source-strip (##car bindings))))
             (##shape src (##sourcify binding src) 2)
             (let* ((param (##source-strip (##car binding)))
                    (val (##source-strip (##cadr binding))))
               (build (##cdr bindings)
                      (##cons (##cons (##cons (##gensym) param)
                                      (##cons (##gensym) val))
                              rev-params-vals)))))
          ((##null? bindings)
           (if (##null? rev-params-vals)
               (##cons 'let (##cons '() body))
               (let ((params-vals (##reverse rev-params-vals)))

                 (define (bind params-vals)
                   (if (##null? params-vals)
                       (##cons 'let (##cons '() body))
                       (let* ((param-val (##car params-vals))
                              (param (##car param-val))
                              (val (##cdr param-val)))
                         (##list '##parameterize1
                                 (##car param)
                                 (##car val)
                                 (##list 'lambda
                                         '()
                                         (bind (##cdr params-vals)))))))

                 (##list 'let
                         (let loop ((lst rev-params-vals) (bs '()))
                           (if (##null? lst)
                               bs
                               (let* ((param-val (##car lst))
                                      (param (##car param-val))
                                      (val (##cdr param-val)))
                                 (loop (##cdr lst)
                                       (##cons (##list (##car param)
                                                       (##cdr param))
                                               (##cons (##list (##car val)
                                                               (##cdr val))
                                                       bs))))))
                         (bind params-vals)))))
          (else
           (##raise-expression-parsing-exception
            'ill-formed-binding-list
            src))))

  (build (##source-strip bindings)
         '()))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-runtime-syntax ##this-source-file
  (lambda (src)
    (let ((path (##source-path src)))
      (if path
          (##make-source path (##source-locat src))
          (##raise-expression-parsing-exception
           'unknown-location
           src)))))

(define-runtime-syntax ##from-source-location
  (lambda (src)

    (define (syntax-err)
      (##raise-ill-formed-special-form src))

    (##deconstruct-call
     src
     3
     (lambda (location-src expr-src)
       (let ((loc (##desourcify location-src)))
         (if (##not (##pair? loc))
             (syntax-err)
             (let ((path
                    (let ((path (##car loc)))
                      (set! loc (##cdr loc))
                      path))
                   (start-line
                    (let ((start-line (if (##pair? loc) (##car loc) '())))
                      (if (##fixnum? start-line)
                          (begin
                            (set! loc (##cdr loc))
                            start-line)
                          1)))
                   (start-col
                    (let ((start-col (if (##pair? loc) (##car loc) '())))
                      (if (##fixnum? start-col)
                          (begin
                            (set! loc (##cdr loc))
                            start-col)
                          1)))
                   (end-line
                    (let ((end-line (if (##pair? loc) (##car loc) '())))
                      (if (##fixnum? end-line)
                          (begin
                            (set! loc (##cdr loc))
                            end-line)
                          #f)))
                   (end-col
                    (let ((end-col (if (##pair? loc) (##car loc) '())))
                      (if (##fixnum? end-col)
                          (begin
                            (set! loc (##cdr loc))
                            end-col)
                          #f)))
                   (deep?
                    (let ((deep? (if (##pair? loc) (##car loc) '())))
                      (if (##boolean? deep?)
                          (begin
                            (set! loc (##cdr loc))
                            deep?)
                          #f))))
               (if (and (##null? loc)
                        (##string? path)
                        (##fx> start-line 0)
                        (##fx> start-col 0))
                   (let* ((container
                           (##path->container path))
                          (start-filepos
                           (##make-filepos (##fx- start-line 1)
                                           (##fx- start-col 1)
                                           0)))

                     (define (done locat)
                       (##make-source
                        (if deep?
                            (##desourcify expr-src)
                            (##source-strip expr-src))
                        locat))

                     (cond ((and (##not end-line) (##not end-col))
                            (done
                             (##make-locat container start-filepos #f)))
                           ((and (##fixnum? end-line)
                                 (##fixnum? end-col)
                                 (##fx>= end-line start-line)
                                 (##fx> end-col
                                        (if (##fx= end-line start-line)
                                            start-col
                                            0)))
                            (let ((end-filepos
                                   (##make-filepos (##fx- end-line 1)
                                                   (##fx- end-col 1)
                                                   0)))
                              (done
                               (##make-locat container
                                             start-filepos
                                             end-filepos))))
                           (else
                            (syntax-err))))
                   (syntax-err)))))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-runtime-syntax ##cond-expand
  (lambda (src)
    (##deconstruct-call
     src
     -1
     (lambda clauses
       (##expand-source-template
        src
        (##cond-expand-build
         src
         clauses))))))

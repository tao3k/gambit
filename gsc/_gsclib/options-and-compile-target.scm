;;;----------------------------------------------------------------------------

(set! make-global-environment ;; import runtime macros into compilation env
  (lambda ()

    (define (extract-macros cte)
      (if (##cte-top? cte)
        (env-frame #f '())
        (let ((parent-cte (##cte-parent-cte cte)))
          (cond ((##cte-macro? cte)
                 (env-macro (extract-macros parent-cte)
                            (##cte-macro-name cte)
                            (##cte-macro-descr cte)))
                ((##cte-macro-table? cte)
                 (let ((env (extract-macros parent-cte)))
                   (##cte-macro-table-for-each
                    (lambda (name descr)
                      (set! env (env-macro env name descr)))
                    (##cte-macro-table-table cte))
                   env))
                (else
                 (extract-macros parent-cte))))))

    (extract-macros (##cte-top-cte ##interaction-cte))))

(define (##compile-options-normalize options)
  (##add-default-compile-options
   (##map (lambda (opt)
            (if (##pair? opt)
                opt
                (##list opt)))
          options)))

(define (##add-default-compile-options opts)
  (let loop ((lst (##default-compile-options)) (new-opts opts))
    (if (##pair? lst)
        (let ((opt (##car lst)))
          (if (and (##pair? opt)
                   (##pair? (##cdr opt))
                   (##null? (##cddr opt))
                   (##symbol? (##car opt))
                   (##not (##assq (##car opt) new-opts)))
              (loop (##cdr lst) (##cons opt new-opts))
              (loop (##cdr lst) new-opts)))
        new-opts)))

(define (##default-compile-options)
  (##call-with-input-string ##default-compile-options-string ##read-all))

(define (compile-file-to-target
         filename
         #!rest other;;;;;;;;;;
         #!key
         (options (macro-absent-obj))
         (output (macro-absent-obj))
         (expression (macro-absent-obj)))
  (macro-force-vars (filename)
    (macro-check-string filename 1 (compile-file-to-target filename . other) ;;;;;;
      (let* ((opts
              (if (##eq? options (macro-absent-obj))
                  '()
                  (macro-force-vars (options)
                    options)))
             (out
              (if (##eq? output (macro-absent-obj))
                  (##path-directory
                   (##path-normalize filename))
                  (macro-force-vars (output)
                                    output)))
             (filename-or-source
              (if (##eq? expression (macro-absent-obj))
                  filename
                  (if (##source? expression)
                      expression
                      (##make-source
                       expression
                       (**make-locat (##path->container filename) 0 #f))))))
        (cond ((##not (or (##null? opts)
                          (##pair? opts)))
               (error "list expected for options: parameter")) ;;;;;;;
              ((##not (##string? out))
               (error "string expected for output: parameter")) ;;;;;;;;;;
              (else
               (##compile-file-to-target filename-or-source
                                         opts
                                         out)))))))

(define (##compile-file-to-target filename-or-source options output)
  (let* ((options
          (##compile-options-normalize options))
         (module-ref
          (cond ((##assq 'module-ref options) => ##cadr)
                (else #f)))
         (linker-name
          (cond ((##assq 'linker-name options) => ##cadr)
                (else #f))))
    (cond ((##not (or (##not module-ref) (##symbol? module-ref)))
           (error "symbol or #f expected for module-ref option"))
          ((##not (or (##not linker-name) (##string? linker-name)))
           (error "string or #f expected for linker-name option"))
          (else
           (let* ((filename
                   (if (##source? filename-or-source)
                       (##source-path filename-or-source)
                       filename-or-source))
                  (expanded-output
                   (##path-normalize output))
                  (output-directory?
                   (##not (##equal? expanded-output
                                    (##path-strip-trailing-directory-separator
                                     expanded-output))))
                  (output-filename-gen
                   (lambda ()
                     (if output-directory?
                         (##string-append
                          (##path-expand
                           (##path-strip-directory
                            (##path-strip-extension filename))
                           expanded-output)
                          (##caar target.file-extensions))
                         expanded-output)))
                  (mod-ref
                   (or module-ref
                       (##string->symbol
                        (##path-strip-directory
                         (##path-strip-extension
                          (if output-directory?
                              filename
                              expanded-output))))))
                  (options
                   (if module-ref
                       options
                       (##cons (##list 'module-ref mod-ref)
                               options)))
                  (options
                   (if linker-name
                       options
                       (##cons (##list 'linker-name (##symbol->string mod-ref))
                               options))))
             (c#cf filename-or-source
                   options
                   output-filename-gen))))))

(define (##string-or-string-list? x)
  (or (##string? x)
      (let loop ((lst x))
        (cond ((##pair? lst)
               (and (##string? (##car lst))
                    (loop (##cdr lst))))
              ((##null? lst)
               #t)
              (else
               #f)))))

(define (##string-or-string-list-join x sep)
  (if (##string? x)
      x
      (##string-concatenate x sep)))

(define (##multiple-args-join x)
  (##string-or-string-list-join x "\n"))

(define (compile-file
         filename
         #!rest other;;;;;;;;;;
         #!key
         (options (macro-absent-obj))
         (output (macro-absent-obj))
         (base (macro-absent-obj))
         (cc (macro-absent-obj))
         (cc-options (macro-absent-obj))
         (ld-options-prelude (macro-absent-obj))
         (ld-options (macro-absent-obj))
         (pkg-config (macro-absent-obj))
         (pkg-config-path (macro-absent-obj))
         (expression (macro-absent-obj)))

  (macro-force-vars (filename)
    (macro-check-string filename 1 (compile-file filename . other) ;;;;;;
      (let* ((opts
              (if (##eq? options (macro-absent-obj))
                  '()
                  (macro-force-vars (options)
                    options)))
             (out
              (if (##eq? output (macro-absent-obj))
                  (##path-directory
                   (##path-normalize filename))
                  (macro-force-vars (output)
                    output)))
             (bas
              (if (##eq? base (macro-absent-obj))
                  #f
                  (macro-force-vars (base)
                    base)))
             (c
              (if (##eq? cc (macro-absent-obj))
                  #f
                  (macro-force-vars (cc)
                    cc)))
             (cc-opts
              (if (##eq? cc-options (macro-absent-obj))
                  '()
                  (macro-force-vars (cc-options)
                    cc-options)))
             (ld-opts-prelude
              (if (##eq? ld-options-prelude (macro-absent-obj))
                  '()
                  (macro-force-vars (ld-options-prelude)
                    ld-options-prelude)))
             (ld-opts
              (if (##eq? ld-options (macro-absent-obj))
                  '()
                  (macro-force-vars (ld-options)
                    ld-options)))
             (pkg-cfg
              (if (##eq? pkg-config (macro-absent-obj))
                  '()
                  (macro-force-vars (pkg-config)
                    pkg-config)))
             (pkg-cfg-path
              (if (##eq? pkg-config-path (macro-absent-obj))
                  '()
                  (macro-force-vars (pkg-config-path)
                    pkg-config-path)))
             (filename-or-source
              (if (##eq? expression (macro-absent-obj))
                  filename
                  (if (##source? expression)
                      expression
                      (##make-source
                       expression
                       (**make-locat (##path->container filename) 0 #f))))))
        (cond ((##not (or (##null? opts)
                          (##pair? opts)))
               (error "list expected for options: parameter")) ;;;;;;;
              ((##not (##string? out))
               (error "string expected for output: parameter")) ;;;;;;;;;;
              ((##not (or (##string? bas) (##eq? bas #f)))
               (error "string or #f expected for base: parameter")) ;;;;;;;;;;
              ((##not (or (##string? c) (##eq? c #f)))
               (error "string or #f expected for cc: parameter")) ;;;;;;;;;;
              ((##not (##string-or-string-list? cc-opts))
               (error "string or string list expected for cc-options: parameter")) ;;;;;;;;;;
              ((##not (##string-or-string-list? ld-opts-prelude))
               (error "string or string list expected for ld-options-prelude: parameter")) ;;;;;;;;;;
              ((##not (##string-or-string-list? ld-opts))
               (error "string or string list expected for ld-options: parameter")) ;;;;;;;;;;
              ((##not (##string-or-string-list? pkg-cfg))
               (error "string or string list expected for pkg-config: parameter")) ;;;;;;;;;;
              ((##not (##string-or-string-list? pkg-cfg-path))
               (error "string or string list expected for pkg-config-path: parameter")) ;;;;;;;;;;
              (else
               (##compile-file filename-or-source
                               opts
                               out
                               bas
                               c
                               cc-opts
                               ld-opts-prelude
                               ld-opts
                               pkg-cfg
                               pkg-cfg-path)))))))


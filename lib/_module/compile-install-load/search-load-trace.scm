
(define-prim (##install-module-set! x)
  (set! ##install-module x))

(define-prim (##search-or-else-install-module
              modref
              #!optional
              (search-order (##get-module-search-order)))
  (or (##search-module modref search-order)
      (and (##install-module modref)
           (##search-module modref search-order))))

(##get-module-set!
 (lambda (module-ref)

   (define (err)
     (##raise-module-not-found-exception
      ##get-module
      module-ref))

   (or (##lookup-registered-module module-ref)
       (let ((modref (##parse-module-ref (##symbol->string module-ref))))
         (if (##not modref)
             (err)
             (let ((mod-info (##search-or-else-install-module modref)))
               (if mod-info ;; found module?
                   (##get-module-from-file module-ref modref mod-info)
                   (err))))))))

(define-prim (##load-module-or-file
              module-or-file
              #!optional
              (script-callback (lambda (script-line script-path) #f)))

  (define (load-file)
    (##load module-or-file
            script-callback
            #t   ;; clone-cte?
            #t   ;; raise-os-exception?
            #f   ;; linker-name
            #f)) ;; quiet?

  (define (handle-script-callback mod mod-info)
    (let* ((module-descr
            (macro-module-module-descr mod))
           (meta-info
            (macro-module-descr-meta-info module-descr))
           (x
            (##assq 'script-line meta-info)))
      (if x
          (let ((y (##cdr x)))
            (script-callback (if (##pair? y) (##car y) y)
                             (and mod-info
                                  (##vector-ref mod-info 3)))))))

  (define (load-module-handling-script-callback mod mod-info)
    (handle-script-callback mod mod-info)
    (##load-module (macro-module-module-ref mod)))

  (let ((modref (##parse-module-ref module-or-file)))
    (if (##not modref)

        ;; not a valid module-ref syntax, so load as a file
        (load-file)

        (let* ((modstr (##modref->string modref))
               (module-ref (##string->symbol modstr))
               (mod (##lookup-registered-module module-ref)))
          (if mod

              ;; module is in the registered module table, so load it
              (load-module-handling-script-callback mod #f)

              (let ((mod-info (##search-or-else-install-module modref)))
                (if mod-info

                    ;; module was found somewhere in the module search order
                    ;; or in the initial current directory, so load it from
                    ;; the filesystem
                    (load-module-handling-script-callback
                     (##get-module-from-file module-ref modref mod-info)
                     mod-info)

                    ;; last resort is to load a file
                    (load-file))))))))

(define (##debug-modules-trace . info)
  (##repl
   (lambda (first port)
     (##write-string "*** " port)
     (##write info port)
     (##newline port)
     #t)))

(define ##debug-modules?
  (let* ((settings
          (##set-debug-settings! 0 0))
         (level
          (##fxwraplogical-shift-right
           (##fxand
            settings
            (macro-debug-settings-level-mask))
           (macro-debug-settings-level-shift))))
    (##fx>= level 4)))

(define-prim (##debug-modules?-set! x)
  (set! ##debug-modules? x))


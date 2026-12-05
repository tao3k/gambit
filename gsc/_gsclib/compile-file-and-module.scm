(define (##compile-file
         filename-or-source
         options
         output
         base
         cc
         cc-options
         ld-options-prelude
         ld-options
         pkg-config
         pkg-config-path)
  (let* ((options
          (##compile-options-normalize options))
         (target
          (##extract-target options)))

    (define type
      (cond ((##assq 'obj options)
             'obj)
            ((##assq 'exe options)
             'exe)
            (else
             'dyn)))

    (define (generate-next-version-of-object-file root)
      (let loop ((version 1))
        (let ((root-with-ext
               (##string-append root ".o" (##number->string version 10))))
          (if (##file-exists? root-with-ext)
              (loop (##fx+ version 1))
              root-with-ext))))

    (define (generate-output-filename root input-is-target-file?)
      (case type
        ((obj)
         (##string-append
          root
          ##os-obj-extension-string-saved))
        (else
         (if input-is-target-file?
             root
             (generate-next-version-of-object-file root)))))

    (let* ((filename
            (if (##source? filename-or-source)
                (##source-path filename-or-source)
                filename-or-source))
           (input-is-target-file?
            (##assoc (##path-extension filename)
                     (c#target-file-extensions target)))
           (target-filename
            (if input-is-target-file?
                filename
                (##string-append
                 (##path-strip-extension filename)
                 (##caar (c#target-file-extensions target)))))
           (expanded-output
            (##path-normalize output))
           (output-directory?
            (##not (##equal? expanded-output
                             (##path-strip-trailing-directory-separator
                              expanded-output))))
           (output-filename
            (if output-directory?
                (generate-output-filename
                 (##path-expand
                  (##path-strip-directory
                   (##path-strip-extension filename))
                  expanded-output)
                 input-is-target-file?)
                expanded-output))
           (output-dir
            (##path-directory output-filename))
           (output-filename-no-dir
            (##path-strip-directory output-filename))
           (module-ref
            (cond ((##assq 'module-ref options) => ##cadr)
                  (else #f)))
           (mod-ref
            (or module-ref
                (##string->symbol
                 (##path-strip-extension output-filename-no-dir))))
           (linker-name
            (cond ((##assq 'linker-name options) => ##cadr)
                  (else #f)))
           (link-name
            (or linker-name
                (if (##eq? type 'dyn)
                    output-filename-no-dir
                    (##symbol->string mod-ref))))
           (options
            (if module-ref
                options
                (##cons (##list 'module-ref mod-ref) options)))
           (options
            (if linker-name
                options
                (##cons (##list 'linker-name link-name) options))))
      (and (or input-is-target-file?
               (and (c#cf filename-or-source
                          options
                          (lambda () target-filename))
                    ;; Contract dead Scheme->C codegen heap before spawning
                    ;; the C compiler subprocess (cc1) to eliminate gsc+cc1
                    ;; dual-peak coexistence across parallel build workers.
                    (begin (##gc) #t)))
           (let* ((target-filename-relative-to-output-dir
                   (##path-relative-to-dir target-filename output-dir))
                  (exit-status
                   (##gambuild
                    (c#target-name target)
                    type
                    output-dir
                    (##assq 'verbose options)
                    (##gambuild-params
                     (##base-library-from-base base)
                     (##list target-filename-relative-to-output-dir)
                     output-filename-no-dir
                     cc
                     cc-options
                     ld-options-prelude
                     ld-options
                     pkg-config
                     pkg-config-path
                     target-filename-relative-to-output-dir))))
             (if (and (##not (##assq 'keep-temp options))
                      (##not (##string=? filename target-filename)))
                 (##delete-file target-filename))
             (if (##fx= exit-status 0)
                 output-filename
                 (##raise-error-exception
                  "target compilation or link failed while compiling"
                  (##list filename))))))))

(define (##build-module path target options)
  (let ((options
         (##compile-options-normalize options)))

    (define (get-option key default)
      (cond ((##assq key options) => ##cdr)
            (else default)))

    (let* ((module-dir
            (##path-normalize (##path-directory path)))
           (module-filename
            (##path-strip-directory path))
           (module-filename-noext
            (##path-strip-extension module-filename))
           (module-object-filename
            (##string-append module-filename-noext ".o1"))
           (build-subdir
            (##module-build-subdir-path module-dir module-filename-noext target))
           (cc
            (get-option 'cc #f))
           (cc-options
            (get-option 'cc-options '()))
           (ld-options-prelude
            (get-option 'ld-options-prelude '()))
           (ld-options
            (get-option 'ld-options '()))
           (pkg-config
            (get-option 'pkg-config '()))
           (pkg-config-path
            (get-option 'pkg-config-path '())))

      ;; create build subdirectory (removing it first to make sure it is empty)
      (##delete-file-or-directory build-subdir #t #f)
      (##create-directory build-subdir)

      (let* ((opts
              (##cons (##list 'target target)
                      (##cons
                       (##list 'linker-name module-object-filename)
                       options)))
             (target-file
              (##compile-file-to-target path opts build-subdir)))
        (and target-file
             (##compile-file
              target-file
              opts
              (##path-expand module-object-filename build-subdir)
              #f ;; base
              cc
              cc-options
              ld-options-prelude
              ld-options
              pkg-config
              pkg-config-path)
             build-subdir)))))


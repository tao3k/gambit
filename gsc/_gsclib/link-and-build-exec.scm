(define (##build-executable
         base
         obj-files
         options
         output-filename
         cc
         cc-options
         ld-options-prelude
         ld-options
         pkg-config
         pkg-config-path
         meta-info-file)
  (let* ((options
          (##compile-options-normalize options))
         (target
          (##extract-target options))
         (output-dir
          (##path-directory output-filename))
         (output-filename-no-dir
          (##path-strip-directory output-filename))
         (exit-status
          (##gambuild
           (c#target-name target)
           'exe
           output-dir
           (##assq 'verbose options)
           (##gambuild-params
            (##base-library-from-base base)
            (##map (lambda (path) (##path-relative-to-dir path output-dir))
                   obj-files)
            output-filename-no-dir
            cc
            cc-options
            ld-options-prelude
            ld-options
            pkg-config
            pkg-config-path
            meta-info-file))))
    (if (##fx= exit-status 0)
        output-filename
        (##raise-error-exception
         "target link failed while linking"
         obj-files))))

(define (##path-relative-to-dir path dir)
  (##path-normalize (##path-expand path) #t dir))

(define (##gambuild-params
         base-library
         input-filenames
         output-filename
         cc
         cc-options
         ld-options-prelude
         ld-options
         pkg-config
         pkg-config-path
         meta-info-file)
  (##fold-right
   (lambda (param params)
     (if param (##cons param params) params))
   '()
   (##list (and base-library
                (##cons "BASE_LIBRARY"
                        base-library))
           (and input-filenames
                (##cons "INPUT_FILENAMES"
                        (##multiple-args-join input-filenames)))
           (and output-filename
                (##cons "OUTPUT_FILENAME"
                        output-filename))
           (and cc
                (##cons "CC"
                        cc))
           (and cc-options
                (##cons "CC_OPTIONS"
                        (##multiple-args-join cc-options)))
           (and ld-options-prelude
                (##cons "LD_OPTIONS_PRELUDE"
                        (##multiple-args-join ld-options-prelude)))
           (and ld-options
                (##cons "LD_OPTIONS"
                        (##multiple-args-join ld-options)))
           (and pkg-config
                (##cons "PKG_CONFIG"
                        (##multiple-args-join pkg-config)))
           (and pkg-config-path
                (##cons "PKG_CONFIG_PATH"
                        (##multiple-args-join pkg-config-path)))
           (and meta-info-file
                (##cons "META_INFO_FILE"
                        meta-info-file)))))

(define (##gambuild
         target
         op
         output-dir
         verbose?
         params)

  (define prefix "GAMBUILD_")

  (define param-prefix
    (case op
      ((obj) "BUILD_OBJ_")
      ((dyn) "BUILD_DYN_")
      ((lib) "BUILD_LIB_")
      ((exe) "BUILD_EXE_")
      (else  "BUILD_OTHER_")))

  (let* ((path
          (##path-expand
           (##string-append "gambuild-"
                            (##symbol->string target)
                            ##os-bat-extension-string-saved)
           (##path-normalize-directory-existing "~~bin")))
         (add-vars ;; pass arguments in shell environment variables
          (##append
           (if verbose?
               (##shell-var-bindings
                (##list (##cons "VERBOSE" "yes"))
                prefix
                "")
               '())
           (##shell-var-bindings
            params
            param-prefix)
           (##shell-var-bindings
            (##shell-install-dirs '("include" "lib"))
            ""
            ""))))

    (##tty-mode-reset) ;; reset tty (in case subprocess needs to read tty)

    (##run-subprocess
     path
     (##list (##symbol->string op)) ;; single argument is operation
     #f  ;; don't capture output
     #f  ;; don't redirect stdin
     output-dir  ;; run in output directory
     add-vars)))

(define (##extract-target options)
  (let ((t (##assq 'target options)))
    (c#with-exception-handling
     (lambda ()
       (c#target-get
        (if (and (##pair? t)
                 (##pair? (##cdr t)))
            (##cadr t)
            (c#default-target)))))))

(define (link-incremental
         modules
         #!rest other;;;;;;;;;;
         #!key
         (output (macro-absent-obj))
         (linker-name (macro-absent-obj))
         (base (macro-absent-obj))
         (warnings? (macro-absent-obj)))
  (macro-force-vars (modules)
    (let loop ((lst modules) (rev-mods '()))
      (macro-force-vars (lst)
        (if (##pair? lst)
            (let ((m (##car lst)))
              (cond ((##string? m)
                     (loop (##cdr lst)
                           (##cons (##list m) rev-mods)))
                    ((and (##pair? m)
                          (##string? (##car m)))
                     (loop (##cdr lst)
                           (##cons m rev-mods)))
                    (else
                     (error "module list expected")))) ;;;;;;;;;;
            (let* ((out
                    (if (##eq? output (macro-absent-obj))
                        (##path-directory
                         (##path-normalize (##car (##car rev-mods))))
                        (macro-force-vars (output)
                          output)))
                   (link-name
                    (if (##eq? linker-name (macro-absent-obj))
                        #f
                        (macro-force-vars (linker-name)
                          linker-name)))
                   (bas
                    (if (##eq? base (macro-absent-obj))
                        #f
                        (macro-force-vars (base)
                          base)))
                   (warn?
                    (if (##eq? warnings? (macro-absent-obj))
                        #t
                        (macro-force-vars (warnings?)
                          warnings?))))
              (cond ((##not (##string? out))
                     (error "string expected for output: parameter")) ;;;;;;;;;;
                    ((##not (or (##not link-name) (##string? link-name)))
                     (error "string or #f expected for linker-name: parameter"));;;;;;;;;;
                    ((##not (or (##not bas) (##string? bas)))
                     (error "string or #f expected for base: parameter"));;;;;;;;;;
                    (else
                     (##link-incremental rev-mods
                                         out
                                         link-name
                                         bas
                                         warn?)))))))))

(define (##link-incremental rev-mods output linker-name base warnings?)
  (c#link-modules #t
                  (##cons (##list (or base (##default-base-linkfile)))
                          (##reverse rev-mods))
                  output
                  linker-name
                  warnings?))

(define (##default-base-linkfile)
  (let ((gambitdir-lib
         (parameterize
             ((##current-directory
               (##path-expand "~~lib")))
           (##current-directory))))
    (##string-append gambitdir-lib "_gambit")))

(define (##base-library-from-base base)
  base)

(define (link-flat
         modules
         #!rest other;;;;;;;;;;
         #!key
         (output (macro-absent-obj))
         (linker-name (macro-absent-obj))
         (warnings? (macro-absent-obj)))
  (macro-force-vars (modules)
    (let loop ((lst modules) (rev-mods '()))
      (macro-force-vars (lst)
        (if (##pair? lst)
            (let ((m (##car lst)))
              (cond ((##string? m)
                     (loop (##cdr lst)
                           (##cons (##list m) rev-mods)))
                    ((and (##pair? m)
                          (##string? (##car m)))
                     (loop (##cdr lst)
                           (##cons m rev-mods)))
                    (else
                     (error "module list expected")))) ;;;;;;;;;;
            (let* ((out
                    (if (##eq? output (macro-absent-obj))
                        (##path-directory
                         (##path-normalize (##car (##car rev-mods))))
                        (macro-force-vars (output)
                          output)))
                   (link-name
                    (if (##eq? linker-name (macro-absent-obj))
                        #f
                        (macro-force-vars (linker-name)
                          linker-name)))
                   (warn?
                    (if (##eq? warnings? (macro-absent-obj))
                        #t
                        (macro-force-vars (warnings?)
                          warnings?))))
              (cond ((##not (##string? out))
                     (error "string expected for output: parameter")) ;;;;;;;;;;
                    ((##not (or (##not link-name) (##string? link-name)))
                     (error "string or #f expected for linker-name: parameter"));;;;;;;;;;
                    (else
                     (##link-flat rev-mods
                                  out
                                  link-name
                                  warn?)))))))))

(define (##link-flat rev-mods output linker-name warnings?)
  (c#link-modules #f
                  (##reverse rev-mods)
                  output
                  linker-name
                  warnings?))

;; avoid errors when using -expansion
(let ((proc (lambda args (error "##c-code is not callable dynamically")))
      (c-code-var (##make-global-var '##c-code)))
  (##global-var-set! c-code-var proc)
  (##global-var-primitive-set! c-code-var proc))

;;;============================================================================

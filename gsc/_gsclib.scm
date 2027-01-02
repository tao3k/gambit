;;;============================================================================

;;; File: "_gsclib.scm"

;;; Copyright (c) 1994-2026 by Marc Feeley, All Rights Reserved.

(include "generic.scm")

;;;----------------------------------------------------------------------------

(set! make-global-environment ;; import runtime macros into compilation env
  (lambda ()

    (define (extract-macros cte)
      (if (##cte-top? cte)
        (env-frame #f '())
        (let ((parent-cte (##cte-parent-cte cte)))
          (if (##cte-macro? cte)
            (env-macro (extract-macros parent-cte)
                       (##cte-macro-name cte)
                       (##cte-macro-descr cte))
            (extract-macros parent-cte)))))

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
      (let* ((opt-empty?
              (lambda (x)
                (or (##not x)
                    (##null? x)
                    (and (##string? x) (##string=? x "")))))
             (simple-cc-opts?
              (or (opt-empty? cc-options)
                  (and (##string? cc-options)
                       (##string=? cc-options "-g"))
                  (and (##pair? cc-options)
                       (##null? (##cdr cc-options))
                       (##string? (##car cc-options))
                       (##string=? (##car cc-options) "-g"))))
             ;; Native .o eligibility already rejects every module with C FFI
             ;; (c-decls/c-inits/c-objs/c-lambda), so pure-Scheme modules only
             ;; need to guard against custom -D preprocessor ABI overrides.
             (native-cc-opts-ok?
              (let ((no-dash-D?
                     (lambda (s)
                       (let ((len (##string-length s)))
                         (let loop ((i 0))
                           (if (##fx>= i len)
                               #t
                               (if (and (##char=? (##string-ref s i) #\-)
                                        (##fx< (##fx+ i 1) len)
                                        (##char=? (##string-ref s (##fx+ i 1)) #\D)
                                        (or (##fx= i 0)
                                            (##char=? (##string-ref s (##fx- i 1)) #\space)))
                                   #f
                                   (loop (##fx+ i 1)))))))))
                (cond
                 ((opt-empty? cc-options) #t)
                 ((##string? cc-options) (no-dash-D? cc-options))
                 ((##pair? cc-options)
                  (let loop ((lst cc-options))
                    (cond
                     ((##null? lst) #t)
                     ((and (##string? (##car lst)) (no-dash-D? (##car lst)))
                      (loop (##cdr lst)))
                     (else #f))))
                 (else #f))))
             (try-mir-dyn?
              (and (##not input-is-target-file?)
                   (##eq? (c#target-name target) 'C)
                   (##eq? type 'dyn)
                   (opt-empty? cc)
                   simple-cc-opts?
                   (opt-empty? ld-options-prelude)
                   (opt-empty? ld-options)
                   (opt-empty? pkg-config)
                   (opt-empty? pkg-config-path)
                   (##not (##assq 'keep-temp options))
                   (c#targ-direct-mir-dyn-enabled?)))
             (try-native-obj?
              (and (##not input-is-target-file?)
                   (##eq? (c#target-name target) 'C)
                   (##eq? type 'obj)
                   (opt-empty? cc)
                   native-cc-opts-ok?
                   (opt-empty? ld-options-prelude)
                   (opt-empty? ld-options)
                   (opt-empty? pkg-config)
                   (opt-empty? pkg-config-path)
                   (c#targ-native-obj-enabled?)))
             (try-native-dyn?
              (and (##not input-is-target-file?)
                   (##eq? (c#target-name target) 'C)
                   (##eq? type 'dyn)
                   (opt-empty? cc)
                   native-cc-opts-ok?
                   (opt-empty? pkg-config)
                   (opt-empty? pkg-config-path)
                   (c#targ-native-obj-enabled?)))
             (nat-dyn-obj-filename
              (and try-native-dyn?
                   (##string-append output-filename ".nat.o")))
             (mir-dyn-emitted? #f)
             (native-obj-emitted? #f)
             (native-dyn-emitted? #f)
             (compiled-ok?
              (or input-is-target-file?
                  (cond
                   ((or try-native-obj? try-native-dyn?)
                    (let ((prev-out c#targ-native-obj-output)
                          (prev-em  c#targ-native-obj-emitted?)
                          (prev-kt  c#targ-native-obj-keep-temp?)
                          (prev-dyn c#targ-native-obj-dynamic?))
                      (##dynamic-wind
                       (lambda ()
                         (c#targ-native-obj-output-set!
                          (if try-native-dyn? nat-dyn-obj-filename output-filename))
                         (c#targ-native-obj-emitted?-set! #f)
                         (c#targ-native-obj-keep-temp?-set!
                          (and try-native-obj?
                               (##not (##not (##assq 'keep-temp options)))))
                         (c#targ-native-obj-dynamic?-set! try-native-dyn?))
                       (lambda ()
                         (let ((res (c#cf filename-or-source
                                          options
                                          (lambda () target-filename))))
                           (if try-native-dyn?
                               (set! native-dyn-emitted? c#targ-native-obj-emitted?)
                               (set! native-obj-emitted? c#targ-native-obj-emitted?))
                           res))
                       (lambda ()
                         (c#targ-native-obj-output-set! prev-out)
                         (c#targ-native-obj-emitted?-set! prev-em)
                         (c#targ-native-obj-keep-temp?-set! prev-kt)
                         (c#targ-native-obj-dynamic?-set! prev-dyn)))))
                   (try-mir-dyn?
                    (let ((prev-out c#targ-direct-mir-dyn-output)
                          (prev-em  c#targ-direct-mir-dyn-emitted?))
                      (##dynamic-wind
                       (lambda ()
                         (c#targ-direct-mir-dyn-output-set! output-filename)
                         (c#targ-direct-mir-dyn-emitted?-set! #f))
                       (lambda ()
                         (let ((res (c#cf filename-or-source
                                          options
                                          (lambda () target-filename))))
                           (set! mir-dyn-emitted? c#targ-direct-mir-dyn-emitted?)
                           res))
                       (lambda ()
                         (c#targ-direct-mir-dyn-output-set! prev-out)
                         (c#targ-direct-mir-dyn-emitted?-set! prev-em)))))
                   (else
                    (let ((is-c2m?
                           (and (##string? cc)
                                (let ((n (##string-length cc)))
                                  (or (##string=? cc "c2m")
                                      (and (##fx>= n 4)
                                           (##string=? (##substring cc (##fx- n 4) n)
                                                       "/c2m")))))))
                      (if is-c2m?
                          (let ((prev c#targ-direct-mir-override?))
                            (c#targ-direct-mir-override?-set! #t)
                            (let ((res (c#cf filename-or-source
                                             options
                                             (lambda () target-filename))))
                              (c#targ-direct-mir-override?-set! prev)
                              res))
                          (c#cf filename-or-source
                                options
                                (lambda () target-filename)))))))))
        (and compiled-ok?
             (cond
              ((or mir-dyn-emitted? native-obj-emitted?)
               output-filename)
              (native-dyn-emitted?
               (let* ((nat-obj-rel
                       (##path-relative-to-dir nat-dyn-obj-filename output-dir))
                      (exit-status
                       (##dynamic-wind
                        (lambda () #f)
                        (lambda ()
                          (##gambuild
                           (c#target-name target)
                           'dyn
                           output-dir
                           (##assq 'verbose options)
                           (##gambuild-params
                            (##base-library-from-base base)
                            (##list nat-obj-rel)
                            output-filename-no-dir
                            cc
                            ""
                            ld-options-prelude
                            ld-options
                            ""
                            ""
                            "")))
                        (lambda ()
                          (if (and (##not (##assq 'keep-temp options))
                                   (##file-exists? nat-dyn-obj-filename))
                              (##delete-file nat-dyn-obj-filename))))))
                 (if (##fx= exit-status 0)
                     output-filename
                     (##raise-error-exception
                      "target compilation or link failed while compiling"
                      (##list filename)))))
              (else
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
                     (let ((mir-filename
                            (##string-append (##path-strip-extension target-filename)
                                             ".mir")))
                       (##delete-file target-filename)
                       (if (##file-exists? mir-filename)
                           (##delete-file mir-filename))))
                 (if (##fx= exit-status 0)
                     output-filename
                     (##raise-error-exception
                      "target compilation or link failed while compiling"
                      (##list filename)))))))))))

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

(define ##gambuild-direct-c-cache #f)

(define (##gambuild-str-prefix? str pfx)
  (let ((slen (##string-length str))
        (plen (##string-length pfx)))
    (and (##fx>= slen plen)
         (let loop ((i 0))
           (cond ((##fx= i plen) #t)
                 ((##char=? (##string-ref str i) (##string-ref pfx i))
                  (loop (##fx+ i 1)))
                 (else #f))))))

(define (##gambuild-str-suffix? str sfx)
  (let ((slen (##string-length str))
        (xlen (##string-length sfx)))
    (and (##fx>= slen xlen)
         (let ((off (##fx- slen xlen)))
           (let loop ((i 0))
             (cond ((##fx= i xlen) #t)
                   ((##char=? (##string-ref str (##fx+ off i))
                              (##string-ref sfx i))
                    (loop (##fx+ i 1)))
                   (else #f)))))))

(define (##gambuild-str-contains-char? str ch)
  (let ((len (##string-length str)))
    (let loop ((i 0))
      (and (##fx< i len)
           (or (##char=? (##string-ref str i) ch)
               (loop (##fx+ i 1)))))))

(define (##gambuild-str-replace-all str needle repl)
  (let ((slen (##string-length str))
        (nlen (##string-length needle)))
    (if (##fx= nlen 0)
        str
        (let loop ((seg-start 0) (i 0) (parts '()))
          (if (##fx> (##fx+ i nlen) slen)
              (if (##null? parts)
                  str
                  (##apply ##string-append
                           (##reverse (##cons (##substring str seg-start slen) parts))))
              (let match ((j 0))
                (cond ((##fx= j nlen)
                       (loop (##fx+ i nlen)
                             (##fx+ i nlen)
                             (##cons repl
                                     (##cons (##substring str seg-start i) parts))))
                      ((##char=? (##string-ref str (##fx+ i j))
                                 (##string-ref needle j))
                       (match (##fx+ j 1)))
                      (else
                       (loop seg-start (##fx+ i 1) parts)))))))))

(define (##gambuild-split-safe-tokens str)
  (let ((len (##string-length str)))
    (let loop ((i 0) (acc '()))
      (let skip ((k i))
        (if (##fx>= k len)
            (##reverse acc)
            (let ((c (##string-ref str k)))
              (if (or (##char=? c #\space)
                      (##char=? c #\tab)
                      (##char=? c #\newline)
                      (##char=? c #\return))
                  (skip (##fx+ k 1))
                  (let scan ((j k))
                    (if (##fx>= j len)
                        (##reverse (##cons (##substring str k j) acc))
                        (let ((ch (##string-ref str j)))
                          (cond ((or (##char=? ch #\space)
                                     (##char=? ch #\tab)
                                     (##char=? ch #\newline)
                                     (##char=? ch #\return))
                                 (loop (##fx+ j 1)
                                       (##cons (##substring str k j) acc)))
                                ((or (##char=? ch #\$)
                                     (##char=? ch #\`)
                                     (##char=? ch #\;)
                                     (##char=? ch #\|)
                                     (##char=? ch #\&)
                                     (##char=? ch #\<)
                                     (##char=? ch #\>)
                                     (##char=? ch #\*)
                                     (##char=? ch #\?)
                                     (##char=? ch #\')
                                     (##char=? ch #\")
                                     (##char=? ch #\\))
                                 #f)
                                (else
                                 (scan (##fx+ j 1))))))))))))))

(define (##gambuild-parse-sh-dquoted line key)
  (let* ((len (##string-length line))
         (start (let skip ((i 0))
                  (if (and (##fx< i len)
                           (or (##char=? (##string-ref line i) #\space)
                               (##char=? (##string-ref line i) #\tab)))
                      (skip (##fx+ i 1))
                      i)))
         (klen (##string-length key))
         (eq-pos (##fx+ start klen)))
    (and (##fx< (##fx+ eq-pos 2) len)
         (let match ((i 0))
           (cond ((##fx= i klen) #t)
                 ((##char=? (##string-ref line (##fx+ start i))
                            (##string-ref key i))
                  (match (##fx+ i 1)))
                 (else #f)))
         (##char=? (##string-ref line eq-pos) #\=)
         (##char=? (##string-ref line (##fx+ eq-pos 1)) #\")
         (##char=? (##string-ref line (##fx- len 1)) #\")
         (let ((body (##substring line (##fx+ eq-pos 2) (##fx- len 1))))
           ;; Unescape \\, \", \$ inside double-quoted shell literal.
           (let ((blen (##string-length body)))
             (let loop ((i 0) (chars '()))
               (if (##fx>= i blen)
                   (##list->string (##reverse chars))
                   (let ((c (##string-ref body i)))
                     (if (and (##char=? c #\\) (##fx< (##fx+ i 1) blen))
                         (let ((nxt (##string-ref body (##fx+ i 1))))
                           (if (or (##char=? nxt #\\)
                                   (##char=? nxt #\")
                                   (##char=? nxt #\$)
                                   (##char=? nxt #\`))
                               (loop (##fx+ i 2) (##cons nxt chars))
                               (loop (##fx+ i 1) (##cons c chars))))
                         (loop (##fx+ i 1) (##cons c chars)))))))))))

(define (##gambuild-load-direct-c-spec path)
  (let ((info (##file-info path #t #f)))
    (and info
         (let ((mtime (##time->seconds (##file-info-last-modification-time info))))
           (if (and (##pair? ##gambuild-direct-c-cache)
                    (##string=? (##car ##gambuild-direct-c-cache) path)
                    (##equal? (##cadr ##gambuild-direct-c-cache) mtime))
               (##cddr ##gambuild-direct-c-cache)
               (let ((spec
                      (let ((port (##with-exception-catcher
                                   (lambda (e) #f)
                                   (lambda () (##open-input-file path)))))
                        (and port
                             (let ((first (##read-line port)))
                               (if (not (and (##string? first)
                                             (##string=? first "#! /bin/sh")))
                                   (begin
                                     (##close-input-port port)
                                     #f)
                                   (let loop ((n 0)
                                              (def-cor #f)
                                              (def-ld #f)
                                              (c-comp #f)
                                              (f-opt #f)
                                              (f-obj #f)
                                              (f-dyn #f)
                                              (d-obj #f)
                                              (d-dyn #f)
                                              (b-obj #f)
                                              (b-dyn #f)
                                              (pch-mode #f))
                                     (let ((ln (if (##fx< n 70)
                                                   (##read-line port)
                                                   #!eof)))
                                       (if (##eof-object? ln)
                                           (begin
                                             (##close-input-port port)
                                             (and def-cor def-ld c-comp f-opt
                                                  f-obj f-dyn d-obj d-dyn
                                                  b-obj b-dyn pch-mode
                                                  (##string=?
                                                   b-obj
                                                   "${C_COMPILER} ${FLAGS_OPT} ${FLAGS_OBJ} ${DEFS_OBJ} -I\"${GAMBITDIR_INCLUDE}\" -c -o ${BUILD_OBJ_OUTPUT_FILENAME_PARAM} ${BUILD_OBJ_CC_OPTIONS_PARAM} ${BUILD_OBJ_INPUT_FILENAMES_PARAM}")
                                                  (##string=?
                                                   b-dyn
                                                   "${C_COMPILER} ${FLAGS_OPT} ${FLAGS_DYN} ${DEFS_DYN} -I\"${GAMBITDIR_INCLUDE}\" -o ${BUILD_DYN_OUTPUT_FILENAME_PARAM} ${BUILD_DYN_CC_OPTIONS_PARAM} ${BUILD_DYN_LD_OPTIONS_PRELUDE_PARAM} ${BUILD_DYN_INPUT_FILENAMES_PARAM} ${BUILD_DYN_LD_OPTIONS_PARAM}")
                                                  (let* ((f-obj-x (##gambuild-str-replace-all
                                                                   (##gambuild-str-replace-all
                                                                    f-obj "${CORCXXFLAGS_GAMBUILD}" def-cor)
                                                                   "${LDFLAGS_GAMBUILD}" def-ld))
                                                         (f-dyn-x (##gambuild-str-replace-all
                                                                   (##gambuild-str-replace-all
                                                                    f-dyn "${CORCXXFLAGS_GAMBUILD}" def-cor)
                                                                   "${LDFLAGS_GAMBUILD}" def-ld))
                                                         (cc-toks (##gambuild-split-safe-tokens c-comp))
                                                         (opt-toks (##gambuild-split-safe-tokens f-opt))
                                                         (obj-toks (##gambuild-split-safe-tokens f-obj-x))
                                                         (dyn-toks (##gambuild-split-safe-tokens f-dyn-x))
                                                         (dobj-toks (##gambuild-split-safe-tokens d-obj))
                                                         (ddyn-toks (##gambuild-split-safe-tokens d-dyn)))
                                                    (and (##pair? cc-toks)
                                                         opt-toks obj-toks dyn-toks
                                                         dobj-toks ddyn-toks
                                                         (let ((exe (##car cc-toks)))
                                                           (and (##not (##string=? exe "c2m"))
                                                                (##not (##gambuild-str-suffix? exe "/c2m"))
                                                                (##vector
                                                                 exe
                                                                 (##append (##cdr cc-toks)
                                                                           opt-toks
                                                                           obj-toks
                                                                           dobj-toks)
                                                                 (##append (##cdr cc-toks)
                                                                           opt-toks
                                                                           dyn-toks
                                                                           ddyn-toks)
                                                                 pch-mode
                                                                 (##append (##cdr cc-toks)
                                                                           dyn-toks))))))))
                                           (loop (##fx+ n 1)
                                                 (or def-cor (##gambuild-parse-sh-dquoted ln "GAMBUILD_DEFAULT_CORCXXFLAGS"))
                                                 (or def-ld  (##gambuild-parse-sh-dquoted ln "LDFLAGS_GAMBUILD"))
                                                 (or c-comp  (##gambuild-parse-sh-dquoted ln "C_COMPILER"))
                                                 (or f-opt   (##gambuild-parse-sh-dquoted ln "FLAGS_OPT"))
                                                 (or f-obj   (##gambuild-parse-sh-dquoted ln "FLAGS_OBJ"))
                                                 (or f-dyn   (##gambuild-parse-sh-dquoted ln "FLAGS_DYN"))
                                                 (or d-obj   (##gambuild-parse-sh-dquoted ln "DEFS_OBJ"))
                                                 (or d-dyn   (##gambuild-parse-sh-dquoted ln "DEFS_DYN"))
                                                 (or b-obj   (##gambuild-parse-sh-dquoted ln "BUILD_OBJ"))
                                                 (or b-dyn   (##gambuild-parse-sh-dquoted ln "BUILD_DYN"))
                                                 (or pch-mode (##gambuild-parse-sh-dquoted ln "GAMBIT_PCH_MODE"))))))))))))
                 (set! ##gambuild-direct-c-cache (##cons path (##cons mtime spec)))
                 spec))))))

(define (##gambuild-c-file-simple? c-path)
  (let ((port (##with-exception-catcher
               (lambda (e) #f)
               (lambda () (##open-input-file c-path)))))
    (and port
         (let ((first (##read-line port)))
           (if (not (and (##string? first)
                         (##string=? first "#ifdef ___LINKER_INFO")))
               (begin
                 (##close-input-port port)
                 #t)
               (let loop ()
                 (let ((ln (##read-line port)))
                   (cond ((or (##eof-object? ln)
                              (##string=? ln "#else"))
                          (##close-input-port port)
                          #t)
                         ((or (##gambuild-str-prefix? ln " #|*/\"*/\"cc-options|#")
                              (##gambuild-str-prefix? ln " #|*/\"*/\"ld-options|#")
                              (##gambuild-str-prefix? ln " #|*/\"*/\"ld-options-prelude|#")
                              (##gambuild-str-prefix? ln " #|*/\"*/\"pkg-config|#")
                              (##gambuild-str-prefix? ln " #|*/\"*/\"pkg-config-path|#")
                              (##gambuild-str-prefix? ln " #|*/\"*/\"host-shards|#"))
                          (##close-input-port port)
                          #f)
                         (else
                          (loop))))))))))

(define (##gambuild-resolve-warm-pch pch-mode include-dir op g?)
  (cond ((##string=? pch-mode "")
         '())
        ((or (##string=? pch-mode "include-pch")
             (##string=? pch-mode "include-gch"))
         (let* ((suffix (if (##eq? op 'dyn)
                            (if g? "-dyn-g" "-dyn")
                            (if g? "-g" "")))
                (gambit-h (##path-expand "gambit.h" include-dir))
                (pch-hdr (##path-expand
                          (##string-append "gambit" suffix "-pch.h")
                          include-dir))
                (pch-target (##path-expand
                             (if (##string=? pch-mode "include-pch")
                                 (##string-append "gambit" suffix ".h.pch")
                                 (##string-append "gambit" suffix "-pch.h.gch"))
                             include-dir))
                (pch-stamp (##path-expand
                            (##string-append "gambit" suffix ".pch.dir")
                            include-dir))
                (h-info (##file-info gambit-h #t #f))
                (hdr-info (##file-info pch-hdr #t #f))
                (t-info (##file-info pch-target #t #f)))
           (and h-info hdr-info t-info
                (>= (##time->seconds (##file-info-last-modification-time t-info))
                    (##time->seconds (##file-info-last-modification-time h-info)))
                (let ((st-port (##with-exception-catcher
                                (lambda (e) #f)
                                (lambda () (##open-input-file pch-stamp)))))
                  (and st-port
                       (let ((st-dir (##read-line st-port)))
                         (##close-input-port st-port)
                         (and (##string? st-dir)
                              (or (##string=? st-dir include-dir)
                                  (let ((norm-st
                                         (##with-exception-catcher
                                          (lambda (e) #f)
                                          (lambda ()
                                            (##path-strip-trailing-directory-separator
                                             (##path-normalize-directory-existing st-dir))))))
                                    (and norm-st (##string=? norm-st include-dir))))
                              (if (##string=? pch-mode "include-pch")
                                  (##list "-include-pch" pch-target)
                                  (##list "-include" pch-hdr)))))))))
        (else #f)))

(define (##gambuild-param-ref params key)
  (let loop ((lst params))
    (cond ((##not (##pair? lst)) #f)
          ((##string=? (##caar lst) key) (##cdar lst))
          (else (loop (##cdr lst))))))

(define (##gambuild-try-direct-c-exec path op output-dir params)
  (and (or (##eq? op 'obj) (##eq? op 'dyn))
       (##not (let ((v (##getenv "GAMBUILD_VERBOSE" #f)))
                (and (##string? v) (##fx> (##string-length v) 0))))
       (##eq? (##getenv "CORCXXFLAGS_GAMBUILD" #f) #f)
       (##eq? (##getenv "LDFLAGS_GAMBUILD" #f) #f)
       (##eq? (##getenv "GAMBUILD_PURE_SHARD_CC" #f) #f)
       (##eq? (##getenv "GAMBUILD_PURE_SHARD_CFLAGS" #f) #f)
       (let ((cc (##gambuild-param-ref params "CC"))
             (pc (##gambuild-param-ref params "PKG_CONFIG"))
             (pcp (##gambuild-param-ref params "PKG_CONFIG_PATH"))
             (ldp (##gambuild-param-ref params "LD_OPTIONS_PRELUDE"))
             (ld (##gambuild-param-ref params "LD_OPTIONS"))
             (cco (##gambuild-param-ref params "CC_OPTIONS"))
             (in-f (##gambuild-param-ref params "INPUT_FILENAMES"))
             (out-f (##gambuild-param-ref params "OUTPUT_FILENAME"))
             (meta-f (##gambuild-param-ref params "META_INFO_FILE")))
         (and (or (##not cc) (##string=? cc ""))
              (or (##not pc) (##string=? pc ""))
              (or (##not pcp) (##string=? pcp ""))
              (##string? in-f)
              (##fx> (##string-length in-f) 0)
              (##not (##gambuild-str-contains-char? in-f #\newline))
              (##string? out-f)
              (##fx> (##string-length out-f) 0)
              ;; Fast direct-link path for pre-compiled native .o -> dynamic .o1
              (if (and (##eq? op 'dyn)
                       (##gambuild-str-suffix? in-f ".o")
                       (or (##not cco) (##string=? cco "")))
                  (let ((ldp-toks (if (and (##string? ldp) (##fx> (##string-length ldp) 0))
                                      (##gambuild-split-safe-tokens ldp)
                                      '()))
                        (ld-toks  (if (and (##string? ld) (##fx> (##string-length ld) 0))
                                      (##gambuild-split-safe-tokens ld)
                                      '()))
                        (spec     (##gambuild-load-direct-c-spec path)))
                    (and ldp-toks ld-toks spec
                         (let* ((exe (##vector-ref spec 0))
                                (dyn-link (##vector-ref spec 4))
                                (has-bundle?
                                 (let lp ((xs dyn-link))
                                   (and (##pair? xs)
                                        (or (##string=? (##car xs) "-bundle")
                                            (lp (##cdr xs))))))
                                (has-dyn-lookup?
                                 (let lp ((xs (##append dyn-link ldp-toks ld-toks)))
                                   (and (##pair? xs)
                                        (or (##string=? (##car xs) "-Wl,-undefined,dynamic_lookup")
                                            (##string=? (##car xs) "dynamic_lookup")
                                            (lp (##cdr xs))))))
                                (mac-extra
                                 (if (and has-bundle? (##not has-dyn-lookup?))
                                     (##list "-Wl,-undefined,dynamic_lookup")
                                     '()))
                                (args
                                 (##append dyn-link
                                           (##list "-o" out-f)
                                           ldp-toks
                                           (##list in-f)
                                           ld-toks
                                           mac-extra)))
                           (##tty-mode-reset)
                           (##run-subprocess exe args #f #f output-dir '()))))
                  (and (or (##not ldp) (##string=? ldp ""))
                       (or (##not ld) (##string=? ld ""))
                       (or (##not meta-f) (##string=? meta-f "") (##string=? meta-f in-f))
                       (let ((cco-toks (if (and (##string? cco)
                                                (##fx> (##string-length cco) 0))
                                           (##gambuild-split-safe-tokens cco)
                                           '())))
                         (and cco-toks
                              (or (##null? cco-toks)
                                  (and (##null? (##cdr cco-toks))
                                       (##string=? (##car cco-toks) "-g")))
                              (let* ((g? (##pair? cco-toks))
                                     (spec (##gambuild-load-direct-c-spec path)))
                                (and spec
                                     (let* ((inc-dir
                                             (##path-strip-trailing-directory-separator
                                              (##path-normalize-directory-existing "~~include")))
                                            (pch-args
                                             (##gambuild-resolve-warm-pch
                                              (##vector-ref spec 3) inc-dir op g?))
                                            (full-in
                                             (##path-expand in-f output-dir)))
                                       (and pch-args
                                            (##gambuild-c-file-simple? full-in)
                                            (let* ((exe (##vector-ref spec 0))
                                                   (base-args
                                                    (if (##eq? op 'obj)
                                                        (##vector-ref spec 1)
                                                        (##vector-ref spec 2)))
                                                   (inc-arg (##string-append "-I" inc-dir))
                                                   (tail-args
                                                    (if (##eq? op 'obj)
                                                        (##append
                                                         (##list inc-arg "-c" "-o" out-f)
                                                         pch-args
                                                         cco-toks
                                                         (##list in-f))
                                                        (##append
                                                         (##list inc-arg "-o" out-f)
                                                         pch-args
                                                         cco-toks
                                                         (##list in-f)))))
                                              (##tty-mode-reset)
                                              (##run-subprocess
                                               exe
                                               (##append base-args tail-args)
                                               #f
                                               #f
                                               output-dir
                                               '()))))))))))))))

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

  (let ((path
         (##path-expand
          (##string-append "gambuild-"
                           (##symbol->string target)
                           ##os-bat-extension-string-saved)
          (##path-normalize-directory-existing "~~bin"))))
    (or (and (##eq? target 'C)
             (##not verbose?)
             (##gambuild-try-direct-c-exec path op output-dir params))
        (let ((add-vars ;; pass arguments in shell environment variables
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
           add-vars)))))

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

;;;----------------------------------------------------------------------------

(define (##compile-mod top-cte src module-ref module-root modref-path script-line)
  (##compile-in-new-compilation-ctx
   top-cte
   src
   #f
   (lambda (cte src tail?)
     (if script-line
         (##compilation-meta-info-add! 'script-line script-line))
     (##compilation-module-ref-set! module-ref)
     (let ((comp-scope (##compilation-scope)));;TODO: deprecated interface
       (##table-set! comp-scope '##module-root module-root)
       (##table-set! comp-scope '##modref-path modref-path))
     (let ((tail? #f))
       (##comp-top top-cte src tail?)))))

(define-prim (##get-module-from-file module-ref modref mod-info)

  (define (err)
    (##raise-module-not-found-exception
     ##get-module
     module-ref))

  (define (search-for-highest-object-file path-noext stop-at-first?)
    (let loop ((version 1)
               (highest-object-file-path #f)
               (highest-object-file-info #f))
      (let* ((resolved-path
              (##path-resolve
               (##string-append path-noext
                                ".o"
                                (##number->string version 10))))
             (_
              (and ##debug-modules?
                   (##debug-modules-trace 'path-exists? resolved-path)))
             (resolved-info
              (##file-info-aux resolved-path))
             (resolved-path-exists?
              (##not (##fixnum? resolved-info))))
        (if resolved-path-exists?
            (if stop-at-first?
                (##vector resolved-path
                          resolved-info)
                (loop (##fx+ version 1)
                      resolved-path
                      resolved-info))
            (and highest-object-file-path
                 (##vector highest-object-file-path
                           highest-object-file-info))))))

;;  (pp `(##get-module-from-file module-ref: ,module-ref modref: ,(##vector-copy modref) mod-info: ,mod-info))

  (let ((mod-dir            (##vector-ref mod-info 0))
        (mod-filename-noext (##vector-ref mod-info 1))
        (ext                (##vector-ref mod-info 2))
        (mod-path           (##vector-ref mod-info 3))
        (port               (##vector-ref mod-info 4))
        (root               (##vector-ref mod-info 5))
        (path               (##vector-ref mod-info 6)))

    (define (get-from-source-file)
      (let ((x
             (##read-all-as-a-begin-expr-from-port
              port
              ##main-readtable
              ##wrap-datum
              ##unwrap-datum
              (##cdr ext) ;; start-syntax
              #t          ;; close-port?
              '())))
        (if (##fixnum? x)
            (##raise-os-exception
             #f
             x
             ##get-module
             module-ref)
            (let* ((script-line
                    (##vector-ref x 0))
                   (src
                    (##vector-ref x 1))
                   (module-name
                    (##symbol->string module-ref)))
              (##call-with-values
               (lambda ()
                 (##compile-mod
                  (##top-cte-clone ##interaction-cte)
                  (##sourcify src (##make-source #f #f))
                  module-ref
                  root
                  path
                  script-line))
               (lambda (code comp-ctx)
                 (let* ((supply-modules
                         (let ((mods (macro-compilation-ctx-supply-modules comp-ctx)))
                           (##list->vector
                            (if (##not (##memq module-ref mods))
                                (##append (##list module-ref) mods)
                                mods))))
                        (demand-modules
                         (let ((mods (macro-compilation-ctx-demand-modules comp-ctx)))
                           (##list->vector mods)))
                        (meta-info
                         (##meta-info->alist
                          (macro-compilation-ctx-meta-info comp-ctx)))
                        (module-descr
                         (macro-make-module-descr
                          supply-modules
                          demand-modules
                          meta-info
                          0
                          (lambda ()
                            (let ((rte #f))
                              (macro-code-run code)))
                          #f)))
                   (macro-code-parent-set!
                    code
                    (macro-make-code-attributes
                     supply-modules
                     demand-modules
                     meta-info
                     code))
                   ;;(pp (list 'code-parent= (##subvector (##vector-copy (macro-code-parent code)) 0 3)))
                   (##register-module-descrs (##vector module-descr))
                   (or (##lookup-registered-module module-ref)
                       (err)))))))))

    (define (get-from-object-file path-and-info)
      (##close-port port)
      (let* ((path
              (##vector-ref path-and-info 0))
             (linker-name
              (##path-strip-directory path))
             (_
              (and ##debug-modules?
                   (##debug-modules-trace '##os-load-object-file path linker-name)))
             (result
              (##os-load-object-file path linker-name)))

        (define (raise-error code)
          (if (##fixnum? code)
              (##raise-os-exception #f code ##get-module module-ref)
              (##raise-os-exception code #f ##get-module module-ref)))

        (cond ((##not (##vector? result))
               (raise-error result))
              ((##fx= 2 (##vector-length result))
               (raise-error (##vector-ref result 0)))
              (else
               (let ((module-descrs (##vector-ref result 0)))
                 (##register-module-descrs module-descrs)
                 (or (##lookup-registered-module module-ref)
                     (err)))))))

    (define (search-for-object-file dir stop-at-first?)
      (search-for-highest-object-file
       (##path-expand mod-filename-noext dir)
       stop-at-first?))

    (let* ((build-subdir-path
            (##module-build-subdir-path mod-dir
                                        mod-filename-noext
                                        (macro-target)))
           (object-file-path-and-info
            (or (search-for-object-file build-subdir-path #t)
                (search-for-object-file mod-dir #f))))

      (cond ((and object-file-path-and-info
                  ;; check that the object file is not older than the
                  ;; source file
                  (let ((mod-path-info
                         (##file-info-aux mod-path)))
                    (and mod-path-info ;; source file (still) exists
                         (##not (##fl<
                                 (macro-time-point
                                  (macro-file-info-last-modification-time
                                   (##vector-ref object-file-path-and-info 1)))
                                 (macro-time-point
                                  (macro-file-info-last-modification-time
                                   mod-path-info)))))))
             (get-from-object-file object-file-path-and-info))

            ((##file-exists?
              (##path-expand
               (##string-append mod-filename-noext "._must-build_")
               mod-dir))

             ;; run a subprocess to build module
             (##build-module-subprocess
              mod-path
              (macro-target)
              (##list (##list 'module-ref module-ref)))

             (let ((object-file-path-and-info
                    (search-for-object-file build-subdir-path #t)))
               (if object-file-path-and-info
                   (get-from-object-file object-file-path-and-info)
                   (get-from-source-file))))

            (else
             (get-from-source-file))))))

(define-prim (##build-module-subprocess path target options)

  (define (install-dir name rest)
    (let ((dir (##os-path-gambitdir-map-lookup name)))
      (if dir
          (##cons (##string-append "~~" name "=" dir) rest)
          rest)))

  (let* ((gsc-path
          (##path-expand
           (##string-append "gsc-script"
                            ##os-bat-extension-string-saved)
           (##path-normalize-directory-existing "~~bin")))
         (arguments
          (##list (##string-concatenate
                   (##cons (##string-append "-:=" (##os-path-gambitdir))
                           (install-dir "lib"
                                        (install-dir "userlib"
                                                     '())))
                   ",")
                  "-e"
                  (##object->string
                   `(##begin
                     (##set-module-search-order!
                      ',(##get-module-search-order))
                     (##build-module
                      ',path
                      ',target
                      ',(##append
                         options
                         ##build-module-subprocess-default-options)))))))

    (##tty-mode-reset) ;; reset tty (in case subprocess needs to read tty)

    (let ((status
           (##run-subprocess
            gsc-path
            arguments
            #f  ;; don't capture output
            #f  ;; don't redirect stdin
            #f))) ;; run in current directory
      (##eqv? status 0))))

(define ##build-module-subprocess-default-options '())

(define-prim (##build-module-subprocess-default-options-set! default-options)
  (set! ##build-module-subprocess-default-options default-options))

(define-prim (##module-prefix=? str prefix)
  (let ((str-len (##string-length str))
        (prefix-len (##string-length prefix)))
    (and
     (##fx<= prefix-len str-len)
     (let loop ((i 0))
       (if (##fx< i prefix-len)
           (let ((c1 (##string-ref prefix i))
                 (c2 (##string-ref str i)))
             (and
              (##char=? c1 c2)
              (loop (##fx+ i 1))))
           (if (##fx= i str-len)
               #t
               (##char=? ##module-path-sep (##string-ref str i))))))))

(define-prim (##install-module modref)

  (define (repl-confirm? question)
    (##member (##repl-channel-confirm question) '("y" "yes")))

  ;;; handle the install mode (ask always, ask never, ask when repl)
  (define (module-install-confirm? modstr)
    (let ((install-mode (##get-module-install-mode)))
      (and (or (##fx= install-mode
                      (macro-module-install-mode-ask-always))
               (and (##fx= install-mode
                           (macro-module-install-mode-ask-when-repl))
                    (macro-thread-repl-channel
                     (macro-current-thread))))
           (repl-confirm?
            (##string-append
             "Hosted module "
             modstr
             " is required but is not installed.\nDownload and install (y/n)? ")))))

  (and (##not (##fx= (##get-module-install-mode)
                     (macro-module-install-mode-ask-never)))
       (##pair? (macro-modref-host modref)) ;; only install hosted modules
       (begin
         (and ##debug-modules?
              (##debug-modules-trace '##install-module modref))
         (let ((mod-string (##modref->string modref)))

           (and (or (##member
                     mod-string
                     (##get-module-whitelist)
                     ##module-prefix=?)
                    ;; Ask user to install.
                    (module-install-confirm? mod-string))

                ((##eval '(##let ()
                            (##demand-module _pkg)
                            _pkg#install))
                 mod-string)

                ;; Return the modref
                modref)))))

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


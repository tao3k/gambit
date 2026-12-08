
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

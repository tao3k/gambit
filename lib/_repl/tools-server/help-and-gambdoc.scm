;;;----------------------------------------------------------------------------

(define ##gambdoc
  (lambda args

    (define prefix "GAMBDOC_")

    (let* ((path
            (##path-expand
             (##string-append "gambdoc"
                              ##os-bat-extension-string-saved)
             (##path-normalize-directory-existing "~~bin")))
           (add-vars ;; pass arguments in shell environment variables
            (##append
             (##shell-var-bindings
              (##shell-args-numbered args)
              prefix)
             (##shell-var-bindings
              (##shell-install-dirs '("doc"))
              ""
              ""))))

      (##tty-mode-reset) ;; reset tty (in case subprocess needs to read tty)

      (let ((exit-status
             (##run-subprocess
              path
              '() ;; no arguments
              #f  ;; don't capture output
              #f  ;; don't redirect stdin
              #f  ;; run in current directory
              add-vars)))

        (if (##fx= exit-status 0)
            (##void)
            (##raise-error-exception
             "failed to display the document"
             args))))))

(define (##gambdoc-set! x)
  (set! ##gambdoc x))

(define-prim (##escape-link str)
  (##apply ##string-append
           (##map (lambda (c)
                    (cond ((##char=? c #\space) "_")
                          ((##char=? c #\#) "%E2%99%AF")
                          ((##char=? c #\%) "%25")
                          ((##char=? c #\*) "%2A")
                          ((##char=? c #\+) "%2B")
                          ((##char=? c #\<) "%3C")
                          ((##char=? c #\>) "%3E")
                          (else             (##string c))))
                  (##string->list str))))

(define-prim (##show-help prefix subject)
  (##gambdoc "help"
             subject
             (##help-browser)
             (##escape-link (##string-append prefix subject))))

(define ##help-browser
  (##make-parameter
   ""
   (lambda (val)
     (macro-check-string val 1 (##help-browser val)
       val))))

(define help-browser
  ##help-browser)

(define-prim (##show-definition-of subject)
  (let ((s
         (cond ((##procedure? subject)
                (##object->string (##procedure-name subject)))
               (else
                (##object->string subject)))))
    (##show-help "Definition of " s)))

(define-prim (##default-help subject)
  (##show-definition-of subject))

(define ##help-hook ##default-help)

(define-prim (##help-hook-set! x)
  (set! ##help-hook x))

(define-prim (##help subject)
  (##help-hook subject))

(define-prim (help #!optional (subject (macro-absent-obj)))
  (macro-force-vars (subject)
    (##help (if (##eq? subject (macro-absent-obj)) help subject))))

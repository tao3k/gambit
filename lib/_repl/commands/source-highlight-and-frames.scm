
(define-prim (##highlight-source-aux
              locat
              source-port
              start-filepos
              end-filepos
              line-numbers?
              context-inner
              context-outer
              port
              ansi-coloring?)

  (define spaces "        ")

  (define supports-unicode-BMP?
    (##fx<= #xffff (##output-port-max-char-code port)))

  (define overline
    (if supports-unicode-BMP?
        "\x2594;\x2594;\x2594;\x2594;\x2594;\x2594;\x2594;\x2594;"
        "--------"))

  (define line-number-sep
    (if supports-unicode-BMP?
        "\x2503;"
        "|"))

  (define corner-sep
    (if supports-unicode-BMP?
        "\x250f;"
        "+"))

  (define header-line
    (if supports-unicode-BMP?
        "\x2501;\x2501;\x2501;\x2501;\x2501;\x2501;\x2501;\x2501;"
        "--------"))

  (define ellipsis
    (if supports-unicode-BMP?
        "\x22ef;"
        "..."))

  (define start-line (##filepos-line start-filepos))
  (define start-col  (##filepos-col  start-filepos))
  (define end-line   (##filepos-line end-filepos))
  (define end-col    (##filepos-col  end-filepos))

  (define prefix-width
    (##fx- (##output-port-column port) 1))

  (define line-number-width
    (if line-numbers?
        (##fxmax
         prefix-width
         (##string-length (##number->string (##fx+ end-line context-outer) 10)))
        0))

  (define first-col
    (if line-numbers?
        (##fx+ (##string-length line-number-sep) ;; account for line-number-sep
               line-number-width)
        0))

  (define (repeat-char n template)
    (let ((len (##string-length template)))
      (let loop ((i n))
        (if (##fx< 0 i)
            (let ((x (##fxmin len i)))
              (##write-substring template 0 x port)
              (loop (##fx- i x)))))))

  (define use-tty-text-attr?
    (and ansi-coloring? (##tty? port)))

  (define (style dim? highlight?)
    (if use-tty-text-attr?
        (##tty-text-attributes-set!
         port
         -1 ;; don't change input
         (if highlight?
             (if dim?
                 (macro-tty-text-attr bold bright-black yellow)
                 (macro-tty-text-attr bold #f yellow))
             (if dim?
                 (macro-tty-text-attr normal bright-black #f)
                 (macro-tty-text-attr normal #f #f))))))

  (define (add-line i line)

    (if line-numbers?
        (begin
          (style #t #f) ;; dim text
          (if line
              (let ((num-str (##number->string (##fx+ i 1) 10)))
                (repeat-char (##fx- line-number-width
                                    (##string-length num-str))
                             spaces)
                (##write-string num-str port))
              (repeat-char line-number-width
                           spaces))
          (##write-string line-number-sep port)))

    (let ((str (or line ellipsis)))
      (if (and (##fx>= i start-line) (##fx<= i end-line))
          (let* ((len (##string-length str))
                 (col1 (if (##fx= i start-line) (##fxmin start-col len) 0))
                 (col2 (if (##fx= i end-line) (##fxmin end-col len) len)))
            (if use-tty-text-attr?
                (begin
                  (if (##fx> col1 0)
                      (begin
                        (if line-numbers?
                            (style #f #f)) ;; back to normal
                        (##write-substring str 0 col1 port)))
                  (style (##not line) #t) ;; highlight, possibly dim ellipsis
                  (##write-substring str col1 col2 port)
                  (if (and (##fx= col2 len)
                           (or (##fx< i end-line)
                               (##not (##fx= start-line end-line))))
                      (repeat-char (##fx-
                                    (##fx- (##output-port-width port) 1)
                                    (##fx+ len first-col))
                                   spaces))
                  (style #f #f) ;; back to normal
                  (##write-substring str col2 len port))
                (begin
                  (##write-string str port)
                  (if (and line (##fx< col1 col2))
                      (begin
                        (##newline port)
                        (if line-numbers?
                            (begin
                              (repeat-char line-number-width spaces)
                              (##write-string line-number-sep port))
                            (repeat-char first-col spaces))
                        (repeat-char col1 spaces)
                        (repeat-char (##fx- col2 col1) overline))))))
          (begin
            (if line-numbers?
                (style (##not line) #f)) ;; no highlight, possibly dim ellipsis
            (##write-string str port)
            (if line-numbers?
                (style #f #f))))) ;; back to normal

    (##newline port))

  (let ((source-port
         (or source-port
             (##highlight-source-setup locat))))
    (if source-port
        (let* ((container
                (##locat-container locat))
               (path
                (##container->path container))
               (normalized-path
                (##repl-path-normalize path))
               (padding
                (##fx- (##fx- (##output-port-width port) first-col)
                       (##fx+ 3 (##string-length normalized-path))))
               (padding/2
                (##fxquotient padding 2)))
          (repeat-char (##fx- line-number-width prefix-width) spaces)
          (style #t #f) ;; dim text
          (##write-string corner-sep port)
          (repeat-char (##fxmax padding/2 5) header-line)
          (style #f #f) ;; normal text
          (repeat-char 1 spaces)
          (##write-string normalized-path port)
          (repeat-char 1 spaces)
          (style #t #f) ;; dim text
          (repeat-char (##fxmax (##fx- padding padding/2) 5) header-line)
          (style #f #f) ;; normal text
          (##newline port)
          (let loop ((i 0))
            (let ((line (##read-line source-port))
                  (from-end (##fx- i end-line)))
              (if (and (##fx< from-end context-outer)
                       (##not (##eof-object? line)))
                  (let ((from-start (##fx- i start-line)))
                    (cond ((##fx< from-start (##fx- context-outer)))
                          ((and (##fx> context-outer 0)
                                (##fx> i 0)
                                (##fx= from-start (##fx- context-outer)))
                           (add-line i #f))
                          ((or (##fx= (##fx- end-line start-line)
                                  (##fx* 2 (##fx+ context-inner 1)))
                               (##fx>= from-end (##fx- context-inner))
                               (##fx<= from-start context-inner))
                           (add-line i line))
                          ((##fx= from-start (##fx+ context-inner 1))
                           (add-line i #f)))
                    (loop (##fx+ i 1)))
                  (if (##not (##eof-object? line))
                      (add-line i
                                (and (or (##fx= context-outer 0)
                                         (##eof-object? (##read-line source-port)))
                                     line))))))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (##cmd-y cont port depth)
  (##display-continuation-frame
   cont
   port
   #t ;; pinpoint?
   0 ;; detail-level
   (##repl-highlight-source-level)
   depth
   ##backtrace-default-max-head
   ##backtrace-default-max-tail
   ##highlight-source-default-line-numbers?
   ##highlight-source-default-context-inner
   ##highlight-source-default-context-outer))

(define-prim (##display-continuation-frame
              cont
              port
              pinpoint?
              detail-level
              highlight-source-level
              depth
              max-head
              max-tail
              line-numbers?
              context-inner
              context-outer)

  (define depth-width    5)
  (define creator-width 24)
  (define locat-width   29)
  (define call-width    21)

  (define (tab col)
    (let* ((current (##output-port-column port))
           (n (##fx- col current)))
      (##display-spaces (##fxmax n 1) port)))

  (and cont
       (let* ((port-width
               (##output-port-width port))
              (locat
               (##continuation-locat cont))
              (source-port
               (and (##fx>= highlight-source-level 2)
                    (##highlight-source-setup locat))))

         (##write-string "[" port)
         (##write depth port)
         (##write-string "]" port)

         (if source-port

             (##highlight-source
              locat
              source-port
              line-numbers?
              context-inner
              context-outer
              port)

             (let* ((extra
                     (##fxmax
                      0
                      (##fxquotient
                       (##fx- port-width
                              (##fx+
                               depth-width
                               creator-width
                               locat-width
                               call-width))
                       3)))
                    (col3
                     (##fx+ depth-width
                            creator-width
                            extra))
                    (col4
                     (##fx+ col3
                            locat-width
                            extra))
                    (locat-display?
                     ##frame-locat-display?)
                    (call-display?
                     ##frame-call-display?))

               (tab depth-width)

               (let ((creator (##continuation-creator cont)))
                 (if creator
                     (##write (##procedure-friendly-name creator) port)
                     (##write-string "(interaction)" port)))

               (if locat-display?
                   (begin
                     (tab col3)
                     (##display-locat locat pinpoint? port)))

               (if call-display?
                   (let ((call
                          (if (##interp-continuation? cont)
                              (let* (($code (##interp-continuation-code cont))
                                     (cprc (macro-code-cprc $code)))
                                (if (##eq? cprc ##interp-procedure-wrapper)
                                    #f
                                    (##decomp $code)))
                              (let* ((ret (##continuation-ret cont))
                                     (call (##decompile ret)))
                                (if (##eq? call ret)
                                    #f
                                    call)))))
                     (if call
                         (begin
                           (tab (if locat-display? col4 col3))
                           (##write-string
                            (##object->string
                             call
                             (##fx- port-width
                                    (##output-port-column port))
                             port)
                            port)))))

               (##newline port)))

         (##display-continuation-env
          cont
          port
          (##fx+ 4 depth-width)
          detail-level))))

(define-prim (##display-spaces n port)
  (if (##fx< 0 n)
      (let ((m (if (##fx< 40 n) 40 n)))
        (##write-substring "                                        " 0 m port)
        (##display-spaces (##fx- n m) port)
        n)))

(define-prim (##display-locat locat pinpoint? port)
  (and locat ;; locat is #f if location unknown
       (let* ((pinpointed-locat? (and pinpoint? (##pinpoint-locat locat)))
              (container (##locat-container locat))
              (path (##container->path container)))
         (if path
             (##write (##repl-path-normalize path) port)
             (##write-string (##container->id container) port))
         (##write-string "@" port)
         (let ((start-position (##locat-start-position locat))
               (end-position (##locat-end-position locat)))
           (##display-filepos (##position->filepos start-position)
                              (and pinpoint? (##not pinpointed-locat?))
                              port)
           (if end-position
               (begin
                 (##write-string "-" port)
                 (##display-filepos (##position->filepos end-position)
                                    (and pinpoint? (##not pinpointed-locat?))
                                    port))))
         pinpointed-locat?))) ;; return boolean indicating if location was pinpointed

(define-prim (##display-filepos filepos pinpoint? port)
  (let* ((line (##fx+ (##filepos-line filepos) 1))
         (col (##fx+ (##filepos-col filepos) 1)))
    (##write line port)
    (##write-string (if pinpoint? "." ":") port)
    (##write col port)))

(define-prim (##default-pinpoint-locat locat)
  #f)

(define ##pinpoint-locat-hook ##default-pinpoint-locat)

(define-prim (##pinpoint-locat-hook-set! x)
  (set! ##pinpoint-locat-hook x))

(define-prim (##pinpoint-locat locat)
  (let ((pl-hook ##pinpoint-locat-hook))
    (if (##procedure? pl-hook)
        (pl-hook locat)
        #f)))

(define ##repl-path-normalize-hook #f)

(define-prim (##repl-path-normalize-hook-set! x)
  (set! ##repl-path-normalize-hook x))

(define-prim (##repl-path-normalize path)
  (let ((rpn-hook ##repl-path-normalize-hook))
    (if (##procedure? rpn-hook)
        (rpn-hook path)
        (##default-repl-path-normalize path))))

(define-prim (##default-repl-path-normalize path)
  (##path-normalize path
                    ##repl-location-relative
                    ##repl-location-origin
                    #f))

(define ##repl-location-relative 'shortest)

(define-prim (##repl-location-relative-set! x)
  (set! ##repl-location-relative x))

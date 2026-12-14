;;;----------------------------------------------------------------------------

(define-prim (##cmd-? port)
  (##write-system-banner port)
  (##write-string
"
,?   | ,help    : Summary of comma commands
,h   | ,(h X)   : Help on procedure of last error or procedure/macro named X
,q              : Terminate the process
,qt             : Terminate the current thread
,t              : Jump to toplevel REPL
,d              : Jump to enclosing REPL
,c   | ,(c X)   : Continue the computation with stepping off
,s   | ,(s X)   : Continue the computation with stepping on (step)
,l   | ,(l X)   : Continue the computation with stepping on (leap)
,N              : Move to specific continuation frame (N>=0)
,N+  | ,N-      : Move forward/backward by N continuation frames (N>=0)
,+   | ,-       : Like ,1+ and ,1-
,++  | ,--      : Like ,N+ and ,N- with N = nb. of frames at head of backtrace
,y              : Display current frame
,i              : Display procedure attached to current frame
,b   | ,(b X)   : Display backtrace of current continuation or X (cont/thread)
,be  | ,(be X)  : Like ,b and ,(b X) but also display environment
,bed | ,(bed X) : Like ,be and ,(be X) but also display dynamic environment
,e   | ,(e X)   : Display environment of current frame or X (proc/cont/thread)
,ed  | ,(ed X)  : Like ,e and ,(e X) but also display dynamic environment
,st  | ,(st X)  : Display current thread group, or X (thread/thread group)
,(v X)          : Start a REPL visiting X (proc/cont/thread)
" port))

;;;,(p [N M])    : Configure REPL's pretty printer (N=max level, M=max length)

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(set! ##values-with-sn? #t)

(define (##values-with-sn?-set! x)
  (set! ##values-with-sn? x))

(define ##backtrace-default-max-head 10)

(define-prim (##backtrace-default-max-head-set! x)
  (set! ##backtrace-default-max-head x))

(define ##backtrace-default-max-tail 4)

(define-prim (##backtrace-default-max-tail-set! x)
  (set! ##backtrace-default-max-tail x))

(define ##frame-locat-display? #t)

(define-prim (##frame-locat-display?-set! x)
  (set! ##frame-locat-display? x))

(define ##frame-locat-highlight? #f)

(define-prim (##frame-locat-highlight?-set! x)
  (set! ##frame-locat-highlight? x))

(define ##frame-call-display? #t)

(define-prim (##frame-call-display?-set! x)
  (set! ##frame-call-display? x))

(define-prim (##cmd-b cont port depth detail-level)
  (##display-continuation-backtrace
   cont
   port
   (##fxmax detail-level (##repl-backtrace-detail-level))
   (##repl-highlight-source-level)
   depth))

(define-prim (##display-continuation-backtrace
              cont
              #!optional
              (port (##current-output-port))
              (detail-level (##fxmax 1 (##repl-backtrace-detail-level)))
              (highlight-source-level (##repl-highlight-source-level))
              (depth 0)
              (max-head ##backtrace-default-max-head)
              (max-tail ##backtrace-default-max-tail)
              (line-numbers? ##highlight-source-default-line-numbers?)
              (context-inner ##highlight-source-default-context-inner)
              (context-outer ##highlight-source-default-context-outer))

  ;; detail-level indicates the level of detail of the backtrace:
  ;;  1 - display a backtrace without environment
  ;;  2 - display a backtrace with lexical environment only
  ;;  3 - display a backtrace with lexical and dynamic environments
  ;;  4 - same as 1 but includes all frames
  ;;  5 - same as 2 but includes all frames
  ;;  6 - same as 3 but includes all frames

  (let* ((all-frames? (##fx>= detail-level 4))
         (detail-level (if all-frames? (##fx- detail-level 3) detail-level)))
    (let loop ((i 0)
               (j (##fx- (##continuation-count-frames cont all-frames?) 1))
               (cont (##continuation-first-frame cont all-frames?)))
      (and cont
           (begin
             (cond ((or (##fx< i max-head) (##fx< j max-tail)
                        (and (##fx= i max-head) (##fx= j max-tail)))
                    (##display-continuation-frame
                     cont
                     port
                     (##fx= i 0)
                     detail-level
                     highlight-source-level
                     (##fx+ depth i)
                     max-head
                     max-tail
                     line-numbers?
                     context-inner
                     context-outer))
                   ((##fx= i max-head)
                    (##write-string "..." port)
                    (##newline port)))
             (loop (##fx+ i 1)
                   (##fx- j 1)
                   (##continuation-next-frame cont all-frames?)))))))

(define-prim (display-continuation-backtrace
              cont
              #!optional
              (port (macro-absent-obj))
              (detail-level (macro-absent-obj))
              (highlight-source-level (macro-absent-obj))
              (depth (macro-absent-obj))
              (max-head (macro-absent-obj))
              (max-tail (macro-absent-obj))
              (line-numbers? (macro-absent-obj))
              (context-inner (macro-absent-obj))
              (context-outer (macro-absent-obj)))
  (macro-force-vars (cont port all-frames? detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-output-port)
               port))
          (dl
           (if (##eq? detail-level (macro-absent-obj))
               (##fxmax 1 (##repl-backtrace-detail-level))
               detail-level))
          (hsl
           (if (##eq? highlight-source-level (macro-absent-obj))
               (##repl-highlight-source-level)
               highlight-source-level))
          (d
           (if (##eq? depth (macro-absent-obj))
               0
               depth))
          (mh
           (if (##eq? max-head (macro-absent-obj))
               ##backtrace-default-max-head
               max-head))
          (mt
           (if (##eq? max-tail (macro-absent-obj))
               ##backtrace-default-max-tail
               max-tail))
          (ln?
           (if (##eq? line-numbers? (macro-absent-obj))
               #t
               line-numbers?))
          (ci
           (if (##eq? context-inner (macro-absent-obj))
               ##highlight-source-default-context-inner
               context-inner))
          (co
           (if (##eq? context-outer (macro-absent-obj))
               ##highlight-source-default-context-outer
               context-outer)))
      (macro-check-continuation cont 1 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
        (macro-check-character-output-port p 2 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
          (macro-check-fixnum dl 3 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
            (macro-check-fixnum hsl 4 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
              (macro-check-fixnum d 5 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
                (macro-check-fixnum mh 6 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
                  (macro-check-fixnum mt 7 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
                    (macro-check-fixnum co 9 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
                      (macro-check-fixnum ci 10 (display-continuation-backtrace cont port detail-level highlight-source-level depth max-head max-tail line-numbers? context-inner context-outer)
                        (##display-continuation-backtrace cont p dl hsl d mh mt ln? ci co)))))))))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##highlight-source-default-line-numbers? #t)

(define-prim (##highlight-source-default-line-numbers?-set! x)
  (set! ##highlight-source-default-line-numbers? x))

(define ##highlight-source-default-context-inner 2)

(define-prim (##highlight-source-default-context-inner-set! x)
  (set! ##highlight-source-default-context-inner x))

(define ##highlight-source-default-context-outer 2)

(define-prim (##highlight-source-default-context-outer-set! x)
  (set! ##highlight-source-default-context-outer x))

(define-prim (##highlight-source-setup locat)
  (and locat
       (let* ((container
               (##locat-container locat))
              (path
               (##container->path container)))
         (and path
              (##with-exception-handler
                  (lambda (exn)
                    #f)
                (lambda ()
                  (##open-input-file path)))))))

(define-prim (##highlight-source
              locat
              #!optional
              (source-port #f)
              (line-numbers? ##highlight-source-default-line-numbers?)
              (context-inner ##highlight-source-default-context-inner)
              (context-outer ##highlight-source-default-context-outer)
              (port (##repl-output-port))
              (ansi-coloring?
               (and (##tty? port)
                    (##tty-capability port (macro-tty-cap-setab)))))
  (and locat
       (let* ((container
               (##locat-container locat))
              (path
               (##container->path container)))
         (and path
              (let* ((start-filepos
                      (##position->filepos
                       (##locat-start-position locat)))
                     (end-filepos
                      (##position->filepos
                       (or (##locat-end-position locat)
                           (let ((line (##filepos-line start-filepos))
                                 (col (##filepos-col start-filepos)))
                             (##filepos->position
                              (##make-filepos line (##fx+ col 1) 0)))))))
                (##highlight-source-aux
                 locat
                 source-port
                 start-filepos
                 end-filepos
                 line-numbers?
                 context-inner
                 context-outer
                 port
                 ansi-coloring?))))))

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

(define ##repl-location-origin #f)

(define-prim (##repl-location-origin-set! x)
  (set! ##repl-location-origin x))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (##inverse-eval-in-env obj cte)
  (if (##procedure? obj)
      (let ((id (##object->global-var->identifier obj)))

        (define (default)
          (let ((x (##decompile obj)))
            (if (##procedure? x)
                (##inverse-eval x)
                x)))

        (if id
            (let ((ind (##cte-lookup cte id)))
              (if (##eq? (##vector-ref ind 0) 'not-found)
                  id
                  (default)))
            (default)))

      (##inverse-eval obj)))

(define-prim (##inverse-eval obj)
  (if (##self-eval? obj)
      obj
      (##list 'quote obj)))

(define (##display-var-val var val-or-box cte indent port)
  (cond ((##var-i? var)
         (##display-var-val-aux (##var-i-name var)
                                val-or-box
                                #t
                                cte
                                indent
                                port))
        ((##var-c-boxed? var)
         (##display-var-val-aux (##var-c-name var)
                                (##unbox val-or-box)
                                #t
                                cte
                                indent
                                port))
        (else
         (##display-var-val-aux (##var-c-name var)
                                val-or-box
                                #f
                                cte
                                indent
                                port))))

(define (##display-var-val-aux var val mutable? cte indent port)
  (##display-spaces indent port)
  (##write var port)
  (##write-string (if mutable? " = " " == ") port)
  (##write-string
   (let* ((expr
           (if (##cte-top? cte)
               (##inverse-eval-in-env val cte)
               (##inverse-eval-in-env val (##cte-parent-cte cte))))
          (max-length
           (##fx- (##output-port-width port)
                  (##output-port-column port))))
     (##value->string val expr max-length port))
   port)
  (##newline port))

(define (##display-rte cte rte indent port)
  (##for-each-rte-binding
   cte
   rte
   (lambda (var val-or-box cte)
     (##display-var-val var val-or-box cte indent port))))


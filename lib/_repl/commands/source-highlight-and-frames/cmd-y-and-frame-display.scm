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


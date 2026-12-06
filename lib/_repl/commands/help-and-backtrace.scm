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

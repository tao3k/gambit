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

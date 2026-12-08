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

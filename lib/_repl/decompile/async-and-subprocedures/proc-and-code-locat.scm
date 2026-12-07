(define-prim (##procedure-locat proc)

  (define (locat p)
    (let ((src-info (##subprocedure-source-info p)))
      (cond ((##source? src-info)
             (compiler-source-locat src-info))
            ((##locat? src-info)
             src-info)
            (else
             #f))))

  (define (compiler-source-locat src)
    (##source-locat src))

  (let loop ((p proc))
    (cond ((##interp-procedure? p)
           (let* (($code (##interp-procedure-code p))
                  (cprc (macro-code-cprc $code)))
             (if (##eq? cprc ##interp-procedure-wrapper)
                 (loop (^ 1))
                 (##code-locat $code))))
          ((##closure? p)
           (locat (##closure-code p)))
          (else
           (locat p)))))

(define-prim (##code-locat $code)
  (let ((locat-or-positions (macro-code-locat $code)))
    (if (or (##locat? locat-or-positions) (##not locat-or-positions))
        locat-or-positions
        (let loop ((parent (macro-code-parent $code)))
          (if (macro-code-root-parent? parent)
              #f
              (let ((locat-or-positions-parent (macro-code-locat parent)))
                (if (##locat? locat-or-positions-parent)
                    (let ((container (##locat-container locat-or-positions-parent)))
                      (if (##pair? locat-or-positions)
                          (##make-locat container
                                        (##car locat-or-positions)
                                        (##cdr locat-or-positions))
                          (##make-locat container
                                        locat-or-positions
                                        #f)))
                    (loop (macro-code-parent parent)))))))))

(define-prim (##code-root-parent $code)
  (let loop ((parent $code))
    (if (macro-code-root-parent? parent)
        parent
        (loop (macro-code-parent parent)))))

(define-prim (##subprocedure-source-info proc)
  (let ((info (##subprocedure-info proc)))
    (if info
        (##vector-ref info 1)
        #f)))

(define-prim (##subprocedure-info proc)
  (let* ((id (##subprocedure-id proc))
         (parent-info (##subprocedure-parent-info proc)))
    (if parent-info
        (let ((v (##vector-ref parent-info 0)))
          (let loop ((i (##fx- (##vector-length v) 1)))
            (if (##fx< i 0)
                #f
                (let ((x (##vector-ref v i)))
                  (if (##fx= id (##vector-ref x 0))
                      x
                      (loop (##fx- i 1)))))))
        #f)))


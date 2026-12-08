
(implement-library-type-module-not-found-exception)

(define-prim (##raise-module-not-found-exception proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   #f
   #f
   #f
   (lambda (procedure arguments dummy1 dummy2 dummy3)
     (macro-raise
      (macro-make-module-not-found-exception
       procedure
       arguments)))))

(define-prim (##default-get-module module-ref)
  (or (##lookup-registered-module module-ref)
      (##raise-module-not-found-exception
       ##default-get-module
       module-ref)))

(define ##get-module
  ##default-get-module)

(define-prim (##get-module-set! x)
  (set! ##get-module x))

(define-prim (##collect-modules module-refs
                                #!optional
                                (level 999999)) ;; init up to highest level

  (define visited '()) ;; modules visited to correctly handle shared deps

  (define (visited! module-ref)
    (set! visited (##cons module-ref visited)))

  (define (visited? module-ref)
    (let loop ((lst visited))
      (if (##pair? lst)
          (or (##eq? module-ref (##car lst))
              (loop (##cdr lst)))
          #f)))

  (define (visit module-ref rev-collected-modules)
    (if (visited? module-ref)
        rev-collected-modules
        (let ((module (##get-module module-ref)))
          (visited! module-ref)
          (if (and module
                   (##fx< (macro-module-stage module) level))
              (let ((dependencies (macro-module-descr-demand-modules
                                    (macro-module-module-descr module))))
                (let loop ((i 0)
                           (rev-collected-modules rev-collected-modules))
                  (if (##fx< i (##vector-length dependencies))
                      (loop (##fx+ i 1)
                            (visit (##vector-ref dependencies i)
                                   rev-collected-modules))
                      (##cons module rev-collected-modules))))
              rev-collected-modules))))

  (define (collect module-refs rev-collected-modules)
    (if (##vector? module-refs)

        (let loop ((i 0)
                   (rev-collected-modules rev-collected-modules))
          (if (##fx< i (##vector-length module-refs))
              (loop (##fx+ i 1)
                    (visit (##vector-ref module-refs i)
                           rev-collected-modules))
              (##reverse! rev-collected-modules)))

        (let loop ((probe module-refs)
                   (rev-collected-modules rev-collected-modules))
          (if (##pair? probe)
              (loop (##cdr probe)
                    (visit (##car probe)
                           rev-collected-modules))
              (##reverse! rev-collected-modules)))))

  (collect module-refs '()))

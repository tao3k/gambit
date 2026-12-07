(define ##registered-modules '()) ;; legacy inspection binding (see ##registered-modules-box)
(define ##registered-modules-box (##vector '()))

(macro-case-target

 ((C)

  (define-prim (##registered-modules-box-load)
    (##c-code
     "___RESULT = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ___FXINDX_WORD(___BODY_AS(___ARG1, ___tVECTOR), ___FIX(0))));"
     ##registered-modules-box)))

 (else

  (define-prim (##registered-modules-box-load)
    (##vector-ref ##registered-modules-box 0))))

(define-prim (##lookup-registered-module module-ref)
  (let ((x (##lookup-module module-ref (##registered-modules-box-load))))
    (and x (##car x))))

(define-prim (##remove-module-pair target lst)
  (if (##eq? lst target)
      (##cdr lst)
      (##cons (##car lst) (##remove-module-pair target (##cdr lst)))))

(define-prim (##remove-registered-module module-ref)
  (##declare (not interrupts-enabled))
  (let loop ()
    (let* ((cur (##registered-modules-box-load))
           (x (##lookup-module module-ref cur)))
      (if x
          (let ((next (##remove-module-pair x cur)))
            (if (##eq? (##vector-cas! ##registered-modules-box 0 next cur) cur)
                (##void)
                (loop)))
          #f))))

(define-prim (##lookup-module module-ref modules)
  (let loop ((lst modules))
    (if (##pair? lst)
        (let ((module (##car lst)))
          (if (and module (##eq? module-ref (macro-module-module-ref module)))
              lst
              (loop (##cdr lst))))
        #f)))

(define-prim (##register-module-descr! module-ref module-descr)
  ;; Lock-free persistent list update via ##vector-cas! paired with acquire
  ;; loads so concurrent module registration/removal cannot drop entries or
  ;; race with readers under weak memory models.
  (##declare (not interrupts-enabled))
  (let ((module (macro-make-module module-ref module-descr)))
    (let loop ()
      (let* ((cur (##registered-modules-box-load))
             (x (##lookup-module module-ref cur))
             (next (##cons module
                           (if x
                               (##remove-module-pair x cur)
                               cur))))
        (if (##eq? (##vector-cas! ##registered-modules-box 0 next cur) cur)
            module
            (loop))))))

(define-prim (##register-module-descrs module-descrs)
  (let loop1 ((i 0)
              (rev-preload-module-refs '()))
    (if (##fx< i (##vector-length module-descrs))
        (let* ((module-descr
                (##vector-ref module-descrs i))
               (module-refs
                (macro-module-descr-supply-modules module-descr)))
          (let loop2 ((j 0))
            (if (##fx< j (##vector-length module-refs))
                (let ((module-ref (##vector-ref module-refs j)))
                  (##register-module-descr! module-ref module-descr)
                  (loop2 (##fx+ j 1)))))
          (loop1 (##fx+ i 1)
                 (if (##fx= (##fxand 1 (macro-module-descr-flags module-descr))
                            0) ;; preload flag is off?
                     rev-preload-module-refs
                     (##cons (##vector-last module-refs)
                             rev-preload-module-refs))))
        (##reverse! rev-preload-module-refs))))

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

(define-prim (##init-modules modules
                             #!optional
                             (level (macro-module-last-init-stage)))

  (let loop1 ((stage 1))

    (define (init module)
      (let* ((s (macro-module-stage module))
             (module-descr (macro-module-module-descr module)))
        (cond ((##fx>= s stage))
              ((##fx= s 0)
               (macro-module-stage-set! module 1)
               (##init-mod module-descr))
              ((##fx= s 1)
               (macro-module-stage-set! module 2)
               ((macro-module-descr-thunk module-descr))))))

    (if (##fx<= stage level)
        (let loop2 ((modules modules))
          (if (##pair? modules)
              (let ((module (##car modules)))
                (if (##fx<= (macro-module-stage module) stage)
                    (if (or (##fx< stage level) (##pair? (##cdr modules)))
                        (begin
                          (init module)
                          (loop2 (##cdr modules)))
                        (init module))
                    (loop2 (##cdr modules))))
              (loop1 (##fx+ stage 1)))))))

(define-prim (##load-modules module-refs
                             #!optional
                             (level (macro-module-last-init-stage)))
  (let ((modules (##collect-modules module-refs level)))
    (##init-modules modules level)))

(define-prim (##load-module module-ref
                            #!optional
                            (level (macro-module-last-init-stage)))
  (##load-modules (##list module-ref) level))

(define-prim (##load-vm)
  (let* ((module-descrs
          (##vector-ref ##program-descr 0))
         (this-module-descr
          (##vector-ref module-descrs 0))
         (this-module-ref
          (##vector-last
           (macro-module-descr-supply-modules this-module-descr))))
    (##init-mod this-module-descr) ;; first stage init of this module
    (let* ((preload-module-refs (##register-module-descrs module-descrs))
           (this-module (##lookup-registered-module this-module-ref)))
      (if this-module
          (begin
            (macro-module-stage-set! this-module 2) ;; this module init done
            (##load-modules preload-module-refs)
            (##load-module ##vm-main-module-ref)
            (##main))))))

(macro-case-target
 ((C)
  (##load-vm)))

;;;============================================================================

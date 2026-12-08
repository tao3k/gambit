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

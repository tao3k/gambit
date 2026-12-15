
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

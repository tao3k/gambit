;;;----------------------------------------------------------------------------

(define (##compile-mod top-cte src module-ref module-root modref-path script-line)
  (##compile-in-new-compilation-ctx
   top-cte
   src
   #f
   (lambda (cte src tail?)
     (if script-line
         (##compilation-meta-info-add! 'script-line script-line))
     (##compilation-module-ref-set! module-ref)
     (let ((comp-scope (##compilation-scope)));;TODO: deprecated interface
       (##table-set! comp-scope '##module-root module-root)
       (##table-set! comp-scope '##modref-path modref-path))
     (let ((tail? #f))
       (##comp-top top-cte src tail?)))))

(define-prim (##get-module-from-file module-ref modref mod-info)

  (define (err)
    (##raise-module-not-found-exception
     ##get-module
     module-ref))

  (define (search-for-highest-object-file path-noext stop-at-first?)
    (let loop ((version 1)
               (highest-object-file-path #f)
               (highest-object-file-info #f))
      (let* ((resolved-path
              (##path-resolve
               (##string-append path-noext
                                ".o"
                                (##number->string version 10))))
             (_
              (and ##debug-modules?
                   (##debug-modules-trace 'path-exists? resolved-path)))
             (resolved-info
              (##file-info-aux resolved-path))
             (resolved-path-exists?
              (##not (##fixnum? resolved-info))))
        (if resolved-path-exists?
            (if stop-at-first?
                (##vector resolved-path
                          resolved-info)
                (loop (##fx+ version 1)
                      resolved-path
                      resolved-info))
            (and highest-object-file-path
                 (##vector highest-object-file-path
                           highest-object-file-info))))))

;;  (pp `(##get-module-from-file module-ref: ,module-ref modref: ,(##vector-copy modref) mod-info: ,mod-info))

  (let ((mod-dir            (##vector-ref mod-info 0))
        (mod-filename-noext (##vector-ref mod-info 1))
        (ext                (##vector-ref mod-info 2))
        (mod-path           (##vector-ref mod-info 3))
        (port               (##vector-ref mod-info 4))
        (root               (##vector-ref mod-info 5))
        (path               (##vector-ref mod-info 6)))

    (define (get-from-source-file)
      (let ((x
             (##read-all-as-a-begin-expr-from-port
              port
              ##main-readtable
              ##wrap-datum
              ##unwrap-datum
              (##cdr ext) ;; start-syntax
              #t          ;; close-port?
              '())))
        (if (##fixnum? x)
            (##raise-os-exception
             #f
             x
             ##get-module
             module-ref)
            (let* ((script-line
                    (##vector-ref x 0))
                   (src
                    (##vector-ref x 1))
                   (module-name
                    (##symbol->string module-ref)))
              (##call-with-values
               (lambda ()
                 (##compile-mod
                  (##top-cte-clone ##interaction-cte)
                  (##sourcify src (##make-source #f #f))
                  module-ref
                  root
                  path
                  script-line))
               (lambda (code comp-ctx)
                 (let* ((supply-modules
                         (let ((mods (macro-compilation-ctx-supply-modules comp-ctx)))
                           (##list->vector
                            (if (##not (##memq module-ref mods))
                                (##append (##list module-ref) mods)
                                mods))))
                        (demand-modules
                         (let ((mods (macro-compilation-ctx-demand-modules comp-ctx)))
                           (##list->vector mods)))
                        (meta-info
                         (##meta-info->alist
                          (macro-compilation-ctx-meta-info comp-ctx)))
                        (module-descr
                         (macro-make-module-descr
                          supply-modules
                          demand-modules
                          meta-info
                          0
                          (lambda ()
                            (let ((rte #f))
                              (macro-code-run code)))
                          #f)))
                   (macro-code-parent-set!
                    code
                    (macro-make-code-attributes
                     supply-modules
                     demand-modules
                     meta-info
                     code))
                   ;;(pp (list 'code-parent= (##subvector (##vector-copy (macro-code-parent code)) 0 3)))
                   (##register-module-descrs (##vector module-descr))
                   (or (##lookup-registered-module module-ref)
                       (err)))))))))

    (define (get-from-object-file path-and-info)
      (##close-port port)
      (let* ((path
              (##vector-ref path-and-info 0))
             (linker-name
              (##path-strip-directory path))
             (_
              (and ##debug-modules?
                   (##debug-modules-trace '##os-load-object-file path linker-name)))
             (result
              (##os-load-object-file path linker-name)))

        (define (raise-error code)
          (if (##fixnum? code)
              (##raise-os-exception #f code ##get-module module-ref)
              (##raise-os-exception code #f ##get-module module-ref)))

        (cond ((##not (##vector? result))
               (raise-error result))
              ((##fx= 2 (##vector-length result))
               (raise-error (##vector-ref result 0)))
              (else
               (let ((module-descrs (##vector-ref result 0)))
                 (##register-module-descrs module-descrs)
                 (or (##lookup-registered-module module-ref)
                     (err)))))))

    (define (search-for-object-file dir stop-at-first?)
      (search-for-highest-object-file
       (##path-expand mod-filename-noext dir)
       stop-at-first?))

    (let* ((build-subdir-path
            (##module-build-subdir-path mod-dir
                                        mod-filename-noext
                                        (macro-target)))
           (object-file-path-and-info
            (or (search-for-object-file build-subdir-path #t)
                (search-for-object-file mod-dir #f))))

      (cond ((and object-file-path-and-info
                  ;; check that the object file is not older than the
                  ;; source file
                  (let ((mod-path-info
                         (##file-info-aux mod-path)))
                    (and mod-path-info ;; source file (still) exists
                         (##not (##fl<
                                 (macro-time-point
                                  (macro-file-info-last-modification-time
                                   (##vector-ref object-file-path-and-info 1)))
                                 (macro-time-point
                                  (macro-file-info-last-modification-time
                                   mod-path-info)))))))
             (get-from-object-file object-file-path-and-info))

            ((##file-exists?
              (##path-expand
               (##string-append mod-filename-noext "._must-build_")
               mod-dir))

             ;; run a subprocess to build module
             (##build-module-subprocess
              mod-path
              (macro-target)
              (##list (##list 'module-ref module-ref)))

             (let ((object-file-path-and-info
                    (search-for-object-file build-subdir-path #t)))
               (if object-file-path-and-info
                   (get-from-object-file object-file-path-and-info)
                   (get-from-source-file))))

            (else
             (get-from-source-file))))))

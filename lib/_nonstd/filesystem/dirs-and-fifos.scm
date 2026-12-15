;;;----------------------------------------------------------------------------

;;; Filesystem operations.

(define-prim (##create-temporary-directory
              #!optional
              (path-or-settings (macro-absent-obj))
              (raise-os-exception? (macro-absent-obj)))

  (define (fail)
    (##fail-check-string-or-settings 1 create-temporary-directory path-or-settings))

  (##make-psettings
   (macro-direction-inout)
   '(path:
     permissions:)
   (cond ((##eq? path-or-settings (macro-absent-obj))
          '())
         ((##string? path-or-settings)
          (##list 'path: path-or-settings))
         (else
          path-or-settings))
   fail
   (lambda (psettings)
     (let ((path
            (macro-psettings-path psettings)))
       (if (##not (or (##not path) (##string? path)))
           (fail)
           (let* ((prefix
                   (or path
                       (##path-expand
                        (##string-append (##process-mnemonic-identifier) "-temp")
                        (##os-path-tempdir))))
                  (permissions
                   (##psettings->permissions psettings #o777)))
             (let loop ((i 0))
               (let* ((resolved-path
                       (##path-resolve
                        (##string-append prefix
                                         (if (##fx= i 0)
                                             ""
                                             (##number->string i)))))
                      (code
                       (##os-create-directory resolved-path permissions)))
                 (if (##fx< code 0)
                     (if (##fx= code ##err-code-EEXIST)
                         (loop (##fx- i 1))
                         (if raise-os-exception?
                             (##raise-os-exception #f code create-temporary-directory path-or-settings)
                             code))
                     resolved-path)))))))))

(define-prim (create-temporary-directory
              #!optional
              (path-or-settings (macro-absent-obj)))
  (macro-force-vars (path-or-settings)
    (##create-temporary-directory path-or-settings)))

(define-prim (##create-directory-or-fifo
              prim
              path-or-settings
              #!optional
              (raise-os-exception? (macro-absent-obj)))

  (define (fail)
    (##fail-check-string-or-settings 1 prim path-or-settings))

  (##make-psettings
   (macro-direction-inout)
   '(path:
     permissions:)
   (cond ((##string? path-or-settings)
          (##list 'path: path-or-settings))
         (else
          path-or-settings))
   fail
   (lambda (psettings)
     (let ((path
            (macro-psettings-path psettings)))
       (if (##not (##string? path))
           (fail)
           (let* ((resolved-path
                   (##path-resolve path))
                  (permissions
                   (##psettings->permissions
                    psettings
                    (if (##eq? prim create-directory)
                        #o777
                        #o666)))
                  (code
                   (if (##eq? prim create-directory)
                       (##os-create-directory resolved-path permissions)
                       (##os-create-fifo resolved-path permissions))))
             (if (##fx< code 0)
                 (if raise-os-exception?
                     (##raise-os-exception #f code prim path-or-settings)
                     code)
                 (##void))))))))

(define-prim (##create-directory
              path-or-settings
              #!optional
              (raise-os-exception? (macro-absent-obj)))
  (##create-directory-or-fifo
   create-directory
   path-or-settings
   raise-os-exception?))

(define-prim (create-directory path-or-settings)
  (macro-force-vars (path-or-settings)
    (##create-directory path-or-settings)))

(define-prim (##create-fifo
              path-or-settings
              #!optional
              (raise-os-exception? #t))
  (##create-directory-or-fifo
   create-fifo
   path-or-settings
   raise-os-exception?))

(define-prim (create-fifo path-or-settings)
  (macro-force-vars (path-or-settings)
    (##create-fifo path-or-settings)))

(define-prim (##create-link
              old-path
              new-path
              #!optional
              (raise-os-exception? #t))
  (let* ((resolved-old-path
          (##path-resolve old-path))
         (resolved-new-path
          (##path-resolve new-path))
         (code
          (##os-create-link resolved-old-path resolved-new-path)))
    (if (##fx< code 0)
        (if raise-os-exception?
            (##raise-os-exception #f code create-link old-path new-path)
            code)
        (##void))))

;;;----------------------------------------------------------------------------

(define (##search-module-with-exts mod-filename-noext mod-dir root path exts)
  (let ((mod-path-noext (##path-expand mod-filename-noext mod-dir)))

    (define (try-opening-source-file path cont)
      (and ##debug-modules?
           (##debug-modules-trace 'try-opening-source-file path))
      (##make-input-path-psettings
       (##list 'path: path
               'char-encoding: 'UTF-8
               'eol-encoding: 'cr-lf)
       (lambda ()
         #f)
       (lambda (psettings)
         (let ((path (macro-psettings-path psettings)))
           (##open-file-generic-from-psettings
            psettings
            #f ;; raise-os-exception?
            cont
            (let () (declare (standard-bindings)) open-input-file)
            path
            (macro-absent-obj))))))

    (define (check-source-with-ext ext)
      (let ((mod-path (##string-append mod-path-noext (##car ext))))
        (try-opening-source-file
         mod-path
         (lambda (port resolved-path)
           (and (##not (##fixnum? port))
                (##vector mod-dir
                          mod-filename-noext
                          ext
                          mod-path
                          port
                          root
                          path))))))

    (let loop ((exts exts))
      (and (##pair? exts)
           (or (check-source-with-ext (##car exts))
               (loop (##cdr exts)))))))

(define (##search-module-at dirs nested-dirs root exts)
  (and (##pair? dirs)
       (let ()

         (define (check dirs2)
           (##search-module-with-exts
            (##car dirs)
            (##path-join-reversed dirs2 root)
            root
            dirs2
            exts))

         (or (check nested-dirs)
             (and (##pair? nested-dirs)
                  (check (##cdr nested-dirs)))))))

(define (##search-module-in-dir modref dir)
  (let* ((host
          (macro-modref-host modref))
         (tag
          (macro-modref-tag modref))
         (rpath
          (macro-modref-rpath modref)))
    (if (or host tag)

        (##search-module-at
         rpath
         (##butlast rpath)
         (##path-join-reversed
          (##list (##string-append "@" (or tag "")))
          (##path-expand (##last rpath)
                         (if host
                             (##path-join-reversed host dir)
                             dir)))
         ##scheme-file-extensions)

        (let ((main-repo-path
               (##path-expand "@" (##path-expand (##last rpath) dir))))
          (if (##file-exists? main-repo-path)

              (##search-module-at
               rpath
               (##butlast rpath)
               main-repo-path
               ##scheme-file-extensions)

              (##search-module-at
               rpath
               rpath
               dir
               ##scheme-file-extensions))))))

(define (##default-search-module-in-search-order modref search-order)
  (let loop ((lst search-order))
    (and (##pair? lst)
         (let ((dir (##car lst)))
           (or (##search-module-in-dir
                modref
                (##path-expand-in-initial-current-directory dir))
               (loop (##cdr lst)))))))

(define ##search-module-in-search-order
  ##default-search-module-in-search-order)

(define-prim (##search-module-in-search-order-set! x)
  (set! ##search-module-in-search-order x))

(define-prim (##search-module
              modref
              #!optional
              (search-order (##get-module-search-order)))
  (##search-module-in-search-order modref search-order))

(define-prim (##module-build-subdir-path mod-dir mod-filename-noext target)
  (##path-expand (##module-build-subdir-name mod-filename-noext target)
                 mod-dir))

(define-prim (##module-build-subdir-name mod-filename-noext target)
  (##string-append mod-filename-noext
                   "@gambit"
                   (##module-system-configuration-string target)))

(define-prim (##module-system-configuration-string target)
  (##string-append (##number->string (##system-version))
                   "@"
                   (##symbol->string target)))


(define-prim (##path-directory path)
  (##substring path 0 (##path-directory-end path)))

(define-prim (path-directory path)
  (macro-force-vars (path)
    (macro-check-string path 1 (path-directory path)
      (##path-directory path))))

(define-prim (##path-strip-directory path)
  (##substring path (##path-directory-end path) (##string-length path)))

(define-prim (path-strip-directory path)
  (macro-force-vars (path)
    (macro-check-string path 1 (path-strip-directory path)
      (##path-strip-directory path))))

(define-prim (##path-strip-trailing-directory-separator path)
  (let* ((directory-separator
          (if (##uri-scheme-prefixed? path)
              #\/
              (let ((cd (##current-directory)))
                (##string-ref cd (##fx- (##string-length cd) 1)))))
         (len
          (##string-length path)))
    (if (and (##fx< 0 len)
             (let ((c (##string-ref path (##fx- len 1))))
               (or (##char=? c directory-separator)
                   (##char=? c #\/))))
        (##substring path 0 (##fx- len 1))
        path)))

(define-prim (path-strip-trailing-directory-separator path)
  (macro-force-vars (path)
    (macro-check-string path 1 (path-strip-trailing-directory-separator path)
      (##path-strip-trailing-directory-separator path))))

(define-prim (##path-volume-end path)
  (let* ((directory-separator
          (if (##uri-scheme-prefixed? path)
              #\/
              (let ((cd (##current-directory)))
                (##string-ref cd (##fx- (##string-length cd) 1)))))
         (vol-end
          (##path-volume-end-using-dir-sep path directory-separator)))
    vol-end))

(define-prim (##path-volume path)
  (##substring path 0 (##path-volume-end path)))

(define-prim (path-volume path)
  (macro-force-vars (path)
    (macro-check-string path 1 (path-volume path)
      (##path-volume path))))

(define-prim (##path-strip-volume path)
  (##substring path (##path-volume-end path) (##string-length path)))

(define-prim (path-strip-volume path)
  (macro-force-vars (path)
    (macro-check-string path 1 (path-strip-volume path)
      (##path-strip-volume path))))

;;;----------------------------------------------------------------------------

(define-prim (##executable-path)
  (let ((path (##os-executable-path)))
    (if (##fixnum? path)
        (##raise-os-exception
         #f
         path
         executable-path)
        (##path-normalize path))))

(define-prim (executable-path)
  (##executable-path))

(define-prim (##process-mnemonic-identifier)
  (let* ((pcl ##processed-command-line)
	 (path (if (##pair? pcl)
		   (##car pcl)
		   (let ((exec-path (##os-executable-path)))
		     (if (##string? exec-path)
			 exec-path
			 #f)))))
    (##string-append (if path
			 (##path-strip-extension (##path-strip-directory path))
			 "process")
		     "-"
		     (##number->string (##os-getpid)))))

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

(define-prim (create-link old-path new-path)
  (macro-force-vars (old-path new-path)
    (macro-check-string old-path 1 (create-link old-path new-path)
      (macro-check-string new-path 2 (create-link old-path new-path)
        (##create-link old-path new-path)))))

(define-prim (##create-symbolic-link
              old-path
              new-path
              #!optional
              (raise-os-exception? #t))
  (let* ((resolved-old-path
          (##path-resolve old-path))
         (resolved-new-path
          (##path-resolve new-path))
         (code
          (##os-create-symbolic-link resolved-old-path resolved-new-path)))
    (if (##fx< code 0)
        (if raise-os-exception?
            (##raise-os-exception #f code create-symbolic-link old-path new-path)
            code)
        (##void))))

(define-prim (create-symbolic-link old-path new-path)
  (macro-force-vars (old-path new-path)
    (macro-check-string old-path 1 (create-symbolic-link old-path new-path)
      (macro-check-string new-path 2 (create-symbolic-link old-path new-path)
        (##create-symbolic-link old-path new-path)))))

(define-prim (##delete-directory
              path
              #!optional
              (raise-os-exception? #t))
  (let* ((resolved-path
          (##path-resolve path))
         (code
          (##os-delete-directory resolved-path)))
    (if (##fx< code 0)
        (if raise-os-exception?
            (##raise-os-exception
             #f
             code
             delete-directory
             path)
            code)
        (##void))))

(define-prim (delete-directory path)
  (macro-force-vars (path)
    (macro-check-string path 1 (delete-directory path)
      (##delete-directory path))))

(define-prim (##rename-file
              old-path
              new-path
              #!optional
              (replace? (macro-absent-obj))
              (raise-os-exception? #t))
  (let* ((resolved-old-path
          (##path-resolve old-path))
         (resolved-new-path
          (##path-resolve new-path))
         (code
          (##os-rename-file
           resolved-old-path
           resolved-new-path
           (##not (##eq? replace? #f))))) ;; default is replace? = #t
    (if (##fx< code 0)
        (if raise-os-exception?
            (##raise-os-exception
             #f
             code
             rename-file
             old-path
             new-path
             replace?)
            code)
        (##void))))

(define-prim (rename-file
              old-path
              new-path
              #!optional
              (replace? (macro-absent-obj)))
  (macro-force-vars (old-path new-path replace?)
    (macro-check-string old-path 1 (rename-file old-path new-path replace?)
      (macro-check-string new-path 2 (rename-file old-path new-path replace?)
        (##rename-file old-path new-path replace?)))))

(define-prim (##copy-file
              old-path
              new-path
              #!optional
              (raise-os-exception? #t))
  (let* ((resolved-old-path
          (##path-resolve old-path))
         (resolved-new-path
          (##path-resolve new-path))
         (code
          (##os-copy-file
           resolved-old-path
           resolved-new-path)))
    (if (##fx< code 0)
        (if raise-os-exception?
            (##raise-os-exception
             #f
             code
             copy-file
             old-path
             new-path)
            code)
        (##void))))

(define-prim (copy-file old-path new-path)
  (macro-force-vars (old-path new-path)
    (macro-check-string old-path 1 (copy-file old-path new-path)
      (macro-check-string new-path 2 (copy-file old-path new-path)
        (##copy-file old-path new-path)))))

(define-prim (##delete-file
              path
              #!optional
              (raise-os-exception? #t))
  (let* ((resolved-path
          (##path-resolve path))
         (code
          (##os-delete-file resolved-path)))
    (if (##fx< code 0)
        (if raise-os-exception?
            (##raise-os-exception
             #f
             code
             delete-file
             path)
            code)
        (##void))))

(define-prim (delete-file path)
  (macro-force-vars (path)
    (macro-check-string path 1 (delete-file path)
      (##delete-file path))))

(define-prim (##delete-file-or-directory
              path
              #!optional
              (recursive? (macro-absent-obj))
              (raise-os-exception? #t))
  (let ((rec? (if (##eq? recursive? (macro-absent-obj)) #f recursive?)))

    (define (del-dir-content dir-path)
      (##open-directory-aux
       #f
       (lambda (dir-port)
         (if (##fixnum? dir-port)
             dir-port
             (let loop ()
               (let ((filename (##read dir-port)))
                 (if (##eof-object? filename)
                     (begin
                       (##close-port dir-port)
                       #f)
                     (if (or (##string=? filename ".")
                             (##string=? filename ".."))
                         ;; it should never be the case that filename is
                         ;; "." or ".." because of the use of the option
                         ;; ignore-hidden: 'dot-and-dot-dot
                         ;; but we double check anyway because it would
                         ;; be very bad to recurse on "." and ".." if
                         ;; there was a bug in ##open-directory-aux
                         (loop)
                         (let ((result (del (##path-expand filename dir-path))))
                           (if result
                               (begin
                                 (##close-port dir-port)
                                 result)
                               (loop)))))))))
       open-directory
       (##list path: dir-path
               ignore-hidden: 'dot-and-dot-dot)))

    (define (del path)
      (let ((info (##file-info-aux path #f)))
        (if (##fixnum? info)
            info
            (case (macro-file-info-type info)
              ((directory)
               (or (and rec?
                        (del-dir-content path))
                   (let ((result (##delete-directory path #f)))
                     (if (##fixnum? result)
                         result
                         #f))))
              (else
               (let ((result (##delete-file path #f)))
                 (if (##fixnum? result)
                     result
                     #f)))))))

    (let ((result (del path)))
      (if result
          (if raise-os-exception?
              (##raise-os-exception
               #f
               result
               delete-file-or-directory
               path
               recursive?)
              result)
          (##void)))))

(define-prim (delete-file-or-directory
              path
              #!optional
              (recursive? (macro-absent-obj)))
  (macro-force-vars (path recursive?)
    (macro-check-string path 1 (delete-file-or-directory path recursive?)
      (if (##eq? recursive? (macro-absent-obj))
          (##delete-file-or-directory path)
          (##delete-file-or-directory path recursive?)))))

(define-prim (##directory-files
              #!optional
              (path-or-settings (macro-absent-obj)))
  (##open-directory-aux
   #t
   (lambda (port)
     (let ((files (##read-all port ##read)))
       (##close-input-port port)
       files))
   directory-files
   path-or-settings))

(define-prim (directory-files
              #!optional
              (path-or-settings (macro-absent-obj)))
  (macro-force-vars (path-or-settings)
    (##directory-files path-or-settings)))


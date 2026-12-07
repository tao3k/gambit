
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

;;;----------------------------------------------------------------------------

;;; Pathname operations.

(define (##uri-scheme-prefix-end str start end)

  ;; Parses the string str between the indexes start and end, and checks
  ;; that it is a valid URI scheme followed by :// .  The procedure
  ;; returns the index after the second slash, otherwise it returns #f.

  (let loop ((i start))
    (and (##fx< i end)
         (let ((c (##string-ref str i)))
           (cond ((or (and (##char<=? #\a c)
                           (##char<=? c #\z))
                      (and (##char<=? #\A c)
                           (##char<=? c #\Z))
                      (and (##fx> i start)
                           (or (and (##char<=? #\0 c)
                                    (##char<=? c #\9))
                               (##char=? c #\+)
                               (##char=? c #\-)
                               (##char=? c #\.))))
                  (loop (##fx+ i 1)))
                 ((##char=? c #\:)
                  (and (##fx< (##fx+ i 2) end)
                       (##char=? (##string-ref str (##fx+ i 1)) #\/)
                       (##char=? (##string-ref str (##fx+ i 2)) #\/)
                       (##fx+ i 3)))
                 (else
                  #f))))))

(define (##uri-scheme-prefixed? path)
  (macro-case-target
   ((js)
    (##uri-scheme-prefix-end path 0 (##string-length path)))
   (else
    #f)))

(define-prim (##path-volume-end-using-dir-sep path directory-separator)
  (if (##uri-scheme-prefixed? path)
      0
      (cond #; ;; old Mac paths are deprecated
            ((##char=? #\: directory-separator)
             (let loop1 ((i 0))
               (if (##fx< i (##string-length path))
                   (let ((c (##string-ref path i)))
                     (if (##char=? #\: c)
                         i
                         (loop1 (##fx+ i 1))))
                   0)))
            ((##char=? #\\ directory-separator)
             (if (##fx= 0 (##string-length path))
                 0
                 (let ((c (##string-ref path 0)))
                   (cond ((or (and (##char<=? #\a c)
                                   (##char<=? c #\z))
                              (and (##char<=? #\A c)
                                   (##char<=? c #\Z)))
                          (if (and (##fx< 1 (##string-length path))
                                   (##char=? #\: (##string-ref path 1)))
                              2
                              0))
                         ((or (##char=? #\\ c)
                              (##char=? #\/ c))
                          (if (and (##fx< 1 (##string-length path))
                                   (let ((c (##string-ref path 1)))
                                     (or (##char=? #\\ c)
                                         (##char=? #\/ c))))
                              (let loop2 ((i 2))
                                (if (##fx< i (##string-length path))
                                    (let ((c (##string-ref path i)))
                                      (if (or (##char=? #\\ c)
                                              (##char=? #\/ c))
                                          i
                                          (loop2 (##fx+ i 1))))
                                    0))
                              0))
                         (else
                          0)))))
            (else
             0))))

(define ##path-resolve-hook #f)

(define-prim (##path-resolve-hook-set! x)
  (set! ##path-resolve-hook x))

(define-prim (##path-resolve path)
  (let ((pr-hook ##path-resolve-hook))
    (if (##procedure? pr-hook)
        (let ((result
               (pr-hook path)))
          (if (##string? result)
              result
              (##raise-error-exception
               "STRING result expected but got"
               (##list result))))
        (##default-path-resolve path))))

(define-prim (##default-path-resolve path)
  (##path-expand path))

(define ##path-unresolve-hook #f)

(define-prim (##path-unresolve-hook-set! x)
  (set! ##path-unresolve-hook x))

(define-prim (##path-unresolve path)
  (let ((pu-hook ##path-unresolve-hook))
    (if (##procedure? pu-hook)
        (let ((result
               (pu-hook path)))
          (if (##string? result)
              result
              (##raise-error-exception
               "STRING result expected but got"
               (##list result))))
        (##default-path-unresolve path))))

(define-prim (##default-path-unresolve path)
  path)

(define ##path-expand-hook #f)

(define-prim (##path-expand-hook-set! x)
  (set! ##path-expand-hook x))

(define-prim (##path-expand
              path
              #!optional
              (origin (macro-absent-obj)))
  (let ((pe-hook ##path-expand-hook))
    (if (##procedure? pe-hook)
        (let ((result
               (if (##eq? origin (macro-absent-obj))
                   (pe-hook path)
                   (pe-hook path origin))))
          (if (##string? result)
              result
              (##raise-error-exception
               "STRING result expected but got"
               (##list result))))
        (if (##eq? origin (macro-absent-obj))
            (##default-path-expand path)
            (##default-path-expand path origin)))))

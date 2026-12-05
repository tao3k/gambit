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

(define-prim (##default-path-expand
              path
              #!optional
              (origin (macro-absent-obj)))
  (if (##uri-scheme-prefixed? path)
      path
      (let* ((cd
              (##current-directory))
             (directory-separator
              (if (or (##fx= 0 (##string-length cd))
                      (##uri-scheme-prefixed? cd))
                  #\/
                  (##string-ref cd (##fx- (##string-length cd) 1)))))

        (define (expand p orig)

          (define (relative dir-sep?)
            (let* ((dir
                    (if (##not orig)
                        cd
                        (let* ((d orig) ;; (expand orig #f)
                               (len (##string-length d)))
                          (if (or (##fx= len 0)
                                  (##char=? (##string-ref d
                                                          (##fx- len 1))
                                            directory-separator))
                              d
                              (##string-append
                               d
                               (##string directory-separator))))))
                   (len
                    (if dir-sep?
                        (if #f
                            #; ;; old Mac paths are deprecated
                            (##char=? #\: directory-separator)
                            (##fx- (##string-length dir) 1)
                            (##path-volume-end-using-dir-sep
                             dir
                             directory-separator))
                        (##string-length dir))))
              (if (##fx= len 0)
                  p
                  (let ((result
                         (##make-string
                          (##fx+ len (##string-length p)))))
                    (##substring-move! dir 0 len result 0)
                    (##substring-move! p 0 (##string-length p) result len)
                    result))))

          (define (absolute vol-end dir-sep?)
            (if dir-sep?
                p
                (let ((result
                       (##make-string (##fx+ 1 (##string-length p)))))
                  (##substring-move! p 0 vol-end result 0)
                  (##string-set! result vol-end directory-separator)
                  (##substring-move! p vol-end (##string-length p) result (##fx+ vol-end 1))
                  result)))

          (define (tilde-end)
            (if (##fx= 0 (##string-length p))
                0
                (if (##char=? #\~ (##string-ref p 0))
                    (let loop ((i 1))
                      (if (##fx< i (##string-length p))
                          (let ((c (##string-ref p i)))
                            (cond ((or (##char=? c directory-separator)
                                       (##char=? c #\/))
                                   i)
                                  (else
                                   (loop (##fx+ i 1)))))
                          i))
                    0)))

          (define (prepend-directory dir start)
            (if (##fixnum? dir)
                (##raise-os-exception #f dir path-expand path origin)
                (let* ((dir-len
                        (##string-length dir))
                       (ends-with-dir-sep?
                        (and (##fx< 0 dir-len)
                             (##char=? directory-separator
                                       (##string-ref dir (##fx- dir-len 1)))))
                       (dir-end
                        (if ends-with-dir-sep? (##fx- dir-len 1) dir-len))
                       (rest-len
                        (##fx- (##string-length p)
                               start))
                       (len
                        (##fx+ dir-end
                               1 ;; for directory separator
                               (if (##fx< 0 rest-len)
                                   (##fx- rest-len 1)
                                   0)))
                       (result
                        (##make-string len)))
                  (##substring-move! dir 0 dir-end result 0)
                  (##substring-move! p start (##string-length p) result dir-end)
                  (##string-set! result dir-end directory-separator)
                  (expand result orig))))

          (define (err code)
            (##raise-os-exception #f code path-expand path origin))

          (define (expand-in-instdir relpath instdir-name)
            (let ((dir (##os-path-gambitdir-map-lookup instdir-name)))
              (cond ((##fixnum? dir)
                     (err dir))
                    (dir
                     (let ((expanded-dir
                            (##path-expand-in-initial-current-directory dir)))
                       (expand relpath
                               expanded-dir)))
                    ((##string=? instdir-name "execdir")
                     (let ((exec-path (##os-executable-path)))
                       (if (##fixnum? exec-path)
                           (err exec-path)
                           (expand relpath
                                   (##path-directory exec-path)))))
                    (else
                     (let ((dir (##os-path-gambitdir)))
                       (if (##fixnum? dir)
                           (err dir)
                           (let ((expanded-dir
                                  (##path-expand-in-initial-current-directory dir)))
                             (expand relpath
                                     (if (##fx= 0 (##string-length instdir-name))
                                         expanded-dir
                                         (expand instdir-name
                                                 expanded-dir))))))))))

          (let ((t-end (tilde-end)))
            (if (##fx< 0 t-end)

                (cond ((##fx= 1 t-end)
                       (let ((homedir (##os-path-homedir)))
                         (cond ((##fixnum? homedir)
                                (err homedir))
                               (homedir
                                (prepend-directory homedir t-end))
                               (else
                                (expand "~~" #f)))))
                      ((##char=? #\~ (##string-ref p 1))
                       (let* ((len
                               (##string-length p))
                              (instdir-name
                               (##substring p 2 t-end))
                              (relpath
                               (##substring p
                                            (if (##fx= t-end len)
                                                t-end
                                                (##fx+ t-end 1))
                                            len)))
                         (expand-in-instdir
                          relpath
                          instdir-name)))
                      (else
                       (let ((info (##user-info (##substring p 1 t-end) #f)))
                         (prepend-directory
                          (if (##fixnum? info)
                              info
                              (macro-user-info-home info))
                          t-end))))

                (let* ((vol-end
                        (##path-volume-end-using-dir-sep p directory-separator))
                       (dir-sep?
                        (and (##fx< vol-end (##string-length p))
                             (let ((c (##string-ref p vol-end)))
                               (or (##char=? c directory-separator)
                                   (##char=? c #\/))))))
                  (if (##fx= vol-end 0)
                      (relative dir-sep?)
                      (absolute vol-end dir-sep?))))))

        (expand path (if (##eq? origin (macro-absent-obj)) #f origin)))))

(define-prim (##path-expand-in-initial-current-directory path)
  (##path-expand path (##initial-current-directory)))

(define-prim (path-expand
              path
              #!optional
              (origin (macro-absent-obj)))
  (macro-force-vars (path origin)
    (macro-check-string path 1 (path-expand path origin)
      (if (##eq? origin (macro-absent-obj))
          (##path-expand path)
          (macro-check-string origin 2 (path-expand path origin)
            (##path-expand path origin))))))

(define-prim (##path-join parts path)
  (if (##pair? parts)
      (##path-join (##cdr parts)
                   (##path-expand (##car parts) path))
      path))

(define-prim (##path-join-reversed rparts path)
  (if (##pair? rparts)
      (##path-expand (##car rparts)
                     (##path-join-reversed (##cdr rparts)
                                           path))
      path))

(define-prim (##path-normalize
              path
              #!optional
              (allow-relative? (macro-absent-obj))
              (origin (macro-absent-obj))
              (raise-os-exception? (macro-absent-obj)))

  (define (normalize path)
    (let ((dir
           (##os-path-normalize-directory path)))
      (if (##fixnum? dir)
          (let ((parent-dir
                 (##os-path-normalize-directory (##path-directory path))))
            (if (##fixnum? parent-dir)
                parent-dir
                (##string-append parent-dir (##path-strip-directory path))))
          dir)))

  (if (##uri-scheme-prefixed? path)
      path
      (let* ((cd
              (##current-directory))
             (directory-separator
              (##string-ref cd (##fx- (##string-length cd) 1)))
             (dir
              (if (or (##not origin) (##eq? origin (macro-absent-obj)))
                  cd
                  (normalize (##path-expand origin cd))))
             (p
              (normalize (##path-expand path dir))))
        (if (##fixnum? p)
            (if raise-os-exception?
                (##raise-os-exception
                 #f
                 p
                 path-normalize
                 path
                 allow-relative?
                 origin
                 raise-os-exception?)
                p)
            (if (or (##eq? allow-relative? (macro-absent-obj))
                    (##not allow-relative?))
                p
                (let* ((first-diff
                        (let loop1 ((i 0))
                          (if (and (##fx< i (##string-length dir))
                                   (##fx< i (##string-length p))
                                   (##char=? (##string-ref dir i)
                                             (##string-ref p i)))
                              (loop1 (##fx+ i 1))
                              i)))
                       (vol-end
                        (##path-volume-end-using-dir-sep dir directory-separator)))
                  (if (##fx< first-diff vol-end)
                      p
                      (let* ((common-dir-end
                              (let loop2 ((i (##fx- first-diff 1)))
                                (if (##fx< i vol-end)
                                    0
                                    (let ((c (##string-ref dir i)))
                                      (if (or (##char=? c directory-separator)
                                              (##char=? c #\/))
                                          (##fx+ i 1)
                                          (loop2 (##fx- i 1)))))))
                             (nb-hops
                              (let loop3 ((i first-diff) (nb-hops 0))
                                (if (##fx< i (##string-length dir))
                                    (loop3 (##fx+ i 1)
                                           (let ((c (##string-ref dir i)))
                                             (if (or (##char=? c directory-separator)
                                                     (##char=? c #\/))
                                                 (##fx+ nb-hops 1)
                                                 nb-hops)))
                                    (if #f
                                        #; ;; old Mac paths are deprecated
                                        (and (##char=? #\: directory-separator)
                                             (or (##fx< 0 nb-hops)
                                                 (let loop4 ((i first-diff))
                                                   (if (##fx<
                                                        i
                                                        (##string-length p))
                                                       (if (##char=?
                                                            #\:
                                                            (##string-ref p i))
                                                           #t
                                                           (loop4 (##fx+ i 1)))
                                                       #f))))
                                        (##fx+ nb-hops 1)
                                        nb-hops))))
                             (hop
                              (cond
                               #; ;; old Mac paths are deprecated
                               ((##char=? #\: directory-separator)
                                ":")
                               ((##char=? #\\ directory-separator)
                                "..\\")
                               (else
                                "../")))
                             (hop-len
                              (##fx* (##string-length hop) nb-hops))
                             (length-reduction
                              (##fx- common-dir-end hop-len)))

                        (if (and (##fx< length-reduction (##string-length p))
                                 (or (##not (##eq? allow-relative? 'shortest))
                                     (##fx< 0 length-reduction)))
                            (let ((result
                                   (##make-string
                                    (##fx- (##string-length p)
                                           length-reduction))))
                              (##substring-move!
                               p
                               common-dir-end
                               (##string-length p)
                               result
                               hop-len)
                              (let loop5 ((i (##fx- nb-hops 1)))
                                (if (##fx< i 0)
                                    result
                                    (begin
                                      (##substring-move!
                                       hop
                                       0
                                       (##string-length hop)
                                       result
                                       (##fx* i (##string-length hop)))
                                      (loop5 (##fx- i 1))))))
                            p)))))))))

(define-prim (path-normalize
              path
              #!optional
              (allow-relative? (macro-absent-obj))
              (origin (macro-absent-obj))
              (raise-os-exception? (macro-absent-obj)))
  (macro-force-vars (path allow-relative? origin raise-os-exception?)
    (macro-check-string path 1 (path-normalize path allow-relative? origin)
      (if (##eq? allow-relative? (macro-absent-obj))
          (##path-normalize path)
          (if (##eq? origin (macro-absent-obj))
              (##path-normalize path allow-relative?)
              (macro-check-string origin 2 (path-normalize path allow-relative? origin)
                (if (##eq? raise-os-exception? (macro-absent-obj))
                    (##path-normalize path allow-relative? origin)
                    (##path-normalize path allow-relative? origin raise-os-exception?))))))))

(define-prim (##path-extension-start path)
  (let* ((directory-separator
          (if (##uri-scheme-prefixed? path)
              #\/
              (let ((cd (##current-directory)))
                (##string-ref cd (##fx- (##string-length cd) 1)))))
         (vol-end
          (##path-volume-end-using-dir-sep path directory-separator)))
    (let loop ((i (##fx- (##string-length path) 1)))
      (if (##fx< vol-end i)
          (let ((c (##string-ref path (##fx- i 1))))
            (cond ((or (##char=? c directory-separator)
                       (##char=? c #\/))
                   (##string-length path))
                  ((##char=? (##string-ref path i) #\.)
                   i)
                  (else
                   (loop (##fx- i 1)))))
          (##string-length path)))))

(define-prim (##path-extension path)
  (##substring path (##path-extension-start path) (##string-length path)))

(define-prim (path-extension path)
  (macro-force-vars (path)
    (macro-check-string path 1 (path-extension path)
      (##path-extension path))))

(define-prim (##path-strip-extension path)
  (##substring path 0 (##path-extension-start path)))

(define-prim (path-strip-extension path)
  (macro-force-vars (path)
    (macro-check-string path 1 (path-strip-extension path)
      (##path-strip-extension path))))

(define-prim (##path-directory-end path)
  (let* ((directory-separator
          (if (##uri-scheme-prefixed? path)
              #\/
              (let ((cd (##current-directory)))
                (##string-ref cd (##fx- (##string-length cd) 1)))))
         (vol-end
          (##path-volume-end-using-dir-sep path directory-separator)))
    (let loop ((i (##fx- (##string-length path) 1)))
      (if (##fx< i vol-end)
          vol-end
          (let ((c (##string-ref path i)))
            (cond ((or (##char=? c directory-separator)
                       (##char=? c #\/))
                   (##fx+ i 1))
                  (else
                   (loop (##fx- i 1)))))))))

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


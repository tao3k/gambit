;;;----------------------------------------------------------------------------

(define-prim (##file-exists?
              path
              #!optional
              (chase? (macro-absent-obj)))
  (let ((result
         (##file-info-aux path
                          (if (##eq? chase? (macro-absent-obj))
                              #t
                              chase?))))
    (##not (##fixnum? result))))

(define-prim (file-exists?
              path
              #!optional
              (chase? (macro-absent-obj)))
  (macro-force-vars (path chase?)
    (macro-check-string path 1 (file-exists? path chase?)
      (##file-exists? path chase?))))

;;;----------------------------------------------------------------------------

(define-prim&proc (read-file-string path-or-settings)
  (##open-file-generic
   (macro-direction-in)
   #t ;; raise-os-exception?
   (lambda (port resolved-path)
     (let ((result (##read-line port #f)))
       (close-port port)
       result))
   (standard read-file-string)
   path-or-settings))

(define-prim&proc (read-file-string-list path-or-settings)
  (##open-file-generic
   (macro-direction-in)
   #t ;; raise-os-exception?
   (lambda (port resolved-path)
     (let loop ((lst '()))
       (let ((line (##read-line port)))
         (if (string? line)
             (loop (cons line lst))
             (begin
               (close-port port)
               (reverse lst))))))
   (standard read-file-string-list)
   path-or-settings))

(define-prim&proc (read-file-u8vector path-or-settings)
  (##open-file-generic
   (macro-direction-in)
   #t ;; raise-os-exception?
   (lambda (port resolved-path)
     (let ((info (##file-info-resolved-path resolved-path)))
       (if (fixnum? info)
           (##raise-os-exception #f info (standard read-file-u8vector) path-or-settings)
           (let* ((size (macro-file-info-size info))
                  (size+1 (fx+ size 1))
                  (u8vect (make-u8vector size+1))
                  (n (if (fx= size 0)
                         0
                         (read-subu8vector u8vect 0 size+1 port))))
             (if (fx< n size+1) ;; file did not grow since file-info called?
                 (begin
                   (u8vector-shrink! u8vect n)
                   (close-port port)
                   u8vect)
                 (let loop ((chunks (list u8vect)))
                   (define chunk-size 4096)
                   (let* ((new-chunk (make-u8vector chunk-size))
                          (n (read-subu8vector new-chunk 0 chunk-size port))
                          (new-chunks (cons new-chunk chunks)))
                     (u8vector-shrink! new-chunk n)
                     (if (fx< n chunk-size)
                         (begin
                           (close-port port)
                           (u8vector-concatenate (reverse new-chunks)))
                         (loop new-chunks)))))))))
   (standard read-file-u8vector)
   path-or-settings))

(define-prim&proc (write-file-string path-or-settings
                                     (string string))
  (##open-file-generic
   (macro-direction-out)
   #t ;; raise-os-exception?
   (lambda (port resolved-path)
     (##write-substring string 0 (string-length string) port)
     (close-port port)
     (void))
   (standard write-file-string)
   path-or-settings
   string))

(define-prim&proc (write-file-string-list path-or-settings
                                          (string-list proper-list))
  (##open-file-generic
   (macro-direction-out)
   #t ;; raise-os-exception?
   (lambda (port resolved-path)
     (let loop ((lst string-list))
       (macro-force-vars (lst)
         (if (pair? lst)
             (let ((string (car lst)))
               (macro-force-vars (string)
                 (if (string? string)
                     (begin
                       (##write-substring string 0 (string-length string) port)
                       (newline port)
                       (loop (cdr lst)))
                     (begin
                       (close-port port)
                       (##fail-check-string-list '(2 . string-list) (standard write-file-string-list) path-or-settings string-list)))))
             (begin
               (close-port port)
               (macro-check-proper-list-null* lst string-list '(2 . string-list) (write-file-string-list path-or-settings string-list)
                 (void)))))))
   (standard write-file-string-list)
   path-or-settings
   string-list))

(define-prim&proc (write-file-u8vector path-or-settings
                                       (u8vector u8vector))
  (##open-file-generic
   (macro-direction-out)
   #t ;; raise-os-exception?
   (lambda (port resolved-path)
     (##write-subu8vector u8vector 0 (u8vector-length u8vector) port)
     (close-port port)
     (void))
   (standard write-file-u8vector)
   path-or-settings
   u8vector))

;;;----------------------------------------------------------------------------

;;; Implementation of user-info objects.

(implement-library-type-user-info)

(define-prim (##user-info
              user
              #!optional
              (raise-os-exception? #t))
  (let* ((ui (macro-make-user-info #f #f #f #f #f))
         (result (##os-user-info ui user)))
    (if (##fixnum? result)
        (if raise-os-exception?
            (##raise-os-exception #f result user-info user)
            result)
        result)))

(define-prim (user-info user)
  (macro-force-vars (user)
    (macro-check-string-or-nonnegative-fixnum user 1 (user-info user)
      (##user-info user))))

(define-prim (##user-name)
  (let ((result (##os-user-name)))
    (if (##fixnum? result)
        (##raise-os-exception #f result user-name)
        result)))

(define-prim (user-name)
  (##user-name))

;;;----------------------------------------------------------------------------

;;; Implementation of group-info objects.

(implement-library-type-group-info)

(define-prim (##group-info group)
  (let* ((gi (macro-make-group-info #f #f #f))
         (result (##os-group-info gi group)))
    (if (##fixnum? result)
        (##raise-os-exception #f result group-info group)
        result)))

(define-prim (group-info group)
  (macro-force-vars (group)
    (macro-check-string-or-nonnegative-fixnum group 1 (group-info group)
      (##group-info group))))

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


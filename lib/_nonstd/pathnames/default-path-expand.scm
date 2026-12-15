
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

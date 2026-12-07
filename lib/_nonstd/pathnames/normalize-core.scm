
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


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

;;;----------------------------------------------------------------------------

(define (##string->c-id str #!optional (allow-upper? #t))
  (let ((len (##string-length str)))
    (if (##fx= len 0)
        "_"
        (let loop1 ((i (##fx- len 1))
                    (lst '()))
          (if (##fx>= i 0)
              (let ((c (##string-ref str i)))
                (cond ((##char=? c #\_)
                       (loop1 (##fx- i 1)
                              (##cons c (##cons c lst))))
                      ((if (##fx= i 0)
                           (##c-id-initial? c allow-upper?)
                           (##c-id-subsequent? c allow-upper?))
                       (loop1 (##fx- i 1)
                              (##cons c lst)))
                      (else
                       (let ((n (##char->integer c)))
                         (if (##fx= n 0)
                             (loop1 (##fx- i 1)
                                    (##cons #\_ (##cons #\0 (##cons #\_ lst))))
                             (let loop2 ((n n)
                                         (lst (##cons #\_ lst)))
                               (if (##fx> n 0)
                                   (loop2 (##fxarithmetic-shift-right n 4)
                                          (##cons
                                           (##string-ref "0123456789abcdef"
                                                         (##fxand n 15))
                                           lst))
                                   (loop1 (##fx- i 1)
                                          (##cons #\_ lst)))))))))
              (##list->string lst))))))

(define (##c-id? str #!optional (allow-upper? #t))
  (let ((len (##string-length str)))
    (and (##fx> len 0)
         (##c-id-initial? (##string-ref str 0) allow-upper?)
         (let loop ((i (##fx- len 1)))
           (or (##fx= i 0)
               (and (##c-id-subsequent? (##string-ref str i) allow-upper?)
                    (loop (##fx- i 1))))))))

(define (##c-id-initial? c allow-upper?) ;; c is an ASCII letter or _
  (let ((n (##char->integer c)))
    (or (and (##fx>= n 97) (##fx<= n 122))
        (##fx= n 95)
        (and allow-upper? (##fx>= n 65) (##fx<= n 90)))))

(define (##c-id-subsequent? c allow-upper?) ;; c is an ASCII letter, _ or 0..9
  (or (##c-id-initial? c allow-upper?)
      (let ((n (##char->integer c)))
        (and (##fx>= n 48) (##fx<= n 57)))))


;;;----------------------------------------------------------------------------

;;; Implementation of file-info objects.

(implement-library-type-file-info)

(define-prim (##file-info? obj)
  (macro-file-info? obj))

(define-prim (##file-info-type info)
  (macro-file-info-type info))

(define-prim (##file-info-device info)
  (macro-file-info-device info))

(define-prim (##file-info-inode info)
  (macro-file-info-inode info))

(define-prim (##file-info-mode info)
  (macro-file-info-mode info))

(define-prim (##file-info-number-of-links info)
  (macro-file-info-number-of-links info))

(define-prim (##file-info-owner info)
  (macro-file-info-owner info))

(define-prim (##file-info-group info)
  (macro-file-info-group info))

(define-prim (##file-info-size info)
  (macro-file-info-size info))

(define-prim (##file-info-last-access-time info)
  (macro-file-info-last-access-time info))

(define-prim (##file-info-last-modification-time info)
  (macro-file-info-last-modification-time info))

(define-prim (##file-info-last-change-time info)
  (macro-file-info-last-change-time info))

(define-prim (##file-info-attributes info)
  (macro-file-info-attributes info))

(define-prim (##file-info-creation-time info)
  (macro-file-info-creation-time info))

(define-prim (##file-info-aux
              path
              #!optional
              (chase? (macro-absent-obj)))
  (##file-info-resolved-path (##path-resolve path) chase?))

(define-prim (##file-info-resolved-path
              resolved-path
              #!optional
              (chase? (macro-absent-obj)))
  (let* ((fi
          (macro-make-file-info ;; will be initialized by ##os-file-info
           0  ;; type
           0  ;; device
           0  ;; inode
           0  ;; mode
           0  ;; number-of-links
           0  ;; owner
           0  ;; group
           0  ;; size
           (macro-inexact--inf) ;; last-access-time
           (macro-inexact--inf) ;; last-modification-time
           (macro-inexact--inf) ;; last-change-time
           0  ;; attributes
           (macro-inexact--inf)));; creation-time
         (result
          (##os-file-info fi
                          resolved-path
                          (if (##eq? chase? (macro-absent-obj))
                              #t
                              chase?))))

    (define (convert-time t)
      (macro-make-time t #f #f #f))

    (if (##fixnum? result)
        result
        (begin
          (let ((type
                 (case (macro-file-info-type result)
                   ((1)  'regular)
                   ((2)  'directory)
                   ((3)  'character-special)
                   ((4)  'block-special)
                   ((5)  'fifo)
                   ((6)  'symbolic-link)
                   ((7)  'socket)
                   (else 'unknown))))
            (##unchecked-structure-set!
             result
             type
             1
             (macro-type-file-info)
             #f))

          (##unchecked-structure-set!
           result
           (convert-time (macro-file-info-last-access-time result))
           9
           (macro-type-file-info)
           #f)

          (##unchecked-structure-set!
           result
           (convert-time (macro-file-info-last-modification-time result))
           10
           (macro-type-file-info)
           #f)

          (##unchecked-structure-set!
           result
           (convert-time (macro-file-info-last-change-time result))
           11
           (macro-type-file-info)
           #f)

          (##unchecked-structure-set!
           result
           (convert-time (macro-file-info-creation-time result))
           13
           (macro-type-file-info)
           #f)

          result))))

(define-prim (##file-info
              path
              #!optional
              (chase? #t)
              (raise-os-exception? #t))
  (let ((info (##file-info-aux path chase?)))
    (if (##fixnum? info)
        (and raise-os-exception?
             (##raise-os-exception #f info file-info path chase? raise-os-exception?))
        info)))

(define-prim (file-info
              path
              #!optional
              (chase? (macro-absent-obj))
              (raise-os-exception? (macro-absent-obj)))
  (macro-force-vars (path chase? raise-os-exception?)
    (macro-check-string path 1 (file-info path chase? raise-os-exception?)
      (##file-info path chase? raise-os-exception?))))

(define-prim (file-type path)
  (macro-force-vars (path)
    (macro-check-string path 1 (file-type path)
      (let ((info (##file-info-aux path)))
        (if (##fixnum? info)
            (##raise-os-exception #f info file-type path)
            (macro-file-info-type info))))))

(define-prim (file-device path)
  (macro-force-vars (path)
    (macro-check-string path 1 (file-device path)
      (let ((info (##file-info-aux path)))
        (if (##fixnum? info)
            (##raise-os-exception #f info file-device path)
            (macro-file-info-device info))))))

(define-prim (file-inode path)
  (macro-force-vars (path)
    (macro-check-string path 1 (file-inode path)
      (let ((info (##file-info-aux path)))
        (if (##fixnum? info)
            (##raise-os-exception #f info file-inode path)
            (macro-file-info-inode info))))))

(define-prim (file-mode path)
  (macro-force-vars (path)
    (macro-check-string path 1 (file-mode path)
      (let ((info (##file-info-aux path)))
        (if (##fixnum? info)
            (##raise-os-exception #f info file-mode path)
            (macro-file-info-mode info))))))

(define-prim (file-number-of-links path)
  (macro-force-vars (path)
    (macro-check-string path 1 (file-number-of-links path)
      (let ((info (##file-info-aux path)))
        (if (##fixnum? info)
            (##raise-os-exception #f info file-number-of-links path)
            (macro-file-info-number-of-links info))))))

(define-prim (file-owner path)
  (macro-force-vars (path)
    (macro-check-string path 1 (file-owner path)
      (let ((info (##file-info-aux path)))
        (if (##fixnum? info)
            (##raise-os-exception #f info file-owner path)
            (macro-file-info-owner info))))))

(define-prim (file-group path)
  (macro-force-vars (path)
    (macro-check-string path 1 (file-group path)
      (let ((info (##file-info-aux path)))
        (if (##fixnum? info)
            (##raise-os-exception #f info file-group path)
            (macro-file-info-group info))))))

(define-prim (file-size path)
  (macro-force-vars (path)
    (macro-check-string path 1 (file-size path)
      (let ((info (##file-info-aux path)))
        (if (##fixnum? info)
            (##raise-os-exception #f info file-size path)
            (macro-file-info-size info))))))

(define-prim (file-last-access-time path)
  (macro-force-vars (path)
    (macro-check-string path 1 (file-last-access-time path)
      (let ((info (##file-info-aux path)))
        (if (##fixnum? info)
            (##raise-os-exception #f info file-last-access-time path)
            (macro-file-info-last-access-time info))))))

(define-prim (file-last-modification-time path)
  (macro-force-vars (path)
    (macro-check-string path 1 (file-last-modification-time path)
      (let ((info (##file-info-aux path)))
        (if (##fixnum? info)
            (##raise-os-exception #f info file-last-modification-time path)
            (macro-file-info-last-modification-time info))))))

(define-prim (file-last-change-time path)
  (macro-force-vars (path)
    (macro-check-string path 1 (file-last-change-time path)
      (let ((info (##file-info-aux path)))
        (if (##fixnum? info)
            (##raise-os-exception #f info file-last-change-time path)
            (macro-file-info-last-change-time info))))))

(define-prim (file-attributes path)
  (macro-force-vars (path)
    (macro-check-string path 1 (file-attributes path)
      (let ((info (##file-info-aux path)))
        (if (##fixnum? info)
            (##raise-os-exception #f info file-attributes path)
            (macro-file-info-attributes info))))))

(define-prim (file-creation-time path)
  (macro-force-vars (path)
    (macro-check-string path 1 (file-creation-time path)
      (let ((info (##file-info-aux path)))
        (if (##fixnum? info)
            (##raise-os-exception #f info file-creation-time path)
            (macro-file-info-creation-time info))))))

(define-prim (##file-last-access-and-modification-times-set!
              path
              #!optional
              (a-absrel-timeout (macro-absent-obj))
              (m-absrel-timeout (macro-absent-obj)))

  (define (change a m)
    (let* ((a-time
            (##timeout->time a))
           (m-time
            (if m (##timeout->time m) a-time))
           (resolved-path
            (##path-resolve path))
           (code
            (##os-file-times-set!
             resolved-path
             (macro-time-point a-time)
             (macro-time-point m-time))))
      (if (##fx< code 0)
          (##raise-os-exception #f code file-last-access-and-modification-times-set! path a-absrel-timeout m-absrel-timeout)
          (##void))))

  (macro-check-string path
    1
    (file-last-access-and-modification-times-set! path a-absrel-timeout m-absrel-timeout)
    (if (##eq? a-absrel-timeout (macro-absent-obj))
        (change 0 #f)
        (macro-check-absrel-time
          a-absrel-timeout
          2
          (file-last-access-and-modification-times-set! path a-absrel-timeout m-absrel-timeout)
          (if (##eq? m-absrel-timeout (macro-absent-obj))
              (change a-absrel-timeout #f)
              (macro-check-absrel-time
                m-absrel-timeout
                3
                (file-last-access-and-modification-times-set! path a-absrel-timeout m-absrel-timeout)
                (change a-absrel-timeout m-absrel-timeout)))))))

(define-prim (file-last-access-and-modification-times-set!
              path
              #!optional
              (a-absrel-timeout (macro-absent-obj))
              (m-absrel-timeout (macro-absent-obj)))
  (macro-force-vars (path a-absrel-timeout m-absrel-timeout)
    (##file-last-access-and-modification-times-set!
     path
     a-absrel-timeout
     m-absrel-timeout)))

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


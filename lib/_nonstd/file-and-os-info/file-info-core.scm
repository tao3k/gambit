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

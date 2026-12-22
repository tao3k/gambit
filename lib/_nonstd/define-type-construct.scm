(define-prim (##define-type-construct-constant form-name type . fields)
  (let loop ((lst1 fields)
             (lst2 '()))
    (if (##pair? lst1)
        (let ((field (##car lst1)))
          (if (##constant-expression? field)
              (loop (##cdr lst1)
                    (##cons (##constant-expression-value field)
                            lst2))
              (##ill-formed-special-form form-name fields)))
        `',(##apply ##structure
                    (##cons type (##reverse lst2))))))

(define-prim (##ill-formed-special-form form-name args) ;; TODO: deprecate
  (##raise-expression-parsing-exception
   'ill-formed-special-form
   (##sourcify
    (##cons form-name args)
    (##make-source #f #f))))

(define-prim (##constant-expression? expr)
  (or (##self-eval? expr)
      (and (##pair? expr)
           (##eq? (##car expr) 'quote)
           (let ((rest (##cdr expr)))
             (and (##pair? rest)
                  (##null? (##cdr rest)))))))

(define-prim (##constant-expression-value expr)
  (if (##self-eval? expr)
      expr
      (##cadr expr)))

(define-prim (##symbol-append . symbols)
  (##string->symbol
   (##apply ##string-append
            (##map ##symbol->string symbols))))

(define-runtime-macro (##define-type . args)
  (##define-type-expand 'define-type #f #f args))

(define-runtime-macro (##define-structure . args)
  (##define-type-expand 'define-structure #f #f args))

(define-runtime-macro (##define-record-type name constructor predicate . fields)
  `(##define-type ,name
     constructor: ,constructor
     copier: #f
     predicate: ,predicate
     no-functional-setter:
     ,@fields))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-runtime-macro (##define-type-of-thread . args)
  (##define-type-expand
    'define-type-of-thread
    (macro-type-thread)
    (##list 'quote (macro-type-thread))
    args))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (gc-report-set! report?);;;;;;;;;;;;;;;;;;;;;;
  (##gc-report-set! report?))

(define ##gc-report? #f)

(define-prim (##gc-report-set! report?)
  (##declare (not interrupts-enabled))
  (set! ##gc-report? (if report? #t #f)))

(define-prim (##display-gc-report)
  (if (let* ((settings
              (##set-debug-settings! 0 0))
             (level
              (macro-debug-settings-level settings)))
        (or (##fx>= level 5)
            ##gc-report?))
      (let* ((stats
              (##process-statistics))
             (last-gc-real-time
              (##f64vector-ref stats 14))
             (last-gc-heap-size
              (##f64vector-ref stats 15))
             (last-gc-alloc
              (##f64vector-ref stats 16))
             (last-gc-live
              (##f64vector-ref stats 17))
             (last-gc-movable
              (##f64vector-ref stats 18))
             (last-gc-nonmovable
              (##f64vector-ref stats 19))
             (output-port
              (##repl-output-port)))

        (define (scale x m)
          (##flonum->exact-int (##flround (##fl* x m))))

        (define (show x*1000 unit)

          (define (decimals d)
            (let* ((n (##round (##/ x*1000 (##expt 10 (##fx- 3 d)))))
                   (n-str (##number->string n 10))
                   (n-str-len (##string-length n-str))
                   (str (if (##fx< n-str-len d)
                            (##string-append
                             (##make-string (##fx- d n-str-len) #\0)
                             n-str)
                            n-str))
                   (len (##string-length str))
                   (split (##fx- len d)))
              (##write-string
               (if (##fx= d 0)
                   str
                   (##string-append (##substring str 0 split)
                                    "."
                                    (##substring str split len)))
               output-port)
              (##write-string unit output-port)))

          (cond ((##< x*1000 10000)
                 (decimals 1))
                (else
                 (decimals 0))))

        (define (tim secs)
          (let ((us (scale secs 1.0e9)))
            (if (##< us 1000000)
                (show us "us")
                (let ((ms (scale secs 1.0e6)))
                  (if (##< ms 1000000)
                      (show ms "ms")
                      (let ((s (scale secs 1.0e3)))
                        (show s "s")))))))

        (define (mem bytes suffix)
          (let ((k (scale bytes 9.765625e-1)))
            (if (##< k 1024000)
                (show k "K")
                (let ((m (scale bytes 9.5367431640625e-4)))
                  (if (##< m 1024000)
                      (show m "M")
                      (let ((g (scale bytes 9.313225746154785e-7)))
                        (show g "G"))))))
          (##write-string suffix output-port))

        (##write-string "*** GC: " output-port)
        (tim last-gc-real-time)
        (##write-string ", " output-port)
        (mem last-gc-alloc " alloc, ")
        (mem last-gc-heap-size " heap, ")
        (mem last-gc-live " live (")
        (##write (scale (##fl/ last-gc-live last-gc-heap-size) 100.0) output-port)
        (##write-string "% " output-port)
        (##write (##flonum->exact-int last-gc-movable) output-port)
        (##write-string "+" output-port)
        (##write (##flonum->exact-int last-gc-nonmovable) output-port)
        (##write-string ")" output-port)
        (##newline output-port)
        #t)))

(##add-gc-interrupt-job! ##display-gc-report)

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (##identity x)
  x)

(define-prim (identity x)
  x)

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (##void))

(define-prim (void)
  (##void))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (##absent-object)
  (macro-absent-obj))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (process-times)
  (##process-times))

(define-prim (cpu-time)
  (let ((v (##process-times)))
    (##+ (##f64vector-ref v 0) (##f64vector-ref v 1))))

(define-prim (real-time)
  (let ((v (##process-times)))
    (##f64vector-ref v 2)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define ##gensym-counter -1)

(define-prim (##gensym #!optional (p (macro-absent-obj)))
  (let ((prefix
         (if (##eq? p (macro-absent-obj))
             'g
             p)))
    (macro-check-symbol prefix 1 (gensym p)
      (let ((new-count
             (##fxmodulo
              (##fx+ ##gensym-counter 1)
              1000000)))
        ;; Note: it is unimportant if the increment of ##gensym-counter
        ;; is not atomic; it simply means a possible close repetition
        ;; of the same name
        (set! ##gensym-counter new-count)
        (##string->uninterned-symbol
         (if (##eq? prefix 'g)
             new-count ;; ##symbol->string will create the string
             (##string-append (##symbol->string prefix)
                              (##number->string new-count 10))))))))

(define-prim (gensym #!optional (p (macro-absent-obj)))
  (macro-force-vars (p)
    (##gensym p)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (##will? obj))

(define-prim (will? x)
  (macro-force-vars (x)
    (##will? x)))

(define-prim (##make-will testator action))

(define-prim (make-will testator action)
  (macro-force-vars (action)
    (macro-check-procedure action 2 (make-will testator action)
      (##make-will testator action))))

(define-prim (##will-testator will))

(define-prim (will-testator will)
  (macro-force-vars (will)
    (macro-check-will will 1 (will-testator will)
      (##will-testator will))))

(define-prim (##will-testator-set! will testator))

(define-prim (##will-action will))

(define-prim (##will-action-set! will action))

(define-prim (will-execute! will)
  (macro-force-vars (will)
    (macro-check-will will 1 (will-execute! will)
      (##will-execute! will))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (##box? obj))

(define-prim (box? obj)
  (macro-force-vars (obj)
    (##box? obj)))

(define-prim (##box obj))

(define-prim (box obj)
  (##box obj))

(define-prim (##unbox box))

(define-prim (unbox box)
  (macro-force-vars (box)
    (macro-check-box box 1 (unbox box)
      (##unbox box))))

(define-prim (##set-box! box val))

(define-prim (set-box! box val)
  (macro-force-vars (box)
    (macro-check-box box 1 (set-box! box val)
      (begin
        (##set-box! box val)
        (##void)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(##include "~~lib/gambit/env-vars/env-vars.scm")
(##include "~~lib/gambit/process/process.scm")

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


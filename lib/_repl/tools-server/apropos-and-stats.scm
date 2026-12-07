
;;;----------------------------------------------------------------------------

(define-prim (##apropos
              #!optional
              (substring (macro-absent-obj))
              (port (macro-absent-obj)))
  (let ((ns-tbl
         (##make-table))
        (substring
         (cond ((##eq? substring (macro-absent-obj))
                "")
               ((##symbol? substring)
                (##symbol->string substring))
               (else
                substring)))
        (port
         (if (##eq? port (macro-absent-obj))
             (##repl-output-port)
             port)))

    (define (interesting? str)
      (##string-contains str substring))

    (define (add-interesting-symbol sym)
      (let ((str (##symbol->string sym)))
        (if (interesting? str)
            (let* ((i (##fx+ 1 (##namespace-separator-index str)))
                   (ns (##substring str 0 i))
                   (name (##substring str i (##string-length str))))
              (##table-set! ns-tbl
                            ns
                            (##cons name (##table-ref ns-tbl ns '())))))))

    (define (add-interesting-global-vars)
      (##global-var-table-foldl
       (lambda (dummy global-var)
         (add-interesting-symbol global-var))
       #f))

    (define (display-namespaces ns-alist)
      (##for-each
       (lambda (x)
         (let* ((width (##fx- (##output-port-width port) 1))
                (ns (##car x))
                (names (##cdr x)))
           (if (##string=? ns "")
               (##write-string "empty" port)
               (##write ns port))
           (##write-string " namespace:" port)
           (let loop ((lst names) (sep "") (pos width))
             (if (##pair? lst)
                 (let* ((repr
                         (##object->string (##string->symbol (##car lst))))
                        (len
                         (##string-length repr))
                        (new-pos
                         (##fx+ pos (##fx+ (##string-length sep) 1 len))))
                   (##write-string sep port)
                   (if (##fx< new-pos width)
                       (begin
                         (##write-string " " port)
                         (##write-string repr port)
                         (loop (##cdr lst)
                               ","
                               new-pos))
                       (begin
                         (##newline port)
                         (##write-string "  " port)
                         (##write-string repr port)
                         (loop (##cdr lst)
                               ","
                               (##fx+ 2 len)))))))
           (##newline port)))
       ns-alist))

    (add-interesting-global-vars)

    (let ((empty-ns
           (##table-ref ns-tbl "" '())))
      (##table-set! ns-tbl "") ;; remove empty namespace to put it last
      (let* ((sorted-ns-alist
              (##list-sort!
               (lambda (x y) (##string<? (##car x) (##car y)))
               (##table->list ns-tbl)))
             (ns-alist
              (##map (lambda (x)
                       (##set-cdr! x (##list-sort! ##string<? (##cdr x))))
                     (if (##pair? empty-ns)
                         (##append sorted-ns-alist
                                   (##list (##cons "" empty-ns)))
                         sorted-ns-alist))))
        (display-namespaces ns-alist)))))

(define-prim (apropos
              #!optional
              (substring (macro-absent-obj))
              (port (macro-absent-obj)))

  (define (apro param)
    (if (##eq? port (macro-absent-obj))
        (##apropos param)
        (macro-check-output-port port 2 (apropos substring port)
          (##apropos param port))))

  (macro-force-vars (substring port)
    (if (##eq? substring (macro-absent-obj))
        (##apropos)
        (if (##symbol? substring)
            (apro substring)
            (macro-check-string substring 1 (apropos substring port)
              (apro substring))))))

;;;----------------------------------------------------------------------------

(define-runtime-syntax time
  (lambda (src)
    (##deconstruct-call
     src
     -1
     (lambda (expr . rest)
       (##expand-source-template
        src
        `(##time-thunk (##lambda () ,expr) ',expr ,@rest))))))

(define-prim (##exec-stats thunk)
  (let* ((at-start (##process-statistics))
         (cpu-cycles-at-start (##cpu-cycle-count-start))
         (result (thunk))
         (cpu-cycles-at-end (##cpu-cycle-count-end))
         (at-end (##process-statistics))
         (user-time
          (##fl- (##f64vector-ref at-end 0)
                 (##f64vector-ref at-start 0)))
         (sys-time
          (##fl- (##f64vector-ref at-end 1)
                 (##f64vector-ref at-start 1)))
         (real-time
          (##fl- (##f64vector-ref at-end 2)
                 (##f64vector-ref at-start 2)))
         (gc-user-time
          (##fl- (##f64vector-ref at-end 3)
                 (##f64vector-ref at-start 3)))
         (gc-sys-time
          (##fl- (##f64vector-ref at-end 4)
                 (##f64vector-ref at-start 4)))
         (gc-real-time
          (##fl- (##f64vector-ref at-end 5)
                 (##f64vector-ref at-start 5)))
         (nb-gcs
          (##flonum->exact-int
           (##fl- (##f64vector-ref at-end 6)
                  (##f64vector-ref at-start 6))))
         (minflt
          (##flonum->exact-int
           (##fl- (##f64vector-ref at-end 10)
                  (##f64vector-ref at-start 10))))
         (majflt
          (##flonum->exact-int
           (##fl- (##f64vector-ref at-end 11)
                  (##f64vector-ref at-start 11))))
         (bytes-allocated
          (##flonum->exact-int
           (##fl- (##fl- (##f64vector-ref at-end 7)
                         (##f64vector-ref at-start 7))
                  (##fl+ (if (##interp-procedure? thunk)
                             (##f64vector-ref at-end 8) ;; thunk call frame space
                             (macro-inexact-+0))
                         (##f64vector-ref at-end 9))))) ;; at-end structure space
         (cpu-cycles
          (##fxmax 0 (##fx- cpu-cycles-at-end cpu-cycles-at-start))))

    (##list (##cons 'result          result)
            (##cons 'user-time       user-time)
            (##cons 'sys-time        sys-time)
            (##cons 'real-time       real-time)
            (##cons 'gc-user-time    gc-user-time)
            (##cons 'gc-sys-time     gc-sys-time)
            (##cons 'gc-real-time    gc-real-time)
            (##cons 'nb-gcs          nb-gcs)
            (##cons 'minflt          minflt)
            (##cons 'majflt          majflt)
            (##cons 'bytes-allocated bytes-allocated)
            (##cons 'cpu-cycles      cpu-cycles))))

;;;----------------------------------------------------------------------------

(define ##gambdoc
  (lambda args

    (define prefix "GAMBDOC_")

    (let* ((path
            (##path-expand
             (##string-append "gambdoc"
                              ##os-bat-extension-string-saved)
             (##path-normalize-directory-existing "~~bin")))
           (add-vars ;; pass arguments in shell environment variables
            (##append
             (##shell-var-bindings
              (##shell-args-numbered args)
              prefix)
             (##shell-var-bindings
              (##shell-install-dirs '("doc"))
              ""
              ""))))

      (##tty-mode-reset) ;; reset tty (in case subprocess needs to read tty)

      (let ((exit-status
             (##run-subprocess
              path
              '() ;; no arguments
              #f  ;; don't capture output
              #f  ;; don't redirect stdin
              #f  ;; run in current directory
              add-vars)))

        (if (##fx= exit-status 0)
            (##void)
            (##raise-error-exception
             "failed to display the document"
             args))))))

(define (##gambdoc-set! x)
  (set! ##gambdoc x))

(define-prim (##escape-link str)
  (##apply ##string-append
           (##map (lambda (c)
                    (cond ((##char=? c #\space) "_")
                          ((##char=? c #\#) "%E2%99%AF")
                          ((##char=? c #\%) "%25")
                          ((##char=? c #\*) "%2A")
                          ((##char=? c #\+) "%2B")
                          ((##char=? c #\<) "%3C")
                          ((##char=? c #\>) "%3E")
                          (else             (##string c))))
                  (##string->list str))))

(define-prim (##show-help prefix subject)
  (##gambdoc "help"
             subject
             (##help-browser)
             (##escape-link (##string-append prefix subject))))

(define ##help-browser
  (##make-parameter
   ""
   (lambda (val)
     (macro-check-string val 1 (##help-browser val)
       val))))

(define help-browser
  ##help-browser)

(define-prim (##show-definition-of subject)
  (let ((s
         (cond ((##procedure? subject)
                (##object->string (##procedure-name subject)))
               (else
                (##object->string subject)))))
    (##show-help "Definition of " s)))

(define-prim (##default-help subject)
  (##show-definition-of subject))

(define ##help-hook ##default-help)

(define-prim (##help-hook-set! x)
  (set! ##help-hook x))

(define-prim (##help subject)
  (##help-hook subject))

(define-prim (help #!optional (subject (macro-absent-obj)))
  (macro-force-vars (subject)
    (##help (if (##eq? subject (macro-absent-obj)) help subject))))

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

(define-prim (##time-thunk
              thunk
              expr
              #!optional (port (macro-absent-obj)))
  (macro-force-vars (port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (##repl-output-port)
               port)))
      (macro-check-output-port p 3 (##time-thunk thunk expr p)
        (let* ((stats (##exec-stats thunk))
               (result (##cdar stats))
               (stats (##cdr stats))
               (user-time (##cdar stats))
               (stats (##cdr stats))
               (sys-time (##cdar stats))
               (stats (##cdr stats))
               (real-time (##cdar stats))
               (stats (##cdr stats))
               (gc-user-time (##cdar stats))
               (stats (##cdr stats))
               (gc-sys-time (##cdar stats))
               (stats (##cdr stats))
               (gc-real-time (##cdar stats))
               (stats (##cdr stats))
               (nb-gcs (##cdar stats))
               (stats (##cdr stats))
               (minflt (##cdar stats))
               (stats (##cdr stats))
               (majflt (##cdar stats))
               (stats (##cdr stats))
               (bytes-allocated (##cdar stats))
               (stats (##cdr stats))
               (cpu-cycles (##cdar stats)))

          (define (secs x)
            (let* ((precision 1000000)
                   (scaled
                    (##inexact->exact (##round (##* x precision))))
                   (int-part
                    (##number->string
                     (##quotient scaled precision)))
                   (decimal-part
                    (##number->string
                     (##+ precision (##modulo scaled precision)))))
              (##string-set! decimal-part 0 #\.)
              (##string-append int-part decimal-part)))

          (define (print-stats port)

            (define (pluralize n msg)
              (##write-string "    " port)
              (if (##= n 0)
                  (##write-string "no" port)
                  (##write n port))
              (##write-string msg port)
              (if (##not (##= n 1))
                  (##write-string "s" port)))

            (##write (##list 'time expr) port)
            (##newline port)

            (##write-string "    " port)
            (##write-string (secs real-time) port)
            (##write-string " secs real time" port)
            (##newline port)

            (##write-string "    " port)
            (##write-string (secs (##+ user-time sys-time)) port)
            (##write-string " secs cpu time (" port)
            (##write-string (secs user-time) port)
            (##write-string " user, " port)
            (##write-string (secs sys-time) port)
            (##write-string " system)" port)
            (##newline port)

            (pluralize nb-gcs " collection")
            (if (##not (##= nb-gcs 0))
                (begin
                  (##write-string " accounting for " port)
                  (##write-string (secs gc-real-time) port)
                  (##write-string " secs real time (" port)
                  (##write-string (secs gc-user-time) port)
                  (##write-string " user, " port)
                  (##write-string (secs gc-sys-time) port)
                  (##write-string " system)" port)))
            (##newline port)

            (pluralize bytes-allocated " byte")
            (##write-string " allocated" port)
            (##newline port)

            (pluralize minflt " minor fault")
            (##newline port)

            (pluralize majflt " major fault")
            (##newline port)

            (if (##> cpu-cycles 0)
                (begin
                  (pluralize cpu-cycles " cpu cycle")
                  (##newline port))))

          (print-stats p)

          result)))))

;;;----------------------------------------------------------------------------

;; REPL server.

(define (##startup-repl-server)
  (##start-repl-server (##repl-server-addr)))

(define (##start-repl-server repl-server-addr)
  (if repl-server-addr
      (let ((tgroup ##tcp-service-tgroup))
        (##tcp-service-register!
         (##list local-port-number: 44555
                 local-address: repl-server-addr
                 output-buffering: #f)
         (lambda ()
           (let ((repl-channel
                  (##make-repl-channel-ports
                   (##current-input-port)
                   (##current-output-port)
                   (##current-output-port))))
             (macro-thread-repl-channel-set!
              (macro-current-thread)
              repl-channel))
           (##repl-debug-main))
         tgroup
         tgroup))))

;;;----------------------------------------------------------------------------

;; enable processing of heartbeat interrupts, user interrupts, GC
;; interrupts, etc.

(##enable-interrupts!)

(##startup-parallelism!)

(##startup-repl-server)

;;;============================================================================

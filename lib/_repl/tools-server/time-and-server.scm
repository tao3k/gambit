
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

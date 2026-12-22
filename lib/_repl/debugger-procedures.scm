(define-prim (##for-each-interp-procedure prim args fn procs)
  (let loop ((lst1 procs) (lst2 '()) (arg-num 1))
    (if (##pair? lst1)
        (let ((proc (##car lst1)))
          (if (##procedure? proc)
              (if (##interp-procedure? proc)
                  (loop (##cdr lst1)
                        (##cons proc lst2)
                        (##fx+ arg-num 1))
                  (let ((id (##object->global-var->identifier proc)))
                    (if id ;; procedure is bound to a global variable
                        (begin
                          (##repl
                           (lambda (first port)
                             (##write-string
                              "*** WARNING -- Rebinding global variable \""
                              port)
                             (##write id port)
                             (##write-string
                              "\" to an interpreted procedure\n"
                              port)
                             #t))
                          (let ((new-proc
                                 (##make-interp-procedure proc)))
                            (##global-var-set! (##make-global-var id) new-proc)
                            (loop (##cdr lst1)
                                  (##cons new-proc lst2)
                                  (##fx+ arg-num 1))))
                        (##fail-check-interpreted-procedure arg-num '() prim args))))
              (##fail-check-interpreted-procedure arg-num '() prim args)))
        (begin
          (##for-each fn (##reverse lst2))
          (##void)))))

(define-fail-check-type interpreted-procedure 'interpreted-procedure)

(define-prim ##interp-procedure-wrapper
  (macro-make-cprc ;; this is never actually called to evaluate code
   (letrec ((proc
             (lambda args

               (define (execute)
                 (let (($code $code)
                       (rte (macro-make-rte rte proc args)))
;;;*********                   (break-if-stepping-level>= 0)
                   (##apply (^ 1) args)))

               (let ((entry-hook (^ 0)))
                 (if entry-hook
                     (entry-hook
                      proc
                      args
                      (lambda () (execute)))
                     (execute))))))
     proc)))

(define-prim (##make-interp-procedure proc)
  (let* ((cte
          (##make-top-cte))
         (src
          #f)
         (stepper
          (##current-stepper))
         ($code
          (macro-make-code ##interp-procedure-wrapper cte src stepper ()
            #f
            proc))
         (rte
          #f))
    (##interp-procedure-wrapper $code rte)))

;;;============================================================================

;;; Read eval print loop channels.

(implement-type-repl-channel)

(define-prim (##thread-repl-channel-get! thread)
  (or (macro-thread-repl-channel thread)
      (let ((repl-channel (##thread-make-repl-channel thread)))
        (macro-thread-repl-channel-set! thread repl-channel)
        (macro-thread-repl-channel thread))))

(define (##default-thread-make-repl-channel thread)
  (let ((addr (##repl-client-addr)))
    (if (##not addr)
        ##stdio/console-repl-channel
        (let loop ((attempt 1) (max-wait 0.25))

          (define (attempt-failed code)
            (if (##fx< attempt 25) ;; max wait about 100 seconds
                (begin
                  (##thread-sleep! max-wait)
                  (loop (##fx+ attempt 1) (##fl* max-wait 1.2)))
                (##exit-with-err-code code)))

          (##open-tcp-client
           #f
           (lambda (port)
             (if (##fixnum? port)
                 (begin
                   (attempt-failed port))
                 (begin
                   (##output-port-timeout-set! port max-wait)
                   (let ((x (##tcp-client-socket-info
                             port
                             tcp-client-peer-socket-info
                             #f)))
                     (if (##fixnum? x)
                         (attempt-failed x)
                         (begin
                           (##output-port-timeout-set!
                            port
                            (macro-inexact-+inf))
                           (##make-repl-channel-ports
                            port
                            port
                            port)))))))
           open-tcp-client
           (##list port-number: 44556
                   address: addr
                   output-buffering: #f))))))

(define ##thread-make-repl-channel ##default-thread-make-repl-channel)

(define-prim (##thread-make-repl-channel-set! x)
  (set! ##thread-make-repl-channel x))

(define ##stdio/console-repl-channel
  (let* ((settings
          (##set-debug-settings! 0 0))
         (x
          (##fxwraplogical-shift-right
           (##fxand
            settings
            (macro-debug-settings-repl-mask))
           (macro-debug-settings-repl-shift))))
    (cond ((or (##fx= x (macro-debug-settings-repl-stdio))
               (##fx= x (macro-debug-settings-repl-stdio-and-err)))
           (##make-repl-channel-ports
            ##stdin-port
            ##stdout-port
            (if (##fx= x (macro-debug-settings-repl-stdio-and-err))
                ##stderr-port
                ##stdout-port)))
          (else
           (##make-repl-channel-ports
            ##console-port
            ##console-port
            ##console-port)))))

(define-prim (##repl-input-port)
  (let* ((ct (macro-current-thread))
         (channel (##thread-repl-channel-get! ct)))
    (macro-repl-channel-input-port channel)))

(define-prim (repl-input-port)
  (##repl-input-port))

(define-prim (##repl-output-port)
  (let* ((ct (macro-current-thread))
         (channel (##thread-repl-channel-get! ct)))
    (macro-repl-channel-output-port channel)))

(define-prim (repl-output-port)
  (##repl-output-port))

(define-prim (##repl-error-port)
  (let* ((ct (macro-current-thread))
         (channel (##thread-repl-channel-get! ct)))
    (macro-repl-channel-error-port channel)))

(define-prim (repl-error-port)
  (##repl-error-port))

(define-prim (##repl-channel-acquire-ownership!)
  (let* ((ct (macro-current-thread))
         (channel (##thread-repl-channel-get! ct)))
    (macro-mutex-lock! (macro-repl-channel-owner-mutex channel) #f ct)
    (if (##not (##eq? (macro-repl-channel-last-owner channel) ct))
        (begin
          (macro-repl-channel-last-owner-set! channel ct)
          (##repl-channel-display-monoline-message
           (lambda (output-port)
             (##write-string "------------- REPL is now in " output-port)
             (##write ct output-port)
             (##write-string " -------------" output-port)))
          #t)
        #f)))

(define-prim (##repl-channel-release-ownership!)
  (let ((channel (##thread-repl-channel-get! (macro-current-thread))))
    (macro-mutex-unlock! (macro-repl-channel-owner-mutex channel))))

(define-prim (##repl-channel-have-ownership?)
  (let* ((ct (macro-current-thread))
         (channel (macro-thread-repl-channel ct)))
    (and channel
         (##eq? (##mutex-state (macro-repl-channel-owner-mutex channel)) ct))))

(define-prim (##repl-channel-input-port)
  (let ((channel (##thread-repl-channel-get! (macro-current-thread))))
    (macro-repl-channel-input-port channel)))

(define-prim (##repl-channel-output-port)
  (let ((channel (##thread-repl-channel-get! (macro-current-thread))))
    (macro-repl-channel-output-port channel)))

(define-prim (##repl-channel-read-command level depth)
  (let ((channel (##thread-repl-channel-get! (macro-current-thread))))
    ((macro-repl-channel-read-command channel) channel level depth)))

(define-prim (##repl-channel-write-results results)
  (let ((channel (##thread-repl-channel-get! (macro-current-thread))))
    ((macro-repl-channel-write-results channel) channel results)))

(define-prim (##repl-channel-display-monoline-message
              writer
              #!optional
              (err? #f))
  (let ((channel (##thread-repl-channel-get! (macro-current-thread))))
    ((macro-repl-channel-display-monoline-message channel)
     channel
     writer
     err?)))

(define-prim (##repl-channel-display-multiline-message
              writer
              #!optional
              (err? #f))
  (let ((channel (##thread-repl-channel-get! (macro-current-thread))))
    ((macro-repl-channel-display-multiline-message channel)
     channel
     writer
     err?)))

(define-prim (##repl-channel-display-continuation cont depth)
  (let ((channel (##thread-repl-channel-get! (macro-current-thread))))
    ((macro-repl-channel-display-continuation channel) channel cont depth)))

(define-prim (##repl-channel-pinpoint-continuation cont)
  (let ((channel (##thread-repl-channel-get! (macro-current-thread))))
    ((macro-repl-channel-pinpoint-continuation channel) channel cont)))

(define-prim (##repl-channel-really-exit?)
  (let ((channel (##thread-repl-channel-get! (macro-current-thread))))
    ((macro-repl-channel-really-exit? channel) channel)))

(define-prim (##repl-channel-newline)
  (let ((channel (##thread-repl-channel-get! (macro-current-thread))))
    ((macro-repl-channel-newline channel) channel)))

(define-prim (##repl-channel-ask prompt echo?)
  (let ((channel (##thread-repl-channel-get! (macro-current-thread))))
    ((macro-repl-channel-ask channel) channel prompt echo?)))

(define-prim (##repl-channel-confirm prompt)
  (let ((channel (##thread-repl-channel-get! (macro-current-thread))))
    ((macro-repl-channel-confirm channel) channel prompt)))

(##define-macro (macro-repl-result-history-max-max-length)
  10)

(##define-macro (macro-repl-result-history-default-max-length)
  3)

(define-prim (##make-empty-repl-result-history)
  (##vector (macro-repl-result-history-default-max-length)))

(##define-macro (macro-repl-result-history-length result-history)
  `(##fx- (##vector-length ,result-history) 1))

(##define-macro (macro-repl-result-history-max-length result-history)
  `(##vector-ref ,result-history 0))

(##define-macro (macro-repl-result-history-ref result-history i)
  `(##vector-ref ,result-history (##fx+ ,i 1)))

(define-prim (##repl-channel-result-history-add channel result)
  (let loop ()
    (let* ((result-history (macro-repl-channel-result-history channel))
           (len (macro-repl-result-history-length result-history))
           (max-len (macro-repl-result-history-max-length result-history))
           (new-len (##fxmin (##fx+ len 1) max-len)))
      (if (##fx< 0 new-len)
          (let ((v (##make-vector (##fx+ new-len 1) max-len)))
            (##subvector-move! result-history 1 new-len v 2)
            (##vector-set! v 1 result)
            (let ()
              (##declare (not interrupts-enabled))
              (if (##not (##eq? (macro-repl-channel-result-history channel)
                                result-history))
                  (loop) ;; some other thread changed it before us... try again
                  (begin
                    (macro-repl-channel-result-history-set! channel v)
                    (##void)))))
          (##void)))))

(define-prim (##repl-channel-result-history-max-length-set! channel max-len)
  (let loop ()
    (let* ((result-history (macro-repl-channel-result-history channel))
           (len (macro-repl-result-history-length result-history))
           (new-len (##fxmin len max-len))
           (v (##make-vector (##fx+ new-len 1) max-len)))
      (##subvector-move! result-history 1 (##fx+ new-len 1) v 1)
      (let ()
        (##declare (not interrupts-enabled))
        (if (##not (##eq? (macro-repl-channel-result-history channel)
                          result-history))
            (loop) ;; some other thread changed it before us... try again
            (begin
              (macro-repl-channel-result-history-set! channel v)
              (##void)))))))

(define-prim (##repl-result-history-ref index)
  (let* ((channel (##thread-repl-channel-get! (macro-current-thread)))
         (result-history (macro-repl-channel-result-history channel)))
    (macro-check-fixnum-range
      index
      1
      0
      (macro-repl-result-history-length result-history)
      (repl-result-history-ref index)
      (macro-repl-result-history-ref result-history index))))

(define-prim (repl-result-history-ref index)
  (##repl-result-history-ref index))

(define-prim (##repl-result-history-max-length-set! max-len)
  (let* ((channel (##thread-repl-channel-get! (macro-current-thread)))
         (result-history (macro-repl-channel-result-history channel)))
    (macro-check-fixnum-range-incl
      max-len
      1
      0
      (macro-repl-result-history-max-max-length)
      (repl-result-history-max-length-set! max-len)
      (##repl-channel-result-history-max-length-set! channel max-len))))

(define-prim (repl-result-history-max-length-set! max-len)
  (##repl-result-history-max-length-set! max-len))

(implement-type-repl-channel-ports)

(define-prim (##exit-with-exception-on-exception thunk)
  ;; TODO: improve so that exit happens only for output on port
  (##with-exception-handler ##exit-with-exception thunk))

(define-prim (##make-repl-channel-ports input-port output-port error-port)
  (macro-make-repl-channel-ports

   (##make-mutex 'channel-arbiter)
   (macro-current-thread)
   input-port
   output-port
   error-port
   (##make-empty-repl-result-history)

   ##repl-channel-ports-read-command
   ##repl-channel-ports-write-results
   ##repl-channel-ports-display-monoline-message
   ##repl-channel-ports-display-multiline-message
   ##repl-channel-ports-display-continuation
   ##repl-channel-ports-pinpoint-continuation
   ##repl-channel-ports-really-exit?
   ##repl-channel-ports-newline
   ##repl-channel-ports-ask
   ##repl-channel-ports-confirm

   (let ((history-initialized? #f))
     (lambda (channel)

       (if (##not history-initialized?)
           (let ((input-port (macro-repl-channel-input-port channel)))

             (define (in-homedir filename)
               (let ((homedir (##path-expand "~")))
                 (##string-append homedir filename)))

             (set! history-initialized? #t)

             (if (##tty? input-port)
                 (let ((path-or-settings
                        (##list path:
                                (in-homedir ".gambit_history")
                                char-encoding:
                                'UTF-8)))

                   (##open-file-generic
                    (macro-direction-in)
                    #f
                    (lambda (port resolved-path)
                      (if (##port? port)
                          (let ((history (##read-line port #f #f (##greatest-fixnum))))
                            (##close-port port)
                            (##tty-history-set! input-port history))))
                    open-input-file
                    (##cons eol-encoding: (##cons 'cr-lf path-or-settings)))

                   (##add-exit-job!
                    (lambda ()
                      (##open-file-generic
                       (macro-direction-out)
                       #f
                       (lambda (port resolved-path)
                         (if (##port? port)
                             (let ((history (##tty-history input-port)))
                               (##display history port)
                               (##close-port port))))
                       open-output-file
                       path-or-settings)))))))

       (let ((input-port (macro-repl-channel-input-port channel)))

         (define (flush-input only-whitespace? input-port)
           (let ((c (##peek-char input-port)))
             (if (##eqv? c #\newline)
                 (##read-char input-port)
                 (if (and (##char? c)
                          (or (##not only-whitespace?)
                              (##char<=? c #\space)))
                     (begin
                       (##read-char input-port)
                       (flush-input only-whitespace? input-port))))))

         (##with-exception-catcher
          (lambda (exc)
            (flush-input #f input-port)
            (##raise exc))
          (lambda ()
            (let ((result (##read-expr-from-port input-port)))
              (let ((output-port (macro-repl-channel-output-port channel)))
                (##output-port-column-set! output-port 1))
              (if (##not (##eof-object? result))
                  (flush-input #t input-port))
              result))))))))

(define-prim (##repl-channel-ports-read-command channel level depth)

  (define prompt "> ")

  (let ((output-port (macro-repl-channel-output-port channel)))
    (##exit-with-exception-on-exception
     (lambda ()
       (if (##fx< 0 depth)
           (begin
             (##write-string "[" output-port)
             (##write depth output-port)
             (##write-string "]" output-port)))
       (if (##fx< 0 level)
           (##write level output-port))
       (##write-string prompt output-port)
       (##force-output output-port))))

  ((macro-repl-channel-ports-read-expr channel) channel))

(define-prim (##repl-channel-ports-write-results channel results)
  (let ((output-port (macro-repl-channel-output-port channel)))
    (##for-each
     (lambda (obj)
       (if (##not (##eq? obj (##void)))
           (begin
             (##repl-channel-result-history-add channel obj)
             (##exit-with-exception-on-exception
              (lambda ()
                (##pretty-print obj output-port (##greatest-fixnum) #f))))))
     results)))

(define-prim (##repl-channel-ports-display-monoline-message
              channel
              writer
              #!optional
              (err? #f))
  (let ((port
         (if err?
             (macro-repl-channel-error-port channel)
             (macro-repl-channel-output-port channel))))
    (##exit-with-exception-on-exception
     (lambda ()
       (writer port)
       (##newline port)))))

(define-prim (##repl-channel-ports-display-multiline-message
              channel
              writer
              #!optional
              (err? #f))
  (let ((port
         (if err?
             (macro-repl-channel-error-port channel)
             (macro-repl-channel-output-port channel))))
    (##exit-with-exception-on-exception
     (lambda ()
       (writer port)))))

(define-prim (##repl-channel-ports-display-continuation channel cont depth)
  (let ((detail-level (##repl-backtrace-detail-level)))
    (if (##fx>= detail-level 1)
        (##repl-channel-display-multiline-message
         (lambda (port)
           (##cmd-e cont port detail-level))))))

(define-prim (##repl-channel-ports-pinpoint-continuation channel cont)
  #f)

(define-prim (##repl-channel-ports-really-exit? channel)
  (let ((input-port (macro-repl-channel-input-port channel))
        (output-port (macro-repl-channel-output-port channel)))
    (##exit-with-exception-on-exception
     (lambda ()
       (##write-string "*** EOF again to exit" output-port)
       (##newline output-port)
       (##force-output output-port)))
    (##not (##char? (##peek-char input-port)))))

(define-prim (##repl-channel-ports-newline channel)
  (let ((output-port (macro-repl-channel-output-port channel)))
    (##exit-with-exception-on-exception
     (lambda ()
       (##newline output-port)))))

(define-prim (##repl-channel-ports-ask channel prompt echo?)
  (let ((input-port (macro-repl-channel-input-port channel))
        (output-port (macro-repl-channel-output-port channel)))
    (##exit-with-exception-on-exception
     (lambda ()
       (##write-string prompt output-port)
       (##force-output output-port)))
    (##repl-channel-discard-buffered-input channel)
    (let ((answer (##read-line input-port)))
      (##output-port-column-set! output-port 1)
      answer)))

(define-prim (##repl-channel-ports-confirm channel prompt)
  (##repl-channel-ports-ask channel prompt #t))

(define-prim (##repl-channel-discard-buffered-input channel)
  (let ((input-port (macro-repl-channel-input-port channel)))
    (##input-port-timeout-set! input-port (macro-inexact-+0))
    (let loop ()
      (if (##char? (##read-char input-port))
          (loop)
          (##input-port-timeout-set! input-port (macro-inexact-+inf))))))


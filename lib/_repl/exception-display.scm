;;;----------------------------------------------------------------------------

(define-prim (##repl-exception-handler-hook exc other-handler)
  (##declare (not interrupts-enabled))
  (let ((settings (##set-debug-settings! 0 0)))
    (if (and (##not (##eq? (macro-current-thread) (macro-primordial-thread)))
             (##fx= (macro-debug-settings-uncaught-primordial)
                    (macro-debug-settings-uncaught settings)))
        (other-handler exc)
        (##repl
         (lambda (first port)
           (let ((quit? (##fx= (macro-debug-settings-error settings)
                               (macro-debug-settings-error-quit)))
                 (level (macro-debug-settings-level settings)))
             (if (or (##not quit?)
                     (##fx>= level 1))
                 (##display-exception-in-context exc first port))
             (and quit?
                  (##exit-with-exception exc))))
         exc
         #f
         #t))))

(define-prim (##default-user-interrupt-handler)
  (let* ((settings (##set-debug-settings! 0 0))
         (settings-user-intr (macro-debug-settings-user-intr settings))
         (quit? (##fx= settings-user-intr
                       (macro-debug-settings-user-intr-quit))))
    (if (and quit? (##fx= (macro-debug-settings-level settings) 0))
        (##exit-abruptly)
        ;; ignore interrupts when the thread has acquired
        ;; ownership of it's repl channel
        (if (##not (##repl-channel-have-ownership?))
            (##user-interrupt-current-thread! quit?)))))

(define default-user-interrupt-handler ##default-user-interrupt-handler)

(define-prim (##user-interrupt-current-thread! quit?)
  (##with-no-result-expected
   (lambda ()
     (##repl
      (lambda (first port)
        (##display-situation
         "INTERRUPTED"
         (##continuation-creator first)
         (##continuation-locat first)
         #t
         port)
        (##newline port)
        (if quit?
            (##exit-abruptly)
            #f))))))

(##primordial-exception-handler-hook-set! ##repl-exception-handler-hook)

(if (##fx= (macro-debug-settings-error (##set-debug-settings! 0 0))
           (macro-debug-settings-error-single-step))
    (##step-on)) ;; turn on stepping on current stepper

(let* ((settings (##set-debug-settings! 0 0))
       (settings-user-intr (macro-debug-settings-user-intr settings)))
  (if (##not (##fx= settings-user-intr
                    (macro-debug-settings-user-intr-defer)))
      (##current-user-interrupt-handler ##default-user-interrupt-handler)))

(define-prim (##exception->kind exc)
  (cond (#f;;;;;;;;;;;;;;
         "INTERRUPT")
        (else
         "ERROR")))

(define-prim (##exception->procedure exc cont)
  (cond ((macro-expression-parsing-exception? exc)
         #f)
        ((macro-datum-parsing-exception? exc)
         #f)
        ((and (macro-nonprocedure-operator-exception? exc)
              (macro-nonprocedure-operator-exception-code exc))
         (##extract-container
          (macro-nonprocedure-operator-exception-code exc)
          (macro-nonprocedure-operator-exception-rte exc)))
        (else
         (##continuation-creator cont))))

(define-prim (##exception->locat exc cont)

  (define (source-loc source)
    (##source-locat source))

  (define (code-loc code)
    (##code-locat code))

  (cond ((macro-expression-parsing-exception? exc)
         (source-loc (macro-expression-parsing-exception-source exc)))
        ((macro-datum-parsing-exception? exc)
         (let ((re (macro-datum-parsing-exception-readenv exc)))
           (##readenv->locat re)))
        ((and (macro-nonprocedure-operator-exception? exc)
              (macro-nonprocedure-operator-exception-code exc))
         =>
         code-loc)
        ((and (macro-wrong-number-of-values-exception? exc)
              (macro-wrong-number-of-values-exception-code exc))
         =>
         code-loc)
        (else
         (##continuation-locat cont))))

(define-prim (##display-situation kind proc locat pinpoint? port)
  (##write-string "***" port)
  (if kind
      (begin
        (##write-string " " port)
        (##write-string kind port)))
  (if (or proc locat)
      (##write-string " IN " port))
  (if proc
      (##write (##procedure-friendly-name proc) port))
  (and locat
       (begin
         (if proc
             (##write-string ", " port))
         (##display-locat locat pinpoint? port))))

(define-prim (##display-exception-in-context
              exc
              cont
              #!optional
              (port (##current-output-port))
              (detail-level (##repl-backtrace-detail-level))
              (highlight-source-level (##repl-highlight-source-level))
              (depth 0)
              (max-head ##backtrace-default-max-head)
              (max-tail ##backtrace-default-max-tail)
              (line-numbers? ##highlight-source-default-line-numbers?)
              (context-inner ##highlight-source-default-context-inner)
              (context-outer ##highlight-source-default-context-outer))

  ;; detail-level indicates the level of detail of the context:
  ;;  0 - don't generate a backtrace (display the source code if allowed
  ;;      otherwise display file name and line/column in first line of message)
  ;; >0 - see detail-level comment in ##display-continuation-backtrace

  (let* ((locat
          (##exception->locat exc cont))
         (pinpointed-locat?
          (##pinpoint-locat locat)) ;; try to pinpoint locat with IDE
         (need-display-locat?
          (or (##fx<= detail-level 0)
              (##fx= highlight-source-level 1)
              (##not (##equal? locat (##continuation-locat cont)))))
         (source-port
          (and need-display-locat?
               (##fx>= highlight-source-level 1)
               (##not pinpointed-locat?)
               (##highlight-source-setup locat))))

    (##display-situation
     (##exception->kind exc)
     (##exception->procedure exc cont)
     (if #t ;; force location information
         locat
         (and need-display-locat?
              (##not source-port)
              (##fx<= detail-level 0)
              locat))
     (##not pinpointed-locat?)
     port)

    (##write-string " -- " port)

    (##display-exception exc port)

    (if source-port ;; highlight source?
        (##highlight-source
         locat
         source-port
         line-numbers?
         context-inner
         context-outer
         port))

    (if (##fx> detail-level 0) ;; generate a backtrace?
        (##display-continuation-backtrace
         cont
         port
         detail-level
         highlight-source-level
         depth
         max-head
         max-tail
         line-numbers?
         context-inner
         context-outer))

    (##void)))

(define-prim (##display-message-with-locat
              gen-message
              locat
              #!optional
              (kind #f)
              (proc #f)
              (port (##current-output-port))
              (highlight-source-level (##repl-highlight-source-level))
              (line-numbers? ##highlight-source-default-line-numbers?)
              (context-inner ##highlight-source-default-context-inner)
              (context-outer ##highlight-source-default-context-outer))
  (let* ((pinpointed-locat?
          (##pinpoint-locat locat)) ;; try to pinpoint locat with IDE
         (source-port
          (and (##fx>= highlight-source-level 1)
               (##not pinpointed-locat?)
               (##highlight-source-setup locat))))

    (##display-situation
     kind
     proc
     (and (##not source-port) locat)
     (##not pinpointed-locat?)
     port)

    (if (or kind proc (and (##not source-port) locat))
        (##write-string " -- " port)
        (##write-string " " port))

    (gen-message port)

    (if source-port ;; highlight source?
        (##highlight-source
         locat
         source-port
         line-numbers?
         context-inner
         context-outer
         port))

    (##void)))

(define-prim (display-exception-in-context
              exc
              cont
              #!optional
              (port (macro-absent-obj)))
  (macro-force-vars (exc cont port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-output-port)
               port)))
      (macro-check-continuation cont 2 (display-exception-in-context exc cont port)
        (macro-check-character-output-port p 3 (display-exception-in-context exc cont p)
          (##display-exception-in-context exc cont p))))))

(define-prim (##default-display-exception exc port)

  (define max-displayed-args 15)

  (define (display-call)
    (let* ((proc-and-args
            (##exception-procedure-and-arguments exc))
           (proc
            (and proc-and-args (##car proc-and-args))))
      (if proc
          (display-call* proc (##cdr proc-and-args)))))

  (define (display-call* proc args)
    (display-form (##make-friendly-call-form
                   proc
                   args
                   max-displayed-args
                   ##inverse-eval
                   #t)))

  (define (display-form annotated-form)
    (let* ((width
            (##output-port-width port))
           (form
            (##map ##cdr annotated-form))
           (str
            (##object->string form width port)))
      (if (##fx< (##string-length str) width)
          (begin
            (##write-string str port)
            (##newline port))
          (let ((w (##fx- width 2)))

            (define (end s)
              (if (##not (##fx< (##string-length s) w)) (##newline port))
              (##write-string ")" port)
              (##newline port))

            (let loop ((i 0) (lst annotated-form))
              (##write-string (if (##fx= i 0) "(" " ") port)
              (let* ((val-expr
                      (##car lst))
                     (val
                      (##car val-expr))
                     (expr
                      (##cdr val-expr))
                     (s
                      (##value->string val expr w port)))
                (##write-string s port)
                (let ((rest (##cdr lst)))
                  (cond ((##pair? rest)
                         (##newline port)
                         (loop (##fx+ i 1) rest))
                        ((##null? rest)
                         (end s))
                        (else
                         (let ((s2 (##object->string rest w port)))
                           (##newline port)
                           (##write-string " ." port)
                           (##newline port)
                           (##write-string " " port)
                           (##write-string s2 port)
                           (end s2)))))))))))

  (define-prim (write-items items)
    (let loop ((lst items))
      (if (##pair? lst)
          (begin
            (##write-string " " port)
            (##write (##car lst) port)
            (loop (##cdr lst))))))

  (define-prim (display-arg-id arg-id)
    (let ((arg-num (if (##pair? arg-id) (##car arg-id) arg-id)))
      (if (##fx< 0 arg-num)
          (begin
            (##write-string "(Argument " port)
            (##write arg-num port)
            (if (##pair? arg-id)
                (begin
                  (##write-string ", " port)
                  (##write (##cdr arg-id) port)))
            (##write-string ") " port))
          (begin
            (##write-string "(Return value) " port)))))

  (define-prim (display-known-exception exc)

    (define (err-code->string code)
      (let ((x (##os-err-code->string code)))
        (if (##string? x)
            x
            "Error code could not be converted to a string")))

    (cond ((macro-abandoned-mutex-exception? exc)
           (##write-string "MUTEX was abandoned" port)
           (##newline port))

          ((macro-sfun-conversion-exception? exc)
           (##display
            (or (macro-sfun-conversion-exception-message exc)
                (err-code->string
                 (macro-sfun-conversion-exception-code exc)))
            port)
           (##newline port)
           (display-call))

          ((macro-cfun-conversion-exception? exc)
           (##display
            (or (macro-cfun-conversion-exception-message exc)
                (err-code->string
                 (macro-cfun-conversion-exception-code exc)))
            port)
           (##newline port)
           (display-call))

          ((macro-datum-parsing-exception? exc)
           (let ((x
                  (##assq (macro-datum-parsing-exception-kind exc)
                          ##datum-parsing-exception-names)))
             (##write-string
              (if x (##cdr x) "Unknown datum parsing exception")
              port))
           (write-items (macro-datum-parsing-exception-parameters exc))
           (##newline port))

          ((macro-deadlock-exception? exc)
           (##write-string "Deadlock detected" port)
           (##newline port))

          ((macro-divide-by-zero-exception? exc)
           (##write-string "Divide by zero" port)
           (##newline port)
           (display-call))

          ((macro-fixnum-overflow-exception? exc)
           (##write-string "FIXNUM overflow" port)
           (##newline port)
           (display-call))

          ((macro-error-exception? exc)
           (##display (macro-error-exception-message exc) port)
           (let* ((width
                   (##output-port-width port))
                  (sep
                   " ")
                  (params
                   (##map (lambda (p)
                            (let ((s (##object->truncated-string p width port)))
                              (if (##fx= (##string-length s) width)
                                  (begin
                                    (set! sep "\n")
                                    (##string->limited-string
                                     s
                                     (##fx- width 1)))
                                  s)))
                          (macro-error-exception-parameters exc))))
             (##for-each
              (lambda (param)
                (##write-string sep port)
                (##write-string param port))
              params)
             (##newline port)))

          ((macro-invalid-hash-number-exception? exc)
           (##write-string "Invalid hash number" port)
           (##newline port)
           (display-call))

          ((macro-unbound-key-exception? exc)
           (##write-string "Unbound key" port)
           (##newline port)
           (display-call))

          ((macro-unbound-serial-number-exception? exc)
           (##write-string "Unbound serial number" port)
           (##newline port)
           (display-call))

          ((macro-unbound-os-environment-variable-exception? exc)
           (##write-string "Unbound OS environment variable" port)
           (##newline port)
           (display-call))

          ((macro-unterminated-process-exception? exc)
           (##write-string "Process not terminated" port)
           (##newline port)
           (display-call))

          ((macro-nonempty-input-port-character-buffer-exception? exc)
           (##write-string "Input port character buffer is not empty" port)
           (##newline port)
           (display-call))

          ((macro-expression-parsing-exception? exc)
           (let* ((kind
                   (macro-expression-parsing-exception-kind exc))
                  (name
                   (if (##string? kind)
                       kind
                       (let ((x
                              (##assq kind
                                      ##expression-parsing-exception-names)))
                         (if x
                             (##cdr x)
                             "Unknown expression parsing exception")))))
             (##write-string name port)
             (write-items (macro-expression-parsing-exception-parameters exc))
             (##newline port)
             (if (##eq? kind 'ill-formed-special-form)
                 (display-form
                  (let* ((src (macro-expression-parsing-exception-source exc))
                         (code (##desourcify src)))
                    (if (##pair? code)
                        (let* ((head
                                (##car code))
                               (friendly-head
                                (if (##symbol? head)
                                    (let* ((name (##symbol->string head))
                                           (len (##string-length name)))
                                      (if (and (##fx< 2 len)
                                               (##char=? #\#
                                                         (##string-ref name 0))
                                               (##char=? #\#
                                                         (##string-ref name 1)))
                                          (##string->symbol
                                           (##substring name 2 len))
                                          head))
                                    head)))
                          (##make-friendly-form (##cons friendly-head
                                                        friendly-head)
                                                (##cdr code)
                                                max-displayed-args
                                                ##identity
                                                #t))
                        code))))))

          ((macro-heap-overflow-exception? exc)
           (##write-string "Heap overflow" port)
           (##newline port))

          ((macro-length-mismatch-exception? exc)
           (display-arg-id (macro-length-mismatch-exception-arg-id exc))
           (##write-string "Length does not match other arguments" port)
           (##newline port)
           (display-call))

          ((macro-join-timeout-exception? exc)
           (##write-string "'thread-join!' timed out" port)
           (##newline port)
           (display-call))

          ((macro-mailbox-receive-timeout-exception? exc)
           (##write-string "mailbox receive timed out" port)
           (##newline port)
           (display-call))

          ((macro-rpc-remote-error-exception? exc)
           (##write-string "RPC failed; remote error message follows" port)
           (##newline port)
           (display-call)
           (##write-string (macro-rpc-remote-error-exception-message exc) port))

          ((macro-keyword-expected-exception? exc)
           (##write-string
            "Keyword argument expected"
            port)
           (##newline port)
           (display-call))

          ((macro-multiple-c-return-exception? exc)
           (##write-string
            "Attempt to return to a C function that has already returned"
            port)
           (##newline port))

          ((macro-wrong-processor-c-return-exception? exc)
           (##write-string
            "Attempt to return to a C function that was called on another processor"
            port)
           (##newline port))

          ((macro-noncontinuable-exception? exc)
           (##write-string "Computation cannot be continued" port)
           (##newline port))

          ((macro-nonprocedure-operator-exception? exc)
           (##write-string
            "Operator is not a PROCEDURE"
            port)
           (##newline port)
           (display-call))

          ((macro-number-of-arguments-limit-exception? exc)
           (##write-string
            "Number of arguments exceeds implementation limit"
            port)
           (##newline port)
           (display-call))

          ((macro-os-exception? exc)
           (let ((message (macro-os-exception-message exc))
                 (code (macro-os-exception-code exc)))
             (##write-string
              (or message
                  (if code (err-code->string code) "Unknown OS exception"))
              port))
           (##newline port)
           (display-call))

          ((macro-no-such-file-or-directory-exception? exc)
           (##write-string "No such file or directory" port)
           (##newline port)
           (display-call))

          ((macro-file-exists-exception? exc)
           (##write-string "File exists" port)
           (##newline port)
           (display-call))

          ((macro-permission-denied-exception? exc)
           (##write-string "Permission denied" port)
           (##newline port)
           (display-call))

          ((macro-module-not-found-exception? exc)
           (##write-string "Module not found" port)
           (##newline port)
           (display-call))

          ((macro-range-exception? exc)
           (display-arg-id (macro-range-exception-arg-id exc))
           (##write-string "Out of range" port)
           (##newline port)
           (display-call))

          ((macro-scheduler-exception? exc)
           (##write-string "Scheduler reported the exception: " port)
           (##write (macro-scheduler-exception-reason exc) port)
           (##newline port))

          ((macro-stack-overflow-exception? exc)
           (##write-string "Stack overflow" port)
           (##newline port))

          ((macro-initialized-thread-exception? exc)
           (##write-string "Thread is initialized" port)
           (##newline port)
           (display-call))

          ((macro-uninitialized-thread-exception? exc)
           (##write-string "Thread is not initialized" port)
           (##newline port)
           (display-call))

          ((macro-inactive-thread-exception? exc)
           (##write-string "Thread is not active" port)
           (##newline port)
           (display-call))

          ((macro-started-thread-exception? exc)
           (##write-string "Thread is started" port)
           (##newline port)
           (display-call))

          ((macro-terminated-thread-exception? exc)
           (##write-string "Thread is terminated" port)
           (##newline port)
           (display-call))

          ((macro-type-exception? exc)
           (display-arg-id (macro-type-exception-arg-id exc))
           (let ((type-id
                  (macro-type-exception-type-id exc)))
             (if (##type? type-id)
                 (begin
                   (##write-string "Instance of " port)
                   (##write type-id port))
                 (let ((x
                        (##assq type-id
                                ##type-exception-names)))
                   (##write-string (if x (##cdr x) "Unknown type") port))))
           (##write-string " expected" port)
           (##newline port)
           (display-call))

          ((macro-unbound-global-exception? exc)
           (##write-string "Unbound variable: " port)
           (##write (macro-unbound-global-exception-variable exc) port)
           (##newline port))

          ((macro-uncaught-exception? exc)
           (##write-string "Uncaught exception: " port)
           (##write (macro-uncaught-exception-reason exc) port)
           (##newline port)
           (display-call))

          ((macro-unknown-keyword-argument-exception? exc)
           (##write-string
            "Unknown keyword argument passed to procedure"
            port)
           (##newline port)
           (display-call))

          ((macro-wrong-number-of-arguments-exception? exc)
           (##write-string
            "Wrong number of arguments passed to procedure"
            port)
           (##newline port)
           (display-call))

          ((macro-wrong-number-of-values-exception? exc)
           (##write-string
            "Wrong number of values being bound"
            port)
           (##newline port)
           (display-call))

          ((macro-invalid-utf8-encoding-exception? exc)
           (##write-string "Invalid UTF-8 encoding" port)
           (##newline port)
           (display-call))

          ((macro-not-in-compilation-context-exception? exc)
           (##write-string
            "Not in compilation context"
            port)
           (##newline port)
           (display-call))

          (else
           (##write-string "This object was raised: " port)
           (##write exc port)
           (##newline port))))

  (if (##structure? exc)
      (let* ((type (##structure-type exc))
             (id (##type-id type))
             (handler
              (##table-ref (##structure-display-exception-handler-table-get)
                           id
                           #f)))
        (if handler
            (begin
              (handler exc port)
              (display-call))
            (display-known-exception exc)))
      (display-known-exception exc)))

(define-prim (##value->string val expr max-length max-unescaped-char)
  (if ##values-with-sn?
      (##object->string-with-sn
       expr
       max-length
       max-unescaped-char
       3 ;; at least "..."
       val)
      (##object->string
       expr
       max-length
       max-unescaped-char)))

(define-prim (##exception-procedure-and-arguments exc)

  (define (known-exception-procedure-and-arguments exc)
    (cond ((macro-sfun-conversion-exception? exc)
           (##cons
            (macro-sfun-conversion-exception-procedure exc)
            (macro-sfun-conversion-exception-arguments exc)))

          ((macro-cfun-conversion-exception? exc)
           (##cons
            (macro-cfun-conversion-exception-procedure exc)
            (macro-cfun-conversion-exception-arguments exc)))

          ((macro-divide-by-zero-exception? exc)
           (##cons
            (macro-divide-by-zero-exception-procedure exc)
            (macro-divide-by-zero-exception-arguments exc)))

          ((macro-fixnum-overflow-exception? exc)
           (##cons
            (macro-fixnum-overflow-exception-procedure exc)
            (macro-fixnum-overflow-exception-arguments exc)))

          ((macro-invalid-hash-number-exception? exc)
           (##cons
            (macro-invalid-hash-number-exception-procedure exc)
            (macro-invalid-hash-number-exception-arguments exc)))

          ((macro-unbound-key-exception? exc)
           (##cons
            (macro-unbound-key-exception-procedure exc)
            (macro-unbound-key-exception-arguments exc)))

          ((macro-unbound-serial-number-exception? exc)
           (##cons
            (macro-unbound-serial-number-exception-procedure exc)
            (macro-unbound-serial-number-exception-arguments exc)))

          ((macro-unbound-os-environment-variable-exception? exc)
           (##cons
            (macro-unbound-os-environment-variable-exception-procedure exc)
            (macro-unbound-os-environment-variable-exception-arguments exc)))

          ((macro-unterminated-process-exception? exc)
           (##cons
            (macro-unterminated-process-exception-procedure exc)
            (macro-unterminated-process-exception-arguments exc)))

          ((macro-nonempty-input-port-character-buffer-exception? exc)
           (##cons
            (macro-nonempty-input-port-character-buffer-exception-procedure exc)
            (macro-nonempty-input-port-character-buffer-exception-arguments exc)))

          ((macro-length-mismatch-exception? exc)
           (##cons
            (macro-length-mismatch-exception-procedure exc)
            (macro-length-mismatch-exception-arguments exc)))

          ((macro-join-timeout-exception? exc)
           (##cons
            (macro-join-timeout-exception-procedure exc)
            (macro-join-timeout-exception-arguments exc)))

          ((macro-mailbox-receive-timeout-exception? exc)
           (##cons
            (macro-mailbox-receive-timeout-exception-procedure exc)
            (macro-mailbox-receive-timeout-exception-arguments exc)))

          ((macro-rpc-remote-error-exception? exc)
           (##cons
            (macro-rpc-remote-error-exception-procedure exc)
            (macro-rpc-remote-error-exception-arguments exc)))

          ((macro-keyword-expected-exception? exc)
           (##cons
            (macro-keyword-expected-exception-procedure exc)
            (macro-keyword-expected-exception-arguments exc)))

          ((macro-nonprocedure-operator-exception? exc)
           (##cons
            (macro-nonprocedure-operator-exception-operator exc)
            (macro-nonprocedure-operator-exception-arguments exc)))

          ((macro-number-of-arguments-limit-exception? exc)
           (##cons
            (macro-number-of-arguments-limit-exception-procedure exc)
            (macro-number-of-arguments-limit-exception-arguments exc)))

          ((macro-os-exception? exc)
           (##cons
            (macro-os-exception-procedure exc)
            (macro-os-exception-arguments exc)))

          ((macro-no-such-file-or-directory-exception? exc)
           (##cons
            (macro-no-such-file-or-directory-exception-procedure exc)
            (macro-no-such-file-or-directory-exception-arguments exc)))

          ((macro-file-exists-exception? exc)
           (##cons
            (macro-file-exists-exception-procedure exc)
            (macro-file-exists-exception-arguments exc)))

          ((macro-permission-denied-exception? exc)
           (##cons
            (macro-permission-denied-exception-procedure exc)
            (macro-permission-denied-exception-arguments exc)))

          ((macro-module-not-found-exception? exc)
           (##cons
            (macro-module-not-found-exception-procedure exc)
            (macro-module-not-found-exception-arguments exc)))

          ((macro-range-exception? exc)
           (##cons
            (macro-range-exception-procedure exc)
            (macro-range-exception-arguments exc)))

          ((macro-initialized-thread-exception? exc)
           (##cons
            (macro-initialized-thread-exception-procedure exc)
            (macro-initialized-thread-exception-arguments exc)))

          ((macro-uninitialized-thread-exception? exc)
           (##cons
            (macro-uninitialized-thread-exception-procedure exc)
            (macro-uninitialized-thread-exception-arguments exc)))

          ((macro-inactive-thread-exception? exc)
           (##cons
            (macro-inactive-thread-exception-procedure exc)
            (macro-inactive-thread-exception-arguments exc)))

          ((macro-started-thread-exception? exc)
           (##cons
            (macro-started-thread-exception-procedure exc)
            (macro-started-thread-exception-arguments exc)))

          ((macro-terminated-thread-exception? exc)
           (##cons
            (macro-terminated-thread-exception-procedure exc)
            (macro-terminated-thread-exception-arguments exc)))

          ((macro-type-exception? exc)
           (##cons
            (macro-type-exception-procedure exc)
            (macro-type-exception-arguments exc)))

          ((macro-uncaught-exception? exc)
           (##cons
            (macro-uncaught-exception-procedure exc)
            (macro-uncaught-exception-arguments exc)))

          ((macro-unknown-keyword-argument-exception? exc)
           (##cons
            (macro-unknown-keyword-argument-exception-procedure exc)
            (macro-unknown-keyword-argument-exception-arguments exc)))

          ((macro-wrong-number-of-arguments-exception? exc)
           (##cons
            (macro-wrong-number-of-arguments-exception-procedure exc)
            (macro-wrong-number-of-arguments-exception-arguments exc)))

          ((macro-not-in-compilation-context-exception? exc)
           (##cons
            (macro-not-in-compilation-context-exception-procedure exc)
            (macro-not-in-compilation-context-exception-arguments exc)))

          (else
           #f)))

  (if (##structure? exc)
      (let* ((type (##structure-type exc))
             (id (##type-id type))
             (handler
              (##table-ref (##structure-display-exception-handler-table-get)
                           id
                           #f)))
        (if handler
            (handler exc #f)
            (known-exception-procedure-and-arguments exc)))
      (known-exception-procedure-and-arguments exc)))


(define (##for-each-rte-binding cte rte proc)
  (let loop1 ((c cte)
              (r rte))
    (cond ((##cte-top? c))
          ((##cte-frame? c)
           (let loop2 ((vars (##cte-frame-vars c))
                       (vals (##cdr (##vector->list r))))
             (if (##pair? vars)
                 (let ((var (##car vars)))
                   (if (##not (##hidden-local-var? var))
                       (let ((val-or-box (##car vals)))
                         (proc var val-or-box c)))
                   (loop2 (##cdr vars)
                          (##cdr vals)))
                 (loop1 (##cte-parent-cte c)
                        (macro-rte-up r)))))
          (else
           (loop1 (##cte-parent-cte c)
                  r)))))

(define (##display-vars lst cte indent port)
  (let loop ((lst lst))
    (if (##pair? lst)
        (let* ((loc (##car lst))
               (var (##car loc))
               (val (##cdr loc)))
          (##display-var-val var val cte indent port)
          (loop (##cdr lst))))))

(define (##display-locals lst cte indent port)
  (and lst
       (##display-vars lst cte indent port)))

(define (##display-parameters lst cte indent port)
  (let loop ((lst lst))
    (if (##pair? lst)
        (let* ((param-val (##car lst))
               (param (##car param-val))
               (val (##cdr param-val)))
          (if (##not (##hidden-parameter? param))
              (let ((x (##inverse-eval-in-env param cte)))
                (##display-var-val-aux (##list x) val #t cte indent port)))
          (loop (##cdr lst))))))

(define-prim (##display-continuation-environment cont port indent)
  (if (##interp-continuation? cont)
      (let (($code (##interp-continuation-code cont))
            (rte (##interp-continuation-rte cont)))
        (##display-rte (macro-code-cte $code) rte indent port))
      (##display-locals (##continuation-locals cont)
                        ##interaction-cte
                        indent
                        port))
  (##void))

(define-prim (display-continuation-environment
              cont
              #!optional
              (port (macro-absent-obj))
              (indent (macro-absent-obj)))
  (macro-force-vars (cont port indent)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-output-port)
               port))
          (i
           (if (##eq? indent (macro-absent-obj))
               0
               indent)))
      (macro-check-continuation cont 1 (display-continuation-environment cont port indent)
        (macro-check-character-output-port p 2 (display-continuation-environment cont p indent)
          (macro-check-fixnum i 3 (display-continuation-environment cont p i)
            (##display-continuation-environment cont p i)))))))

(define-prim (##display-continuation-dynamic-environment cont port indent)
  (##display-parameters
   (##dynamic-env->list (macro-continuation-denv cont))
   (if (##interp-continuation? cont)
       (let (($code (##interp-continuation-code cont)))
         (macro-code-cte $code))
       ##interaction-cte)
   indent
   port)
  (##void))

(define-prim (display-continuation-dynamic-environment
              cont
              #!optional
              (port (macro-absent-obj))
              (indent (macro-absent-obj)))
  (macro-force-vars (cont port indent)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-output-port)
               port))
          (i
           (if (##eq? indent (macro-absent-obj))
               0
               indent)))
      (macro-check-continuation cont 1 (display-continuation-dynamic-environment cont port indent)
        (macro-check-character-output-port p 2 (display-continuation-dynamic-environment cont p indent)
          (macro-check-fixnum i 3 (display-continuation-dynamic-environment cont p i)
            (##display-continuation-dynamic-environment cont p i)))))))

(define-prim (##display-continuation-env cont port indent detail-level)
  (if (##fx>= detail-level 2)
      (let ((c (##continuation-first-frame cont #f)))
        (if c
            (##display-continuation-environment c port indent))
        (if (##fx>= detail-level 3)
            (##display-continuation-dynamic-environment cont port indent)))))

(define-prim (##cmd-e proc-or-cont port detail-level)
  (and proc-or-cont
       (let ((cont (##cont-like->continuation proc-or-cont)))
         (if cont
             (##display-continuation-env cont port 0 detail-level)
             (if (##interp-procedure? proc-or-cont)
                 (##display-procedure-environment proc-or-cont port 0)
                 (begin
                   (##write-string "Can't display environment of " port)
                   (##write proc-or-cont port)
                   (##newline port)))))))

(define-prim (##cont-like->continuation obj)
  (cond ((##continuation? obj)
         obj)
        ((##closure? obj)
         (and (##eq? (##subprocedure-parent (##closure-code obj))
                     ##call-with-current-continuation)
              (##closure-ref obj 1)))
        (else
         #f)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (##display-procedure-environment proc port indent)
  (cond ((##interp-procedure? proc)
         (let* (($code (##interp-procedure-code proc))
                (rte (##interp-procedure-rte proc)))
           (##display-rte (macro-code-cte $code) rte indent port)))
        ((##closure? proc)
         (error "Can't access compiled procedure's environment")));;;;;;;;;;;
  (##void))

(define-prim (display-procedure-environment
              proc
              #!optional
              (port (macro-absent-obj))
              (indent (macro-absent-obj)))
  (macro-force-vars (proc port indent)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-output-port)
               port))
          (i
           (if (##eq? indent (macro-absent-obj))
               0
               indent)))
      (macro-check-procedure proc 1 (display-procedure-environment proc port indent)
        (macro-check-character-output-port p 2 (display-procedure-environment proc p indent)
          (macro-check-fixnum i 3 (display-procedure-environment proc p i)
            (##display-procedure-environment proc p i)))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (##cmd-i cont port)
  (and cont
       (let ((creator (##continuation-creator cont)))
         (if creator
             (let ((decomp-creator (##decompile creator)))
               (##write creator port)
               (if (##eq? creator decomp-creator)
                   (##newline port)
                   (begin
                     (##write-string " =" port)
                     (##newline port)
                     (##pretty-print decomp-creator port))))
             (begin
               (##write-string "(interaction)" port)
               (##newline port))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define-prim (##cmd-st thread-or-tgroup port)
  (if (macro-thread? thread-or-tgroup)
      (##display-thread-state thread-or-tgroup port)
      (##display-thread-group-state thread-or-tgroup port))
  (##void))

(define-prim (##display-thread-state thread port)
  (let ((now (##current-time-point)))
    (##display-thread-state-relative thread port now)))

(define-prim (##display-thread-state-relative thread port time-point)

  (define (tab col)
    (let* ((current (##output-port-column port))
           (n (##fx- col current)))
      (##display-spaces (##fxmax n 1) port)))

  (define (write-timeout to)
    (##write-string " " port)
    (let* ((expiry (##fl- (macro-time-point to) time-point))
           (e (##fl/ (##flround (##fl* 10.0 expiry)) 10.0)))
      (##write (if (##integer? e) (##inexact->exact e) e) port))
    (##write-string "s" port))

  (let ((port-width (##output-port-width port)))

    (define min-thread-width 13) ;; minimal thread column width
                                 ;; actual width adds 1/8 the remaining
                                 ;; width of the output port

    (let ((extra
           (##fxmax
            0
            (##fxquotient
             (##fx- port-width min-thread-width)
             8))))
      (##write thread port)
      (tab (##fx+ min-thread-width extra))
      (let ((ts (##thread-state thread)))
        (cond ((macro-thread-state-uninitialized? ts)
               (##write-string "UNINITIALIZED" port))
              ((macro-thread-state-initialized? ts)
               (##write-string "INITIALIZED" port))
              ((macro-thread-state-normally-terminated? ts)
               (##write-string "NORMALLY TERMINATED" port))
              ((macro-thread-state-abnormally-terminated? ts)
               (##write-string "ABNORMALLY TERMINATED" port))
              ((macro-thread-state-running? ts)
               (##write-string "RUNNING P" port)
               (##write (macro-processor-id
                         (macro-thread-state-running-processor ts))
                        port))
              ((macro-thread-state-waiting? ts)
               (let ((wf (macro-thread-state-waiting-for ts))
                     (to (macro-thread-state-waiting-timeout ts)))
                 (cond (wf
                        (if (macro-processor? wf)
                            (begin
                              (##write-string "WAITING P" port)
                              (##write (macro-processor-id wf) port))
                            (begin
                              (##write-string "WAITING " port)
                              (##write wf port)))
                        (if to
                            (write-timeout to)))
                       (to
                        (##write-string "SLEEPING" port)
                        (write-timeout to)))))
              (else
               (##write ts port))))
      (##newline port))))

(define-prim (##display-thread-group-state tgroup port)
  (let* ((threads (##tgroup->thread-vector tgroup))
         (now (##current-time-point)))
    (let loop ((i 0))
      (if (##fx< i (##vector-length threads))
          (let ((thread (##vector-ref threads i)))
            (##display-thread-state-relative thread port now)
            (loop (##fx+ i 1)))
          i))))

(define-prim (##top timeout tgroup port)

  (define interval 1.0)

  (define (up n)
    (if (##tty? port)
        (begin
          (##write-string "\033[" port)
          (##write n port)
          (##write-string "A\033[J" port))))

  (let* ((start-time-point (##current-time-point))
         (end-time-point (macro-time-point (##timeout->time timeout))))
    (let loop ((last start-time-point))
      (##write-string "*** THREAD LIST:\n" port)
      (let* ((n (##fx+ 1 (##display-thread-group-state tgroup port)))
             (next (##fl+ last interval))
             (now (##current-time-point)))
        (if (##fl< now end-time-point)
            (begin
              (##thread-sleep! (##fl- next now))
              (up n)
              (loop next))
            (##void))))))

(define-prim (top
              #!optional
              (absrel-timeout (macro-absent-obj))
              (tgroup (macro-absent-obj))
              (port (macro-absent-obj)))
  (macro-force-vars (absrel-timeout tgroup port)
    (let ((to
           (if (##eq? absrel-timeout (macro-absent-obj))
               10 ;; default is to return after 10 seconds
               absrel-timeout))
          (tg
           (if (##eq? tgroup (macro-absent-obj))
               (macro-thread-tgroup (macro-current-thread))
               tgroup))
          (p
           (if (##eq? port (macro-absent-obj))
               (##repl-output-port)
               port)))
      (if (##not (macro-absrel-time-or-false? to))
          (##fail-check-absrel-time-or-false
           1
           top
           absrel-timeout
           tgroup
           port)
          (macro-check-tgroup tg 2 (top absrel-timeout tgroup port)
            (macro-check-character-output-port p 3 (top absrel-timeout tgroup port)
              (##top to tg p)))))))

;;;----------------------------------------------------------------------------

;;; Tracing and single stepping.

(define-prim (##interp-procedure-entry-hook proc)
  (let (($code (##interp-procedure-code proc)))
    (macro-code-ref $code (##fx- (macro-code-length $code) 2))))

(define-prim (##interp-procedure-entry-hook-set! proc hook)
  (let (($code (##interp-procedure-code proc)))
    (macro-code-set! $code (##fx- (macro-code-length $code) 2) hook)))

(define-prim (##interp-procedure-default-entry-hook proc)
  (let ((hook (##interp-procedure-entry-hook proc)))
    (if (and hook
             (##closure? hook)
             (##eq? (##subprocedure-parent (##closure-code hook))
                    ##make-default-entry-hook))
        hook
        #f)))

(define-prim (##make-default-entry-hook)
  (let ((settings (##vector #f #f)))
    (lambda (proc args execute)
      (let ((stepping? (##vector-ref settings 0))
            (trace? (##vector-ref settings 1))
            (stepper (macro-code-stepper (##interp-procedure-code proc))))
        (if trace?
            (##trace-generate
             (##make-friendly-call-form
              proc
              (##argument-list-remove-absent! args '())
              (##greatest-fixnum)
              ##inverse-eval
              #f)
             execute
             (and stepping? 's)
             stepper)
            (begin
              (if stepping?
                  (##step-on stepper)) ;; turn on stepping
              (execute)))))))

(define-prim (##make-friendly-call-form proc args max-args transform-arg annotate?)
  (##make-friendly-form (let ((x (##procedure-friendly-name proc)))
                          (if annotate? (##cons proc x) x))
                        args
                        max-args
                        transform-arg
                        annotate?))

(define-prim (##make-friendly-form head args max-args transform-arg annotate?)

  (define (ann expr val)
    (if annotate? (##cons expr val) val))

  (define (process-args i lst)
    (if (##pair? lst)
        (if (##fx> i max-args)
            (##cons (ann '... '...) (##cdr (##last-pair lst)))
            (let* ((obj (##car lst))
                   (val (transform-arg obj)))
              (##cons (ann obj val)
                      (process-args (##fx+ i 1) (##cdr lst)))))
        lst))

  (##cons head
          (process-args 1 args)))

(define ##trace-depth (##make-parameter 0))

(define-prim (##trace-generate form execute s-or-l stepper)

  (define max-depth 10)

  (define (bars width output-port)
    (let loop ((i 0))
      (if (##fx< i width)
          (begin
            (##write-string
             (if (##fx= (##fxremainder i 2) 0) "|" " ")
             output-port)
            (loop (##fx+ i 1))))))

  (define (bars-width depth)
    (let ((d (if (##fx< max-depth depth) max-depth depth)))
      (if (##fx< 0 d) (##fx- (##fx* d 2) 1) 0)))

  (define (indent depth output-port)
    (let ((w (bars-width depth)))
      (if (##fx< max-depth depth)
          (let ((depth-str (##number->string depth 10)))
            (bars (##fx- w (##fx+ (##string-length depth-str) 2))
                  output-port)
            (##write-string "[" output-port)
            (##write-string depth-str output-port)
            (##write-string "]" output-port))
          (bars w output-port))))

  (define (output-to-repl proc)
    (##repl proc))

  (define (output-to-repl-with-indent depth prompt obj)
    (let* ((repl-port
            (##repl-output-port))
           (width
            (##fx+ (bars-width depth) 1 (##string-length prompt)))
           (obj-str
            (##object->string
             obj
             (##fx- (##output-port-width repl-port) width)
             repl-port)))
      (output-to-repl
       (lambda (first port)
         (indent depth port)
         (##write-string prompt port)
         (##write-string obj-str port)
         (##newline port)
         #t))))

  (##step-off stepper)

  (##continuation-capture
   (lambda (cont)
     (let* ((parent
             (##continuation-parent cont))
            (increase-depth?
             (and (##not (##eq? ##nontail-call-for-leap parent))
                  (##not (##eq? ##nontail-call-for-step parent))))
            (current-depth
             (##trace-depth))
            (depth
             (if increase-depth?
                 (##fx+ current-depth 1)
                 current-depth)))

       (output-to-repl-with-indent depth " > " form) ;; show form

       (cond ((##eq? ##nontail-call-for-leap parent)
              (if (##eq? s-or-l 's)
                  ;; turn on stepping before tail call (execute)
                  (##step-on stepper))
              (execute))
             ((##eq? ##nontail-call-for-step parent)
              (if (##eq? s-or-l 'l)
                  (##nontail-call-for-leap execute stepper)
                  (begin
                    (if (##eq? s-or-l 's)
                        ;; turn on stepping before tail call (execute)
                        (##step-on stepper))
                    (execute))))
             (else
              (let ((results
                     (##parameterize1
                      ##trace-depth
                      depth
                      (if (##eq? s-or-l 'l)
                          (lambda ()
                            (##nontail-call-for-leap execute stepper))
                          (lambda ()
                            (if (##eq? s-or-l 's)
                                ;; turn on stepping before nontail call (execute)
                                (##step-on stepper))
                            (##nontail-call-for-step execute))))))

                (let ((saved-stepper
                       (##vector-copy (##current-stepper))))
                  (##step-off stepper)
                  (##call-with-values
                    (lambda ()
                      results)
                    (lambda results
                      (##for-each
                       (lambda (obj)
                         (output-to-repl-with-indent depth " " obj)) ;; show result
                       results)))
                  (##step-restore saved-stepper)
                  results))))))))

(define-prim (##nontail-call-for-leap execute stepper)
  (##declare (not interrupts-enabled))
  (##step-on stepper (execute))) ;; turn on stepping at end of a leap

(define-prim (##nontail-call-for-step execute)
  (##declare (not interrupts-enabled))
  (##first-argument (execute)))

(define ##trace-break-mutex (##make-mutex 'trace-break))

(define ##trace-list '())

(define-prim (##trace proc)

  (define (setup hook)
    (let ((settings (##closure-ref hook 1)))
      (##vector-set! settings 1 #t)
      (if (##not (##memq proc ##trace-list))
          (set! ##trace-list (##cons proc ##trace-list)))))

  (##with-mutex
   ##trace-break-mutex
   (lambda ()
     (let ((hook (##interp-procedure-default-entry-hook proc)))
       (if hook
           (setup hook)
           (let ((new-hook (##make-default-entry-hook)))
             (##interp-procedure-entry-hook-set! proc new-hook)
             (setup new-hook)))))))

(define-prim (##untrace proc)
  (##with-mutex
   ##trace-break-mutex
   (lambda ()
     (let ((hook (##interp-procedure-default-entry-hook proc)))
       (if hook
           (let ((settings (##closure-ref hook 1)))
             (##vector-set! settings 1 #f)
             (if (##not (##vector-ref settings 0))
                 (##interp-procedure-entry-hook-set! proc #f))))
       (set! ##trace-list (##remq proc ##trace-list))))))

(define-prim (trace . args)
  (if (##pair? args)
      (##for-each-interp-procedure
       trace
       args
       ##trace
       args)
      ##trace-list))

(define-prim (untrace . args)
  (##for-each-interp-procedure
   untrace
   args
   ##untrace
   (if (##pair? args) args ##trace-list)))

(define ##break-list '())

(define-prim (##break proc)

  (define (setup hook)
    (let ((settings (##closure-ref hook 1)))
      (##vector-set! settings 0 #t)
      (if (##not (##memq proc ##break-list))
          (set! ##break-list (##cons proc ##break-list)))))

  (##with-mutex
   ##trace-break-mutex
   (lambda ()
     (let ((hook (##interp-procedure-default-entry-hook proc)))
       (if hook
           (setup hook)
           (let ((new-hook (##make-default-entry-hook)))
             (##interp-procedure-entry-hook-set! proc new-hook)
             (setup new-hook)))))))

(define-prim (##unbreak proc)
  (##with-mutex
   ##trace-break-mutex
   (lambda ()
     (let ((hook (##interp-procedure-default-entry-hook proc)))
       (if hook
           (let ((settings (##closure-ref hook 1)))
             (##vector-set! settings 0 #f)
             (if (##not (##vector-ref settings 1))
                 (##interp-procedure-entry-hook-set! proc #f))))
       (set! ##break-list (##remq proc ##break-list))))))

(define-prim (break . args)
  (if (##pair? args)
      (##for-each-interp-procedure
       break
       args
       ##break
       args)
      ##break-list))

(define-prim (unbreak . args)
  (##for-each-interp-procedure
   unbreak
   args
   ##unbreak
   (if (##pair? args) args ##break-list)))

(define-prim (##step-on
              #!optional
              (stepper (##current-stepper))
              (result (##void)))
  (##declare (not interrupts-enabled))
  (let ((handlers (##vector-ref stepper 0)))
    (let loop ((i (##vector-length handlers)))
      (if (##not (##fx< i 1))
          (let ((i-1 (##fx- i 1)))
            (##vector-set! stepper i (##vector-ref handlers i-1))
            (loop i-1))))
    result))

(define-prim (##step-off
              #!optional
              (stepper (##current-stepper)))
  (##declare (not interrupts-enabled))
  (let* ((handlers (##vector-ref stepper 0))
         (len (##vector-length handlers)))
    (let loop ((i len))
      (if (##not (##fx< i 1))
          (let ((i-1 (##fx- i 1)))
            (##vector-set! stepper i #f)
            (loop i-1))))
    (##void)))

(define-prim (##step-restore
              saved-stepper
              #!optional
              (stepper (##current-stepper)))
  (##declare (not interrupts-enabled))
  (let* ((handlers (##vector-ref stepper 0))
         (len (##vector-length handlers)))
    (let loop ((i len))
      (if (##not (##fx< i 1))
          (let ((i-1 (##fx- i 1)))
            (##vector-set! stepper
                           i
                           (and (##vector-ref saved-stepper i)
                                (##vector-ref handlers i-1)))
            (loop i-1))))
    (##void)))

(define-prim (step)
  (##step-on)) ;; turn on stepping on current stepper

(define-prim (##step-level-set!
              n
              #!optional
              (stepper (##current-stepper)))
  (##declare (not interrupts-enabled))
  (let* ((handlers (##vector-ref stepper 0))
         (len (##vector-length handlers))
         (step-handlers (##vector-ref stepper (##fx+ len 1))))
    (let loop ((i len))
      (if (##not (##fx< i 1))
          (let ((i-1 (##fx- i 1)))
            (##vector-set! handlers
                           i-1
                           (if (##fx< i-1 n)
                               (##vector-ref step-handlers i-1)
                               #f))
            (loop i-1))))
    (##void)))

(define-prim (step-level-set! n)
  (macro-force-vars (n)
    (macro-check-fixnum-range-incl n 1 0 7 (step-level-set! n)
      (##step-level-set! n))))

(define ##default-step-handlers
  (macro-make-step-handlers ##step-handler))

(##current-stepper (macro-make-stepper ##default-step-handlers))

(define ##repl-backtrace-detail-level
  (##make-parameter
   (##fxwraplogical-shift-right
    (##fxand
     (##set-debug-settings! 0 0)
     (macro-debug-settings-backtrace-detail-level-mask))
    (macro-debug-settings-backtrace-detail-level-shift))
   (lambda (val)
     (macro-check-fixnum val 1 (##repl-backtrace-detail-level val)
       val))))

(define repl-backtrace-detail-level
  ##repl-backtrace-detail-level)

(define ##repl-highlight-source-level
  (##make-parameter
   (##fxwraplogical-shift-right
    (##fxand
     (##set-debug-settings! 0 0)
     (macro-debug-settings-highlight-source-level-mask))
    (macro-debug-settings-highlight-source-level-shift))
   (lambda (val)
     (macro-check-fixnum val 1 (##repl-highlight-source-level val)
       val))))

(define repl-highlight-source-level
  ##repl-highlight-source-level)

(define-prim (##step-handler leapable? $code rte execute-body . other)
  (##declare (not interrupts-enabled) (environment-map))
  (##step-off (macro-code-stepper $code)) ;; turn off stepping
  (##step-handler-continue
   (##step-handler-get-command $code rte)
   leapable?
   $code
   rte
   execute-body
   other))

(define-prim (##step-handler-continuation? cont)
  (##eq? (##continuation-parent cont) ##step-handler))

(define-prim (##with-no-result-expected-continuation? cont)
  (##eq? (##continuation-parent cont) ##with-no-result-expected))

(define-prim (##with-no-result-expected-toplevel-continuation? cont)
  (##eq? (##continuation-parent cont) ##with-no-result-expected-toplevel))

(define-prim (##step-handler-get-command $code rte)
  (##repl-debug
   (lambda (first port)
     (##display-situation
      "STOPPED"
      (##extract-container $code rte)
      (##code-locat $code)
      #t
      port)
     (##newline port)
     #f)))

(define-prim (##step-handler-continue
              cmd
              leapable?
              $code
              rte
              execute-body
              other)

  ;; cmd is one of the symbols "c", "s" or "l" or a one element vector

  (define (execute)
    (##apply execute-body (##cons $code (##cons rte other))))

  (cond ((##eq? cmd 'c)
         (execute))
        ((or (##eq? cmd 'l) (##eq? cmd 's))
         (##trace-generate (##decomp $code)
                           execute
                           (if (and (##eq? cmd 'l) leapable?) 'l 's)
                           (macro-code-stepper $code)))
        (else
         (##vector-ref cmd 0))))


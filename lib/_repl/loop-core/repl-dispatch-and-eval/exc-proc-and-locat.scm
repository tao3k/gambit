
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
        ((macro-heap-overflow-exception? exc)
         (##alloc-slow-helper->public-proc (##continuation-creator cont)))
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


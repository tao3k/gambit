;;;============================================================================

;;; File: "226#.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Official SRFI 226 (Control Features) Namespace & Syntax Expanders.

(##namespace ("srfi/226#"

  ;; (srfi 226 prompt)
  &continuation
  make-continuation-violation
  continuation-violation?
  continuation-violation-prompt-tag
  make-continuation-prompt-tag
  default-continuation-prompt-tag
  continuation-prompt-tag?
  call-with-continuation-prompt
  abort-current-continuation

  ;; (srfi 226 continuation)
  call-with-non-composable-continuation
  call-with-current-continuation
  call/cc
  call-with-composable-continuation
  call-in-continuation
  call-in
  return-to
  call-with-continuation-barrier
  continuation-prompt-available?
  dynamic-wind
  unwind-protect

  ;; (srfi 226 shift-reset)
  reset-at
  shift-at
  reset
  shift

  ;; (srfi 226 inspection)
  continuation?
  non-composable-continuation?

  ;; (srfi 226 continuation-mark)
  with-continuation-mark
  with-continuation-marks
  call-with-immediate-continuation-mark
  continuation-marks
  current-continuation-marks
  continuation-mark-set?
  continuation-mark-set->list
  continuation-mark-set->list*
  continuation-mark-set->iterator
  continuation-mark-set-first
  make-continuation-mark-key
  continuation-mark-key?

  ;; (srfi 226 parameter)
  make-parameter
  make-thread-parameter
  parameter?
  parameterize
  current-parameterization
  parameterization?
  call-with-parameterization
  temporarily

  ;; (srfi 226 fluid)
  define-fluid
  define-thread-fluid
  define-fluidified
  fluid-let
  fluid-let*
  fluid-parameter

  ;; (srfi 226 call-in-initial-continuation)
  &uncaught-exception
  make-uncaught-exception-condition
  uncaught-exception-condition?
  uncaught-exception-condition-reason
  call-in-initial-continuation

  ;; (srfi 226 promise)
  delay
  make-promise
  promise?
  force

  ;; (srfi 226 exception)
  with-exception-handler
  exception-handler-stack
  current-exception-handler
  raise
  raise-continuable
  guard

  ;; (srfi 226 condition)
  &parameterization
  make-parameterization-condition
  parameterization-condition?
  condition-parameterization
  &continuation-marks
  make-continuation-marks-condition
  continuation-marks-condition?
  condition-continuation-marks
  &exception-handler-stack
  make-exception-handler-stack-condition
  exception-handler-stack-condition?
  condition-exception-handler-stack

  ;; (srfi 226 time)
  time?
  current-time
  seconds+

  ;; (srfi 226 thread)
  &thread
  make-thread-condition
  thread-condition?
  &thread-already-terminated
  make-thread-already-terminated-condition
  thread-already-terminated-condition?
  &thread-timeout
  make-thread-timeout-condition
  thread-timeout-condition?
  &thread-abandoned-mutex
  make-thread-abandoned-mutex-condition
  thread-abandoned-mutex-condition?
  &concurrent-modification
  make-concurrent-modification-violation
  concurrent-modification-violation?
  thread
  make-thread
  thread?
  current-thread
  thread-start!
  thread-yield!
  thread-sleep!
  thread-terminate!
  thread-schedule-terminate!
  thread-join!
  make-mutex
  mutex?
  mutex-state
  mutex-lock!
  mutex-unlock!
  make-condition-variable
  condition-variable?
  condition-variable-signal!
  condition-variable-broadcast!

  ;; (srfi 226 thread-local)
  make-thread-local
  thread-local?
  tlref
  tlset!

  ;; (srfi 226 interrupt)
  current-interrupt-level
  disable-interrupts!
  enable-interrupts!
  with-interrupts-disabled
  with-interrupts-enabled
  thread-interrupt!

  ;; Internal runtime helpers invoked by macro expansions (not exported)
  %call-with-continuation-mark
  %call-with-continuation-marks
  %parameterization-mark-key
  %parameterization-extend
  %parameter-key+value
  %make-delayed-promise
  %non-continuable-violation?
  %make-non-continuable-violation
  %raise-continuation-violation
  %call-with-exception-handler-stack
  %current-continuation-mark-ref
  %marks-find-first-in-list
  %drain-pending-interrupts!
  %validate-fluid-parameter

  ;; Internal lock-free one-shot engine (used by core & optional extension)
  call/1cc
  call-with-one-shot-non-composable-continuation
  call-with-one-shot-composable-continuation
  call-in-one-shot-continuation
  call-in-one-shot
  return-to-one-shot
  one-shot-continuation?
  one-shot-composable-continuation?
  one-shot-non-composable-continuation?
  one-shot-continuation-state
  one-shot-continuation-consumed?
  one-shot-continuation-promoted?
  promote-one-shot-continuation!
  one-shot-continuation-marks
  one-shot-continuation-prompt-available?
  make-consumed-continuation-error
  consumed-continuation-error?
  consumed-continuation-error-message
  consumed-continuation-error-continuation
))

;;;----------------------------------------------------------------------------
;;; Official SRFI 226 Syntax Expanders

(##define-syntax with-continuation-mark
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms))
               (##pair? (##cdddr forms))
               (##null? (##cddddr forms)))
          (let ((key (##cadr forms))
                (val (##caddr forms))
                (expr (##cadddr forms)))
            (##sourcify-deep
             (##list 'srfi/226#%call-with-continuation-mark
                     key
                     val
                     (##list 'lambda '() expr))
             src))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax with-continuation-marks
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms)))
          (let ((bindings (##source-code (##cadr forms)))
                (body (##cddr forms)))
            (let loop ((bs bindings) (acc '()))
              (cond
                ((##null? bs)
                 (##sourcify-deep
                  (##list 'srfi/226#%call-with-continuation-marks
                          (if (##null? acc)
                              '(quote ())
                              (##cons 'list (##reverse acc)))
                          (##cons 'lambda (##cons '() body)))
                  src))
                ((##pair? bs)
                 (let ((b (##source-code (##car bs))))
                   (if (and (##pair? b)
                            (##pair? (##cdr b))
                            (##null? (##cddr b)))
                       (loop (##cdr bs)
                             (##cons (##list 'cons (##car b) (##cadr b)) acc))
                       (##raise-expression-parsing-exception 'ill-formed-special-form src))))
                (else
                 (##raise-expression-parsing-exception 'ill-formed-special-form src)))))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax unwind-protect
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms) (##pair? (##cdr forms)))
          (let ((protected (##cadr forms))
                (cleanups (##cddr forms)))
            (##sourcify-deep
             (##list 'srfi/226#dynamic-wind
                     '(lambda () (##void))
                     (##list 'lambda '()
                             (##list 'srfi/226#call-with-continuation-barrier
                                     (##list 'lambda '() protected)))
                     (##cons 'lambda
                             (##cons '()
                                     (if (##null? cleanups)
                                         '((##void))
                                         cleanups))))
             src))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax reset
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms) (##pair? (##cdr forms)))
          (##sourcify-deep
           (##list 'srfi/226#call-with-continuation-prompt
                   (##cons 'lambda (##cons '() (##cdr forms))))
           src)
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax reset-at
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms)))
          (##sourcify-deep
           (##list 'srfi/226#call-with-continuation-prompt
                   (##cons 'lambda (##cons '() (##cddr forms)))
                   (##cadr forms))
           src)
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax shift
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms)))
          (let ((k (##cadr forms))
                (body (##cddr forms)))
            (##sourcify-deep
             (##list 'srfi/226#call-with-composable-continuation
                     (##list 'lambda
                             '(%srfi226-raw-k)
                             (##list 'srfi/226#abort-current-continuation
                                     (##list 'srfi/226#default-continuation-prompt-tag)
                                     (##list 'lambda
                                             '()
                                             (##cons 'let
                                                     (##cons (##list
                                                              (##list k
                                                                      '(lambda %srfi226-args
                                                                         (srfi/226#call-with-continuation-prompt
                                                                          (lambda ()
                                                                            (apply %srfi226-raw-k %srfi226-args))))))
                                                             body))))))
             src))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax shift-at
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms))
               (##pair? (##cdddr forms)))
          (let ((tag-expr (##cadr forms))
                (k (##caddr forms))
                (body (##cdddr forms)))
            (##sourcify-deep
             (##list 'let
                     (##list (##list '%srfi226-tag tag-expr))
                     (##list 'srfi/226#call-with-composable-continuation
                             (##list 'lambda
                                     '(%srfi226-raw-k)
                                     (##list 'srfi/226#abort-current-continuation
                                             '%srfi226-tag
                                             (##list 'lambda
                                                     '()
                                                     (##cons 'let
                                                             (##cons (##list
                                                                      (##list k
                                                                              '(lambda %srfi226-args
                                                                                 (srfi/226#call-with-continuation-prompt
                                                                                  (lambda ()
                                                                                    (apply %srfi226-raw-k %srfi226-args))
                                                                                  %srfi226-tag))))
                                                                     body)))))
                             '%srfi226-tag))
             src))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax parameterize
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms)))
          (let ((bindings (##source-code (##cadr forms)))
                (body (##cddr forms)))
            (let loop ((bs bindings) (acc '()))
              (cond
                ((##null? bs)
                 (##sourcify-deep
                  (##list 'srfi/226#%call-with-continuation-mark
                          'srfi/226#%parameterization-mark-key
                          (##list 'srfi/226#%parameterization-extend
                                  '(srfi/226#current-parameterization)
                                  (if (##null? acc)
                                      '(quote ())
                                      (##cons 'list (##reverse acc))))
                          (##cons 'lambda (##cons '() (##list (##cons 'letrec* (##cons '() body))))))
                  src))
                ((##pair? bs)
                 (let ((b (##source-code (##car bs))))
                   (if (and (##pair? b)
                            (##pair? (##cdr b))
                            (##null? (##cddr b)))
                       (loop (##cdr bs)
                             (##cons (##list 'srfi/226#%parameter-key+value (##car b) (##cadr b)) acc))
                       (##raise-expression-parsing-exception 'ill-formed-special-form src))))
                (else
                 (##raise-expression-parsing-exception 'ill-formed-special-form src)))))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax temporarily
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms)))
          (let ((bindings (##source-code (##cadr forms)))
                (body (##cddr forms)))
            (if (##null? bindings)
                (##sourcify-deep (##cons 'let (##cons '() body)) src)
                (let loop ((bs bindings) (pbinds '()) (vbinds '()) (swaps '()))
                  (cond
                    ((##null? bs)
                     (##sourcify-deep
                      (##list 'let
                              (##append (##reverse pbinds) (##reverse vbinds))
                              (##list 'let
                                      (##list (##list '%srfi226-swap
                                                      (##cons 'lambda (##cons '() (##reverse swaps)))))
                                      (##list 'srfi/226#dynamic-wind
                                              '%srfi226-swap
                                              (##cons 'lambda (##cons '() body))
                                              '%srfi226-swap)))
                      src))
                    ((##pair? bs)
                     (let ((b (##source-code (##car bs))))
                       (if (and (##pair? b)
                                (##pair? (##cdr b))
                                (##null? (##cddr b)))
                           (let ((psym (##gensym 'p))
                                 (vsym (##gensym 'v))
                                 (tsym (##gensym 't)))
                             (loop (##cdr bs)
                                   (##cons (##list psym (##car b)) pbinds)
                                   (##cons (##list vsym (##cadr b)) vbinds)
                                   (##cons (##list 'let (##list (##list tsym (##list psym)))
                                                   (##list psym vsym)
                                                   (##list 'set! vsym tsym))
                                           swaps)))
                           (##raise-expression-parsing-exception 'ill-formed-special-form src))))
                    (else
                     (##raise-expression-parsing-exception 'ill-formed-special-form src))))))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax define-fluid
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms))
               (or (##null? (##cdddr forms))
                   (##null? (##cddddr forms))))
          (let* ((id (##cadr forms))
                 (expr (##caddr forms))
                 (has-conv (##pair? (##cdddr forms)))
                 (conv (if has-conv (##cadddr forms) 'values))
                 (psym (##string->symbol (##string-append "srfi/226#%" (##symbol->string (##gensym 'fluid-param))))))
            (##sourcify-deep
             (##list 'begin
                     (##list 'define psym
                             (##list 'srfi/226#make-parameter expr conv))
                     (##list '##define-syntax id
                             (##list '##vector '(quote ##variable-transformer)
                                     (##list 'lambda '(fsrc)
                                             (##list 'let '((fc (##source-code fsrc)))
                                                     (##list 'cond
                                                             (##list '(##symbol? fc)
                                                                     (##list '##sourcify-deep (##list '##list (##list 'quote psym)) 'fsrc))
                                                             (##list '(and (##pair? fc) (##memq (##source-code (##car fc)) '(set! ##set!)))
                                                                     (##list '##sourcify-deep (##list '##list (##list 'quote psym) '(##caddr fc)) 'fsrc))
                                                             (##list '(and (##pair? fc)
                                                                           (##pair? (##cdr fc))
                                                                           (##eq? (##source-code (##cadr fc)) 'srfi/226#%fluid-param-query))
                                                                     (##list '##sourcify-deep (##list 'quote psym) 'fsrc))
                                                             (##list 'else
                                                                     (##list '##sourcify-deep (##list '##cons (##list '##list (##list 'quote psym)) '(##cdr fc)) 'fsrc))))))))
             src))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax define-thread-fluid
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms))
               (or (##null? (##cdddr forms))
                   (##null? (##cddddr forms))))
          (let* ((id (##cadr forms))
                 (expr (##caddr forms))
                 (has-conv (##pair? (##cdddr forms)))
                 (conv (if has-conv (##cadddr forms) 'values))
                 (psym (##string->symbol (##string-append "srfi/226#%" (##symbol->string (##gensym 'tfluid-param))))))
            (##sourcify-deep
             (##list 'begin
                     (##list 'define psym
                             (##list 'srfi/226#make-thread-parameter expr conv))
                     (##list '##define-syntax id
                             (##list '##vector '(quote ##variable-transformer)
                                     (##list 'lambda '(fsrc)
                                             (##list 'let '((fc (##source-code fsrc)))
                                                     (##list 'cond
                                                             (##list '(##symbol? fc)
                                                                     (##list '##sourcify-deep (##list '##list (##list 'quote psym)) 'fsrc))
                                                             (##list '(and (##pair? fc) (##memq (##source-code (##car fc)) '(set! ##set!)))
                                                                     (##list '##sourcify-deep (##list '##list (##list 'quote psym) '(##caddr fc)) 'fsrc))
                                                             (##list '(and (##pair? fc)
                                                                           (##pair? (##cdr fc))
                                                                           (##eq? (##source-code (##cadr fc)) 'srfi/226#%fluid-param-query))
                                                                     (##list '##sourcify-deep (##list 'quote psym) 'fsrc))
                                                             (##list 'else
                                                                     (##list '##sourcify-deep (##list '##cons (##list '##list (##list 'quote psym)) '(##cdr fc)) 'fsrc))))))))
             src))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax define-fluidified
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms))
               (##null? (##cdddr forms)))
          (let* ((id (##cadr forms))
                 (pexpr (##caddr forms))
                 (psym (##string->symbol (##string-append "srfi/226#%" (##symbol->string (##gensym 'fluidified-param))))))
            (##sourcify-deep
             (##list 'begin
                     (##list 'define psym
                             (##list 'srfi/226#%validate-fluid-parameter pexpr))
                     (##list '##define-syntax id
                             (##list '##vector '(quote ##variable-transformer)
                                     (##list 'lambda '(fsrc)
                                             (##list 'let '((fc (##source-code fsrc)))
                                                     (##list 'cond
                                                             (##list '(##symbol? fc)
                                                                     (##list '##sourcify-deep (##list '##list (##list 'quote psym)) 'fsrc))
                                                             (##list '(and (##pair? fc) (##memq (##source-code (##car fc)) '(set! ##set!)))
                                                                     (##list '##sourcify-deep (##list '##list (##list 'quote psym) '(##caddr fc)) 'fsrc))
                                                             (##list '(and (##pair? fc)
                                                                           (##pair? (##cdr fc))
                                                                           (##eq? (##source-code (##cadr fc)) 'srfi/226#%fluid-param-query))
                                                                     (##list '##sourcify-deep (##list 'quote psym) 'fsrc))
                                                             (##list 'else
                                                                     (##list '##sourcify-deep (##list '##cons (##list '##list (##list 'quote psym)) '(##cdr fc)) 'fsrc))))))))
             src))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax fluid-parameter
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms) (##pair? (##cdr forms)) (##null? (##cddr forms)))
          (##sourcify-deep (##list (##cadr forms) 'srfi/226#%fluid-param-query) src)
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax fluid-let
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms) (##pair? (##cdr forms)) (##pair? (##cddr forms)))
          (let ((bindings (##source-code (##cadr forms)))
                (body (##cddr forms)))
            (let loop ((bs bindings) (acc '()))
              (cond
                ((##null? bs)
                 (##sourcify-deep
                  (##cons 'srfi/226#parameterize
                          (##cons (##reverse acc) body))
                  src))
                ((##pair? bs)
                 (let ((b (##source-code (##car bs))))
                   (if (and (##pair? b) (##pair? (##cdr b)) (##null? (##cddr b)))
                       (loop (##cdr bs)
                             (##cons (##list (##list (##car b) 'srfi/226#%fluid-param-query)
                                             (##cadr b))
                                     acc))
                       (##raise-expression-parsing-exception 'ill-formed-special-form src))))
                (else
                 (##raise-expression-parsing-exception 'ill-formed-special-form src)))))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax fluid-let*
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms) (##pair? (##cdr forms)) (##pair? (##cddr forms)))
          (let ((bindings (##source-code (##cadr forms)))
                (body (##cddr forms)))
            (let build ((bs bindings))
              (cond
                ((##null? bs)
                 (##sourcify-deep (##cons 'letrec* (##cons '() body)) src))
                ((##pair? bs)
                 (##sourcify-deep
                  (##list 'srfi/226#fluid-let (##list (##car bs)) (build (##cdr bs)))
                  src))
                (else
                 (##raise-expression-parsing-exception 'ill-formed-special-form src)))))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax delay
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms) (##pair? (##cdr forms)))
          (##sourcify-deep
           (##list 'srfi/226#%make-delayed-promise
                   '(srfi/226#current-parameterization)
                   (##cons 'lambda (##cons '() (##cdr forms))))
           src)
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax guard
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms)
               (##pair? (##cdr forms))
               (##pair? (##cddr forms)))
          (let ((clause-form (##source-code (##cadr forms)))
                (body (##cddr forms)))
            (if (and (##pair? clause-form) (##pair? (##cdr clause-form)))
                (let* ((id (##car clause-form))
                       (clauses (##cdr clause-form))
                       (gk (##gensym 'guard-k))
                       (hk (##gensym 'handler-k))
                       (exc (##gensym 'exc)))
                  (define (build-clauses cs)
                    (if (##null? cs)
                        (##list 'srfi/226#call-in-continuation hk
                                (##list 'lambda '()
                                        (##list 'srfi/226#raise-continuable exc)))
                        (let* ((cl (##source-code (##car cs)))
                               (rest (##cdr cs))
                               (test (##car cl))
                               (test-sym (##source-code test)))
                          (cond
                            ((and (##eq? test-sym 'else) (##null? rest))
                             (##cons 'begin (##cdr cl)))
                            ((##null? (##cdr cl))
                             (let ((t (##gensym 't)))
                               (##list 'let (##list (##list t test))
                                       (##list 'if t t (build-clauses rest)))))
                            ((and (##pair? (##cdr cl))
                                  (##eq? (##source-code (##cadr cl)) '=>)
                                  (##pair? (##cddr cl))
                                  (##null? (##cdddr cl)))
                             (let ((t (##gensym 't)))
                               (##list 'let (##list (##list t test))
                                       (##list 'if t
                                               (##list (##caddr cl) t)
                                               (build-clauses rest)))))
                            (else
                             (##list 'if test
                                     (##cons 'begin (##cdr cl))
                                     (build-clauses rest)))))))
                  (##sourcify-deep
                   (##list 'srfi/226#call-with-current-continuation
                           (##list 'lambda (##list gk)
                                   (##list 'srfi/226#with-exception-handler
                                           (##list 'lambda (##list exc)
                                                   (##list 'srfi/226#call-with-current-continuation
                                                           (##list 'lambda (##list hk)
                                                                   (##list 'srfi/226#call-in-continuation gk
                                                                           (##list 'lambda '()
                                                                                   (##list 'let (##list (##list id exc))
                                                                                           (build-clauses clauses)))))))
                                           (##cons 'lambda (##cons '() body)))))
                   src))
                (##raise-expression-parsing-exception 'ill-formed-special-form src)))
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax with-interrupts-disabled
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms) (##pair? (##cdr forms)))
          (##sourcify-deep
           (##list 'call-with-values
                   (##list 'lambda '()
                           (##list 'srfi/226#parameterize
                                   '((srfi/226#current-interrupt-level
                                      (##fx+ (srfi/226#current-interrupt-level) 1)))
                                   (##cons 'begin (##cdr forms))))
                   '(lambda vals
                      (srfi/226#%drain-pending-interrupts!)
                      (apply values vals)))
           src)
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

(##define-syntax with-interrupts-enabled
  (lambda (src)
    (let ((forms (##source-code src)))
      (if (and (##pair? forms) (##pair? (##cdr forms)))
          (##sourcify-deep
           (##list 'srfi/226#parameterize
                   '((srfi/226#current-interrupt-level 0))
                   '(srfi/226#%drain-pending-interrupts!)
                   (##cons 'begin (##cdr forms)))
           src)
          (##raise-expression-parsing-exception 'ill-formed-special-form src)))))

;;;============================================================================

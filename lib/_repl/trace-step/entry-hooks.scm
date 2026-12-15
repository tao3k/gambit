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
              (let ((result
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
                  (output-to-repl-with-indent depth " " result) ;; show result
                  (##step-restore saved-stepper)
                  result))))))))

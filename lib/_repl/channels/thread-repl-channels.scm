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

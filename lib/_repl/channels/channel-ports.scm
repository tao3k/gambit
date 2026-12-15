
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


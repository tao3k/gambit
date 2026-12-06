(define-prim (##wait-input-port port)

  ;; The thread will wait until there is data available to read on the
  ;; port's device or the port's timeout is reached.  The value #f is
  ;; returned when the timeout is reached.  The value #t is returned
  ;; when there is data available to read on the port's device or the
  ;; thread was interrupted (for example with thread-interrupt!).

  ;; It is assumed that the thread **does not** have exclusive
  ;; access to the port.

  (##declare (not interrupts-enabled))

  ((macro-port-wait port) port (macro-direction-in)))

;;(define-prim (wait-input-port port)
;;  (macro-force-vars (port)
;;    (macro-check-input-port port 1 (wait-input-port port)
;;      (##wait-input-port port))))

(define-prim (##wait-output-port port)

  ;; Complement to ##wait-input-port .

  ;; The thread will wait until the port's device is writeable in the
  ;; sense that more data can be written to it, or the port's timeout
  ;; is reached.  The value #f is returned when the timeout is reached.
  ;; The value #t is returned when the port's device is writeable or
  ;; the thread was interrupted (for example with thread-interrupt!).

  ;; An example of when a port is not writeable is when a TCP client
  ;; port has full OS transmit buffers. For such a port, a
  ;; ##wait-output-port on it will return when space has
  ;; become available in the buffers.
  ;;
  ;; Additionally, waiting for writability on a TCP client port is a way
  ;; to ensure that the connection has been established at all in the
  ;; first place. This may be of relevance to determine in some lowlevel
  ;; use scenarios, as Gambit does TCP connect:s asynchronously in such
  ;; a way that open-tcp-client returns the TCP client port object
  ;; actually prior to the connection having been established.

  (##declare (not interrupts-enabled))

  ((macro-port-wait port) port (macro-direction-out)))

;;(define-prim (wait-output-port port)
;;  (macro-force-vars (port)
;;    (macro-check-output-port port 1 (wait-output-port port)
;;      (##wait-output-port port))))

;;TODO: deprecated interface
(define-prim (##device-port-wait-for-input! port)
  (##declare (not interrupts-enabled))
  (##wait-input-port port))

;;TODO: deprecated interface
(define-prim (##device-port-wait-for-output! port)
  (##declare (not interrupts-enabled))
  (##wait-output-port port))

(define-prim (##close-input-port port)
  (##declare (not interrupts-enabled))
  ((macro-port-close port) port close-input-port port))

(define-prim (close-input-port port)
  (macro-force-vars (port)
    (macro-check-input-port port 1 (close-input-port port)
      (##close-input-port port))))

(define-prim (##close-output-port port)
  (##declare (not interrupts-enabled))
  ((macro-port-close port) port close-output-port port))

(define-prim (close-output-port port)
  (macro-force-vars (port)
    (macro-check-output-port port 1 (close-output-port port)
      (##close-output-port port))))

(define-prim (##close-port port)
  (##declare (not interrupts-enabled))
  ((macro-port-close port) port close-port port))

(define-prim (close-port port)
  (macro-force-vars (port)
    (macro-check-port port 1 (close-port port)
      (##close-port port))))

(define-prim (input-port-open? port)
  (macro-force-vars (port)
    (macro-check-input-port port 1 (input-port-open? port)
      #t))) ;; in general, it is not possible to know if a port is "open"

(define-prim (output-port-open? port)
  (macro-force-vars (port)
    (macro-check-output-port port 1 (output-port-open? port)
      #t))) ;; in general, it is not possible to know if a port is "open"

(define-prim (##input-port-readtable port)
  (macro-character-port-input-readtable port))

(define-prim (input-port-readtable port)
  (macro-force-vars (port)
    (macro-check-character-input-port port 1 (input-port-readtable port)
      (##input-port-readtable port))))

(define-prim (##input-port-readtable-set! port rt)
  (macro-character-port-input-readtable-set! port rt)
  (##void))

(define-prim (input-port-readtable-set! port rt)
  (macro-force-vars (port rt)
    (macro-check-character-input-port port 1 (input-port-readtable-set! port rt)
      (macro-check-readtable rt 2 (input-port-readtable-set! port rt)
        (##input-port-readtable-set! port rt)))))

(define-prim (##output-port-readtable port)
  (macro-character-port-output-readtable port))

(define-prim (output-port-readtable port)
  (macro-force-vars (port)
    (macro-check-character-output-port port 1 (output-port-readtable port)
      (##output-port-readtable port))))

(define-prim (##output-port-readtable-set! port rt)
  (macro-character-port-output-readtable-set! port rt)
  (##void))

(define-prim (output-port-readtable-set! port rt)
  (macro-force-vars (port rt)
    (macro-check-character-output-port port 1 (output-port-readtable-set! port rt)
      (macro-check-readtable rt 2 (output-port-readtable-set! port rt)
        (##output-port-readtable-set! port rt)))))

(define-prim (##input-port-timeout-set!
              port
              absrel-timeout
              #!optional
              (thunk (lambda () #f)))
  (##declare (not interrupts-enabled))
  (let ((timeout (##absrel-timeout->timeout absrel-timeout)))
    ((macro-port-set-rtimeout port) port timeout thunk)))

(define-prim (input-port-timeout-set!
              port
              absrel-timeout
              #!optional
              (t (macro-absent-obj)))
  (macro-force-vars (port absrel-timeout t)
    (macro-check-input-port
      port
      1
      (input-port-timeout-set! port absrel-timeout t)
      (macro-check-absrel-time-or-false
        absrel-timeout
        2
        (input-port-timeout-set! port absrel-timeout t)
        (if (##eq? t (macro-absent-obj))
            (##input-port-timeout-set! port absrel-timeout t)
            (macro-check-procedure
              t
              3
              (input-port-timeout-set! port absrel-timeout t)
              (##input-port-timeout-set! port absrel-timeout t)))))))

(define-prim (##output-port-timeout-set!
              port
              absrel-timeout
              #!optional
              (thunk (lambda () #f)))
  (##declare (not interrupts-enabled))
  (let ((timeout (##absrel-timeout->timeout absrel-timeout)))
    ((macro-port-set-wtimeout port) port timeout thunk)))

(define-prim (output-port-timeout-set!
              port
              absrel-timeout
              #!optional
              (t (macro-absent-obj)))
  (macro-force-vars (port absrel-timeout t)
    (macro-check-output-port
      port
      1
      (output-port-timeout-set! port absrel-timeout t)
      (macro-check-absrel-time-or-false
        absrel-timeout
        2
        (output-port-timeout-set! port absrel-timeout t)
        (if (##eq? t (macro-absent-obj))
            (##output-port-timeout-set! port absrel-timeout)
            (macro-check-procedure
              t
              3
              (output-port-timeout-set! port absrel-timeout t)
              (##output-port-timeout-set! port absrel-timeout t)))))))

(define-prim (##port-io-exception-handler-set! port handler)
  (##declare (not interrupts-enabled))
  (macro-port-io-exception-handler-set! port handler)
  (##void))

(define-prim (port-io-exception-handler-set! port handler)
  (macro-force-vars (port handler)
    (macro-check-port
      port
      1
      (port-io-exception-handler-set! port handler)
      (macro-check-procedure
        handler
        2
        (port-io-exception-handler-set! port handler)
        (##port-io-exception-handler-set! port handler)))))

(define-prim (##input-port-char-position port)
  (##fx+ (macro-character-port-rchars port)
         (macro-character-port-rlo port)))

(define-prim (input-port-char-position port)
  (macro-force-vars (port)
    (macro-check-character-input-port
      port
      1
      (input-port-char-position port)
      (##input-port-char-position port))))

(define-prim (##output-port-char-position port)
  (##fx+ (macro-character-port-wchars port)
         (macro-character-port-whi port)))

(define-prim (output-port-char-position port)
  (macro-force-vars (port)
    (macro-check-character-output-port
      port
      1
      (output-port-char-position port)
      (##output-port-char-position port))))

(define-prim (##input-port-line-set! port line)
  (##declare (not interrupts-enabled))
  (macro-character-port-rlines-set! port (##fx- line 1)))

(define-prim (##input-port-line port)
  (##declare (not interrupts-enabled))
  (##fx+ (macro-character-port-rlines port) 1))

(define-prim (input-port-line port)
  (macro-force-vars (port)
    (macro-check-character-input-port port 1 (input-port-line port)
      (##input-port-line port))))

(define-prim (##input-port-column-set! port col)
  (##declare (not interrupts-enabled))
  (macro-character-port-rcurline-set!
   port
   (##fx+ (##fx- (##fx+ (macro-character-port-rchars port)
                        (macro-character-port-rlo port))
                 col)
          1)))

(define-prim (##input-port-column port)
  (##declare (not interrupts-enabled))
  (##fx+ (##fx- (##fx+ (macro-character-port-rchars port)
                       (macro-character-port-rlo port))
                (macro-character-port-rcurline port))
         1))

(define-prim (input-port-column port)
  (macro-force-vars (port)
    (macro-check-character-input-port port 1 (input-port-column port)
      (##input-port-column port))))

(define-prim (##output-port-line-set! port line)
  (##declare (not interrupts-enabled))
  (macro-character-port-wlines-set! port (##fx- line 1)))

(define-prim (##output-port-line port)
  (##declare (not interrupts-enabled))
  (##fx+ (macro-character-port-wlines port) 1))

(define-prim (output-port-line port)
  (macro-force-vars (port)
    (macro-check-character-output-port port 1 (output-port-line port)
      (##output-port-line port))))

(define-prim (##output-port-column-set! port col)
  (##declare (not interrupts-enabled))
  (macro-character-port-wcurline-set!
   port
   (##fx+ (##fx- (##fx+ (macro-character-port-wchars port)
                        (macro-character-port-whi port))
                 col)
          1)))

(define-prim (##output-port-column port)
  (##declare (not interrupts-enabled))
  (##fx+ (##fx- (##fx+ (macro-character-port-wchars port)
                       (macro-character-port-whi port))
                (macro-character-port-wcurline port))
         1))

(define-prim (output-port-column port)
  (macro-force-vars (port)
    (macro-check-character-output-port port 1 (output-port-column port)
      (##output-port-column port))))

(define-prim (##output-port-width port)
  (##declare (not interrupts-enabled))
  ((macro-character-port-output-width port) port))

(define-prim (output-port-width port)
  (macro-force-vars (port)
    (macro-check-character-output-port port 1 (output-port-width port)
      (##output-port-width port))))

(define-prim (##input-port-max-char-code port)
  (if (macro-byte-input-port? port)
      (##options->max-char-code (macro-port-roptions port))
      (##max-char-code)))

(define-prim (##output-port-max-char-code port)
  (if (macro-byte-output-port? port)
      (##options->max-char-code (macro-port-woptions port))
      (##max-char-code)))

(define-prim (##options->max-char-code options)
  (let ((e
         (##fxarithmetic-shift-right
          (##fxand options (macro-char-encoding-mask))
          (macro-char-encoding-shift))))
    (cond ((or (##fx<= e (macro-char-encoding-ISO-8859-1))
               (##fx= e (macro-char-encoding-native)))
           (if (##fx= e (macro-char-encoding-ASCII))
               #x7f
               #xff))
          ((and (##fx>= e (macro-char-encoding-UCS-2))
                (##fx<= e (macro-char-encoding-UCS-2LE)))
           #xffff)
          (else
           #x10ffff))))

(define-prim (##object->truncated-string
              obj
              max-length
              #!optional
              (max-unescaped-char (macro-absent-obj)))
  (let* ((port
          (##open-output-string))
         (we
          (##make-writeenv
           'write
           port
           (macro-character-port-output-readtable port)
           #f
           (macro-if-auto-forcing #t #f)
           0
           0
           0
           0
           max-length
           (cond ((##char? max-unescaped-char)
                  max-unescaped-char)
                 ((macro-output-port? max-unescaped-char)
                  (##integer->char
                   (##output-port-max-char-code max-unescaped-char)))
                 ((macro-readtable? max-unescaped-char)
                  (macro-readtable-max-unescaped-char max-unescaped-char))
                 (else
                  (##integer->char (##max-char-code)))))))
    (##wr we obj)
    (##get-output-string port)))

(define-prim (##object->string-with-sn
              obj
              max-length
              #!optional
              (max-unescaped-char (macro-absent-obj))
              (min-length 0)
              (actual-obj obj))
  (let* ((ml
          (##fxmax max-length min-length))
         (str
          (##object->string
           obj
           (##fx+ ml 1)
           max-unescaped-char)))
    (if (##fx<= (##string-length str) ml)
        str
        (let* ((sn
                (##number->string
                 (##object->serial-number actual-obj)))
               (max-length2
                (##fxmax
                 (##fx- max-length
                        (##fx+ 2
                               (##string-length sn)))
                 min-length)))
          (##string-append
           (##force-limited-string! str max-length2)
           " #"
           sn)))))

(define-prim (##object->string
              obj
              #!optional
              (max-length (##greatest-fixnum))
              (max-unescaped-char (macro-absent-obj)))
  (if (##fx< 0 max-length)
      (let ((str
             (##object->truncated-string
              obj
              (if (##fx< max-length (##greatest-fixnum))
                  (##fx+ max-length 1)
                  (##greatest-fixnum))
              max-unescaped-char)))
        (##string->limited-string str max-length))
      (##string)))

(define-prim (object->string
              obj
              #!optional
              (ml (macro-absent-obj)))
  (macro-force-vars (obj ml)
    (if (##eq? ml (macro-absent-obj))
        (##object->string obj)
        (let ()

          (define (type-error)
            (##fail-check-exact-integer 2 object->string obj ml))

          (define (range-error)
            (##raise-range-exception 2 object->string obj ml))

          (if (macro-exact-int? ml)
              (if (or (##not (##fixnum? ml)) (##fxnegative? ml))
                  (range-error)
                  (##object->string obj ml))
              (type-error))))))

(define-prim (##string->limited-string str max-length)
  (if (##fx< max-length (##string-length str))
      (##force-limited-string! (##substring str 0 max-length) max-length)
      str))

(define-prim (##force-limited-string! str max-length)
  (if (##fx< 0 max-length)
      (begin
        (##string-set! str (##fx- max-length 1) #\.)
        (if (##fx< 1 max-length)
            (begin
              (##string-set! str (##fx- max-length 2) #\.)
              (if (##fx< 2 max-length)
                  (##string-set! str (##fx- max-length 3) #\.))))))
  (##string-shrink! str max-length)
  str)


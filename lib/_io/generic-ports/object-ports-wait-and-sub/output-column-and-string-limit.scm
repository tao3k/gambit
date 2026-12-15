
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


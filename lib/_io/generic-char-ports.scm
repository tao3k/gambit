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

;;;----------------------------------------------------------------------------

;;; Implementation of generic char port procedures.

(define-prim (##input-port-characters-buffered port)

  (##declare (not interrupts-enabled))

  (macro-port-mutex-lock! port) ;; get exclusive access to port

  (let* ((char-rlo
          (macro-character-port-rlo port))
         (char-rhi
          (macro-character-port-rhi port))
         (characters-buffered
          (if (macro-character-port-peek-eof? port)
              1
              (##fx- char-rhi char-rlo))))
    (macro-port-mutex-unlock! port)
    characters-buffered))

(define-prim (input-port-characters-buffered port)
  (macro-force-vars (port)
    (macro-check-character-input-port
      port
      1
      (input-port-characters-buffered port)
      (##input-port-characters-buffered port))))

(##define-macro (macro-char-input-port-cache-fill port)
  `(macro-case-target
    ((C)
     (##c-code
      "___ps->type_cache[___CHAR_INPUT_PORT_TYPE_CACHE] = ___ARG1;"
      (##structure-type ,port)))
    (else
     #f)))

(##define-macro (macro-char-output-port-cache-fill port)
  `(macro-case-target
    ((C)
     (##c-code
      "___ps->type_cache[___CHAR_OUTPUT_PORT_TYPE_CACHE] = ___ARG1;"
      (##structure-type ,port)))
    (else
     #f)))

(define-prim (##char-input-port?-cached obj)
  (macro-character-input-port? obj))

(define-prim (##char-output-port?-cached obj)
  (macro-character-output-port? obj))

(define-prim (##char-ready?1 port)

  (##declare (not interrupts-enabled))

  (macro-port-mutex-lock! port) ;; get exclusive access to port

  (if (macro-character-port-peek-eof? port)

      (begin
        (macro-port-mutex-unlock! port)
        #t)

      (let ((char-rlo (macro-character-port-rlo port))
            (char-rhi (macro-character-port-rhi port)))
        (if (##fx< char-rlo char-rhi)
            (begin
              (macro-port-mutex-unlock! port)
              #t)
            (let ((code ((macro-character-port-rbuf-fill port)
                         port
                         1
                         #f)))
              (if (##fixnum? code)
                  (if (##fx= code ##err-code-EAGAIN)
                      (begin
                        (macro-port-mutex-unlock! port)
                        #f) ;; a call to read-char would block
                      (begin
                        (macro-port-mutex-unlock! port)
                        (##raise-os-io-exception port #f code char-ready? port)))
                  (begin
                    (if (##not code)
                        (macro-character-port-peek-eof?-set! port #t))
                    (macro-port-mutex-unlock! port)
                    #t)))))))

(define-prim (##char-ready?0)
  (##char-ready?1 (macro-current-input-port)))

(define-prim (##char-ready?
              #!optional
              (port (macro-absent-obj)))
  (if (##eq? port (macro-absent-obj))
      (##char-ready?0)
      (##char-ready?1 port)))

(define-prim (char-ready?
              #!optional
              (port (macro-absent-obj)))
  (macro-force-vars (port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-input-port)
               port)))
      (macro-check-character-input-port p 1 (char-ready? p)
        (begin
          (macro-char-input-port-cache-fill p)
          (##char-ready?1 p))))))

(define-prim (##peek-char1 port)

  (##declare (not interrupts-enabled))

  (macro-port-mutex-lock! port) ;; get exclusive access to port

  (let loop ()

    (let ((char-rlo (macro-character-port-rlo port))
          (char-rhi (macro-character-port-rhi port)))
      (if (##fx< char-rlo char-rhi)

          ;; the next character is in the character read buffer

          (let ((c (##string-ref (macro-character-port-rbuf port) char-rlo)))
            (macro-port-mutex-unlock! port)
            c)

          (if (macro-character-port-peek-eof? port)

              (begin
                (macro-port-mutex-unlock! port)
                #!eof)

              ;; try to get more characters into the character read
              ;; buffer, and try again if successful otherwise
              ;; signal an error or return end-of-file object

              (let ((code ((macro-character-port-rbuf-fill port)
                           port
                           1
                           #t)))

                (cond ((##fixnum? code)

                       ;; the conversion or read caused an error

                       (if (##fx= code ##err-code-EAGAIN)
                           (begin
                             (macro-character-port-peek-eof?-set! port #t)
                             (macro-port-mutex-unlock! port)
                             #!eof) ;; the read timeout thunk returned #f
                           (begin
                             (macro-port-mutex-unlock! port)
                             (##raise-os-io-exception port #f code peek-char port))))

                      (code

                       ;; some characters were added to char buffer

                       (loop))

                      (else

                       ;; no characters were added to char buffer

                       (macro-character-port-peek-eof?-set! port #t)
                       (macro-port-mutex-unlock! port)
                       #!eof))))))))

(define-prim (##peek-char1? port)
  #f)

(define-prim (##peek-char0)
  (##peek-char1 (macro-current-input-port)))

(define-prim (##peek-char0?)
  (##peek-char1? (macro-current-input-port)))

(define-prim (##peek-char
              #!optional
              (port (macro-absent-obj)))
  (if (##eq? port (macro-absent-obj))
      (##peek-char0)
      (##peek-char1 port)))

(define-prim (peek-char
              #!optional
              (port (macro-absent-obj)))
  (macro-force-vars (port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-input-port)
               port)))
      (macro-check-character-input-port p 1 (peek-char p)
        (begin
          (macro-char-input-port-cache-fill p)
          (##peek-char1 p))))))

(define-prim (##read-char1 port)

  (##declare (not interrupts-enabled))

  (macro-port-mutex-lock! port) ;; get exclusive access to port

  (let loop ()

    (let ((char-rlo (macro-character-port-rlo port))
          (char-rhi (macro-character-port-rhi port)))
      (if (##fx< char-rlo char-rhi)

          ;; the next character is in the character read buffer

          (let ((c (##string-ref (macro-character-port-rbuf port) char-rlo)))
            (if (##not (##char=? c #\newline))

                ;; frequent simple case, just advance rlo

                (begin
                  (macro-character-port-rlo-set! port (##fx+ char-rlo 1))
                  (macro-port-mutex-unlock! port)
                  c)

                ;; end-of-line processing requires updating counters

                (let ((char-rlo+1 (##fx+ char-rlo 1)))

                  ;; advance rlo

                  (macro-character-port-rlo-set! port char-rlo+1)

                  ;; keep track of number of characters read

                  (let ((char-rchars (macro-character-port-rchars port)))
                    (macro-character-port-rcurline-set! port
                                                        (##fx+ char-rchars char-rlo+1)))

                  ;; keep track of number of lines read

                  (let ((char-rlines (macro-character-port-rlines port)))
                    (macro-character-port-rlines-set! port
                                                      (##fx+ char-rlines 1)))

                  (macro-port-mutex-unlock! port)
                  #\newline)))

          (if (macro-character-port-peek-eof? port)

              (begin
                (macro-character-port-peek-eof?-set! port #f)
                (macro-port-mutex-unlock! port)
                #!eof)

              ;; try to get more characters into the character read
              ;; buffer, and try again if successful otherwise
              ;; signal an error or return end-of-file object

              (let ((code ((macro-character-port-rbuf-fill port)
                           port
                           1
                           #t)))

                (cond ((##fixnum? code)

                       ;; the conversion or read caused an error

                       (macro-port-mutex-unlock! port)
                       (if (##fx= code ##err-code-EAGAIN)
                           #!eof ;; the read timeout thunk returned #f
                           (##raise-os-io-exception port #f code read-char port)))

                      (code

                       ;; some characters were added to char buffer

                       (loop))

                      (else

                       ;; no characters were added to char buffer

                       (macro-port-mutex-unlock! port)
                       #!eof))))))))

(define-prim (##read-char1? port)
  #f)

(define-prim (##read-char0)
  (##read-char1 (macro-current-input-port)))

(define-prim (##read-char0?)
  (##read-char1? (macro-current-input-port)))

(define-prim (##read-char
              #!optional
              (port (macro-absent-obj)))
  (if (##eq? port (macro-absent-obj))
      (##read-char0)
      (##read-char1 port)))

(define-prim (read-char
              #!optional
              (port (macro-absent-obj)))
  (macro-force-vars (port)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-input-port)
               port)))
      (macro-check-character-input-port p 1 (read-char p)
        (begin
          (macro-char-input-port-cache-fill p)
          (##read-char1 p))))))

(define-prim (##read-substring
              str
              start
              end
              #!optional
              (port (macro-current-input-port))
              (need (macro-absent-obj))
              (raise-os-exception? #t))

  (##declare (not interrupts-enabled))

  (macro-port-mutex-lock! port) ;; get exclusive access to port

  (let loop ((n 0))
    (let ((remaining (##fx- end (##fx+ start n))))
      (if (##not (##fx< 0 remaining))
          (begin
            (macro-port-mutex-unlock! port)
            n)
          (let* ((char-rlo
                  (macro-character-port-rlo port))
                 (char-rhi
                  (macro-character-port-rhi port))
                 (chars-buffered
                  (##fx- char-rhi char-rlo)))
            (if (##fx< 0 chars-buffered)

                (let* ((to-transfer
                        (##fxmin remaining chars-buffered))
                       (limit
                        (##fx+ char-rlo to-transfer))
                       (char-rbuf
                        (macro-character-port-rbuf port)))
                  (macro-character-port-rlo-set! port limit)
                  (##substring-move!
                   char-rbuf
                   char-rlo
                   limit
                   str
                   (##fx+ start n))
                  (let loop2 ((rlo char-rlo))
                    (if (##fx< rlo limit)
                        (let ((c (##string-ref char-rbuf rlo))
                              (rlo+1 (##fx+ rlo 1)))

                          (if (##char=? c #\newline)
                              (begin

                                ;; keep track of number of characters read

                                (let ((char-rchars
                                       (macro-character-port-rchars port)))
                                  (macro-character-port-rcurline-set! port
                                                                      (##fx+ char-rchars rlo+1)))

                                ;; keep track of number of lines read

                                (let ((char-rlines
                                       (macro-character-port-rlines port)))
                                  (macro-character-port-rlines-set! port
                                                                    (##fx+ char-rlines 1)))))

                          (loop2 rlo+1))))
                  (loop (##fx+ n to-transfer)))

                (let ((code
                       ((macro-character-port-rbuf-fill port)
                        port
                        remaining
                        (or (##not (##fixnum? need))
                            (##fx< n need)))))
                  (cond ((##fixnum? code)

                         ;; an error occurred, signal an error if no
                         ;; chars were previously transferred from char
                         ;; buffer and (in the case of a read timeout)
                         ;; the timeout thunk returned #f

                         (macro-port-mutex-unlock! port)

                         (if (or (##fx< 0 n)
                                 (##fx= code ##err-code-EAGAIN))
                             n
                             (if raise-os-exception?
                                 (##raise-os-io-exception
                                  port
                                  #f
                                  code
                                  read-substring
                                  str
                                  start
                                  end
                                  port
                                  need)
                                 code)))

                        (code

                         ;; chars were added to char buffer, so try again
                         ;; to transfer chars from the char buffer

                         (loop n))

                        (else

                         ;; no chars were added to char buffer
                         ;; (end-of-file was reached)

                         (macro-port-mutex-unlock! port)
                         n)))))))))

(define-prim (read-substring
              str
              start
              end
              #!optional
              (port (macro-absent-obj))
              (need (macro-absent-obj)))
  (macro-force-vars (str start end port need)
    (let ((p
           (if (##eq? port (macro-absent-obj))
               (macro-current-input-port)
               port)))
      (macro-check-string
        str
        1
        (read-substring str start end port need)
        (macro-check-mutable
          str
          1
          (read-substring str start end port need)
          (macro-check-index-range-incl
            start
            2
            0
            (##string-length str)
            (read-substring str start end port need)
            (macro-check-index-range-incl
              end
              3
              start
              (##string-length str)
              (read-substring str start end port need)
              (macro-check-character-input-port
                p
                4
                (read-substring str start end port need)
                (if (##eq? need (macro-absent-obj))
                    (##read-substring str start end p)
                    (macro-check-index
                      need
                      5
                      (read-substring str start end port need)
                      (##read-substring str start end p need)))))))))))

(define-prim (read-string
              k
              #!optional
              (port (macro-absent-obj)))
  (macro-force-vars (k port)
    (macro-check-index
      k
      '(1 . k)
      (read-string k port)
      (let ((p
             (if (##eq? port (macro-absent-obj))
                 (macro-current-input-port)
                 port)))
        (macro-check-character-input-port
          p
          '(2 . port)
          (read-string k port)
          (let ((str (##make-string k)))
            (if (##fx= k 0)
                str
                (let ((n (##read-substring str 0 k p #f #f)))
                  (cond ((##fx> n 0)
                         (##string-shrink! str n)
                         str)
                        ((##fx= n 0)
                         #!eof)
                        (else
                         (##raise-os-io-exception port #f n read-string k port)))))))))))

(define-prim (##read-line
              #!optional
              (port (macro-current-input-port))
              (separator #\newline)
              (include-separator? #f)
              (max-length (##greatest-fixnum)))

  (define max-chunk-length 512)

  (define (read-chunk i ml)
    (if (##char? separator)
        (let loop ((i i))
          (if (##fx< i ml)
              (let ((c (macro-read-char port)))
                (if (##char? c)
                    (if (##eq? c separator) ;; note: separator is a char or #f
                        (if include-separator?
                            (let ((s (##make-string (##fx+ i 1))))
                              (##string-set! s i c)
                              s)
                            (##make-string i))
                        (let ((s (loop (##fx+ i 1))))
                          (##string-set! s i c)
                          s))
                    (##make-string i)))
              (##make-string i)))
        (let ((s (##make-string ml)))
          (let ((n (##read-substring s i ml port #f)))
            (##string-shrink! s (##fx+ i n))
            s))))

  (if (##fx< 0 max-length)
      (let ((first (macro-read-char port)))

        (define (start)
          (let* ((ml max-length)
                 (m1 (##fxmin ml max-chunk-length))
                 (chunk1 (read-chunk 1 m1)))
            (##string-set! chunk1 0 first)
            (if (or (##fx< (##string-length chunk1) m1)
                    (##eq? (##string-ref chunk1 (##fx- m1 1)) ;; note: separator is a char or #f
                           separator)
                    (##fx= ml m1))
                chunk1
                (let loop ((ml (##fx- ml m1))
                           (chunks (##list chunk1)))
                  (let* ((m2 (##fxmin ml max-chunk-length))
                         (new-chunk (read-chunk 0 m2))
                         (new-chunks (##cons new-chunk chunks)))
                    (if (or (##fx< (##string-length new-chunk) m2)
                            (##eq? (##string-ref new-chunk (##fx- m2 1)) ;; note: separator is a char or #f
                                   separator)
                            (##fx= ml m2))
                        (##string-concatenate (##reverse new-chunks))
                        (loop (##fx- ml m2)
                              new-chunks)))))))

        (if (##char? first)
            (if (##eq? first separator) ;; note: separator is a char or #f
                (if include-separator?
                    (##string first)
                    (##string))
                (start))
            (if separator
                first
                (##string)))) ;; empty string on end-of-file when separator=#f
      (##string)))


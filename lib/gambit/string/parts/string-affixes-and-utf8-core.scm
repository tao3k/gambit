
#;
(define-primitive
  (string-starts-with
   (string string)
   (prefix string)
   (start  (index-range-incl 0 (string-length string)) 0)
   (end    (index-range-incl start (string-length string)) (string-length string)))

  (let ((prefix-len (string-length prefix)))
    (and (fx>= (fx- end start) prefix-len)
         (let ((origin start))
           (let loop ((i (fx- prefix-len 1)))
             (or (fx< i 0)
                 (and (char=? (string-ref string (fx+ origin i))
                              (string-ref prefix i))
                      (loop (fx- i 1)))))))))

#;
(define-primitive
  (string-ends-with
   (string string)
   (suffix string)
   (start  (index-range-incl 0 (string-length string)) 0)
   (end    (index-range-incl start (string-length string)) (string-length string)))

  (let ((suffix-len (string-length suffix)))
    (and (fx>= (fx- end start) suffix-len)
         (let ((origin (fx- (string-length string) suffix-len)))
           (let loop ((i (fx- suffix-len 1)))
             (or (fx< i 0)
                 (and (char=? (string-ref string (fx+ origin i))
                              (string-ref suffix i))
                      (loop (fx- i 1)))))))))

(define-primitive (string-prefix-strip prefix string)
  (and (string-prefix? prefix string)
       (substring string (string-length prefix) (string-length string))))

(define-primitive (string-suffix-strip suffix string)
  (and (string-suffix? suffix string)
       (substring string 0 (fx- (string-length string) (string-length suffix)))))

(define-primitive
  (string-split-at-char
   (string    string)
   (delimiter char)
   (tail      object '())
   (start     (index-range-incl 0 (string-length string)) 0)
   (end       (index-range-incl start (string-length string)) (string-length string)))

  (let loop ((lo end) (hi end) (lst tail))
    (if (fx< start lo)
        (let* ((lo-1 (fx- lo 1))
               (c (string-ref string lo-1)))
          (if (char=? c delimiter)
              (loop lo-1
                    lo-1
                    (cons (substring string lo hi) lst))
              (loop lo-1
                    hi
                    lst)))
        (cons (substring string lo hi) lst))))

(define-primitive
  (string-split-at-char-reversed
   (string    string)
   (delimiter char)
   (tail      object '())
   (start     (index-range-incl 0 (string-length string)) 0)
   (end       (index-range-incl start (string-length string)) (string-length string)))

  (let loop ((lo start) (hi start) (lst tail))
    (if (fx< hi end)
        (let* ((c (string-ref string hi))
               (hi+1 (fx+ hi 1)))
          (if (char=? c delimiter)
              (loop hi+1
                    hi+1
                    (cons (substring string lo hi) lst))
              (loop lo
                    hi+1
                    lst)))
        (cons (substring string lo hi) lst))))

;;;----------------------------------------------------------------------------

;; UTF-8 encoding and decoding

(implement-library-type-invalid-utf8-encoding-exception)

(define-prim (##raise-invalid-utf8-encoding-exception proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   #f
   #f
   #f
   (lambda (procedure arguments dummy1 dummy2 dummy3)
     (macro-raise
      (macro-make-invalid-utf8-encoding-exception
       procedure
       arguments)))))

(define-prim (##string->utf8-length
              str
              #!optional
              (start 0)
              (end (##string-length str)))

  (include "~~lib/gambit/prim/prim#.scm") ;; map fx+ to ##fx+, etc

  (let loop ((i start)
             (len 0))
    (if (fx< i end)
        (let ((c (char->integer (string-ref str i))))
          (cond ((fx<= c #x7f)
                 ;; 1 byte encoding (ASCII)
                 (loop (fx+ i 1)
                       (fx+ len 1)))
                ((fx<= c #x7ff)
                 ;; 2 byte encoding
                 (loop (fx+ i 1)
                       (fx+ len 2)))
                ((fx<= c #xffff)
                 ;; 3 byte encoding
                 (loop (fx+ i 1)
                       (fx+ len 3)))
                (else
                 ;; 4 byte encoding
                 (loop (fx+ i 1)
                       (fx+ len 4)))))
        len)))

(define-prim (##string->utf8
              str
              #!optional
              (start 0)
              (end (##string-length str)))

  (include "~~lib/gambit/prim/prim#.scm") ;; map fx+ to ##fx+, etc

  (let* ((len (##string->utf8-length str start end))
         (result (make-u8vector len)))
    (if (fx= len (fx- end start))
        (let loop1 ((i 0))
          (if (fx< i len)
              (begin
                (u8vector-set!
                 result
                 i
                 (char->integer
                  (string-ref str (fx+ start i))))
                (loop1 (fx+ i 1)))
              result))
        (let loop2 ((i start)
                    (j 0))
          (if (and (fx< i end)
                   (fx< j len)) ;; account for str mutation by other thread
              (let ((c (char->integer (string-ref str i))))
                (cond ((fx<= c #x7f)
                       ;; 1 byte encoding (ASCII)
                       (u8vector-set! result j c)
                       (loop2 (fx+ i 1)
                              (fx+ j 1)))
                      ((fx<= c #x7ff)
                       ;; 2 byte encoding
                       (u8vector-set!
                        result
                        j
                        (fx+ #xc0 (fxarithmetic-shift-right c 6)))
                       (u8vector-set!
                        result
                        (fx+ j 1)
                        (fx+ #x80 (fxand #x3f c)))
                       (loop2 (fx+ i 1)
                              (fx+ j 2)))
                      ((fx<= c #xffff)
                       ;; 3 byte encoding
                       (u8vector-set!
                        result
                        j
                        (fx+ #xe0 (fxarithmetic-shift-right c 12)))
                       (u8vector-set!
                        result
                        (fx+ j 1)
                        (fx+ #x80 (fxand #x3f (fxarithmetic-shift-right c 6))))
                       (u8vector-set!
                        result
                        (fx+ j 2)
                        (fx+ #x80 (fxand #x3f c)))
                       (loop2 (fx+ i 1)
                              (fx+ j 3)))
                      (else
                       ;; 4 byte encoding
                       (u8vector-set!
                        result
                        j
                        (fx+ #xf0 (fxarithmetic-shift-right c 18)))
                       (u8vector-set!
                        result
                        (fx+ j 1)
                        (fx+ #x80 (fxand #x3f (fxarithmetic-shift-right c 12))))
                       (u8vector-set!
                        result
                        (fx+ j 2)
                        (fx+ #x80 (fxand #x3f (fxarithmetic-shift-right c 6))))
                       (u8vector-set!
                        result
                        (fx+ j 3)
                        (fx+ #x80 (fxand #x3f c)))
                       (loop2 (fx+ i 1)
                              (fx+ j 4)))))
              result)))))


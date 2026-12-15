(define (string->keyword-object str)
  (##string->keyword str))

(define (keyword-object->string key)
  (##keyword->string key))

(define (keyword-object? obj)
  (##keyword? obj))

(define (keyword-object-interned? key)
  (##keyword-interned? key))

(define false-object #f)

(define (false-object? obj)
  (eq? obj false-object))

(define absent-object (macro-absent-obj))

(define (absent-object? obj)
  (eq? obj absent-object))

(define unused-object (macro-unused-obj))

(define (unused-object? obj)
  (eq? obj unused-object))

(define deleted-object (macro-deleted-obj))

(define (deleted-object? obj)
  (eq? obj deleted-object))

(define void-object (##void))

(define (void-object? obj)
  (eq? obj void-object))

(define (unbound1-object? obj)
  (eq? obj (macro-unbound1-obj)))

(define (unbound2-object? obj)
  (eq? obj (macro-unbound2-obj)))

(define end-of-file-object #!eof)

(define (end-of-file-object? obj)
  (eq? obj end-of-file-object))

(define optional-object #!optional)

(define (optional-object? obj)
  (eq? obj optional-object))

(define key-object #!key)

(define (key-object? obj)
  (eq? obj key-object))

(define rest-object #!rest)

(define (rest-object? obj)
  (eq? obj rest-object))

;(define body-object #!body)
;;
;(define (body-object? obj)
;;  (eq? obj body-object))

(define (symbol-object? obj)
  (symbol? obj))

(define (symbol-object-interned? sym)
  (##symbol-interned? sym))

(define (box-object? obj)
  (##box? obj))

(define (box-object obj)
  (##box obj))

(define (unbox-object box)
  (##unbox box))

(define (set-box-object! box val)
  (##set-box! box val))

(define (structure-object? obj)
  (##structure? obj))

(define (structure->list obj)
  (let ((len (##structure-length obj)))
    (let loop ((i (- len 1)) (lst '()))
      (if (< i 0)
          lst
          (loop (- i 1)
                (cons (##unchecked-structure-ref obj i #f #f) lst))))))

(define (open-input-file* path)
  (##open-file-generic
   (macro-direction-in)
   #f
   (lambda (port . resolved-path) (if (input-port? port) port #f))
   open-input-file
   path))

(define (open-input-file*-preserving-case path)
  (parameterize ((current-readtable
                  (readtable-keywords-allowed?-set
                   (readtable-case-conversion?-set
                    (##make-standard-readtable)
                    #f)
                   #t)))
    (open-input-file* path)))

(define (open-output-file-preserving-case path)
  (parameterize ((current-readtable
                  (readtable-keywords-allowed?-set
                   (readtable-case-conversion?-set
                    (##make-standard-readtable)
                    #f)
                   #t)))
    (open-output-file path)))

(define (pp-expression expr port)
  (pp expr port))

(define (write-returning-len obj port)
  (##namespace ("" with-output-to-string))
  (let ((str (with-output-to-string '() (lambda () (write obj)))))
    (display str port)
    (string-length str)))

(define (write-returning-len-without-read-macros obj port)

  (define (readtable-without-read-macros)
    (include "~~lib/_gambit#.scm")
    (let ((rt (##make-standard-readtable)))
      (macro-readtable-quote-keyword-set! rt #f)
      (macro-readtable-quasiquote-keyword-set! rt #f)
      (macro-readtable-unquote-keyword-set! rt #f)
      (macro-readtable-unquote-splicing-keyword-set! rt #f)
      (macro-readtable-sharp-quote-keyword-set! rt #f)
      (macro-readtable-sharp-quasiquote-keyword-set! rt #f)
      (macro-readtable-sharp-unquote-keyword-set! rt #f)
      (macro-readtable-sharp-unquote-splicing-keyword-set! rt #f)
      (macro-readtable-sharp-num-keyword-set! rt #f)
      (macro-readtable-sharp-seq-keyword-set! rt #f)
      rt))

  (##namespace ("" with-output-to-string))

  (let ((str
         (with-output-to-string
           (list readtable: (readtable-without-read-macros))
           (lambda ()
             (write obj)))))
    (display str port)
    (string-length str)))

(define (display-returning-len obj port)
  (##namespace ("" with-output-to-string))
  (let ((str (with-output-to-string '() (lambda () (display obj)))))
    (display str port)
    (string-length str)))

(define (write-word w port)
  (write-char (integer->char (quotient w 256)) port)
  (write-char (integer->char (modulo w 256)) port))

(define (character->unicode c)
  (char->integer c))

(define (unicode->character n)
  (integer->char n))


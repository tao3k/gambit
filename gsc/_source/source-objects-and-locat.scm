;;;----------------------------------------------------------------------------
;;
;; Source code manipulation module:
;; -------------------------------

;; This module contains procedures to manipulate source code
;; representations read in from Scheme source files.

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; A readenv structure maintains the "read environment" throughout the
;; reading of a Scheme datum.  It includes the port from which to read,
;; the readtable, the wrap and unwrap procedures, and the position
;; where the currently being read datum started.

(define (**make-readenv port readtable error-proc wrapper unwrapper)
  (vector port readtable error-proc wrapper unwrapper 0 0 0 0))

(define (**readenv-port re)              (vector-ref re 0))
(define (**readenv-readtable re)         (vector-ref re 1))
(define (**readenv-error-proc re)        (vector-ref re 2))
(define (**readenv-wrap re x)            ((vector-ref re 3) re x))
(define (**readenv-unwrap re x)          ((vector-ref re 4) re x))
(define (**readenv-filepos re)           (vector-ref re 5))
(define (**readenv-filepos-set! re pos)  (vector-set! re 5 pos))
(define (**readenv-line-count re)        (vector-ref re 6))
(define (**readenv-line-count-set! re x) (vector-set! re 6 x))
(define (**readenv-char-count re)        (vector-ref re 7))
(define (**readenv-char-count-set! re x) (vector-set! re 7 x))
(define (**readenv-line-start re)        (vector-ref re 8))
(define (**readenv-line-start-set! re x) (vector-set! re 8 x))

(define (**readenv-current-filepos re)
  (let* ((line
          (**readenv-line-count re))
         (char-count
          (**readenv-char-count re))
         (char
          (- char-count
             (**readenv-line-start re))))
    (**make-filepos line char char-count)))

(define (**readenv-previous-filepos re offset)
  (let* ((line
          (**readenv-line-count re))
         (char-count
          (- (**readenv-char-count re) offset))
         (char
          (- char-count
             (**readenv-line-start re))))
    (**make-filepos line char char-count)))

(define (**peek-next-char-or-eof re) ; possibly returns end-of-file
  (peek-char (**readenv-port re)))

(define (**read-next-char-or-eof re) ; possibly returns end-of-file
  (let ((c (read-char (**readenv-port re))))
    (if (char? c)
      (let ((char-count (+ (**readenv-char-count re) 1)))
        (**readenv-char-count-set! re char-count)
        (if (char=? c #\newline)
          (begin
            (**readenv-line-start-set! re char-count)
            (**readenv-line-count-set! re
              (+ (**readenv-line-count re) 1))))))
    c))

(define (**make-filepos line char char-count)
  (if (and (< line (max-lines))
           (not (< (max-fixnum32-div-max-lines) char)))
    (+ line (* char (max-lines)))
    (- char-count)))

(define (**filepos-line filepos)
  (if (< filepos 0)
    0
    (modulo filepos (max-lines))))

(define (**filepos-col filepos)
  (if (< filepos 0)
    (- filepos)
    (quotient filepos (max-lines))))

(define (**readenv-open filename)

  (define (error-proc re msg . args)
    (apply compiler-user-error
           (cons (re->locat re filename)
                 (cons msg
                       args))))

  (define (wrapper re x)
    (make-source x (re->locat re filename)))

  (define (unwrapper re x)
    (source-code x))

  (let ((port (open-input-file filename)))
    (**make-readenv port
                    **main-readtable
                    error-proc
                    wrapper
                    unwrapper)))

(define (**readenv-close re)
  (close-input-port (**readenv-port re)))

(define (false-obj)
  false-object)

(define (**string-concatenate lst)
  (let loop1 ((n 0) (x lst) (y '()))
    (if (pair? x)
      (let ((s (car x)))
        (loop1 (+ n (string-length s)) (cdr x) (cons s y)))
      (let ((result (make-string n #\space)))
        (let loop2 ((k (- n 1)) (y y))
          (if (pair? y)
            (let ((s (car y)))
              (let loop3 ((i k) (j (- (string-length s) 1)))
                (if (not (< j 0))
                  (begin
                    (string-set! result i (string-ref s j))
                    (loop3 (- i 1) (- j 1)))
                  (loop2 i (cdr y)))))
            result))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; Symbol "canonicalization".

(define (string->canonical-symbol str)
  (let ((new-str (string-append str "")))
    (if **main-readtable
      (**readtable-string-convert-case! **main-readtable new-str))
    (string->symbol new-str)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; 'location' manipulation

(define (re->locat re filename)
  (vector filename (**readenv-filepos re)))

(define (expr->locat expr source)
  (vector source expr))

(define (locat-show prefix loc port)
  (if loc

      (let ((filename (##container->path (##locat-container loc)))
            (filepos (**locat-start-position loc)))
        (if (string? filename) ; file?
            (let ((str (format-filepos filename filepos #t)))
              (if str
                  (begin
                    (display prefix port)
                    (display str port))
                  (let ((line (+ (**filepos-line filepos) 1))
                        (col (+ (**filepos-col filepos) 1))
                        (filename*
                         (if (string? filename)
                             (path-expand filename)
                             filename)))
                    (display prefix port)
                    (write filename* port)
                    (display "@" port)
                    (display line port)
                    (display "." port)
                    (display col port))))
            (let ((source (vector-ref loc 0))
                  (expr (vector-ref loc 1)))
              (display prefix port)
              (display "EXPRESSION " port)
              (write expr port)
              (if source
                  (locat-show " " (source-locat source) port)))))))

(define (locat-filename-and-line loc)
  (if loc
      (let* ((container (##locat-container loc))
             (path (##container->path container)))
        (if path
            (let* ((position (**locat-start-position loc))
                   (filepos (##position->filepos position))
                   (line (+ (**filepos-line filepos) 1)))
              (cons path line))
            (cons "" 1)))
      (cons "" 1)))

(define (locat-filename loc)
  (car (locat-filename-and-line loc)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -
;;
;; 'source' manipulation

;; (expression->source expr source) returns the source that represent
;; the Scheme expression 'expr' and is related to the source 'source'
;; (#f if no relation).

(define (expression->source expr source)

  (define (expr->source x)
    (make-source (cond ((pair? x)
                        (list-convert x))
                       ((box-object? x)
                        (box-object (expr->source (unbox-object x))))
                       ((vector-object? x)
                        (vector-convert x))
                       (else
                        x))
                 (expr->locat x source)))

  (define (list-convert l)
    (cons (expr->source (car l))
          (list-tail-convert (cdr l))))

  (define (list-tail-convert l)
    (cond ((pair? l)
           (if (quoting-form? l) ; so that macros which generate quoting-forms
             (expr->source l)    ; at the tail of a list work properly
             (cons (expr->source (car l))
                   (list-tail-convert (cdr l)))))
          ((null? l)
           '())
          (else
           (expr->source l))))

  (define (quoting-form? x)
    (let ((first (car x))
          (rest (cdr x)))
      (and (pair? rest)
           (null? (cdr rest))
           (or (eq? first quote-sym)
               (eq? first quasiquote-sym)
               (eq? first unquote-sym)
               (eq? first unquote-splicing-sym)))))

  (define (vector-convert v)
    (let* ((len (vector-length v))
           (x (make-vector len)))
      (let loop ((i (- len 1)))
        (if (>= i 0)
          (begin
            (vector-set! x i (expr->source (vector-ref v i)))
            (loop (- i 1)))))
      x))

  (expr->source expr))

;; (source->expression source) returns the Scheme expression represented by the
;; source 'source'.  Note that every call with the same argument returns a
;; different (i.e. non eq?) expression.  The implementation can handle cycles
;; and shared structure.

(define (source->expression source)
  (let ((visited (make-table 'test: eq?)))

    (define (share x)
      (table-ref visited x #f))

    (define (convert-pair p)
      (or (share p)
          (let ((new-p (cons #f #f)))
            (table-set! visited p new-p)
            (set-car! new-p (convert (car p)))
            (set-cdr! new-p (convert-list (cdr p)))
            new-p)))

    (define (convert-list lst)
      (cond ((pair? lst)
             (convert-pair lst))
            ((null? lst)
             '())
            (else
             (convert lst))))

    (define (convert-vector v)
      (or (share v)
          (let* ((len (vector-length v))
                 (new-v (make-vector len)))
            (table-set! visited v new-v)
            (let loop ((i (- len 1)))
              (if (< i 0)
                  new-v
                  (begin
                    (vector-set! new-v i (convert (vector-ref v i)))
                    (loop (- i 1))))))))

    (define (convert-box b)
      (or (share b)
          (let ((new-b (box-object #f)))
            (table-set! visited b new-b)
            (set-box-object! new-b (convert (unbox-object b)))
            new-b)))

    (define (convert source)
      (let ((code (source-code source)))
        (cond ((pair? code)
               (convert-list code))
              ((vector-object? code)
               (convert-vector code))
              ((box-object? code)
               (convert-box code))
              (else
               code))))

    (convert source)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; (include-expr->source source info-port) returns a list of the
;; source representation for each of the expressions contained in the
;; specified file.


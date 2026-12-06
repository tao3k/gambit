
(define (##six-type? x)
  (assq x ##six-types))

(define ##six-types
  '((scmobj . #f)))

(define-prim (##six-types-set! x)
  (set! ##six-types x))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; Setup the standard readtable.

(define (##make-standard-readtable #!optional (r7rs-syntax? #t))
  (let ((rt
         (macro-make-readtable
          #f ;; preserve case in symbols, character names, etc
          #t ;; keywords ending with ":" are allowed
          ##standard-escaped-char-table
          (if r7rs-syntax?
              ##standard-named-char-table
              (##cddr ##standard-named-char-table))
          ##standard-sharp-bang-table
          (##make-chartable #f) ;; all chars are non-delimiters
          (##make-chartable ##read-number/keyword/symbol)
          (##make-chartable ##read-sharp-other)
          #f                 ;; max-unescaped-char
          #t                 ;; escape-ctrl-chars?
          'default           ;; sharing-allowed?
          #f                 ;; eval-allowed?
          #f                 ;; write-extended-read-macros?
          #f                 ;; write-cdr-read-macros?
          (##greatest-fixnum);; max-write-level
          (##greatest-fixnum);; max-write-length
          ##standard-pretty-print-formats
          'quote             ;; quote-keyword
          'quasiquote        ;; quasiquote-keyword
          'unquote           ;; unquote-keyword
          'unquote-splicing  ;; unquote-splicing-keyword
          'syntax            ;; sharp-quote-keyword
          'quasisyntax       ;; sharp-quasiquote-keyword
          'unsyntax          ;; sharp-unquote-keyword
          'unsyntax-splicing ;; sharp-unquote-splicing-keyword
          'serial-number->object ;; sharp-num-keyword
          'repl-result-history-ref ;; sharp-seq-keyword
          #f                 ;; paren-handler
          #f                 ;; bracket-handler
          #f                 ;; brace-handler
          #f                 ;; angle-handler
          #f                 ;; start-syntax
          ##six-type?        ;; six-type?
          #t                 ;; r6rs-compatible-read?
          #t                 ;; r6rs-compatible-write?
          r7rs-syntax?       ;; r7rs-compatible-read?
          r7rs-syntax?       ;; r7rs-compatible-write?
          'multiline         ;; here-strings-allowed?
          #t                 ;; dot-at-head-of-list-allowed?
          #f                 ;; comment-handler
          #f                 ;; foreign-write-handler-table
          )))

    (##readtable-setup-for-standard-level! rt)

    ;; setup control characters

    (let loop ((i 31))
      (if (not (< i 0))
          (begin
            (##readtable-char-class-set!
             rt
             (UCS-4->character i)
             #t
             ##read-illegal)
            (loop (- i 1)))))

    ;; setup whitespace characters

    (##readtable-char-class-set! rt #\space    #t ##read-whitespace)
    (##readtable-char-class-set! rt #\linefeed #t ##read-whitespace)
    (##readtable-char-class-set! rt #\return   #t ##read-whitespace)
    (##readtable-char-class-set! rt #\tab      #t ##read-whitespace)
    (##readtable-char-class-set! rt #\page     #t ##read-whitespace)

    ;; setup handlers for non-whitespace delimiters

    (##readtable-char-class-set! rt #\; #t ##read-single-line-comment)

    (##readtable-char-class-set! rt #\" #t ##read-escaped-string)
    (##readtable-char-class-set! rt #\| #t ##read-number/keyword/symbol)

    (##readtable-char-class-set! rt #\' #t ##read-quotation)
    (##readtable-char-class-set! rt #\` #t ##read-quotation)
    (##readtable-char-class-set! rt #\, #t ##read-quotation)

    (##readtable-char-class-set! rt #\( #t ##read-list)
    (##readtable-char-class-set! rt #\) #t ##read-none)

    (##readtable-char-class-set! rt #\[ #t ##read-vector-or-list)
    (##readtable-char-class-set! rt #\] #t ##read-none)

    (##readtable-char-class-set! rt #\{ #t ##read-other)
    (##readtable-char-class-set! rt #\} #t ##read-none)

    (##readtable-char-class-set! rt #\\ #t ##read-six)

    ;; setup handlers for "#" and "." (these are NOT delimiters)

    (##readtable-char-class-set! rt #\# #f ##read-sharp)
    (##readtable-char-class-set! rt #\. #f ##read-dot)

    ;; setup handlers for sharp read-macros

    (let loop ((i 57))
      (if (not (< i 48))
          (begin
            (##readtable-char-sharp-handler-set!
             rt
             (UCS-4->character i)
             ##read-sharp-digit)
            (loop (- i 1)))))

    (##readtable-char-sharp-handler-set! rt #\( ##read-sharp-vector)
    (##readtable-char-sharp-handler-set! rt #\\ ##read-sharp-char)
    (##readtable-char-sharp-handler-set! rt #\| ##read-sharp-comment)
    (##readtable-char-sharp-handler-set! rt #\! ##read-sharp-bang)
    (##readtable-char-sharp-handler-set! rt #\# ##read-sharp-keyword/symbol)
    (##readtable-char-sharp-handler-set! rt #\% ##read-sharp-keyword/symbol)
    (##readtable-char-sharp-handler-set! rt #\: ##read-sharp-colon)
    (##readtable-char-sharp-handler-set! rt #\; ##read-sharp-semicolon)
    (##readtable-char-sharp-handler-set! rt #\' ##read-sharp-quotation)
    (##readtable-char-sharp-handler-set! rt #\` ##read-sharp-quotation)
    (##readtable-char-sharp-handler-set! rt #\, ##read-sharp-quotation)
    (##readtable-char-sharp-handler-set! rt #\& ##read-sharp-ampersand)
    (##readtable-char-sharp-handler-set! rt #\< ##read-sharp-less)

    (cond-expand
     (enable-sharp-dot
      (##readtable-char-sharp-handler-set! rt #\. ##read-sharp-dot))
     (else
      #f))

    rt))

;;;----------------------------------------------------------------------------

(define ##main-readtable
  (let ((rt (##make-standard-readtable)))

    (macro-case-target

     ((C)
      ;; Setup readtable according to program's script line.
      (let* ((program-script-line
              (##vector-ref ##program-descr 2))
             (language-and-tail
              (##extract-language-and-tail program-script-line)))
        (if language-and-tail
            (let ((language (##car language-and-tail)))
              (##readtable-setup-for-language! rt language)
              (##main-set! (##start-main language))))))

     (else))

    rt))

(define-prim (##main-readtable-set! x)
  (set! ##main-readtable x))

(define main ;; predefine main procedure so scripts don't have to
  (##first-argument
   (lambda args 0)))

(define-prim (##start-main language)

  (define (call-main args)
    (##apply-with-procedure-check main args))

  (cond ((macro-language-srfi-22? language)
         (lambda ()
           (let ((status (call-main (##list (##command-args)))))
             (if (##fixnum? status)
                 (##exit status)
                 (##exit-abruptly)))))
        (else
         (lambda ()
           (call-main (##command-args))
           (##exit)))))

;;;============================================================================


(define (##read-sharp-comment re next start-pos)
  (let ((old-pos (macro-readenv-filepos re)))
    (macro-readenv-filepos-set! re start-pos) ;; in case error in comment
    (macro-read-next-char-or-eof re) ;; skip char after #\#
    (##skip-extended-comment re #\# next next #\#)
    (macro-readenv-filepos-set! re old-pos) ;; restore pos
    (##read-datum-or-label-or-none-or-dot re))) ;; read what follows comment

(define (##case-conversion-set! re val)
  (macro-readenv-case-conversion?-set! re val))

(define (##read-script-line re prefix)
  (let* ((rest-of-line
          (##read-line (macro-readenv-port re) #\newline #f (##greatest-fixnum)))
         (script-line
          (string-append prefix (if (string? rest-of-line) rest-of-line "")))
         (language-and-tail
          (##extract-language-and-tail script-line)))
    (if language-and-tail
        (let ((language (##car language-and-tail)))
          (##readtable-setup-for-language!
           (macro-readenv-readtable re)
           language)))
    (macro-readenv-script-line-set! re script-line)))

(define (##read-sharp-bang re next start-pos)
  (let ((old-pos (macro-readenv-filepos re)))

    (define (ignore)
      (macro-readenv-filepos-set! re old-pos) ;; restore pos
      (##read-datum-or-label-or-none-or-dot re))

    (macro-read-next-char-or-eof re) ;; skip char after #\#
    (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
    (let ((name (##build-delimited-string re #\space 0)))
      (cond ((##string=? name "fold-case")
             (##case-conversion-set! re #t)
             (ignore))
            ((##string=? name "no-fold-case")
             (##case-conversion-set! re #f)
             (ignore))
            (else
             (let ((x
                    (##read-assoc-string=?
                     re
                     name
                     (macro-readtable-sharp-bang-table
                      (macro-readenv-readtable re)))))
               (cond (x
                      (macro-readenv-wrap re (cdr x)))
                     ((and (eq? (macro-readenv-script-line re) #t) ;; script allowed?
                           (eqv? start-pos 0)) ;; at start of file
                      (##read-script-line re name)
                      (##script-marker))
                     (else
                      (##raise-datum-parsing-exception 'invalid-sharp-bang-name re name)
                      (ignore))))))))) ;; skip error

(define (##read-sharp-keyword/symbol re next start-pos)
  (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
  (let ((str (##build-delimited-string re #\# 1)))
    (let ((sharp-seq-keyword
           (macro-readtable-sharp-seq-keyword
            (macro-readenv-readtable re))))
      (or (and sharp-seq-keyword
               (let ((n (string-length str)))
                 (let loop ((i 0))
                   (cond ((>= i n)
                          (##wrap-op1* re
                                       start-pos
                                       sharp-seq-keyword
                                       (- n 1)))
                         ((char=? #\# (string-ref str i))
                          (loop (+ i 1)))
                         (else
                          #f)))))
          (let ((obj (##string->number/keyword/symbol re str #t)))
            (macro-readenv-wrap re obj))))))

(define (##read-sharp-colon re next start-pos)
  (let ((old-pos (macro-readenv-filepos re)))
    (macro-read-next-char-or-eof re) ;; skip char after #\#
    (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
    (let ((next (macro-peek-next-char-or-eof re)))
      (if (or (not (char? next))
              (##readtable-char-delimiter? (macro-readenv-readtable re) next))
          (begin
            (##raise-datum-parsing-exception 'invalid-token re)
            (macro-readenv-filepos-set! re old-pos) ;; restore pos
            (##read-datum-or-label-or-none-or-dot re)) ;; skip error
          (begin
            (macro-read-next-char-or-eof re) ;; skip char after #\:
            (let ((obj (##build-delimited-number/keyword/symbol re next #f)))
              (macro-readenv-wrap re obj)))))))

(define (##read-sharp-semicolon re next start-pos)
  (let ((old-pos (macro-readenv-filepos re)))
    (macro-read-next-char-or-eof re) ;; skip char after #\#
    (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
    (let ((obj (##read-datum-or-label re)))
      (if (##label-marker? obj)
          (##label-marker-fixup-handler-add!
           re
           obj
           (lambda (resolved-obj)
             #f)))
      (macro-readenv-filepos-set! re old-pos) ;; restore pos
      (##read-datum-or-label-or-none-or-dot re)))) ;; read what follows comment

(define (##read-sharp-quotation re next start-pos)
  (let ((old-pos (macro-readenv-filepos re)))
    (macro-read-next-char-or-eof re) ;; skip #\' or #\` or #\,
    (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
    (let ((keyword
           (cond ((eqv? next #\,)
                  (let ((after-comma (macro-peek-next-char-or-eof re)))
                    (if (eqv? after-comma #\@)
                        (begin
                          (macro-read-next-char-or-eof re) ;; skip #\@
                          (macro-readtable-sharp-unquote-splicing-keyword
                           (macro-readenv-readtable re)))
                        (macro-readtable-sharp-unquote-keyword
                         (macro-readenv-readtable re)))))
                 ((eqv? next #\`)
                  (macro-readtable-sharp-quasiquote-keyword
                   (macro-readenv-readtable re)))
                 (else
                  (macro-readtable-sharp-quote-keyword
                   (macro-readenv-readtable re))))))
      (##build-read-macro re start-pos old-pos keyword))))

(define (##read-sharp-ampersand re next start-pos)
  (macro-read-next-char-or-eof re) ;; skip char after #\#
  (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
  (let ((obj (##read-datum-or-label re)))
    (macro-readenv-filepos-set! re start-pos) ;; set pos to start of datum
    (let ((b (box obj)))
      (if (##label-marker? obj)
          (##label-marker-fixup-handler-add!
           re
           obj
           (lambda (resolved-obj)
             (set-box! b resolved-obj))))
      (macro-readenv-wrap re b))))

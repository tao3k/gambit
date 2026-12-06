
;; (##read-datum-or-label-or-none-or-dot re) attempts to read a datum
;; in the read environment "re", skipping all whitespace and comments
;; in the process.  The "filepos" field of the read environment
;; indicates the position where the enclosing datum starts (e.g. list
;; or vector).  If a datum is read it is returned (wrapped if the read
;; environment asks for it); if a label reference is read (i.e. "#n#")
;; a "label-marker" is returned; if a lone dot is read the "dot-marker"
;; is returned; if the end-of-file is reached or no datum can be read
;; the "none-marker" is returned.  The read environment's "filepos"
;; field is only modified if a datum was read, in which case it is the
;; position where the datum starts.

(define (##read-datum-or-label-or-none-or-dot re)
  (let ((next (macro-peek-next-char-or-eof re)))
    (if (char? next)
        ((##readtable-char-handler (macro-readenv-readtable re) next) re next)
        (##none-marker))))

;; Special objects returned by ##read-datum-or-label-or-none-or-dot.

(define (##script-marker) '#(script)) ;; indicates a script
(define (##none-marker) '#(none))     ;; indicates no following datum
(define (##dot-marker) '#(dot))       ;; indicates an isolated dot
(define ##label-marker-tag '#(label)) ;; indicates a label of the form "#n#"

(define (##label-marker? obj)
  (and (vector? obj)
       (< 0 (vector-length obj))
       (eq? (vector-ref obj 0) ##label-marker-tag)))

(define (##label-marker-enter! re n)
  (let ((labels (macro-readenv-labels re)))
    (or (##table-ref labels n #f)
        (let ((lm (vector ##label-marker-tag #f '())))
          (##table-set! labels n lm)
          lm))))

(define (##label-marker-reference re n)
  (let* ((lm (##label-marker-enter! re n))
         (handlers (vector-ref lm 2)))
    (if handlers
        lm
        (macro-readenv-wrap re (vector-ref lm 1)))))

(define (##label-marker-fixup-handler-add! re lm handler)
  (let ((handlers (vector-ref lm 2)))
    (if handlers
        (vector-set!
         lm
         2
         (vector handler
                 (macro-readenv-wrapper re)
                 (macro-readenv-filepos re)
                 handlers))
        (handler (macro-readenv-wrap re (vector-ref lm 1))))))

(define (##label-marker-define re n obj)
  (let* ((lm (##label-marker-enter! re n))
         (handlers (vector-ref lm 2)))
    (if handlers
        (begin
          (vector-set! lm 1 obj)
          (vector-set! lm 2 #f)
          (##label-marker-fixup! re handlers obj))
        (##raise-datum-parsing-exception 'duplicate-label-definition re n))))

(define (##label-marker-fixup! re handlers obj)
  (let loop ((lst handlers))
    (if (vector? lst)
        (let* ((handler (vector-ref lst 0))
               (wrapper (vector-ref lst 1))
               (filepos (vector-ref lst 2))
               (old-wrapper (macro-readenv-wrapper re))
               (old-filepos (macro-readenv-filepos re)))
          (macro-readenv-wrapper-set! re wrapper)
          (macro-readenv-filepos-set! re filepos)
          (handler (macro-readenv-wrap re obj))
          (macro-readenv-wrapper-set! re old-wrapper)
          (macro-readenv-filepos-set! re old-filepos)
          (loop (vector-ref lst 3))))))

(define (##read-check-labels! re)
  (##table-for-each
   (lambda (n lm)
     (let ((handlers (vector-ref lm 2)))
       (if handlers
           (begin
             (##label-marker-fixup! re handlers (##void))
             (##raise-datum-parsing-exception
              'missing-label-definition
              re
              n)))))
   (macro-readenv-labels re)))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; Procedure to read a list of datums (possibly an improper list).

(define (##build-list re allow-improper? start-pos close)
  (let ((obj
         (if (macro-readtable-dot-at-head-of-list-allowed?
              (macro-readenv-readtable re))
             (##read-datum-or-label-or-none-or-dot re)
             (##read-datum-or-label-or-none re))))
    (if (eq? obj (##none-marker))
        (begin
          (##read-next-char-expecting re close)
          '())
        (begin
          (macro-readenv-filepos-set! re start-pos) ;; restore pos
          (let ((lst
                 (cons (if (eq? obj (##dot-marker))
                           (macro-readenv-wrap re '|.|)
                           obj)
                       '())))
            (if (##label-marker? obj)
                (##label-marker-fixup-handler-add!
                 re
                 obj
                 (lambda (resolved-obj)
                   (set-car! lst resolved-obj))))
            (let loop ((end lst))
              (let ((obj
                     (if allow-improper?
                         (##read-datum-or-label-or-none-or-dot re)
                         (##read-datum-or-label-or-none re))))
                (cond ((eq? obj (##none-marker))
                       (##read-next-char-expecting re close)
                       lst)
                      ((eq? obj (##dot-marker))
                       (let ((obj (##read-datum-or-label re)))
                         (macro-readenv-filepos-set! re start-pos) ;; restore pos
                         (set-cdr! end obj)
                         (if (##label-marker? obj)
                             (##label-marker-fixup-handler-add!
                              re
                              obj
                              (lambda (resolved-obj)
                                (set-cdr! end resolved-obj))))
                         (let ((x (##read-datum-or-label-or-none re))) ;; skip whitespace!
                           (if (eq? x (##none-marker))
                               (##read-next-char-expecting re close)
                               (begin
                                 (macro-readenv-filepos-set! re start-pos) ;; restore pos
                                 (##raise-datum-parsing-exception 'incomplete-form re)))
                           lst)))
                      (else
                       (macro-readenv-filepos-set! re start-pos) ;; restore pos
                       (let ((tail (cons obj '())))
                         (if (##label-marker? obj)
                             (##label-marker-fixup-handler-add!
                              re
                              obj
                              (lambda (resolved-obj)
                                (set-car! tail resolved-obj))))
                         (set-cdr! end tail)
                         (loop tail)))))))))))

(define (##read-next-char-expecting re c) ;; only accepts c as the next char
  (let ((next (macro-peek-next-char-or-eof re)))
    (if (char? next)
        (if (char=? next c)
            (macro-read-next-char-or-eof re)
            (##raise-datum-parsing-exception 'incomplete-form re))
        (##raise-datum-parsing-exception 'incomplete-form-eof-reached re))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; Procedure to read a vector or byte vector.

(define (##build-vector re kind start-pos close)

  (define (exact-integer-check n lo hi)
    (and (integer? n)
         (exact? n)
         (in-integer-range? n lo hi)))

  (define (inexact-real-check n)
    (and (real? n)
         (not (exact? n))))

  (let loop ((i 0))
    (macro-readenv-filepos-set! re start-pos) ;; restore pos
    (let ((x (##read-datum-or-label-or-none re)))
      (if (eq? x (##none-marker))
          (begin
            (##read-next-char-expecting re close)
            (cond ((##eq? kind 'u8vector)
                   (make-u8vect i))
                  ((macro-if-s8vector (##eq? kind 's8vector) #f)
                   (make-s8vect i))
                  ((macro-if-u16vector (##eq? kind 'u16vector) #f)
                   (make-u16vect i))
                  ((macro-if-s16vector (##eq? kind 's16vector) #f)
                   (make-s16vect i))
                  ((macro-if-u32vector (##eq? kind 'u32vector) #f)
                   (make-u32vect i))
                  ((macro-if-s32vector (##eq? kind 's32vector) #f)
                   (make-s32vect i))
                  ((macro-if-u64vector (##eq? kind 'u64vector) #f)
                   (make-u64vect i))
                  ((macro-if-s64vector (##eq? kind 's64vector) #f)
                   (make-s64vect i))
                  ((macro-if-f32vector (##eq? kind 'f32vector) #f)
                   (make-f32vect i))
                  ((##eq? kind 'f64vector)
                   (make-f64vect i))
                  (else
                   (make-vector i))))
          (if (or (eq? kind 'deserialize)
                  (eq? kind 'vector))
              (let ((vect (loop (+ i 1))))
                (vector-set! vect i x)
                (if (and (##not (eq? kind 'deserialize))
                         (##label-marker? x))
                    (##label-marker-fixup-handler-add!
                     re;;;;;;;;;;;;;;;;;;;;;;;;
                     x
                     (lambda (resolved-obj)
                       (vector-set! vect i resolved-obj))))
                vect)
              (let ((ux
                     (and (not (##label-marker? x))
                          (macro-readenv-unwrap re x))))
                (cond
                 ((##eq? kind 'u8vector)
                  (if (exact-integer-check ux 0 255)
                      (let ((vect (loop (+ i 1))))
                        (u8vect-set! vect i ux)
                        vect)
                      (begin
                        (##raise-datum-parsing-exception 'u8-expected re)
                        (loop i))))
                 ((macro-if-s8vector (##eq? kind 's8vector) #f)
                  (if (exact-integer-check ux -128 127)
                      (let ((vect (loop (+ i 1))))
                        (s8vect-set! vect i ux)
                        vect)
                      (begin
                        (##raise-datum-parsing-exception 's8-expected re)
                        (loop i))))
                 ((macro-if-u16vector (##eq? kind 'u16vector) #f)
                  (if (exact-integer-check ux 0 65535)
                      (let ((vect (loop (+ i 1))))
                        (u16vect-set! vect i ux)
                        vect)
                      (begin
                        (##raise-datum-parsing-exception 'u16-expected re)
                        (loop i))))
                 ((macro-if-s16vector (##eq? kind 's16vector) #f)
                  (if (exact-integer-check ux -32768 32767)
                      (let ((vect (loop (+ i 1))))
                        (s16vect-set! vect i ux)
                        vect)
                      (begin
                        (##raise-datum-parsing-exception 's16-expected re)
                        (loop i))))
                 ((macro-if-u32vector (##eq? kind 'u32vector) #f)
                  (if (exact-integer-check ux 0 4294967295)
                      (let ((vect (loop (+ i 1))))
                        (u32vect-set! vect i ux)
                        vect)
                      (begin
                        (##raise-datum-parsing-exception 'u32-expected re)
                        (loop i))))
                 ((macro-if-s32vector (##eq? kind 's32vector) #f)
                  (if (exact-integer-check ux -2147483648 2147483647)
                      (let ((vect (loop (+ i 1))))
                        (s32vect-set! vect i ux)
                        vect)
                      (begin
                        (##raise-datum-parsing-exception 's32-expected re)
                        (loop i))))
                 ((macro-if-u64vector (##eq? kind 'u64vector) #f)
                  (if (exact-integer-check ux 0 18446744073709551615)
                      (let ((vect (loop (+ i 1))))
                        (u64vect-set! vect i ux)
                        vect)
                      (begin
                        (##raise-datum-parsing-exception 'u64-expected re)
                        (loop i))))
                 ((macro-if-s64vector (##eq? kind 's64vector) #f)
                  (if (exact-integer-check ux -9223372036854775808 9223372036854775807)
                      (let ((vect (loop (+ i 1))))
                        (s64vect-set! vect i ux)
                        vect)
                      (begin
                        (##raise-datum-parsing-exception 's64-expected re)
                        (loop i))))
                 ((macro-if-f32vector (##eq? kind 'f32vector) #f)
                  (if (inexact-real-check ux)
                      (let ((vect (loop (+ i 1))))
                        (f32vect-set! vect i ux)
                        vect)
                      (begin
                        (##raise-datum-parsing-exception 'inexact-real-expected re)
                        (loop i))))
                 ((##eq? kind 'f64vector)
                  (if (inexact-real-check ux)
                      (let ((vect (loop (+ i 1))))
                        (f64vect-set! vect i ux)
                        vect)
                      (begin
                        (##raise-datum-parsing-exception 'inexact-real-expected re)
                        (loop i)))))))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;;; Procedures to read delimited tokens.

(define (##build-delimited-string re c i)
  (let loop ((i i))
    (let ((next (macro-peek-next-char-or-eof re)))
      (if (or (not (char? next))
              (##readtable-char-delimiter? (macro-readenv-readtable re) next))
          (make-string i c)
          (begin
            (macro-read-next-char-or-eof re) ;; skip "next"
            (let ((s (loop (+ i 1))))
              (string-set! s i next)
              s))))))

(define (##build-delimited-number/keyword/symbol re c intern?)

  (define (string->sym str)
    (if intern?
        (string->symbol-object str)
        (string->uninterned-symbol-object str)))

  (define (string->key str)
    (if intern?
        (string->keyword-object str)
        (string->uninterned-keyword-object str)))

  (cond ((char=? c #\|)
         (let* ((str
                 (##build-escaped-string-up-to re #\|))
                (keywords-allowed?
                 (macro-readtable-keywords-allowed?
                  (macro-readenv-readtable re))))
           (if (and keywords-allowed?
                    (not (eq? keywords-allowed? 'prefix))
                    (eqv? (macro-peek-next-char-or-eof re) #\:))
               (begin
                 (macro-read-next-char-or-eof re) ;; skip #\:
                 (string->key str))
               (string->sym str))))
        ((and (char=? c #\:)
              (let ((keywords-allowed?
                     (macro-readtable-keywords-allowed?
                      (macro-readenv-readtable re))))
                (eq? keywords-allowed? 'prefix))
              (eqv? (macro-peek-next-char-or-eof re) #\|))
         (macro-read-next-char-or-eof re) ;; skip #\|
         (let ((str
                (##build-escaped-string-up-to re #\|)))
           (string->key str)))
        (else
         (##string->number/keyword/symbol
          re
          (##build-delimited-string re c 1)
          intern?))))

(define (##string->number/keyword/symbol re str intern?)

  (define (string->sym str)
    (if intern?
        (string->symbol-object str)
        (string->uninterned-symbol-object str)))

  (or (and intern?
           (or (macro-string->number-decimal-fast-path str)
               (##string->number-slow-path str 10)))
      (let ((str2
             (##convert-case
              (macro-readenv-case-conversion? re)
              str)))
        (or (##readtable-parse-keyword
             (macro-readenv-readtable re)
             str2
             intern?
             #t)
            (string->sym str2)))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

(define (##char-octal? c)
  (if (and (not (char<? c #\0)) (not (char<? #\7 c)))
      (- (character->UCS-4 c) (character->UCS-4 #\0))
      #f))

(define (##char-hexadecimal? c)
  (cond ((and (not (char<? c #\0)) (not (char<? #\9 c)))
         (- (character->UCS-4 c) (character->UCS-4 #\0)))
        ((and (not (char<? c #\a)) (not (char<? #\f c)))
         (- (character->UCS-4 c) (- (character->UCS-4 #\a) 10)))
        ((and (not (char<? c #\A)) (not (char<? #\F c)))
         (- (character->UCS-4 c) (- (character->UCS-4 #\A) 10)))
        (else
         #f)))

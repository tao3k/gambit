
(define ##list-max-head 8)

(define-prim (##list-max-head-set! x)
  (set! ##list-max-head x))

(define ##structure-max-head 8)

(define-prim (##structure-max-head-set! x)
  (set! ##structure-max-head x))

(define ##structure-max-field 8)

(define-prim (##structure-max-field-set! x)
  (set! ##structure-max-field x))

(define ##structure-indent 1)

(define-prim (##structure-indent-set! x)
  (set! ##structure-indent x))

(define ##standard-escaped-char-table
  '(
    (#\\     . #\\)
    (#\a     . #\x07)
    (#\b     . #\x08)
    (#\t     . #\x09)
    (#\n     . #\x0A)
    (#\v     . #\x0B)
    (#\f     . #\x0C)
    (#\r     . #\x0D)
    (#\space . #\space)
    (#\|     . #\|)
    (#\"     . #\")
    (#\'     . #\')
    (#\?     . #\?)
    ))

(define ##standard-named-char-table
  '(
    ("null"      . #\x00) ;; for R7RS compatibility (null and escape
    ("escape"    . #\x1B) ;; must be the two first in this list)
    ("newline"   . #\newline) ;; here to take precedence over linefeed
    ("space"     . #\space)
    ("nul"       . #\x00)
    ("alarm"     . #\x07)
    ("backspace" . #\x08)
    ("tab"       . #\x09)
    ("linefeed"  . #\x0A)
    ("vtab"      . #\x0B)
    ("page"      . #\x0C)
    ("return"    . #\x0D)
    ("esc"       . #\x1B)
    ("delete"    . #\x7F)
    ))

(define ##standard-sharp-bang-table
  '(
    ("eof"      . #!eof)
    ("void"     . #!void)
    ("unbound"  . #!unbound)
    ("unbound2" . #!unbound2)
    ("optional" . #!optional)
    ("rest"     . #!rest)
    ("key"      . #!key)
;;;    ("body"     . #!body)
    ))

;;;============================================================================

;; For compatibility between the interpreter and compiler, this section
;; must be the same as the corresponding section in the file
;; "gsc/_source.scm" (except that ## and ** are exchanged).

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; A chartable structure is a vector-like data structure which is
;; indexed using a character.

(define (##make-chartable default)
  (##declare (not interrupts-enabled))
  (let ((ct (make-vector 130 default)))
    (vector-set! ct 129 '())
    ct))

(define (##chartable-copy ct)
  (##declare (not interrupts-enabled))
  (let ((ct-copy (vector-copy ct)))
    (vector-set! ct-copy
                 129
                 (map (lambda (x) (cons (car x) (cdr x))) (vector-ref ct 129)))
    ct-copy))

(##define-macro (macro-chartable-ref ct c)
  `(let ((ct ,ct) (c ,c))
     (let ((i (character->UCS-4 c)))
       (if (< i 128)
           (vector-ref ct i)
           (##chartable-ref ct c)))))

(define (##chartable-ref ct c)
  (##declare (not interrupts-enabled))
  (let ((i (character->UCS-4 c)))
    (if (< i 128)
        (vector-ref ct i)
        (let ((x (assq i (vector-ref ct 129))))
          (if x
              (cdr x)
              (vector-ref ct 128))))))

(define (##chartable-set! ct c val)
  (##declare (not interrupts-enabled))
  (let ((i (character->UCS-4 c)))
    (if (< i 128)
        (vector-set! ct i val)
        (let ((x (assq i (vector-ref ct 129))))
          (if x
              (set-cdr! x val)
              (vector-set! ct 129 (cons (cons i val) (vector-ref ct 129))))))))

;;; - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

;; A readtable structure contains parsing information for the reader.
;; It indicates what action must be taken when a given character is
;; encountered.

(define (##readtable-char-delimiter? rt c)
  (##declare (not interrupts-enabled))
  (macro-chartable-ref (macro-readtable-char-delimiter?-table rt) c))

(define (##readtable-char-delimiter?-set! rt c delimiter?)
  (##declare (not interrupts-enabled))
  (##chartable-set! (macro-readtable-char-delimiter?-table rt) c delimiter?))

(define (##readtable-char-handler rt c)
  (##declare (not interrupts-enabled))
  (macro-chartable-ref (macro-readtable-char-handler-table rt) c))

(define (##readtable-char-handler-set! rt c handler)
  (##declare (not interrupts-enabled))
  (##chartable-set! (macro-readtable-char-handler-table rt) c handler))

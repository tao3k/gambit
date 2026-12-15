(asm-implement)

;;;============================================================================

;; (asm-make-code-block start-pos endianness) starts a new empty code
;; block at address start-pos and returns it.  The parameter
;; endianness is a symbol (be or le) which indicates the byte ordering
;; to use for 16, 32 and 64 bit values.  After a call to
;; asm-make-code-block the code block is built by calling the
;; following procedures:
;;
;;  asm-8            adds an 8 bit integer to the code block
;;  asm-16-be        adds a 16 bit big-endian integer to the code block
;;  asm-16-le        adds a 16 bit little-endian integer to the code block
;;  asm-16           like asm-16-be or asm-16-le depending on endianness
;;  asm-32-be        adds a 32 bit big-endian integer to the code block
;;  asm-32-le        adds a 32 bit little-endian integer to the code block
;;  asm-32           like asm-32-be or asm-32-le depending on endianness
;;  asm-64-be        adds a 64 bit big-endian integer to the code block
;;  asm-64-le        adds a 64 bit little-endian integer to the code block
;;  asm-64           like asm-64-be or asm-64-le depending on endianness
;;  asm-int          adds an 8/16/32/64 bit int to the code block
;;  asm-int-be       adds an 8/16/32/64 bit big-endian int to the code block
;;  asm-int-le       adds an 8/16/32/64 bit little-endian int to the code block
;;  asm-f32          adds a 32 bit IEEE float to the code block
;;  asm-f64          adds a 64 bit IEEE float to the code block
;;  asm-UTF-8-string adds a null terminated UTF-8 string to the code block
;;  asm-label        sets a label to the current position in the code block
;;  asm-align        adds enough padding bytes to force alignment
;;  asm-origin       adds enough padding bytes to move to a particular address
;;  asm-at-assembly  defers code production to assembly time
;;  asm-listing      adds textual information to the listing

(define (asm-make-code-block start-pos endianness)
  (asm-init-code-block (make-vector (asm-code-block-size) 'code-block)
                       start-pos
                       endianness))

(define (asm-init-code-block cb start-pos endianness)
  (asm-code-block-start-pos-set!  cb start-pos)
  (asm-code-block-endianness-set! cb endianness)
  (asm-code-block-stream-set!     cb (asm-make-stream))
  cb)

(define (asm-copy-code-block cb)
  (let ((copy (make-vector (asm-code-block-size) 'code-block)))
    (asm-code-block-start-pos-set!  copy (asm-code-block-start-pos  cb))
    (asm-code-block-endianness-set! copy (asm-code-block-endianness cb))
    (asm-code-block-stream-set!     copy (asm-code-block-stream     cb))
    copy))

;; (asm-8 cb n) adds the 8 bit signed or unsigned integer n to the
;; code block.

(define (asm-8 cb n)
  (asm-code-extend cb (asm-bits-0-to-7 n)))

;; (asm-16 cb n) adds the 16 bit signed or unsigned integer n to the
;; code block.

(define (asm-16 cb n)
  (case (asm-code-block-endianness cb)
    ((be)
     (asm-16-be cb n))
    (else ;; le
      (asm-16-le cb n))))

(define (asm-16-be cb n)
  (asm-8 cb (asm-bits-8-and-up n))
  (asm-8 cb n))

(define (asm-16-le cb n)
  (asm-8 cb n)
  (asm-8 cb (asm-bits-8-and-up n)))

;; (asm-32 cb n) adds the 32 bit signed or unsigned integer n to the
;; code block.

(define (asm-32 cb n)
  (case (asm-code-block-endianness cb)
    ((be)
     (asm-32-be cb n))
    (else ;; le
     (asm-32-le cb n))))

(define (asm-32-be cb n)
  (asm-16-be cb (asm-bits-16-and-up n))
  (asm-16-be cb n))

(define (asm-32-le cb n)
  (asm-16-le cb n)
  (asm-16-le cb (asm-bits-16-and-up n)))

;; (asm-64 cb n) adds the 64 bit signed or unsigned integer n to the
;; code block.

(define (asm-64 cb n)
  (case (asm-code-block-endianness cb)
    ((be)
     (asm-64-be cb n))
    (else ;; le
     (asm-64-le cb n))))

(define (asm-64-be cb n)
  (asm-32-be cb (asm-bits-32-and-up n))
  (asm-32-be cb n))

(define (asm-64-le cb n)
  (asm-32-le cb n)
  (asm-32-le cb (asm-bits-32-and-up n)))

;; (asm-int cb n width) adds the signed or unsigned integer n of width
;; bits to the code block and returns the signed integer.

(define (asm-int cb n width)
  (case (asm-code-block-endianness cb)
    ((be)
     (asm-int-be cb n width))
    (else ;; le
     (asm-int-le cb n width))))

(define (asm-int-be cb n width)
  (cond ((fx= width 8)
         (let ((x (asm-signed-lo8 n)))
           (asm-8 cb x)
           x))
        ((fx= width 16)
         (let ((x (asm-signed-lo16 n)))
           (asm-16-be cb x)
           x))
        ((fx= width 32)
         (let ((x (asm-signed-lo32 n)))
           (asm-32-be cb x)
           x))
        (else
         (let ((x (asm-signed-lo64 n)))
           (asm-64-be cb x)
           x))))

(define (asm-int-le cb n width)
  (cond ((fx= width 8)
         (let ((x (asm-signed-lo8 n)))
           (asm-8 cb x)
           x))
        ((fx= width 16)
         (let ((x (asm-signed-lo16 n)))
           (asm-16-le cb x)
           x))
        ((fx= width 32)
         (let ((x (asm-signed-lo32 n)))
           (asm-32-le cb x)
           x))
        (else
         (let ((x (asm-signed-lo64 n)))
           (asm-64-le cb x)
           x))))

;; (asm-f32 cb n) adds the 32 bit IEEE floating point number n to the
;; code block.

(define (asm-f32 cb n)
  (asm-32 cb (asm-float->bits n #f)))

;; (asm-f64 cb n) adds the 64 bit IEEE floating point number n to the
;; code block.

(define (asm-f64 cb n)
  (asm-64 cb (asm-float->bits n #t)))

;; (asm-UTF-8-string cb str) adds the null terminated UTF-8 string str
;; to the code block.

(define (asm-UTF-8-string cb str)
  (let* ((u8vect
          (with-output-to-u8vector
           '(char-encoding: UTF-8)
           (lambda ()
             (display str))))
         (len
          (u8vector-length u8vect)))
    (let loop ((i 0))
      (if (fx< i len)
          (begin
            (asm-8 cb (u8vector-ref u8vect i))
            (loop (fx+ i 1)))
          (asm-8 cb 0)))))

;; (asm-make-label cb id) creates a new label object.  A label can be
;; queried with asm-label-pos to obtain the label's position.  The
;; argument id gives a name (not necessarily unique) to the label and
;; is only needed for debugging purposes.

(define (asm-make-label cb id #!optional (pos #f))
  (vector 'label
          pos
          id))

;; (asm-label? x) tests if x is a label object.

(define (asm-label? x)
  (and (vector? x)
       (fx= (vector-length x) 3)
       (eq? (vector-ref x 0) 'label)))

;; (asm-label cb label-obj) sets the label to the current position in
;; the code block.

(define (asm-label cb label-obj)
  (if (vector-ref label-obj 1)
      (compiler-internal-error
       "asm-label, label multiply defined"
       (asm-label-id label-obj))
      (begin
        (vector-set! label-obj 1 0)
        (asm-code-extend cb label-obj))))

;; (asm-label-id label-obj) returns the identifier of the label object.

(define (asm-label-id label-obj)
  (vector-ref label-obj 2))

(define (asm-label-name label-obj)
  (let ((id (asm-label-id label-obj)))
    (cond ((string? id) id)
          ((symbol? id) (symbol->string id))
          ((number? id) (string-append "_" (number->string id)))
          (else
           (compiler-internal-error
            "asm-label-name, this type of label id is not supported" id)))))

;; (asm-label-pos label-obj) returns the position of the label
;; relative to the start of the code block (i.e. start-pos).
;; This procedure can only be called at assembly time (i.e.
;; within the call to asm-assemble) or after assembly time
;; for labels declared prior to assembly time with asm-label.
;; A label declared at assembly time can only be queried after
;; assembly time.  Moreover, at assembly time the position of a
;; label may vary from one call to the next due to the actions
;; of the assembler.

(define (asm-label-pos label-obj)
  (let ((pos (vector-ref label-obj 1)))
    (if pos
        pos
        (compiler-internal-error
         "asm-label-pos, undefined label"
         (asm-label-id label-obj)))))

;; (asm-align cb multiple offset fill) adds enough fill bytes to the
;; code block to force alignment to the next address congruent to
;; offset modulo multiple.

(define (asm-align cb multiple #!optional (offset 0) (fill 0))
  (asm-at-assembly
   cb
   (lambda (cb self)
     (fxmodulo (fx- multiple (fx- self offset)) multiple))
   (lambda (cb self)
     (let ((n (fxmodulo (fx- multiple (fx- self offset)) multiple)))
       (let loop ((i n))
         (if (fx> i 0)
             (begin
               (asm-8 cb fill)
               (loop (fx- i 1)))))))))

;; (asm-origin cb address fill) adds enough fill bytes to the code
;; block to move to the given address.


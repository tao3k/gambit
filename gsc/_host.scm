;;;============================================================================

;;; File: "_host.scm"

;;; Copyright (c) 1994-2025 by Marc Feeley, All Rights Reserved.

;;;============================================================================

(include "fixnum.scm")

;;;============================================================================

;; Host system interface:
;; ---------------------

;; This module contains definitions to interface to the host system in
;; which the compiler is loaded.  This is the only module that contains
;; non-portable scheme code.  So one should be able to port the
;; compiler to another system by adjusting this file.

;;;----------------------------------------------------------------------------

;; The host dependent variables:
;; ----------------------------

'(begin ; *** remove the quote at the start of this line if not using Gambit

;; These procedures are the interface to 'keyword objects'.  On a
;; system which lacks native support for them, keywords are implemented
;; with symbols.

(define (string->keyword-object str)
  (string->symbol (string-append str ":")))

(define (keyword-object->string key)
  (let ((str (symbol->string key)))
    (substring str 0 (- (string-length str) 1))))

(define (keyword-object? obj)
  (and (symbol? obj)
       (let* ((str (symbol->string obj))
              (len (string-length str)))
         (and (< 1 len)
              (char=? (string-ref str (- len 1)) #\:)))))

(define (keyword-object-interned? key)
  #t)

;; These definitions are needed to support objects which are not
;; standard in all implementations of Scheme.  On implementations which
;; do not support these objects, they are represented with symbols.
;; Note that this implies that false-object? and symbol-object?
;; must be used to test for #f and symbols.

(define false-object
  (if (eq? '() #f) (string->symbol "#f") #f))

(define (false-object? obj)
  (eq? obj false-object))

(define absent-object
  (string->symbol "#<absent>"))

(define (absent-object? obj)
  (eq? obj absent-object))

(define unused-object
  (string->symbol "#<unused>"))

(define (unused-object? obj)
  (eq? obj unused-object))

(define deleted-object
  (string->symbol "#<deleted>"))

(define (deleted-object? obj)
  (eq? obj deleted-object))

(define void-object
  (string->symbol "#!void"))

(define (void-object? obj)
  (eq? obj void-object))

(define unbound1-object
  (string->symbol "#!unbound"))

(define (unbound1-object? obj)
  (eq? obj unbound1-object))

(define (unbound2-object? obj)
  (eq? obj unbound2-object))

(define unbound2-object
  (string->symbol "#!unbound2"))

(define end-of-file-object
  (string->symbol "#!eof"))

(define (end-of-file-object? obj)
  (eq? obj end-of-file-object))

(define optional-object
  (string->symbol "#!optional"))

(define (optional-object? obj)
  (eq? obj optional-object))

(define key-object
  (string->symbol "#!key"))

(define (key-object? obj)
  (eq? obj key-object))

(define rest-object
  (string->symbol "#!rest"))

(define (rest-object? obj)
  (eq? obj rest-object))

(define missing-argument-object
  (string->symbol "#!missing-argument"))

(define (missing-argument-object? obj)
  (eq? obj missing-argument-object))

;(define body-object
;;  (string->symbol "#!body"))
;;
;(define (body-object? obj)
;;  (eq? obj body-object))

(define (symbol-object? obj)
  (and (symbol? obj)
       (not (keyword-object? obj)) ; keywords might be implemented with symbols
       (not (false-object? obj))
       (not (absent-object? obj))
       (not (unused-object? obj))
       (not (deleted-object? obj))
       (not (void-object? obj))
       (not (unbound1-object? obj))
       (not (unbound2-object? obj))
       (not (end-of-file-object? obj))
       (not (optional-object? obj))
       (not (key-object? obj))
       (not (rest-object? obj))
       (not (missing-argument-object? obj))
;;       (not (body-object? obj))
       ))

(define (symbol-object-interned? sym)
  #t)

(define box-tag (list 'box))

(define (box-object? obj)
  (and (vector? obj)
       (> (vector-length obj) 0)
       (eq? (vector-ref obj 0) box-tag)))

(define (box-object obj)
  (vector box-tag obj))

(define (unbox-object box)
  (vector-ref box 1))

(define (set-box-object! box val)
  (vector-set! box 1 val))

(define (structure-object? obj)
  #f)

(define (structure->list obj)
  '())

;; 'open-input-file*' is like open-input-file but returns #f when the
;; named file does not exist.

(define (open-input-file* path)
  (open-input-file path))

(define (open-input-file*-preserving-case path)
  (open-input-file* path))

(define (open-output-file-preserving-case path)
  (open-output-file path))

;; 'pp-expression' is used to pretty print an expression on a given
;; port.

(define (pp-expression expr port)
  (newline port)
  (write expr port)
  (newline port))

;; 'write-returning-len' is like 'write' but it returns the number of
;; characters that were written out.

(define (write-returning-len obj port)
  (write obj port)
  1)

;; 'write-returning-len-without-read-macros' is like 'write' but it
;; returns the number of characters that were written out and it
;; does not use read-macros for quote, quasiquote, etc.

(define (write-returning-len-without-read-macros obj port)
  (write obj port)
  1)

;; 'display-returning-len' is like 'display' but it returns the number
;; of characters that were written out.

(define (display-returning-len obj port)
  (display obj port)
  1)

;; 'write-word' is used to write out files containing binary data.

(define (write-word w port)
  (write-char (integer->char (quotient w 256)) port)
  (write-char (integer->char (modulo w 256)) port))

;; 'character->unicode' is used to convert Scheme characters into their
;; corresponding encoding in Unicode.  'unicode->character' performs
;; the inverse operation.  'in-char-range?' tests to see if its
;; non-negative integer argument is in the range expected by
;; 'unicode->character'.

(define (character->unicode c)
  (char->integer c))

(define (unicode->character n)
  (integer->char n))

(define (in-char-range? n)
  (<= n 255))

;; 'in-integer-range?' is used to test if an integer is in a certain range.

(define (in-integer-range? n lo hi)
  (and (not (< n lo)) (not (< hi n))))

;; 'fatal-err' is used to signal non-recoverable errors.

(define (fatal-err msg arg)
  (error msg arg))

;; 'scheme-global-var', 'scheme-global-var-ref',
;; 'scheme-global-var-define!' and 'scheme-global-eval' define an
;; interface to the built-in evaluator (if there is one).  The
;; evaluator is only needed for the processing of macros.

(define (scheme-global-var name)
  name)

(define (scheme-global-var-ref var)
  (scheme-global-eval var))

(define (scheme-global-var-define! var val)
  (scheme-global-eval (list 'define var (list 'quote val)) fatal-err))

(define (scheme-global-eval expr err)
  (eval expr))

;; 'format-filepos' is called when the compiler detects a user error in
;; a source file.  In a windowed environment this can be used to show
;; the location of an error.  If #f is returned, the default format will
;; be used to display the location information in the error message.

(define (format-filepos path filepos pinpoint?)
  #f)

(define (**display-message-with-locat gen-message locat kind proc port)
  (display "*** " port)
  (display kind port)
  (locat-show " IN " locat port)
  (display " -- " port)
  (gen-message port))

;; The following functions define an interface to the file system's
;; naming conventions.  The current implementation is suitable for UNIX.
;;
;; For example, under UNIX:
;;     (path-expand "../baz.scm" "/home/feeley/foo") => "/home/feeley/baz.scm"
;;     (path-extension "foo/bar/baz.scm")       => ".scm"
;;     (path-extension "foo/bar/baz")           => ""
;;     (path-strip-extension "foo/bar/baz.scm") => "foo/bar/baz"
;;     (path-directory "foo/bar/baz.scm")       => "foo/bar/"
;;     (path-strip-directory "foo/bar/baz.scm") => "baz.scm"

(define file-path-sep #\/)
(define file-ext-sep #\.)

(define (path-expand path . dir)
  path)

(define (path-extension path)
  (let loop1 ((i (string-length path)))
    (if (or (= i 0) (char=? (string-ref path (- i 1)) file-path-sep))
      ""
      (if (not (char=? (string-ref path (- i 1)) file-ext-sep))
        (loop1 (- i 1))
        (let* ((i (- i 1))
               (result (make-string (- (string-length path) i))))
          (let loop2 ((j (- (string-length path) 1)))
            (if (< j i)
              result
              (begin
                (string-set! result (- j i) (string-ref path j))
                (loop2 (- j 1))))))))))

(define (path-strip-extension path)
  (let loop1 ((i (string-length path)))
    (if (or (= i 0) (char=? (string-ref path (- i 1)) file-path-sep))
      path
      (if (not (char=? (string-ref path (- i 1)) file-ext-sep))
        (loop1 (- i 1))
        (let ((result (make-string (- i 1))))
          (let loop2 ((j (- i 2)))
            (if (< j 0)
              result
              (begin
                (string-set! result j (string-ref path j))
                (loop2 (- j 1))))))))))

(define (path-directory path)
  (let loop1 ((i (string-length path)))
    (if (and (> i 0) (not (char=? (string-ref path (- i 1)) file-path-sep)))
      (loop1 (- i 1))
      (let ((result (make-string i)))
        (let loop2 ((j (- i 1)))
          (if (< j 0)
            result
            (begin
              (string-set! result j (string-ref path j))
              (loop2 (- j 1)))))))))

(define (path-strip-directory path)
  (let loop1 ((i (string-length path)))
    (if (and (> i 0) (not (char=? (string-ref path (- i 1)) file-path-sep)))
      (loop1 (- i 1))
      (let ((result (make-string (- (string-length path) i))))
        (let loop2 ((j (- (string-length path) 1)))
          (if (< j i)
            result
            (begin
              (string-set! result (- j i) (string-ref path j))
              (loop2 (- j 1)))))))))

(define scheme-file-extensions
  '((".scm" . #f)
    (".six" . six)))

;; Bytevector data types.

(define u8vect-tag (list 'u8vect))

(define (make-u8vect n)
  (vector u8vect-tag (make-vector n 0)))

(define (u8vect? x)
  (and (vector? x)
       (> (vector-length x) 0)
       (eq? (vector-ref x 0) u8vect-tag)))

(define (u8vect->list v)
  (vect->list (vector-ref v 1)))

(define (u8vect-length v)
  (vector-length (vector-ref v 1)))

(define (u8vect-ref v i)
  (vector-ref (vector-ref v 1) i))

(define (u8vect-set! v i n)
  (vector-set! (vector-ref v 1) i n))

(define s8vect-tag (list 's8vect))

(define (make-s8vect n)
  (vector s8vect-tag (make-vector n 0)))

(define (s8vect? x)
  (and (vector? x)
       (> (vector-length x) 0)
       (eq? (vector-ref x 0) s8vect-tag)))

(define (s8vect->list v)
  (vect->list (vector-ref v 1)))

(define (s8vect-length v)
  (vector-length (vector-ref v 1)))

(define (s8vect-ref v i)
  (vector-ref (vector-ref v 1) i))

(define (s8vect-set! v i n)
  (vector-set! (vector-ref v 1) i n))

(define u16vect-tag (list 'u16vect))

(define (make-u16vect n)
  (vector u16vect-tag (make-vector n 0)))

(define (u16vect? x)
  (and (vector? x)
       (> (vector-length x) 0)
       (eq? (vector-ref x 0) u16vect-tag)))

(define (u16vect->list v)
  (vect->list (vector-ref v 1)))

(define (u16vect-length v)
  (vector-length (vector-ref v 1)))

(define (u16vect-ref v i)
  (vector-ref (vector-ref v 1) i))

(define (u16vect-set! v i n)
  (vector-set! (vector-ref v 1) i n))

(define s16vect-tag (list 's16vect))

(define (make-s16vect n)
  (vector s16vect-tag (make-vector n 0)))

(define (s16vect? x)
  (and (vector? x)
       (> (vector-length x) 0)
       (eq? (vector-ref x 0) s16vect-tag)))

(define (s16vect->list v)
  (vect->list (vector-ref v 1)))

(define (s16vect-length v)
  (vector-length (vector-ref v 1)))

(define (s16vect-ref v i)
  (vector-ref (vector-ref v 1) i))

(define (s16vect-set! v i n)
  (vector-set! (vector-ref v 1) i n))

(define u32vect-tag (list 'u32vect))

(define (make-u32vect n)
  (vector u32vect-tag (make-vector n 0)))

(define (u32vect? x)
  (and (vector? x)
       (> (vector-length x) 0)
       (eq? (vector-ref x 0) u32vect-tag)))

(define (u32vect->list v)
  (vect->list (vector-ref v 1)))

(define (u32vect-length v)
  (vector-length (vector-ref v 1)))

(define (u32vect-ref v i)
  (vector-ref (vector-ref v 1) i))

(define (u32vect-set! v i n)
  (vector-set! (vector-ref v 1) i n))

(define s32vect-tag (list 's32vect))

(define (make-s32vect n)
  (vector s32vect-tag (make-vector n 0)))

(define (s32vect? x)
  (and (vector? x)
       (> (vector-length x) 0)
       (eq? (vector-ref x 0) s32vect-tag)))

(define (s32vect->list v)
  (vect->list (vector-ref v 1)))

(define (s32vect-length v)
  (vector-length (vector-ref v 1)))

(define (s32vect-ref v i)
  (vector-ref (vector-ref v 1) i))

(define (s32vect-set! v i n)
  (vector-set! (vector-ref v 1) i n))

(define u64vect-tag (list 'u64vect))

(define (make-u64vect n)
  (vector u64vect-tag (make-vector n 0)))

(define (u64vect? x)
  (and (vector? x)
       (> (vector-length x) 0)
       (eq? (vector-ref x 0) u64vect-tag)))

(define (u64vect->list v)
  (vect->list (vector-ref v 1)))

(define (u64vect-length v)
  (vector-length (vector-ref v 1)))

(define (u64vect-ref v i)
  (vector-ref (vector-ref v 1) i))

(define (u64vect-set! v i n)
  (vector-set! (vector-ref v 1) i n))

(define s64vect-tag (list 's64vect))

(define (make-s64vect n)
  (vector s64vect-tag (make-vector n 0)))

(define (s64vect? x)
  (and (vector? x)
       (> (vector-length x) 0)
       (eq? (vector-ref x 0) s64vect-tag)))

(define (s64vect->list v)
  (vect->list (vector-ref v 1)))

(define (s64vect-length v)
  (vector-length (vector-ref v 1)))

(define (s64vect-ref v i)
  (vector-ref (vector-ref v 1) i))

(define (s64vect-set! v i n)
  (vector-set! (vector-ref v 1) i n))

(define f32vect-tag (list 'f32vect))

(define (make-f32vect n)
  (vector f32vect-tag (make-vector n 0.)))

(define (f32vect? x)
  (and (vector? x)
       (> (vector-length x) 0)
       (eq? (vector-ref x 0) f32vect-tag)))

(define (f32vect->list v)
  (vect->list (vector-ref v 1)))

(define (f32vect-length v)
  (vector-length (vector-ref v 1)))

(define (f32vect-ref v i)
  (vector-ref (vector-ref v 1) i))

(define (f32vect-set! v i n)
  (vector-set! (vector-ref v 1) i n))

(define f64vect-tag (list 'f64vect))

(define (make-f64vect n)
  (vector f64vect-tag (make-vector n 0.)))

(define (f64vect? x)
  (and (vector? x)
       (> (vector-length x) 0)
       (eq? (vector-ref x 0) f64vect-tag)))

(define (f64vect->list v)
  (vect->list (vector-ref v 1)))

(define (f64vect-length v)
  (vector-length (vector-ref v 1)))

(define (f64vect-ref v i)
  (vector-ref (vector-ref v 1) i))

(define (f64vect-set! v i n)
  (vector-set! (vector-ref v 1) i n))

(define (vector-object? obj)
  (and (vector? obj)
       (not (box-object? obj))
       (not (u8vect? obj))
       (not (s8vect? obj))
       (not (u16vect? obj))
       (not (s16vect? obj))
       (not (u32vect? obj))
       (not (s32vect? obj))
       (not (u64vect? obj))
       (not (s64vect? obj))
       (not (f32vect? obj))
       (not (f64vect? obj))
       (not (table? obj))))

(define (float-copysign x y)
  (if (< y 0.)
    (- (abs x))
    (abs x)))

;; Stuff for the reader.

(define (**comply-to-standard-scheme?) #f);;;;;;;;;;;;;;;;
(define **main-readtable #f)
(define read-datum-or-eof #f)

(define (**subtype-set! obj subtype) obj)

(define (max-lines)                  65536)
(define (max-fixnum32-div-max-lines)  8191)
(define (subtype-structure) #f)

(define (symbol-object-hash sym) 0)
(define (keyword-object-hash key) 0)

;; Tables.

(define table-tag (list 'table))

(define (make-table . args)
  (let* ((t (memq 'test: args))
         (test (if t (cadr t) equal?)))
    (vector table-tag
            test
            '())))

(define (table? x)
  (and (vector? x)
       (> (vector-length x) 0)
       (eq? (vector-ref x 0) table-tag)))

(define (table-lookup table key)
  (let ((test (vector-ref table 1)))
    (let loop ((lst (vector-ref table 2)))
      (if (null? lst)
        #f
        (let ((couple (car lst)))
          (if (test (car couple) key)
            couple
            (loop (cdr lst))))))))

(define (table-ref table key . default)
  (let ((couple (table-lookup table key)))
    (if couple
      (cdr couple)
      (if (null? default)
        (error "unbound table key" key)
        (car default)))))

(define (table-set! table key val)
  (let ((couple (table-lookup table key)))
    (if couple
      (set-cdr! couple val)
      (vector-set! table 2 (cons (cons key val) (vector-ref table 2))))))

(define (table->list table)
  (vector-ref table 2))
)

;;;============================================================================

;; Definitions when host system is Gambit:

;" *** remove the semicolon at the start of this line if not using Gambit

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

;; Built at run time: the compiler is bootstrapped with a release whose
;; _gambit#.scm and compiler don't know this object.
(define missing-argument-object (##type-cast -12 (##type #f)))

(define (missing-argument-object? obj)
  (eq? obj missing-argument-object))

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

(define (in-char-range? n)
  (##declare (generic)) ; in case n is a bignum
  (and (not (< #x10ffff n)) ;; TODO: after bootstrap replace with (##max-char-code)
        (or (< n #xd800)
            (< #xdfff n))))

(define (in-integer-range? n lo hi)
  (##declare (generic)) ; in case n is a bignum
  (and (not (< n lo)) (not (< hi n))))

(define (fatal-err msg arg)
  (error msg arg))

(define (scheme-global-var name)
  name)

(define (scheme-global-var-ref var)
  (scheme-global-eval var))

(define (scheme-global-var-define! var val)
  (scheme-global-eval (list 'define var (list 'quote val)) fatal-err))

(define (scheme-global-eval expr err)
  (eval expr))

(define (format-filepos path filepos pinpoint?)
  (##format-filepos path filepos pinpoint?))

;; TODO: remove after bootstrap
(define (**make-locat container start-position end-position)
  (if end-position
      (vector container start-position end-position)
      (vector container start-position)))

;; TODO: remove after bootstrap
(define (**locat-start-position locat)
  (let ((container (vector-ref locat 0)))
    (if (##source? container)
        (**locat-start-position (source-locat container))
        (vector-ref locat 1))))

;; TODO: remove after bootstrap
(define (**locat-end-position locat)
  (let ((container (vector-ref locat 0)))
    (if (##source? container)
        (**locat-end-position (source-locat container))
        (and (= (vector-length locat) 3)
             (vector-ref locat 2)))))

(define (**display-message-with-locat gen-message locat kind proc port)
  (let ((dmwl
         (##global-var-ref
          (##make-global-var '##display-message-with-locat))))
    (if (##unbound? dmwl) ;; TODO: remove after bootstrap
        (begin
          (display "*** " port)
          (display kind port)
          (locat-show " IN " locat port)
          (display " -- " port)
          (gen-message port))
        (dmwl gen-message locat kind proc port))))

;; The path functions are already defined by Gambit
;;(define path-expand path-expand)
;;(define path-extension path-extension)
;;(define path-strip-extension path-strip-extension)
;;(define path-directory path-directory)
;;(define path-strip-directory path-strip-directory)

(define scheme-file-extensions ##scheme-file-extensions)

(define (make-u8vect n)      (##make-u8vector n 0))
(define u8vect?              ##u8vector?)
(define u8vect->list         ##u8vector->list)
(define u8vect-length        ##u8vector-length)
(define u8vect-ref           ##u8vector-ref)
(define u8vect-set!          ##u8vector-set!)

(cond-expand
  ((or enable-s8vector (not disable-s8vector))
   (define (make-s8vect n)      (##make-s8vector n 0))
   (define s8vect?              ##s8vector?)
   (define s8vect->list         ##s8vector->list)
   (define s8vect-length        ##s8vector-length)
   (define s8vect-ref           ##s8vector-ref)
   (define s8vect-set!          ##s8vector-set!))
  (else
   (define s8vect-tag (list 's8vect))
   (define (make-s8vect n)
     (vector s8vect-tag (make-vector n 0)))
   (define (s8vect? x)
     (and (vector? x)
          (> (vector-length x) 0)
          (eq? (vector-ref x 0) s8vect-tag)))
   (define (s8vect->list v)
     (vect->list (vector-ref v 1)))
   (define (s8vect-length v)
     (vector-length (vector-ref v 1)))
   (define (s8vect-ref v i)
     (vector-ref (vector-ref v 1) i))
   (define (s8vect-set! v i n)
     (vector-set! (vector-ref v 1) i n))))

(cond-expand
  ((or enable-u16vector (not disable-u16vector))
   (define (make-u16vect n)     (##make-u16vector n 0))
   (define u16vect?             ##u16vector?)
   (define u16vect->list        ##u16vector->list)
   (define u16vect-length       ##u16vector-length)
   (define u16vect-ref          ##u16vector-ref)
   (define u16vect-set!         ##u16vector-set!))
  (else
   (define u16vect-tag (list 'u16vect))
   (define (make-u16vect n)
     (vector u16vect-tag (make-vector n 0)))
   (define (u16vect? x)
     (and (vector? x)
          (> (vector-length x) 0)
          (eq? (vector-ref x 0) u16vect-tag)))
   (define (u16vect->list v)
     (vect->list (vector-ref v 1)))
   (define (u16vect-length v)
     (vector-length (vector-ref v 1)))
   (define (u16vect-ref v i)
     (vector-ref (vector-ref v 1) i))
   (define (u16vect-set! v i n)
     (vector-set! (vector-ref v 1) i n))))

(cond-expand
  ((or enable-s16vector (not disable-s16vector))
   (define (make-s16vect n)     (##make-s16vector n 0))
   (define s16vect?             ##s16vector?)
   (define s16vect->list        ##s16vector->list)
   (define s16vect-length       ##s16vector-length)
   (define s16vect-ref          ##s16vector-ref)
   (define s16vect-set!         ##s16vector-set!))
  (else
   (define s16vect-tag (list 's16vect))
   (define (make-s16vect n)
     (vector s16vect-tag (make-vector n 0)))
   (define (s16vect? x)
     (and (vector? x)
          (> (vector-length x) 0)
          (eq? (vector-ref x 0) s16vect-tag)))
   (define (s16vect->list v)
     (vect->list (vector-ref v 1)))
   (define (s16vect-length v)
     (vector-length (vector-ref v 1)))
   (define (s16vect-ref v i)
     (vector-ref (vector-ref v 1) i))
   (define (s16vect-set! v i n)
     (vector-set! (vector-ref v 1) i n))))

(cond-expand
  ((or enable-u32vector (not disable-u32vector))
   (define (make-u32vect n)     (##make-u32vector n 0))
   (define u32vect?             ##u32vector?)
   (define u32vect->list        ##u32vector->list)
   (define u32vect-length       ##u32vector-length)
   (define u32vect-ref          ##u32vector-ref)
   (define u32vect-set!         ##u32vector-set!))
  (else
   (define u32vect-tag (list 'u32vect))
   (define (make-u32vect n)
     (vector u32vect-tag (make-vector n 0)))
   (define (u32vect? x)
     (and (vector? x)
          (> (vector-length x) 0)
          (eq? (vector-ref x 0) u32vect-tag)))
   (define (u32vect->list v)
     (vect->list (vector-ref v 1)))
   (define (u32vect-length v)
     (vector-length (vector-ref v 1)))
   (define (u32vect-ref v i)
     (vector-ref (vector-ref v 1) i))
   (define (u32vect-set! v i n)
     (vector-set! (vector-ref v 1) i n))))

(cond-expand
  ((or enable-s32vector (not disable-s32vector))
   (define (make-s32vect n)     (##make-s32vector n 0))
   (define s32vect?             ##s32vector?)
   (define s32vect->list        ##s32vector->list)
   (define s32vect-length       ##s32vector-length)
   (define s32vect-ref          ##s32vector-ref)
   (define s32vect-set!         ##s32vector-set!))
  (else
   (define s32vect-tag (list 's32vect))
   (define (make-s32vect n)
     (vector s32vect-tag (make-vector n 0)))
   (define (s32vect? x)
     (and (vector? x)
          (> (vector-length x) 0)
          (eq? (vector-ref x 0) s32vect-tag)))
   (define (s32vect->list v)
     (vect->list (vector-ref v 1)))
   (define (s32vect-length v)
     (vector-length (vector-ref v 1)))
   (define (s32vect-ref v i)
     (vector-ref (vector-ref v 1) i))
   (define (s32vect-set! v i n)
     (vector-set! (vector-ref v 1) i n))))

(cond-expand
  ((or enable-u64vector (not disable-u64vector))
   (define (make-u64vect n)     (##make-u64vector n 0))
   (define u64vect?             ##u64vector?)
   (define u64vect->list        ##u64vector->list)
   (define u64vect-length       ##u64vector-length)
   (define u64vect-ref          ##u64vector-ref)
   (define u64vect-set!         ##u64vector-set!))
  (else
   (define u64vect-tag (list 'u64vect))
   (define (make-u64vect n)
     (vector u64vect-tag (make-vector n 0)))
   (define (u64vect? x)
     (and (vector? x)
          (> (vector-length x) 0)
          (eq? (vector-ref x 0) u64vect-tag)))
   (define (u64vect->list v)
     (vect->list (vector-ref v 1)))
   (define (u64vect-length v)
     (vector-length (vector-ref v 1)))
   (define (u64vect-ref v i)
     (vector-ref (vector-ref v 1) i))
   (define (u64vect-set! v i n)
     (vector-set! (vector-ref v 1) i n))))

(cond-expand
  ((or enable-s64vector (not disable-s64vector))
   (define (make-s64vect n)     (##make-s64vector n 0))
   (define s64vect?             ##s64vector?)
   (define s64vect->list        ##s64vector->list)
   (define s64vect-length       ##s64vector-length)
   (define s64vect-ref          ##s64vector-ref)
   (define s64vect-set!         ##s64vector-set!))
  (else
   (define s64vect-tag (list 's64vect))
   (define (make-s64vect n)
     (vector s64vect-tag (make-vector n 0)))
   (define (s64vect? x)
     (and (vector? x)
          (> (vector-length x) 0)
          (eq? (vector-ref x 0) s64vect-tag)))
   (define (s64vect->list v)
     (vect->list (vector-ref v 1)))
   (define (s64vect-length v)
     (vector-length (vector-ref v 1)))
   (define (s64vect-ref v i)
     (vector-ref (vector-ref v 1) i))
   (define (s64vect-set! v i n)
     (vector-set! (vector-ref v 1) i n))))

(cond-expand
  ((or enable-f32vector (not disable-f32vector))
   (define (make-f32vect n)     (##make-f32vector n (macro-inexact-+0)))
   (define f32vect?             ##f32vector?)
   (define f32vect->list        ##f32vector->list)
   (define f32vect-length       ##f32vector-length)
   (define f32vect-ref          ##f32vector-ref)
   (define f32vect-set!         ##f32vector-set!))
  (else
   (define f32vect-tag (list 'f32vect))
   (define (make-f32vect n)
     (vector f32vect-tag (make-vector n 0.)))
   (define (f32vect? x)
     (and (vector? x)
          (> (vector-length x) 0)
          (eq? (vector-ref x 0) f32vect-tag)))
   (define (f32vect->list v)
     (vect->list (vector-ref v 1)))
   (define (f32vect-length v)
     (vector-length (vector-ref v 1)))
   (define (f32vect-ref v i)
     (vector-ref (vector-ref v 1) i))
   (define (f32vect-set! v i n)
     (vector-set! (vector-ref v 1) i n))))

(define (make-f64vect n)     (##make-f64vector n (macro-inexact-+0)))
(define f64vect?             ##f64vector?)
(define f64vect->list        ##f64vector->list)
(define f64vect-length       ##f64vector-length)
(define f64vect-ref          ##f64vector-ref)
(define f64vect-set!         ##f64vector-set!)

(define (vector-object? obj)
  (and (vector? obj)
       (cond-expand ((or enable-s8vector (not disable-s8vector)) #t)
                    (else (not (s8vect? obj))))
       (cond-expand ((or enable-u16vector (not disable-u16vector)) #t)
                    (else (not (u16vect? obj))))
       (cond-expand ((or enable-s16vector (not disable-s16vector)) #t)
                    (else (not (s16vect? obj))))
       (cond-expand ((or enable-u32vector (not disable-u32vector)) #t)
                    (else (not (u32vect? obj))))
       (cond-expand ((or enable-s32vector (not disable-s32vector)) #t)
                    (else (not (s32vect? obj))))
       (cond-expand ((or enable-u64vector (not disable-u64vector)) #t)
                    (else (not (u64vect? obj))))
       (cond-expand ((or enable-s64vector (not disable-s64vector)) #t)
                    (else (not (s64vect? obj))))
       (cond-expand ((or enable-f32vector (not disable-f32vector)) #t)
                    (else (not (f32vect? obj))))))

(define float-copysign ##flcopysign)

(define (**comply-to-standard-scheme?) #f);;;;;;;;;;;;;;;;;;;;;;
(define **main-readtable #f);;;;;;;
(define read-datum-or-eof #f);;;;;;;;;

(define (**subtype-set! obj subtype)
  (##subtype-set! obj subtype))

(define (max-lines)
  (macro-max-lines))

(define (max-fixnum32-div-max-lines)
  (macro-max-fixnum32-div-max-lines))

(define (subtype-structure)
  (macro-subtype-structure))

(define (symbol-object-hash sym)
  (##symbol-hash sym))

(define (keyword-object-hash key)
  (##keyword-hash key))

(define (**make-macro-descr def-syntax? size expander expander-src)
  (##make-macro-descr def-syntax? size expander expander-src))

(define (**macro-descr-def-syntax? descr)
  (##macro-descr-def-syntax? descr))

(define (**macro-descr-size descr)
  (##macro-descr-size descr))

(define (**macro-descr-expander descr)
  (##macro-descr-expander descr))

(define (**macro-descr-expander-src descr)
  (##macro-descr-expander-src descr))

(define **compilation-ctx
  ##compilation-ctx)

(define (**in-new-compilation-ctx target thunk)
  (##in-new-compilation-ctx target thunk))

(define (**compilation-meta-info-add! key val)
  (##compilation-meta-info-add! key val))

(define (**compilation-module-ref-set! module-ref)
  (##compilation-module-ref-set! module-ref))

(define (**default-c-entry-limit)
  (cond-expand
    ((compilation-target C)
     ;; The bootstrap compiler is built against the previous release header.
     (##c-code "
#ifdef ___DEFAULT_C_ENTRY_LIMIT
___RESULT = ___DEFAULT_C_ENTRY_LIMIT;
#else
___RESULT = ___FAL;
#endif
"))
    (else #f)))

(define (**default-host-shard-weight)
  (cond-expand
    ((compilation-target C)
     ;; The bootstrap compiler is built against the previous release header.
     (##c-code "
#ifdef ___DEFAULT_HOST_SHARD_WEIGHT
___RESULT = ___DEFAULT_HOST_SHARD_WEIGHT;
#else
___RESULT = ___FAL;
#endif
"))
    (else #f)))

(define (**direct-mir-enabled?)
  (or (cond-expand
        ((compilation-target C)
         (##c-code "
#ifdef __MIRC__
___RESULT = ___TRU;
#else
___RESULT = ___FAL;
#endif
"))
        (else #f))
      (equal? (##getenv "GAMBIT_DIRECT_MIR" #f) "1")))

(define (**mir-loader-available?)
  (cond-expand
    ((compilation-target C)
     (##c-code "
#ifdef ___HAS_MIR_DYN_LOADER
___RESULT = ___mir_loader_available () ? ___TRU : ___FAL;
#else
___RESULT = ___FAL;
#endif
"))
    (else #f)))

(define (**mir-pack-o1-file path)
  (cond-expand
    ((compilation-target C)
     (##c-code "
#ifdef ___HAS_MIR_DYN_LOADER
___UTF_8STRING cpath;
if (___SCMOBJ_to_NONNULLUTF_8STRING (___PSP ___ARG1, &cpath, 1) == ___FIX(___NO_ERR))
  {
    ___RESULT = ___mir_pack_o1_file (cpath) ? ___TRU : ___FAL;
    ___release_string (cpath);
  }
else
  ___RESULT = ___FAL;
#else
___RESULT = ___FAL;
#endif
" path))
    (else #f)))

(define (**direct-mir-dyn-enabled?)
  (let ((env (##getenv "GAMBIT_DIRECT_MIR" #f)))
    (and (or (equal? env "1")
             (equal? env "dyn"))
         (**mir-loader-available?))))

(define **cached-host-mir-abi-layout 'uninitialized)

(define (**host-mir-abi-layout)
  (if (not (eq? **cached-host-mir-abi-layout 'uninitialized))
      **cached-host-mir-abi-layout
      (let ((v
             (cond-expand
               ((compilation-target C)
                (let ((vec (##make-vector 134 #f)))
                  (if (##c-code "
#if ___WORD_WIDTH == 64 && ___FIXWORD_WIDTH == 64 \
    && !defined(___NAN_BOXING) && !defined(___USE_HANDLES) \
    && !defined(___SUPPORT_LOWLEVEL_EXEC) && defined(___SINGLE_VM) \
    && !defined(___HEARTBEAT_USING_POLL_COUNTDOWN) \
    && !defined(___DEBUG_STACK_LIMIT) && !defined(___DEBUG_HEAP_LIMIT) \
    && !defined(___BIND_LATE) && ___FLONUM_SELF_TAGGING_TAGS == 0 \
    && defined(___MISSING) && !(defined(___GENERATIONAL_GC) && ___GENERATIONAL_GC)
{
  ___SCMOBJ v = ___ARG1;
  ___VECTORSET(v, ___FIX(0),  ___FIX(sizeof(___WORD)))
  ___VECTORSET(v, ___FIX(1),  ___FIX(___LWS))
  ___VECTORSET(v, ___FIX(2),  ___FIX(___LABEL_SIZE * ___WS))
  ___VECTORSET(v, ___FIX(3),  ___FIX(___TB))
  ___VECTORSET(v, ___FIX(4),  ___FIX(___TB_FIXNUM))
  ___VECTORSET(v, ___FIX(5),  ___FIX(___TMASK))
  ___VECTORSET(v, ___FIX(6),  ___FIX(___FMASK))
  ___VECTORSET(v, ___FIX(7),  ___FIX(___HTB))
  ___VECTORSET(v, ___FIX(8),  ___FIX(___SB))
  ___VECTORSET(v, ___FIX(9),  ___FIX(___LF))
  ___VECTORSET(v, ___FIX(10), ___FIX(___HTMASK))
  ___VECTORSET(v, ___FIX(11), ___FIX(___SMASK))
  ___VECTORSET(v, ___FIX(12), ___FIX(___LCS))
  ___VECTORSET(v, ___FIX(13), ___FIX(offsetof(___processor_state_struct, stack_trip)))
  ___VECTORSET(v, ___FIX(14), ___FIX(offsetof(___processor_state_struct, fp)))
  ___VECTORSET(v, ___FIX(15), ___FIX(offsetof(___processor_state_struct, heap_limit)))
  ___VECTORSET(v, ___FIX(16), ___FIX(offsetof(___processor_state_struct, hp)))
  ___VECTORSET(v, ___FIX(17), ___FIX(offsetof(___processor_state_struct, r)))
  ___VECTORSET(v, ___FIX(18), ___FIX(offsetof(___processor_state_struct, pc)))
  ___VECTORSET(v, ___FIX(19), ___FIX(offsetof(___processor_state_struct, na)))
  ___VECTORSET(v, ___FIX(20), ___FIX(offsetof(___processor_state_struct, handler_stack_limit)))
  ___VECTORSET(v, ___FIX(21), ___FIX(offsetof(___processor_state_struct, handler_heap_limit)))
  ___VECTORSET(v, ___FIX(22), ___FIX(offsetof(___processor_state_struct, handler_not_proc)))
  ___VECTORSET(v, ___FIX(23), ___FIX(offsetof(___processor_state_struct, handler_not_proc_glo)))
  ___VECTORSET(v, ___FIX(24), ___FIX(offsetof(___processor_state_struct, handler_wrong_nargs)))
  ___VECTORSET(v, ___FIX(25), ___FIX(offsetof(___processor_state_struct, handler_get_rest)))
  ___VECTORSET(v, ___FIX(26), ___FIX(offsetof(___processor_state_struct, handler_get_key)))
  ___VECTORSET(v, ___FIX(27), ___FIX(offsetof(___processor_state_struct, handler_get_key_rest)))
  ___VECTORSET(v, ___FIX(28), ___FIX(offsetof(___processor_state_struct, temp1)))
  ___VECTORSET(v, ___FIX(29), ___FIX(offsetof(___processor_state_struct, temp2)))
  ___VECTORSET(v, ___FIX(30), ___FIX(offsetof(___processor_state_struct, temp3)))
  ___VECTORSET(v, ___FIX(31), ___FIX(offsetof(___processor_state_struct, temp4)))
  ___VECTORSET(v, ___FIX(32), ___FIX(offsetof(___glo_struct, prm)))
  ___VECTORSET(v, ___FIX(33), ___FIX(offsetof(___glo_struct, val)))
  ___VECTORSET(v, ___FIX(34), ___FIX(___REFERENCE_TO_BODY))
  ___VECTORSET(v, ___FIX(35), ___FIX(___PAIR_BODY))
  ___VECTORSET(v, ___FIX(36), ___FIX(___PAIR_SIZE))
  ___VECTORSET(v, ___FIX(37), ___FIX(___PAIR_CDR))
  ___VECTORSET(v, ___FIX(38), ___FIX(___PAIR_CAR))
  ___VECTORSET(v, ___FIX(39), ___FIX(___SUBTYPED_BODY))
  ___VECTORSET(v, ___FIX(40), ___FIX(___VECTOR_BODY))
  ___VECTORSET(v, ___FIX(41), ___FIX(___FLONUM_SIZE))
  ___VECTORSET(v, ___FIX(42), ___FIX(___BOX_SIZE))
  ___VECTORSET(v, ___FIX(43), ___FIX(___CLO_FREEVARS))
  ___VECTORSET(v, ___FIX(44), ___FIX(___LABEL_ENTRY_OR_DESCR))
  ___VECTORSET(v, ___FIX(45), ___FIX(___tFIXNUM))
  ___VECTORSET(v, ___FIX(46), ___FIX(___tSUBTYPED))
  ___VECTORSET(v, ___FIX(47), ___FIX(___tPAIR))
  ___VECTORSET(v, ___FIX(48), ___FIX(___tVECTOR))
  ___VECTORSET(v, ___FIX(49), ___FIX(___tSPECIAL))
  ___VECTORSET(v, ___FIX(50), ___FIX(___tFLONUM))
  ___VECTORSET(v, ___FIX(51), ___FIX(___tBOXVALUES))
  ___VECTORSET(v, ___FIX(52), ___FIX(___tSTRUCTURE))
  ___VECTORSET(v, ___FIX(53), ___FIX(___sVECTOR))
  ___VECTORSET(v, ___FIX(54), ___FIX(___sPAIR))
  ___VECTORSET(v, ___FIX(55), ___FIX(___sRATNUM))
  ___VECTORSET(v, ___FIX(56), ___FIX(___sCPXNUM))
  ___VECTORSET(v, ___FIX(57), ___FIX(___sSTRUCTURE))
  ___VECTORSET(v, ___FIX(58), ___FIX(___sBOXVALUES))
  ___VECTORSET(v, ___FIX(59), ___FIX(___sSYMBOL))
  ___VECTORSET(v, ___FIX(60), ___FIX(___sKEYWORD))
  ___VECTORSET(v, ___FIX(61), ___FIX(___sFRAME))
  ___VECTORSET(v, ___FIX(62), ___FIX(___sCONTINUATION))
  ___VECTORSET(v, ___FIX(63), ___FIX(___sPROMISE))
  ___VECTORSET(v, ___FIX(64), ___FIX(___sPROCEDURE))
  ___VECTORSET(v, ___FIX(65), ___FIX(___sRETURN))
  ___VECTORSET(v, ___FIX(66), ___FIX(___sFOREIGN))
  ___VECTORSET(v, ___FIX(67), ___FIX(___sSTRING))
  ___VECTORSET(v, ___FIX(68), ___FIX(___sS8VECTOR))
  ___VECTORSET(v, ___FIX(69), ___FIX(___sU8VECTOR))
  ___VECTORSET(v, ___FIX(70), ___FIX(___sS16VECTOR))
  ___VECTORSET(v, ___FIX(71), ___FIX(___sU16VECTOR))
  ___VECTORSET(v, ___FIX(72), ___FIX(___sS32VECTOR))
  ___VECTORSET(v, ___FIX(73), ___FIX(___sU32VECTOR))
  ___VECTORSET(v, ___FIX(74), ___FIX(___sF32VECTOR))
  ___VECTORSET(v, ___FIX(75), ___FIX(___sS64VECTOR))
  ___VECTORSET(v, ___FIX(76), ___FIX(___sU64VECTOR))
  ___VECTORSET(v, ___FIX(77), ___FIX(___sF64VECTOR))
  ___VECTORSET(v, ___FIX(78), ___FIX(___sFLONUM))
  ___VECTORSET(v, ___FIX(79), ___FIX(___sBIGNUM))
  ___VECTORSET(v, ___FIX(80), ___FIX(___MOVABLE0))
  ___VECTORSET(v, ___FIX(81), ___FIX(___PERM))
  ___VECTORSET(v, ___FIX(82), ___FIX(___FAL))
  ___VECTORSET(v, ___FIX(83), ___FIX(___TRU))
  ___VECTORSET(v, ___FIX(84), ___FIX(___NUL))
  ___VECTORSET(v, ___FIX(85), ___FIX(___EOF))
  ___VECTORSET(v, ___FIX(86), ___FIX(___VOID))
  ___VECTORSET(v, ___FIX(87), ___FIX(___ABSENT))
  ___VECTORSET(v, ___FIX(88), ___FIX(___UNB1))
  ___VECTORSET(v, ___FIX(89), ___FIX(___UNB2))
  ___VECTORSET(v, ___FIX(90), ___FIX(___OPTIONAL))
  ___VECTORSET(v, ___FIX(91), ___FIX(___KEYOBJ))
  ___VECTORSET(v, ___FIX(92), ___FIX(___REST))
  ___VECTORSET(v, ___FIX(93), ___FIX(___MISSING))
  ___VECTORSET(v, ___FIX(94), ___FIX(___UNUSED))
  ___VECTORSET(v, ___FIX(95), ___FIX(___DELETED))
  ___VECTORSET(v, ___FIX(96), ___FIX(___FIX_WIDTH))
  ___VECTORSET(v, ___FIX(97), ___FIX(___TYPE_ID))
  ___VECTORSET(v, ___FIX(98), ___FIX(___STRUCTURE_TYPE))
  ___VECTORSET(v, ___FIX(99), ___FIX(___RATNUM_SIZE))
  ___VECTORSET(v, ___FIX(100), ___FIX(___RATNUM_NUMERATOR))
  ___VECTORSET(v, ___FIX(101), ___FIX(___RATNUM_DENOMINATOR))
  ___VECTORSET(v, ___FIX(102), ___FIX(___CPXNUM_SIZE))
  ___VECTORSET(v, ___FIX(103), ___FIX(___CPXNUM_REAL))
  ___VECTORSET(v, ___FIX(104), ___FIX(___CPXNUM_IMAG))
  ___VECTORSET(v, ___FIX(105), ___FIX(___MAX_CHR))
  ___VECTORSET(v, ___FIX(106), ___FIX(___TYPE_NAME))
  ___VECTORSET(v, ___FIX(107), ___FIX(___TYPE_FLAGS))
  ___VECTORSET(v, ___FIX(108), ___FIX(___TYPE_SUPER))
  ___VECTORSET(v, ___FIX(109), ___FIX(___TYPE_FIELDS))
  ___VECTORSET(v, ___FIX(110), ___FIX(___SYMKEY_NAME))
  ___VECTORSET(v, ___FIX(111), ___FIX(___SYMKEY_HASH))
  ___VECTORSET(v, ___FIX(112), ___FIX((char*)&___PROCESSOR_CURRENT_THREAD_FIELD(___PROCESSOR_SCMOBJ(___ps)) - (char*)___ps))
  ___VECTORSET(v, ___FIX(113), ___FIX(___BIG_ABASE_WIDTH))
  ___VECTORSET(v, ___FIX(114), ___FIX(___BIG_MBASE_WIDTH))
  ___VECTORSET(v, ___FIX(115), ___FIX(___BIG_FBASE_WIDTH))
#ifdef ___BIG_ENDIAN
  ___VECTORSET(v, ___FIX(116), ___FIX(1))
#else
  ___VECTORSET(v, ___FIX(116), ___FIX(0))
#endif
  ___VECTORSET(v, ___FIX(117), ___FIX(___tSTRING))
  ___VECTORSET(v, ___FIX(118), ___FIX(___PADDING_SIZE))
  ___VECTORSET(v, ___FIX(119), ___FIX(___VERSION))
  ___VECTORSET(v, ___FIX(120), ___FIX(___LABEL_SIZE))
  {
    ___WORD mir_flags = 0;
#ifdef ___SUPPORT_LABEL_VALUES
    mir_flags |= 1;
#endif
#if ___HOST_PROC_PARAMS_IN_REGS > 1 || defined(___USE_PROPER_TAIL_CALL_EXCLUSIVELY_TO_EXIT_HOST)
    mir_flags |= 2;
#endif
#if defined(___GENERATIONAL_GC) && ___GENERATIONAL_GC
    mir_flags |= 4;
#endif
    ___VECTORSET(v, ___FIX(121), ___FIX(mir_flags))
  }
  ___VECTORSET(v, ___FIX(122), ___FIX(___tMEM1))
  ___VECTORSET(v, ___FIX(123), ___FIX(___tMEM2))
  ___VECTORSET(v, ___FIX(124), ___FIX(___SYMBOL_SIZE))
  ___VECTORSET(v, ___FIX(125), ___FIX(___KEYWORD_SIZE))
  ___VECTORSET(v, ___FIX(126), ___FIX(offsetof(___processor_state_struct, handler_force)))
  ___VECTORSET(v, ___FIX(127), ___FIX(___PROMISE_STATE))
  ___VECTORSET(v, ___FIX(128), ___FIX(___FOREIGN_TAGS))
  ___VECTORSET(v, ___FIX(129), ___FIX(offsetof(___processor_state_struct, type_cache[___CHAR_INPUT_PORT_TYPE_CACHE])))
  ___VECTORSET(v, ___FIX(130), ___FIX(offsetof(___processor_state_struct, type_cache[___CHAR_OUTPUT_PORT_TYPE_CACHE])))
  ___VECTORSET(v, ___FIX(131), ___FIX(___SYMBOL_GLOBAL))
  ___VECTORSET(v, ___FIX(132), ___FIX(___PROMISE_SIZE))
  ___VECTORSET(v, ___FIX(133), ___FIX(___PROMISE_STATE_SIZE))
  ___RESULT = ___TRU;
}
#else
___RESULT = ___FAL;
#endif
" vec)
                      vec
                      #f)))
               (else #f))))
        (set! **cached-host-mir-abi-layout v)
        v)))

(define (**native-obj-enabled?)
  (equal? (##getenv "GAMBIT_NATIVE_OBJ" #f) "1"))

(define **cached-host-native-abi-layout 'uninitialized)

(define (**host-native-abi-layout)
  (if (not (eq? **cached-host-native-abi-layout 'uninitialized))
      **cached-host-native-abi-layout
      (let ((v (let ((vec (make-vector 179 #f)))
                 (if ((c-lambda (scheme-object) bool "
#include <stddef.h>
___SCMOBJ v = ___arg1;
___VECTORSET(v, ___FIX(0), ___FIX(___VERSION))
___VECTORSET(v, ___FIX(1), ___FIX(___MODULE_KIND))
___VECTORSET(v, ___FIX(2), ___FIX(sizeof(___module_struct)))
___VECTORSET(v, ___FIX(3), ___FIX(sizeof(___global_state_struct)))
___VECTORSET(v, ___FIX(4), ___FIX(sizeof(___virtual_machine_state_struct)))
___VECTORSET(v, ___FIX(5), ___FIX(sizeof(___processor_state_struct)))
___VECTORSET(v, ___FIX(6), ___FIX(sizeof(___label_struct)))
___VECTORSET(v, ___FIX(7), ___FIX(___WS))
___VECTORSET(v, ___FIX(8), ___FIX(___LWS))
___VECTORSET(v, ___FIX(9),  ___FIX(offsetof(___module_struct, name)))
___VECTORSET(v, ___FIX(10), ___FIX(offsetof(___module_struct, flags)))
___VECTORSET(v, ___FIX(11), ___FIX(offsetof(___module_struct, glotbl)))
___VECTORSET(v, ___FIX(12), ___FIX(offsetof(___module_struct, glocount)))
___VECTORSET(v, ___FIX(13), ___FIX(offsetof(___module_struct, supcount)))
___VECTORSET(v, ___FIX(14), ___FIX(offsetof(___module_struct, glo_names)))
___VECTORSET(v, ___FIX(15), ___FIX(offsetof(___module_struct, symtbl)))
___VECTORSET(v, ___FIX(16), ___FIX(offsetof(___module_struct, symcount)))
___VECTORSET(v, ___FIX(17), ___FIX(offsetof(___module_struct, sym_names)))
___VECTORSET(v, ___FIX(18), ___FIX(offsetof(___module_struct, keytbl)))
___VECTORSET(v, ___FIX(19), ___FIX(offsetof(___module_struct, keycount)))
___VECTORSET(v, ___FIX(20), ___FIX(offsetof(___module_struct, key_names)))
___VECTORSET(v, ___FIX(21), ___FIX(offsetof(___module_struct, lp)))
___VECTORSET(v, ___FIX(22), ___FIX(offsetof(___module_struct, lbltbl)))
___VECTORSET(v, ___FIX(23), ___FIX(offsetof(___module_struct, lblcount)))
___VECTORSET(v, ___FIX(24), ___FIX(offsetof(___module_struct, ofdtbl)))
___VECTORSET(v, ___FIX(25), ___FIX(offsetof(___module_struct, ofd_length)))
___VECTORSET(v, ___FIX(26), ___FIX(offsetof(___module_struct, cnstbl)))
___VECTORSET(v, ___FIX(27), ___FIX(offsetof(___module_struct, cnscount)))
___VECTORSET(v, ___FIX(28), ___FIX(offsetof(___module_struct, cns_packed)))
___VECTORSET(v, ___FIX(29), ___FIX(offsetof(___module_struct, subtbl)))
___VECTORSET(v, ___FIX(30), ___FIX(offsetof(___module_struct, subcount)))
___VECTORSET(v, ___FIX(31), ___FIX(offsetof(___module_struct, sub_packed)))
___VECTORSET(v, ___FIX(32), ___FIX(offsetof(___module_struct, sub_pool)))
___VECTORSET(v, ___FIX(33), ___FIX(offsetof(___module_struct, sub_unpacked)))
___VECTORSET(v, ___FIX(34), ___FIX(offsetof(___module_struct, setup_mod)))
___VECTORSET(v, ___FIX(35), ___FIX(offsetof(___module_struct, init_mod)))
___VECTORSET(v, ___FIX(36), ___FIX(offsetof(___module_struct, script_line)))
___VECTORSET(v, ___FIX(37), ___FIX(offsetof(___module_struct, next)))
___VECTORSET(v, ___FIX(38), ___FIX(offsetof(___module_struct, moddescr)))
#ifdef ___SUPPORT_LABEL_VALUES
___VECTORSET(v, ___FIX(39), ___FIX(offsetof(___label_struct, host_label)))
#else
___VECTORSET(v, ___FIX(39), ___FIX(0))
#endif
___VECTORSET(v, ___FIX(40), ___FIX(offsetof(___label_struct, host)))
___VECTORSET(v, ___FIX(41), ___FIX(offsetof(___label_struct, header)))
___VECTORSET(v, ___FIX(42), ___FIX(offsetof(___label_struct, entry_or_descr)))
___VECTORSET(v, ___FIX(43), ___FIX(offsetof(___glo_struct, prm)))
___VECTORSET(v, ___FIX(44), ___FIX(offsetof(___glo_struct, val)))
___VECTORSET(v, ___FIX(45), ___FIX(offsetof(___processor_state_struct, stack_trip)))
___VECTORSET(v, ___FIX(46), ___FIX(offsetof(___processor_state_struct, fp)))
___VECTORSET(v, ___FIX(47), ___FIX(offsetof(___processor_state_struct, heap_limit)))
___VECTORSET(v, ___FIX(48), ___FIX(offsetof(___processor_state_struct, hp)))
___VECTORSET(v, ___FIX(49), ___FIX(offsetof(___processor_state_struct, r[0])))
___VECTORSET(v, ___FIX(50), ___FIX(offsetof(___processor_state_struct, pc)))
___VECTORSET(v, ___FIX(51), ___FIX(offsetof(___processor_state_struct, na)))
___VECTORSET(v, ___FIX(52), ___FIX(offsetof(___processor_state_struct, handler_stack_limit)))
___VECTORSET(v, ___FIX(53), ___FIX(offsetof(___processor_state_struct, handler_heap_limit)))
___VECTORSET(v, ___FIX(54), ___FIX(offsetof(___processor_state_struct, handler_not_proc)))
___VECTORSET(v, ___FIX(55), ___FIX(offsetof(___processor_state_struct, handler_not_proc_glo)))
___VECTORSET(v, ___FIX(56), ___FIX(offsetof(___processor_state_struct, handler_wrong_nargs)))
___VECTORSET(v, ___FIX(57), ___FIX(offsetof(___processor_state_struct, handler_get_rest)))
___VECTORSET(v, ___FIX(58), ___FIX(offsetof(___processor_state_struct, handler_get_key)))
___VECTORSET(v, ___FIX(59), ___FIX(offsetof(___processor_state_struct, handler_get_key_rest)))
___VECTORSET(v, ___FIX(60), ___FIX(offsetof(___processor_state_struct, temp1)))
___VECTORSET(v, ___FIX(61), ___FIX(offsetof(___processor_state_struct, temp2)))
___VECTORSET(v, ___FIX(62), ___FIX(offsetof(___processor_state_struct, temp3)))
___VECTORSET(v, ___FIX(63), ___FIX(offsetof(___processor_state_struct, temp4)))
#if defined(___GENERATIONAL_GC) && ___GENERATIONAL_GC
___VECTORSET(v, ___FIX(64), ___FIX(1))
___VECTORSET(v, ___FIX(65), ___FIX(offsetof(___processor_state_struct, mem.wb_fast_base_)))
___VECTORSET(v, ___FIX(66), ___FIX(offsetof(___processor_state_struct, mem.wb_fast_mask_)))
___VECTORSET(v, ___FIX(67), ___FIX(offsetof(___processor_state_struct, mem.wb_hot_cards_)))
___VECTORSET(v, ___FIX(68), ___FIX(offsetof(___processor_state_struct, mem.wb_hot_still_obj_)))
___VECTORSET(v, ___FIX(69), ___FIX(___GC_CARD_SHIFT_WORDS))
___VECTORSET(v, ___FIX(70), ___FIX(offsetof(___processor_state_struct, mem.satb_active_)))
___VECTORSET(v, ___FIX(71), ___FIX(offsetof(___processor_state_struct, mem.local_young_escaped_)))
___VECTORSET(v, ___FIX(72), ___FIX(offsetof(___processor_state_struct, mem.gc_glo_hints_.overflow)))
#else
___VECTORSET(v, ___FIX(64), ___FIX(0))
___VECTORSET(v, ___FIX(65), ___FIX(0))
___VECTORSET(v, ___FIX(66), ___FIX(0))
___VECTORSET(v, ___FIX(67), ___FIX(0))
___VECTORSET(v, ___FIX(68), ___FIX(0))
___VECTORSET(v, ___FIX(69), ___FIX(0))
___VECTORSET(v, ___FIX(70), ___FIX(0))
___VECTORSET(v, ___FIX(71), ___FIX(0))
___VECTORSET(v, ___FIX(72), ___FIX(0))
#endif
___VECTORSET(v, ___FIX(73), ___FIX(___TB))
___VECTORSET(v, ___FIX(74), ___FIX(___TB_FIXNUM))
___VECTORSET(v, ___FIX(75), ___FIX(___tFIXNUM))
___VECTORSET(v, ___FIX(76), ___FIX(___tSUBTYPED))
___VECTORSET(v, ___FIX(77), ___FIX(___tVECTOR))
___VECTORSET(v, ___FIX(78), ___FIX(___tSPECIAL))
___VECTORSET(v, ___FIX(79), ___FIX(___tPAIR))
___VECTORSET(v, ___FIX(80), ___FIX(___tFLONUM))
___VECTORSET(v, ___FIX(81), ___FIX(___CHR(0)))
___VECTORSET(v, ___FIX(82), ___FIX(___FAL))
___VECTORSET(v, ___FIX(83), ___FIX(___TRU))
___VECTORSET(v, ___FIX(84), ___FIX(___NUL))
___VECTORSET(v, ___FIX(85), ___FIX(___EOF))
___VECTORSET(v, ___FIX(86), ___FIX(___VOID))
___VECTORSET(v, ___FIX(87), ___FIX(___ABSENT))
___VECTORSET(v, ___FIX(88), ___FIX(___UNB1))
___VECTORSET(v, ___FIX(89), ___FIX(___UNB2))
___VECTORSET(v, ___FIX(90), ___FIX(___OPTIONAL))
___VECTORSET(v, ___FIX(91), ___FIX(___KEYOBJ))
___VECTORSET(v, ___FIX(92), ___FIX(___REST))
#ifdef ___MISSING
___VECTORSET(v, ___FIX(93), ___FIX(___MISSING))
#else
___VECTORSET(v, ___FIX(93), ___FIX(0))
#endif
___VECTORSET(v, ___FIX(94), ___FIX(___UNUSED))
___VECTORSET(v, ___FIX(95), ___FIX(___DELETED))
___VECTORSET(v, ___FIX(96), ___FIX(___HTB))
___VECTORSET(v, ___FIX(97), ___FIX(___LF))
___VECTORSET(v, ___FIX(98), ___FIX(___LCS))
___VECTORSET(v, ___FIX(99), ___FIX(___PERM))
___VECTORSET(v, ___FIX(100), ___FIX(___MOVABLE0))
___VECTORSET(v, ___FIX(101), ___FIX(___MOVABLE1))
___VECTORSET(v, ___FIX(102), ___FIX(___STILL))
___VECTORSET(v, ___FIX(103), ___FIX(___sVECTOR))
___VECTORSET(v, ___FIX(104), ___FIX(___sPAIR))
___VECTORSET(v, ___FIX(105), ___FIX(___sRATNUM))
___VECTORSET(v, ___FIX(106), ___FIX(___sCPXNUM))
___VECTORSET(v, ___FIX(107), ___FIX(___sSTRUCTURE))
___VECTORSET(v, ___FIX(108), ___FIX(___sBOXVALUES))
___VECTORSET(v, ___FIX(109), ___FIX(___sSYMBOL))
___VECTORSET(v, ___FIX(110), ___FIX(___sKEYWORD))
___VECTORSET(v, ___FIX(111), ___FIX(___sPROCEDURE))
___VECTORSET(v, ___FIX(112), ___FIX(___sRETURN))
___VECTORSET(v, ___FIX(113), ___FIX(___sSTRING))
___VECTORSET(v, ___FIX(114), ___FIX(___sBIGNUM))
___VECTORSET(v, ___FIX(115), ___FIX(___sFLONUM))
___VECTORSET(v, ___FIX(116), ___FIX(___sS8VECTOR))
___VECTORSET(v, ___FIX(117), ___FIX(___sU8VECTOR))
___VECTORSET(v, ___FIX(118), ___FIX(___sS16VECTOR))
___VECTORSET(v, ___FIX(119), ___FIX(___sU16VECTOR))
___VECTORSET(v, ___FIX(120), ___FIX(___sS32VECTOR))
___VECTORSET(v, ___FIX(121), ___FIX(___sU32VECTOR))
___VECTORSET(v, ___FIX(122), ___FIX(___sS64VECTOR))
___VECTORSET(v, ___FIX(123), ___FIX(___sU64VECTOR))
___VECTORSET(v, ___FIX(124), ___FIX(___sF32VECTOR))
___VECTORSET(v, ___FIX(125), ___FIX(___sF64VECTOR))
___VECTORSET(v, ___FIX(126), ___FIX(___CLO_FREEVARS))
#if defined(__aarch64__) && !defined(___BIG_ENDIAN)
___VECTORSET(v, ___FIX(127), ___FIX(1))
#elif defined(__x86_64__) && !defined(___BIG_ENDIAN)
___VECTORSET(v, ___FIX(127), ___FIX(2))
#else
___VECTORSET(v, ___FIX(127), ___FIX(0))
#endif
#if defined(__APPLE__)
___VECTORSET(v, ___FIX(128), ___FIX(1))
#elif defined(__ELF__)
___VECTORSET(v, ___FIX(128), ___FIX(2))
#else
___VECTORSET(v, ___FIX(128), ___FIX(0))
#endif
#if defined(___SINGLE_VM) && defined(___TRUST_C_TCO) && defined(___INLINE_JUMPS) && defined(___SUPPORT_LABEL_VALUES) && !defined(___USE_LABEL_VALUES) && ___HOST_PROC_PARAMS_IN_REGS >= 9 && (defined(__aarch64__) || defined(__clang__))
___VECTORSET(v, ___FIX(129), ___FIX(1))
#else
___VECTORSET(v, ___FIX(129), ___FIX(0))
#endif
#if defined(__ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__)
{
  int mv = __ENVIRONMENT_MAC_OS_X_VERSION_MIN_REQUIRED__;
  int maj = mv / 10000;
  int min = (mv / 100) % 100;
  int pat = mv % 100;
  ___VECTORSET(v, ___FIX(130), ___FIX((maj << 16) | (min << 8) | pat))
}
#else
___VECTORSET(v, ___FIX(130), ___FIX(0x000e0000))
#endif
___VECTORSET(v, ___FIX(131), ___FIX(___FIX_WIDTH))
___VECTORSET(v, ___FIX(132), ___FIX(offsetof(___module_struct, version)))
___VECTORSET(v, ___FIX(133), ___FIX(offsetof(___module_struct, kind)))
___VECTORSET(v, ___FIX(134), ___FIX(offsetof(___module_struct, sizeof_module_struct)))
___VECTORSET(v, ___FIX(135), ___FIX(offsetof(___module_struct, sizeof_global_state_struct)))
___VECTORSET(v, ___FIX(136), ___FIX(offsetof(___module_struct, sizeof_virtual_machine_state_struct)))
___VECTORSET(v, ___FIX(137), ___FIX(offsetof(___module_struct, sizeof_processor_state_struct)))
___VECTORSET(v, ___FIX(138), ___FIX(___PAIR_SIZE))
___VECTORSET(v, ___FIX(139), ___FIX(___PAIR_BODY))
___VECTORSET(v, ___FIX(140), ___FIX(___PAIR_CDR))
___VECTORSET(v, ___FIX(141), ___FIX(___PAIR_CAR))
___VECTORSET(v, ___FIX(142), ___FIX(___SUBTYPED_BODY))
___VECTORSET(v, ___FIX(143), ___FIX(___FLONUM_SIZE))
___VECTORSET(v, ___FIX(144), ___FIX(___BOX_SIZE))
___VECTORSET(v, ___FIX(145), ___FIX(___SYMBOL_SIZE))
___VECTORSET(v, ___FIX(146), ___FIX(___KEYWORD_SIZE))
___VECTORSET(v, ___FIX(147), ___FIX(___RATNUM_SIZE))
___VECTORSET(v, ___FIX(148), ___FIX(___CPXNUM_SIZE))
___VECTORSET(v, ___FIX(149), ___FIX(___SB))
___VECTORSET(v, ___FIX(150), ___FIX(___NBPARMS_WIDTH))
___VECTORSET(v, ___FIX(151), ___FIX(___KIND_WIDTH))
___VECTORSET(v, ___FIX(152), ___FIX(___IFD_FS_WIDTH))
___VECTORSET(v, ___FIX(153), ___FIX(___OFD_FS_WIDTH))
___VECTORSET(v, ___FIX(154), ___FIX(___RETN))
___VECTORSET(v, ___FIX(155), ___FIX(___RETI))
___VECTORSET(v, ___FIX(156), ___FIX(___RETT))
___VECTORSET(v, ___FIX(157), ___FIX(___NB_GVM_REGS))
___VECTORSET(v, ___FIX(158), ___FIX(___sCONTINUATION))
___VECTORSET(v, ___FIX(159), ___FIX(___sPROMISE))
___VECTORSET(v, ___FIX(160), ___FIX(offsetof(___processor_state_struct, handler_force)))
___VECTORSET(v, ___FIX(161), ___FIX(offsetof(___processor_state_struct, processor_scmobj) + (___SUBTYPED_BODY + ___PROCESSOR_CURRENT_THREAD) * ___WS))
___VECTORSET(v, ___FIX(162), ___FIX(___TYPE_ID))
___VECTORSET(v, ___FIX(163), ___FIX(___TYPE_FLAGS))
___VECTORSET(v, ___FIX(164), ___FIX(___TYPE_SUPER))
___VECTORSET(v, ___FIX(165), ___FIX(___SYMKEY_NAME))
___VECTORSET(v, ___FIX(166), ___FIX(___SYMKEY_HASH))
___VECTORSET(v, ___FIX(167), ___FIX(___SYMBOL_GLOBAL))
___VECTORSET(v, ___FIX(168), ___FIX(___PROMISE_STATE))
___VECTORSET(v, ___FIX(169), ___FIX(___PROMISE_STATE_SIZE))
___VECTORSET(v, ___FIX(170), ___FIX(___CLO_LOWLEVEL_TRAMPOLINE_SIZE))
___VECTORSET(v, ___FIX(171), ___FIX(___TYPE_NAME))
___VECTORSET(v, ___FIX(172), ___FIX(___TYPE_FIELDS))
#if ___GENERATIONAL_GC
___VECTORSET(v, ___FIX(173), ___FIX(offsetof(___global_state_struct, ___gc_store_barrier_trap)))
#else
___VECTORSET(v, ___FIX(173), ___FIX(0))
#endif
#if ___GENERATIONAL_GC && defined(___GC_SATB_STACK_BREAK_BARRIER)
___VECTORSET(v, ___FIX(174), ___FIX(offsetof(___global_state_struct, ___gc_satb_imm_trap)))
___VECTORSET(v, ___FIX(175), ___FIX(offsetof(___global_state_struct, ___gc_satb_barrier_val)))
#else
___VECTORSET(v, ___FIX(174), ___FIX(0))
___VECTORSET(v, ___FIX(175), ___FIX(0))
#endif
___VECTORSET(v, ___FIX(176), ___FIX(offsetof(___global_state_struct, ___round)))
___VECTORSET(v, ___FIX(177), ___FIX(offsetof(___processor_state_struct, type_cache[___CHAR_INPUT_PORT_TYPE_CACHE])))
___VECTORSET(v, ___FIX(178), ___FIX(offsetof(___processor_state_struct, type_cache[___CHAR_OUTPUT_PORT_TYPE_CACHE])))
___return(___TRU);
" ) vec)
                     (begin
                       (vector-set! vec 127
                                    (case (vector-ref vec 127)
                                      ((1) 'arm64)
                                      ((2) 'x86-64)
                                      (else #f)))
                       (vector-set! vec 128
                                    (case (vector-ref vec 128)
                                      ((1) 'macho64)
                                      ((2) 'elf64)
                                      (else #f)))
                       vec)
                     #f))))
        (set! **cached-host-native-abi-layout v)
        v)))

(define (**compilation-target)
  (##compilation-target))

(define (**compilation-extra-info)
  (##compilation-extra-info))

(define (**macro-compilation-ctx-supply-modules ctx)
  (macro-compilation-ctx-supply-modules ctx))

(define (**macro-compilation-ctx-supply-modules-set! ctx supply-modules)
  (macro-compilation-ctx-supply-modules-set! ctx supply-modules))

(define (**macro-compilation-ctx-demand-modules ctx)
  (macro-compilation-ctx-demand-modules ctx))

(define (**macro-compilation-ctx-demand-modules-set! ctx demand-modules)
  (macro-compilation-ctx-demand-modules-set! ctx demand-modules))

(define (**macro-compilation-ctx-meta-info ctx)
  (macro-compilation-ctx-meta-info ctx))

(define (**macro-compilation-ctx-meta-info-set! ctx meta-info)
  (macro-compilation-ctx-meta-info-set! ctx meta-info))

(define (**meta-info->alist meta-info)
  (##meta-info->alist meta-info))

(define (**macro-compilation-ctx-module-ref ctx)
  (macro-compilation-ctx-module-ref ctx))

(define (**macro-compilation-ctx-module-ref-set! ctx module-ref)
  (macro-compilation-ctx-module-ref-set! ctx module-ref))

(define (**macro-compilation-ctx-module-aliases ctx)
  (macro-compilation-ctx-module-aliases ctx))

(define (**macro-compilation-ctx-module-aliases-set! ctx module-aliases)
  (macro-compilation-ctx-module-aliases-set! ctx module-aliases))

(define (**macro-compilation-ctx-target ctx)
  (macro-compilation-ctx-target ctx))

(define (**macro-compilation-ctx-target-set! ctx target)
  (macro-compilation-ctx-target-set! ctx target))

(define (**macro-compilation-ctx-extra-info ctx)
  (macro-compilation-ctx-extra-info ctx))

(define (**macro-compilation-ctx-extra-info-set! ctx extra-info)
  (macro-compilation-ctx-extra-info-set! ctx extra-info))

;"

;;;============================================================================
;;; File: "_t-native/buf.scm"
;;; Growable little-endian binary buffer, local label fixups, and relocations
;;; shared across native ISA encoders and object-file writers.
;;;============================================================================

;; Use generic arithmetic across _t-native/ so 64-bit bitmasks, IEEE-754 bits,
;; and negative shifted object tags never overflow 61-bit Gambit fixnums.
;; Restored to (fixnum) at the end of _t-native/driver.scm.
(##declare (generic))

;; An nbuf holds:
;;   bytes  : u8vector (power-of-2 growth)
;;   len    : current byte offset
;;   labels : eq?-table mapping label-sym -> byte offset
;;   fixups : list of (offset kind label-sym) resolved after code emission
;;   relocs : list of (offset kind sym-name addend) for object writer

(define (make-nbuf #!optional (init-cap 256))
  (vector (make-u8vector init-cap 0) 0 (make-table 'test: eq?) '() '()))

(define (nbuf-bytes b)  (vector-ref b 0))
(define (nbuf-len b)    (vector-ref b 1))
(define (nbuf-labels b) (vector-ref b 2))
(define (nbuf-fixups b) (vector-ref b 3))
(define (nbuf-relocs b) (vector-ref b 4))

(define (nbuf-ensure! b extra)
  (let* ((bytes (vector-ref b 0))
         (len   (vector-ref b 1))
         (need  (+ len extra))
         (cap   (u8vector-length bytes)))
    (if (> need cap)
        (let loop ((new-cap (* cap 2)))
          (if (< new-cap need)
              (loop (* new-cap 2))
              (let ((nb (make-u8vector new-cap 0)))
                (subu8vector-move! bytes 0 len nb 0)
                (vector-set! b 0 nb)))))))

(define (nbuf-u8! b v)
  (nbuf-ensure! b 1)
  (let ((len (vector-ref b 1)))
    (u8vector-set! (vector-ref b 0) len (bitwise-and v #xff))
    (vector-set! b 1 (+ len 1))))

(define (nbuf-u16! b v)
  (nbuf-ensure! b 2)
  (let ((bytes (vector-ref b 0))
        (len   (vector-ref b 1)))
    (u8vector-set! bytes len       (bitwise-and v #xff))
    (u8vector-set! bytes (+ len 1) (bitwise-and (arithmetic-shift v -8) #xff))
    (vector-set! b 1 (+ len 2))))

(define (nbuf-u32! b v)
  (nbuf-ensure! b 4)
  (let ((bytes (vector-ref b 0))
        (len   (vector-ref b 1)))
    (u8vector-set! bytes len       (bitwise-and v #xff))
    (u8vector-set! bytes (+ len 1) (bitwise-and (arithmetic-shift v -8) #xff))
    (u8vector-set! bytes (+ len 2) (bitwise-and (arithmetic-shift v -16) #xff))
    (u8vector-set! bytes (+ len 3) (bitwise-and (arithmetic-shift v -24) #xff))
    (vector-set! b 1 (+ len 4))))

(define (nbuf-u64! b v)
  (nbuf-ensure! b 8)
  (let ((bytes (vector-ref b 0))
        (len   (vector-ref b 1)))
    (u8vector-set! bytes len       (bitwise-and v #xff))
    (u8vector-set! bytes (+ len 1) (bitwise-and (arithmetic-shift v -8) #xff))
    (u8vector-set! bytes (+ len 2) (bitwise-and (arithmetic-shift v -16) #xff))
    (u8vector-set! bytes (+ len 3) (bitwise-and (arithmetic-shift v -24) #xff))
    (u8vector-set! bytes (+ len 4) (bitwise-and (arithmetic-shift v -32) #xff))
    (u8vector-set! bytes (+ len 5) (bitwise-and (arithmetic-shift v -40) #xff))
    (u8vector-set! bytes (+ len 6) (bitwise-and (arithmetic-shift v -48) #xff))
    (u8vector-set! bytes (+ len 7) (bitwise-and (arithmetic-shift v -56) #xff))
    (vector-set! b 1 (+ len 8))))

(define (nbuf-put-u32! b off v)
  (let ((bytes (vector-ref b 0)))
    (u8vector-set! bytes off       (bitwise-and v #xff))
    (u8vector-set! bytes (+ off 1) (bitwise-and (arithmetic-shift v -8) #xff))
    (u8vector-set! bytes (+ off 2) (bitwise-and (arithmetic-shift v -16) #xff))
    (u8vector-set! bytes (+ off 3) (bitwise-and (arithmetic-shift v -24) #xff))))

(define (nbuf-get-u32 b off)
  (let ((bytes (vector-ref b 0)))
    (+ (u8vector-ref bytes off)
       (arithmetic-shift (u8vector-ref bytes (+ off 1)) 8)
       (arithmetic-shift (u8vector-ref bytes (+ off 2)) 16)
       (arithmetic-shift (u8vector-ref bytes (+ off 3)) 24))))

(define (nbuf-zeros! b n)
  (if (> n 0)
      (begin
        (nbuf-ensure! b n)
        (let ((bytes (vector-ref b 0))
              (len   (vector-ref b 1)))
          (let loop ((i 0))
            (if (< i n)
                (begin
                  (u8vector-set! bytes (+ len i) 0)
                  (loop (+ i 1)))))
          (vector-set! b 1 (+ len n))))))

(define (nbuf-bytes! b u8v)
  (let ((n (u8vector-length u8v)))
    (if (> n 0)
        (begin
          (nbuf-ensure! b n)
          (subu8vector-move! u8v 0 n (vector-ref b 0) (vector-ref b 1))
          (vector-set! b 1 (+ (vector-ref b 1) n))))))

(define (nbuf-str->utf8 str)
  (let* ((len (string-length str))
         (tmp (make-nbuf (+ len 8))))
    (let loop ((i 0))
      (if (< i len)
          (let ((cp (char->integer (string-ref str i))))
            (cond
              ((< cp #x80)
               (nbuf-u8! tmp cp))
              ((< cp #x800)
               (nbuf-u8! tmp (bitwise-ior #xc0 (arithmetic-shift cp -6)))
               (nbuf-u8! tmp (bitwise-ior #x80 (bitwise-and cp #x3f))))
              ((< cp #x10000)
               (nbuf-u8! tmp (bitwise-ior #xe0 (arithmetic-shift cp -12)))
               (nbuf-u8! tmp (bitwise-ior #x80 (bitwise-and (arithmetic-shift cp -6) #x3f)))
               (nbuf-u8! tmp (bitwise-ior #x80 (bitwise-and cp #x3f))))
              (else
               (nbuf-u8! tmp (bitwise-ior #xf0 (arithmetic-shift cp -18)))
               (nbuf-u8! tmp (bitwise-ior #x80 (bitwise-and (arithmetic-shift cp -12) #x3f)))
               (nbuf-u8! tmp (bitwise-ior #x80 (bitwise-and (arithmetic-shift cp -6) #x3f)))
               (nbuf-u8! tmp (bitwise-ior #x80 (bitwise-and cp #x3f)))))
            (loop (+ i 1)))))
    (nbuf->u8vector tmp)))

(define (nbuf-cstring! b str)
  (let* ((u8v (nbuf-str->utf8 str))
         (off (vector-ref b 1)))
    (nbuf-bytes! b u8v)
    (nbuf-u8! b 0)
    off))

(define (nbuf-fixed-string! b str width)
  (let* ((u8v (nbuf-str->utf8 str))
         (n   (min width (u8vector-length u8v))))
    (nbuf-ensure! b width)
    (let ((bytes (vector-ref b 0))
          (len   (vector-ref b 1)))
      (subu8vector-move! u8v 0 n bytes len)
      (let loop ((i n))
        (if (< i width)
            (begin
              (u8vector-set! bytes (+ len i) 0)
              (loop (+ i 1)))))
      (vector-set! b 1 (+ len width)))))

(define (nbuf-align! b align #!optional (fill 0))
  (let ((rem (modulo (vector-ref b 1) align)))
    (if (> rem 0)
        (let ((n (- align rem)))
          (if (= fill 0)
              (nbuf-zeros! b n)
              (let loop ((i 0))
                (if (< i n)
                    (begin
                      (nbuf-u8! b fill)
                      (loop (+ i 1))))))))))

(define (x64-align-nop! b align)
  (nbuf-align! b align #x90))

(define (nbuf-label! b lbl)
  (table-set! (vector-ref b 2) lbl (vector-ref b 1)))

(define (nbuf-fixup! b off kind lbl)
  (vector-set! b 3 (cons (list off kind lbl) (vector-ref b 3))))

(define (nbuf-reloc! b off kind sym-name #!optional (addend 0))
  (vector-set! b 4 (cons (list off kind sym-name addend) (vector-ref b 4))))

(define (nbuf-ptr64! b sym-name #!optional (addend 0))
  (let ((off (vector-ref b 1)))
    (nbuf-reloc! b off 'abs64 sym-name addend)
    (nbuf-u64! b addend)))

(define (nbuf->u8vector b)
  (let* ((len (vector-ref b 1))
         (out (make-u8vector len 0)))
    (subu8vector-move! (vector-ref b 0) 0 len out 0)
    out))

;; Container-neutral object file builder (shared by Mach-O64 and ELF64 writers).
;; Sections:
;;   text    : nbuf (.text / __TEXT,__text)
;;   cstring : nbuf (.rodata.str1.1 / __TEXT,__cstring)
;;   const   : nbuf (.rodata / __TEXT,__const)
;;   data    : nbuf (.data / __DATA,__data)
;;   bss-len : integer (.bss / __DATA,__bss)
;;   defs    : list of (name sect-sym offset global?)
(define (nobj-align-up x align)
  (let ((mask (- align 1)))
    (bitwise-and (+ x mask) (bitwise-not mask))))

(define (make-nobj)
  (vector (make-nbuf 1024) ;; 0: text
          (make-nbuf 128)  ;; 1: cstring
          (make-nbuf 128)  ;; 2: const
          (make-nbuf 512)  ;; 3: data
          0                ;; 4: bss-len
          '()))            ;; 5: defs

(define (nobj-text o)    (vector-ref o 0))
(define (nobj-cstring o) (vector-ref o 1))
(define (nobj-const o)   (vector-ref o 2))
(define (nobj-data o)    (vector-ref o 3))
(define (nobj-bss-len o) (vector-ref o 4))
(define (nobj-defs o)    (vector-ref o 5))

(define (nobj-def-sym! o name sect-sym offset global?)
  (vector-set! o 5 (cons (list name sect-sym offset global?) (vector-ref o 5))))

(define (nobj-alloc-bss! o name size #!optional (align 8) (global? #f))
  (let* ((cur (nobj-align-up (vector-ref o 4) align)))
    (vector-set! o 4 (+ cur size))
    (nobj-def-sym! o name 'bss cur global?)
    cur))

(define (nobj-add-cstring! o sym-name str)
  (let ((off (nbuf-cstring! (nobj-cstring o) str)))
    (nobj-def-sym! o sym-name 'cstring off #f)
    off))

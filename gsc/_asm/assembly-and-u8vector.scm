(define (asm-assemble-to-u8vector cb)
  (let* ((len (asm-assemble cb))
         (u8v (make-u8vector len 0)))
    (let loop ((lst (cdr (asm-code-block-stream cb)))
               (pos 0))
        (if (pair? lst)
            (let ((x (car lst)))
              (if (vector? x)
                  (let ((kind (vector-ref x 0)))
                    (if (not (eq? kind 'listing))
                        (compiler-internal-error
                         "asm-write-code, code stream not assembled"))
                    (loop (cdr lst) pos))
                  (begin
                    (u8vector-set! u8v pos x)
                    (loop (cdr lst) (fx+ pos 1)))))
            u8v))))

;; (asm-write-hex-file cb filename) writes the code in a file using
;; the intel hex file format.

#;
(define (asm-write-hex-file cb filename)
  (with-output-to-file filename
    (lambda ()

      (define (print-digit n)
        (display (string-ref "0123456789ABCDEF" n)))

      (define (print-byte n)
        (print-digit (fxquotient n 16))
        (print-digit (fxmodulo n 16)))

      (define (print-line type addr bytes)
        (let ((n (length bytes))
              (addr-hi (fxquotient addr 256))
              (addr-lo (fxmodulo addr 256)))
          (display ":")
          (print-byte n)
          (print-byte addr-hi)
          (print-byte addr-lo)
          (print-byte type)
          (for-each print-byte bytes)
          (let ((sum
                 (fxmodulo (fx- (apply fx+ n addr-hi addr-lo type bytes)) 256)))
            (print-byte sum)
            (newline))))

      (let loop ((lst (cdr (asm-code-block-stream cb)))
                 (pos (asm-code-block-start-pos cb))
                 (rev-bytes '()))
        (if (pair? lst)
            (let ((x (car lst)))
              (if (vector? x)
                  (let ((kind (vector-ref x 0)))
                    (if (not (eq? kind 'listing))
                        (compiler-internal-error
                         "asm-write-hex-file, code stream not assembled"))
                    (loop (cdr lst)
                          pos
                          rev-bytes))
                  (let ((new-pos
                         (fx+ pos 1))
                        (new-rev-bytes
                         (cons x
                               (if (fx= (fxmodulo pos 16) 0)
                                   (begin
                                     (print-line 0
                                                 (fx- pos (length rev-bytes))
                                                 (reverse rev-bytes))
                                     '())
                                   rev-bytes))))
                    (loop (cdr lst)
                          new-pos
                          new-rev-bytes))))
            (begin
              (if (pair? rev-bytes)
                  (print-line 0
                              (fx- pos (length rev-bytes))
                              (reverse rev-bytes)))
              (print-line 1 0 '())
              pos))))))

;; Utilities.

(define (asm-make-stream) ;; create an empty stream
  (let ((x (cons '() '())))
    (set-car! x x)
    x))

(define (asm-code-extend cb item) ;; add an item at the end of current code stream
  (let* ((stream (asm-code-block-stream cb))
         (tail (car stream))
         (cell (cons item '())))
    (set-cdr! tail cell)
    (set-car! stream cell)))

(declare (generic)) ;; following code operates on bignums and flonums

(define (asm-signed8? n) ;; is n a signed 8 bit integer?
  (and (<= #x-80 n) (<= n #x7f)))

(define (asm-signed16? n) ;; is n a signed 16 bit integer?
  (and (<= #x-8000 n) (<= n #x7fff)))

(define (asm-signed32? n) ;; is n a signed 32 bit integer?
  (and (<= #x-80000000 n) (<= n #x7fffffff)))

(define (asm-signed-lo8 n) ;; return low 8 bits of n as a signed integer
  (- (bitwise-and (+ n #x80) #xff)
     #x80))

(define (asm-unsigned-lo8 n) ;; return low 8 bits of n as an unsigned integer
  (bitwise-and n #xff))

(define (asm-signed-lo16 n) ;; return low 16 bits of n as a signed integer
  (- (bitwise-and (+ n #x8000) #xffff)
     #x8000))

(define (asm-unsigned-lo16 n) ;; return low 16 bits of n as an unsigned integer
  (bitwise-and n #xffff))

(define (asm-signed-lo32 n) ;; return low 32 bits of n as a signed integer
  (- (bitwise-and (+ n #x80000000) #xffffffff)
     #x80000000))

(define (asm-unsigned-lo32 n) ;; return low 32 bits of n as an unsigned integer
  (bitwise-and n #xffffffff))

(define (asm-signed-lo64 n) ;; return low 64 bits of n as a signed integer
  (- (bitwise-and (+ n #x8000000000000000) #xffffffffffffffff)
     #x8000000000000000))

(define (asm-unsigned-lo64 n) ;; return low 64 bits of n as an unsigned integer
  (bitwise-and n #xffffffffffffffff))

(define (asm-signed-lo n width) ;; return low "width" bits of n as a signed integer
  (case width
    ((8)
     (asm-signed-lo8 n))
    ((16)
     (asm-signed-lo16 n))
    ((32)
     (asm-signed-lo32 n))
    ((64)
     (asm-signed-lo64 n))
    (else
     (error "unsupported width" width))))

(define (asm-unsigned-lo n width) ;; return low "width" bits of n
  (case width
    ((8)
     (asm-unsigned-lo8 n))
    ((16)
     (asm-unsigned-lo16 n))
    ((32)
     (asm-unsigned-lo32 n))
    ((64)
     (asm-unsigned-lo64 n))
    (else
     (error "unsupported width" width))))

;; TODO: improve implementation of following procedures

(define (asm-bits-0-to-7 n) ;; return bits 0 to 7 of a signed integer
  (modulo n #x100))

(define (asm-bits-8-and-up n) ;; return bits 8 and up of a signed integer
  (if (>= n 0)
      (quotient n #x100)
      (- (quotient (+ n 1) #x100) 1)))

(define (asm-bits-16-and-up n) ;; return bits 16 and up of a signed integer
  (if (>= n 0)
      (quotient n #x10000)
      (- (quotient (+ n 1) #x10000) 1)))

(define (asm-bits-32-and-up n) ;; return bits 32 and up of a signed integer
  (if (>= n 0)
      (quotient n #x100000000)
      (- (quotient (+ n 1) #x100000000) 1)))

;; The following procedures convert floating point numbers into their
;; ANSI-IEEE Std 754-1985 representation (32 bit and 64 bit floats).
;; They perform bignum and flonum arithmetic.

(define asm-inexact-+2   (exact->inexact 2))
(define asm-inexact--2   (exact->inexact -2))
(define asm-inexact-+1   (exact->inexact 1))
(define asm-inexact-+1/2 (exact->inexact (/ 1 2)))
(define asm-inexact-+0   (exact->inexact 0))

(define (asm-float->inexact-exponential-format x f64?)
  (let* ((e-bits (if f64? 11 8))
         (e-bias (- (expt 2 (- e-bits 1)) 1)))

    (define (float-copysign x y)
      (if (negative? y)
          (- x)
          x))

    (define (exp-form-pos x y i)
      (let ((i*2 (+ i i)))
        (let ((z (if (and (not (< e-bias i*2))
                          (not (< x y)))
                     (exp-form-pos x (* y y) i*2)
                     (vector x 0 1))))
          (let ((a (vector-ref z 0)) (b (vector-ref z 1)))
            (let ((i+b (+ i b)))
              (if (and (not (< e-bias i+b))
                       (not (< a y)))
                  (begin
                    (vector-set! z 0 (/ a y))
                    (vector-set! z 1 i+b)))
              z)))))

    (define (exp-form-neg x y i)
      (let ((i*2 (+ i i)))
        (let ((z (if (and (< i*2 (- e-bias 1))
                          (< x y))
                     (exp-form-neg x (* y y) i*2)
                     (vector x 0 1))))
          (let ((a (vector-ref z 0)) (b (vector-ref z 1)))
            (let ((i+b (+ i b)))
              (if (and (< i+b (- e-bias 1))
                       (< a y))
                  (begin
                    (vector-set! z 0 (/ a y))
                    (vector-set! z 1 i+b)))
              z)))))

    (define (exp-form x)
      (if (< x asm-inexact-+1)
          (let ((z (exp-form-neg x asm-inexact-+1/2 1)))
            (vector-set! z 0 (* asm-inexact-+2 (vector-ref z 0)))
            (vector-set! z 1 (- -1 (vector-ref z 1)))
            z)
          (exp-form-pos x asm-inexact-+2 1)))

    (if (negative? (float-copysign asm-inexact-+1 x))
        (let ((z (exp-form (float-copysign x asm-inexact-+1))))
          (vector-set! z 2 -1)
          z)
        (exp-form x))))

(define (asm-float->exact-exponential-format x f64?)
  (let* ((z      (asm-float->inexact-exponential-format x f64?))
         (m-bits (if f64? 52 23))
         (e-bits (if f64? 11 8)))

    (let ((y (vector-ref z 0)))
      (if (not (< y asm-inexact-+2)) ;; +inf.0 or +nan.0?
          (begin
            (if (< asm-inexact-+0 y)
                (vector-set! z 0 (expt 2 m-bits))              ;; +inf.0
                (vector-set! z 0 (- (* (expt 2 m-bits) 2) 1))) ;; +nan.0
            (vector-set! z 1 (expt 2 (- e-bits 1))))
          (vector-set! z 0
                       (truncate
                        (inexact->exact
                         (* (vector-ref z 0)
                            (exact->inexact (expt 2 m-bits)))))))
      (vector-set! z 1 (- (vector-ref z 1) m-bits))
      z)))

(define (asm-float->bits x f64?)
  (let ((m-bits (if f64? 52 23))
        (e-bits (if f64? 11 8)))

    (define (bits a b)
      (let ((m-min (expt 2 m-bits)))
        (if (< a m-min)
          a
          (+ (- a m-min)
             (* (+ (+ b m-bits) (- (expt 2 (- e-bits 1)) 1))
                m-min)))))

    (let* ((z (asm-float->exact-exponential-format x f64?))
           (y (bits (vector-ref z 0) (vector-ref z 1))))
      (if (negative? (vector-ref z 2))
        (+ (expt 2 (+ e-bits m-bits)) y)
        y))))

;;;============================================================================

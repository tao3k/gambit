(define (targ-obj-subtype-integer obj)

  (define (err)
    (compiler-internal-error
     "targ-obj-subtype-integer, unknown subtyped object 'obj'" obj))

  (case (targ-obj-type obj)
    ((pair)
     1)
    ((subtyped)
     (case (targ-obj-subtype obj)
       ((vector)     0)
       ((ratnum)     2)
       ((cpxnum)     3)
       ((structure)  4)
       ((box)        5)
       ((symbol)     8)
       ((keyword)    9)
       ((procedure) 14)
       ((string)    19)
       ((s8vector)  20)
       ((u8vector)  21)
       ((s16vector) 22)
       ((u16vector) 23)
       ((s32vector) 24)
       ((u32vector) 25)
       ((s64vector) 26)
       ((u64vector) 27)
       ((f32vector) 28)
       ((f64vector) 29)
       ((flonum)    30)
       ((bignum)    31)
       (else        (err))))
    (else
     (err))))

;; The targ-hash hashing function implements an adaptation of the
;; FNV1a hash algorithm (see
;; https://tools.ietf.org/html/draft-eastlake-fnv-12).  Instead of
;; iterating over bytes, an iteration over Unicode code points is
;; used.  This will give the same result if the string contains only
;; ISO-8859-1 characters.  However, only the lower 29 bits of the
;; standard 32 bit FNV1a algorithm are returned so the result fits in
;; a fixnum on a 32 bit word architecture.
;;
;; Note: The function targ-hash must return the same value as the
;; functions "hash_UTF_8_string" and "hash_scheme_string" in
;; lib/setup.c, and the function "##string=?-hash" in lib/_system.scm .

(define (targ-hash str)

  ;; FNV1a 32 bit constants adapted to fit in 29 bits (tagged 32 bit fixnums)

  (define fnv1a-prime-fixnum32        #x01000193)
  (define fnv1a-offset-basis-fixnum32 #x011C9DC5)

  (let loop ((i 0)
             (h fnv1a-offset-basis-fixnum32))
    (if (< i (string-length str))
        (loop (+ i 1)
              (bitwise-and
               targ-max-fixnum32
               (* fnv1a-prime-fixnum32
                  (bitwise-xor h
                               (character->unicode (string-ref str i))))))
        h)))

(define (targ-build-gc-map slots live?)
  (let loop ((i 0)
             (2^i 1)
             (lst slots)
             (gc-map 0))
    (if (pair? lst)
      (let ((var (car lst)))
        (loop (+ i 1)
              (* 2^i 2)
              (cdr lst)
              (if (live? i var)
                (+ gc-map 2^i)
                gc-map)))
      gc-map)))

(define (targ-build-gc-map-all-live fs)
  (- (expt 2 fs) 1))

(define (targ-make-frame-spec kind fs link gc-map)
  ;; Freeze the physical contract once, after semantic liveness is complete.
  ;; The emitter must not reinterpret an unvalidated positional return vector.
  (if (not (and (memq kind '(normal task internal))
                (integer? fs) (exact? fs) (<= 0 fs) (< fs 16384)
                (integer? link) (exact? link) (<= 0 link) (< link 16384)
                (integer? gc-map) (exact? gc-map) (<= 0 gc-map)))
      (compiler-internal-error "invalid frame specification"))
  (let* ((actual-fs (if (eq? kind 'internal) (targ-internal-fs fs) fs))
         ;; Never emit an inline IFD whose encoding collides with the
         ;; unresolved OFD placeholder ___IFD(kind, 0, 0, 0).
         (out-of-line? (or (> actual-fs targ-max-inline-fs)
                           (and (= fs 0) (= link 0) (= gc-map 0)))))
    (if (not (and (< link actual-fs)
                  (< gc-map (expt 2 actual-fs))))
        (compiler-internal-error "frame link or root map outside frame"))
    (vector 'frame-spec kind fs actual-fs link gc-map out-of-line?)))

(define (targ-frame-spec-kind spec) (vector-ref spec 1))
(define (targ-frame-spec-stored-fs spec) (vector-ref spec 2))
(define (targ-frame-spec-actual-fs spec) (vector-ref spec 3))
(define (targ-frame-spec-link spec) (vector-ref spec 4))
(define (targ-frame-spec-gc-map spec) (vector-ref spec 5))
(define (targ-frame-spec-out-of-line? spec) (vector-ref spec 6))
(define (targ-frame-spec-chunks spec)
  ;; Materialize at emission, not for every frame in the retained module plan.
  (if (targ-frame-spec-out-of-line? spec)
      (targ-gc-map-chunks (targ-frame-spec-gc-map spec)
                          (targ-frame-spec-actual-fs spec))
      '()))

(define (targ-gc-map-chunks gc-map actual-fs)

  (define bits-per-chunk 32)
  (define two^32 4294967296)

  (define (build-chunks gc-map fs)
    (if (<= fs 0)
      '()
      (cons (remainder gc-map two^32)
            (build-chunks (quotient gc-map two^32) (- fs bits-per-chunk)))))

  (build-chunks gc-map actual-fs))

(define (targ-internal-fs fs)
  (+ (targ-align-frame fs)
     (targ-align-frame-without-reserve (+ (targ-nb-gvm-regs) 1))))

(define (targ-align-frame fs)
  (* (quotient (+ fs (- targ-frame-alignment 1))
               targ-frame-alignment)
     targ-frame-alignment))

(define (targ-align-frame-without-reserve fs)
  (- (targ-align-frame (+ fs targ-frame-reserve))
     targ-frame-reserve))

(define targ-min-word-size-in-bits
  (* targ-min-word-size targ-bits-per-byte))

(define targ-max-inline-fs
  (- targ-min-word-size-in-bits
     (+ 2 ; 2 bits needed for tag
        (* 2 ; space for fs and link
           (targ-ceiling-log2 targ-min-word-size-in-bits)))))

;;;----------------------------------------------------------------------------

(define-prim (##smallest-prime-no-less-than n) ;; n >= 3
  (let loop1 ((n (if (##fxeven? n) (##fx+ n 1) n)))
    (let loop2 ((d 3))
      (cond ((##fx< n (##fx* d d))
             n)
            ((##fxzero? (##fxmodulo n d))
             (loop1 (##fx+ n 2)))
            (else
             (loop2 (##fx+ d 2)))))))

(##define-macro (define-loose-smallest-prime-no-less-than max-param res)
  (let* ((resm1 (- res 1))
         (2^resm1 (expt 2 resm1))
         (2^resm1-1 (- 2^resm1 1)))

    (define (to-expo n)
      (let ((len (integer-length n)))
        (cons (arithmetic-shift n (- res len)) len)))

    (define (from-expo-lo x)
      (arithmetic-shift (car x) (- (cdr x) res)))

    (define (from-expo-hi x)
      (- (from-expo-lo (cons (+ 1 (car x)) (cdr x))) 1))

    (define (smallest-prime-no-less-than n) ;; n >= 3
      (let loop1 ((n (if (even? n) (+ n 1) n)))
        (let loop2 ((d 3))
          (cond ((< n (* d d))
                 n)
                ((zero? (modulo n d))
                 (loop1 (+ n 2)))
                (else
                 (loop2 (+ d 2)))))))

    (define (vector-of-primes)
      (let loop ((i 0) (lst '()))
        (let* ((n (+ 2^resm1 i))
               (x (cons (+ 2^resm1 (bitwise-and 2^resm1-1 n))
                        (+ resm1 (arithmetic-shift n (- resm1)))))
               (lo (from-expo-lo x)))
          (if (<= lo max-param)
              (let* ((hi (from-expo-hi x))
                     (p (smallest-prime-no-less-than hi)))
                ;;(pp (list i n x lo '.. hi p))
                (loop (+ i 1) (cons p lst)))
              (list->vector (reverse lst))))))

    `(define-prim (##loose-smallest-prime-no-less-than n)
       (let* ((primes ',(vector-of-primes))
              (len (##fxlength n))
              (shift (##fx- len ,res)))
         (if (##fx< shift 0)
             (##vector-ref primes 0)
             (let ((i (##fx+ (##fxand (##fxarithmetic-shift-right n shift)
                                      ,2^resm1-1)
                             (##fxarithmetic-shift-left shift ,resm1))))
               (if (##fx< i (##vector-length primes))
                   (##vector-ref primes i)
                   #f)))))))

(define-loose-smallest-prime-no-less-than 4294967295 4)

(define-prim (##gc-hash-table-resize! gcht loads)
  (let* ((count
          (macro-gc-hash-table-count gcht))
         (n
          (##fx+ 1
                 (##flonum->fixnum
                  (##fl/ (##fixnum->flonum count)
                         (##f64vector-ref loads 1))))))
    (##gc-hash-table-allocate
     n
     (##fxand
      (macro-gc-hash-table-flags gcht)
      (##fxand
       255 ;; never propagate transient Bit-8+ cursor-pin counts
       (##fxnot ;; remove the following flags
        (##fxior
         (macro-gc-hash-table-flag-key-moved)
         (##fxior
          (macro-gc-hash-table-flag-entry-deleted)
          (macro-gc-hash-table-flag-need-rehash))))))
     loads)))

(define-prim (##gc-hash-table-allocate n flags loads)
  (if (##fx< (macro-gc-hash-table-minimal-size) n)
      (let ((size
             (##loose-smallest-prime-no-less-than n)))
        (if (##not size)
            (##raise-heap-overflow-exception)
            (let* ((min-count
                    (##flonum->fixnum
                     (##fl* (##fixnum->flonum size)
                            (##f64vector-ref loads 0))))
                   (free
                    (##flonum->fixnum
                     (##fl* (##fixnum->flonum
                             (##fx- size
                                    (macro-gc-hash-table-minimal-free)))
                            (##f64vector-ref loads 2)))))
              (macro-gc-hash-table-make
               flags
               0
               min-count
               free
               size))))
      (macro-gc-hash-table-make-minimal
       flags
       0)))

(define-prim (##gc-hash-table-allocate2 size flags loads)
  (if (##fx< (macro-gc-hash-table-minimal-size) size)
      (let* ((min-count
              (##flonum->fixnum
               (##fl* (##fixnum->flonum size)
                      (##f64vector-ref loads 0))))
             (free
              (##flonum->fixnum
               (##fl* (##fixnum->flonum
                       (##fx- size
                              (macro-gc-hash-table-minimal-free)))
                      (##f64vector-ref loads 2)))))
        (macro-gc-hash-table-make
         flags
         0
         min-count
         free
         size))
      (macro-gc-hash-table-make-minimal
       flags
       0)))

;; Bit 8 (256) of the gc-hash-table flags fixnum is the exclusive in-situ
;; rehash lock; bits 9+ (unit 512) count active physical cursors/readers.
;; A lookup may claim Bit 8 and rehash in situ only while bits 9+ are zero.
;; Updates use atomic CAS on slot 1 (___GCHASHTABLE_FLAGS) paired with
;; ##dynamic-wind so exceptions, one-shot/multi-shot call/cc escapes, and
;; concurrent SMP readers can neither leak, underflow, nor race with rehash.

(define-prim (##gc-hash-table-cursor-pin! gcht)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___SCMOBJ ht = ___ARG1;
___VOLATILE ___WORD *flags_ptr =
  ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_FLAGS_FIELD(ht));
for (;;)
  {
    ___WORD flags = ___WORD_LOAD_ACQUIRE(flags_ptr);
    if (!___FIXZEROP(___FIXAND(flags, ___FIX(___GCHASHTABLE_FLAG_REHASHING))))
      {
        ___CPU_RELAX();
        continue;
      }
    if (___WORD_CAS_ACQUIRE(flags_ptr,
                            flags,
                            ___FIXADD(flags, ___FIX(___GCHASHTABLE_CURSOR_UNIT))))
      break;
  }
___RESULT = ___VOID;
end-of-code
   gcht))

(define-prim (##gc-hash-table-cursor-unpin! gcht)
  (##declare (not interrupts-enabled))
  (##c-code #<<end-of-code
___SCMOBJ ht = ___ARG1;
___VOLATILE ___WORD *flags_ptr =
  ___CAST(___VOLATILE ___WORD*, &___GCHASHTABLE_FLAGS_FIELD(ht));
___WORD flags = ___WORD_LOAD_ACQUIRE(flags_ptr);
if (!___FIXLT(flags, ___FIX(___GCHASHTABLE_CURSOR_UNIT)))
  (void)___WORD_FETCH_ADD_RELEASE(flags_ptr,
                                  -___FIX(___GCHASHTABLE_CURSOR_UNIT));
___RESULT = ___VOID;
end-of-code
   gcht))

(define-prim (##gc-hash-table-for-each proc gcht)
  (##declare (not interrupts-enabled))
  (if (##gc-hash-table? gcht)
      (##dynamic-wind
       (lambda () (##gc-hash-table-cursor-pin! gcht))
       (lambda ()
         (##declare (not interrupts-enabled))
         (let loop ((i (macro-gc-hash-table-key0)))
           (if (##fx< i (##gc-hash-table-length gcht))
               (let ((key (##gc-hash-table-field-ref gcht i)))
                 (if (and (##not (##eq? key (macro-unused-obj)))
                          (##not (##eq? key (macro-deleted-obj))))
                     (proc key
                           (##gc-hash-table-field-ref gcht (##fx+ i 1))))
                 (let ()
                   (##declare (interrupts-enabled))
                   (loop (##fx+ i 2))))
               (##void))))
       (lambda () (##gc-hash-table-cursor-unpin! gcht)))
      (##void)))

(define-prim (##gc-hash-table-search proc gcht)
  (##declare (not interrupts-enabled))
  (if (##gc-hash-table? gcht)
      (##dynamic-wind
       (lambda () (##gc-hash-table-cursor-pin! gcht))
       (lambda ()
         (##declare (not interrupts-enabled))
         (let loop ((i (macro-gc-hash-table-key0)))
           (if (##fx< i (##gc-hash-table-length gcht))
               (let ((key (##gc-hash-table-field-ref gcht i)))
                 (or (and (##not (##eq? key (macro-unused-obj)))
                          (##not (##eq? key (macro-deleted-obj)))
                          (proc key
                                (##gc-hash-table-field-ref
                                 gcht
                                 (##fx+ i 1))))
                     (let ()
                       (##declare (interrupts-enabled))
                       (loop (##fx+ i 2)))))
               #f)))
       (lambda () (##gc-hash-table-cursor-unpin! gcht)))
      #f))

(define-prim (##gc-hash-table-foldl f base proc gcht)
  (##declare (not interrupts-enabled))
  (if (##gc-hash-table? gcht)
      (##dynamic-wind
       (lambda () (##gc-hash-table-cursor-pin! gcht))
       (lambda ()
         (##declare (not interrupts-enabled))
         (let loop ((i (macro-gc-hash-table-key0)) (base base))
           (if (##fx< i (##gc-hash-table-length gcht))
               (let ((key (##gc-hash-table-field-ref gcht i)))
                 (if (and (##not (##eq? key (macro-unused-obj)))
                          (##not (##eq? key (macro-deleted-obj))))
                     (let ((new-base
                            (f base
                               (proc key
                                     (##gc-hash-table-field-ref
                                      gcht
                                      (##fx+ i 1))))))
                       (##declare (interrupts-enabled))
                       (loop (##fx+ i 2) new-base))
                     (let ()
                       (##declare (interrupts-enabled))
                       (loop (##fx+ i 2) base))))
               base)))
       (lambda () (##gc-hash-table-cursor-unpin! gcht)))
      base))


(implement-library-type-invalid-hash-number-exception)

(define-prim (##raise-invalid-hash-number-exception proc . args)
  (##extract-procedure-and-arguments
   proc
   args
   #f
   #f
   #f
   (lambda (procedure arguments dummy1 dummy2 dummy3)
     (macro-raise
      (macro-make-invalid-hash-number-exception
       procedure
       arguments)))))

(define-prim (##mem-allocated? obj))

(##define-macro (macro-gc-hash-table-make-minimal flags count)
  `(##gc-hash-table-make
    ,flags
    ,count
    0 ;; min-count
    3 ;; free = (- (macro-gc-hash-table-minimal-size)
      ;;           (macro-gc-hash-table-minimal-free))
    (macro-gc-hash-table-minimal-size)))

(##define-macro (macro-gc-hash-table-make flags count min-count free size)
  `(##gc-hash-table-make ,flags ,count ,min-count ,free ,size))

(define-prim (##gc-hash-table-make flags count min-count free size)
  (##declare (not interrupts-enabled))
  (let ((gcht (##c-code #<<end-of-code

___SCMOBJ flags;
___SCMOBJ count;
___SCMOBJ min_count;
___SCMOBJ free;
___SCMOBJ size;
___SIZE_TS i;
___SIZE_TS n;
___SCMOBJ result;
___POP_ARGS5(flags,count,min_count,free,size);
n = ___GCHASHTABLE_KEY0 + (___INT(size) << 1);
if (___INT(size) > ((___CAST(___WORD, ___LMASK>>(___LF+___LWS)) - ___GCHASHTABLE_KEY0) >> 1))
  result = ___FIX(___HEAP_OVERFLOW_ERR); /* requested object is too big! */
else
  {
    ___SIZE_TS words = n + 1;
    if (words > ___MSECTION_BIGGEST)
      {
        ___FRAME_STORE_RA(___R0)
        ___W_ALL
        result = ___EXT(___alloc_scmobj) (___ps, ___sWEAK, n<<___LWS);
        ___R_ALL
        ___SET_R0(___FRAME_FETCH_RA)
        if (!___FIXNUMP(result))
          ___still_obj_refcount_dec (result);
      }
    else
      {
        ___BOOL overflow = 0;
        ___hp += words;
        if (___hp > ___ps->heap_limit)
          {
            ___FRAME_STORE_RA(___R0)
            ___W_ALL
            overflow = ___heap_limit (___PSPNC) && ___garbage_collect (___PSP 0);
            ___R_ALL
            ___SET_R0(___FRAME_FETCH_RA)
          }
        else
          ___hp -= words;
        if (overflow)
          result = ___FIX(___HEAP_OVERFLOW_ERR);
        else
          {
            result = ___SUBTYPED_FROM_START(___hp);
            ___SUBTYPED_HEADER_SET(result, ___MAKE_HD_WORDS(n, ___sWEAK));
            ___hp += words;
          }
      }
  }
if (!___FIXNUMP(result))
  {
    ___SCMOBJ *body = ___CAST(___SCMOBJ*, ___BODY_AS(result,___tSUBTYPED));

    body[___GCHASHTABLE_NEXT]      = ___FIX(0);
    body[___GCHASHTABLE_FLAGS]     = flags;
    body[___GCHASHTABLE_COUNT]     = count;
    body[___GCHASHTABLE_MIN_COUNT] = min_count;
    body[___GCHASHTABLE_FREE]      = free;

    for (i=___GCHASHTABLE_KEY0; i<n; i++)
      body[i] = ___UNUSED;
  }
___RESULT = result;
___PUSH_ARGS5(flags,count,min_count,free,size);

end-of-code
)))
    (if (##fixnum? gcht)
      (begin
        (##raise-heap-overflow-exception)
        (##gc-hash-table-make flags count min-count free size))
      gcht)))

(define-prim (##gc-hash-table-length gcht)
  ;;TODO: update to new gcht primitives
  (##structure-length gcht))

(define-prim (##gc-hash-table-field-ref gcht i)
  ;;TODO: update to new gcht primitives
  (##unchecked-structure-ref gcht i #f #f))

(define-prim (##gc-hash-table-field-set! gcht i val)
  ;;TODO: update to new gcht primitives
  (##unchecked-structure-set! gcht val i #f #f))

(##define-macro (macro-gc-hash-table-size gcht)
  `(##fxwraplogical-shift-right
    (##fx- (##gc-hash-table-length ,gcht) (macro-gc-hash-table-key0))
    1))

(##define-macro (macro-gc-hash-table-key-ref gcht i*2)
  `(##gc-hash-table-field-ref ,gcht (##fx+ ,i*2 (macro-gc-hash-table-key0))))
(##define-macro (macro-gc-hash-table-key-set! gcht i*2 x)
  `(##gc-hash-table-field-set! ,gcht (##fx+ ,i*2 (macro-gc-hash-table-key0)) ,x))

(##define-macro (macro-gc-hash-table-val-ref gcht i*2)
  `(##gc-hash-table-field-ref ,gcht (##fx+ ,i*2 (macro-gc-hash-table-val0))))
(##define-macro (macro-gc-hash-table-val-set! gcht i*2 x)
  `(##gc-hash-table-field-set! ,gcht (##fx+ ,i*2 (macro-gc-hash-table-val0)) ,x))

(define-prim (##gc-hash-table-ref gcht key))
(define-prim (##gc-hash-table-set! gcht key val))
(define-prim (##gc-hash-table-union! gcht key1 key2))
(define-prim (##gc-hash-table-find! gcht key1 key2))
(define-prim (##gc-hash-table-rehash! gcht-src gcht-dst))

(define-prim (##explode-gc-hash-table gcht)
  (##declare (not interrupts-enabled))
  (##dynamic-wind
   (lambda () (##gc-hash-table-cursor-pin! gcht))
   (lambda ()
     (##declare (not interrupts-enabled))
     (let ((len (##gc-hash-table-length gcht)))
       (let loop ((i (macro-gc-hash-table-key0))
                  (key-vals '()))
         (if (##fx< i len)
             (let ((key (##gc-hash-table-field-ref gcht i)))
               (if (and (##not (##eq? key (macro-unused-obj)))
                        (##not (##eq? key (macro-deleted-obj))))
                   (let ((val (##gc-hash-table-field-ref gcht (##fx+ i 1))))
                     (let ((new-key-vals (##cons (##cons key val) key-vals)))
                       (##declare (interrupts-enabled))
                       (loop (##fx+ i 2) new-key-vals)))
                   (let ()
                     (##declare (interrupts-enabled))
                     (loop (##fx+ i 2) key-vals))))
             (let ((size
                    (macro-gc-hash-table-size gcht))
                   (flags
                    (##fxand (macro-gc-hash-table-flags gcht) 255))
                   (count
                    (macro-gc-hash-table-count gcht))
                   (min-count
                    (macro-gc-hash-table-min-count gcht))
                   (free
                    (macro-gc-hash-table-free gcht)))
               (##declare (interrupts-enabled))
               (##vector size flags count min-count free key-vals))))))
   (lambda () (##gc-hash-table-cursor-unpin! gcht))))

(define-prim (##gc-hash-table-reconstruction-begin count min-count free size)
  ;; Own strong references to installed keys/values across allocation safepoints
  ;; until payload construction completes and final flags are published.
  (##gc-hash-table-make
   (macro-gc-hash-table-flag-mem-alloc-keys)
   count min-count free size))

(define-prim (##gc-hash-table-reconstruction-commit! gcht flags)
  (##declare (not interrupts-enabled))
  (macro-gc-hash-table-flags-set!
   gcht
   (##fxior (##fxand flags 255)
            (##fx+ (macro-gc-hash-table-flag-key-moved)
                   (macro-gc-hash-table-flag-need-rehash))))
  gcht)

(define-prim (##implode-gc-hash-table re fields)
  (let ((size (##vector-ref fields 0))
        (flags (##vector-ref fields 1))
        (count (##vector-ref fields 2))
        (min-count (##vector-ref fields 3))
        (free (##vector-ref fields 4))
        (key-vals (##vector-ref fields 5)))
    (let ((gcht (##gc-hash-table-reconstruction-begin count min-count free size)))
      (let loop ((i (macro-gc-hash-table-key0))
                 (key-vals key-vals))
        (if (##pair? key-vals)
            (let ((key-val (##car key-vals)))
              (let ((key (##car key-val))
                    (val (##cdr key-val)))
                (##gc-hash-table-field-set! gcht i key)
                (##gc-hash-table-field-set! gcht (##fx+ i 1) val)
                (loop (##fx+ i 2) (##cdr key-vals))))
            (##gc-hash-table-reconstruction-commit! gcht flags))))))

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
;; Updates use atomic CAS on slot 1 (___GCHASHTABLE_FLAGS) paired with
;; ##dynamic-wind so exceptions, continuations, and concurrent readers cannot
;; leak, underflow, or race with in-situ rehash.

(macro-case-target
 ((c C)
  (cond-expand
   (enable-smp
    (define-prim (##gc-hash-table-flags-acquire gcht)
      (##declare (not interrupts-enabled))
      (##c-code
       "___RESULT = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, &___FIELD(SUBTYPED, ___ARG1, ___GCHASHTABLE_FLAGS)));"
       gcht)))
   (else
    (define-prim (##gc-hash-table-flags-acquire gcht)
      (macro-gc-hash-table-flags gcht)))))
 (else
  (define-prim (##gc-hash-table-flags-acquire gcht)
    (macro-gc-hash-table-flags gcht))))

(define-prim (##gc-hash-table-cursor-pin! gcht)
  (##declare (not interrupts-enabled))
  (let loop ((flags (##gc-hash-table-flags-acquire gcht)))
    (let* ((expected (##fxand flags (##fxnot 256)))
           (prev (##unchecked-structure-cas!
                  gcht
                  (##fx+ expected 512)
                  expected
                  1
                  #f
                  #f)))
      (if (##not (##eq? prev expected))
          (loop prev)))))

(define-prim (##gc-hash-table-cursor-unpin! gcht)
  (##declare (not interrupts-enabled))
  (let loop ((flags (##gc-hash-table-flags-acquire gcht)))
    (if (##fx>= flags 512)
        (let ((prev (##unchecked-structure-cas!
                     gcht
                     (##fx- flags 512)
                     flags
                     1
                     #f
                     #f)))
          (if (##not (##eq? prev flags))
              (loop prev))))))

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
                     (proc key (##gc-hash-table-field-ref gcht (##fx+ i 1))))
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
                          (proc key (##gc-hash-table-field-ref gcht (##fx+ i 1))))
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
                            (f base (proc key (##gc-hash-table-field-ref gcht (##fx+ i 1))))))
                       (##declare (interrupts-enabled))
                       (loop (##fx+ i 2) new-base))
                     (let ()
                       (##declare (interrupts-enabled))
                       (loop (##fx+ i 2) base))))
               base)))
       (lambda () (##gc-hash-table-cursor-unpin! gcht)))
      base))

(define-prim (##make-table-aux
              #!optional
              (size (macro-absent-obj))
              (init (macro-absent-obj))
              (weak-keys (macro-absent-obj))
              (weak-values (macro-absent-obj))
              (test (macro-absent-obj))
              (hash (macro-absent-obj))
              (min-load (macro-absent-obj))
              (max-load (macro-absent-obj)))

  (define-macro (macro-default-weak-keys)   0)
  (define-macro (macro-default-weak-values) 0)

  (define-macro (macro-default-min-load) 0.45)
  (define-macro (macro-default-max-load) 0.90)

  (define-macro (macro-load-range-lo)    0.05)
  (define-macro (macro-load-range-hi)    0.95)
  (define-macro (macro-load-min-max-gap) 0.20)

  (define (check-size arg-num)
    (if (##eq? size (macro-absent-obj))
        (check-weak-keys 0
                         arg-num)
        (let ((arg-num (##fx+ arg-num 2)))
          (macro-check-index
            size
            arg-num
            (make-table size: size
                        init: init
                        weak-keys: weak-keys
                        weak-values: weak-values
                        test: test
                        hash: hash
                        min-load: min-load
                        max-load: max-load)
            (check-weak-keys (##fxmin size 2000000) ;; avoid fixnum overflows
                             arg-num)))))

  (define (check-weak-keys siz arg-num)
    (if (##eq? weak-keys (macro-absent-obj))
        (check-weak-values siz
                           (macro-default-weak-keys)
                           arg-num)
        (let ((arg-num (##fx+ arg-num 2)))
          (check-weak-values siz
                             (if weak-keys
                                 (macro-gc-hash-table-flag-weak-keys)
                                 0)
                             arg-num))))

  (define (check-weak-values siz flags arg-num)
    (if (##eq? weak-values (macro-absent-obj))
        (check-test siz
                    (##fx+ flags
                           (macro-default-weak-values))
                    arg-num)
        (let ((arg-num (##fx+ arg-num 2)))
          (check-test siz
                      (##fx+ flags
                             (if weak-values
                                 (macro-gc-hash-table-flag-weak-vals)
                                 0))
                      arg-num))))

  (define (check-test siz flags arg-num)
    (if (##eq? test (macro-absent-obj))
        (check-hash siz
                    flags
                    ##equal?
                    arg-num)
        (let ((arg-num (##fx+ arg-num 2)))
          (macro-check-procedure
            test
            arg-num
            (make-table size: size
                        init: init
                        weak-keys: weak-keys
                        weak-values: weak-values
                        test: test
                        hash: hash
                        min-load: min-load
                        max-load: max-load)
            (check-hash siz
                        flags
                        test
                        arg-num)))))

  (define (check-hash siz flags test-fn arg-num)
    (if (##eq? hash (macro-absent-obj))
        (cond ((or (##eq? test-fn ##eq?) (##eq? test-fn eq?))
               (check-loads siz
                            flags
                            #f
                            #f
                            arg-num))
              ((or (##eq? test-fn ##eqv?) (##eq? test-fn eqv?))
               (check-loads siz
                            flags
                            test-fn
                            ##eqv?-hash
                            arg-num))
              ((or (##eq? test-fn ##equal?) (##eq? test-fn equal?))
               (check-loads siz
                            flags
                            test-fn
                            ##equal?-hash
                            arg-num))
              ((or (##eq? test-fn ##string=?) (##eq? test-fn string=?))
               (check-loads siz
                            flags
                            test-fn
                            string=?-hash
                            arg-num))
              ((or (##eq? test-fn ##string-ci=?) (##eq? test-fn string-ci=?))
               (check-loads siz
                            flags
                            test-fn
                            string-ci=?-hash
                            arg-num))
              (else
               (check-loads siz
                            flags
                            test-fn
                            ##generic-hash
                            arg-num)))
        (let ((arg-num (##fx+ arg-num 2)))
          (macro-check-procedure
            hash
            arg-num
            (make-table size: size
                        init: init
                        weak-keys: weak-keys
                        weak-values: weak-values
                        test: test
                        hash: hash
                        min-load: min-load
                        max-load: max-load)
            (check-loads siz
                         flags
                         test-fn
                         hash
                         arg-num)))))

  (define (check-loads siz flags test-fn hash-fn arg-num)
    (if (and (##eq? min-load (macro-absent-obj))
             (##eq? max-load (macro-absent-obj)))
        (checks-done siz
                     flags
                     test-fn
                     hash-fn
                     '#f64(.45 .6363961030678927 .9)
                     arg-num)
        (check-min-load siz
                        flags
                        test-fn
                        hash-fn
                        (##f64vector (macro-default-min-load)
                                     (macro-inexact-+0)
                                     (macro-default-max-load))
                        arg-num)))

  (define (check-min-load siz flags test-fn hash-fn loads arg-num)
    (if (##eq? min-load (macro-absent-obj))
        (check-max-load siz
                        flags
                        test-fn
                        hash-fn
                        loads
                        arg-num)
        (let ((arg-num (##fx+ arg-num 2)))
          (if (##not (##real? min-load))
              (##fail-check-real
               arg-num
               (##list size: size
                       init: init
                       weak-keys: weak-keys
                       weak-values: weak-values
                       test: test
                       hash: hash
                       min-load: min-load
                       max-load: max-load)
               make-table)
              (begin
                (##f64vector-set! loads 0 (macro-real->inexact min-load))
                (check-max-load siz
                                flags
                                test-fn
                                hash-fn
                                loads
                                arg-num))))))

  (define (check-max-load siz flags test-fn hash-fn loads arg-num)
    (if (##eq? max-load (macro-absent-obj))
        (check-loads-done siz
                          flags
                          test-fn
                          hash-fn
                          loads
                          arg-num)
        (let ((arg-num (##fx+ arg-num 2)))
          (if (##not (##real? max-load))
              (##fail-check-real
               arg-num
               (##list size: size
                       init: init
                       weak-keys: weak-keys
                       weak-values: weak-values
                       test: test
                       hash: hash
                       min-load: min-load
                       max-load: max-load)
               make-table)
              (begin
                (##f64vector-set! loads 2 (macro-real->inexact max-load))
                (check-loads-done siz
                                  flags
                                  test-fn
                                  hash-fn
                                  loads
                                  arg-num))))))

  (define (check-loads-done siz flags test-fn hash-fn loads arg-num)
    (##f64vector-set!
     loads
     0
     (##flmin (##fl- (macro-load-range-hi)
                     (macro-load-min-max-gap))
              (##flmax (macro-load-range-lo)
                       (##f64vector-ref loads 0))))
    (##f64vector-set!
     loads
     2
     (##flmin (macro-load-range-hi)
              (##flmax (##fl+ (##f64vector-ref loads 0)
                              (macro-load-min-max-gap))
                       (##f64vector-ref loads 2))))
    (##f64vector-set!
     loads
     1
     (##flsqrt (##fl* (##f64vector-ref loads 0)
                      (##f64vector-ref loads 2))))
    (checks-done siz
                 flags
                 test-fn
                 hash-fn
                 loads
                 arg-num))

  (define (checks-done siz flags test-fn hash-fn loads arg-num)
    ;; A true test-fn selects Scheme table hashing, not C address hashing.
    (macro-make-table (if test-fn
                          (##fxior flags (macro-gc-hash-table-flag-scheme-index))
                          flags)
                      test-fn
                      hash-fn
                      loads
                      siz
                      init))

  (check-size 0))


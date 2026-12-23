(include "#.scm")

(declare (standard-bindings)
         (extended-bindings)
         (block))

;;; Unit & SMP Adversarial Stress Test:
;;; Deterministic Zero-GC Hot-Path Isolation (`##with-zero-gc-region`,
;;; `##with-zero-gc-scratch-region`, `##zero-gc-region-stats`).

(define *sentinel-global* 12345)
(define *sentinel-ext-vec* (vector 100))

;; 1. Strict zero-allocation compiled hot-path kernel over pinned leaf still buffers.
(define (hot-unboxed-kernel fbuf ubuf iters)
  (declare (not safe) (fixnum) (flonum))
  (let ((n (f64vector-length fbuf)))
    (let loop ((k 0) (acc 0))
      (if (fx< k iters)
          (let* ((idx (fxmodulo k n))
                 (b (u8vector-ref ubuf idx)))
            (f64vector-set! fbuf idx
                            (flmin 100000.0 (fl+ (fl* (f64vector-ref fbuf idx) 1.0001) 0.5)))
            (u8vector-set! ubuf idx (fxand (fx+ b 1) 255))
            (loop (fx+ k 1) (fx+ acc (fxand b 7))))
          acc))))

;; 2. Scratch-arena hot-path kernel allocating temporary pairs inside private arena.
(define (hot-scratch-kernel ubuf n)
  (let loop ((i 0) (sum 0))
    (if (##fx< i n)
        (let* ((tmp (##cons i (##fx+ i 1)))
               (v (##fx+ (##car tmp) (##cdr tmp))))
          (##u8vector-set! ubuf (##fxmodulo i (##u8vector-length ubuf)) (##fxand v 255))
          (loop (##fx+ i 1) (##fx+ sum v)))
        sum)))

;; 3. Deliberate violation kernels for adversarial trap verification.
(define (bad-alloc-kernel n)
  (let loop ((i 0) (acc '()))
    (if (##fx< i n)
        (loop (##fx+ i 1) (##cons i acc))
        0)))

(define (bad-global-write-kernel x)
  (set! *sentinel-global* x)
  0)

(define (bad-ext-cas-imm-kernel x)
  (##vector-cas! *sentinel-ext-vec* 0 x 100)
  0)

(define (bad-ext-cas-ptr-escape-kernel x)
  (let ((local-pair (##cons x 99)))
    (##vector-cas! *sentinel-ext-vec* 0 local-pair 100)
    0))

(define (bad-ext-raw-inc-kernel x)
  (##vector-inc! *sentinel-ext-vec* 0 x)
  0)

(define (bad-ext-safe-inc-kernel x)
  (vector-inc! *sentinel-ext-vec* 0 x)
  0)

(define (bad-scratch-escape-kernel x)
  (##cons x 99))

(define (bad-nested-enclave-kernel x)
  (##with-zero-gc-region hot-return-arg x))

(define (hot-return-arg x)
  x)

(define (catch-violation thunk)
  (with-exception-catcher
   (lambda (e)
     (if (and (vector? e)
              (>= (vector-length e) 2)
              (eq? (vector-ref e 0) 'zero-gc-region-violation))
         (vector-ref e 1)
         -999))
   (lambda ()
     (thunk)
     0)))

;; Determine whether this file is running compiled (perm procedures) vs interpreted (gsi).
(define (perm-proc? p)
  (= (catch-violation (lambda () (##with-zero-gc-region p 7))) 0))

(let ((is-compiled (perm-proc? hot-return-arg)))
  ;; A. Builtin compiled permanent procedure works in BOTH gsi and gsc!
  (test-eqv (##with-zero-gc-region ##fx+ 19 23) 42)
  (test-eqv (##with-zero-gc-region ##fx* 6 7) 42)

  ;; B. Movable closure (capturing a runtime heap value) MUST be rejected with code 1.
  (let* ((captured (make-vector 1 99))
         (movable-clo (lambda (x) (fx+ x (vector-ref captured 0)))))
    (test-eqv (catch-violation (lambda () (##with-zero-gc-region movable-clo 1))) 1))

  ;; C. Movable argument (pair / movable vector) MUST be rejected with code 2.
  (test-eqv (catch-violation (lambda () (##with-zero-gc-region ##fx+ (cons 1 2) 3))) 2)
  (test-eqv (catch-violation (lambda () (##with-zero-gc-region ##fx+ (make-vector 4 0) 3))) 2)
  ;; Non-leaf still vector MUST ALSO be rejected with code 2.
  (let ((still-vec (##still-copy (make-vector 8 0))))
    (test-eqv (catch-violation (lambda () (##with-zero-gc-region ##fx+ still-vec 1))) 2))

  ;; D. Compiled-kernel full suite (strict zero-alloc, scratch arena, traps, SMP stress).
  (when is-compiled
    (let ((fbuf (##still-copy (make-f64vector 256 1.0)))
          (ubuf (##still-copy (make-u8vector 256 0))))
      ;; Strict zero-alloc execution on pinned leaf still buffers.
      (let ((acc (##with-zero-gc-region hot-unboxed-kernel fbuf ubuf 4096)))
        (test-eqv (fixnum? acc) #t)
        (test-eqv (u8vector-ref ubuf 0) 16))

      ;; Scratch-arena execution (allocates 200 temporary pairs inside private arena).
      (let ((sum (##with-zero-gc-scratch-region 4096 hot-scratch-kernel ubuf 200)))
        (test-eqv sum 40000)
        (let ((st (##zero-gc-region-stats)))
          (test-eqv (> (vector-ref st 2) 0) #t)
          (test-eqv (vector-ref st 3) 0)))

      ;; Trap 3: Allocation inside strict zero-alloc region.
      (test-eqv (catch-violation (lambda () (##with-zero-gc-region bad-alloc-kernel 16))) 3)

      ;; Trap 5: Forbidden external pointer/global write barrier trap BEFORE mutating!
      (set! *sentinel-global* 12345)
      (test-eqv (catch-violation (lambda () (##with-zero-gc-region bad-global-write-kernel 99999))) 5)
      (test-eqv *sentinel-global* 12345)

      ;; Trap 5 (atomic CAS / inc!): external vector CAS (immediate & arena-pointer escape)
      ;; and vector-inc! / ##vector-inc! MUST trap with code 5 BEFORE mutating!
      (vector-set! *sentinel-ext-vec* 0 100)
      (test-eqv (catch-violation (lambda () (##with-zero-gc-region bad-ext-cas-imm-kernel 200))) 5)
      (test-eqv (vector-ref *sentinel-ext-vec* 0) 100)
      (test-eqv (catch-violation
                 (lambda () (##with-zero-gc-scratch-region 4096 bad-ext-cas-ptr-escape-kernel 7)))
                5)
      (test-eqv (vector-ref *sentinel-ext-vec* 0) 100)
      (test-eqv (catch-violation (lambda () (##with-zero-gc-region bad-ext-raw-inc-kernel 1))) 5)
      (test-eqv (vector-ref *sentinel-ext-vec* 0) 100)
      (test-eqv (catch-violation (lambda () (##with-zero-gc-region bad-ext-safe-inc-kernel 1))) 5)
      (test-eqv (vector-ref *sentinel-ext-vec* 0) 100)

      ;; Trap 6: Returning a scratch-arena allocated pair MUST be rejected with ESCAPE (6).
      (test-eqv (catch-violation
                 (lambda () (##with-zero-gc-scratch-region 4096 bad-scratch-escape-kernel 7)))
                6)

      ;; Trap 7: Nested enclave call or wrong arity MUST trap cleanly with code 7.
      (test-eqv (catch-violation (lambda () (##with-zero-gc-region bad-nested-enclave-kernel 7))) 7)
      (test-eqv (catch-violation (lambda () (##with-zero-gc-region hot-return-arg 1 2 3))) 7)

      ;; E. Concurrent SMP Stress: Hot Core stays in Zero-GC Region while 3 background
      ;;    threads continuously trigger Minor GCs, Major SATB cycles, and explicit (##gc).
      (let* ((stop (##still-copy (make-u8vector 1 0)))
             (gc-done (##still-copy (make-u8vector 1 0)))
             (hot-fbuf (##still-copy (make-f64vector 512 2.0)))
             (hot-ubuf (##still-copy (make-u8vector 512 0)))
             (bg-workers
              (let mk ((i 0) (acc '()))
                (if (< i 3)
                    (mk (+ i 1)
                        (cons
                         (thread-start!
                          (make-thread
                           (lambda ()
                             (let loop ((round 0) (keep '()))
                               (if (= (u8vector-ref stop 0) 0)
                                   (let* ((v (make-vector 2048 round))
                                          (nkeep (if (= (modulo round 8) 0)
                                                     (cons v (if (> (length keep) 32) '() keep))
                                                     keep)))
                                     (when (and (= i 0) (= (modulo round 40) 0))
                                       (##gc)
                                       (u8vector-set! gc-done 0
                                                      (fxmin 255 (fx+ (u8vector-ref gc-done 0) 1))))
                                     (loop (+ round 1) nkeep))
                                   (length keep))))))
                         acc))
                    acc))))
        ;; Run at least 200 consecutive hot-region batches while ensuring background
        ;; GC threads observe at least one full (##gc) cycle even on 2-vCPU CI hosts.
        (let loop ((b 0) (total 0))
          (if (or (< b 200)
                  (and (< b 5000) (= (u8vector-ref gc-done 0) 0)))
              (let ((r (##with-zero-gc-region hot-unboxed-kernel hot-fbuf hot-ubuf 2048)))
                (when (= (modulo b 25) 0) (thread-yield!))
                (when (and (>= b 200) (= (u8vector-ref gc-done 0) 0))
                  (thread-sleep! 0.001))
                (loop (+ b 1) (fx+ total r)))
              (begin
                (u8vector-set! stop 0 1)
                (for-each thread-join! bg-workers)
                (test-eqv (fixnum? total) #t)
                (test-eqv (>= (u8vector-ref gc-done 0) 1) #t)
                ;; Verify post-exit normal heap mutation + GC stays 100% SATB-safe.
                (let ((post-v (make-vector 1024 total)))
                  (vector-set! post-v 0 (cons total (vector-ref (##zero-gc-region-stats) 0)))
                  (##gc)
                  (test-equal (car (vector-ref post-v 0)) total))
                (test-equal (vector-ref (##zero-gc-region-stats) 3) 0)))))))

  ;; Final telemetry sanity check (works in both gsi and gsc).
  (let ((st (##zero-gc-region-stats)))
    (test-eqv (vector? st) #t)
    (test-equal (vector-length st) 4)
    (test-eqv (>= (vector-ref st 0) 2) #t)
    (test-eqv (>= (vector-ref st 1) 4) #t)
    (test-equal (vector-ref st 3) 0)))

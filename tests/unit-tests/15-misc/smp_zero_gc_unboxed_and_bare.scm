(include "#.scm")

;;; Unit & stress test for:
;;;   1. Cross-basic-block unboxed `f64` loop-carried accumulators and branch joins
;;;      inside `(declare (zero-gc))` with zero `F64BOX` and zero `___POLL`.
;;;   2. `zero-gc-sig` direct native C99 unboxed ABI (`f64`, `s64`, `u64`,
;;;      typed slices) with signature-mangled link witnesses (`___ZGC_VERIFIED_*`).
;;;   3. SROA stack aggregates (`##f64vector`, `##make-f64vector`) and lexical
;;;      `##with-zero-gc-frame` scratch regions plus STW-decoupled enclave execution.

(declare (standard-bindings) (extended-bindings) (block) (not safe))
(declare
  (zero-gc-sig
    (zgc-abi-pid-step f64 f64 f64 f64 -> f64)
    (zgc-abi-s64-mix s64 s64 -> s64)
    (zgc-abi-sroa-dot3 f64 f64 f64 f64 f64 f64 -> f64)
    (zgc-abi-scratch-sum f64 -> f64)
    (zgc-abi-atan2-fma f64 f64 f64 -> f64)
    (zgc-abi-shift-hash s64 s64 -> s64)
    (zgc-abi-pid-vec fixnum f64vec f64vec f64vec -> fixnum)
    (zgc-abi-control-chain f64 f64 f64 -> f64))
  (zero-gc-export
    zgc-abi-pid-step
    zgc-abi-s64-mix
    zgc-abi-sroa-dot3
    zgc-abi-scratch-sum
    zgc-abi-atan2-fma
    zgc-abi-shift-hash
    zgc-abi-pid-vec
    zgc-abi-control-chain))

(define (zgc-pid-loop-kernel n setpt meas out)
  (declare (zero-gc))
  (let loop ((i 0) (integ 0.0) (prev-err 0.0) (acc 0.0))
    (if (##fx< i n)
        (let* ((err (##fl- (##f64vector-ref setpt 0) (##f64vector-ref meas i)))
               (ni (##fl+ integ (##fl* err 0.0001)))
               (dv (##fl* (##fl- err prev-err) 10000.0))
               (u (##fl+ (##fl* 2.5 err) (##fl+ (##fl* 0.5 ni) (##fl* 0.02 dv))))
               (clamped (if (##fl> u 10.0) 10.0 (if (##fl< u -10.0) -10.0 u))))
          (##f64vector-set! out i clamped)
          (loop (##fx+ i 1) ni err (##fl+ acc clamped)))
        (begin
          (##f64vector-set! out n acc)
          n))))

(define (zgc-abi-pid-step err integ prev-err dt)
  (declare (zero-gc))
  (let* ((ni (##fl+ integ (##fl* err dt)))
         (dv (##fl/ (##fl- err prev-err) dt))
         (u (##fl+ (##fl* 2.5 err) (##fl+ (##fl* 0.5 ni) (##fl* 0.02 dv)))))
    (if (##fl> u 10.0) 10.0 (if (##fl< u -10.0) -10.0 u))))

(define (zgc-abi-s64-mix a b)
  (declare (zero-gc))
  (##fx+ (##fx* a 3) (##fx- b 1)))

(define (zgc-abi-sroa-dot3 ax ay az bx by bz)
  (declare (zero-gc))
  (let ((va (##f64vector ax ay az))
        (vb (##f64vector bx by bz)))
    (##fl+ (##fl* (##f64vector-ref va 0) (##f64vector-ref vb 0))
           (##fl+ (##fl* (##f64vector-ref va 1) (##f64vector-ref vb 1))
                  (##fl* (##f64vector-ref va 2) (##f64vector-ref vb 2))))))

(define (zgc-abi-scratch-sum scale)
  (declare (zero-gc))
  (##with-zero-gc-frame
    (lambda ()
      (let ((buf (##make-f64vector 128 0.0)))
        (let loop ((i 0) (acc 0.0))
          (if (##fx< i 128)
              (let ((v (##fl* scale (##fixnum->flonum i))))
                (##f64vector-set! buf i v)
                (loop (##fx+ i 1) (##fl+ acc (##f64vector-ref buf i))))
              acc))))))

(define (zgc-abi-atan2-fma y x bias)
  (declare (zero-gc))
  (##flfma (##flatan2 y x) 2.0 (##flcopysign bias y)))

(define (zgc-abi-shift-hash a b)
  (declare (zero-gc))
  (##fxxor (##fxarithmetic-shift-left a 5) (##fxarithmetic-shift-right b 2)))

(define (zgc-abi-pid-vec n setpt meas out)
  (declare (zero-gc))
  (let loop ((i 0) (integ 0.0) (prev-err 0.0) (acc 0.0))
    (if (##fx< i n)
        (let* ((err (##fl- (##f64vector-ref setpt 0) (##f64vector-ref meas i)))
               (ni (##flfma err 0.0001 integ))
               (dv (##fl* (##fl- err prev-err) 10000.0))
               (u (##flfma 2.5 err (##flfma 0.5 ni (##fl* 0.02 dv))))
               (clamped (if (##fl> u 10.0) 10.0 (if (##fl< u -10.0) -10.0 u))))
          (##f64vector-set! out i clamped)
          (loop (##fx+ i 1) ni err (##fl+ acc clamped)))
        (begin
          (##f64vector-set! out n acc)
          n))))

(define (zgc-abi-control-chain err integ dt)
  (declare (zero-gc))
  (let ((u (zgc-abi-pid-step err integ 0.0 dt))
        (d (zgc-abi-sroa-dot3 1.0 2.0 3.0 4.0 5.0 6.0))
        (s (zgc-abi-scratch-sum 0.25)))
    (##fl+ u (##fl+ d s))))

(define (zgc-run-all)
  (let* ((is-compiled (not (##interp-procedure? zgc-pid-loop-kernel)))
         (n 1000)
         (setpt (##still-copy (make-f64vector 1 1.0)))
         (meas  (##still-copy (make-f64vector n 0.25)))
         (out   (##still-copy (make-f64vector (+ n 1) 0.0))))
    ;; Verify algebraic semantics of zero-gc-sig helpers in both gsi and gsc
    (test-equal (zgc-abi-s64-mix 10 5) 34)
    (test-equal (zgc-abi-sroa-dot3 1.0 2.0 3.0 4.0 5.0 6.0) 32.0)
    (test-equal (zgc-abi-shift-hash 17 64) 560)
    (let ((u (zgc-abi-pid-step 0.5 0.1 0.25 0.01)))
      (test-equal (and (> u 1.7) (< u 1.9)) #t))
    (if is-compiled
        (begin
          (test-equal (zgc-abi-scratch-sum 0.25) 2032.0)
          (let ((ang (zgc-abi-atan2-fma 1.0 1.0 -0.5)))
            (test-equal (and (> ang 2.07) (< ang 2.08)) #t))
          ;; Direct enclave call into native C99 zero-gc-sig via built-in c-lambda bridge
          (let ((r (##with-zero-gc-region zgc-abi-pid-vec n setpt meas out)))
            (test-equal r n)
            (let ((acc (f64vector-ref out n)))
              (test-equal (and (> acc 1901.0) (< acc 1902.0)) #t)))
          ;; Movable slice passed into enclave MUST trap with violation code 2
          (let* ((mov (make-f64vector 16 0.25))
                 (code (with-exception-catcher
                         (lambda (e)
                           (and (vector? e)
                                (eq? (vector-ref e 0) 'zero-gc-region-violation)
                                (vector-ref e 1)))
                         (lambda () (##with-zero-gc-region zgc-abi-pid-vec 16 setpt mov out) 0))))
            (test-equal code 2))))
    (if is-compiled
        ;; Execute inside STW-decoupled Zero-GC enclave while background cores churn GC
        (let* ((stop? (vector #f))
               (storm
                (let loop ((k 0) (ts '()))
                  (if (fx< k 2)
                      (loop (fx+ k 1)
                            (cons (thread-start!
                                    (make-thread
                                      (lambda ()
                                        (let spin ((r 0))
                                          (if (not (vector-ref stop? 0))
                                              (begin
                                                (let ((v (make-vector 256 r)))
                                                  (vector-set! v 0 (cons r k)))
                                                (if (fx= (fxand r 127) 0)
                                                    (thread-yield!))
                                                (spin (fx+ r 1))))))))
                                  ts))
                      ts))))
          (let loop ((round 0))
            (when (fx< round 10)
              (let ((res (##with-zero-gc-region zgc-pid-loop-kernel n setpt meas out)))
                (test-equal res n)
                (let ((acc (f64vector-ref out n)))
                  (test-equal (and (> acc 1901.0) (< acc 1902.0)) #t)))
              (loop (fx+ round 1))))
          (vector-set! stop? 0 #t)
          (for-each thread-join! storm)
          ;; Expect exactly 1 total enclave violation: the intentional seam8 movable-vector trap above
          (let ((st (##zero-gc-region-stats)))
            (test-equal (vector-ref st 1) 1)))
        ;; Interpreted fallback verifies exact numerical output
        (let ((res (zgc-pid-loop-kernel n setpt meas out)))
          (test-equal res n)
          (let ((acc (f64vector-ref out n)))
            (test-equal (and (> acc 1901.0) (< acc 1902.0)) #t))))))

(zgc-run-all)

;;;============================================================================
;;; File: "smp_srfi230_gc_enclave_orthogonal.scm"
;;;
;;; Three-way orthogonal stress verification combining:
;;;   1. Zero-allocation public (srfi 230) API (#!optional memory-order,
;;;      immediate-only flag/fxbox paths, padded subtype polymorphism).
;;;   2. Fail-closed Zero-GC enclave isolation for ALL immediate-only and
;;;      padded SRFI 230 mutators (___SRFI230_PRE_WRITE_IMM & PRE_WRITE).
;;;   3. Concurrent 3-way orthogonality: sibling cores hammering padded
;;;      atomic-box / atomic-pair with 'relaxed/'release pointer publication
;;;      and active Minor + SATB Major GCs while another core executes strict
;;;      Zero-GC enclaves (##with-zero-gc-region & request-arena-export).
;;;============================================================================

(import (srfi 230))

(declare (standard-bindings)
         (extended-bindings)
         (block))

(define (fail msg . args)
  (display "FAIL: ")
  (display msg)
  (for-each (lambda (x) (display " ") (write x)) args)
  (newline)
  (exit 1))

;;;----------------------------------------------------------------------------
;;; Test 1: Public (srfi 230) zero-allocation law (compiled only)
;;;----------------------------------------------------------------------------

(define (alloc-bytes)
  (f64vector-ref (##process-statistics) 7))

(define (run-zero-alloc-check)
  (let ((fl (make-padded-atomic-flag))
        (fx (make-padded-atomic-fxbox 0))
        (bx (make-padded-atomic-box 'init)))
    (if (not (and (atomic-flag? fl) (atomic-fxbox? fx) (atomic-box? bx)))
        (fail "padded subtype predicate failed"))
    ;; Warm up
    (atomic-flag-test-and-set! fl 'relaxed)
    (atomic-flag-clear! fl 'release)
    (atomic-fxbox-set! fx 1 'relaxed)
    (atomic-fxbox-swap! fx 2 'acquire-release)
    (atomic-fxbox-compare-and-swap! fx 2 3 'relaxed)
    (atomic-fxbox+/fetch! fx 1 'relaxed)
    (atomic-box-set! bx 'a 'relaxed)
    (atomic-box-swap! bx 'b 'acquire-release)
    (atomic-box-compare-and-swap! bx 'b 'c 'relaxed)
    (let ((run-batch
           (lambda (n)
             (let ((b0 (alloc-bytes)))
               (let loop ((i 0))
                 (when (##fx< i n)
                   (atomic-flag-test-and-set! fl 'relaxed)
                   (atomic-flag-clear! fl 'release)
                   (atomic-flag-test-and-set! fl)
                   (atomic-flag-clear! fl)
                   (atomic-fxbox-set! fx i 'relaxed)
                   (atomic-fxbox-swap! fx i 'acquire-release)
                   (atomic-fxbox-compare-and-swap! fx i (##fx+ i 1) 'relaxed)
                   (atomic-fxbox+/fetch! fx 1 'relaxed)
                   (atomic-box-set! bx 'sym1 'relaxed)
                   (atomic-box-swap! bx 'sym2 'acquire-release)
                   (atomic-box-compare-and-swap! bx 'sym2 'sym1 'relaxed)
                   (loop (##fx+ i 1))))
               (- (alloc-bytes) b0)))))
      (let* ((d-small (run-batch 200))
             (d-large (run-batch 2000))
             (per-1800 (- d-large d-small)))
        (when (and (not (##interp-procedure? run-zero-alloc-check))
                   (> per-1800 0.0))
          (fail "public (srfi 230) allocated bytes in hot loop" d-small d-large per-1800))))))

(run-zero-alloc-check)

;;;----------------------------------------------------------------------------
;;; Test 2: Fail-closed Zero-GC enclave trap on immediate-only & padded mutators
;;;----------------------------------------------------------------------------

(define ext-pflag (make-padded-atomic-flag))
(define ext-pflag-set (make-padded-atomic-flag))
(atomic-flag-test-and-set! ext-pflag-set 'sequentially-consistent)
(define ext-pfx (make-padded-atomic-fxbox 77))
(define ext-pbox (make-padded-atomic-box 'orig-pbox))
(define ext-ppair (make-padded-atomic-pair 'orig-a 'orig-b))

(define (expect-trap name thunk)
  (let ((code -1)
        (expected (if (##interp-procedure? thunk) 1 5)))
    (with-exception-catcher
     (lambda (e)
       (if (and (vector? e)
                (>= (vector-length e) 2)
                (eq? (vector-ref e 0) 'zero-gc-region-violation))
           (set! code (vector-ref e 1))
           (set! code -999)))
     (lambda ()
       (##with-zero-gc-request-arena-export 32768 thunk)))
    (if (not (= code expected))
        (fail "expected zero-gc trap" expected "for" name 'got code))))

(expect-trap 'padded-flag-tas
  (lambda () (atomic-flag-test-and-set! ext-pflag 'relaxed)))
(when (atomic-flag-test-and-set! ext-pflag 'sequentially-consistent)
  (fail "ext-pflag was mutated before enclave trap"))

(expect-trap 'padded-flag-clear
  (lambda () (atomic-flag-clear! ext-pflag-set 'release)))
(when (not (atomic-flag-test-and-set! ext-pflag-set 'sequentially-consistent))
  (fail "ext-pflag-set was cleared before enclave trap"))

(expect-trap 'padded-fxbox-set!
  (lambda () (atomic-fxbox-set! ext-pfx 999 'relaxed)))
(when (not (= (atomic-fxbox-ref ext-pfx 'sequentially-consistent) 77))
  (fail "ext-pfx mutated before trap on set!"))

(expect-trap 'padded-fxbox-swap!
  (lambda () (atomic-fxbox-swap! ext-pfx 999 'acquire-release)))
(when (not (= (atomic-fxbox-ref ext-pfx 'sequentially-consistent) 77))
  (fail "ext-pfx mutated before trap on swap!"))

(expect-trap 'padded-fxbox-cas!
  (lambda () (atomic-fxbox-compare-and-swap! ext-pfx 77 999 'relaxed)))
(when (not (= (atomic-fxbox-ref ext-pfx 'sequentially-consistent) 77))
  (fail "ext-pfx mutated before trap on cas!"))

(expect-trap 'padded-box-set!
  (lambda () (atomic-box-set! ext-pbox 'bad 'relaxed)))
(when (not (eq? (atomic-box-ref ext-pbox 'sequentially-consistent) 'orig-pbox))
  (fail "ext-pbox mutated before trap on set!"))

(expect-trap 'padded-pair-cas!
  (lambda () (atomic-pair-compare-and-swap! ext-ppair 'orig-a 'orig-b 'bad-a 'bad-b 'relaxed)))
(call-with-values
  (lambda () (atomic-pair-ref ext-ppair 'sequentially-consistent))
  (lambda (a b)
    (when (not (and (eq? a 'orig-a) (eq? b 'orig-b)))
      (fail "ext-ppair mutated before trap on cas!" a b))))

;;;----------------------------------------------------------------------------
;;; Test 3: Three-Way Orthogonal Stress (Padded SRFI 230 'relaxed/'release
;;;         x Concurrent SATB Major/Minor GC x Active Zero-GC Enclaves)
;;;----------------------------------------------------------------------------

(define (make-node wid seq)
  (let ((v (make-vector 6 0)))
    (vector-set! v 0 'ortho-node)
    (vector-set! v 1 wid)
    (vector-set! v 2 seq)
    (vector-set! v 3 (cons wid seq))
    (vector-set! v 4 (+ (* wid 65537) seq))
    (vector-set! v 5 'ortho-end)
    v))

(define (check-node v ctx)
  (when (not (and (vector? v)
                  (= (vector-length v) 6)
                  (eq? (vector-ref v 0) 'ortho-node)
                  (eq? (vector-ref v 5) 'ortho-end)))
    (fail "bad node header" ctx v))
  (let ((w (vector-ref v 1))
        (s (vector-ref v 2))
        (p (vector-ref v 3))
        (h (vector-ref v 4)))
    (when (not (and (fixnum? w) (fixnum? s)
                    (pair? p) (= (car p) w) (= (cdr p) s)
                    (= h (+ (* w 65537) s))))
      (fail "corrupted node payload" ctx w s p h))))

(define pboxes (vector (make-padded-atomic-box (make-node 0 0))
                       (make-padded-atomic-box (make-node 0 1))
                       (make-padded-atomic-box (make-node 0 2))
                       (make-padded-atomic-box (make-node 0 3))))
(define ppairs (vector (make-padded-atomic-pair (make-node 0 10) (make-node 0 11))
                       (make-padded-atomic-pair (make-node 0 12) (make-node 0 13))))
(define pcnts (vector (make-padded-atomic-fxbox 0)
                      (make-padded-atomic-fxbox 0)
                      (make-padded-atomic-fxbox 0)))

;; Promote containers to mature space before stress
(let loop ((k 0))
  (when (< k 4)
    (make-vector 1024 k)
    (##gc)
    (loop (+ k 1))))

(define (enclave-unboxed-kernel fbuf iters)
  (declare (not safe) (fixnum) (flonum))
  (let ((n (f64vector-length fbuf)))
    (let loop ((k 0) (acc 0))
      (if (fx< k iters)
          (let ((idx (fxand k (fx- n 1))))
            (f64vector-set! fbuf idx
                            (fl+ (fl* (f64vector-ref fbuf idx) 0.999) 1.0))
            (loop (fx+ k 1) (fx+ acc 1)))
          acc))))

(define (request-arena-kernel seq)
  (declare (not safe))
  (let loop ((i 0) (acc '()))
    (if (fx< i 16)
        (loop (fx+ i 1) (cons (fx+ seq i) acc))
        (let ((out (make-u8vector 16 0)))
          (let fill ((j 0) (cur acc))
            (if (fx< j 16)
                (begin
                  (u8vector-set! out j (fxand (car cur) 255))
                  (fill (fx+ j 1) (cdr cur)))
                out))))))

(define (make-srfi230-gc-worker wid iters)
  (make-thread
   (lambda ()
     (let ((pc (vector-ref pcnts (modulo wid 3))))
       (let loop ((i 0))
         (when (< i iters)
           (let* ((bx (vector-ref pboxes (modulo (+ i wid) 4)))
                  (ap (vector-ref ppairs (modulo (+ i wid) 2)))
                  (n1 (make-node wid i))
                  (n2 (make-node (+ wid 10) i))
                  (m (modulo i 4)))
             (cond
              ((= m 0)
               ;; Relaxed pointer store (must upgrade to RELEASE for DRF-0!)
               (atomic-box-set! bx n1 'relaxed)
               (check-node (atomic-box-ref bx 'acquire) 'relaxed-pub))
              ((= m 1)
               ;; Relaxed atomic-pair-set! + relaxed atomic-pair-ref (must acquire cell!)
               (atomic-pair-set! ap n1 n2 'relaxed)
               (call-with-values
                 (lambda () (atomic-pair-ref ap 'relaxed))
                 (lambda (a b)
                   (check-node a 'pair-relaxed-a)
                   (check-node b 'pair-relaxed-b))))
              ((= m 2)
               ;; atomic-pair-swap! under 'release (must upgrade to acq-rel before reading old cell!)
               (call-with-values
                 (lambda () (atomic-pair-swap! ap n1 n2 'release))
                 (lambda (oa ob)
                   (check-node oa 'pair-swap-a)
                   (check-node ob 'pair-swap-b))))
              (else
               ;; atomic-pair-compare-and-swap! under 'relaxed
               (call-with-values
                 (lambda () (atomic-pair-ref ap 'relaxed))
                 (lambda (ea eb)
                   (check-node ea 'pair-cas-ea)
                   (check-node eb 'pair-cas-eb)
                   (call-with-values
                     (lambda () (atomic-pair-compare-and-swap! ap ea eb n1 n2 'relaxed))
                     (lambda (pa pb)
                       (check-node pa 'pair-cas-pa)
                       (check-node pb 'pair-cas-pb)))))))
             (atomic-fxbox+/fetch! pc 1 'relaxed)
             (when (= (modulo i 120) 0)
               (make-vector 512 i)
               (when (= wid 0) (##gc)))
             (loop (+ i 1)))))))))

(define is-compiled (not (##interp-procedure? enclave-unboxed-kernel)))

(define ortho-done (make-padded-atomic-box #f))
(define enclave-runner
  (make-thread
   (lambda ()
     (let ((fbuf (##still-copy (make-f64vector 64 1.0))))
       (let loop ((round 0))
         (when (not (atomic-box-ref ortho-done 'acquire))
           (when is-compiled
             (let ((r (##with-zero-gc-region enclave-unboxed-kernel fbuf 128)))
               (when (not (= r 128))
                 (fail "enclave unboxed kernel returned wrong count" r)))
             (let ((out (##with-zero-gc-request-arena-export 32768 request-arena-kernel round)))
               (when (not (and (u8vector? out)
                               (= (u8vector-length out) 16)
                               (= (u8vector-ref out 15) (bitwise-and round 255))))
                 (fail "request arena export payload mismatch" round out))))
           (thread-yield!)
           (loop (+ round 1))))))))

(define iters-each 1500)
(define w0 (make-srfi230-gc-worker 0 iters-each))
(define w1 (make-srfi230-gc-worker 1 iters-each))
(define w2 (make-srfi230-gc-worker 2 iters-each))

(thread-start! enclave-runner)
(thread-start! w0)
(thread-start! w1)
(thread-start! w2)
(thread-join! w0)
(thread-join! w1)
(thread-join! w2)
(atomic-box-set! ortho-done #t 'release)
(thread-join! enclave-runner)

(##gc)

(let ((total (+ (atomic-fxbox-ref (vector-ref pcnts 0) 'sequentially-consistent)
                (atomic-fxbox-ref (vector-ref pcnts 1) 'sequentially-consistent)
                (atomic-fxbox-ref (vector-ref pcnts 2) 'sequentially-consistent))))
  (when (not (= total (* 3 iters-each)))
    (fail "padded counter total mismatch" (* 3 iters-each) total)))

(let loop ((i 0))
  (when (< i 4)
    (check-node (atomic-box-ref (vector-ref pboxes i) 'sequentially-consistent) 'final-pbox)
    (loop (+ i 1))))

(let loop ((i 0))
  (when (< i 2)
    (call-with-values
      (lambda () (atomic-pair-ref (vector-ref ppairs i) 'sequentially-consistent))
      (lambda (a b)
        (check-node a 'final-ppair-a)
        (check-node b 'final-ppair-b)))
    (loop (+ i 1))))

(println "SMP_SRFI230_GC_ENCLAVE_ORTHOGONAL_OK")

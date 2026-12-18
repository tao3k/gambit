(include "#.scm")

(declare (standard-bindings)
         (extended-bindings)
         (block))

;;; Unit, Adversarial & Concurrent GC-Storm Stress Tests for
;;; Off-Heap Wait-Free Cache-Line-Padded SPSC Ring Channels (`zero-gc-ring`).

(define (assert-eq! label got expected)
  (if (not (equal? got expected))
    (error (string-append "FAIL " label ": got="
                          (object->string got)
                          " expected="
                          (object->string expected)))))

(define (expect-exception label thunk)
  (let ((caught #f))
    (with-exception-catcher
      (lambda (e) (set! caught e) #f)
      thunk)
    (if (not caught)
      (error (string-append "FAIL " label ": expected exception")))))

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

(define (hot-id-probe x) x)

;;; Strict zero-allocation compiled hot-core pipeline stage:
;;; pops `n-msgs` 4-double frames from `ring-in`, verifies exact FIFO sequence,
;;; computes `(seq, mid, spread, notional)` in hardware FP registers, and pushes
;;; into `ring-out` with zero heap allocation and zero write barriers.
(define (hot-pipeline-worker ring-in ring-out work-buf n-msgs)
  (declare (not safe) (fixnum) (flonum))
  (f64vector-set! work-buf 8 1.0)
  (let loop ((expected 1))
    (if (fx<= expected n-msgs)
      (if (##zero-gc-ring-try-pop-f64! ring-in work-buf 0)
        (if (not (fl= (f64vector-ref work-buf 0) (f64vector-ref work-buf 8)))
          (fx- 0 expected)
          (begin
            (f64vector-set! work-buf 4 (f64vector-ref work-buf 0))
            (f64vector-set! work-buf 5 (fl* (fl+ (f64vector-ref work-buf 1)
                                                 (f64vector-ref work-buf 2))
                                            0.5))
            (f64vector-set! work-buf 6 (fl- (f64vector-ref work-buf 2)
                                            (f64vector-ref work-buf 1)))
            (f64vector-set! work-buf 7 (fl* (f64vector-ref work-buf 5)
                                            (f64vector-ref work-buf 3)))
            (f64vector-set! work-buf 8 (fl+ (f64vector-ref work-buf 8) 1.0))
            (let push-loop ()
              (if (##zero-gc-ring-try-push-f64! ring-out work-buf 4)
                (loop (fx+ expected 1))
                (push-loop)))))
        (loop expected))
      n-msgs)))

(define (hot-batch-drain-worker ring-in ring-out work-buf batch-n)
  (declare (not safe) (fixnum) (flonum))
  (let loop ((k 0))
    (if (fx< k batch-n)
      (if (##zero-gc-ring-try-pop-f64! ring-in work-buf 0)
        (if (not (fl= (f64vector-ref work-buf 0) (f64vector-ref work-buf 8)))
          (fx- 0 (fx+ k 1))
          (begin
            (f64vector-set! work-buf 4 (f64vector-ref work-buf 0))
            (f64vector-set! work-buf 5 (fl* (fl+ (f64vector-ref work-buf 1)
                                                 (f64vector-ref work-buf 2))
                                            0.5))
            (f64vector-set! work-buf 6 (fl- (f64vector-ref work-buf 2)
                                            (f64vector-ref work-buf 1)))
            (f64vector-set! work-buf 7 (fl* (f64vector-ref work-buf 5)
                                            (f64vector-ref work-buf 3)))
            (f64vector-set! work-buf 8 (fl+ (f64vector-ref work-buf 8) 1.0))
            (if (##zero-gc-ring-try-push-f64! ring-out work-buf 4)
              (loop (fx+ k 1))
              -9999)))
        -8888)
      batch-n)))

;;; 1. Validation & Fail-Closed Custody Tests
(expect-exception "non-pow2-slots" (lambda () (##make-zero-gc-ring 6 16)))
(expect-exception "slots-too-small" (lambda () (##make-zero-gc-ring 1 16)))
(expect-exception "unaligned-slot-bytes" (lambda () (##make-zero-gc-ring 8 12)))
(expect-exception "slot-bytes-too-small" (lambda () (##make-zero-gc-ring 8 4)))
(expect-exception "non-fixnum-args" (lambda () (##make-zero-gc-ring "8" 16)))

;; Movable u8vector (not ___STILL / no magic) must be rejected fail-closed.
(let ((fake-ring (make-u8vector 512 0)))
  (assert-eq! "fake-ring-cap" (##zero-gc-ring-capacity fake-ring) -1)
  (assert-eq! "fake-ring-cnt" (##zero-gc-ring-count fake-ring) -1)
  (assert-eq! "fake-ring-push" (##zero-gc-ring-try-push-fixnum! fake-ring 42) -1)
  (assert-eq! "fake-ring-pop" (##zero-gc-ring-try-pop-fixnum! fake-ring) #f))

;; Creating a ring inside ##with-zero-gc-region must trap cleanly (alloc violation).
(let ((viol-before (vector-ref (##zero-gc-region-stats) 1)))
  (assert-eq! "make-ring-in-enclave-code"
              (catch-violation (lambda () (##with-zero-gc-region ##make-zero-gc-ring 8 16)))
              3) ; ___ZERO_GC_VIOLATION_ALLOC
  (let ((viol-after (vector-ref (##zero-gc-region-stats) 1)))
    (if (not (> viol-after viol-before))
      (error "FAIL make-ring-in-enclave: violation counter did not increment"))))

;;; 2. Fixnum Ring FIFO, Backpressure, Wraparound & Direct Enclave Primitives
(let ((r (##make-zero-gc-ring 8 8)))
  (assert-eq! "fix-cap" (##zero-gc-ring-capacity r) 8)
  (assert-eq! "fix-empty-cnt" (##zero-gc-ring-count r) 0)
  (assert-eq! "fix-empty-pop" (##zero-gc-ring-try-pop-fixnum! r) #f)
  ;; Non-fixnum must be rejected fail-closed (no heap pointers smuggled).
  (assert-eq! "fix-reject-ptr" (##zero-gc-ring-try-push-fixnum! r (cons 1 2)) -1)
  ;; Direct invocation of ring primitives inside ##with-zero-gc-region works in BOTH gsi and gsc!
  (assert-eq! "enclave-push-fix" (##with-zero-gc-region ##zero-gc-ring-try-push-fixnum! r 777) #t)
  (assert-eq! "enclave-pop-fix" (##with-zero-gc-region ##zero-gc-ring-try-pop-fixnum! r) 777)
  ;; Fill completely to capacity 8.
  (let loop ((i 0))
    (if (< i 8)
      (begin
        (assert-eq! "fix-fill" (##zero-gc-ring-try-push-fixnum! r (+ 1000 i)) #t)
        (loop (+ i 1)))))
  (assert-eq! "fix-full-cnt" (##zero-gc-ring-count r) 8)
  (assert-eq! "fix-full-push" (##zero-gc-ring-try-push-fixnum! r 9999) #f)
  ;; Drain 5, push 5 more across wraparound, then drain all 8.
  (let loop ((i 0))
    (if (< i 5)
      (begin
        (assert-eq! "fix-drain5" (##zero-gc-ring-try-pop-fixnum! r) (+ 1000 i))
        (loop (+ i 1)))))
  (assert-eq! "fix-mid-cnt" (##zero-gc-ring-count r) 3)
  (let loop ((i 8))
    (if (< i 13)
      (begin
        (assert-eq! "fix-wrap-push" (##zero-gc-ring-try-push-fixnum! r (+ 1000 i)) #t)
        (loop (+ i 1)))))
  (assert-eq! "fix-full2-cnt" (##zero-gc-ring-count r) 8)
  (let loop ((i 5))
    (if (< i 13)
      (begin
        (assert-eq! "fix-drain-all" (##zero-gc-ring-try-pop-fixnum! r) (+ 1000 i))
        (loop (+ i 1)))))
  (assert-eq! "fix-end-empty" (##zero-gc-ring-try-pop-fixnum! r) #f))

;;; 3. Multi-Word f64vector & s64vector Zero-Copy Rings
(let ((rf (##make-zero-gc-ring 4 32)) ; 4 doubles per slot
      (src (##still-copy (f64vector 0.0 1.25 -2.5 3.75 4.5 9.0)))
      (dst (##still-copy (make-f64vector 6 0.0))))
  (assert-eq! "f64-push-enclave" (##with-zero-gc-region ##zero-gc-ring-try-push-f64! rf src 1) #t)
  (assert-eq! "f64-push-oob" (##zero-gc-ring-try-push-f64! rf src 4) -1)
  (assert-eq! "f64-pop-enclave" (##with-zero-gc-region ##zero-gc-ring-try-pop-f64! rf dst 2) #t)
  (assert-eq! "f64-v0" (f64vector-ref dst 2) 1.25)
  (assert-eq! "f64-v1" (f64vector-ref dst 3) -2.5)
  (assert-eq! "f64-v2" (f64vector-ref dst 4) 3.75)
  (assert-eq! "f64-v3" (f64vector-ref dst 5) 4.5))

(let ((rs (##make-zero-gc-ring 4 16)) ; 2 s64 words per slot
      (src (##still-copy (s64vector 111 -222 333 -444)))
      (dst (##still-copy (make-s64vector 4 0))))
  (assert-eq! "s64-push" (##with-zero-gc-region ##zero-gc-ring-try-push-s64! rs src 2) #t)
  (assert-eq! "s64-pop" (##with-zero-gc-region ##zero-gc-ring-try-pop-s64! rs dst 1) #t)
  (assert-eq! "s64-v0" (s64vector-ref dst 1) 333)
  (assert-eq! "s64-v1" (s64vector-ref dst 2) -444))

;;; 4. Variable-Length Byte-Framed u8vector Ring (Including Short-Dst Non-Drop)
(let ((ru (##make-zero-gc-ring 4 32)) ; 8-byte len hdr + up to 24 payload bytes
      (src (##still-copy (u8vector 10 20 30 40 50 60 70 80)))
      (small-dst (##still-copy (make-u8vector 4 0)))
      (dst (##still-copy (make-u8vector 24 0))))
  (assert-eq! "u8-push-0" (##with-zero-gc-region ##zero-gc-ring-try-push-u8! ru src 0) #t)
  (assert-eq! "u8-push-8" (##with-zero-gc-region ##zero-gc-ring-try-push-u8! ru src 8) #t)
  (assert-eq! "u8-push-too-big" (##zero-gc-ring-try-push-u8! ru src 25) -1)
  (assert-eq! "u8-pop-0" (##with-zero-gc-region ##zero-gc-ring-try-pop-u8! ru dst) 0)
  ;; Destination too small -> returns -2 and preserves frame!
  (assert-eq! "u8-pop-small" (##with-zero-gc-region ##zero-gc-ring-try-pop-u8! ru small-dst) -2)
  (assert-eq! "u8-count-preserved" (##zero-gc-ring-count ru) 1)
  (assert-eq! "u8-pop-8" (##with-zero-gc-region ##zero-gc-ring-try-pop-u8! ru dst) 8)
  (assert-eq! "u8-b0" (u8vector-ref dst 0) 10)
  (assert-eq! "u8-b7" (u8vector-ref dst 7) 80)
  (assert-eq! "u8-empty" (##zero-gc-ring-try-pop-u8! ru dst) -1))

;;; 5. Concurrent 3-Stage Pipeline + GC-Storm Stress
(let ((is-compiled (= (catch-violation (lambda () (##with-zero-gc-region hot-id-probe 7))) 0))
      (np (##current-vm-processor-count)))
  (cond
    ;; Multi-core concurrent streaming pipeline (enclave hot core when compiled)
    ((>= np 2)
     (let* ((n-msgs (if is-compiled 20000 4000))
            (ring-in  (##make-zero-gc-ring 256 32))
            (ring-out (##make-zero-gc-ring 256 32))
            (hot-buf  (##still-copy (make-f64vector 9 0.0)))
            (stop-storm (vector 0))
            (viol-before (vector-ref (##zero-gc-region-stats) 1))
            (storm-thr
              (thread-start!
                (make-thread
                  (lambda ()
                    (let ((anchor (make-vector 2048 #f)))
                      (let loop ((k 0))
                        (if (= (##vector-cas! stop-storm 0 0 0) 0)
                          (begin
                            (vector-set! anchor (modulo k 2048) (make-vector 64 k))
                            (if (= (modulo k 1024) 0) (##gc))
                            (loop (+ k 1))))))))))
            (ingress-thr
              (thread-start!
                (make-thread
                  (lambda ()
                    (let ((in-buf (##still-copy (make-f64vector 4 0.0))))
                      (let loop ((i 1))
                        (if (<= i n-msgs)
                          (let* ((fi (exact->inexact i))
                                 (bid (+ 100.0 (* fi 0.25)))
                                 (ask (+ bid 0.5))
                                 (qty (+ 1.0 (exact->inexact (modulo i 7)))))
                            (f64vector-set! in-buf 0 fi)
                            (f64vector-set! in-buf 1 bid)
                            (f64vector-set! in-buf 2 ask)
                            (f64vector-set! in-buf 3 qty)
                            (if (= (modulo i 64) 0) (make-vector 32 i))
                            (let push-loop ()
                              (if (##zero-gc-ring-try-push-f64! ring-in in-buf 0)
                                (loop (+ i 1))
                                (begin (thread-yield!) (push-loop))))))))))))
            (hot-thr
              (thread-start!
                (make-thread
                  (lambda ()
                    (if is-compiled
                      (##with-zero-gc-region hot-pipeline-worker ring-in ring-out hot-buf n-msgs)
                      (let loop ((expected 1) (exp-fl 1.0))
                        (if (<= expected n-msgs)
                          (if (##zero-gc-ring-try-pop-f64! ring-in hot-buf 0)
                            (let* ((seq (f64vector-ref hot-buf 0))
                                   (bid (f64vector-ref hot-buf 1))
                                   (ask (f64vector-ref hot-buf 2))
                                   (qty (f64vector-ref hot-buf 3))
                                   (mid (* (+ bid ask) 0.5))
                                   (spr (- ask bid))
                                   (notional (* mid qty)))
                              (if (not (= seq exp-fl))
                                (- 0 expected)
                                (begin
                                  (f64vector-set! hot-buf 4 seq)
                                  (f64vector-set! hot-buf 5 mid)
                                  (f64vector-set! hot-buf 6 spr)
                                  (f64vector-set! hot-buf 7 notional)
                                  (let push-loop ()
                                    (if (##zero-gc-ring-try-push-f64! ring-out hot-buf 4)
                                      (loop (+ expected 1) (+ exp-fl 1.0))
                                      (begin (thread-yield!) (push-loop)))))))
                            (begin (thread-yield!) (loop expected exp-fl)))
                          n-msgs)))))))
            (egress-thr
              (thread-start!
                (make-thread
                  (lambda ()
                    (let ((out-buf (##still-copy (make-f64vector 4 0.0))))
                      (let loop ((i 1))
                        (if (<= i n-msgs)
                          (if (##zero-gc-ring-try-pop-f64! ring-out out-buf 0)
                            (let* ((fi (exact->inexact i))
                                   (bid (+ 100.0 (* fi 0.25)))
                                   (ask (+ bid 0.5))
                                   (qty (+ 1.0 (exact->inexact (modulo i 7))))
                                   (exp-mid (* (+ bid ask) 0.5))
                                   (exp-spr (- ask bid))
                                   (exp-not (* exp-mid qty)))
                              (assert-eq! "egress-seq" (f64vector-ref out-buf 0) fi)
                              (assert-eq! "egress-mid" (f64vector-ref out-buf 1) exp-mid)
                              (assert-eq! "egress-spr" (f64vector-ref out-buf 2) exp-spr)
                              (assert-eq! "egress-not" (f64vector-ref out-buf 3) exp-not)
                              (loop (+ i 1)))
                            (begin (thread-yield!) (loop i))))
                        'egress-ok)))))))
       (thread-join! ingress-thr)
       (let ((hot-res (thread-join! hot-thr))
             (eg-res  (thread-join! egress-thr)))
         (##vector-cas! stop-storm 0 1 0)
         (thread-join! storm-thr)
         (assert-eq! "hot-pipeline-res" hot-res n-msgs)
         (assert-eq! "egress-res" eg-res 'egress-ok)
         (assert-eq! "ring-in-empty" (##zero-gc-ring-count ring-in) 0)
         (assert-eq! "ring-out-empty" (##zero-gc-ring-count ring-out) 0)
         (assert-eq! "zero-new-enclave-violations"
                     (vector-ref (##zero-gc-region-stats) 1)
                     viol-before))))
    ;; Single-core deterministic batched enclave pipeline (avoids spin-deadlock on p1)
    (is-compiled
     (let* ((batch-n 128)
            (batches 20)
            (ring-in  (##make-zero-gc-ring 256 32))
            (ring-out (##make-zero-gc-ring 256 32))
            (in-buf   (##still-copy (make-f64vector 4 0.0)))
            (hot-buf  (##still-copy (make-f64vector 9 0.0)))
            (out-buf  (##still-copy (make-f64vector 4 0.0)))
            (viol-before (vector-ref (##zero-gc-region-stats) 1)))
       (let bloop ((b 0) (seq 1))
         (if (< b batches)
           (begin
             (f64vector-set! hot-buf 8 (exact->inexact seq))
             (let fl ((k 0))
               (if (< k batch-n)
                 (let* ((i (+ seq k))
                        (fi (exact->inexact i))
                        (bid (+ 100.0 (* fi 0.25)))
                        (ask (+ bid 0.5))
                        (qty (+ 1.0 (exact->inexact (modulo i 7)))))
                   (f64vector-set! in-buf 0 fi)
                   (f64vector-set! in-buf 1 bid)
                   (f64vector-set! in-buf 2 ask)
                   (f64vector-set! in-buf 3 qty)
                   (assert-eq! "p1-push" (##zero-gc-ring-try-push-f64! ring-in in-buf 0) #t)
                   (fl (+ k 1)))))
             (assert-eq! "p1-enclave-batch"
                         (##with-zero-gc-region hot-batch-drain-worker
                                              ring-in ring-out hot-buf batch-n)
                         batch-n)
             (let dl ((k 0))
               (if (< k batch-n)
                 (let* ((i (+ seq k))
                        (fi (exact->inexact i))
                        (bid (+ 100.0 (* fi 0.25)))
                        (ask (+ bid 0.5))
                        (qty (+ 1.0 (exact->inexact (modulo i 7))))
                        (exp-mid (* (+ bid ask) 0.5))
                        (exp-spr (- ask bid))
                        (exp-not (* exp-mid qty)))
                   (assert-eq! "p1-pop" (##zero-gc-ring-try-pop-f64! ring-out out-buf 0) #t)
                   (assert-eq! "p1-seq" (f64vector-ref out-buf 0) fi)
                   (assert-eq! "p1-mid" (f64vector-ref out-buf 1) exp-mid)
                   (assert-eq! "p1-spr" (f64vector-ref out-buf 2) exp-spr)
                   (assert-eq! "p1-not" (f64vector-ref out-buf 3) exp-not)
                   (dl (+ k 1)))))
             (##gc)
             (bloop (+ b 1) (+ seq batch-n)))))
       (assert-eq! "p1-zero-violations" (vector-ref (##zero-gc-region-stats) 1) viol-before)))))

(println "SMP_ZERO_GC_SPSC_RING_PASS")

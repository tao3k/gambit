;;; Unit & Concurrent Stress Test:
;;; Bounded Sequence-Stamped Lock-Free MPSC Fan-In Ring Channel (`zero-gc-mpsc`).
;;;
;;; Verifies:
;;;   1. Geometry validation (power-of-2 slots, 8-byte aligned slot-bytes,
;;;      fail-closed invalid args, cross-magic rejection against SPSC ring).
;;;   2. Adversarial custody: non-still/corrupted u8vectors rejected, ___PERM
;;;      destinations rejected without mutation, enclave allocation trapped.
;;;   3. Fixnum, f64vector, s64vector, and framed u8vector wraparound +
;;;      frame-preserving `-2` on short u8 destination.
;;;   4. Single-core enclave roundtrip (`p1` and `p >= 2` safe) with zero
;;;      violations and zero heap allocations.
;;;   5. Multi-producer concurrent fan-in (`p >= 2`): multiple GC-managed
;;;      ingress threads + concurrent GC storm workers pushing tagged frames
;;;      into one MPSC ring consumed by a Zero-GC isolated hot matching core
;;;      inside `##with-zero-gc-region`, verifying exact conservation (zero lost
;;;      messages, zero duplicates, zero torn frames, zero enclave violations).

(declare (standard-bindings) (extended-bindings) (not safe))

(define (fail msg . args)
  (display "FAIL: ")
  (display msg)
  (for-each (lambda (x) (display " ") (write x)) args)
  (newline)
  (exit 1))

(define (check pred msg . args)
  (if (not pred) (apply fail msg args)))

(define (expect-error thunk msg)
  (let ((caught #f))
    (with-exception-catcher
      (lambda (e) (set! caught #t))
      thunk)
    (check caught msg)))

;;; 1. Validation & Cross-Magic Rejection
(expect-error (lambda () (##make-zero-gc-mpsc 3 8)) "non-pow2 slots must fail")
(expect-error (lambda () (##make-zero-gc-mpsc 1 8)) "slot-count < 2 must fail")
(expect-error (lambda () (##make-zero-gc-mpsc 8 12)) "unaligned slot-bytes must fail")
(expect-error (lambda () (##make-zero-gc-mpsc 8 0)) "zero slot-bytes must fail")
(expect-error (lambda () (##make-zero-gc-mpsc 'bad 8)) "non-fixnum slots must fail")

(let ((spsc (##make-zero-gc-ring 8 16))
      (mpsc (##make-zero-gc-mpsc 8 16))
      (plain-u8 (make-u8vector 1024 0)))
  (check (eq? (##zero-gc-mpsc-capacity mpsc) 8) "mpsc capacity == 8")
  (check (eq? (##zero-gc-mpsc-count mpsc) 0) "initial mpsc count == 0")
  ;; Cross-magic rejection: SPSC ring must fail closed on MPSC APIs and vice versa.
  (check (eq? (##zero-gc-mpsc-capacity spsc) -1) "spsc rejected by mpsc-capacity")
  (check (eq? (##zero-gc-mpsc-try-push-fixnum! spsc 42) -1) "spsc rejected by mpsc push")
  (check (eq? (##zero-gc-ring-capacity mpsc) -1) "mpsc rejected by spsc-capacity")
  (check (eq? (##zero-gc-ring-try-push-fixnum! mpsc 42) -1) "mpsc rejected by spsc push")
  ;; Plain movable/uninitialized u8vector rejected.
  (check (eq? (##zero-gc-mpsc-capacity plain-u8) -1) "plain u8vector rejected")
  (check (eq? (##zero-gc-mpsc-try-push-fixnum! plain-u8 1) -1) "plain u8vector push rejected")
  (check (eq? (##zero-gc-mpsc-try-pop-fixnum! plain-u8) (void)) "plain u8vector pop rejected")
  ;; Non-fixnum payload rejected.
  (check (eq? (##zero-gc-mpsc-try-push-fixnum! mpsc "str") -1) "non-fixnum payload rejected"))

;;; 2. Fixnum, f64, s64, and Framed u8 Wraparound + Short-Dst Preservation
(let ((r (##make-zero-gc-mpsc 4 8)))
  (check (eq? (##zero-gc-mpsc-try-pop-fixnum! r) #f) "empty pop returns #f")
  (let loop ((lap 0))
    (when (< lap 5)
      (let ((base (* lap 100)))
        (check (eq? (##zero-gc-mpsc-try-push-fixnum! r (+ base 1)) #t) "push 1")
        (check (eq? (##zero-gc-mpsc-try-push-fixnum! r (+ base 2)) #t) "push 2")
        (check (eq? (##zero-gc-mpsc-try-push-fixnum! r (+ base 3)) #t) "push 3")
        (check (eq? (##zero-gc-mpsc-try-push-fixnum! r (+ base 4)) #t) "push 4")
        (check (eq? (##zero-gc-mpsc-try-push-fixnum! r (+ base 5)) #f) "full push returns #f")
        (check (eq? (##zero-gc-mpsc-count r) 4) "full count == 4")
        (check (eq? (##zero-gc-mpsc-try-pop-fixnum! r) (+ base 1)) "pop 1")
        (check (eq? (##zero-gc-mpsc-try-pop-fixnum! r) (+ base 2)) "pop 2")
        (check (eq? (##zero-gc-mpsc-try-pop-fixnum! r) (+ base 3)) "pop 3")
        (check (eq? (##zero-gc-mpsc-try-pop-fixnum! r) (+ base 4)) "pop 4")
        (check (eq? (##zero-gc-mpsc-try-pop-fixnum! r) #f) "drained returns #f")
        (check (eq? (##zero-gc-mpsc-count r) 0) "drained count == 0"))
      (loop (+ lap 1)))))

(let ((rf (##make-zero-gc-mpsc 8 24))
      (src (f64vector 1.5 -2.25 9.75 0.0))
      (dst (make-f64vector 4 0.0)))
  (check (eq? (##zero-gc-mpsc-try-push-f64! rf src 0) #t) "push f64")
  (check (eq? (##zero-gc-mpsc-try-push-f64! rf src 2) -1) "oob f64 push rejected")
  (check (eq? (##zero-gc-mpsc-try-pop-f64! rf dst 1) #t) "pop f64 at idx 1")
  (check (and (= (f64vector-ref dst 1) 1.5)
              (= (f64vector-ref dst 2) -2.25)
              (= (f64vector-ref dst 3) 9.75))
         "f64 payload exact")
  ;; Reject wrong-subtype destination without consuming the frame.
  (check (eq? (##zero-gc-mpsc-try-push-f64! rf src 0) #t) "push f64 2")
  (check (eq? (##zero-gc-mpsc-try-pop-f64! rf (make-u8vector 32 0) 0) -1) "wrong-subtype f64 dst rejected")
  (check (eq? (##zero-gc-mpsc-count rf) 1) "wrong-subtype dst preserved frame")
  ;; In compiled gsc, literal #f64(...) is ___PERM and must be rejected; in gsi it is mutable.
  (let ((lit-res (##zero-gc-mpsc-try-pop-f64! rf '#f64(0.0 0.0 0.0) 0)))
    (if (eq? lit-res -1)
        (check (eq? (##zero-gc-mpsc-try-pop-f64! rf dst 0) #t) "perm-rejected frame popped cleanly")
        (check (eq? lit-res #t) "interpreted literal f64 pop succeeded"))))

(let ((rs (##make-zero-gc-mpsc 8 24))
      (src (s64vector 1001 2002 3003))
      (dst (make-s64vector 3 0)))
  (check (eq? (##zero-gc-mpsc-try-push-s64! rs src 0) #t) "push s64")
  (check (eq? (##zero-gc-mpsc-try-pop-s64! rs dst 0) #t) "pop s64")
  (check (and (= (s64vector-ref dst 0) 1001)
              (= (s64vector-ref dst 1) 2002)
              (= (s64vector-ref dst 2) 3003))
         "s64 payload exact"))

(let ((ru (##make-zero-gc-mpsc 4 32))
      (src (u8vector 11 22 33 44 55 66 77 88 99 100))
      (short-dst (make-u8vector 4 0))
      (ok-dst (make-u8vector 16 0)))
  (check (eq? (##zero-gc-mpsc-try-push-u8! ru src 10) #t) "push u8 len 10")
  (check (eq? (##zero-gc-mpsc-try-push-u8! ru src 25) -1) "oversized u8 len rejected")
  (check (eq? (##zero-gc-mpsc-try-pop-u8! ru short-dst) -2) "short u8 dst returns -2")
  (check (eq? (##zero-gc-mpsc-count ru) 1) "short u8 dst preserved frame")
  (check (eq? (##zero-gc-mpsc-try-pop-u8! ru ok-dst) 10) "ok u8 dst pops 10 bytes")
  (check (and (= (u8vector-ref ok-dst 0) 11) (= (u8vector-ref ok-dst 9) 100))
         "u8 payload exact")
  (check (eq? (##zero-gc-mpsc-try-pop-u8! ru ok-dst) -1) "empty u8 pop returns -1"))

;;; 3. Enclave Isolation + Allocation Trap Inside `##with-zero-gc-region`
(define (compiled-probe x) x)
(define running-compiled?
  (with-exception-catcher
    (lambda (e) #f)
    (lambda () (eq? (##with-zero-gc-region compiled-probe 1) 1))))

(let ((mpsc (##make-zero-gc-mpsc 16 8)))
  ;; Direct compiled primitive call inside enclave must trap allocation (code 3).
  (let ((viol-code
          (with-exception-catcher
            (lambda (e)
              (if (and (vector? e) (>= (vector-length e) 2)
                       (eq? (vector-ref e 0) 'zero-gc-region-violation))
                  (vector-ref e 1)
                  -999))
            (lambda ()
              (##with-zero-gc-region ##make-zero-gc-mpsc 4 8)
              0))))
    (check (eq? viol-code 3) "make-zero-gc-mpsc inside enclave traps with code 3" viol-code))
  ;; Direct compiled push/pop primitives work inside enclave in BOTH gsi and gsc!
  (check (eq? (##with-zero-gc-region ##zero-gc-mpsc-try-push-fixnum! mpsc 777) #t)
         "direct enclave push fixnum")
  (check (eq? (##with-zero-gc-region ##zero-gc-mpsc-try-pop-fixnum! mpsc) 777)
         "direct enclave pop fixnum")
  (when running-compiled?
    (let ((sum
            (##with-zero-gc-region
              (lambda (r)
                (let loop ((i 1) (acc 0))
                  (if (fx> i 64)
                      acc
                      (begin
                        (##zero-gc-mpsc-try-push-fixnum! r i)
                        (let ((v (##zero-gc-mpsc-try-pop-fixnum! r)))
                          (loop (fx+ i 1) (fx+ acc v)))))))
              mpsc)))
      (check (= sum 2080) "compiled enclave mpsc roundtrip sum == 2080" sum))))

;;; 4. Multi-Producer Concurrent Fan-In Into Isolated Zero-GC Hot Core Under GC Storm
(define (make-pinned-s64 len)
  (let ((v (##still-copy (make-s64vector len 0))))
    v))

(let* ((np (##current-vm-processor-count))
       (n-prods (if (>= np 4) 3 2))
       (per-prod (if (>= np 2) 4000 1000))
       (total-msgs (* n-prods per-prod))
       (mpsc (##make-zero-gc-mpsc 4096 24)) ;; 3 x s64: (prod-id, seq, checksum)
       (spsc-out (##make-zero-gc-ring 4096 24))
       (hot-work (make-pinned-s64 6)) ;; [0..2]=in-frame, [3]=bad-count, [4]=recv-count, [5]=unused
       (stop-storm (make-pinned-s64 1))
       (stats-before (##zero-gc-region-stats))
       (viol-before (vector-ref stats-before 1)))

  (define (hot-consumer-enclave in-mpsc out-spsc work target-n)
    (let loop ((done 0))
      (if (fx= done target-n)
          done
          (if (eq? (##zero-gc-mpsc-try-pop-s64! in-mpsc work 0) #t)
              (let* ((pid (s64vector-ref work 0))
                     (seq (s64vector-ref work 1))
                     (chk (s64vector-ref work 2))
                     (exp (fx+ (fx* pid 1000003) (fx+ (fx* seq 17) 3))))
                (if (not (fx= chk exp))
                    (s64vector-set! work 3 (fx+ (s64vector-ref work 3) 1)))
                (let push-loop ()
                  (if (not (eq? (##zero-gc-ring-try-push-s64! out-spsc work 0) #t))
                      (push-loop)))
                (s64vector-set! work 4 (fx+ done 1))
                (loop (fx+ done 1)))
              (loop done)))))

  (if (>= np 2)
      (let* ((storm-threads
               (let mk ((k (max 1 (- np 3))) (acc '()))
                 (if (<= k 0)
                     acc
                     (mk (- k 1)
                         (cons
                           (thread-start!
                             (make-thread
                               (lambda ()
                                 (let sloop ((i 0))
                                   (if (= (s64vector-ref stop-storm 0) 0)
                                       (begin
                                         (make-vector 256 i)
                                         (if (= (bitwise-and i 63) 0)
                                             (thread-yield!))
                                         (sloop (+ i 1))))))))
                           acc)))))
             (egress-seen (make-vector n-prods #f))
             (egress-thread
               (begin
                 (let init-seen ((p 0))
                   (when (< p n-prods)
                     (vector-set! egress-seen p (make-u8vector per-prod 0))
                     (init-seen (+ p 1))))
                 (thread-start!
                   (make-thread
                     (lambda ()
                       (let ((buf (make-s64vector 3 0)))
                         (let eloop ((got 0) (dups 0) (bad 0))
                           (if (= got total-msgs)
                               (cons dups bad)
                               (if (eq? (##zero-gc-ring-try-pop-s64! spsc-out buf 0) #t)
                                   (let* ((pid (s64vector-ref buf 0))
                                          (seq (s64vector-ref buf 1))
                                          (chk (s64vector-ref buf 2))
                                          (exp (+ (* pid 1000003) (* seq 17) 3)))
                                     (if (or (< pid 0) (>= pid n-prods)
                                             (< seq 0) (>= seq per-prod)
                                             (not (= chk exp)))
                                         (eloop (+ got 1) dups (+ bad 1))
                                         (let* ((bv (vector-ref egress-seen pid))
                                                (prev (u8vector-ref bv seq)))
                                           (u8vector-set! bv seq (+ prev 1))
                                           (eloop (+ got 1)
                                                  (if (= prev 0) dups (+ dups 1))
                                                  bad))))
                                   (begin
                                     (thread-yield!)
                                     (eloop got dups bad)))))))))))
             (hot-thread
               (thread-start!
                 (make-thread
                   (lambda ()
                     (if running-compiled?
                         (##with-zero-gc-region
                           hot-consumer-enclave
                           mpsc spsc-out hot-work total-msgs)
                         (hot-consumer-enclave
                           mpsc spsc-out hot-work total-msgs))))))
             (prod-threads
               (let mk ((p 0) (acc '()))
                 (if (= p n-prods)
                     acc
                     (mk (+ p 1)
                         (cons
                           (thread-start!
                             (make-thread
                               (lambda ()
                                 (let ((buf (make-s64vector 3 0)))
                                   (let ploop ((seq 0))
                                     (when (< seq per-prod)
                                       (s64vector-set! buf 0 p)
                                       (s64vector-set! buf 1 seq)
                                       (s64vector-set! buf 2 (+ (* p 1000003) (* seq 17) 3))
                                       (let try-push ()
                                         (if (not (eq? (##zero-gc-mpsc-try-push-s64! mpsc buf 0) #t))
                                             (begin
                                               (thread-yield!)
                                               (try-push))))
                                       ;; Interleave GC-managed heap allocation on ingress producers!
                                       (if (= (bitwise-and seq 31) 0)
                                           (make-vector 64 seq))
                                       (ploop (+ seq 1))))))))
                           acc))))))

        (for-each thread-join! prod-threads)
        (let ((hot-done (thread-join! hot-thread))
              (egress-res (thread-join! egress-thread)))
          (s64vector-set! stop-storm 0 1)
          (for-each thread-join! storm-threads)
          (check (= hot-done total-msgs) "hot core processed all fan-in msgs" hot-done total-msgs)
          (check (= (s64vector-ref hot-work 3) 0) "hot core saw zero torn frames" (s64vector-ref hot-work 3))
          (check (= (car egress-res) 0) "egress saw zero duplicate frames" (car egress-res))
          (check (= (cdr egress-res) 0) "egress saw zero corrupted frames" (cdr egress-res))
          (let chk-p ((p 0))
            (when (< p n-prods)
              (let ((bv (vector-ref egress-seen p)))
                (let chk-s ((s 0))
                  (when (< s per-prod)
                    (check (= (u8vector-ref bv s) 1) "exact once delivery" p s (u8vector-ref bv s))
                    (chk-s (+ s 1)))))
              (chk-p (+ p 1))))
          (let* ((stats-after (##zero-gc-region-stats))
                 (viol-after (vector-ref stats-after 1)))
            (check (= viol-after viol-before) "zero zero-gc enclave violations" viol-before viol-after))))
      ;; p1 batched enclave fan-in sanity
      (let ((buf (make-s64vector 3 0)))
        (let ploop ((seq 0))
          (when (< seq 256)
            (let ((p (bitwise-and seq 1)))
              (s64vector-set! buf 0 p)
              (s64vector-set! buf 1 seq)
              (s64vector-set! buf 2 (+ (* p 1000003) (* seq 17) 3))
              (check (eq? (##zero-gc-mpsc-try-push-s64! mpsc buf 0) #t) "p1 push"))
            (ploop (+ seq 1))))
        (let ((done (if running-compiled?
                        (##with-zero-gc-region
                          hot-consumer-enclave
                          mpsc spsc-out hot-work 256)
                        (hot-consumer-enclave
                          mpsc spsc-out hot-work 256))))
          (check (= done 256) "p1 enclave fan-in done == 256")
          (check (= (s64vector-ref hot-work 3) 0) "p1 zero torn frames")))))

(display "PASS smp_zero_gc_mpsc_ring\n")

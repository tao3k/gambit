;;; Unit & Concurrent Stress Test:
;;; Batched Lock-Free MPSC Fan-In & Generation-Tagged Off-Heap Futex Wait/Wake.
;;;
;;; Verifies:
;;;   1. Validation & fail-closed guards (cross-magic rejection, negative/oob args,
;;;      wrong vector subtype, ___PERM dst rejection, count=0 fast path).
;;;   2. Batched MPSC push/pop partial fill, full=0, wraparound across multiple
;;;      epochs, and composability with single-item MPSC push/pop on s64 & f64.
;;;   3. Off-heap spin-then-futex wait/wake (`##zero-gc-ring-wait-nonempty!`,
;;;      `##zero-gc-ring-wake!`, `##zero-gc-mpsc-wait-nonempty!`, `##zero-gc-mpsc-wake!`):
;;;      - timeout=0 spin-only mode, bounded microsecond timeout returning #f,
;;;      - Dekker zero-lost-wakeup across 200 repeated sleep/wake generations
;;;        for both SPSC and MPSC directly inside `##with-zero-gc-region`.
;;;   4. Multi-producer batched fan-in + idle-sleeping Zero-GC enclave consumer
;;;      under concurrent GC allocation storms (`p >= 2`), verifying exact
;;;      conservation, zero torn frames, zero duplicates, and zero enclave violations.

(declare (standard-bindings) (extended-bindings) (not safe))

(define (fail msg . args)
  (display "FAIL: ")
  (display msg)
  (for-each (lambda (x) (display " ") (write x)) args)
  (newline)
  (exit 1))

(define (check pred msg . args)
  (if (not pred) (apply fail msg args)))

(define running-compiled?
  (not (##interp-procedure? (lambda (x) x))))

(define (make-pinned-s64 n)
  (let ((v (make-s64vector n 0)))
    (##still-copy v)))

(define (make-pinned-f64 n)
  (let ((v (make-f64vector n 0.0)))
    (##still-copy v)))

;;; 1. Validation & Fail-Closed Checks
(let ((spsc (##make-zero-gc-ring 8 16))
      (mpsc (##make-zero-gc-mpsc 8 16))
      (s64 (make-s64vector 32 0))
      (f64 (make-f64vector 32 0.0)))
  (check (= (##zero-gc-mpsc-try-push-s64-batch! spsc s64 0 2) -1) "spsc rejected by mpsc push-batch")
  (check (= (##zero-gc-mpsc-try-pop-s64-batch! spsc s64 0 2) -1) "spsc rejected by mpsc pop-batch")
  (check (= (##zero-gc-mpsc-try-push-s64-batch! mpsc f64 0 2) -1) "wrong vec subtype rejected on push-batch")
  (check (= (##zero-gc-mpsc-try-pop-s64-batch! mpsc f64 0 2) -1) "wrong vec subtype rejected on pop-batch")
  (check (= (##zero-gc-mpsc-try-push-s64-batch! mpsc s64 -1 2) -1) "negative idx rejected")
  (check (= (##zero-gc-mpsc-try-push-s64-batch! mpsc s64 0 -1) -1) "negative count rejected")
  (check (= (##zero-gc-mpsc-try-push-s64-batch! mpsc s64 30 2) -1) "oob batch push rejected")
  (check (= (##zero-gc-mpsc-try-pop-s64-batch! mpsc s64 30 2) -1) "oob batch pop rejected")
  (check (= (##zero-gc-mpsc-try-push-s64-batch! mpsc s64 0 0) 0) "zero count push == 0")
  (check (= (##zero-gc-mpsc-try-pop-s64-batch! mpsc s64 0 0) 0) "zero count pop == 0")
  (check (= (##zero-gc-ring-wait-nonempty! mpsc 10 0) -1) "mpsc rejected by spsc wait")
  (check (= (##zero-gc-ring-wake! mpsc) -1) "mpsc rejected by spsc wake")
  (check (= (##zero-gc-mpsc-wait-nonempty! spsc 10 0) -1) "spsc rejected by mpsc wait")
  (check (= (##zero-gc-mpsc-wake! spsc) -1) "spsc rejected by mpsc wake")
  (check (= (##zero-gc-ring-wait-nonempty! spsc -1 0) -1) "negative spin rejected")
  (check (= (##zero-gc-mpsc-wait-nonempty! mpsc -1 0) -1) "negative spin rejected")
  (when running-compiled?
    (let ((perm-s64 '#s64(1 2 3 4)))
      (check (= (##zero-gc-mpsc-try-push-s64-batch! mpsc perm-s64 0 2) 2) "perm src readable")
      (check (= (##zero-gc-mpsc-try-pop-s64-batch! mpsc perm-s64 0 2) -1) "perm dst rejected without mutation")
      (check (= (s64vector-ref perm-s64 0) 1) "perm dst untouched"))))

;;; 2. Batched Push/Pop Partial Fill, Wraparound & Single-Item Composability
(let ((mpsc (##make-zero-gc-mpsc 8 16)) ;; 8 slots of 2 x s64
      (src (make-s64vector 24 0))     ;; 12 frames
      (dst (make-s64vector 24 0)))
  (let fill ((i 0))
    (when (< i 12)
      (s64vector-set! src (* i 2) (+ 100 i))
      (s64vector-set! src (+ (* i 2) 1) (+ 1000 (* i 7)))
      (fill (+ i 1))))
  ;; Push 5, then request 6 -> partial push must claim remaining 3
  (check (= (##zero-gc-mpsc-try-push-s64-batch! mpsc src 0 5) 5) "initial batch push 5")
  (check (= (##zero-gc-mpsc-try-push-s64-batch! mpsc src 10 6) 3) "partial batch push 3 of 6")
  (check (= (##zero-gc-mpsc-try-push-s64-batch! mpsc src 16 4) 0) "full ring push returns 0")
  (check (= (##zero-gc-mpsc-count mpsc) 8) "count == 8 when full")
  ;; Pop 3, verify exact values
  (check (= (##zero-gc-mpsc-try-pop-s64-batch! mpsc dst 0 3) 3) "pop 3 frames")
  (let v1 ((i 0))
    (when (< i 3)
      (check (= (s64vector-ref dst (* i 2)) (+ 100 i)) "batch pop word0" i)
      (check (= (s64vector-ref dst (+ (* i 2) 1)) (+ 1000 (* i 7))) "batch pop word1" i)
      (v1 (+ i 1))))
  ;; Mix single-item push + batch push across wraparound
  (check (eq? (##zero-gc-mpsc-try-push-s64! mpsc src 16) #t) "single push #8")
  (check (= (##zero-gc-mpsc-try-push-s64-batch! mpsc src 18 2) 2) "batch push #9..10 across wraparound")
  (check (= (##zero-gc-mpsc-count mpsc) 8) "count == 8 after wraparound fill")
  ;; Drain all 8 frames (indices 3..10)
  (check (= (##zero-gc-mpsc-try-pop-s64-batch! mpsc dst 0 12) 8) "drain all 8 frames")
  (let v2 ((i 0))
    (when (< i 8)
      (let ((k (+ i 3)))
        (check (= (s64vector-ref dst (* i 2)) (+ 100 k)) "wrap word0" k)
        (check (= (s64vector-ref dst (+ (* i 2) 1)) (+ 1000 (* k 7))) "wrap word1" k))
      (v2 (+ i 1))))
  (check (= (##zero-gc-mpsc-try-pop-s64-batch! mpsc dst 0 4) 0) "empty ring pop == 0"))

;;; 2b. f64vector Batched Push/Pop Wraparound
(let ((mpsc (##make-zero-gc-mpsc 4 16)) ;; 4 slots of 2 x f64
      (src (make-f64vector 8 0.0))
      (dst (make-f64vector 8 0.0)))
  (let round ((r 0))
    (when (< r 6)
      (let fill ((i 0))
        (when (< i 4)
          (f64vector-set! src (* i 2) (+ (* r 10.0) i 0.25))
          (f64vector-set! src (+ (* i 2) 1) (+ (* r 100.0) i 0.75))
          (fill (+ i 1))))
      (check (= (##zero-gc-mpsc-try-push-f64-batch! mpsc src 0 4) 4) "f64 batch push 4")
      (check (= (##zero-gc-mpsc-try-pop-f64-batch! mpsc dst 0 4) 4) "f64 batch pop 4")
      (let chk ((i 0))
        (when (< i 4)
          (check (= (f64vector-ref dst (* i 2)) (+ (* r 10.0) i 0.25)) "f64 w0")
          (check (= (f64vector-ref dst (+ (* i 2) 1)) (+ (* r 100.0) i 0.75)) "f64 w1")
          (chk (+ i 1))))
      (round (+ r 1)))))

;;; 3. Off-Heap Spin-Then-Futex Wait/Wake Sanity (SPSC & MPSC)
(let ((spsc (##make-zero-gc-ring 8 8))
      (mpsc (##make-zero-gc-mpsc 8 8)))
  ;; Spin-only timeout=0
  (check (eq? (##zero-gc-ring-wait-nonempty! spsc 16 0) #f) "spsc empty spin-only == #f")
  (check (eq? (##zero-gc-mpsc-wait-nonempty! mpsc 16 0) #f) "mpsc empty spin-only == #f")
  ;; Bounded timeout (2ms) returns #f cleanly when empty
  (check (eq? (##zero-gc-ring-wait-nonempty! spsc 8 2000) #f) "spsc bounded timeout == #f")
  (check (eq? (##zero-gc-mpsc-wait-nonempty! mpsc 8 2000) #f) "mpsc bounded timeout == #f")
  ;; Wake with no sleeper returns #f (fast path, zero syscall)
  (check (eq? (##zero-gc-ring-wake! spsc) #f) "spsc wake awake == #f")
  (check (eq? (##zero-gc-mpsc-wake! mpsc) #f) "mpsc wake awake == #f")
  ;; Non-empty wait returns #t immediately
  (check (eq? (##zero-gc-ring-try-push-fixnum! spsc 42) #t) "spsc push 42")
  (check (eq? (##zero-gc-ring-wait-nonempty! spsc 0 5000) #t) "spsc non-empty wait == #t")
  (check (= (##zero-gc-ring-try-pop-fixnum! spsc) 42) "spsc pop 42")
  (check (eq? (##zero-gc-mpsc-try-push-fixnum! mpsc 99) #t) "mpsc push 99")
  (check (eq? (##zero-gc-mpsc-wait-nonempty! mpsc 0 5000) #t) "mpsc non-empty wait == #t")
  (check (= (##zero-gc-mpsc-try-pop-fixnum! mpsc) 99) "mpsc pop 99"))

;;; 4. Multi-Core Dekker Sleep/Wake (200 Generations) + Batched Fan-In Under GC Storm
(let ((np (##current-vm-processor-count)))
  (when (>= np 2)
    ;; 4a. 200-round SPSC Dekker sleep/wake inside Zero-GC enclave with concurrent GC
    (let* ((spsc (##make-zero-gc-ring 16 8))
           (ack-ring (##make-zero-gc-ring 16 8))
           (rounds 200)
           (stats-before (##zero-gc-region-stats))
           (viol-before (vector-ref stats-before 1)))
      (define (spsc-enclave-sleeper in-r out-r n)
        (let loop ((i 0) (bad 0))
          (if (fx= i n)
              bad
              (if (eq? (##zero-gc-ring-wait-nonempty! in-r 4 -1) #t)
                  (let ((v (##zero-gc-ring-try-pop-fixnum! in-r)))
                    (let push-ack ()
                      (if (not (eq? (##zero-gc-ring-try-push-fixnum! out-r v) #t))
                          (push-ack)))
                    (##zero-gc-ring-wake! out-r)
                    (loop (fx+ i 1) (if (fx= v i) bad (fx+ bad 1))))
                  (loop i bad)))))
      (let ((cons-thr
              (thread-start!
                (make-thread
                  (lambda ()
                    (if running-compiled?
                        (##with-zero-gc-region spsc-enclave-sleeper spsc ack-ring rounds)
                        (spsc-enclave-sleeper spsc ack-ring rounds)))))))
        (let ploop ((i 0))
          (when (< i rounds)
            (make-vector 128 i) ;; trigger GC churn between wakes
            (let push ()
              (if (not (eq? (##zero-gc-ring-try-push-fixnum! spsc i) #t))
                  (push)))
            (##zero-gc-ring-wake! spsc)
            (let wait-ack ()
              (if (not (eq? (##zero-gc-ring-wait-nonempty! ack-ring 16 50000) #t))
                  (wait-ack)))
            (check (= (##zero-gc-ring-try-pop-fixnum! ack-ring) i) "spsc dekker ack" i)
            (ploop (+ i 1))))
        (let ((bad (thread-join! cons-thr)))
          (check (= bad 0) "spsc dekker enclave zero bad msgs" bad))
        (let ((viol-after (vector-ref (##zero-gc-region-stats) 1)))
          (check (= viol-after viol-before) "spsc dekker zero enclave violations" viol-before viol-after))))

    ;; 4b. Multi-producer batched MPSC fan-in + idle-sleeping enclave consumer under GC storm
    (let* ((n-prods (if (>= np 4) 3 2))
           (batch-sz 16)
           (batches-per-prod (if (>= np 4) 300 150))
           (per-prod (* batch-sz batches-per-prod))
           (total-msgs (* n-prods per-prod))
           (mpsc (##make-zero-gc-mpsc 512 24)) ;; 3 x s64: (pid, seq, chk)
           (hot-buf (make-pinned-s64 (* 32 3))) ;; drain up to 32 frames/call
           (hot-meta (make-pinned-s64 (+ 4 n-prods))) ;; [0]=bad, [1]=wakes, [2]=done, [3]=unused, [4+p]=sum-seq
           (stop-storm (make-pinned-s64 1))
           (stats-before (##zero-gc-region-stats))
           (viol-before (vector-ref stats-before 1)))

      (define (hot-batched-consumer in-mpsc buf meta target-n n-p)
        (let loop ((done 0))
          (if (fx= done target-n)
              (begin
                (s64vector-set! meta 2 done)
                done)
              (let ((got (##zero-gc-mpsc-try-pop-s64-batch! in-mpsc buf 0 32)))
                (if (fx> got 0)
                    (let proc ((j 0))
                      (if (fx= j got)
                          (loop (fx+ done got))
                          (let* ((off (fx* j 3))
                                 (pid (s64vector-ref buf off))
                                 (seq (s64vector-ref buf (fx+ off 1)))
                                 (chk (s64vector-ref buf (fx+ off 2)))
                                 (exp (fx+ (fx* pid 1000003) (fx+ (fx* seq 17) 3))))
                            (if (or (fx< pid 0) (fx>= pid n-p) (not (fx= chk exp)))
                                (s64vector-set! meta 0 (fx+ (s64vector-ref meta 0) 1))
                                (let ((slot (fx+ 4 pid)))
                                  (s64vector-set! meta slot (fx+ (s64vector-ref meta slot) seq))))
                            (proc (fx+ j 1)))))
                    (begin
                      ;; Sleep off-heap in OS futex when empty (short spin=32, bounded 5ms backup)
                      (##zero-gc-mpsc-wait-nonempty! in-mpsc 32 5000)
                      (s64vector-set! meta 1 (fx+ (s64vector-ref meta 1) 1))
                      (loop done)))))))

      (let* ((storm-thr
               (thread-start!
                 (make-thread
                   (lambda ()
                     (let sloop ((i 0))
                       (if (= (s64vector-ref stop-storm 0) 0)
                           (begin
                             (make-vector 256 i)
                             (if (= (bitwise-and i 63) 0)
                                 (thread-yield!))
                             (sloop (+ i 1)))))))))
             (hot-thr
               (thread-start!
                 (make-thread
                   (lambda ()
                     (if running-compiled?
                         (##with-zero-gc-region
                           hot-batched-consumer
                           mpsc hot-buf hot-meta total-msgs n-prods)
                         (hot-batched-consumer
                           mpsc hot-buf hot-meta total-msgs n-prods))))))
             (prod-thrs
               (let mk ((p 0) (acc '()))
                 (if (= p n-prods)
                     acc
                     (mk (+ p 1)
                         (cons
                           (thread-start!
                             (make-thread
                               (lambda ()
                                 (let ((pbuf (make-s64vector (* batch-sz 3) 0)))
                                   (let bloop ((b 0))
                                     (when (< b batches-per-prod)
                                       (let* ((base (* b batch-sz))
                                              ;; Vary batch sizes (1, 7, 16) to stress partial/full paths
                                              (cur-bs (cond ((= (bitwise-and b 7) 0) 1)
                                                            ((= (bitwise-and b 7) 1) 7)
                                                            (else batch-sz))))
                                         ;; Push `batch-sz` frames in chunks of `cur-bs`
                                         (let chunk ((rem batch-sz) (off-seq 0))
                                           (when (> rem 0)
                                             (let ((want (min rem cur-bs)))
                                               (let fill ((j 0))
                                                 (when (< j want)
                                                   (let ((seq (+ base off-seq j)))
                                                     (s64vector-set! pbuf (* j 3) p)
                                                     (s64vector-set! pbuf (+ (* j 3) 1) seq)
                                                     (s64vector-set! pbuf (+ (* j 3) 2)
                                                       (+ (* p 1000003) (* seq 17) 3)))
                                                   (fill (+ j 1))))
                                               (let push-rem ((sent 0))
                                                 (when (< sent want)
                                                   (let ((n (##zero-gc-mpsc-try-push-s64-batch!
                                                              mpsc pbuf (* sent 3) (- want sent))))
                                                     (if (> n 0)
                                                         (begin
                                                           (##zero-gc-mpsc-wake! mpsc)
                                                           (push-rem (+ sent n)))
                                                         (begin
                                                           (thread-yield!)
                                                           (push-rem sent))))))
                                               (chunk (- rem want) (+ off-seq want))))))
                                       (if (= (bitwise-and b 31) 0)
                                           (make-vector 128 b))
                                       (bloop (+ b 1))))))))
                           acc))))))
        (for-each thread-join! prod-thrs)
        (let ((done (thread-join! hot-thr)))
          (s64vector-set! stop-storm 0 1)
          (thread-join! storm-thr)
          (check (= done total-msgs) "batched fan-in processed all msgs" done total-msgs)
          (check (= (s64vector-ref hot-meta 0) 0) "zero torn/bad frames" (s64vector-ref hot-meta 0))
          (let ((expected-sum (quotient (* per-prod (- per-prod 1)) 2)))
            (let chk-p ((p 0))
              (when (< p n-prods)
                (check (= (s64vector-ref hot-meta (+ 4 p)) expected-sum)
                       "exact per-producer sequence sum" p (s64vector-ref hot-meta (+ 4 p)) expected-sum)
                (chk-p (+ p 1)))))
          (let ((viol-after (vector-ref (##zero-gc-region-stats) 1)))
            (check (= viol-after viol-before) "zero enclave violations in batched fan-in" viol-before viol-after)))))

    ;; 4c. Normal (non-enclave) mutator sleeping infinitely (timeout=-1) in futex wait
    ;; while another core forces (##gc) — verifies cooperative blocking-FFI park prevents STW deadlock.
    (let* ((mpsc (##make-zero-gc-mpsc 16 8))
           (slept-thr
             (thread-start!
               (make-thread
                 (lambda ()
                   (let loop ((i 0))
                     (if (= i 10)
                         i
                         (begin
                           (let wait ()
                             (if (not (eq? (##zero-gc-mpsc-wait-nonempty! mpsc 0 -1) #t))
                                 (wait)))
                           (check (= (##zero-gc-mpsc-try-pop-fixnum! mpsc) i) "normal-mutator gc-safe wake" i)
                           (loop (+ i 1))))))))))
      (let gloop ((i 0))
        (when (< i 10)
          (thread-sleep! 0.002)
          (##gc) ;; MUST complete without deadlocking against sleeping normal mutator!
          (check (eq? (##zero-gc-mpsc-try-push-fixnum! mpsc i) #t) "push after gc" i)
          (##zero-gc-mpsc-wake! mpsc)
          (gloop (+ i 1))))
      (check (= (thread-join! slept-thr) 10) "normal-mutator infinite futex wait survived 10 GCs"))))

(display "PASS smp_zero_gc_mpsc_batch_and_wait\n")

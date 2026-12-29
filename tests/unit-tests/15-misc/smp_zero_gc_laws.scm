(include "#.scm")

(declare (standard-bindings)
         (extended-bindings)
         (block))

;;; Hardcore Law & Falsification Suite for Zero-GC Enclaves, Off-Heap
;;; Messaging/Slab/Vectored-IO Primitives, and Compile-Time `(declare (zero-gc))`.
;;;
;;; Laws verified:
;;;   Law 1 — STW-Decoupling Invariance Law (static-verified zero-gc enclave
;;;           runs with 0 violations and exact output while concurrent cores
;;;           trigger active multi-core Minor/Evac/SATB GC storms).
;;;   Law 2 — Exact Zero-Heap-Footprint Conservation Law (`delta_bytes(20k) ==
;;;           delta_bytes(1)` => exact 0 bytes/op on the GC heap across SPSC,
;;;           MPSC, SPMC broadcast, sharded slab, vectored `slab-fd-iov`,
;;;           unboxed `f64vector` math, and bump-reset scratch arenas).
;;;   Law 3 — Strict Fail-Closed Containment & Clean-Recovery Law (100% trap
;;;           rate on heap alloc, external pointer store, scratch escape,
;;;           nested enclave, and blocking FD/IOV I/O inside enclaves, with
;;;           zero leaked slab slots and healthy subsequent GC + enclave runs).
;;;   Law 4 — Algebraic Concurrency & Linearizability Conservation Laws:
;;;           (4A) SPSC strict FIFO sequence equality;
;;;           (4B) MPSC multi-producer exact multiset (count/sum/xor) +
;;;                per-sender strict FIFO monotonicity;
;;;           (4C) SPMC broadcast exact overrun conservation
;;;                `delivered + missed == next_pos <= write_seq`, `torn == 0`,
;;;                and slow-subscriber non-interference;
;;;           (4D) Sharded slab ABA immunity (`stale_accepted == 0`) + exact
;;;                signed per-shard occupancy conservation (`in_use == 0`);
;;;           (4E) Vectored `slab-fd-iov` partial-transfer byte conservation,
;;;                untouched-tail `payload_len_` invariance, aliased `[h, h]`
;;;                double-pin/unpin conservation under concurrent peer drop +
;;;                forced `(##gc)`, and mid-batch rollback conservation.

(define *law-sentinel* 77777)

;; ============================================================================
;; Compile-Time Statically Verified `(declare (zero-gc))` Hot Kernels
;; ============================================================================

(define (law-unboxed-step x)
  (declare (zero-gc) (not safe))
  (##fx+ x 1))

;; Law 1 & Law 2 kernel: exercises unboxed f64vector arithmetic, SPSC ring,
;; MPSC ring, SPMC broadcast, and sharded slab alloc/rw/release with ZERO heap
;; allocations (statically proven at compile time by `(declare (zero-gc))`).
(define (law-all-primitives-kernel fbuf spsc mpsc bcast bcur slab iters)
  (declare (zero-gc) (not safe))
  (let loop ((i 0) (acc 0))
    (if (##fx< i iters)
        (let ((h (##zero-gc-slab-alloc! slab 1)))
          (if (##fixnum? h)
              (begin
                ;; Unboxed f64 arithmetic (never escapes FP cache -> 0 alloc)
                (##f64vector-set! fbuf 0
                                  (##fl+ (##f64vector-ref fbuf 0) 0.5))
                ;; Slab write/read
                (##zero-gc-slab-fixnum-set! slab h 0 i)
                ;; SPSC push/pop
                (##zero-gc-ring-try-push-fixnum! spsc h)
                (let ((h1 (##zero-gc-ring-try-pop-fixnum! spsc)))
                  ;; MPSC push/pop
                  (##zero-gc-mpsc-try-push-fixnum! mpsc h1)
                  (let ((h2 (##zero-gc-mpsc-try-pop-fixnum! mpsc)))
                    ;; SPMC broadcast publish/read
                    (##zero-gc-broadcast-publish-fixnum! bcast h2)
                    (let ((h3 (##zero-gc-broadcast-try-read-fixnum! bcast bcur -1 -2)))
                      (let ((v (##zero-gc-slab-fixnum-ref slab h3 0)))
                        (##zero-gc-slab-release! slab h3)
                        (loop (law-unboxed-step i)
                              (##fxwrap+ acc (##fxand v 255))))))))
              -1))
        acc)))

;; Law 1 enclave loop under active multi-core GC storm.
(define (law1-storm-enclave-kernel fbuf iters)
  (declare (zero-gc) (not safe))
  (let loop ((i 0) (acc 0))
    (if (##fx< i iters)
        (begin
          (##f64vector-set! fbuf 0
                            (##flmin 1000000.0
                                     (##fl+ (##fl* (##f64vector-ref fbuf 0) 1.00001) 0.25)))
          (loop (##fx+ i 1) (##fxwrap+ acc (##fxand i 7))))
        acc)))

;; Law 2 vectored `slab-fd-iov` non-blocking zero-alloc kernel.
(define (law2-iov-enclave-kernel slab hs offs lens rfd wfd iters)
  (declare (zero-gc) (not safe))
  (let loop ((i 0) (total 0))
    (if (##fx< i iters)
        (let ((h0 (##zero-gc-slab-alloc! slab 1))
              (h1 (##zero-gc-slab-alloc! slab 1)))
          (if (and (##fixnum? h0) (##fixnum? h1))
              (begin
                (##zero-gc-slab-fixnum-set! slab h0 0 i)
                (##zero-gc-slab-fixnum-set! slab h1 0 (##fx+ i 1))
                (##s64vector-set! hs 0 h0)
                (##s64vector-set! hs 1 h1)
                (##s64vector-set! offs 0 0)
                (##s64vector-set! offs 1 0)
                (##s64vector-set! lens 0 16)
                (##s64vector-set! lens 1 16)
                (let ((nw (##zero-gc-slab-fd-try-writev! slab hs offs lens 2 wfd)))
                  (let ((nr (##zero-gc-slab-fd-try-readv! slab hs offs lens 2 rfd)))
                    (##zero-gc-slab-release! slab h0)
                    (##zero-gc-slab-release! slab h1)
                    (if (and (##fx= nw 32) (##fx= nr 32))
                        (loop (##fx+ i 1) (##fx+ total nr))
                        -2))))
              -1))
        total)))

;; Law 4A SPSC producer / consumer enclave kernels.
(define (law4a-spsc-producer ring n)
  (declare (zero-gc) (not safe))
  (let loop ((i 0))
    (if (##fx< i n)
        (if (##zero-gc-ring-try-push-fixnum! ring (##fx+ (##fx* i 3) 1))
            (loop (##fx+ i 1))
            (loop i))
        n)))

(define (law4a-spsc-consumer ring n)
  (declare (zero-gc) (not safe))
  (let loop ((i 0) (bad 0))
    (if (##fx< i n)
        (let ((v (##zero-gc-ring-try-pop-fixnum! ring)))
          (if (##fixnum? v)
              (let ((exp (##fx+ (##fx* i 3) 1)))
                (loop (##fx+ i 1) (if (##fx= v exp) bad (##fx+ bad 1))))
              (loop i bad)))
        bad)))

;; Law 4B MPSC multi-producer kernel: encodes (pid << 20) | seq into fixnum.
(define (law4b-mpsc-producer ring pid count)
  (declare (zero-gc) (not safe))
  (let ((tag (##fxarithmetic-shift-left pid 20)))
    (let loop ((seq 0))
      (if (##fx< seq count)
          (if (##zero-gc-mpsc-try-push-fixnum! ring (##fxior tag seq))
              (loop (##fx+ seq 1))
              (loop seq))
          count))))

(define (law4b-mpsc-consumer ring total last-seqs out-stats)
  (declare (zero-gc) (not safe))
  (let loop ((got 0) (sum 0) (xr 0) (mono-bad 0))
    (if (##fx< got total)
        (let ((v (##zero-gc-mpsc-try-pop-fixnum! ring)))
          (if (##fixnum? v)
              (let* ((pid (##fxarithmetic-shift-right v 20))
                     (seq (##fxand v 1048575))
                     (prev (##s64vector-ref-fixnum last-seqs pid))
                     (mb (if (##fx= seq (##fx+ prev 1)) mono-bad (##fx+ mono-bad 1))))
                (##s64vector-set! last-seqs pid seq)
                (loop (##fx+ got 1)
                      (##fxwrap+ sum v)
                      (##fxxor xr v)
                      mb))
              (loop got sum xr mono-bad)))
        (begin
          (##s64vector-set! out-stats 0 sum)
          (##s64vector-set! out-stats 1 xr)
          (##s64vector-set! out-stats 2 mono-bad)
          got))))

;; Law 4D sharded slab worker kernel (alloc/retain/write/read/release).
(define (law4d-slab-worker slab iters seed)
  (declare (zero-gc) (not safe))
  (let loop ((i 0) (bad 0))
    (if (##fx< i iters)
        (let ((h (##zero-gc-slab-alloc! slab 1)))
          (if (##fixnum? h)
              (let ((tag (##fxwrap+ seed i)))
                (##zero-gc-slab-retain! slab h)
                (##zero-gc-slab-fixnum-set! slab h 0 tag)
                (let ((rd (##zero-gc-slab-fixnum-ref slab h 0)))
                  (##zero-gc-slab-release! slab h)
                  (##zero-gc-slab-release! slab h)
                  (loop (##fx+ i 1) (if (##fx= rd tag) bad (##fx+ bad 1)))))
              (loop i bad)))
        bad)))

;; Law 3 intentional-violation kernels (NOT declared zero-gc so gsc compiles
;; them and the runtime enclave proves fail-closed trapping!).
(define (law3-bad-alloc n)
  (##cons n n))

(define (law3-bad-vector n)
  (##make-vector n 0))

(define (law3-bad-global-store x)
  (set! *law-sentinel* x)
  0)

(define (law3-bad-scratch-escape n)
  (##cons n (##fx+ n 1)))

(define (law3-bad-nested x)
  (##with-zero-gc-region ##fx+ x 1))

(define (law3-bad-blocking-read slab h fd)
  (##zero-gc-slab-fd-read! slab h fd 0 16))

(define (law3-bad-blocking-readv slab hs offs lens fd)
  (##zero-gc-slab-fd-readv! slab hs offs lens 1 fd))

(define (law2-scratch-kernel ubuf n)
  (let loop ((i 0) (sum 0))
    (if (##fx< i n)
        (let* ((tmp (##cons i (##fx+ i 1)))
               (v (##fx+ (##car tmp) (##cdr tmp))))
          (##u8vector-set! ubuf (##fxand i 63) (##fxand v 255))
          (loop (##fx+ i 1) (##fx+ sum v)))
        sum)))

;; ============================================================================
;; Helpers
;; ============================================================================

(define (catch-violation thunk)
  (with-exception-catcher
   (lambda (e)
     (if (and (vector? e)
              (>= (vector-length e) 2)
              (eq? (vector-ref e 0) 'zero-gc-region-violation))
         (vector-ref e 1)
         -999))
   (lambda () (thunk) 0)))

(define (gc-count)
  (f64vector-ref (##process-statistics) 6))

(define (gc-bytes-allocated)
  (f64vector-ref (##process-statistics) 7))

(define (measure-enclave-alloc-bytes thunk)
  (##gc)
  (let ((b0 (gc-bytes-allocated))
        (g0 (gc-count)))
    (thunk)
    (let ((b1 (gc-bytes-allocated))
          (g1 (gc-count)))
      (cons (- b1 b0) (- g1 g0)))))

;; ============================================================================
;; Main Law Suite Execution
;; ============================================================================

(let* ((is-compiled (not (##interp-procedure? law-all-primitives-kernel)))
       (is-smp (> (##current-vm-processor-count) 1))
       (has-posix-fd
        (let ((probe (make-s64vector 2 -1)))
          (if (##zero-gc-fd-pipe! probe)
              (begin
                (##zero-gc-fd-close! (s64vector-ref probe 0))
                (##zero-gc-fd-close! (s64vector-ref probe 1))
                #t)
              #f))))

  ;; --------------------------------------------------------------------------
  ;; LAW 1: STW-Decoupling Invariance Under Active Multi-Core GC Storms
  ;; --------------------------------------------------------------------------
  (when (and is-compiled is-smp)
    (let* ((fbuf (##still-copy (make-f64vector 8 1.0)))
           (stop (vector #f))
           (g0 (gc-count))
           (storm-threads
            (let loop ((k 0) (acc '()))
              (if (< k 3)
                  (loop (+ k 1)
                        (cons (thread-start!
                               (make-thread
                                (lambda ()
                                  (let ((ring (make-vector 64 #f)))
                                    (let s-loop ((i 0))
                                      (when (not (##vector-cas! stop 0 #f #f))
                                        (vector-set! ring (fxand i 63) (make-u8vector 16384 1))
                                        (when (fx= (fxand i 15) 0) (##gc))
                                        (s-loop (fx+ i 1))))))))
                              acc))
                  acc))))
      (let* ((st0 (##zero-gc-region-stats))
             (v0 (vector-ref st0 3))
             (acc (##with-zero-gc-region law1-storm-enclave-kernel fbuf 400000))
             (st1 (##zero-gc-region-stats))
             (v1 (vector-ref st1 3))
             (g1 (gc-count)))
        (##vector-cas! stop 0 #t #f)
        (for-each thread-join! storm-threads)
        ;; Exact deterministic sum of (i & 7) for i in [0, 400000): 50000 * 28 = 1400000
        (test-eqv acc 1400000)
        (test-eqv (- v1 v0) 0)
        (test-eqv (> (- g1 g0) 0.0) #t))))

  ;; --------------------------------------------------------------------------
  ;; LAW 2: Exact Zero-Heap-Footprint Conservation Law (0.0 bytes/op)
  ;; --------------------------------------------------------------------------
  (when is-compiled
    (let* ((fbuf (##still-copy (make-f64vector 8 0.0)))
           (ubuf (##still-copy (make-u8vector 64 0)))
           (spsc (##make-zero-gc-ring 32 8))
           (mpsc (##make-zero-gc-mpsc 32 8))
           (bcast (##make-zero-gc-broadcast 32 8))
           (bcur (##make-zero-gc-broadcast-cursor))
           (slab (##make-zero-gc-slab 16 64))
           (fds (##still-copy (make-s64vector 2 -1)))
           (hs (##still-copy (make-s64vector 4 0)))
           (offs (##still-copy (make-s64vector 4 0)))
           (lens (##still-copy (make-s64vector 4 0))))
      (##zero-gc-broadcast-cursor-attach! bcast bcur)
      ;; Warm once
      (##with-zero-gc-region law-all-primitives-kernel fbuf spsc mpsc bcast bcur slab 4)
      ;; Compare N=1 vs N=20000: constant wrapper overhead cancels identically!
      (let* ((m1 (measure-enclave-alloc-bytes
                  (lambda ()
                    (##with-zero-gc-region law-all-primitives-kernel
                                           fbuf spsc mpsc bcast bcur slab 1))))
             (m20k (measure-enclave-alloc-bytes
                    (lambda ()
                      (##with-zero-gc-region law-all-primitives-kernel
                                             fbuf spsc mpsc bcast bcur slab 20000)))))
        (test-eqv (car m20k) (car m1))
        (test-eqv (cdr m20k) 0.0)
        (test-eqv (##zero-gc-slab-in-use slab) 0)
        (test-eqv (##zero-gc-ring-count spsc) 0)
        (test-eqv (##zero-gc-mpsc-count mpsc) 0))

      ;; Same exact 0 bytes/op proof for vectored `slab-fd-iov` non-blocking pipe!
      (when has-posix-fd
        (test-eqv (##zero-gc-fd-pipe! fds) #t)
        (let ((rfd (##s64vector-ref fds 0))
              (wfd (##s64vector-ref fds 1)))
          (test-eqv (##zero-gc-fd-set-nonblock! rfd #t) #t)
          (test-eqv (##zero-gc-fd-set-nonblock! wfd #t) #t)
          ;; Warm once
          (test-eqv (##with-zero-gc-region law2-iov-enclave-kernel
                                           slab hs offs lens rfd wfd 2)
                    64)
          (let* ((r1 0)
                 (r512 0)
                 (i1 (measure-enclave-alloc-bytes
                      (lambda ()
                        (set! r1 (##with-zero-gc-region law2-iov-enclave-kernel
                                                        slab hs offs lens rfd wfd 1)))))
                 (i512 (measure-enclave-alloc-bytes
                        (lambda ()
                          (set! r512 (##with-zero-gc-region law2-iov-enclave-kernel
                                                            slab hs offs lens rfd wfd 512))))))
            (test-eqv r1 32)
            (test-eqv r512 (* 512 32))
            (test-eqv (car i512) (car i1))
            (test-eqv (cdr i512) 0.0)
            (test-eqv (##zero-gc-slab-in-use slab) 0))
          (##zero-gc-fd-close! rfd)
          (##zero-gc-fd-close! wfd)))

      ;; Bump-reset scratch arena allocates 0 bytes on the GC heap!
      (let* ((s1 0)
             (s400 0)
             (sc1 (measure-enclave-alloc-bytes
                   (lambda ()
                     (set! s1 (##with-zero-gc-scratch-region 8192 law2-scratch-kernel ubuf 1)))))
             (sc400 (measure-enclave-alloc-bytes
                     (lambda ()
                       (set! s400 (##with-zero-gc-scratch-region 8192 law2-scratch-kernel ubuf 400))))))
        (test-eqv s1 1)
        (test-eqv s400 160000)
        (test-eqv (car sc400) (car sc1))
        (test-eqv (cdr sc400) 0.0))))

  ;; --------------------------------------------------------------------------
  ;; LAW 3: Strict Fail-Closed Containment & Clean-Recovery Law
  ;; --------------------------------------------------------------------------
  (let* ((slab (##make-zero-gc-slab 8 64))
         (fds (##still-copy (make-s64vector 2 -1)))
         (hs (##still-copy (make-s64vector 2 0)))
         (offs (##still-copy (make-s64vector 2 0)))
         (lens (##still-copy (make-s64vector 2 0))))
    (let ((rfd -1)
          (wfd -1)
          (h (##zero-gc-slab-alloc! slab 1)))
      (when has-posix-fd
        (test-eqv (##zero-gc-fd-pipe! fds) #t)
        (set! rfd (##s64vector-ref fds 0))
        (set! wfd (##s64vector-ref fds 1)))
      (##s64vector-set! hs 0 h)
      (##s64vector-set! offs 0 0)
      (##s64vector-set! lens 0 16)
      ;; Blocking FD I/O and IOV I/O MUST trap inside enclave (even in gsi!)
      (when has-posix-fd
        (test-eqv (catch-violation (lambda () (##with-zero-gc-region ##zero-gc-slab-fd-read! slab h rfd 0 16))) 7)
        (test-eqv (catch-violation (lambda () (##with-zero-gc-region ##zero-gc-slab-fd-readv! slab hs offs lens 1 rfd))) 7))
      (when is-compiled
        (test-eqv (catch-violation (lambda () (##with-zero-gc-region law3-bad-alloc 1))) 3)
        (test-eqv (catch-violation (lambda () (##with-zero-gc-region law3-bad-vector 8))) 3)
        (set! *law-sentinel* 77777)
        (test-eqv (catch-violation (lambda () (##with-zero-gc-region law3-bad-global-store 9))) 5)
        (test-eqv *law-sentinel* 77777)
        (test-eqv (catch-violation (lambda () (##with-zero-gc-scratch-region 4096 law3-bad-scratch-escape 5))) 6)
        (test-eqv (catch-violation (lambda () (##with-zero-gc-region law3-bad-nested 5))) 7)
        (when has-posix-fd
          (test-eqv (catch-violation (lambda () (##with-zero-gc-region law3-bad-blocking-read slab h rfd))) 7)
          (test-eqv (catch-violation (lambda () (##with-zero-gc-region law3-bad-blocking-readv slab hs offs lens rfd))) 7)))
      ;; Zero leaked pins / slots and healthy GC + subsequent enclave execution
      (test-eqv (##zero-gc-slab-handle-refcnt slab h) 1)
      (test-eqv (##zero-gc-slab-release! slab h) #t)
      (test-eqv (##zero-gc-slab-in-use slab) 0)
      (##gc)
      (test-eqv (##with-zero-gc-region ##fx+ 100 23) 123)
      (when has-posix-fd
        (##zero-gc-fd-close! rfd)
        (##zero-gc-fd-close! wfd))))

  ;; --------------------------------------------------------------------------
  ;; LAW 4A: SPSC Strict FIFO Equality Law
  ;; --------------------------------------------------------------------------
  (when (and is-compiled is-smp)
    (let* ((ring (##make-zero-gc-ring 256 8))
           (n 20000)
           (t-prod (thread-start!
                    (make-thread
                     (lambda ()
                       (##with-zero-gc-region law4a-spsc-producer ring n)))))
           (bad (##with-zero-gc-region law4a-spsc-consumer ring n)))
      (test-eqv (thread-join! t-prod) n)
      (test-eqv bad 0)
      (test-eqv (##zero-gc-ring-count ring) 0)))

  ;; --------------------------------------------------------------------------
  ;; LAW 4B: MPSC Multi-Producer Multiset Conservation & Per-Sender FIFO Law
  ;; --------------------------------------------------------------------------
  (when (and is-compiled (>= (##current-vm-processor-count) 4))
    (let* ((ring (##make-zero-gc-mpsc 256 8))
           (per-prod 5000)
           (nprods 3)
           (total (* per-prod nprods))
           (last-seqs (##still-copy (make-s64vector nprods -1)))
           (out-stats (##still-copy (make-s64vector 3 0)))
           (exp-sum-xor
            (let p-loop ((pid 0) (s 0) (x 0))
              (if (< pid nprods)
                  (let ((tag (fxarithmetic-shift-left pid 20)))
                    (let k-loop ((seq 0) (s s) (x x))
                      (if (< seq per-prod)
                          (let ((v (fxior tag seq)))
                            (k-loop (+ seq 1) (fxwrap+ s v) (fxxor x v)))
                          (p-loop (+ pid 1) s x))))
                  (cons s x))))
           (prods
            (let loop ((pid 0) (acc '()))
              (if (< pid nprods)
                  (loop (+ pid 1)
                        (cons (thread-start!
                               (make-thread
                                (lambda ()
                                  (##with-zero-gc-region law4b-mpsc-producer ring pid per-prod))))
                              acc))
                  acc)))
           (got (##with-zero-gc-region law4b-mpsc-consumer ring total last-seqs out-stats)))
      (for-each (lambda (t) (test-eqv (thread-join! t) per-prod)) prods)
      (test-eqv got total)
      (test-eqv (##s64vector-ref-fixnum out-stats 0) (car exp-sum-xor))
      (test-eqv (##s64vector-ref-fixnum out-stats 1) (cdr exp-sum-xor))
      (test-eqv (##s64vector-ref-fixnum out-stats 2) 0)
      (test-eqv (##zero-gc-mpsc-count ring) 0)))

  ;; --------------------------------------------------------------------------
  ;; LAW 4C: SPMC Broadcast Exact Overrun Conservation & Slow-Sub Isolation Law
  ;; --------------------------------------------------------------------------
  (let* ((bcast (##make-zero-gc-broadcast 64 16))
         (c0 (##make-zero-gc-broadcast-cursor))
         (c1 (##make-zero-gc-broadcast-cursor))
         (c2 (##make-zero-gc-broadcast-cursor))
         (n-pub 2000)
         (src (##still-copy (make-s64vector 2 0)))
         (d0 (##still-copy (make-s64vector 2 0)))
         (d1 (##still-copy (make-s64vector 2 0)))
         (d2 (##still-copy (make-s64vector 2 0))))
    (##zero-gc-broadcast-cursor-attach! bcast c0)
    (##zero-gc-broadcast-cursor-attach! bcast c1)
    (##zero-gc-broadcast-cursor-attach! bcast c2)
    (let* ((sub-run
            (lambda (cur dst stall?)
              (thread-start!
               (make-thread
                (lambda ()
                  (let loop ((deliv 0) (torn 0) (spins 0))
                    (when (and stall? (= deliv 5))
                      (thread-sleep! 0.005))
                    (let ((rc (##zero-gc-broadcast-try-read-s64! bcast cur dst 0 2)))
                      (cond
                       ((eqv? rc 1)
                        (let ((a (##s64vector-ref dst 0))
                              (b (##s64vector-ref dst 1)))
                          (loop (+ deliv 1)
                                (if (= b (+ (* a 7) 13)) torn (+ torn 1))
                                0)))
                       ((eqv? rc -2)
                        (loop deliv torn 0))
                       ((and (>= (##zero-gc-broadcast-write-seq bcast) n-pub)
                             (>= (##s64vector-ref cur 0) n-pub))
                        (vector deliv torn (##s64vector-ref cur 0) (##s64vector-ref cur 1)))
                       ((> spins 200000)
                        (vector deliv torn (##s64vector-ref cur 0) (##s64vector-ref cur 1)))
                       (else
                        (thread-yield!)
                        (loop deliv torn (+ spins 1)))))))))))
           (t0 (sub-run c0 d0 #f))
           (t1 (sub-run c1 d1 #f))
           (t2 (sub-run c2 d2 #t)))
      (let p-loop ((i 0))
        (when (< i n-pub)
          (##s64vector-set! src 0 i)
          (##s64vector-set! src 1 (+ (* i 7) 13))
          (##zero-gc-broadcast-publish-s64! bcast src 0 2)
          (p-loop (+ i 1))))
      (let ((wseq (##zero-gc-broadcast-write-seq bcast)))
        (test-eqv wseq n-pub)
        (for-each
         (lambda (t)
           (let* ((res (thread-join! t))
                  (deliv (vector-ref res 0))
                  (torn (vector-ref res 1))
                  (next-pos (vector-ref res 2))
                  (missed (vector-ref res 3)))
             ;; Exact algebraic conservation law: delivered + missed == next_pos <= write_seq
             (test-eqv torn 0)
             (test-eqv (+ deliv missed) next-pos)
             (test-eqv (<= next-pos wseq) #t)))
         (list t0 t1 t2)))))

  ;; --------------------------------------------------------------------------
  ;; LAW 4D: Sharded Slab ABA Immunity & Signed Occupancy Conservation Law
  ;; --------------------------------------------------------------------------
  (let* ((slab (##make-zero-gc-slab 64 64))
         (stale-h (##zero-gc-slab-alloc! slab 1)))
    (test-eqv (##fixnum? stale-h) #t)
    (test-eqv (##zero-gc-slab-release! slab stale-h) #t)
    (let* ((stop (vector #f))
           (attacker
            (thread-start!
             (make-thread
              (lambda ()
                (let loop ((accepted 0) (iter 0))
                  (if (##vector-cas! stop 0 #f #f)
                      accepted
                      (let* ((a1 (if (##zero-gc-slab-retain! slab stale-h) 1 0))
                             (a2 (if (eqv? (##zero-gc-slab-release! slab stale-h) -1) 0 1))
                             (a3 (if (##zero-gc-slab-fixnum-set! slab stale-h 0 42) 1 0))
                             (a4 (if (eq? (##zero-gc-slab-fixnum-ref slab stale-h 0) #f) 0 1)))
                        (when (fx= (fxand iter 15) 0) (thread-yield!))
                        (loop (+ accepted a1 a2 a3 a4) (fx+ iter 1)))))))))
           (workers
            (let loop ((w 0) (acc '()))
              (if (< w 4)
                  (loop (+ w 1)
                        (cons (thread-start!
                               (make-thread
                                (lambda ()
                                  (if is-compiled
                                      (##with-zero-gc-region law4d-slab-worker slab 4000 (* w 10000))
                                      (let s-loop ((i 0) (bad 0))
                                        (if (< i 200)
                                            (let ((h (##zero-gc-slab-alloc! slab 1)))
                                              (if (##fixnum? h)
                                                  (begin
                                                    (##zero-gc-slab-fixnum-set! slab h 0 i)
                                                    (let ((v (##zero-gc-slab-fixnum-ref slab h 0)))
                                                      (##zero-gc-slab-release! slab h)
                                                      (s-loop (+ i 1) (if (= v i) bad (+ bad 1)))))
                                                  (s-loop i bad)))
                                            bad))))))
                              acc))
                  acc))))
      (for-each (lambda (t) (test-eqv (thread-join! t) 0)) workers)
      (##vector-cas! stop 0 #t #f)
      ;; Zero stale-handle acceptance under ABA bombardment + exact 0 occupancy
      (test-eqv (thread-join! attacker) 0)
      (test-eqv (##zero-gc-slab-in-use slab) 0)))

  ;; --------------------------------------------------------------------------
  ;; LAW 4E: Vectored `slab-fd-iov` Byte, Tail, Aliasing & Rollback Conservation
  ;; --------------------------------------------------------------------------
  (when has-posix-fd
    (let* ((slab (##make-zero-gc-slab 16 128))
           (fds (##still-copy (make-s64vector 2 -1)))
           (hs (##still-copy (make-s64vector 3 0)))
           (offs (##still-copy (make-s64vector 3 0)))
           (lens (##still-copy (make-s64vector 3 0)))
           (w-hs (##still-copy (make-s64vector 2 0)))
           (w-offs (##still-copy (make-s64vector 2 0)))
           (w-lens (##still-copy (make-s64vector 2 0)))
           (h0 (##zero-gc-slab-alloc! slab 1))
           (h1 (##zero-gc-slab-alloc! slab 1))
           (stale (##zero-gc-slab-alloc! slab 1)))
      (test-eqv (##zero-gc-slab-release! slab stale) #t)
      (test-eqv (##zero-gc-fd-pipe! fds) #t)
      (let ((rfd (##s64vector-ref fds 0))
            (wfd (##s64vector-ref fds 1)))
        (test-eqv (##zero-gc-fd-set-nonblock! rfd #t) #t)
        (test-eqv (##zero-gc-fd-set-nonblock! wfd #t) #t)
        ;; 1. Partial-pin rollback conservation: valid [h0, h1] followed by stale
        (##s64vector-set! hs 0 h0)
        (##s64vector-set! hs 1 h1)
        (##s64vector-set! hs 2 stale)
        (##s64vector-set! offs 0 0)
        (##s64vector-set! offs 1 0)
        (##s64vector-set! offs 2 0)
        (##s64vector-set! lens 0 16)
        (##s64vector-set! lens 1 16)
        (##s64vector-set! lens 2 16)
        (test-eqv (##zero-gc-slab-fd-try-writev! slab hs offs lens 3 wfd) -1)
        (test-eqv (##zero-gc-slab-handle-refcnt slab h0) 1)
        (test-eqv (##zero-gc-slab-handle-refcnt slab h1) 1)

        ;; 2. Partial transfer byte conservation + untouched tail payload_len_
        (##zero-gc-slab-set-payload-len! slab h1 99)
        (let ((w-u8 (##still-copy (make-u8vector 20 77))))
          (test-eqv (##zero-gc-slab-write-u8! slab h0 w-u8 0 20 0) #t)
          (##s64vector-set! hs 0 h0)
          (##s64vector-set! offs 0 0)
          (##s64vector-set! lens 0 20)
          (test-eqv (##zero-gc-slab-fd-try-writev! slab hs offs lens 1 wfd) 20)
          ;; Read 20 bytes into [h0(32), h1(32)]: h0 gets 20, h1 untouched (stays 99!)
          (##s64vector-set! hs 0 h0)
          (##s64vector-set! hs 1 h1)
          (##s64vector-set! lens 0 32)
          (##s64vector-set! lens 1 32)
          (test-eqv (##zero-gc-slab-fd-try-readv! slab hs offs lens 2 rfd) 20)
          (test-eqv (##zero-gc-slab-payload-len slab h0) 20)
          (test-eqv (##zero-gc-slab-payload-len slab h1) 99))

        ;; 3. Aliased [h0, h0] double-pin + mid-syscall peer drop + forced GC
        (if is-smp
            (begin
              (test-eqv (##zero-gc-fd-set-nonblock! rfd #f) #t)
              (test-eqv (##zero-gc-fd-set-nonblock! wfd #f) #t)
              (##s64vector-set! hs 0 h0)
              (##s64vector-set! hs 1 h0)
              (##s64vector-set! offs 0 0)
              (##s64vector-set! offs 1 32)
              (##s64vector-set! lens 0 32)
              (##s64vector-set! lens 1 32)
              (##s64vector-set! w-hs 0 h1)
              (##s64vector-set! w-offs 0 0)
              (##s64vector-set! w-lens 0 64)
              (let ((reader
                     (thread-start!
                      (make-thread
                       (lambda ()
                         (##zero-gc-slab-fd-readv! slab hs offs lens 2 rfd))))))
                (thread-sleep! 0.005)
                ;; Drop peer ownership of h0 mid-syscall (refcnt 3 -> 2) & force GC
                (test-eqv (##zero-gc-slab-release! slab h0) #f)
                (##gc)
                (##gc)
                (test-eqv (##zero-gc-slab-fd-writev! slab w-hs w-offs w-lens 1 wfd) 64)
                (test-eqv (thread-join! reader) 64)
                ;; h0 MUST have been cleanly reclaimed (refcnt 2 -> 1 -> 0) and be stale!
                (test-eqv (##zero-gc-slab-handle-valid? slab h0) #f)))
            (begin
              ;; Single-processor fallback: verify aliased non-blocking writev/readv conservation
              (##s64vector-set! hs 0 h0)
              (##s64vector-set! hs 1 h0)
              (##s64vector-set! offs 0 0)
              (##s64vector-set! offs 1 32)
              (##s64vector-set! lens 0 32)
              (##s64vector-set! lens 1 32)
              (test-eqv (##zero-gc-slab-fd-try-writev! slab hs offs lens 2 wfd) 64)
              (test-eqv (##zero-gc-slab-fd-try-readv! slab hs offs lens 2 rfd) 64)
              (test-eqv (##zero-gc-slab-handle-refcnt slab h0) 1)
              (test-eqv (##zero-gc-slab-release! slab h0) #t)))

        (test-eqv (##zero-gc-slab-release! slab h1) #t)
        (test-eqv (##zero-gc-slab-in-use slab) 0)
        (##zero-gc-fd-close! rfd)
        (##zero-gc-fd-close! wfd)))))

(include "#.scm")

;;; Memory-budget & zero-leak slope regression guard for Zero-GC Enclaves & IPC:
;;;   1. Exercises cyclic waves of:
;;;      - Inline (<= 512 B) and off-heap `malloc`-staged (> 512 B) Path R3
;;;        `##with-zero-gc-request-arena-export` materializations (verifying
;;;        `free(stage_buf)` and `___still_obj_refcount_dec` balance).
;;;      - Fail-closed `ESCAPE` violation unwinds in request arenas and strict
;;;        scratch regions (verifying zero leaked `___STILL` pins or buffers).
;;;      - Off-heap SPSC/MPSC/Broadcast rings and sharded lock-free slab pools
;;;        (full slot alloc/release cycles followed by GC reclamation).
;;;   2. Samples `(##process-statistics)` (`live`, `heap_size`, `still`) and
;;;      OS physical RSS after full reclamation across warmup vs steady waves,
;;;      enforcing zero still-object leaks and bounded live/RSS drift.

(declare (standard-bindings) (extended-bindings) (block))

(define (parse-leading-digits str start len)
  (let skip ((i start))
    (if (and (fx< i len)
             (let ((c (string-ref str i)))
               (or (char=? c #\space) (char=? c #\tab))))
        (skip (fx+ i 1))
        (let scan ((j i) (acc 0) (found? #f))
          (if (fx< j len)
              (let ((c (string-ref str j)))
                (if (and (char>=? c #\0) (char<=? c #\9))
                    (scan (fx+ j 1)
                          (+ (* acc 10) (- (char->integer c) (char->integer #\0)))
                          #t)
                    (if found? acc 0)))
              (if found? acc 0))))))

(define (read-linux-proc-status-bytes field-prefix)
  (with-exception-catcher
   (lambda (e) 0)
   (lambda ()
     (if (file-exists? "/proc/self/status")
         (let ((plen (string-length field-prefix)))
           (call-with-input-file "/proc/self/status"
             (lambda (port)
               (let loop ()
                 (let ((line (read-line port)))
                   (if (eof-object? line)
                       0
                       (let ((len (string-length line)))
                         (if (and (>= len plen)
                                  (string=? (substring line 0 plen) field-prefix))
                             (* (parse-leading-digits line plen len) 1024)
                             (loop)))))))))
         0))))

(define asan-shadow-vmsize-floor-bytes (* 1024 1024 1024 1024))

(define (asan-quarantine-active?)
  ;; AddressSanitizer retains freed malloc blocks inside its 256 MiB UAF
  ;; quarantine FIFO rather than recycling them across steady-state waves, and
  ;; maps >= 1 TiB of shadow virtual address space (VmSize) at startup.
  (or (string? (getenv "ASAN_OPTIONS" #f))
      (>= (read-linux-proc-status-bytes "VmSize:")
          asan-shadow-vmsize-floor-bytes)))

(define (read-posix-ps-rss-bytes)
  (with-exception-catcher
   (lambda (e) 0)
   (lambda ()
     (let* ((pid-str (number->string (##os-getpid)))
            (port (open-process
                   (list path: "/bin/ps"
                         arguments: (list "-o" "rss=" "-p" pid-str)
                         stderr-redirection: #t)))
            (line (read-line port))
            (status (process-status port)))
       (close-port port)
       (if (and (= status 0) (string? line))
           (* (parse-leading-digits line 0 (string-length line)) 1024)
           0)))))

(define (current-rss-bytes)
  (let ((linux-rss (read-linux-proc-status-bytes "VmRSS:")))
    (if (> linux-rss 0)
        linux-rss
        (read-posix-ps-rss-bytes))))

(define (catch-enclave-violation thunk)
  (with-exception-catcher
   (lambda (e)
     (if (and (vector? e)
              (fx>= (vector-length e) 2)
              (eq? (vector-ref e 0) 'zero-gc-region-violation))
         (vector-ref e 1)
         -999))
   (lambda ()
     (thunk)
     0)))

(define (run-zero-gc-wave! wave-id large-exports large-bytes slab-slots slab-slot-bytes)
  ;; 1. Large (> 512 B) malloc-staged + small inline Path R3 exports & fail-closed traps.
  (let loop ((i 0))
    (when (fx< i large-exports)
      (let* ((fill (fxand (fx+ wave-id i) 255))
             (big (##with-zero-gc-request-arena-export 4096 ##make-u8vector large-bytes fill))
             (sm  (##with-zero-gc-request-arena-export 4096 ##make-u8vector 64 fill)))
        (test-equal large-bytes (u8vector-length big))
        (test-equal fill (u8vector-ref big (fx- large-bytes 1)))
        (test-equal 64 (u8vector-length sm))
        (test-equal fill (u8vector-ref sm 0)))
      (when (fx= (fxand i 15) 0)
        (test-eqv 3 (catch-enclave-violation
                     (lambda () (##with-zero-gc-request-arena-export 4096 ##make-u8vector 4096 1))))
        (test-eqv 6 (catch-enclave-violation
                     (lambda () (##with-zero-gc-request-arena-export 4096 ##cons wave-id i))))
        (test-eqv 6 (catch-enclave-violation
                     (lambda () (##with-zero-gc-scratch-region 4096 ##make-u8vector 64 1)))))
      (loop (fx+ i 1))))

  ;; 2. Off-heap IPC rings and lock-free sharded slab pool lifecycle.
  (let ((ring (##make-zero-gc-ring 32 32))
        (mpsc (##make-zero-gc-mpsc 32 32))
        (bcast (##make-zero-gc-broadcast 32 32))
        (slab (##make-zero-gc-slab slab-slots slab-slot-bytes))
        (fbuf (make-f64vector 8 0.0)))
    (test-assert (##zero-gc-slab? slab))
    (test-equal 32 (##zero-gc-ring-capacity ring))
    (test-equal 32 (##zero-gc-mpsc-capacity mpsc))
    (test-assert (##zero-gc-broadcast? bcast))
    (let push-pop ((k 0))
      (when (fx< k 16)
        (f64vector-set! fbuf 0 (exact->inexact (fx+ wave-id k)))
        (test-assert (##zero-gc-ring-try-push-f64! ring fbuf 0))
        (test-assert (##zero-gc-ring-try-pop-f64! ring fbuf 4))
        (test-equal (f64vector-ref fbuf 0) (f64vector-ref fbuf 4))
        (push-pop (fx+ k 1))))
    (let ((handles
           (let alloc-all ((s 0) (acc '()))
             (if (fx= s slab-slots)
                 acc
                 (let ((h (##zero-gc-slab-alloc! slab 1)))
                   (test-assert (fixnum? h))
                   (test-assert (##zero-gc-slab-fixnum-set! slab h 0 (fx+ wave-id s)))
                   (alloc-all (fx+ s 1) (cons h acc)))))))
      (test-equal slab-slots (##zero-gc-slab-in-use slab))
      (for-each (lambda (h) (test-assert (##zero-gc-slab-release! slab h))) handles)
      (test-equal 0 (##zero-gc-slab-in-use slab)))))

(define (sample-post-gc-memory!)
  ;; Indices in (##process-statistics) (lib/_kernel/continuations-and-symbols-c.scm):
  ;;   15 = latest_gc_heap_size_, 17 = latest_gc_live_,
  ;;   18 = latest_gc_movable_,   19 = latest_gc_still_.
  (##gc)
  (##gc)
  (let ((st (##process-statistics))
        (rss (current-rss-bytes)))
    (vector (inexact->exact (round (f64vector-ref st 17))) ; 0: live bytes
            (inexact->exact (round (f64vector-ref st 15))) ; 1: heap capacity bytes
            (inexact->exact (round (f64vector-ref st 19))) ; 2: still (nonmovable) bytes
            rss)))                                         ; 3: OS RSS bytes

(let* ((warmup-waves 3)
       (total-waves 8)
       (steady-waves (- total-waves warmup-waves))
       (large-exports 128)
       (large-bytes 1024) ; > 512 B stage_inline (<= ___MAX_MOVABLE) -> exercises malloc/free + ___STILL export
       (slab-slots 64)
       (slab-slot-bytes 1024)
       (wave-transient-bytes (+ (* large-exports (+ large-bytes 64))
                                (* slab-slots slab-slot-bytes)))
       (steady-transient-bytes (* steady-waves wave-transient-bytes))
       (base-sample #f)
       (final-sample #f))
  (let wloop ((w 1))
    (when (fx<= w total-waves)
      (run-zero-gc-wave! w large-exports large-bytes slab-slots slab-slot-bytes)
      (let ((samp (sample-post-gc-memory!)))
        (when (fx= w warmup-waves)
          (set! base-sample samp))
        (when (fx= w total-waves)
          (set! final-sample samp)))
      (wloop (fx+ w 1))))

  (let* ((live-drift (- (vector-ref final-sample 0) (vector-ref base-sample 0)))
         (heap-final (vector-ref final-sample 1))
         (heap-drift (- heap-final (vector-ref base-sample 1)))
         (still-drift (- (vector-ref final-sample 2) (vector-ref base-sample 2)))
         (rss-base (vector-ref base-sample 3))
         (rss-final (vector-ref final-sample 3))
         (rss-drift (- rss-final rss-base)))
    ;; 1. Zero leaked ___STILL vectors across 640 steady-state 1 KiB exports + 5 slabs.
    (test-assert (<= still-drift large-bytes))
    ;; 2. Managed live heap reclaims >99% of steady-state transient churn.
    (test-assert (< live-drift (quotient steady-transient-bytes 100)))
    ;; 3. Managed heap capacity plateaus cleanly without unbounded section growth
    ;;    (accounting for 1 MiB msection quantum per non-coordinator SMP worker).
    (let ((smp-section-slack (* (fx- (fxmax 1 (##current-vm-processor-count)) 1)
                                1048576)))
      (test-assert (< heap-drift (+ (quotient steady-transient-bytes 2)
                                    smp-section-slack))))
    ;; 4. Physical OS RSS stays O(1) bounded by active heap capacity + 1 wave
    ;;    working set under native allocators, or proportionally bounded across
    ;;    steady-waves when AddressSanitizer's UAF quarantine retains free()s.
    (let* ((native-rss-bound (+ heap-final wave-transient-bytes))
           (rss-bound (cond
                       ((string? (getenv "TSAN_OPTIONS" #f))
                        (* (+ steady-waves 3) native-rss-bound))
                       ((asan-quarantine-active?)
                        (* (+ steady-waves 1) native-rss-bound))
                       (else
                        native-rss-bound))))
      (when (and (> rss-base 0) (> rss-final 0))
        (test-assert (< rss-drift rss-bound))))))

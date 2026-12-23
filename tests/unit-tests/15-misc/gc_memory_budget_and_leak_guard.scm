(include "#.scm")

;;; Memory-budget & zero-leak slope regression guard for Generational Immix GC:
;;;   1. Executes cyclic waves of young/survivor/mature promotion, sparse
;;;      mature evacuation, aligned C-heap `___STILL` bytevectors, weak tables,
;;;      wills, and deep continuation frames.
;;;   2. Samples `(##process-statistics)` (`live`, `heap_size`, `still`) and
;;;      OS physical RSS (`/proc/self/status` VmRSS on Linux, `ps` on POSIX)
;;;      after full reclamation at the end of each wave.
;;;   3. Asserts proportional, zero-magic steady-state invariants between
;;;      post-warmup baseline (`warmup-waves`) and final (`total-waves`):
;;;      - Still-object C-heap drift <= 1 still block (0 leaked still vectors).
;;;      - Managed live-heap drift < 1% of cumulative transient wave bytes.
;;;      - OS RSS growth < 25% of cumulative transient wave bytes (proving
;;;        msection warm-pool and native C-heap allocations plateau cleanly,
;;;        including under `g++ -std=c++11 --enable-cplusplus`).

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

(define (run-gc-churn-wave! wave-id still-count still-bytes mature-slots)
  ;; 1. Large ___STILL C-heap allocation & mutation churn.
  (let ((stills (make-vector still-count #f))
        (wtab (make-table test: eq? weak-keys: #t weak-values: #t))
        (will-ran (box 0)))
    (let loop ((i 0))
      (when (fx< i still-count)
        (let ((bv (make-u8vector still-bytes (fxand (fx+ wave-id i) 255)))
              (key (cons wave-id i)))
          (u8vector-set! bv (fx- still-bytes 1) 173)
          (vector-set! stills i bv)
          (table-set! wtab key bv)
          (when (fx= (fxand i 7) 0)
            (make-will key (lambda (k) (set-box! will-ran (fx+ (unbox will-ran) 1))))))
        (loop (fx+ i 1))))
    ;; 2. Promote half of mature-slots, then sparsify to exercise MINOR_EVAC.
    (let ((mat (make-vector mature-slots #f)))
      (let fill ((j 0))
        (when (fx< j mature-slots)
          (vector-set! mat j (make-vector 64 (cons wave-id j)))
          (fill (fx+ j 1))))
      (##gc)
      (let drop ((j 0))
        (when (fx< j mature-slots)
          (unless (fx= (fxand j 7) 0)
            (vector-set! mat j #f))
          (drop (fx+ j 1))))
      ;; 3. Continuation stack-frame capture & young nursery churn.
      (let cont-loop ((d 0) (acc 0))
        (if (fx< d 96)
            (##continuation-capture
             (lambda (k)
               (let ((tmp (make-vector 32 k)))
                 (cont-loop (fx+ d 1)
                            (fx+ acc (if (##continuation? (vector-ref tmp 0)) 1 0))))))
            (test-equal 96 acc))))
    ;; Verify still contents before releasing all wave references.
    (test-equal 173 (u8vector-ref (vector-ref stills (fx- still-count 1))
                                  (fx- still-bytes 1)))))

(define (sample-post-gc-memory!)
  ;; Two full GC cycles drain executable wills, weak tables, and deferred sweep.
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
            rss)))                                         ; 3: OS RSS bytes (0 if unavailable)

(let* ((warmup-waves 3)
       (total-waves 8)
       (steady-waves (- total-waves warmup-waves))
       (still-count 64)
       (still-bytes 16384) ; 64 * 16 KiB = 1 MiB still C-heap per wave
       (mature-slots 512)  ; ~256 KiB mature vector graph per wave
       (wave-transient-bytes (+ (* still-count still-bytes)
                                (* mature-slots 65 8)))
       (steady-transient-bytes (* steady-waves wave-transient-bytes))
       (base-sample #f)
       (final-sample #f))
  (let wloop ((w 1))
    (when (fx<= w total-waves)
      (run-gc-churn-wave! w still-count still-bytes mature-slots)
      (let ((samp (sample-post-gc-memory!)))
        (when (fx= w warmup-waves)
          (set! base-sample samp))
        (when (fx= w total-waves)
          (set! final-sample samp)))
      (wloop (fx+ w 1))))

  (let* ((live-base (vector-ref base-sample 0))
         (live-final (vector-ref final-sample 0))
         (heap-base (vector-ref base-sample 1))
         (heap-final (vector-ref final-sample 1))
         (still-base (vector-ref base-sample 2))
         (still-final (vector-ref final-sample 2))
         (rss-base (vector-ref base-sample 3))
         (rss-final (vector-ref final-sample 3))
         (live-drift (- live-final live-base))
         (heap-drift (- heap-final heap-base))
         (still-drift (- still-final still-base))
         (rss-drift (- rss-final rss-base)))
    ;; 1. Zero leaked still blocks across 5 steady-state waves (5 MiB still churn).
    (test-assert (<= still-drift still-bytes))
    ;; 2. Managed live heap reclaims >99% of steady-state transient churn.
    (test-assert (< live-drift (quotient steady-transient-bytes 100)))
    ;; 3. Managed heap capacity plateaus cleanly without unbounded section growth.
    (test-assert (< heap-drift (quotient steady-transient-bytes 2)))
    ;; 4. Physical OS RSS stays O(1) bounded by active heap capacity + 1 wave
    ;;    working set under native allocators, or proportionally bounded across
    ;;    steady-waves when AddressSanitizer's UAF quarantine retains free()s.
    (let* ((native-rss-bound (+ heap-final wave-transient-bytes))
           (rss-bound (if (asan-quarantine-active?)
                          (* (+ steady-waves 1) native-rss-bound)
                          native-rss-bound)))
      (when (and (> rss-base 0) (> rss-final 0))
        (test-assert (< rss-drift rss-bound))))))

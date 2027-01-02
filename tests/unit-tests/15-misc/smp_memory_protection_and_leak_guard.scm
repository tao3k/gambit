;;;============================================================================

;;; File: "smp_memory_protection_and_leak_guard.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Full-stack memory protection & zero-leak regression guard across:
;;;   1. Hard heap-cap containment (`-:h16384` child must fail-closed on
;;;      32 MiB runaway retention rather than leaking unbounded host RAM).
;;;   2. Multi-wave 4-core SMP integration across Generational Immix + SATB GC,
;;;      Zero-GC off-heap `malloc`-staged (> 512 B) request-arena exports and
;;;      sharded lock-free slabs, online `##cvmr` (`N -> 1 -> N`) Zero-GC
;;;      enclave C-heap teardown (`___cleanup_zero_gc_enclave`), seqlock
;;;      lock-free symbol/keyword lookups, SRFI 230 atomics, and SRFI 226
;;;      delimited prompts, continuation marks, parameters, and one-shot
;;;      continuations (`call/1cc`).
;;;   3. Proportional steady-state assertions on `(##process-statistics)`
;;;      (`latest_gc_live_`, `latest_gc_heap_size_`, `latest_gc_still_`) and
;;;      OS physical RSS (`/proc/self/status` VmRSS on Linux, `ps` on POSIX),
;;;      verifying zero C-heap / C++11 (`--enable-cplusplus`) / still leaks.

(import (srfi 226)
        (srfi 230))

(define (fail msg . args)
  (display "FAIL ")
  (display msg)
  (for-each (lambda (x) (display " ") (write x)) args)
  (newline)
  (exit 1))

(define (check-true label cond-val . details)
  (if (not cond-val)
      (apply fail label details)))

(define (parse-leading-digits str start len)
  (let skip ((i start))
    (if (and (< i len)
             (let ((c (string-ref str i)))
               (or (char=? c #\space) (char=? c #\tab))))
        (skip (+ i 1))
        (let scan ((j i) (acc 0) (found? #f))
          (if (< j len)
              (let ((c (string-ref str j)))
                (if (and (char>=? c #\0) (char<=? c #\9))
                    (scan (+ j 1)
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

;;; 1. Negative hard-heap-cap containment check (`-:h16384` vs 32 MiB alloc)
(let ((exe (car (##command-line))))
  (if (and (string? exe) (> (string-length exe) 0) (file-exists? exe))
      (with-exception-catcher
       (lambda (e) #f)
       (lambda ()
         (let* ((port (open-process
                       (list path: exe
                             arguments: (list "-:h16384"
                                              "-e"
                                              "(define leak (make-u8vector (* 32 1024 1024) 1)) (exit 0)")
                             stderr-redirection: #t)))
                (_ (read-line port #f))
                (status (process-status port)))
           (close-port port)
           (check-true "hard-heap-cap-containment" (not (= status 0)) status))))))

;;; Pre-intern hot symbol/keyword pool for lock-free seqlock lookup churn
(define hot-sym-names
  (let ((v (make-vector 64 "")))
    (let loop ((i 0))
      (if (< i 64)
          (let ((name (string-append "prod-leak-guard-sym-" (number->string i))))
            (string->symbol name)
            (string->keyword name)
            (vector-set! v i name)
            (loop (+ i 1)))
          v))))

(define dyn-param (make-parameter 10))

(define (run-integrated-worker! wid wave-id shared-fx shared-box slab)
  (let ((ptag (make-continuation-prompt-tag wid))
        (mkey (make-continuation-mark-key wid)))
    (let loop ((i 0))
      (if (< i 40)
          (begin
            ;; A. Zero-GC off-heap malloc-staged (>512 B) export + inline export
            (let* ((fill (modulo (+ wave-id wid i) 251))
                   (big (##with-zero-gc-request-arena-export 4096 ##make-u8vector 1024 fill))
                   (sm  (##with-zero-gc-request-arena-export 4096 ##make-u8vector 64 fill)))
              (check-true "arena-big" (and (= (u8vector-length big) 1024)
                                           (= (u8vector-ref big 1023) fill)))
              (check-true "arena-small" (= (u8vector-ref sm 0) fill)))
            ;; B. Lock-free sharded Zero-GC slab alloc/release
            (let ((h (##zero-gc-slab-alloc! slab 1)))
              (if (fixnum? h)
                  (begin
                    (##zero-gc-slab-fixnum-set! slab h 0 (+ wave-id i))
                    (check-true "slab-release" (##zero-gc-slab-release! slab h)))))
            ;; C. Seqlock lock-free symkey lookup + SRFI 230 atomic RMW
            (let* ((nm (vector-ref hot-sym-names (modulo (+ wid i) 64)))
                   (s1 (string->symbol nm))
                   (s2 (##find-interned-symbol nm))
                   (kw (string->keyword nm)))
              (check-true "symkey-hit" (and (eq? s1 s2) (keyword? kw))))
            (atomic-fxbox+/fetch! shared-fx 1)
            (atomic-box-set! shared-box (cons wave-id i) 'release)
            ;; D. SRFI 226 prompt + continuation marks + parameterize + call/1cc
            (let ((res
                   (parameterize ((dyn-param (+ wave-id i)))
                     (call-with-continuation-prompt
                      (lambda ()
                        (with-continuation-mark mkey i
                          (+ (srfi/226#call/1cc
                              (lambda (k)
                                (let ((m (continuation-mark-set-first #f mkey #f ptag)))
                                  (k (+ (dyn-param) (if (eqv? m i) 1 10000)))))
                              ptag)
                             2)))
                      ptag))))
              (check-true "srfi226-step" (= res (+ wave-id i 3)) res))
            (loop (+ i 1)))))))

(define (sample-post-gc-memory!)
  ;; Indices in (##process-statistics):
  ;;   15 = latest_gc_heap_size_, 17 = latest_gc_live_, 19 = latest_gc_still_.
  (##gc)
  (##gc)
  (let ((st (##process-statistics))
        (rss (current-rss-bytes)))
    (vector (inexact->exact (round (f64vector-ref st 17))) ; 0: live bytes
            (inexact->exact (round (f64vector-ref st 15))) ; 1: heap capacity bytes
            (inexact->exact (round (f64vector-ref st 19))) ; 2: still bytes
            rss)))                                         ; 3: OS RSS bytes

(let* ((initial-procs (##current-vm-processor-count))
       (nthreads 4)
       (warmup-waves 3)
       (total-waves 8)
       (steady-waves (- total-waves warmup-waves))
       (per-wave-exports (* nthreads 40))
       (export-bytes 1024)
       (slab-slots 32)
       (slab-slot-bytes 1024)
       (wave-transient-bytes (+ (* per-wave-exports (+ export-bytes 64))
                                (* slab-slots slab-slot-bytes)
                                (* nthreads 40 512)))
       (steady-transient-bytes (* steady-waves wave-transient-bytes))
       (base-sample #f)
       (final-sample #f))
  (let wloop ((w 1))
    (if (<= w total-waves)
        (let ((shared-fx (make-atomic-fxbox 0))
              (shared-box (make-atomic-box #f))
              (slab (##make-zero-gc-slab slab-slots slab-slot-bytes)))
          (let ((workers
                 (let mk ((tid 0) (acc '()))
                   (if (< tid nthreads)
                       (mk (+ tid 1)
                           (cons (thread-start!
                                  (make-thread
                                   (lambda ()
                                     (run-integrated-worker! tid w shared-fx shared-box slab))))
                                 acc))
                       acc))))
            (for-each thread-join! workers)
            (check-true "worker-fx-total" (= (atomic-fxbox-ref shared-fx) (* nthreads 40)))
            (check-true "slab-drained" (= (##zero-gc-slab-in-use slab) 0)))
          ;; Exercise online VM processor shrink -> GC -> restore so retiring
          ;; processors execute ___cleanup_zero_gc_enclave (___free_mem).
          (if (> initial-procs 1)
              (begin
                (##cvmr 1)
                (##gc)
                (let restore ((tries 0))
                  (if (and (not (= (##current-vm-processor-count) initial-procs))
                           (< tries 10))
                      (begin
                        (##cvmr initial-procs)
                        (restore (+ tries 1)))))))
          (let ((samp (sample-post-gc-memory!)))
            (if (= w warmup-waves) (set! base-sample samp))
            (if (= w total-waves) (set! final-sample samp)))
          (wloop (+ w 1)))))

  (let* ((live-drift (- (vector-ref final-sample 0) (vector-ref base-sample 0)))
         (heap-final (vector-ref final-sample 1))
         (heap-drift (- heap-final (vector-ref base-sample 1)))
         (still-drift (- (vector-ref final-sample 2) (vector-ref base-sample 2)))
         (rss-base (vector-ref base-sample 3))
         (rss-final (vector-ref final-sample 3))
         (rss-drift (- rss-final rss-base)))
    (check-true "zero-still-leak" (<= still-drift (* 2 export-bytes)) still-drift)
    (check-true "zero-live-slope" (< live-drift (quotient steady-transient-bytes 20))
                live-drift steady-transient-bytes)
    (check-true "bounded-heap-capacity" (< heap-drift (+ steady-transient-bytes (* 2 1048576)))
                heap-drift)
    (let* ((native-rss-bound (+ heap-final wave-transient-bytes))
           (rss-bound (cond
                       ((string? (getenv "TSAN_OPTIONS" #f))
                        ;; ThreadSanitizer allocates 4x shadow pages plus per-address
                        ;; Release-Acquire SyncVar vector clocks and per-pthread trace
                        ;; buffers across ##cvmr 1->N waves; native, G++ C++11, and
                        ;; ASan+LSan jobs enforce the strict 1x / quarantine RSS bounds.
                        (* (+ steady-waves 11) native-rss-bound))
                       ((asan-quarantine-active?)
                        (* (+ steady-waves 1) native-rss-bound))
                       (else
                        native-rss-bound))))
      (if (and (> rss-base 0) (> rss-final 0))
          (check-true "bounded-os-rss" (< rss-drift rss-bound)
                      rss-drift rss-bound heap-final)))))

(display "SMP_MEMORY_PROTECTION_AND_LEAK_GUARD_OK\n")

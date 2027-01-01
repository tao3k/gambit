;;;============================================================================
;;;
;;; File: "smp_zero_gc_slab_fd_io.scm"
;;;
;;; Unit, enclave-isolation, mid-syscall concurrent-release custody, and
;;; active-GC-storm streaming stress tests for zero-copy off-heap slab <-> OS FD
;;; direct I/O (`lib/_zero_gc/slab-fd-io.inc`).
;;;
;;;============================================================================

(declare (standard-bindings) (extended-bindings) (block))

(define (fail msg . args)
  (display "FAIL smp_zero_gc_slab_fd_io: ")
  (display msg)
  (for-each (lambda (a) (display " ") (write a)) args)
  (newline)
  (exit 1))

(define (assert-eq! label got want)
  (if (not (equal? got want))
      (fail label 'got: got 'want: want)))

(define (assert-true! label cond)
  (if (not cond)
      (fail label 'got: cond 'want: #t)))

(define (catch-violation thunk)
  (with-exception-catcher
   (lambda (e)
     (if (and (vector? e)
              (>= (vector-length e) 2)
              (eq? (vector-ref e 0) 'zero-gc-region-violation))
         'violation
         (list 'other-exc e)))
   (lambda ()
     (thunk)
     'no-exc)))

(define (make-pipe-fds)
  (let ((v (make-s64vector 2 -1)))
    (assert-true! "pipe-create" (##zero-gc-fd-pipe! v))
    (cons (s64vector-ref v 0) (s64vector-ref v 1))))

(define (fill-slab-pattern! slab h len seed)
  (let loop ((i 0))
    (if (< i len)
        (begin
          (assert-eq! "u8-set"
                      (##zero-gc-slab-u8-set! slab h i (bitwise-and (+ seed (* i 17)) 255))
                      #t)
          (loop (+ i 1)))))
  (assert-eq! "set-payload-len" (##zero-gc-slab-set-payload-len! slab h len) #t))

(define (verify-slab-pattern! label slab h len seed)
  (assert-eq! (string-append label "-len") (##zero-gc-slab-payload-len slab h) len)
  (let loop ((i 0))
    (if (< i len)
        (let ((got (##zero-gc-slab-u8-ref slab h i))
              (want (bitwise-and (+ seed (* i 17)) 255)))
          (if (not (eqv? got want))
              (fail label 'idx: i 'got: got 'want: want))
          (loop (+ i 1))))))

;; Test 1: Bounds, stale handles, O_NONBLOCK fail-closed, and enclave blocking trap
(define (test-validation-and-enclave-guard!)
  (let* ((slab (##make-zero-gc-slab 8 1024))
         (fds (make-pipe-fds))
         (rfd (car fds))
         (wfd (cdr fds))
         (h (##zero-gc-slab-alloc! slab 1)))
    (assert-true! "alloc-valid" (and (fixnum? h) (> h 0)))

    ;; Blocking FD rejected fail-closed by try-read! / try-write!
    (assert-eq! "try-read-on-blocking-fd"
                (##zero-gc-slab-fd-try-read! slab h rfd 0 64) -1)
    (assert-eq! "try-write-on-blocking-fd"
                (##zero-gc-slab-fd-try-write! slab h wfd 0 64) -1)

    ;; Bounds overflow / invalid args fail closed
    (assert-eq! "oob-offset" (##zero-gc-slab-fd-read! slab h rfd 1025 1) -1)
    (assert-eq! "oob-len" (##zero-gc-slab-fd-read! slab h rfd 512 513) -1)
    (assert-eq! "neg-off" (##zero-gc-slab-fd-read! slab h rfd -1 8) -1)
    (assert-eq! "neg-fd" (##zero-gc-slab-fd-read! slab h -1 0 8) -1)
    (assert-eq! "bad-slab" (##zero-gc-slab-fd-read! (make-u8vector 64 0) h rfd 0 8) -1)

    ;; Blocking fd-read! / fd-write! MUST trap inside zero-gc enclave!
    (assert-eq! "enclave-blocks-fd-read"
                (catch-violation
                 (lambda ()
                   (##with-zero-gc-region ##zero-gc-slab-fd-read! slab h rfd 0 8)))
                'violation)
    (assert-eq! "enclave-blocks-fd-write"
                (catch-violation
                 (lambda ()
                   (##with-zero-gc-region ##zero-gc-slab-fd-write! slab h wfd 0 8)))
                'violation)

    ;; Verify zero leaked pins after all errors/traps
    (assert-eq! "refcnt-after-errors" (##zero-gc-slab-handle-refcnt slab h) 1)

    ;; Stale handle rejected after release!
    (assert-eq! "release-h" (##zero-gc-slab-release! slab h) #t)
    (assert-eq! "stale-fd-read" (##zero-gc-slab-fd-read! slab h rfd 0 8) -1)
    (assert-eq! "stale-fd-write" (##zero-gc-slab-fd-write! slab h wfd 0 8) -1)
    (assert-eq! "in-use-zero-1" (##zero-gc-slab-in-use slab) 0)

    (assert-eq! "close-r1" (##zero-gc-fd-close! rfd) #t)
    (assert-eq! "close-w1" (##zero-gc-fd-close! wfd) #t)))

;; Test 2: Enclave-safe non-blocking zero-copy pipe round-trip (0 GC allocs!)
(define (test-enclave-nonblock-roundtrip!)
  (let* ((slab (##make-zero-gc-slab 8 4096))
         (fds (make-pipe-fds))
         (rfd (car fds))
         (wfd (cdr fds))
         (ha (##zero-gc-slab-alloc! slab 1))
         (hb (##zero-gc-slab-alloc! slab 1)))
    (assert-eq! "set-nb-r" (##zero-gc-fd-set-nonblock! rfd #t) #t)
    (assert-eq! "set-nb-w" (##zero-gc-fd-set-nonblock! wfd #t) #t)

    (fill-slab-pattern! slab ha 4096 37)

    (assert-eq! "enclave-try-read-eagain"
                (##with-zero-gc-region ##zero-gc-slab-fd-try-read! slab hb rfd 0 4096)
                #f)
    (assert-eq! "enclave-try-write-bytes"
                (##with-zero-gc-region ##zero-gc-slab-fd-try-write! slab ha wfd 0 4096)
                4096)
    (assert-eq! "enclave-try-read-bytes"
                (##with-zero-gc-region ##zero-gc-slab-fd-try-read! slab hb rfd 0 4096)
                4096)

    (verify-slab-pattern! "enclave-nb" slab hb 4096 37)
    (assert-eq! "ha-rc-clean" (##zero-gc-slab-handle-refcnt slab ha) 1)
    (assert-eq! "hb-rc-clean" (##zero-gc-slab-handle-refcnt slab hb) 1)
    (assert-eq! "rel-ha" (##zero-gc-slab-release! slab ha) #t)
    (assert-eq! "rel-hb" (##zero-gc-slab-release! slab hb) #t)
    (assert-eq! "in-use-zero-2" (##zero-gc-slab-in-use slab) 0)

    (assert-eq! "close-r2" (##zero-gc-fd-close! rfd) #t)
    (assert-eq! "close-w2" (##zero-gc-fd-close! wfd) #t)))

;; Test 3: Blocking read + mid-syscall concurrent last release + forced GC storm!
(define (test-mid-syscall-release-and-gc-custody!)
  (let* ((slab (##make-zero-gc-slab 8 1024))
         (fds (make-pipe-fds))
         (rfd (car fds))
         (wfd (cdr fds))
         (h-read (##zero-gc-slab-alloc! slab 1))
         (h-write (##zero-gc-slab-alloc! slab 1)))
    (fill-slab-pattern! slab h-write 512 91)

    (if (< (##current-vm-processor-count) 2)
        ;; Single-processor VM: verify blocking write -> read + GC custody without self-deadlock
        (begin
          (assert-eq! "p1-write-512"
                      (##zero-gc-slab-fd-write! slab h-write wfd 0 512) 512)
          (assert-eq! "p1-read-512"
                      (##zero-gc-slab-fd-read! slab h-read rfd 0 512) 512)
          (verify-slab-pattern! "p1-blocking" slab h-read 512 91)
          (assert-eq! "p1-rel-r" (##zero-gc-slab-release! slab h-read) #t)
          (assert-eq! "p1-rel-w" (##zero-gc-slab-release! slab h-write) #t)
          (assert-eq! "in-use-zero-3-p1" (##zero-gc-slab-in-use slab) 0))
        (let ((reader
               (thread-start!
                (make-thread
                 (lambda ()
                   (##zero-gc-slab-fd-read! slab h-read rfd 0 512))))))
          ;; Wait until reader atomically pinned h-read (refcnt == 2) before kernel read
          (let wait-pin ((spins 0))
            (if (< (##zero-gc-slab-handle-refcnt slab h-read) 2)
                (begin
                  (if (> spins 500000)
                      (fail "reader-never-pinned-slot"))
                  (thread-yield!)
                  (wait-pin (+ spins 1)))))

          ;; Drop the ONLY external handle while reader is blocked in kernel read()!
          ;; Slot must stay alive (release returns #f because internal pin keeps refcnt == 1).
          (assert-eq! "mid-syscall-release-keeps-alive"
                      (##zero-gc-slab-release! slab h-read) #f)
          (assert-eq! "slot-still-valid-mid-syscall"
                      (##zero-gc-slab-handle-valid? slab h-read) #t)
          (assert-eq! "slot-refcnt-is-1-mid-syscall"
                      (##zero-gc-slab-handle-refcnt slab h-read) 1)

          ;; Trigger 5 full GCs while reader is parked in blocking_ffi!
          (let gc-loop ((k 0))
            (if (< k 5)
                (begin
                  (let ((junk (make-vector 4096 k)))
                    (vector-set! junk 0 k))
                  (##gc)
                  (gc-loop (+ k 1)))))

          ;; Now unblock reader with 512 bytes directly from h-write
          (assert-eq! "wake-writer-bytes"
                      (##zero-gc-slab-fd-write! slab h-write wfd 0 512) 512)

          (let ((nread (thread-join! reader)))
            (assert-eq! "reader-completed-512" nread 512))

          ;; Internal unwind MUST have performed 1->0 gen bump & home-shard reclaim!
          (assert-eq! "slot-reclaimed-after-unwind"
                      (##zero-gc-slab-handle-valid? slab h-read) #f)
          (assert-eq! "release-h-write" (##zero-gc-slab-release! slab h-write) #t)
          (assert-eq! "in-use-zero-3" (##zero-gc-slab-in-use slab) 0)))

    (assert-eq! "close-r3" (##zero-gc-fd-close! rfd) #t)
    (assert-eq! "close-w3" (##zero-gc-fd-close! wfd) #t)))

(define (fd-write-all! slab h wfd total)
  (let loop ((off 0))
    (if (< off total)
        (let ((n (##zero-gc-slab-fd-write! slab h wfd off (- total off))))
          (if (or (not (fixnum? n)) (<= n 0))
              (fail "stream-write-failed" 'n: n 'off: off))
          (loop (+ off n))))))

(define (fd-read-all! slab h rfd total)
  (let loop ((off 0))
    (if (< off total)
        (let ((n (##zero-gc-slab-fd-read! slab h rfd off (- total off))))
          (if (or (not (fixnum? n)) (<= n 0))
              (fail "stream-read-failed" 'n: n 'off: off))
          (loop (+ off n))))))

;; Test 4: Multi-core streaming pipe pipeline under active concurrent GC storm
(define (test-concurrent-streaming-under-gc-storm!)
  (let* ((slab (##make-zero-gc-slab 64 4096))
         (fds (make-pipe-fds))
         (rfd (car fds))
         (wfd (cdr fds))
         (n-frames 400)
         (frame-bytes 4096)
         (stop-flag (vector 0))
         (storm-threads
          (map (lambda (tid)
                 (thread-start!
                  (make-thread
                   (lambda ()
                     (let loop ((k 0))
                       (if (= (##vector-cas! stop-flag 0 0 0) 0)
                           (let ((v (make-u8vector 8192 (bitwise-and (+ tid k) 255))))
                             (u8vector-set! v 0 (bitwise-and k 255))
                             (if (= (bitwise-and k 63) 0)
                                 (thread-yield!))
                             (loop (+ k 1)))))))))
               '(1 2)))
         (writer
          (thread-start!
           (make-thread
            (lambda ()
              (let loop ((i 0))
                (if (< i n-frames)
                    (let ((h (let alloc ()
                               (let ((x (##zero-gc-slab-alloc! slab 1)))
                                 (if x x (begin (thread-yield!) (alloc)))))))
                      (let ((seed (bitwise-and (* (+ i 1) 13) 255)))
                        (##zero-gc-slab-u8-set! slab h 0 seed)
                        (##zero-gc-slab-u8-set! slab h 2048 (bitwise-xor seed 85))
                        (##zero-gc-slab-u8-set! slab h (- frame-bytes 1) (bitwise-xor seed 170))
                        (##zero-gc-slab-set-payload-len! slab h frame-bytes)
                        (fd-write-all! slab h wfd frame-bytes)
                        (assert-eq! "stream-w-rel" (##zero-gc-slab-release! slab h) #t))
                      (loop (+ i 1)))))))))
         (reader
          (thread-start!
           (make-thread
            (lambda ()
              (let loop ((i 0))
                (if (< i n-frames)
                    (let ((h (let alloc ()
                               (let ((x (##zero-gc-slab-alloc! slab 1)))
                                 (if x x (begin (thread-yield!) (alloc)))))))
                      (let ((seed (bitwise-and (* (+ i 1) 13) 255)))
                        (fd-read-all! slab h rfd frame-bytes)
                        (assert-eq! "stream-len" (##zero-gc-slab-payload-len slab h) frame-bytes)
                        (assert-eq! "stream-b0" (##zero-gc-slab-u8-ref slab h 0) seed)
                        (assert-eq! "stream-bmid"
                                    (##zero-gc-slab-u8-ref slab h 2048)
                                    (bitwise-xor seed 85))
                        (assert-eq! "stream-bend"
                                    (##zero-gc-slab-u8-ref slab h (- frame-bytes 1))
                                    (bitwise-xor seed 170))
                        (assert-eq! "stream-r-rel" (##zero-gc-slab-release! slab h) #t))
                      (loop (+ i 1))))))))))
    (thread-join! writer)
    (thread-join! reader)
    (##vector-cas! stop-flag 0 1 0)
    (for-each thread-join! storm-threads)
    (assert-eq! "in-use-zero-4" (##zero-gc-slab-in-use slab) 0)
    (assert-eq! "close-r4" (##zero-gc-fd-close! rfd) #t)
    (assert-eq! "close-w4" (##zero-gc-fd-close! wfd) #t)))

(let ((probe (make-s64vector 2 -1)))
  (if (##zero-gc-fd-pipe! probe)
      (begin
        (##zero-gc-fd-close! (s64vector-ref probe 0))
        (##zero-gc-fd-close! (s64vector-ref probe 1))
        (test-validation-and-enclave-guard!)
        (test-enclave-nonblock-roundtrip!)
        (test-mid-syscall-release-and-gc-custody!)
        (if (>= (##current-vm-processor-count) 2)
            (test-concurrent-streaming-under-gc-storm!)))))
(display "SMP_ZERO_GC_SLAB_FD_IO_PASS\n")

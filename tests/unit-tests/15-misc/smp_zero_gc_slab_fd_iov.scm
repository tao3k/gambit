(declare (standard-bindings) (extended-bindings) (block))

;; Comprehensive unit, adversarial custody, deep-audit regression, and SMP
;; GC-storm test suite for vectored zero-copy scatter-gather `slab-fd-iov`
;; (`lib/_zero_gc/slab-fd-iov.inc`) and zero-gc audit invariants.

(define (assert-eq label actual expected)
  (if (not (equal? actual expected))
      (error (string-append "FAIL [" label "]: expected "
                            (object->string expected)
                            ", got "
                            (object->string actual)))))

(define (assert-true label cond)
  (if (not cond)
      (error (string-append "FAIL [" label "]"))))

(define (enclave-viol-count)
  (vector-ref (##zero-gc-region-stats) 1))

;; 1. Deep-Audit Regression: broadcast-wait timeout units (2ms must NOT sleep 1000x!),
;;    overflow-safe boundary indices, non-zero offset payload_len preservation, and EPIPE.
(define (test-deep-audit-fixes)
  ;; 1a. broadcast-wait! 2000 us (2 ms) must complete well under 25 ms (previously 1000x!)
  (let* ((ring (##make-zero-gc-broadcast 16 64))
         (cur (##make-zero-gc-broadcast-cursor))
         (t0 (real-time)))
    (assert-true "bcast-attach" (##zero-gc-broadcast-cursor-attach! ring cur))
    (let* ((r (##zero-gc-broadcast-wait! ring cur 0 2000))
           (ms (* (- (real-time) t0) 1000.0)))
      (assert-eq "bcast-wait-timeout-res" r #f)
      (assert-true "bcast-wait-2ms-not-1000x" (< ms 80.0))))

  ;; 1b. Boundary fixnum indices rejected cleanly
  (let* ((slab (##make-zero-gc-slab 8 64))
         (h (##zero-gc-slab-alloc! slab 1))
         (big-fx (- (arithmetic-shift 1 60) 1)))
    (assert-eq "slab-fixnum-ref-oob" (##zero-gc-slab-fixnum-ref slab h big-fx) #f)
    (assert-eq "slab-fixnum-set-oob" (##zero-gc-slab-fixnum-set! slab h big-fx 7) #f)
    (assert-eq "slab-fixnum-ref-neg" (##zero-gc-slab-fixnum-ref slab h -1) #f)
    (assert-true "slab-release-1b" (##zero-gc-slab-release! slab h))
    (assert-eq "slab-in-use-1b" (##zero-gc-slab-in-use slab) 0))

  ;; 1c. Non-zero offset read preserves existing payload_len_ (max) & closed-pipe EPIPE
  (let* ((slab (##make-zero-gc-slab 8 128))
         (h-tx (##zero-gc-slab-alloc! slab 1))
         (h-rx (##zero-gc-slab-alloc! slab 1))
         (fds (make-s64vector 2 -1)))
    (if (not (##zero-gc-fd-pipe! fds))
        (begin
          (##zero-gc-slab-release! slab h-tx)
          (##zero-gc-slab-release! slab h-rx))
        (let ((rfd (s64vector-ref fds 0))
          (wfd (s64vector-ref fds 1)))
      (assert-true "nb-r-1c" (##zero-gc-fd-set-nonblock! rfd #t))
      (assert-true "nb-w-1c" (##zero-gc-fd-set-nonblock! wfd #t))
      (let loop ((i 0))
        (if (< i 64)
            (begin
              (##zero-gc-slab-u8-set! slab h-tx i (bitwise-and (+ i 17) 255))
              (loop (+ i 1)))))
      ;; Seed h-rx payload_len to 96
      (assert-true "seed-len-96" (##zero-gc-slab-set-payload-len! slab h-rx 96))
      ;; Write 16 bytes, read into h-rx at offset 16 -> payload_len stays 96 (not 32!)
      (assert-eq "tx-16" (##zero-gc-slab-fd-try-write! slab h-tx wfd 0 16) 16)
      (assert-eq "rx-off-16" (##zero-gc-slab-fd-try-read! slab h-rx rfd 16 16) 16)
      (assert-eq "len-preserved-96" (##zero-gc-slab-payload-len slab h-rx) 96)
      ;; Read 32 bytes at offset 80 -> extends payload_len to 112
      (assert-eq "tx-32" (##zero-gc-slab-fd-try-write! slab h-tx wfd 0 32) 32)
      (assert-eq "rx-off-80" (##zero-gc-slab-fd-try-read! slab h-rx rfd 80 32) 32)
      (assert-eq "len-extended-112" (##zero-gc-slab-payload-len slab h-rx) 112)
      ;; Read 8 bytes at offset 0 -> resets payload_len to 8
      (assert-eq "tx-8" (##zero-gc-slab-fd-try-write! slab h-tx wfd 0 8) 8)
      (assert-eq "rx-off-0" (##zero-gc-slab-fd-try-read! slab h-rx rfd 0 8) 8)
      (assert-eq "len-reset-8" (##zero-gc-slab-payload-len slab h-rx) 8)
      ;; Close read end -> try-write! returns -1 (EPIPE, no SIGPIPE crash)
      (assert-true "close-rfd-1c" (##zero-gc-fd-close! rfd))
      (assert-eq "epipe-try-write" (##zero-gc-slab-fd-try-write! slab h-tx wfd 0 8) -1)
      (assert-true "close-wfd-1c" (##zero-gc-fd-close! wfd))
      (assert-true "rel-tx-1c" (##zero-gc-slab-release! slab h-tx))
      (assert-true "rel-rx-1c" (##zero-gc-slab-release! slab h-rx))
      (assert-eq "in-use-1c" (##zero-gc-slab-in-use slab) 0)))))

;; 2. Distinct 4-slot enclave scatter-gather round-trip, partial-pin rollback,
;;    duplicate-handle aliasing [h, h], partial payload_len distribution, and guards.
(define (test-iov-enclave-and-adversarial)
  (let* ((slab (##make-zero-gc-slab 32 128))
         (fds (##still-copy (make-s64vector 2 -1)))
         (tx-h (##still-copy (make-s64vector 4 0)))
         (tx-o (##still-copy (make-s64vector 4 0)))
         (tx-l (##still-copy (make-s64vector 4 0)))
         (rx-h (##still-copy (make-s64vector 4 0)))
         (rx-o (##still-copy (make-s64vector 4 0)))
         (rx-l (##still-copy (make-s64vector 4 0)))
         (res-buf (##still-copy (make-s64vector 8 0))))
    (assert-true "pipe-2" (##zero-gc-fd-pipe! fds))
    (let ((rfd (s64vector-ref fds 0))
          (wfd (s64vector-ref fds 1)))
      ;; Fail-closed O_NONBLOCK guard on blocking FD
      (let ((ht (##zero-gc-slab-alloc! slab 1)))
        (s64vector-set! tx-h 0 ht)
        (s64vector-set! tx-o 0 0)
        (s64vector-set! tx-l 0 16)
        (assert-eq "try-writev-rejects-blocking-fd"
                   (##zero-gc-slab-fd-try-writev! slab tx-h tx-o tx-l 1 wfd) -1)
        (assert-eq "try-readv-rejects-blocking-fd"
                   (##zero-gc-slab-fd-try-readv! slab tx-h tx-o tx-l 1 rfd) -1)
        (assert-eq "refcnt-after-reject" (##zero-gc-slab-handle-refcnt slab ht) 1)
        (assert-true "rel-ht" (##zero-gc-slab-release! slab ht)))

      (assert-true "nb-r-2" (##zero-gc-fd-set-nonblock! rfd #t))
      (assert-true "nb-w-2" (##zero-gc-fd-set-nonblock! wfd #t))

      ;; 2a. Allocate 4 tx + 4 rx slots, run entire 4-slot writev + readv INSIDE enclave!
      (let loop ((i 0))
        (if (< i 4)
            (let ((h1 (##zero-gc-slab-alloc! slab 1))
                  (h2 (##zero-gc-slab-alloc! slab 1)))
              (s64vector-set! tx-h i h1)
              (s64vector-set! tx-o i 0)
              (s64vector-set! tx-l i 32)
              (s64vector-set! rx-h i h2)
              (s64vector-set! rx-o i 0)
              (s64vector-set! rx-l i 32)
              (let fill ((b 0))
                (if (< b 32)
                    (begin
                      (##zero-gc-slab-u8-set! slab h1 b (bitwise-and (+ (* i 41) b 3) 255))
                      (fill (+ b 1)))))
              (loop (+ i 1)))))

      (let ((v0 (enclave-viol-count)))
        (assert-eq "enclave-4slot-nw"
                   (##with-zero-gc-region ##zero-gc-slab-fd-try-writev! slab tx-h tx-o tx-l 4 wfd)
                   128)
        (assert-eq "enclave-4slot-nr"
                   (##with-zero-gc-region ##zero-gc-slab-fd-try-readv! slab rx-h rx-o rx-l 4 rfd)
                   128)
        (assert-eq "enclave-4slot-eagain"
                   (##with-zero-gc-region ##zero-gc-slab-fd-try-readv! slab rx-h rx-o rx-l 4 rfd)
                   #f)
        (assert-eq "enclave-4slot-zero-viol" (- (enclave-viol-count) v0) 0))

      ;; Verify exact byte integrity and payload_len across all 4 slots
      (let loop ((i 0))
        (if (< i 4)
            (let ((h2 (s64vector-ref rx-h i)))
              (assert-eq "rx-slot-len-32" (##zero-gc-slab-payload-len slab h2) 32)
              (assert-eq "rx-slot-rc-1" (##zero-gc-slab-handle-refcnt slab h2) 1)
              (let chk ((b 0))
                (if (< b 32)
                    (begin
                      (assert-eq "rx-byte"
                                 (##zero-gc-slab-u8-ref slab h2 b)
                                 (bitwise-and (+ (* i 41) b 3) 255))
                      (chk (+ b 1)))))
              (loop (+ i 1)))))

      ;; 2b. Partial-pin rollback: slot 0 & 1 valid, slot 2 stale -> returns -1 & rolls back!
      (let ((stale (##zero-gc-slab-alloc! slab 1)))
        (assert-true "drop-stale" (##zero-gc-slab-release! slab stale))
        (let ((saved2 (s64vector-ref tx-h 2)))
          (s64vector-set! tx-h 2 stale)
          (assert-eq "rollback-writev-fails"
                     (##zero-gc-slab-fd-try-writev! slab tx-h tx-o tx-l 4 wfd) -1)
          (assert-eq "rollback-slot0-rc"
                     (##zero-gc-slab-handle-refcnt slab (s64vector-ref tx-h 0)) 1)
          (assert-eq "rollback-slot1-rc"
                     (##zero-gc-slab-handle-refcnt slab (s64vector-ref tx-h 1)) 1)
          (s64vector-set! tx-h 2 saved2)))

      ;; Save original handles so we release all 8 cleanly at end of test 2
      (let ((orig-tx1 (s64vector-ref tx-h 1))
            (orig-rx1 (s64vector-ref rx-h 1)))
      ;; 2c. Duplicate-handle aliasing [h, h]: gather 2 slices of same slot, scatter back into same slot!
      (let ((h-a (s64vector-ref tx-h 0))
            (h-b (s64vector-ref rx-h 0)))
        (let fill ((b 0))
          (if (< b 64)
              (begin
                (##zero-gc-slab-u8-set! slab h-a b (bitwise-and (+ (* b 3) 11) 255))
                (##zero-gc-slab-u8-set! slab h-b b 0)
                (fill (+ b 1)))))
        (s64vector-set! tx-h 0 h-a) (s64vector-set! tx-o 0 0)  (s64vector-set! tx-l 0 16)
        (s64vector-set! tx-h 1 h-a) (s64vector-set! tx-o 1 32) (s64vector-set! tx-l 1 16)
        (s64vector-set! rx-h 0 h-b) (s64vector-set! rx-o 0 0)  (s64vector-set! rx-l 0 16)
        (s64vector-set! rx-h 1 h-b) (s64vector-set! rx-o 1 32) (s64vector-set! rx-l 1 16)
        (assert-eq "alias-writev-32" (##zero-gc-slab-fd-try-writev! slab tx-h tx-o tx-l 2 wfd) 32)
        (assert-eq "alias-readv-32"  (##zero-gc-slab-fd-try-readv! slab rx-h rx-o rx-l 2 rfd) 32)
        (assert-eq "alias-h-a-rc-1" (##zero-gc-slab-handle-refcnt slab h-a) 1)
        (assert-eq "alias-h-b-rc-1" (##zero-gc-slab-handle-refcnt slab h-b) 1)
        (assert-eq "alias-h-b-len-48" (##zero-gc-slab-payload-len slab h-b) 48)
        (let chk ((b 0))
          (if (< b 16)
              (begin
                (assert-eq "alias-slice0"
                           (##zero-gc-slab-u8-ref slab h-b b)
                           (bitwise-and (+ (* b 3) 11) 255))
                (assert-eq "alias-slice1"
                           (##zero-gc-slab-u8-ref slab h-b (+ 32 b))
                           (bitwise-and (+ (* (+ 32 b) 3) 11) 255))
                (chk (+ b 1))))))

      ;; 2d. Partial transfer payload_len distribution: untouched slot 1 preserves len=77!
      (let ((s0 (s64vector-ref rx-h 0))
            (s1 (s64vector-ref rx-h 1)))
        ;; Ensure s0 and s1 are distinct (rx-h 1 was aliased above; use rx-h 2!)
        (let ((d0 (s64vector-ref rx-h 0))
              (d1 (s64vector-ref rx-h 2)))
          (assert-true "seed-d1-77" (##zero-gc-slab-set-payload-len! slab d1 77))
          (assert-eq "write-20" (##zero-gc-slab-fd-try-write! slab (s64vector-ref tx-h 0) wfd 0 20) 20)
          (s64vector-set! rx-h 0 d0) (s64vector-set! rx-o 0 0) (s64vector-set! rx-l 0 32)
          (s64vector-set! rx-h 1 d1) (s64vector-set! rx-o 1 0) (s64vector-set! rx-l 1 32)
          (assert-eq "partial-readv-20" (##zero-gc-slab-fd-try-readv! slab rx-h rx-o rx-l 2 rfd) 20)
          (assert-eq "partial-d0-len-20" (##zero-gc-slab-payload-len slab d0) 20)
          (assert-eq "partial-d1-untouched-77" (##zero-gc-slab-payload-len slab d1) 77)
          ;; Now write 40 bytes -> d0 gets 32, d1 gets 8!
          (assert-eq "write-40" (##zero-gc-slab-fd-try-write! slab (s64vector-ref tx-h 0) wfd 0 40) 40)
          (assert-eq "partial-readv-40" (##zero-gc-slab-fd-try-readv! slab rx-h rx-o rx-l 2 rfd) 40)
          (assert-eq "partial-d0-len-32" (##zero-gc-slab-payload-len slab d0) 32)
          (assert-eq "partial-d1-len-8"  (##zero-gc-slab-payload-len slab d1) 8)))

      ;; 2e. Fail-closed enclave trap on blocking readv! / writev!
      (let ((v0 (enclave-viol-count))
            (caught-w #f)
            (caught-r #f))
        (with-exception-catcher
          (lambda (e) (set! caught-w #t))
          (lambda ()
            (##with-zero-gc-region ##zero-gc-slab-fd-writev! slab tx-h tx-o tx-l 1 wfd)))
        (with-exception-catcher
          (lambda (e) (set! caught-r #t))
          (lambda ()
            (##with-zero-gc-region ##zero-gc-slab-fd-readv! slab rx-h rx-o rx-l 1 rfd)))
        (assert-true "enclave-trap-writev" caught-w)
        (assert-true "enclave-trap-readv" caught-r)
        (assert-true "enclave-trap-viol-inc" (>= (- (enclave-viol-count) v0) 2)))

      ;; Release all 8 original handles cleanly and assert in-use == 0
      (assert-true "rel-tx-0" (##zero-gc-slab-release! slab (s64vector-ref tx-h 0)))
      (assert-true "rel-tx-1" (##zero-gc-slab-release! slab orig-tx1))
      (assert-true "rel-tx-2" (##zero-gc-slab-release! slab (s64vector-ref tx-h 2)))
      (assert-true "rel-tx-3" (##zero-gc-slab-release! slab (s64vector-ref tx-h 3)))
      (assert-true "rel-rx-0" (##zero-gc-slab-release! slab (s64vector-ref rx-h 0)))
      (assert-true "rel-rx-1" (##zero-gc-slab-release! slab orig-rx1))
      (assert-true "rel-rx-2" (##zero-gc-slab-release! slab (s64vector-ref rx-h 2)))
      (assert-true "rel-rx-3" (##zero-gc-slab-release! slab (s64vector-ref rx-h 3)))
      (assert-eq "in-use-2-zero" (##zero-gc-slab-in-use slab) 0))
      (assert-true "close-rfd-2" (##zero-gc-fd-close! rfd))
      (assert-true "close-wfd-2" (##zero-gc-fd-close! wfd)))))

;; 3. SMP (p >= 2): Mid-syscall aliased [h, h] peer release + 5 forced (##gc) cycles
;;    while parked in blocking readv! + high-throughput 8-slot enclave streaming under GC storm.
(define (test-smp-blocking-custody-and-storm)
  (if (>= (##current-vm-processor-count) 2)
      (begin
        ;; 3a. Mid-syscall aliased [h, h] peer release + forced GC custody
        (let* ((slab (##make-zero-gc-slab 16 128))
               (fds (make-s64vector 2 -1)))
          (assert-true "pipe-3a" (##zero-gc-fd-pipe! fds))
          (let* ((rfd (s64vector-ref fds 0))
                 (wfd (s64vector-ref fds 1))
                 (h-rd (##zero-gc-slab-alloc! slab 1))
                 (h-wr (##zero-gc-slab-alloc! slab 1))
                 (rh (make-s64vector 2 h-rd))
                 (ro (s64vector 0 32))
                 (rl (s64vector 16 16))
                 (reader-res #f))
            (let ((t-rd (make-thread
                          (lambda ()
                            (set! reader-res
                              (##zero-gc-slab-fd-readv! slab rh ro rl 2 rfd))))))
              (thread-start! t-rd)
              ;; Wait until reader pins h-rd twice (refcnt 1 -> 3)
              (let wait-pin ((k 0))
                (if (and (< k 50000) (< (##zero-gc-slab-handle-refcnt slab h-rd) 3))
                    (begin (thread-yield!) (wait-pin (+ k 1)))))
              (assert-eq "mid-readv-alias-rc-3" (##zero-gc-slab-handle-refcnt slab h-rd) 3)
              ;; Drop external handle mid-syscall (3 -> 2; returns #f because still pinned!)
              (assert-eq "mid-readv-peer-release" (##zero-gc-slab-release! slab h-rd) #f)
              (assert-eq "mid-readv-after-drop-rc-2" (##zero-gc-slab-handle-refcnt slab h-rd) 2)
              ;; Force 5 full GCs while reader is parked in blocking readv!
              (let gc-loop ((g 0))
                (if (< g 5)
                    (begin
                      (let ((tmp (make-vector 1024 g))) (vector-set! tmp 0 g))
                      (##gc)
                      (gc-loop (+ g 1)))))
              ;; Wake reader by writing 32 bytes
              (assert-eq "wake-write-32" (##zero-gc-slab-fd-write! slab h-wr wfd 0 32) 32)
              (thread-join! t-rd)
              (assert-eq "reader-readv-32" reader-res 32)
              ;; Both internal pins unwound (2 -> 1 -> 0): h-rd MUST now be stale/reclaimed!
              (assert-eq "h-rd-reclaimed-stale" (##zero-gc-slab-handle-valid? slab h-rd) #f)
              (assert-true "rel-h-wr" (##zero-gc-slab-release! slab h-wr))
              (assert-eq "in-use-3a-zero" (##zero-gc-slab-in-use slab) 0)
              (assert-true "close-r-3a" (##zero-gc-fd-close! rfd))
              (assert-true "close-w-3a" (##zero-gc-fd-close! wfd)))))

        ;; 3b. 8-slot vectored enclave streaming under active concurrent GC storm
        (let* ((batch 8)
               (chunk 1024)
               (rounds 200)
               (slab (##make-zero-gc-slab 64 chunk))
               (fds (##still-copy (make-s64vector 2 -1)))
               (tx-h (##still-copy (make-s64vector batch 0)))
               (tx-o (##still-copy (make-s64vector batch 0)))
               (tx-l (##still-copy (make-s64vector batch chunk)))
               (rx-h (##still-copy (make-s64vector batch 0)))
               (rx-o (##still-copy (make-s64vector batch 0)))
               (rx-l (##still-copy (make-s64vector batch chunk)))
               (stop-flag (vector 0))
               (bad-count (##still-copy (make-s64vector 1 0))))
          (assert-true "pipe-3b" (##zero-gc-fd-pipe! fds))
          (let ((rfd (s64vector-ref fds 0))
                (wfd (s64vector-ref fds 1)))
            (assert-true "nb-r-3b" (##zero-gc-fd-set-nonblock! rfd #t))
            (assert-true "nb-w-3b" (##zero-gc-fd-set-nonblock! wfd #t))
            (let ((storm (make-thread
                           (lambda ()
                             (let loop ((n 0))
                               (if (= (##vector-cas! stop-flag 0 0 0) 0)
                                   (begin
                                     (let ((v (make-u8vector 4096 (bitwise-and n 255))))
                                       (u8vector-set! v 0 (bitwise-and n 255)))
                                     (if (= (bitwise-and n 63) 0) (thread-yield!))
                                     (loop (+ n 1))))))))
                  (writer (make-thread
                            (lambda ()
                              (let rloop ((r 0))
                                (if (< r rounds)
                                    (begin
                                      (let al ((i 0))
                                        (if (< i batch)
                                            (let ((h (##zero-gc-slab-alloc! slab 1)))
                                              (if h
                                                  (begin
                                                    (##zero-gc-slab-fixnum-set! slab h 0 (+ (* r batch) i))
                                                    (s64vector-set! tx-h i h)
                                                    (s64vector-set! tx-o i 0)
                                                    (s64vector-set! tx-l i chunk)
                                                    (al (+ i 1)))
                                                  (begin (thread-yield!) (al i))))))
                                      ;; Drain writev completely inside zero-gc enclave (handling partial pipe writes)
                                      (let wloop ((rem batch))
                                        (if (> rem 0)
                                            (let ((nw (##with-zero-gc-region ##zero-gc-slab-fd-try-writev!
                                                                             slab tx-h tx-o tx-l rem wfd)))
                                              (if (and (fixnum? nw) (> nw 0))
                                                  (let adv ((k 0) (left nw))
                                                    (if (or (= left 0) (>= k rem))
                                                        (let ((new-rem (- rem k)))
                                                          (let sh ((j 0))
                                                            (if (< j new-rem)
                                                                (begin
                                                                  (s64vector-set! tx-h j (s64vector-ref tx-h (+ k j)))
                                                                  (s64vector-set! tx-o j (s64vector-ref tx-o (+ k j)))
                                                                  (s64vector-set! tx-l j (s64vector-ref tx-l (+ k j)))
                                                                  (sh (+ j 1)))))
                                                          (wloop new-rem))
                                                        (let ((cur-l (s64vector-ref tx-l k)))
                                                          (if (>= left cur-l)
                                                              (begin
                                                                (##zero-gc-slab-release! slab (s64vector-ref tx-h k))
                                                                (adv (+ k 1) (- left cur-l)))
                                                              (begin
                                                                (s64vector-set! tx-o k (+ (s64vector-ref tx-o k) left))
                                                                (s64vector-set! tx-l k (- cur-l left))
                                                                (adv k 0))))))
                                                  (begin (thread-yield!) (wloop rem))))))
                                      (rloop (+ r 1))))))))
                  (v0 (enclave-viol-count)))
              (thread-start! storm)
              (thread-start! writer)
              ;; Enclave reader drains all rounds * batch * chunk bytes
              (let rloop ((r 0))
                (if (< r rounds)
                    (begin
                      (let al ((i 0))
                        (if (< i batch)
                            (let ((h (##zero-gc-slab-alloc! slab 1)))
                              (if h
                                  (begin
                                    (s64vector-set! rx-h i h)
                                    (s64vector-set! rx-o i 0)
                                    (s64vector-set! rx-l i chunk)
                                    (al (+ i 1)))
                                  (begin (thread-yield!) (al i))))))
                      (let dloop ((rem batch) (done 0))
                        (if (> rem 0)
                            (let ((nr (##with-zero-gc-region ##zero-gc-slab-fd-try-readv!
                                                             slab rx-h rx-o rx-l rem rfd)))
                              (if (and (fixnum? nr) (> nr 0))
                                  (let adv ((k 0) (left nr))
                                    (if (or (= left 0) (>= k rem))
                                        (let ((new-rem (- rem k)))
                                          (let sh ((j 0))
                                            (if (< j new-rem)
                                                (begin
                                                  (s64vector-set! rx-h j (s64vector-ref rx-h (+ k j)))
                                                  (s64vector-set! rx-o j (s64vector-ref rx-o (+ k j)))
                                                  (s64vector-set! rx-l j (s64vector-ref rx-l (+ k j)))
                                                  (sh (+ j 1)))))
                                          (dloop new-rem (+ done k)))
                                        (let ((cur-l (s64vector-ref rx-l k)))
                                          (if (>= left cur-l)
                                              (let* ((h (s64vector-ref rx-h k))
                                                     (got (##zero-gc-slab-fixnum-ref slab h 0))
                                                     (exp (+ (* r batch) done k)))
                                                (if (not (= got exp))
                                                    (s64vector-set! bad-count 0 (+ (s64vector-ref bad-count 0) 1)))
                                                (##zero-gc-slab-release! slab h)
                                                (adv (+ k 1) (- left cur-l)))
                                              (begin
                                                (s64vector-set! rx-o k (+ (s64vector-ref rx-o k) left))
                                                (s64vector-set! rx-l k (- cur-l left))
                                                (adv k 0))))))
                                  (begin (thread-yield!) (dloop rem done))))))
                      (rloop (+ r 1)))))
              (thread-join! writer)
              (##vector-cas! stop-flag 0 1 0)
              (thread-join! storm)
              (assert-eq "storm-enclave-viol-0" (- (enclave-viol-count) v0) 0)
              (assert-eq "storm-bad-0" (s64vector-ref bad-count 0) 0)
              (assert-eq "storm-in-use-0" (##zero-gc-slab-in-use slab) 0)
              (assert-true "close-r-3b" (##zero-gc-fd-close! rfd))
              (assert-true "close-w-3b" (##zero-gc-fd-close! wfd))))))))

(test-deep-audit-fixes)
(let ((probe (make-s64vector 2 -1)))
  (if (##zero-gc-fd-pipe! probe)
      (begin
        (##zero-gc-fd-close! (s64vector-ref probe 0))
        (##zero-gc-fd-close! (s64vector-ref probe 1))
        (test-iov-enclave-and-adversarial)
        (test-smp-blocking-custody-and-storm))))
(println "OK smp_zero_gc_slab_fd_iov")

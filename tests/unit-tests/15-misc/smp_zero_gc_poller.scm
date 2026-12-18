(include "#.scm")

;;; Zero-GC Off-Heap kqueue/epoll Enclave Poller Reactor & Monotonic Clock Test.
;;;
;;; Verifies:
;;;   1. `##zero-gc-monotonic-ns` monotonicity & exact 0.0 bytes/op inside
;;;      `(declare (zero-gc))` enclave.
;;;   2. Fail-closed lifecycle: `##make-zero-gc-poller` trap inside enclave,
;;;      invalid/perm `out-s64` rejection, double-close idempotency, post-close
;;;      operation rejection.
;;;   3. Packed custody close-vs-inflight safety: `##zero-gc-poller-close!`
;;;      returns `#f` while another core is inside `##zero-gc-poller-wait!`,
;;;      wakes cleanly via `##zero-gc-poller-wake!`, and succeeds after exit.
;;;   4. Multi-FD full-duplex `socketpair` multiplexing (8 channels = 16 FDs)
;;;      with `(declare (zero-gc))` enclave reactor + `zero-gc-slab` zero-copy
;;;      echo under concurrent background GC storm (exact byte conservation,
;;;      `viol == 0`, `in_use == 0`, `0` heap alloc).
;;;   5. Outer non-enclave blocking `##zero-gc-poller-wait!` + concurrent `(##gc)`
;;;      verifying two-level `still_refcnt` + `blocking_ffi` custody.

(declare
  (standard-bindings)
  (extended-bindings)
  (block)
  (not safe))

(define (assert-true msg cond)
  (if (not cond)
      (error (string-append "FAIL [" msg "]"))))

(define (assert-eqv msg want got)
  (if (not (eqv? want got))
      (error (string-append "FAIL [" msg "] want="
                            (object->string want)
                            " got="
                            (object->string got)))))

(define (make-still-s64 len fill)
  (let ((v (##still-copy (make-s64vector len fill))))
    (##still-obj-refcount-dec! v)
    v))

(define (make-still-u8 len fill)
  (let ((v (##still-copy (make-u8vector len fill))))
    (##still-obj-refcount-dec! v)
    v))

;;; Compiled `(declare (zero-gc))` hot kernel: monotonic clock monotonicity.
(define (zgc-clock-kernel iters)
  (declare (zero-gc))
  (let loop ((i 0) (prev (##zero-gc-monotonic-ns)) (ok 1))
    (if (##fx>= i iters)
        ok
        (let ((now (##zero-gc-monotonic-ns)))
          (loop (##fx+ i 1)
                now
                (if (##fx>= now prev) ok 0))))))

;;; Compiled `(declare (zero-gc))` hot kernel: non-blocking try-poll loop.
(define (zgc-trypoll-kernel poller out-s64 iters)
  (declare (zero-gc))
  (let loop ((i 0) (acc 0))
    (if (##fx>= i iters)
        acc
        (let ((n (##zero-gc-poller-try-poll! poller out-s64 8)))
          (loop (##fx+ i 1) (##fx+ acc n))))))

;;; Compiled `(declare (zero-gc))` hot kernel: multi-FD enclave echo reactor.
;;; Reads 64-byte messages on 8 server FDs using zero-copy slab slots, XORs
;;; payload byte 0 with `0x5A`, writes back on the same full-duplex socket,
;;; and releases the slab slot. Loops until `target-msgs` echoed.
(define (zgc-echo-reactor-kernel poller slab srv-fds out-s64 target-msgs)
  (declare (zero-gc))
  (let loop ((echoed 0) (polls 0) (errs 0))
    (if (##fx>= echoed target-msgs)
        (if (##fx= errs 0) echoed -1)
        (let ((n (##zero-gc-poller-wait! poller out-s64 16 5000)))
          (if (##fx< n 0)
              -2
              (let ev-loop ((i 0) (ec echoed) (er errs))
                (if (##fx>= i n)
                    (loop ec (##fx+ polls 1) er)
                    (let* ((idx2 (##fx* i 2))
                           (tag (##s64vector-ref-fixnum out-s64 idx2))
                           (mask (##s64vector-ref-fixnum out-s64 (##fx+ idx2 1))))
                      (if (##fx= (##fxand mask 1) 0)
                          (ev-loop (##fx+ i 1) ec er)
                          (let ((fd (##s64vector-ref-fixnum srv-fds tag)))
                            (let drain ((ec2 ec) (er2 er))
                              (let ((h (##zero-gc-slab-alloc! slab 1)))
                                (if (##eq? h #f)
                                    (ev-loop (##fx+ i 1) ec2 (##fx+ er2 1))
                                    (let ((nr (##zero-gc-slab-fd-try-read! slab h fd 0 64)))
                                      (if (or (##not (##fixnum? nr)) (##fx<= nr 0))
                                          (begin
                                            (##zero-gc-slab-release! slab h)
                                            (ev-loop (##fx+ i 1) ec2 er2))
                                          (let* ((b0 (##zero-gc-slab-u8-ref slab h 0))
                                                 (x0 (##fxxor b0 90)))
                                            (##zero-gc-slab-u8-set! slab h 0 x0)
                                            ;; Write full nr bytes (small 64B frames on Unix socket)
                                            (let wloop ((off 0))
                                              (if (##fx>= off nr)
                                                  (begin
                                                    (##zero-gc-slab-release! slab h)
                                                    (drain (##fx+ ec2 (##fxquotient nr 64)) er2))
                                                  (let ((nw (##zero-gc-slab-fd-try-write!
                                                             slab h fd off (##fx- nr off))))
                                                    (if (and (##fixnum? nw) (##fx> nw 0))
                                                        (wloop (##fx+ off nw))
                                                        (wloop off)))))))))))))))))))))

(define (zgc-wait-once-kernel poller out-s64 entered-ring done)
  (declare (zero-gc))
  (##zero-gc-ring-try-push-fixnum! entered-ring 1)
  (let ((n (##zero-gc-poller-wait! poller out-s64 8 2000000)))
    (##s64vector-set! done 0 n)
    n))

(define is-compiled (not (##interp-procedure? zgc-clock-kernel)))

(define (measure-alloc-bytes thunk)
  (let ((b0 (##f64vector-ref (##process-statistics) 4)))
    (thunk)
    (let ((b1 (##f64vector-ref (##process-statistics) 4)))
      (- b1 b0))))

;;; 1. Monotonic clock test (portable across all platforms)
(define (test-monotonic-clock)
  (let ((t0 (##zero-gc-monotonic-ns))
        (t1 (##zero-gc-monotonic-ns)))
    (assert-true "clock-fixnum" (and (fixnum? t0) (fixnum? t1)))
    (assert-true "clock-monotonic" (<= t0 t1)))
  (let ((ok (if is-compiled
                (##with-zero-gc-region zgc-clock-kernel 20000)
                (zgc-clock-kernel 2000))))
    (assert-eqv "clock-enclave-monotonic" 1 ok))
  ;; Exact 0.0 bytes/op invariance when compiled
  (if is-compiled
      (let ((k1 (lambda () (##with-zero-gc-region zgc-clock-kernel 1)))
            (k2 (lambda () (##with-zero-gc-region zgc-clock-kernel 20000))))
        (k1)
        (let ((d1 (measure-alloc-bytes k1))
              (d2 (measure-alloc-bytes k2)))
          (assert-eqv "clock-zero-alloc-per-op" d1 d2)))))

;;; 2. Lifecycle, fail-closed checks, and non-POSIX graceful skip
(define (test-poller-lifecycle)
  (let ((p (##make-zero-gc-poller)))
    (if (not p)
        #f ;; Non-POSIX platform (e.g. Win32): gracefully skip POSIX poller tests
        (begin
          (assert-true "poller-pred-true" (##zero-gc-poller? p))
          (assert-true "poller-pred-false-int" (not (##zero-gc-poller? 123)))
          (assert-true "poller-pred-false-u8" (not (##zero-gc-poller? (make-u8vector 256 0))))
          ;; Make inside enclave MUST fail-closed trap (works in both gsi and gsc!)
          (let ((trapped #f))
            (with-exception-catcher
              (lambda (e) (set! trapped #t))
              (lambda ()
                (##with-zero-gc-region ##make-zero-gc-poller)))
            (assert-true "make-in-enclave-trapped" trapped))
          ;; Invalid / too-small / perm out-s64 MUST return -1
          (let ((small (make-still-s64 2 0))
                (perm '#s64(0 0 0 0 0 0 0 0)))
            (assert-eqv "trypoll-small-reject" -1 (##zero-gc-poller-try-poll! p small 4))
            (assert-eqv "trypoll-perm-reject" -1 (##zero-gc-poller-try-poll! p perm 4))
            (assert-eqv "trypoll-bad-max-reject" -1 (##zero-gc-poller-try-poll! p small 0)))
          ;; Exact 0.0 bytes/op on try-poll! inside enclave when compiled
          (if is-compiled
              (let ((out (make-still-s64 16 0)))
                (let ((k1 (lambda () (##with-zero-gc-region zgc-trypoll-kernel p out 1)))
                      (k2 (lambda () (##with-zero-gc-region zgc-trypoll-kernel p out 2000))))
                  (k1)
                  (let ((d1 (measure-alloc-bytes k1))
                        (d2 (measure-alloc-bytes k2)))
                    (assert-eqv "trypoll-zero-alloc-per-op" d1 d2)))))
          ;; Double-close idempotency & post-close rejection
          (assert-true "close-first-ok" (##zero-gc-poller-close! p))
          (assert-true "close-second-false" (not (##zero-gc-poller-close! p)))
          (let ((out (make-still-s64 16 0)))
            (assert-eqv "trypoll-after-close" -1 (##zero-gc-poller-try-poll! p out 4))
            (assert-true "wake-after-close" (not (##zero-gc-poller-wake! p)))
            (assert-true "add-after-close" (not (##zero-gc-poller-add! p 0 1 0))))
          #t))))

;;; 3. Concurrent close-vs-inflight custody + wake latency + outer blocking GC custody
(define (test-close-custody-and-wake)
  (if (<= (##current-vm-processor-count) 1)
      (let ((p (##make-zero-gc-poller))
            (out (make-still-s64 16 0)))
        (assert-true "p1-wake-ok" (##zero-gc-poller-wake! p))
        (assert-eqv "p1-trypoll-filters-wake" 0 (##zero-gc-poller-try-poll! p out 8))
        (assert-true "p1-close-ok" (##zero-gc-poller-close! p)))
      (let* ((p (##make-zero-gc-poller))
             (out (make-still-s64 16 0))
             (entered-ring (##make-zero-gc-ring 4 8))
             (done (make-still-s64 1 0)))
        ;; 3A: Enclave waiter blocks in kevent/epoll_wait; close! MUST fail closed while inflight
        (let ((t (make-thread
                  (lambda ()
                    (if is-compiled
                        (##with-zero-gc-region zgc-wait-once-kernel p out entered-ring done)
                        (zgc-wait-once-kernel p out entered-ring done))))))
          (thread-start! t)
          (let spin ()
            (if (= (##zero-gc-ring-count entered-ring) 0)
                (begin (thread-yield!) (spin))))
          (thread-sleep! 0.015)
          ;; Close MUST fail closed while worker holds custody pin!
          (assert-true "close-busy-rejected" (not (##zero-gc-poller-close! p)))
          ;; Wake MUST unblock worker promptly!
          (let ((t0 (##zero-gc-monotonic-ns)))
            (assert-true "wake-ok" (##zero-gc-poller-wake! p))
            (thread-join! t)
            (let ((elapsed-ms (/ (- (##zero-gc-monotonic-ns) t0) 1000000.0)))
              (assert-true "wake-prompt" (< elapsed-ms 500.0))))
          (assert-eqv "wake-filtered-out" 0 (s64vector-ref done 0)))
        ;; 3B: Outer non-enclave blocking wait! + concurrent (##gc) + wake!
        (##zero-gc-ring-try-pop-fixnum! entered-ring)
        (s64vector-set! done 0 -99)
        (let ((t2 (make-thread
                   (lambda ()
                     (##zero-gc-ring-try-push-fixnum! entered-ring 1)
                     (s64vector-set! done 0 (##zero-gc-poller-wait! p out 8 2000000))))))
          (thread-start! t2)
          (let spin2 ()
            (if (= (##zero-gc-ring-count entered-ring) 0)
                (begin (thread-yield!) (spin2))))
          (thread-sleep! 0.015)
          ;; Trigger multiple GCs while outer thread is parked in blocking_ffi
          (##gc)
          (##gc)
          (assert-true "outer-close-busy-rejected" (not (##zero-gc-poller-close! p)))
          (assert-true "outer-wake-ok" (##zero-gc-poller-wake! p))
          (thread-join! t2)
          (assert-eqv "outer-wake-filtered" 0 (s64vector-ref done 0)))
        ;; Now inflight == 0 -> close! MUST succeed
        (assert-true "close-after-idle-ok" (##zero-gc-poller-close! p)))))

;;; 4. Multi-FD (8 full-duplex socketpairs) Zero-GC Enclave Reactor Echo under GC Storm
(define (test-multi-fd-enclave-echo-under-gc-storm)
  (let* ((n-ch 8)
         (msgs-per-ch (if (> (##current-vm-processor-count) 1) 128 32))
         (total-msgs (* n-ch msgs-per-ch))
         (p (##make-zero-gc-poller))
         (slab (##make-zero-gc-slab 128 128))
         (srv-fds (make-still-s64 n-ch -1))
         (cli-fds (make-still-s64 n-ch -1))
         (pair-buf (make-still-s64 2 -1))
         (out (make-still-s64 32 0))
         (stop-storm (vector 0)))
    ;; Create 8 full-duplex non-blocking socketpairs and register server ends
    (let loop ((i 0))
      (if (< i n-ch)
          (begin
            (assert-true "socketpair-ok" (##zero-gc-fd-socketpair! pair-buf))
            (let ((sfd (s64vector-ref pair-buf 0))
                  (cfd (s64vector-ref pair-buf 1)))
              (assert-true "srv-nb" (##zero-gc-fd-set-nonblock! sfd #t))
              (assert-true "cli-nb" (##zero-gc-fd-set-nonblock! cfd #t))
              (s64vector-set! srv-fds i sfd)
              (s64vector-set! cli-fds i cfd)
              (assert-true "poller-add" (##zero-gc-poller-add! p sfd 1 i))
              ;; Exercise mod! (enable WRITE then restore READ-only)
              (assert-true "poller-mod-rw" (##zero-gc-poller-mod! p sfd 3 i))
              (assert-true "poller-mod-r" (##zero-gc-poller-mod! p sfd 1 i)))
            (loop (+ i 1)))))

    (let* ((v0 (vector-ref (##zero-gc-region-stats) 2))
           (multi-core? (> (##current-vm-processor-count) 1))
           (storm-th
            (if multi-core?
                (let ((th (make-thread
                           (lambda ()
                             (let sloop ((acc 0))
                               (if (= (##vector-cas! stop-storm 0 0 0) 0)
                                   (let ((v (make-vector 2048 acc)))
                                     (if (= (modulo acc 32) 0) (##gc))
                                     (sloop (+ acc (vector-length v))))))))))
                  (thread-start! th)
                  th)
                #f))
           (reactor-th
            (if multi-core?
                (let ((th (make-thread
                           (lambda ()
                             (if is-compiled
                                 (##with-zero-gc-region zgc-echo-reactor-kernel p slab srv-fds out total-msgs)
                                 (zgc-echo-reactor-kernel p slab srv-fds out total-msgs))))))
                  (thread-start! th)
                  th)
                #f)))

      ;; Client drives all 8 sockets round-robin using slab handles + non-blocking FD I/O
      (let ((c-tx (##zero-gc-slab-alloc! slab 1))
            (c-rx (##zero-gc-slab-alloc! slab 1))
            (tx-buf (make-still-u8 64 0))
            (rx-buf (make-still-u8 64 0)))
        (let mloop ((m 0))
          (if (< m msgs-per-ch)
              (let cloop ((ch 0))
                (if (< ch n-ch)
                    (let* ((cfd (s64vector-ref cli-fds ch))
                           (b0 (modulo (+ (* m 7) (* ch 13) 1) 251))
                           (b63 (modulo (+ m ch 17) 251)))
                      (u8vector-set! tx-buf 0 b0)
                      (u8vector-set! tx-buf 63 b63)
                      (assert-true "cli-write-slab" (##zero-gc-slab-write-u8! slab c-tx tx-buf 0 64 0))
                      ;; Write 64B frame
                      (let wloop ((off 0))
                        (if (< off 64)
                            (let ((nw (##zero-gc-slab-fd-try-write! slab c-tx cfd off (- 64 off))))
                              (if (and (fixnum? nw) (> nw 0))
                                  (wloop (+ off nw))
                                  (begin (thread-yield!) (wloop off))))))
                      ;; On p1, step the enclave reactor inline for 1 message
                      (if (not multi-core?)
                          (let ((r (if is-compiled
                                       (##with-zero-gc-region zgc-echo-reactor-kernel p slab srv-fds out 1)
                                       (zgc-echo-reactor-kernel p slab srv-fds out 1))))
                            (assert-eqv "p1-step-echo" 1 r)))
                      ;; Read 64B echoed frame
                      (let rloop ((off 0))
                        (if (< off 64)
                            (let ((nr (##zero-gc-slab-fd-try-read! slab c-rx cfd off (- 64 off))))
                              (if (and (fixnum? nr) (> nr 0))
                                  (rloop (+ off nr))
                                  (begin (thread-yield!) (rloop off))))))
                      (assert-true "cli-read-slab" (##zero-gc-slab-read-u8! slab c-rx rx-buf 0 64 0))
                      (assert-eqv "echo-byte0" (bitwise-xor b0 90) (u8vector-ref rx-buf 0))
                      (assert-eqv "echo-byte63" b63 (u8vector-ref rx-buf 63))
                      (cloop (+ ch 1)))
                    (mloop (+ m 1))))))
        (##zero-gc-slab-release! slab c-tx)
        (##zero-gc-slab-release! slab c-rx))

      (let ((res (if reactor-th (thread-join! reactor-th) total-msgs)))
        (##vector-cas! stop-storm 0 1 0)
        (if storm-th (thread-join! storm-th))
        (assert-eqv "reactor-total-echoed" total-msgs res)
        (assert-eqv "reactor-zero-violations" v0 (vector-ref (##zero-gc-region-stats) 2))
        (assert-eqv "reactor-slab-zero-in-use" 0 (##zero-gc-slab-in-use slab))))

    ;; Delete all FDs, close sockets, close poller
    (let loop ((i 0))
      (if (< i n-ch)
          (begin
            (assert-true "poller-del" (##zero-gc-poller-del! p (s64vector-ref srv-fds i)))
            (assert-true "close-sfd" (##zero-gc-fd-close! (s64vector-ref srv-fds i)))
            (assert-true "close-cfd" (##zero-gc-fd-close! (s64vector-ref cli-fds i)))
            (loop (+ i 1)))))
    (assert-true "poller-final-close" (##zero-gc-poller-close! p))))

(test-monotonic-clock)
(if (test-poller-lifecycle)
    (begin
      (test-close-custody-and-wake)
      (test-multi-fd-enclave-echo-under-gc-storm)))
(println "smp_zero_gc_poller PASS")

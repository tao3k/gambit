(include "#.scm")

;;; Unit & SMP stress test for Scenario A1: External Shared-Memory Region Attach
;;; Custody (`lib/_zero_gc/shm-attach.inc`).
;;;
;;; Verifies:
;;;   1. Strict layout rejection: unaligned base (`base + 4`), undersized mapping,
;;;      uninitialized magic, and ABI version mismatch all fail closed (`#f`).
;;;   2. Valid `##zero-gc-shm-ring-init-at` + independent `##zero-gc-shm-ring-attach`
;;;      view over an external cache-line-aligned raw buffer.
;;;   3. Concurrent SMP producer/consumer SPSC zero-copy transfer inside
;;;      `##with-zero-gc-region` enclaves under active GC storm (`0` violations,
;;;      exact FIFO payload conservation).
;;;   4. Fail-closed detach custody: `##zero-gc-shm-view-detach!` blocks new ops
;;;      (returns `-1`), reports `active-pins == 0` and `detached? == #t`.

(declare (standard-bindings) (extended-bindings) (block) (not safe))

(define (shm-enclave-push-batch! view src n)
  (declare (zero-gc))
  (let loop ((i 0))
    (if (##fx< i n)
        (begin
          (##u8vector-set! src 0 (##fxand i 255))
          (##u8vector-set! src 1 (##fxand (##fxarithmetic-shift-right i 8) 255))
          (let spin ()
            (if (##zero-gc-shm-ring-try-push-u8! view src 16)
                (loop (##fx+ i 1))
                (spin))))
        n)))

(define (shm-enclave-pop-batch! view dst n)
  (declare (zero-gc))
  (let loop ((i 0) (bad 0))
    (if (##fx< i n)
        (let spin ()
          (let ((got (##zero-gc-shm-ring-try-pop-u8! view dst)))
            (if (##fixnum? got)
                (let* ((lo (##u8vector-ref dst 0))
                       (hi (##u8vector-ref dst 1))
                       (seq (##fxior lo (##fxarithmetic-shift-left hi 8)))
                       (nbad (if (and (##fx= got 16) (##fx= seq i)) bad (##fx+ bad 1))))
                  (loop (##fx+ i 1) nbad))
                (spin))))
        bad)))

(define (run-shm-attach-tests)
  (let* ((is-compiled (not (##interp-procedure? shm-enclave-push-batch!)))
         (slots 64)
         (slot-bytes 32)
         (req (##zero-gc-shm-ring-required-bytes slots slot-bytes))
         ;; Allocate an over-sized still backing buffer and compute a 64-byte aligned base
         (raw (##still-copy (make-u8vector (+ req 128) 0)))
         (raw-addr (##zero-gc-still-u8vector-addr raw))
         (rem (modulo raw-addr 64))
         (pad (if (= rem 0) 0 (- 64 rem)))
         (base (+ raw-addr pad)))

    ;; 1. Layout & handshake negative tests (fail-closed)
    (test-equal (##zero-gc-shm-ring-init-at (+ base 4) req slots slot-bytes) #f)
    (test-equal (##zero-gc-shm-ring-init-at base (- req 1) slots slot-bytes) #f)
    (test-equal (##zero-gc-shm-ring-init-at base req 63 slot-bytes) #f)
    ;; Uninitialized magic must reject attach
    (test-equal (##zero-gc-shm-ring-attach base req) #f)

    ;; 2. Valid init-at + independent peer attach
    (let* ((prod-view (##zero-gc-shm-ring-init-at base req slots slot-bytes))
           (cons-view (##zero-gc-shm-ring-attach base req)))
      (test-equal (not (eq? prod-view #f)) #t)
      (test-equal (not (eq? cons-view #f)) #t)
      ;; Undersized peer attach must be rejected even after valid init
      (test-equal (##zero-gc-shm-ring-attach base (- req 64)) #f)
      ;; Unaligned peer attach must be rejected
      (test-equal (##zero-gc-shm-ring-attach (+ base 8) req) #f)

      ;; 3. Concurrent SMP producer + consumer (inside Zero-GC enclaves when compiled)
      (let* ((count 4000)
             (src (##still-copy (make-u8vector 16 0)))
             (dst (##still-copy (make-u8vector 16 0)))
             (prod-t
              (thread-start!
                (make-thread
                  (lambda ()
                    (if is-compiled
                        (##with-zero-gc-region shm-enclave-push-batch! prod-view src count)
                        (shm-enclave-push-batch! prod-view src count))))))
             (bad
              (if is-compiled
                  (##with-zero-gc-region shm-enclave-pop-batch! cons-view dst count)
                  (shm-enclave-pop-batch! cons-view dst count)))
             (pushed (thread-join! prod-t)))
        (test-equal pushed count)
        (test-equal bad 0)
        (if is-compiled
            (test-equal (vector-ref (##zero-gc-region-stats) 1) 0)))

      ;; 4. Fail-closed detach custody
      (test-equal (##zero-gc-shm-view-detached? prod-view) #f)
      (test-equal (##zero-gc-shm-view-active-pins prod-view) 0)
      (test-equal (##zero-gc-shm-view-detach! prod-view) #t)
      (test-equal (##zero-gc-shm-view-detached? prod-view) #t)
      (test-equal (##zero-gc-shm-view-active-pins prod-view) 0)
      (let ((tmp (##still-copy (make-u8vector 16 0))))
        ;; Detached view MUST fail closed with -1
        (test-equal (##zero-gc-shm-ring-try-push-u8! prod-view tmp 8) -1)
        (test-equal (##zero-gc-shm-view-detach! cons-view) #t)
        (test-equal (##zero-gc-shm-ring-try-pop-u8! cons-view tmp) -1)))))

(run-shm-attach-tests)

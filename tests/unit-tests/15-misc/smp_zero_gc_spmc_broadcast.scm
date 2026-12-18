(include "#.scm")

;;; Unit & concurrency tests for the lock-free zero-GC 1-to-N SPMC broadcast
;;; fan-out ring (`zero-gc-broadcast`) and multi-waiter WAKE_ALL off-heap futex.

(define running-compiled?
  (not (##interp-procedure? (lambda () #t))))

(define (run-maybe-enclave proc . args)
  (if running-compiled?
      (apply ##with-zero-gc-region proc args)
      (apply proc args)))

(define (assert-eq label expected actual)
  (if (not (equal? expected actual))
      (error (string-append "FAIL " label) expected actual)))

(define (make-still-s64 n v)
  (##still-copy (make-s64vector n v)))

(define (make-still-f64 n v)
  (##still-copy (make-f64vector n v)))

;; 1. Layout validation, cross-magic isolation, ___STILL & ___PERM enforcement.
(let ()
  (assert-eq "bad-slot-count-1" #f (##zero-gc-broadcast-byte-size 1 32))
  (assert-eq "bad-slot-count-3" #f (##zero-gc-broadcast-byte-size 3 32))
  (assert-eq "bad-slot-bytes-4" #f (##zero-gc-broadcast-byte-size 4 4))
  (assert-eq "valid-byte-size" #t (fixnum? (##zero-gc-broadcast-byte-size 8 32)))

  ;; Movable u8vector must be rejected by init!.
  (let* ((sz (##zero-gc-broadcast-byte-size 8 32))
         (mov (make-u8vector sz 0)))
    (assert-eq "reject-movable-init" #f (##zero-gc-broadcast-init! mov 8 32))
    (assert-eq "reject-movable-pred" #f (##zero-gc-broadcast? mov)))

  ;; Cross-magic isolation against SPSC and MPSC rings + large 65536-slot ring GC-on-alloc regression.
  (let ((large-bcast (##make-zero-gc-broadcast 65536 32)))
    (assert-eq "large-bcast-pred" #t (##zero-gc-broadcast? large-bcast))
    (assert-eq "large-bcast-cap" 65536 (##zero-gc-broadcast-capacity large-bcast)))
  (let ((spsc (##make-zero-gc-ring 8 32))
        (mpsc (##make-zero-gc-mpsc 8 32))
        (bcast (##make-zero-gc-broadcast 8 32)))
    (assert-eq "bcast-pred" #t (##zero-gc-broadcast? bcast))
    (assert-eq "bcast-not-spsc" -1 (##zero-gc-ring-capacity bcast))
    (assert-eq "bcast-not-mpsc" -1 (##zero-gc-mpsc-capacity bcast))
    (assert-eq "spsc-not-bcast" #f (##zero-gc-broadcast? spsc))
    (assert-eq "mpsc-not-bcast" #f (##zero-gc-broadcast? mpsc))
    (assert-eq "bcast-cap" 8 (##zero-gc-broadcast-capacity bcast))
    (assert-eq "bcast-slot-bytes" 32 (##zero-gc-broadcast-slot-bytes bcast))
    (assert-eq "bcast-init-wseq" 0 (##zero-gc-broadcast-write-seq bcast))

    ;; ___PERM cursor and ___PERM destination must be rejected in compiled code.
    (if running-compiled?
        (let ((perm-cur '#s64(0 0))
              (perm-dst '#s64(0 0 0 0))
              (good-cur (##make-zero-gc-broadcast-cursor))
              (src (make-still-s64 4 42)))
          (assert-eq "perm-attach-reject" #f (##zero-gc-broadcast-cursor-attach! bcast perm-cur))
          (assert-eq "pub-s64-0" 0 (##zero-gc-broadcast-publish-s64! bcast src 0 4))
          (assert-eq "perm-dst-reject" -1 (##zero-gc-broadcast-try-read-s64! bcast good-cur perm-dst 0 4))
          (assert-eq "perm-cur-reject" -1 (##zero-gc-broadcast-try-read-s64! bcast perm-cur src 0 4))))))

;; 2. Independent cursors, fixnum/f64/s64/u8/batch, short-u8 preservation, attach!.
(let ()
  (let ((bcast (##make-zero-gc-broadcast 8 32))
        (c1 (##make-zero-gc-broadcast-cursor))
        (c2 (##make-zero-gc-broadcast-cursor)))
    ;; Empty reads return empty sentinel.
    (assert-eq "fx-empty" 'empty (##zero-gc-broadcast-try-read-fixnum! bcast c1 'empty 'overrun))
    (assert-eq "fx-pub-0" 0 (##zero-gc-broadcast-publish-fixnum! bcast 111))
    (assert-eq "fx-pub-1" 1 (##zero-gc-broadcast-publish-fixnum! bcast -222))
    (assert-eq "wseq-2" 2 (##zero-gc-broadcast-write-seq bcast))

    ;; Both cursors independently read the exact same published messages.
    (assert-eq "c1-read-0" 111 (##zero-gc-broadcast-try-read-fixnum! bcast c1 'empty 'overrun))
    (assert-eq "c1-read-1" -222 (##zero-gc-broadcast-try-read-fixnum! bcast c1 'empty 'overrun))
    (assert-eq "c1-empty" 'empty (##zero-gc-broadcast-try-read-fixnum! bcast c1 'empty 'overrun))

    (assert-eq "c2-read-0" 111 (##zero-gc-broadcast-try-read-fixnum! bcast c2 'empty 'overrun))
    (assert-eq "c2-read-1" -222 (##zero-gc-broadcast-try-read-fixnum! bcast c2 'empty 'overrun))

    ;; Late subscriber attach! starts cleanly at live write-seq.
    (let ((c3 (##make-zero-gc-broadcast-cursor)))
      (assert-eq "c3-attach" 2 (##zero-gc-broadcast-cursor-attach! bcast c3))
      (assert-eq "c3-empty" 'empty (##zero-gc-broadcast-try-read-fixnum! bcast c3 'empty 'overrun))
      (assert-eq "fx-pub-2" 2 (##zero-gc-broadcast-publish-fixnum! bcast 333))
      (assert-eq "c3-read-2" 333 (##zero-gc-broadcast-try-read-fixnum! bcast c3 'empty 'overrun))))

  ;; u8 framed messages: 0-byte, variable length, short-dst preservation (-2).
  (let ((bcast (##make-zero-gc-broadcast 4 16))
        (c1 (##make-zero-gc-broadcast-cursor))
        (src (u8vector 10 20 30 40 50))
        (short-dst (make-u8vector 3 0))
        (dst (make-u8vector 16 0)))
    (assert-eq "u8-empty" -1 (##zero-gc-broadcast-try-read-u8! bcast c1 dst))
    (assert-eq "u8-pub-zero" 0 (##zero-gc-broadcast-publish-u8! bcast src 0))
    (assert-eq "u8-pub-5" 1 (##zero-gc-broadcast-publish-u8! bcast src 5))
    (assert-eq "u8-read-zero" 0 (##zero-gc-broadcast-try-read-u8! bcast c1 dst))
    ;; Short dst preserves cursor[0] == 1 so subsequent adequately-sized read succeeds.
    (assert-eq "u8-short-dst" -2 (##zero-gc-broadcast-try-read-u8! bcast c1 short-dst))
    (assert-eq "u8-cur-preserved" 1 (s64vector-ref c1 0))
    (assert-eq "u8-read-5" 5 (##zero-gc-broadcast-try-read-u8! bcast c1 dst))
    (assert-eq "u8-byte-0" 10 (u8vector-ref dst 0))
    (assert-eq "u8-byte-4" 50 (u8vector-ref dst 4)))

  ;; Batched f64 and s64 publish/read across wraparound.
  (let ((bcast (##make-zero-gc-broadcast 4 16))
        (c1 (##make-zero-gc-broadcast-cursor))
        (fsrc (make-still-f64 6 0.0))
        (fdst (make-still-f64 6 0.0))
        (ssrc (make-still-s64 6 0))
        (sdst (make-still-s64 6 0)))
    (let loop ((i 0))
      (if (< i 6)
          (begin
            (f64vector-set! fsrc i (+ 1.5 (* i 10.0)))
            (s64vector-set! ssrc i (+ 1000 (* i 7)))
            (loop (+ i 1)))))
    (assert-eq "f64-batch-pub" 3 (##zero-gc-broadcast-publish-f64-batch! bcast fsrc 0 3))
    (assert-eq "f64-batch-read" 3 (##zero-gc-broadcast-try-read-f64-batch! bcast c1 fdst 0 3))
    (assert-eq "f64-val-0" 1.5 (f64vector-ref fdst 0))
    (assert-eq "f64-val-5" 51.5 (f64vector-ref fdst 5))
    (assert-eq "s64-batch-pub" 3 (##zero-gc-broadcast-publish-s64-batch! bcast ssrc 0 3))
    (assert-eq "s64-batch-read" 3 (##zero-gc-broadcast-try-read-s64-batch! bcast c1 sdst 0 3))
    (assert-eq "s64-val-0" 1000 (s64vector-ref sdst 0))
    (assert-eq "s64-val-5" 1035 (s64vector-ref sdst 5))))

;; 3. Exact overrun & lag conservation test (4-slot ring overwritten 20 times).
(let ()
  (let ((bcast (##make-zero-gc-broadcast 4 16))
        (c1 (##make-zero-gc-broadcast-cursor)))
    (let loop ((i 0))
      (if (< i 20)
          (begin
            (##zero-gc-broadcast-publish-fixnum! bcast (+ 1000 i))
            (loop (+ i 1)))))
    ;; Cursor at 0 is 20 behind (cap=4 -> live window [16, 20), exact 16 missed).
    (assert-eq "overrun-signal" 'overrun (##zero-gc-broadcast-try-read-fixnum! bcast c1 'empty 'overrun))
    (assert-eq "overrun-snapped-pos" 16 (s64vector-ref c1 0))
    (assert-eq "overrun-exact-missed" 16 (s64vector-ref c1 1))
    ;; Remaining 4 messages [16..19] read cleanly in order.
    (assert-eq "live-16" 1016 (##zero-gc-broadcast-try-read-fixnum! bcast c1 'empty 'overrun))
    (assert-eq "live-17" 1017 (##zero-gc-broadcast-try-read-fixnum! bcast c1 'empty 'overrun))
    (assert-eq "live-18" 1018 (##zero-gc-broadcast-try-read-fixnum! bcast c1 'empty 'overrun))
    (assert-eq "live-19" 1019 (##zero-gc-broadcast-try-read-fixnum! bcast c1 'empty 'overrun))
    (assert-eq "post-live-empty" 'empty (##zero-gc-broadcast-try-read-fixnum! bcast c1 'empty 'overrun))
    ;; Timed futex wait on empty returns #f cleanly on any processor count (including p1).
    (assert-eq "timed-wait-empty" #f (##zero-gc-broadcast-wait! bcast c1 4 1000))
    (assert-eq "wake-no-waiters" #f (##zero-gc-broadcast-wake-all! bcast))
    (##zero-gc-broadcast-publish-fixnum! bcast 2020)
    (assert-eq "wait-ready-fast" #t (##zero-gc-broadcast-wait! bcast c1 4 1000))))

;; Multi-core concurrent tests (require >= 4 OS processors for unpreemptable enclaves).
(if (>= (##current-vm-processor-count) 4)
(begin

;; 4. Concurrent seqlock tear-freedom & overrun stress (1 wait-free enclave producer
;;    overwriting a tiny 8-slot ring 50,000 times vs 3 independent subscribers + GC storm).
(let ()
  (let* ((total-msgs 50000)
         (bcast (##make-zero-gc-broadcast 8 32))
         (done-ring (##make-zero-gc-ring 4 8))
         (stats (make-still-s64 9 0)) ;; per-sub: delivered, torn, final-pos
         (run-enclave-sub
          (lambda (sub-id)
            (let ((cur (##make-zero-gc-broadcast-cursor))
                  (buf (make-still-s64 4 0)))
              (run-maybe-enclave
               (lambda (bcast done-ring stats cur buf total-msgs sub-id)
                 (let loop ((deliv 0) (torn 0))
                   (let ((rc (##zero-gc-broadcast-try-read-s64! bcast cur buf 0 4)))
                     (cond
                      ((##fx= rc 1)
                       (let* ((s0 (##s64vector-ref buf 0))
                              (s1 (##s64vector-ref buf 1))
                              (s2 (##s64vector-ref buf 2))
                              (s3 (##s64vector-ref buf 3))
                              (bad (if (and (##fx= s1 (##fx+ (##fx* s0 3) 1))
                                            (##fx= s2 (##fx+ (##fx* s0 7) 2))
                                            (##fx= s3 (##fx+ (##fx* s0 11) 3)))
                                       0
                                       1)))
                         (loop (##fx+ deliv 1) (##fx+ torn bad))))
                      ((##fx= rc -2)
                       ;; Overrun detected cleanly; continue from snapped cursor.
                       (loop deliv torn))
                      (else
                       (if (and (##fx> (##zero-gc-ring-count done-ring) 0)
                                (##fx>= (##s64vector-ref cur 0) total-msgs))
                           (begin
                             (##s64vector-set! stats (##fx* sub-id 3) deliv)
                             (##s64vector-set! stats (##fx+ (##fx* sub-id 3) 1) torn)
                             (##s64vector-set! stats (##fx+ (##fx* sub-id 3) 2)
                                               (##fx+ deliv (##s64vector-ref cur 1))))
                           (loop deliv torn)))))))
               bcast done-ring stats cur buf total-msgs sub-id))))
         (run-normal-sub
          (lambda (sub-id)
            (let ((cur (##make-zero-gc-broadcast-cursor))
                  (buf (make-s64vector 4 0)))
              (let loop ((deliv 0) (torn 0) (iter 0))
                (if (fx= (fxand iter 255) 0)
                    (let ((junk (make-vector 32 iter)))
                      (vector-set! junk 0 deliv)))
                (let ((rc (##zero-gc-broadcast-try-read-s64! bcast cur buf 0 4)))
                  (cond
                   ((fx= rc 1)
                    (let* ((s0 (s64vector-ref buf 0))
                           (s1 (s64vector-ref buf 1))
                           (s2 (s64vector-ref buf 2))
                           (s3 (s64vector-ref buf 3))
                           (bad (if (and (= s1 (+ (* s0 3) 1))
                                         (= s2 (+ (* s0 7) 2))
                                         (= s3 (+ (* s0 11) 3)))
                                    0
                                    1)))
                      (loop (fx+ deliv 1) (fx+ torn bad) (fx+ iter 1))))
                   ((fx= rc -2)
                    (loop deliv torn (fx+ iter 1)))
                   (else
                    (if (and (> (##zero-gc-ring-count done-ring) 0)
                             (>= (s64vector-ref cur 0) total-msgs))
                        (begin
                          (s64vector-set! stats (fx* sub-id 3) deliv)
                          (s64vector-set! stats (fx+ (fx* sub-id 3) 1) torn)
                          (s64vector-set! stats (fx+ (fx* sub-id 3) 2)
                                          (+ deliv (s64vector-ref cur 1))))
                        (begin
                          (thread-yield!)
                          (loop deliv torn (fx+ iter 1)))))))))))
         (t1 (make-thread (lambda () (run-enclave-sub 0))))
         (t2 (make-thread (lambda () (run-enclave-sub 1))))
         (t3 (make-thread (lambda () (run-normal-sub 2))))
         (tp (make-thread
              (lambda ()
                (let ((pbuf (make-still-s64 4 0)))
                  (run-maybe-enclave
                   (lambda (bcast done-ring pbuf total-msgs)
                     (let loop ((i 0))
                       (if (##fx< i total-msgs)
                           (begin
                             (##s64vector-set! pbuf 0 i)
                             (##s64vector-set! pbuf 1 (##fx+ (##fx* i 3) 1))
                             (##s64vector-set! pbuf 2 (##fx+ (##fx* i 7) 2))
                             (##s64vector-set! pbuf 3 (##fx+ (##fx* i 11) 3))
                             (##zero-gc-broadcast-publish-s64! bcast pbuf 0 4)
                             (loop (##fx+ i 1)))))
                     (##zero-gc-ring-try-push-fixnum! done-ring 1))
                   bcast done-ring pbuf total-msgs))))))
    (thread-start! t1)
    (thread-start! t2)
    (thread-start! t3)
    (thread-start! tp)
    (thread-join! tp)
    (thread-join! t1)
    (thread-join! t2)
    (thread-join! t3)
    (assert-eq "seqlock-sub0-zero-torn" 0 (s64vector-ref stats 1))
    (assert-eq "seqlock-sub1-zero-torn" 0 (s64vector-ref stats 4))
    (assert-eq "seqlock-sub2-zero-torn" 0 (s64vector-ref stats 7))
    (assert-eq "seqlock-sub0-conservation" total-msgs (s64vector-ref stats 2))
    (assert-eq "seqlock-sub1-conservation" total-msgs (s64vector-ref stats 5))
    (assert-eq "seqlock-sub2-conservation" total-msgs (s64vector-ref stats 8))))

;; 5. Multi-subscriber WAKE_ALL off-heap Dekker futex test (3 enclave subscribers
;;    woken simultaneously across 100 rounds with zero lost wakeups).
(let ()
  (let* ((rounds 100)
         (bcast (##make-zero-gc-broadcast 256 16))
         (ack-q (##make-zero-gc-mpsc 64 8))
         (mk-waiter
          (lambda (idx)
            (let ((cur (##make-zero-gc-broadcast-cursor)))
              (make-thread
               (lambda ()
                 (run-maybe-enclave
                  (lambda (bcast ack-q cur rounds idx)
                    (let loop ((r 0))
                      (if (##fx< r rounds)
                          (begin
                            (let wait ()
                              (if (not (##eq? (##zero-gc-broadcast-wait! bcast cur 0 -1) #t))
                                  (wait)))
                            (let ((v (##zero-gc-broadcast-try-read-fixnum! bcast cur -1 -2)))
                              (let ((tok (if (##fx= v (##fx+ 5000 r)) (##fx+ 1 idx) -1)))
                                (let push-loop ()
                                  (if (not (##zero-gc-mpsc-try-push-fixnum! ack-q tok))
                                      (push-loop)))))
                            (loop (##fx+ r 1))))))
                  bcast ack-q cur rounds idx))))))
         (w0 (mk-waiter 0))
         (w1 (mk-waiter 1))
         (w2 (mk-waiter 2))
         (bad-cnt 0)
         (ack-counts (vector 0 0 0)))
    (thread-start! w0)
    (thread-start! w1)
    (thread-start! w2)
    (thread-sleep! 0.01)
    (let loop ((r 0))
      (if (< r rounds)
          (begin
            (##zero-gc-broadcast-publish-fixnum! bcast (+ 5000 r))
            (##zero-gc-broadcast-wake-all! bcast)
            (let wait-acks ((got 0))
              (if (< got 3)
                  (let ((tok (##zero-gc-mpsc-try-pop-fixnum! ack-q)))
                    (if (not tok)
                        (begin (thread-yield!) (wait-acks got))
                        (begin
                          (if (and (fixnum? tok) (>= tok 1) (<= tok 3))
                              (vector-set! ack-counts (- tok 1)
                                           (+ (vector-ref ack-counts (- tok 1)) 1))
                              (set! bad-cnt (+ bad-cnt 1)))
                          (wait-acks (+ got 1)))))))
            (loop (+ r 1)))))
    (thread-join! w0)
    (thread-join! w1)
    (thread-join! w2)
    (assert-eq "wake-all-bad-zero" 0 bad-cnt)
    (assert-eq "wake-all-ack-0" rounds (vector-ref ack-counts 0))
    (assert-eq "wake-all-ack-1" rounds (vector-ref ack-counts 1))
    (assert-eq "wake-all-ack-2" rounds (vector-ref ack-counts 2))))

;; 6. Normal-mutator infinite-sleep (timeout = -1) + concurrent (##gc) regression:
;;    Proves cooperative blocking_ffi parking prevents STW GC safepoint deadlock!
(let ()
  (let* ((bcast (##make-zero-gc-broadcast 16 16))
         (got (make-vector 2 #f))
         (mk-normal-waiter
          (lambda (idx)
            (let ((cur (make-s64vector 2 0)))
              (make-thread
               (lambda ()
                 (let wait ()
                   (if (not (eq? (##zero-gc-broadcast-wait! bcast cur 0 -1) #t))
                       (wait)))
                 (vector-set! got idx
                              (##zero-gc-broadcast-try-read-fixnum! bcast cur 'empty 'overrun)))))))
         (t0 (mk-normal-waiter 0))
         (t1 (mk-normal-waiter 1)))
    (thread-start! t0)
    (thread-start! t1)
    (thread-sleep! 0.02)
    ;; Trigger 10 global GCs while both normal mutators are infinitely parked in futex wait.
    (let gcloop ((i 0))
      (if (< i 10)
          (begin
            (let ((tmp (make-vector 512 i)))
              (vector-set! tmp 0 i))
            (##gc)
            (gcloop (+ i 1)))))
    (##zero-gc-broadcast-publish-fixnum! bcast 77777)
    (##zero-gc-broadcast-wake-all! bcast)
    (thread-join! t0)
    (thread-join! t1)
    (assert-eq "normal-gc-park-sub0" 77777 (vector-ref got 0))
    (assert-eq "normal-gc-park-sub1" 77777 (vector-ref got 1))))

)) ;; end (>= processors 4)

(println "SMP_ZERO_GC_SPMC_BROADCAST_PASS")

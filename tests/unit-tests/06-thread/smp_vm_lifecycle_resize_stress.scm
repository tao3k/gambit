(include "#.scm")

;; SMP stress test for transactional VM resize lifecycle:
;;  - Online grow while concurrent workers allocate, GC, and exchange interrupts
;;  - Online shrink refusal when retiring processors carry active threads (zero
;;    killed threads, zero hangs, zero crashes)
;;  - Repeated quiescent shrink -> re-grow cycles exercising idle processor-deq
;;    unlinking and member_gate close/reopen without list corruption

(define (run-parallel-burst n-workers per-worker)
  (let* ((err-box (vector #f))
         (workers
          (let loop ((i 0) (acc '()))
            (if (< i n-workers)
                (loop
                 (+ i 1)
                 (cons
                  (thread-start!
                   (make-thread
                    (lambda ()
                      (with-exception-catcher
                       (lambda (e) (##vector-cas! err-box 0 e #f))
                       (lambda ()
                         (let wloop ((k 0) (sum 0))
                           (if (< k per-worker)
                               (let ((v (make-vector 12 k)))
                                 (when (= (modulo k 80) 0)
                                   (##gc))
                                 (when (= (modulo k 15) 0)
                                   (thread-yield!))
                                 (wloop (+ k 1) (+ sum (vector-ref v 0))))
                               sum)))))))
                  acc))
                acc)))
         (interrupter
          (thread-start!
           (make-thread
            (lambda ()
              (let iloop ((n 0))
                (when (< n 40)
                  (let ((victim (list-ref workers (modulo n (length workers)))))
                    (with-exception-catcher
                     (lambda (e) #f)
                     (lambda ()
                       (thread-interrupt! victim (lambda () #f)))))
                  (thread-yield!)
                  (iloop (+ n 1)))))))))
    (thread-join! interrupter)
    (let ((expected (* n-workers (quotient (* (- per-worker 1) per-worker) 2)))
          (total (apply + (map thread-join! workers))))
      (test-equal #f (##vector-ref-acquire err-box 0))
      (test-equal expected total))))

(define (shrink-until-settled target)
  ;; Wait briefly for idle processors to finish retiring from user work and
  ;; park in ##wait!, then verify shrink commits cleanly.
  (let loop ((attempts 0))
    (let ((res (##cvmr target)))
      (if (and (= (##current-vm-processor-count) (max 1 target))
               (= res 0))
          #t
          (if (< attempts 50)
              (begin
                (thread-sleep! 0.005)
                (loop (+ attempts 1)))
              (test-equal (max 1 target) (##current-vm-processor-count)))))))

(let ((orig-procs (##current-vm-processor-count)))
  (test-assert (>= orig-procs 1))

  (let ((max-t (min 6 (max 1 (##cpu-count)))))
    (when (> max-t 1)
      (##cvmr 2)
      (when (> (##current-vm-processor-count) 1)
        ;; 1. Online grow under active worker + GC + interrupt storm, plus
        ;;    adversarial busy-shrink safety (must never kill or strand live threads).
        (let* ((stop (vector #f))
               (err-box (vector #f))
               (workers
                (let loop ((i 0) (acc '()))
                  (if (< i 6)
                      (loop
                       (+ i 1)
                       (cons
                        (thread-start!
                         (make-thread
                          (lambda ()
                            (with-exception-catcher
                             (lambda (e) (##vector-cas! err-box 0 e #f))
                             (lambda ()
                               (let wloop ((k 0))
                                 (unless (##vector-ref-acquire stop 0)
                                   (let ((v (make-vector 16 k)))
                                     (when (= (modulo k 100) 0)
                                       (##gc))
                                     (when (= (modulo k 10) 0)
                                       (thread-yield!))
                                     (wloop (+ k (if (= (vector-ref v 0) k) 1 0)))))))))))
                        acc))
                      acc))))
          ;; Grow while workers are live
          (for-each
           (lambda (n)
             (##cvmr n)
             (test-equal n (##current-vm-processor-count))
             (thread-yield!))
           (if (>= max-t 4) (list 2 4 max-t) (list 2 max-t)))
          ;; Attempt adversarial shrink while workers are busy: must either
          ;; cleanly refuse (non-zero error, count unchanged) or only commit
          ;; if retiring processors were completely idle — never hang or crash!
          (let ((before (##current-vm-processor-count))
                (rc (##cvmr 1)))
            (if (= rc 0)
                (test-equal 1 (##current-vm-processor-count))
                (test-equal before (##current-vm-processor-count))))
          (##vector-cas! stop 0 #t #f)
          (for-each thread-join! workers)
          (test-equal #f (##vector-ref-acquire err-box 0)))

        ;; 2. Repeated quiescent shrink -> re-grow oscillations with idle
        ;;    processor-deq unlinking + boundary clamping (0 -> 1).
        (shrink-until-settled 1)
        (test-equal 1 (##current-vm-processor-count))
        (##cvmr 0)
        (test-equal 1 (##current-vm-processor-count))

        (let ((seq (if (>= max-t 4)
                       (list max-t 2 4 1 max-t 3 1 orig-procs)
                       (list max-t 1 max-t 1 orig-procs))))
          (for-each
           (lambda (n)
             (if (< n (##current-vm-processor-count))
                 (shrink-until-settled n)
                 (begin
                   (##cvmr n)
                   (test-equal n (##current-vm-processor-count))))
             ;; Brief sleep lets idle processors park in vm->processor-deq
             ;; before the next shrink/grow transition!
             (thread-sleep! 0.005)
             (run-parallel-burst 6 200))
           seq))

        ;; 3. Regression: live still objects (___sFOREIGN TCP sockets, large
        ;;    u8vectors) and wills allocated on non-zero processors MUST survive
        ;;    online VM shrink down to 1 processor without UAF or lost wills.
        (##cvmr max-t)
        (test-equal max-t (##current-vm-processor-count))
        (let* ((srv (open-tcp-server (list server-address: "127.0.0.1" port-number: 0 reuse-address: #t)))
               (port-num (socket-info-port-number (tcp-server-socket-info srv)))
               (will-fired (vector 0))
               (will-mut (make-mutex 'will-mut))
               (alloc-workers
                (let loop ((i 0) (acc '()))
                  (if (< i (* max-t 3))
                      (loop
                       (+ i 1)
                       (cons
                        (thread-start!
                         (make-thread
                          (lambda ()
                            (let ((cli (open-tcp-client (list server-address: "127.0.0.1" port-number: port-num)))
                                  (big (make-u8vector 4096 (modulo (+ i 37) 251)))
                                  (ephemeral (cons 'will-testator i)))
                              (make-will ephemeral
                                         (lambda (x)
                                           (mutex-lock! will-mut)
                                           (vector-set! will-fired 0 (+ (vector-ref will-fired 0) 1))
                                           (mutex-unlock! will-mut)))
                              (list cli big)))))
                        acc))
                      acc)))
               (items (map thread-join! alloc-workers))
               (accepted
                (let loop ((k 0) (acc '()))
                  (if (< k (length items))
                      (loop (+ k 1) (cons (read srv) acc))
                      acc))))
          ;; Shrink down to 1 processor — every non-zero processor retires and
          ;; runs ___cleanup_pstate! All foreign devices, still u8vectors, and
          ;; wills created on processors 1..max-t-1 must have been migrated to p0.
          (shrink-until-settled 1)
          (test-equal 1 (##current-vm-processor-count))
          (##gc)
          ;; Exercise every live TCP foreign device and verify every still u8vector.
          (for-each
           (lambda (item)
             (let ((cli (car item))
                   (big (cadr item)))
               (write-u8 91 cli)
               (force-output cli)
               (test-equal 4096 (u8vector-length big))
               (test-equal (u8vector-ref big 0) (u8vector-ref big 4095))))
           items)
          (for-each (lambda (item) (close-port (car item))) items)
          (for-each close-port accepted)
          (close-port srv)
          ;; Force GC + brief sleep so migrated wills finalize on p0.
          (##gc)
          (thread-sleep! 0.01)
          (##gc)
          (test-assert (> (vector-ref will-fired 0) 0)))

        ;; 4. Final restoration & processor-id invariant.
        (if (< orig-procs (##current-vm-processor-count))
            (shrink-until-settled orig-procs)
            (##cvmr orig-procs))
        (test-equal orig-procs (##current-vm-processor-count))
        (let ((pid (processor-id (current-processor))))
          (test-assert (and (>= pid 0) (< pid orig-procs))))))))

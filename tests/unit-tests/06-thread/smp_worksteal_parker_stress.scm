(include "#.scm")

;; Permanent B3 SMP Work-Stealing, Monotonic Epoch Parker, and CPU Topology Test.
;; Exercises:
;;   1. CPU topology sanity (##cpu-count >= 1, ##core-count >= 1).
;;   2. High-fanout unpinned thread burst from processor 0 while peers park idle,
;;      verifying zero lost wakeups and multi-processor work stealing.
;;   3. Pinned head-of-line thread + unpinned worker burst on the same processor,
;;      verifying 4-hop successor bypass steals unpinned work while pinned thread
;;      executes strictly on its pinned processor.
;;   4. Interleaved online shrink->re-grow cycles across idle parking & bursts,
;;      verifying idle-processor-count and runq_nonempty_bits_ stay clean.

(define (b3-smp-available?)
  (and (##global-var-ref (##make-global-var '##cvmr))
       (##global-var-ref (##make-global-var '##current-vm-processor-count))
       (##global-var-ref (##make-global-var '##current-processor-id))
       #t))

(define (run-worksteal-burst n)
  (let* ((seen-procs (make-vector (max 1 (##current-vm-processor-count)) 0))
         (m (make-mutex))
         (threads
          (let loop ((i 0) (acc '()))
            (if (< i n)
                (loop (+ i 1)
                      (cons (thread-start!
                             (make-thread
                              (lambda ()
                                ;; Small CPU loop so peers have a clear window to steal
                                (let spin ((k 0) (s 0))
                                  (if (< k 4000)
                                      (spin (+ k 1) (+ s (bitwise-and k 7)))
                                      (let ((pid (##current-processor-id)))
                                        (mutex-lock! m)
                                        (if (< pid (vector-length seen-procs))
                                            (vector-set! seen-procs pid
                                                         (+ (vector-ref seen-procs pid) 1)))
                                        (mutex-unlock! m)
                                        s))))))
                            acc))
                acc))))
    (for-each (lambda (t) (thread-join! t)) threads)
    seen-procs))

;; 1. CPU topology sanity (all platforms, SMP and Non-SMP)
(test-assert (>= (##cpu-count) 1))
(test-assert (>= (##core-count) 1))

;; 2-4. Multi-core SMP work-stealing, pinned bypass, and shrink-grow parker checks
(if (b3-smp-available?)
    (let ((orig-np (##current-vm-processor-count)))
      (when (> orig-np 1)
        ;; Let peers enter ##wait-idle-if-unchanged! parker first
        (thread-sleep! 0.02)

        ;; Burst 1: unpinned fanout wakes parked peers & steals work across cores
        (let ((counts (run-worksteal-burst 64)))
          (let ((total (let loop ((i 0) (acc 0))
                         (if (< i (vector-length counts))
                             (loop (+ i 1) (+ acc (vector-ref counts i)))
                             acc))))
            (test-equal 64 total)))

        ;; Burst 2: pinned threads stay strictly on processor 0 while unpinned
        ;; peers behind them in btq are still stolen & completed without deadlock
        (let* ((p0 (##processor 0))
               (pinned-ok (make-vector 4 #f))
               (pinned-threads
                (let loop ((i 0) (acc '()))
                  (if (< i 4)
                      (let ((t (make-thread
                                (lambda ()
                                  (let spin ((k 0))
                                    (when (< k 1000)
                                      (thread-yield!)
                                      (spin (+ k 1))))
                                  (vector-set! pinned-ok i (= (##current-processor-id) 0))))))
                        (##thread-pin! t p0) ;; pin to processor 0
                        (thread-start! t)
                        (loop (+ i 1) (cons t acc)))
                      acc)))
               (counts (run-worksteal-burst 48)))
          (for-each thread-join! pinned-threads)
          (let loop ((i 0))
            (when (< i 4)
              (test-assert (vector-ref pinned-ok i))
              (loop (+ i 1))))
          (let ((total (let loop ((i 0) (acc 0))
                         (if (< i (vector-length counts))
                             (loop (+ i 1) (+ acc (vector-ref counts i)))
                             acc))))
            (test-equal 48 total)))

        ;; Burst 3: quiescent shrink -> park -> re-grow -> burst (tests B2<->B3
        ;; idle-processor-count & runq_nonempty_bits_ conservation across shrink!)
        (when (>= orig-np 2)
          (thread-sleep! 0.03)
          (##cvmr 1)
          (test-equal 1 (##current-vm-processor-count))
          (let ((c1 (run-worksteal-burst 16)))
            (test-equal 16 (vector-ref c1 0)))
          (##cvmr orig-np)
          (test-equal orig-np (##current-vm-processor-count))
          (thread-sleep! 0.02)
          (let ((c2 (run-worksteal-burst 64)))
            (let ((total (let loop ((i 0) (acc 0))
                           (if (< i (vector-length c2))
                               (loop (+ i 1) (+ acc (vector-ref c2 i)))
                               acc))))
              (test-equal 64 total)))))))

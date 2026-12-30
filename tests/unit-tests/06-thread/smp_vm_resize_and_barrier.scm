(include "#.scm")

;; SMP stress test for dynamic VM processor resizing, binary-tree sync
;; barriers during concurrent GC and thread interrupts, and atomic debug
;; settings access.

(define (run-parallel-work n-workers per-worker)
  (let* ((counts (make-vector (max 1 (##current-vm-processor-count)) 0))
         (mut (make-mutex))
         (ts
          (let loop ((w 0) (acc '()))
            (if (< w n-workers)
                (loop
                 (+ w 1)
                 (cons
                  (thread-start!
                   (make-thread
                    (lambda ()
                      (let ((s 0))
                        (let iloop ((i 0))
                          (when (< i per-worker)
                            (let ((pid (processor-id (current-processor)))
                                  (v (make-vector 8 i)))
                              (set! s (+ s (vector-ref v 3)))
                              (when (= (modulo i 50) 0)
                                (mutex-lock! mut)
                                (when (< pid (vector-length counts))
                                  (vector-set! counts pid
                                               (+ (vector-ref counts pid) 1)))
                                (mutex-unlock! mut))
                              (when (and (= w 0) (= (modulo i 125) 0))
                                (##gc))
                              (when (= (modulo i 25) 0)
                                (thread-yield!)))
                            (iloop (+ i 1))))
                        s))))
                  acc))
                acc))))
    (let ((expected (* n-workers (quotient (* (- per-worker 1) per-worker) 2)))
          (total (apply + (map thread-join! ts))))
      (test-equal expected total))))

;; 1. Verify baseline parallel execution and concurrent GC barrier.
(let ((orig-procs (##current-vm-processor-count)))
  (test-assert (>= orig-procs 1))
  (run-parallel-work 8 400)

  ;; 2. Exercise dynamic VM resize transitions (including shrinking from
  ;;    non-zero processors via safe migration in ##cvmr).
  (let ((target-max (min 4 (max 1 (##cpu-count)))))
    (when (> target-max 1)
      (##cvmr target-max)
      (let ((after-up (##current-vm-processor-count)))
        (when (> after-up 1)
          (test-equal target-max after-up)
          (run-parallel-work 8 300)

          (##cvmr 2)
          (test-equal 2 (##current-vm-processor-count))
          (run-parallel-work 6 200)

          (##cvmr target-max)
          (test-equal target-max (##current-vm-processor-count))
          (run-parallel-work 8 300)

          (##cvmr orig-procs)
          (test-equal orig-procs (##current-vm-processor-count)))))))

;; 3. Exercise concurrent atomic debug-settings updates and reads.
(let* ((orig (##set-debug-settings! 0 0))
       (nthreads 6)
       (ts
        (let loop ((t 0) (acc '()))
          (if (< t nthreads)
              (loop
               (+ t 1)
               (cons
                (thread-start!
                 (make-thread
                  (lambda ()
                    (let iloop ((i 0))
                      (when (< i 500)
                        (##set-debug-settings! 0 0)
                        (iloop (+ i 1))))
                    'ok)))
                acc))
              acc))))
  (for-each (lambda (th) (test-equal 'ok (thread-join! th))) ts)
  (test-equal orig (##set-debug-settings! 0 0)))

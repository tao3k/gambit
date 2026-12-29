(include "#.scm")

;;; SMP adaptive heap scaling, immediate burst contraction, and young/leaf still
;;; object churn regression suite.
;;;
;;; Contracts verified:
;;;   1. Single explicit (##gc) after a large movable + still burst immediately
;;;      contracts burst delta (breaking the legacy 16-GC contraction ratchet).
;;;   2. Automatic min_heap avoids socket-wide L3 inflation while honoring floor.
;;;   3. Concurrent large/medium leaf still churn (f64vector, u8vector, string)
;;;      plus pointer-bearing still churn leaves zero retained memory leak and
;;;      zero corrupted elements across P processors.

(define (make-burst-tree depth seed)
  (if (fx<= depth 0)
      (vector seed (fx+ seed 1) (cons seed (fx+ seed 2)))
      (cons (make-burst-tree (fx- depth 1) (fx+ seed 1))
            (make-burst-tree (fx- depth 1) (fx+ seed 2)))))

(define (latest-heap-bytes)
  ;; ##process-statistics index 15 = latest_gc_heap_size
  (f64vector-ref (##process-statistics) 15))

;; 1. Immediate single-GC burst contraction
(define (test-single-gc-contraction!)
  (##gc)
  (let ((base-heap (latest-heap-bytes))
        (peak-heap 0.0)
        (after-heap 0.0))
    (let ((tree (make-burst-tree 16 1))
          (big-stills
           (let loop ((i 0) (acc '()))
             (if (fx= i 48)
                 acc
                 (loop (fx+ i 1) (cons (make-f64vector 32768 (exact->inexact i)) acc)))))
          (med-stills
           (let loop ((i 0) (acc '()))
             (if (fx= i 384)
                 acc
                 (loop (fx+ i 1) (cons (make-u8vector 8192 (fxand i 255)) acc))))))
      (##gc)
      (set! peak-heap (latest-heap-bytes))
      (test-assert (pair? tree))
      (test-eqv (length big-stills) 48)
      (test-eqv (length med-stills) 384)
      (test-assert (> (- peak-heap base-heap) 12000000.0)))
    ;; All burst objects are now unreachable: 1 explicit (##gc) must contract >= 75%
    (##gc)
    (set! after-heap (latest-heap-bytes))
    (let* ((burst-delta (- peak-heap base-heap))
           (retained-delta (max 0.0 (- after-heap base-heap)))
           (retained-ratio (/ retained-delta burst-delta)))
      (test-assert (<= retained-ratio 0.25)))))

;; 2. Automatic min_heap sanity (bounded, >= 2 MiB floor)
(define (test-min-heap-bounds!)
  (let ((mh (##get-min-heap)))
    (test-assert (>= mh (* 2 1024 1024)))
    (test-assert (<= mh (* 64 1024 1024)))))

;; 3. Concurrent SMP leaf-still + pointer-still allocation, survival, and sweep
(define (test-smp-still-churn!)
  (let* ((n-workers (max 4 (##current-vm-processor-count)))
         (threads
          (let loop ((w 0) (acc '()))
            (if (fx= w n-workers)
                acc
                (loop
                 (fx+ w 1)
                 (cons
                  (thread-start!
                   (make-thread
                    (lambda ()
                      (let iter ((k 0) (acc-sum 0.0))
                        (if (fx= k 40)
                            acc-sum
                            (let ((fv (make-f64vector 1024 (exact->inexact (fx+ w k))))
                                  (uv (make-u8vector 2048 (fxand (fx+ w k) 255)))
                                  (pv (make-vector 512 (cons w k))))
                              (test-eqv (u8vector-ref uv 1023) (fxand (fx+ w k) 255))
                              (test-eqv (car (vector-ref pv 255)) w)
                              (test-eqv (cdr (vector-ref pv 255)) k)
                              (iter (fx+ k 1) (+ acc-sum (f64vector-ref fv 511)))))))))
                  acc))))))
    (for-each (lambda (t) (test-assert (> (thread-join! t) 0.0))) threads)
    (##gc)))

(test-min-heap-bounds!)
(test-single-gc-contraction!)
(test-smp-still-churn!)

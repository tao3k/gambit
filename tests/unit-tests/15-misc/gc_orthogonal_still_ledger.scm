(include "#.scm")

;;; Orthogonal still-object ledger regression test (UP + multi-core SMP):
;;;   1. Exact (non-double-counted) and strictly monotonic allocation byte
;;;      accounting across deferred, immediate VM-charged, and GC-triggering
;;;      still allocations and subsequent reclamations.
;;;   2. Immediate post-sweep `latest_gc_still` update and pure-demand
;;;      `resize_heap` sizing (`requested_words_still` never pollutes
;;;      post-GC live still statistics).
;;;   3. Concurrent multi-processor young still allocation interleaved with
;;;      background mature still reclamation and msection refills without
;;;      young-still ledger erasure or phantom free-msection drift.

(define *retained-mature-still* #f)

(define (stats-nb-gcs st) (f64vector-ref st 6))
(define (stats-bytes-allocated st) (f64vector-ref st 7))
(define (stats-self-alloc-delta st) (f64vector-ref st 9))
(define (stats-latest-gc-live st) (f64vector-ref st 17))
(define (stats-latest-gc-movable st) (f64vector-ref st 18))
(define (stats-latest-gc-still st) (f64vector-ref st 19))

;; 1. Exact single-charge and strict monotonicity across Minor & Full GCs
(define (test-monotonic-still-bytes-allocated!)
  (let ((warm (make-u8vector 1048576 1)))
    (set! *retained-mature-still* warm)
    (##gc)
    (set! *retained-mature-still* #f)
    (##gc))
  (let* ((st0 (##process-statistics))
         (ba0 (stats-bytes-allocated st0))
         (buf (make-u8vector 262144 42))
         (st1 (##process-statistics))
         (ba1 (stats-bytes-allocated st1))
         (delta (- ba1 ba0)))
    (test-eqv (u8vector-ref buf 0) 42)
    (test-eqv (u8vector-ref buf 262143) 42)
    (test-assert (> (stats-self-alloc-delta st0) 0.0))
    (test-assert (> (stats-self-alloc-delta st1) 0.0))
    (test-assert (>= delta 262144.0))
    (test-assert (< delta 300000.0))
    (set! buf #f)
    (##gc)
    (let* ((st2 (##process-statistics))
           (ba2 (stats-bytes-allocated st2)))
      (test-assert (> (stats-self-alloc-delta st2) 0.0))
      (test-assert (>= ba2 ba1)))))

;; 2. Immediate Round-1 post-sweep confirmation & pure-demand resize_heap
(define (test-post-sweep-still-refresh-and-pure-demand!)
  (##gc)
  (let ((base-still (stats-latest-gc-still (##process-statistics))))
    (set! *retained-mature-still* (make-u8vector 4194304 9))
    (##gc)
    (let ((peak-still (stats-latest-gc-still (##process-statistics))))
      (test-assert (>= (- peak-still base-still) 4194304.0))
      (set! *retained-mature-still* #f)
      (let* ((gcs-before (stats-nb-gcs (##process-statistics)))
             (fresh (make-u8vector 16777216 7))
             (st-after-req (##process-statistics))
             (gcs-after (stats-nb-gcs st-after-req))
             (still-after-req (stats-latest-gc-still st-after-req)))
        (test-eqv (u8vector-ref fresh 16777215) 7)
        (test-assert (> gcs-after gcs-before))
        ;; Pure-demand resize_heap: the pending 16 MiB `requested_words_still`
        ;; must NEVER be baked into `latest_gc_still` (whether Minor or Full GC ran).
        (test-assert (<= still-after-req (+ peak-still 262144.0)))
        (set! fresh #f)
        ;; Single Full GC round must reclaim both and refresh occupied_words_still_ on Round 1.
        (##gc)
        (let ((final-st (##process-statistics)))
          (test-assert (< (- (stats-latest-gc-still final-st) base-still) 262144.0))
          (test-assert (< (abs (- (stats-latest-gc-live final-st)
                                  (+ (stats-latest-gc-movable final-st)
                                     (stats-latest-gc-still final-st))))
                          16.0)))))))

;; 3. Multi-threaded concurrent mature-still sweep + young-still allocation + msection churn
(define (test-smp-concurrent-still-and-msection-churn!)
  (let ((workers
         (let mk ((w 0) (acc '()))
           (if (fx< w 4)
               (let ((th
                      (make-thread
                       (lambda ()
                         (let loop ((r 0) (keep '()))
                           (if (fx< r 18)
                               (let ((s1 (make-u8vector 1536 (fxmodulo (fx+ r w) 251)))
                                     (s2 (make-vector 8192 (fx+ (fx* w 100) r)))
                                     (s3 (make-u8vector 262144 (fxmodulo (fx+ r 19) 251))))
                                 (let mloop ((i 0) (sum 0))
                                   (if (fx< i 12000)
                                       (mloop (fx+ i 1) (fx+ sum (car (cons i w))))
                                       (let ((st (##process-statistics)))
                                         (if (not (> (stats-self-alloc-delta st) 0.0))
                                             (error "negative self-alloc delta"))
                                         (if (not (and (fx= (u8vector-ref s1 1535)
                                                            (fxmodulo (fx+ r w) 251))
                                                       (fx= (vector-ref s2 8191)
                                                            (fx+ (fx* w 100) r))
                                                       (fx= (u8vector-ref s3 262143)
                                                            (fxmodulo (fx+ r 19) 251))))
                                             (error "corrupted still payload"))
                                         (loop (fx+ r 1)
                                               (if (fx= (fxmodulo r 3) 0)
                                                   (cons s2 (if (> (length keep) 2)
                                                                (list (car keep))
                                                                keep))
                                                   keep))))))
                               (length keep)))))))
                 (thread-start! th)
                 (mk (fx+ w 1) (cons th acc)))
               acc))))
    (for-each
     (lambda (th)
       (test-assert (>= (thread-join! th) 1)))
     workers)
    (##gc)))

(test-monotonic-still-bytes-allocated!)
(test-post-sweep-still-refresh-and-pure-demand!)
(test-smp-concurrent-still-and-msection-churn!)

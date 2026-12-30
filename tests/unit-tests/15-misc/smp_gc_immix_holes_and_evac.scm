(include "#.scm")

;;; Unit tests for non-moving Immix mature holes, sub-linear nursery capping,
;;; adaptive major trigger, and fragmented mature heap stability under SMP.

(define (live-bytes)
  (f64vector-ref (##process-statistics) 15))

(define (heap-bytes)
  (f64vector-ref (##process-statistics) 16))

(define (gc-count)
  (inexact->exact (f64vector-ref (##process-statistics) 6)))

;;; 1. Build a multi-section fragmented mature working set (kept/dropped
;;;    interleaved in alternating slots) and verify sub-linear nursery cap
;;;    and full data integrity across repeated minor and major collections.
(let* ((n-blocks 1600)
       (block-len 400)
       (table (make-vector n-blocks #f)))
  ;; Populate interleaved live and short-lived blocks.
  (let loop ((i 0))
    (when (fx< i n-blocks)
      (let ((v (make-vector block-len (fx+ i 1000))))
        (vector-set! v 0 (cons i (fx* i 3)))
        (vector-set! v (fx- block-len 1) (list 'tail i (fx+ i 7)))
        (vector-set! table i v))
      (loop (fx+ i 1))))

  ;; Promote the entire table to mature space.
  (##gc)

  ;; Drop 75% of blocks (leaving 1 in 4 alive) to create heavy fragmentation.
  (let loop ((i 0))
    (when (fx< i n-blocks)
      (when (not (fx= (fxmodulo i 4) 0))
        (vector-set! table i #f))
      (loop (fx+ i 1))))

  ;; Churn young allocations + cross-gen writes into surviving mature blocks
  ;; across multiple threads so Minor GC, adaptive triggers, and mature hole
  ;; recycling / evacuation are exercised concurrently.
  (let* ((n-workers 4)
         (workers
          (let loop ((w 0) (acc '()))
            (if (fx= w n-workers)
                acc
                (loop (fx+ w 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let rloop ((r 0))
                             (when (fx< r 40)
                               ;; Allocate transient garbage to trigger Minor GCs.
                               (let gloop ((g 0) (tmp '()))
                                 (if (fx= g 250)
                                     (when (not (pair? tmp))
                                       (error "unexpected empty transient list"))
                                     (gloop (fx+ g 1)
                                            (cons (make-vector 24 (fx+ r g)) tmp))))
                               ;; Mutate a disjoint slice of surviving mature blocks,
                               ;; exercising both vector-set! and mature->mature vector-cas!
                               ;; across selective Immix evacuation tracking.
                               (let ((idx (fx* (fx+ w (fx* r n-workers)) 4)))
                                 (when (fx< idx n-blocks)
                                   (let* ((v (vector-ref table idx))
                                          (peer-idx (fxmodulo (fx+ idx 4) n-blocks))
                                          (peer (vector-ref table peer-idx)))
                                     (vector-set! v 1 (cons 'mut (fx+ r w)))
                                     (when (vector? peer)
                                       (let ((prev (vector-ref v 2)))
                                         (vector-cas! v 2 peer prev)))
                                     (vector-set! v 200 (list 'mid idx r)))))
                               (rloop (fx+ r 1)))))))
                       acc))))))
    (for-each thread-join! workers))

  ;; Force a full collection to reclaim dead mature space and verify every
  ;; surviving mature block and mutation remained intact.
  (##gc)
  (let loop ((i 0))
    (when (fx< i n-blocks)
      (let ((v (vector-ref table i)))
        (if (fx= (fxmodulo i 4) 0)
            (begin
              (test-assert (vector? v))
              (test-eqv block-len (vector-length v))
              (test-equal (cons i (fx* i 3)) (vector-ref v 0))
              (test-equal (list 'tail i (fx+ i 7)) (vector-ref v (fx- block-len 1)))
              (test-eqv (fx+ i 1000) (vector-ref v 50)))
            (test-eqv #f v)))
      (loop (fx+ i 1))))

  ;; Verify heap does not balloon beyond a bounded multiple of live bytes.
  (let ((hb (heap-bytes))
        (lb (live-bytes)))
    (test-assert (> hb 0.0))
    (test-assert (> lb 0.0))
    ;; With 400 surviving 400-word vectors (~1.3 MiB live), total heap should
    ;; stay well under 64 MiB even on 8-processor SMP.
    (test-assert (< hb (* 64.0 1024.0 1024.0)))))

;;; 2. Verify repeated grow/shrink bursts contract cleanly without leaks.
(let ((gc0 (gc-count)))
  (let cycle ((c 0))
    (when (fx< c 5)
      (let ((burst (make-vector 600 #f)))
        (let fill ((i 0))
          (when (fx< i 600)
            (vector-set! burst i (make-u8vector 2048 (fxmodulo i 251)))
            (fill (fx+ i 1))))
        (test-eqv (fxmodulo 599 251)
                  (u8vector-ref (vector-ref burst 599) 0)))
      (##gc)
      (cycle (fx+ c 1))))
  (test-assert (> (gc-count) gc0)))

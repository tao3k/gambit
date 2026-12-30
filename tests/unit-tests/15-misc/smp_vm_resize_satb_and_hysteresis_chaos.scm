(include "#.scm")

;;; Permanent SMP GC robustness regression test:
;;;   1. Dynamic VM processor resizing (`##cvmr`: 4 -> 1 -> 6 -> 2 -> 4) under
;;;      concurrent allocation, mutation, and GC (guards hint-table coherence
;;;      across non-shrinking / expanding FULL_IMMIX & Sweep rounds).
;;;   2. Dynamic 1 <-> 4 active-mutator oscillation across the active-mutator
;;;      SATB concurrency gate and idle-only parallel STW enlistment.
;;;   3. Bounded automatic memory contraction after a large burst release
;;;      (verifies deferred single-active FULL_COMPACT pacing + K = 4 cooldown).

;; 1. Dynamic VM resize storm under concurrent mutators + GC.
(let* ((stop-flag (box #f))
       (err (box #f))
       (shared (make-vector 256 #f)))
  (let init ((i 0))
    (when (fx< i 256)
      (vector-set! shared i (cons i (make-vector 16 i)))
      (init (fx+ i 1))))
  (let* ((mk-churner
          (lambda (id)
            (thread-start!
             (make-thread
              (lambda ()
                (with-exception-catcher
                 (lambda (e) (set-box! err e))
                 (lambda ()
                   (let loop ((k 0))
                     (unless (unbox stop-flag)
                       (if (fx= (fxand (fx+ k id) 7) 0)
                           (thread-sleep! 0.002)
                           (let inner ((j 0) (acc '()))
                             (if (fx< j 15000)
                                 (begin
                                   (when (fx= (fxand j 63) 0)
                                     (vector-set! shared
                                                  (fxand (fx+ j id) 255)
                                                  (cons k (make-vector 16 j))))
                                   (inner (fx+ j 1)
                                          (if (fx= (fxand j 3) 0) '() (cons j acc))))
                                 acc)))
                       (loop (fx+ k 1)))))))))))
         (workers (list (mk-churner 0) (mk-churner 1) (mk-churner 2))))
    (let seq-loop ((seq '(1 6 2 4 1 4)))
      (when (pair? seq)
        (##cvmr (car seq))
        (thread-sleep! 0.01)
        (seq-loop (cdr seq))))
    (set-box! stop-flag #t)
    (for-each thread-join! workers)
    ;; Concurrent shrink calls above may legitimately fail while workers run;
    ;; deterministically restore 4 processors once all workers have joined.
    (let restore ((tries 0))
      (when (and (not (fx= (##current-vm-processor-count) 4)) (fx< tries 20))
        (##cvmr 4)
        (thread-sleep! 0.005)
        (restore (fx+ tries 1)))))
  (test-equal #f (unbox err))
  (##gc)
  (let check ((i 0))
    (when (fx< i 256)
      (let ((e (vector-ref shared i)))
        (test-assert (and (pair? e) (vector? (cdr e)) (fx= (vector-length (cdr e)) 16))))
      (check (fx+ i 1)))))

;; 2. Active-mutator 1 <-> 4 oscillation across SATB gate & idle enlistment.
(let* ((shared (make-vector 512 #f))
       (err (box #f)))
  (let init ((i 0))
    (when (fx< i 512)
      (vector-set! shared i (list 0 i (make-vector 16 i)))
      (init (fx+ i 1))))
  (let round ((r 0))
    (when (fx< r 8)
      ;; Single-active burst (siblings idle-parked -> A1 enlistment)
      (let loop ((k 0) (acc '()))
        (if (fx< k 60000)
            (loop (fx+ k 1) (if (fx= (fxand k 7) 0) '() (cons (cons r k) acc)))
            acc))
      ;; Multi-active burst (4 threads mutating mature graph -> SATB arm/mark)
      (let ((ts
             (let spawn ((id 0) (acc '()))
               (if (fx= id 4)
                   acc
                   (spawn (fx+ id 1)
                          (cons
                           (thread-start!
                            (make-thread
                             (lambda ()
                               (with-exception-catcher
                                (lambda (e) (set-box! err e))
                                (lambda ()
                                  (let loop ((j 0))
                                    (when (fx< j 2000)
                                      (let ((idx (fxand (fx+ (fx* id 37) j) 511)))
                                        (vector-set! shared idx
                                          (list (fx+ r id) idx (make-vector 16 (fx+ r id idx)))))
                                      (loop (fx+ j 1)))))))))
                           acc))))))
        (for-each thread-join! ts))
      (test-equal #f (unbox err))
      (round (fx+ r 1))))
  (let verify ((i 0))
    (when (fx< i 512)
      (let ((e (vector-ref shared i)))
        (test-assert (and (pair? e) (pair? (cdr e)) (fx= (cadr e) i)
                          (vector? (caddr e)) (fx= (vector-length (caddr e)) 16))))
      (verify (fx+ i 1)))))

;; 3. Explicit and sustained automatic contraction after a burst release.
(let ((heap-mb (lambda ()
                 (fl/ (f64vector-ref (##process-statistics) 15) 1048576.0))))
  (let ((spike (let loop ((i 0) (acc '()))
                 (if (fx< i 40000)
                     (loop (fx+ i 1) (cons (make-vector 128 i) acc))
                     acc))))
    (##gc)
    (test-assert (fl> (heap-mb) 40.0))
    (set! spike #f))
  ;; Allocate steady infant-mortality churn (~800 MiB) so deferred Major + K=4
  ;; contracts deterministically across both SMP and Non-SMP / Windows (~96 MiB
  ;; post-spike heap needs >= 160 MiB major pacing + 4 * 96 MiB cooldown),
  ;; using 64-slot vectors to stay fast under -O0 ASan+UBSan.
  (let burst ((r 0))
    (when (fx< r 64)
      (let inner ((k 0) (acc '()))
        (if (fx< k 24000)
            (inner (fx+ k 1)
                   (if (fx= (fxand k 3) 0) '() (cons (make-vector 64 k) acc)))
            acc))
      (burst (fx+ r 1))))
  (test-assert (fl< (heap-mb) 45.0))
  (##gc)
  (test-assert (fl< (heap-mb) 24.0)))

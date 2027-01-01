(define (assert-ok cond label info)
  (if (not cond)
      (error "smp_gc_poo_megascale_anti_storm failure" label info)))

;;; Generational GC x SMP Large-Graph & Still Anti-Storm Verification Test
;;;
;;; Exercises under GAMBIT_GC_VERIFY=2:
;;;   1. Large mature POO-like graph (250k nodes, >15 mature sections + eq? index
;;;      table) under concurrent 1% hot-window + long-range random mutations,
;;;      verifying card_dirty_chunks summary soundness, minor_young_bloom_
;;;      zero-false-negative filtering, and zero graph corruption.
;;;   2. Mature still baseline (32 MiB) + ephemeral 1 MiB still churn across
;;;      SMP workers verifying unsigned still-backoff non-storm behavior and
;;;      bounded movable heap footprint (no 4x still-to-movable RSS inflation).
;;;   3. Monotonic VM-wide `##process-statistics` index 7 (`bytes_allocated`)
;;;      across SMP worker execution.

(define (make-lcg seed)
  (let ((state (bitwise-and seed #x3fffffff)))
    (lambda (bound)
      (set! state (bitwise-and (+ (* state 1103515245) 12345) #x3fffffff))
      (modulo state bound))))

(define (test-poo-graph-integrity-and-telemetry)
  (let* ((n-nodes 250000)
         (n-threads (max 2 (min 4 (##current-vm-processor-count))))
         (nodes (make-vector n-nodes #f))
         (idx-tbl (make-table 'test: eq?))
         (st0 (##process-statistics))
         (alloc0 (f64vector-ref st0 7)))
    (let build ((i 0))
      (when (< i n-nodes)
        (let ((nd (vector i (cons i '()) (make-vector 2 i))))
          (vector-set! nodes i nd)
          (when (= (modulo i 50) 0)
            (table-set! idx-tbl nd i)))
        (build (+ i 1))))
    (##gc)
    (let* ((hot-window (quotient n-nodes 50))
           (span (max 1 (quotient hot-window n-threads)))
           (workers
            (let mk ((tid 0) (acc '()))
              (if (< tid n-threads)
                  (mk (+ tid 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let ((rnd (make-lcg (+ 31 (* tid 7919))))
                                 (base (* tid span)))
                             (let step ((k 0))
                               (when (< k 30000)
                                 (let* ((idx (if (= (modulo k 16) 0)
                                                 (rnd n-nodes)
                                                 (+ base (rnd span))))
                                        (nd (vector-ref nodes idx)))
                                   (vector-set! nd 1 (cons idx (list k tid))))
                                 (step (+ k 1))))))))
                       acc))
                  acc))))
      (for-each thread-join! workers))
    (let* ((st1 (##process-statistics))
           (alloc1 (f64vector-ref st1 7)))
      (assert-ok (> (- alloc1 alloc0) 1000000.0) 'vm-bytes-alloc (- alloc1 alloc0))
      ;; Verify every node's identity, mutable list integrity, and eq? table mapping.
      (let verify ((i 0))
        (when (< i n-nodes)
          (let ((nd (vector-ref nodes i)))
            (if (or (not (vector? nd))
                    (not (= (vector-ref nd 0) i))
                    (not (pair? (vector-ref nd 1)))
                    (not (= (car (vector-ref nd 1)) i))
                    (not (= (vector-ref (vector-ref nd 2) 0) i)))
                (error "poo node corrupted at index" i))
            (when (= (modulo i 50) 0)
              (if (not (= (table-ref idx-tbl nd -1) i))
                  (error "eq? table entry corrupted at index" i))))
          (verify (+ i 1)))))))

(define (test-still-backoff-and-rss-bound)
  (let ((stills (make-vector 8 #f))
        (n-threads (max 2 (min 4 (##current-vm-processor-count)))))
    (let init ((i 0))
      (when (< i 8)
        (vector-set! stills i (make-u64vector 524288 (+ 100 i)))
        (init (+ i 1))))
    (##gc)
    (let ((workers
           (let mk ((tid 0) (acc '()))
             (if (< tid n-threads)
                 (mk (+ tid 1)
                     (cons
                      (thread-start!
                       (make-thread
                        (lambda ()
                          (let loop ((k 0) (acc 0))
                            (if (< k 24)
                                (let ((v (make-u64vector 131072 (+ tid k))))
                                  (loop (+ k 1) (+ acc (u64vector-ref v 0))))
                                acc)))))
                      acc))
                 acc))))
      (for-each thread-join! workers))
    (let* ((st (##process-statistics))
           (heap-mb (/ (f64vector-ref st 15) 1048576.0)))
      ;; 32 MiB live still baseline must NOT inflate movable msections by 4x (180+ MiB).
      (assert-ok (< heap-mb 120.0) 'still-heap-bound-mb heap-mb)
      (let chk ((i 0))
        (when (< i 8)
          (assert-ok (= (u64vector-ref (vector-ref stills i) 0) (+ 100 i)) 'still-baseline-intact i)
          (chk (+ i 1)))))))

(test-poo-graph-integrity-and-telemetry)
(test-still-backoff-and-rss-bound)

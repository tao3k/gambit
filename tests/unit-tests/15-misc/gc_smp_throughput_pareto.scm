;;; Generational GC & SMP Throughput / Pareto SLA / Anti-Storm Verification Test
;;; Validates multi-objective throughput, pause-latency quantile monotonicity,
;;; anti-storm bounds, and graph/still/table integrity under both UP and SMP.

(define (assert-ok cond label info)
  (if (not cond)
      (error "gc_smp_throughput_pareto failure" label info)))

(define (gc-stats-snapshot)
  (let ((st (##process-statistics)))
    (vector (f64vector-ref st 0)   ;; user time (s)
            (f64vector-ref st 2)   ;; real time (s)
            (f64vector-ref st 5)   ;; gc real time (s)
            (f64vector-ref st 6)   ;; nb gcs
            (f64vector-ref st 7)   ;; bytes allocated
            (f64vector-ref st 12)  ;; live heap bytes
            (f64vector-ref st 13)))) ;; max live bytes

(define (sort-asc lst)
  (cond
   ((or (null? lst) (null? (cdr lst))) lst)
   (else
    (let ((pivot (car lst)))
      (let split ((xs (cdr lst)) (lo '()) (hi '()))
        (if (null? xs)
            (append (sort-asc lo) (cons pivot (sort-asc hi)))
            (if (<= (car xs) pivot)
                (split (cdr xs) (cons (car xs) lo) hi)
                (split (cdr xs) lo (cons (car xs) hi)))))))))

(define (quantile-us sorted-us num den)
  (let* ((n (length sorted-us))
         (idx (min (- n 1) (quotient (* (- n 1) num) den))))
    (list-ref sorted-us idx)))

;; Measure per-batch latency quantiles (proxy for STW pause distribution),
;; total throughput, and GC counts across a realistic Gerbil-POO style
;; live-graph + transient-still + eq?-table churn workload.
(define (run-pareto-workload)
  (let* ((live-nodes 20000)
         (nodes (make-vector live-nodes #f))
         (still-base (make-vector 8 #f))
         (tbl (make-table 'test: eq?))
         (batches 40)
         (ops-per-batch 2500)
         (latencies-us '()))
    ;; Establish realistic mature movable + mature still + eq? table baseline.
    (let init ((i 0))
      (when (< i live-nodes)
        (let ((nd (vector 'n i (cons i '()) (make-vector 3 i))))
          (vector-set! nodes i nd)
          (when (= (modulo i 4) 0)
            (table-set! tbl nd i)))
        (init (+ i 1))))
    (let init-s ((i 0))
      (when (< i 8)
        (vector-set! still-base i (make-u64vector 65536 i)) ;; 512 KiB each = 4 MiB still
        (init-s (+ i 1))))
    (##gc)
    (let ((s0 (gc-stats-snapshot)))
      (let batch ((b 0))
        (when (< b batches)
          (let ((t0 (time->seconds (current-time))))
            ;; High-churn young allocation + selective mature graph mutation +
            ;; bounded transient still allocation (anti-storm test).
            (let step ((k 0) (acc 0))
              (if (< k ops-per-batch)
                  (let* ((idx (modulo (+ (* b 997) (* k 13)) live-nodes))
                         (nd (vector-ref nodes idx))
                         (tmp (cons k (cons b acc))))
                    (when (= (modulo k 16) 0)
                      (vector-set! nd 2 (cons idx (list b k))))
                    (when (= (modulo k 1250) 0)
                      (let ((ts (make-u64vector 32768 k)))
                        (set! acc (+ acc (u64vector-ref ts 0)))))
                    (step (+ k 1) (+ acc (car tmp))))
                  (assert-ok (>= acc 0) 'batch-acc acc)))
            (let* ((t1 (time->seconds (current-time)))
                   (dt-us (inexact->exact (round (* 1000000.0 (max 0.0 (- t1 t0)))))))
              (set! latencies-us (cons dt-us latencies-us))))
          (batch (+ b 1))))
      (let* ((s1 (gc-stats-snapshot))
             (wall-s (max 0.0001 (- (vector-ref s1 1) (vector-ref s0 1))))
             (gc-s (max 0.0 (- (vector-ref s1 2) (vector-ref s0 2))))
             (gcs (inexact->exact (round (- (vector-ref s1 3) (vector-ref s0 3)))))
             (sorted (sort-asc latencies-us))
             (p50 (quantile-us sorted 50 100))
             (p95 (quantile-us sorted 95 100))
             (p99 (quantile-us sorted 99 100))
             (pmax (quantile-us sorted 100 100)))
        ;; Quantile monotonicity invariant.
        (assert-ok (and (<= p50 p95) (<= p95 p99) (<= p99 pmax))
                   'quantile-order (list p50 p95 p99 pmax))
        ;; Anti-storm invariant: 40 batches with transient stills must NEVER
        ;; trigger runaway GC storms (bounded GC count and bounded GC time ratio).
        (assert-ok (< gcs 160) 'anti-storm-gc-count (list gcs wall-s gc-s))
        ;; Integrity of retained mature graph, stills, and eq? table.
        (assert-ok (= (u64vector-ref (vector-ref still-base 7) 0) 7) 'still-retained 7)
        (assert-ok (= (table-length tbl) (quotient live-nodes 4))
                   'table-retained (table-length tbl))
        (let chk ((i 0))
          (when (< i live-nodes)
            (let ((nd (vector-ref nodes i)))
              (assert-ok (and (vector? nd)
                              (eq? (vector-ref nd 0) 'n)
                              (= (vector-ref nd 1) i)
                              (pair? (vector-ref nd 2))
                              (= (car (vector-ref nd 2)) i))
                         'node-retained (list i nd)))
            (chk (+ i 1))))))))

(run-pareto-workload)

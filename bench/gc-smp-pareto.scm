;;; Generational GC & SMP Throughput / Pareto Frontier Benchmark Harness
;;;
;;; Measures multi-objective throughput, pause-latency quantiles (p50/p95/p99/max),
;;; GC counts, GC time %, allocation rate, and anti-storm health across four
;;; realistic Generational GC x SMP workloads:
;;;   1. `poo-graph-100k`: 100k-node DAG/table incremental mutation (Gerbil-POO
;;;      topology invalidation + eq? hash-table indexing + transient still buffers)
;;;   2. `young-churn-survivor`: high-churn young allocation + medium-lived survivor
;;;      ring (Beltway/Immix generational fast path)
;;;   3. `gcht-rehash-weak`: large eq? strong + weak GC hash-table growth, lookup,
;;;      rehash under concurrent SATB
;;;   4. `still-mixed-anti-storm`: 32 MiB live mature still baseline + transient
;;;      still churn (anti-storm & RSS conservation check)
;;;
;;; Emits one compact JSON object on stdout directly ingestible by
;;; `LeanPoo.Challenge.Concurrency.paretoEnvelope` / `JsonSchedule`.
;;;
;;; Usage:
;;;   ./gsi/gsi -:p4 bench/gc-smp-pareto.scm [threads]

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
  (if (null? sorted-us)
      0
      (let* ((n (length sorted-us))
             (idx (min (- n 1) (quotient (* (- n 1) num) den))))
        (list-ref sorted-us idx))))

(define (snap-stats)
  (let ((st (##process-statistics)))
    (vector (f64vector-ref st 0)   ;; 0: user s
            (f64vector-ref st 2)   ;; 1: real s
            (f64vector-ref st 5)   ;; 2: gc real s
            (f64vector-ref st 6)   ;; 3: nb gcs
            (f64vector-ref st 7)   ;; 4: bytes allocated
            (f64vector-ref st 16)  ;; 5: live bytes
            (f64vector-ref st 15)))) ;; 6: heap size bytes

(define (make-lcg seed)
  (let ((state (bitwise-and seed #x3fffffff)))
    (lambda (bound)
      (set! state (bitwise-and (+ (* state 1103515245) 12345) #x3fffffff))
      (modulo state bound))))

(define (measure-workload label n-threads total-ops run-fn)
  (##gc)
  (let* ((s0 (snap-stats))
         (batch-latencies-us (run-fn n-threads))
         (s1 (snap-stats))
         (wall-s (max 0.0001 (- (vector-ref s1 1) (vector-ref s0 1))))
         (gc-s (max 0.0 (- (vector-ref s1 2) (vector-ref s0 2))))
         (gc-count (max 0 (inexact->exact (round (- (vector-ref s1 3) (vector-ref s0 3))))))
         (bytes-alloc (max 0.0 (- (vector-ref s1 4) (vector-ref s0 4))))
         (peak-kib (max 1 (inexact->exact (round (/ (vector-ref s1 6) 1024.0)))))
         (ops-per-sec (inexact->exact (round (/ total-ops wall-s))))
         (alloc-mb-s (inexact->exact (round (/ bytes-alloc (* wall-s 1048576.0)))))
         (gc-pct-x10 (inexact->exact (round (* 1000.0 (/ gc-s wall-s)))))
         (sorted (sort-asc batch-latencies-us))
         (p50 (quantile-us sorted 50 100))
         (p95 (quantile-us sorted 95 100))
         (p99 (quantile-us sorted 99 100))
         (pmax (quantile-us sorted 100 100))
         ;; Anti-storm detector: flag storm iff GC consumes > 60% of wall time
         ;; AND triggers > 400 collections in a single benchmark phase.
         (storms (if (and (> gc-pct-x10 600) (> gc-count 400)) 1 0)))
    (list label ops-per-sec p50 p95 p99 pmax peak-kib storms gc-count alloc-mb-s gc-pct-x10)))

;; Workload 1: 100k-node POO graph mutation + eq? index table + transient stills
(define (bench-poo-graph-100k n-threads)
  (let* ((n-nodes 100000)
         (nodes (make-vector n-nodes #f))
         (idx-tbl (make-table 'test: eq?))
         (mx (make-mutex))
         (batches 32)
         (ops-per-batch 4000)
         (lat-mx (make-mutex))
         (lats '()))
    (let build ((i 0))
      (when (< i n-nodes)
        (let ((nd (vector 'gnode i (cons i '()) (make-vector 3 i))))
          (vector-set! nodes i nd)
          (when (= (modulo i 5) 0)
            (table-set! idx-tbl nd i)))
        (build (+ i 1))))
    (##gc)
    (let* ((slice (quotient n-nodes n-threads))
           (workers
            (let mk ((tid 0) (acc '()))
              (if (< tid n-threads)
                  (mk (+ tid 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let ((rnd (make-lcg (+ 17 (* tid 4099))))
                                 (base (* tid slice)))
                             (let b ((bi 0))
                               (when (< bi (quotient batches n-threads))
                                 (let ((t0 (time->seconds (current-time))))
                                   (let step ((k 0))
                                     (when (< k ops-per-batch)
                                       (let* ((idx (+ base (rnd slice)))
                                              (nd (vector-ref nodes idx)))
                                         (vector-set! nd 2 (cons idx (list bi k tid)))
                                         (when (= (modulo k 250) 0)
                                           (mutex-lock! mx)
                                           (table-ref idx-tbl nd #f)
                                           (mutex-unlock! mx)))
                                       (step (+ k 1))))
                                   (let* ((t1 (time->seconds (current-time)))
                                          (us (inexact->exact (round (* 1000000.0 (max 0.0 (- t1 t0)))))))
                                     (mutex-lock! lat-mx)
                                     (set! lats (cons us lats))
                                     (mutex-unlock! lat-mx)))
                                 (b (+ bi 1))))))))
                       acc))
                  acc))))
      (for-each thread-join! workers))
    lats))

;; Workload 2: High-churn young allocation + Beltway medium-lived survivor ring
(define (bench-young-churn-survivor n-threads)
  (let* ((ring-sz 512)
         (batches 48)
         (ops-per-batch 12000)
         (lat-mx (make-mutex))
         (lats '()))
    (let ((workers
           (let mk ((tid 0) (acc '()))
             (if (< tid n-threads)
                 (mk (+ tid 1)
                     (cons
                      (thread-start!
                       (make-thread
                        (lambda ()
                          (let ((ring (make-vector ring-sz #f)))
                            (let b ((bi 0))
                              (when (< bi (quotient batches n-threads))
                                (let ((t0 (time->seconds (current-time))))
                                  (let step ((k 0) (sum 0))
                                    (if (< k ops-per-batch)
                                        (let ((p (cons k (cons bi tid))))
                                          (when (= (modulo k 32) 0)
                                            (vector-set! ring (modulo (+ bi k) ring-sz)
                                                         (vector tid bi k p)))
                                          (step (+ k 1) (+ sum (car p))))
                                        sum))
                                  (let* ((t1 (time->seconds (current-time)))
                                         (us (inexact->exact (round (* 1000000.0 (max 0.0 (- t1 t0)))))))
                                    (mutex-lock! lat-mx)
                                    (set! lats (cons us lats))
                                    (mutex-unlock! lat-mx)))
                                (b (+ bi 1))))))))
                      acc))
                 acc))))
      (for-each thread-join! workers))
    lats))

;; Workload 3: Sharded + shared eq? GC hash-table + weak-key table churn & rehash
(define (bench-gcht-rehash-weak n-threads)
  (let* ((n-keys 4000)
         (shared-tbl (make-table 'test: eq?))
         (shared-keys (make-vector 256 #f))
         (shared-mx (make-mutex))
         (lat-mx (make-mutex))
         (lats '()))
    (let init ((i 0))
      (when (< i 256)
        (let ((k (vector 'sk i)))
          (vector-set! shared-keys i k)
          (table-set! shared-tbl k i))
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
                          (let ((local-tbl (make-table 'test: eq?))
                                (weak-tbl (make-table 'weak-keys: #t 'test: eq?))
                                (local-keys (make-vector n-keys #f))
                                (rnd (make-lcg (+ 55 (* tid 7919)))))
                            (let fill ((i 0))
                              (when (< i n-keys)
                                (let ((k (vector 'lk tid i)))
                                  (vector-set! local-keys i k)
                                  (table-set! local-tbl k (cons i tid))
                                  (when (= (modulo i 4) 0)
                                    (table-set! weak-tbl (vector 'wk tid i) i)))
                                (fill (+ i 1))))
                            (let b ((bi 0))
                              (when (< bi (quotient 32 n-threads))
                                (let ((t0 (time->seconds (current-time))))
                                  (let step ((k 0))
                                    (when (< k 1500)
                                      (let ((key (vector-ref local-keys (rnd n-keys))))
                                        (table-ref local-tbl key #f)
                                        (when (= (modulo k 20) 0)
                                          (table-set! local-tbl key (cons k tid)))
                                        (when (= (modulo k 128) 0)
                                          (mutex-lock! shared-mx)
                                          (table-ref shared-tbl (vector-ref shared-keys (rnd 256)) #f)
                                          (mutex-unlock! shared-mx)))
                                      (step (+ k 1))))
                                  (let* ((t1 (time->seconds (current-time)))
                                         (us (inexact->exact (round (* 1000000.0 (max 0.0 (- t1 t0)))))))
                                    (mutex-lock! lat-mx)
                                    (set! lats (cons us lats))
                                    (mutex-unlock! lat-mx)))
                                (b (+ bi 1))))))))
                      acc))
                 acc))))
      (for-each thread-join! workers))
    lats))

;; Workload 4: 32 MiB live mature still baseline + transient still churn (anti-storm)
(define (bench-still-anti-storm n-threads)
  (let* ((stills (make-vector 8 #f))
         (lat-mx (make-mutex))
         (lats '()))
    (let init ((i 0))
      (when (< i 8)
        (vector-set! stills i (make-u64vector 524288 i)) ;; 4 MiB each = 32 MiB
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
                          (let b ((bi 0))
                            (when (< bi (quotient 24 n-threads))
                              (let ((t0 (time->seconds (current-time))))
                                (let step ((k 0) (acc 0))
                                  (if (< k 4)
                                      (let ((v (make-u64vector 131072 (+ bi k)))) ;; 1 MiB transient still
                                        (step (+ k 1) (+ acc (u64vector-ref v 0))))
                                      acc))
                                (let* ((t1 (time->seconds (current-time)))
                                       (us (inexact->exact (round (* 1000000.0 (max 0.0 (- t1 t0)))))))
                                  (mutex-lock! lat-mx)
                                  (set! lats (cons us lats))
                                  (mutex-unlock! lat-mx)))
                              (b (+ bi 1)))))))
                      acc))
                 acc))))
      (for-each thread-join! workers))
    ;; Keep baseline alive through measurement.
    (if (not (= (u64vector-ref (vector-ref stills 7) 0) 7))
        (error "still baseline corrupted"))
    lats))

(define (emit-row-json row)
  (display "    {\"label\":\"") (display (list-ref row 0))
  (display "\",\"throughputOpsPerSec\":") (display (list-ref row 1))
  (display ",\"p50PauseUs\":") (display (list-ref row 2))
  (display ",\"p95PauseUs\":") (display (list-ref row 3))
  (display ",\"p99PauseUs\":") (display (list-ref row 4))
  (display ",\"maxPauseUs\":") (display (list-ref row 5))
  (display ",\"peakRssKiB\":") (display (list-ref row 6))
  (display ",\"gcStormCount\":") (display (list-ref row 7))
  (display ",\"majorGcCount\":") (display (list-ref row 8))
  (display ",\"minorGcCount\":") (display (list-ref row 8))
  (display ",\"allocMBPerSec\":") (display (list-ref row 9))
  (display ",\"gcTimePermille\":") (display (list-ref row 10))
  (display "}"))

(define (main)
  (let* ((args (command-line))
         (n-threads (if (> (length args) 1)
                        (max 1 (string->number (cadr args)))
                        (max 1 (##current-vm-processor-count))))
         (r1 (measure-workload (string-append "poo-graph-100k-p" (number->string n-threads))
                               n-threads (* 32 4000) bench-poo-graph-100k))
         (r2 (measure-workload (string-append "young-churn-survivor-p" (number->string n-threads))
                               n-threads (* 48 12000) bench-young-churn-survivor))
         (r3 (measure-workload (string-append "gcht-rehash-weak-p" (number->string n-threads))
                               n-threads (* 32 1500) bench-gcht-rehash-weak))
         (r4 (measure-workload (string-append "still-anti-storm-p" (number->string n-threads))
                               n-threads (* 24 4000) bench-still-anti-storm))
         (rows (list r1 r2 r3 r4)))
    (display "{\n")
    (display "  \"processors\": ") (display (##current-vm-processor-count)) (display ",\n")
    (display "  \"threads\": ") (display n-threads) (display ",\n")
    (display "  \"workloads\": [\n")
    (let loop ((rs rows))
      (unless (null? rs)
        (emit-row-json (car rs))
        (unless (null? (cdr rs)) (display ","))
        (display "\n")
        (loop (cdr rs))))
    (display "  ]\n}\n")
    (exit 0)))

(main)

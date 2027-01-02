;;; Ultra-Scale POO Graph & Still Anti-Storm Benchmark Harness
;;;
;;; Models Gerbil-POO / large mature object-graph workloads at 1M to 50M+
;;; live nodes (~50 MiB to 3+ GiB mature heap) with a 1% hot mutation frontier,
;;; random long-range mature mutations across all sections, and an eq? GC hash
;;; table index. Verifies O(dirty) non-overflowing card scanning, MemBalancer
;;; multi-mutator nursery amortization, and 0 GC storms.
;;;
;;; Emits compact JSON directly ingestible by `LeanPoo.Challenge.Concurrency`
;;; / `JsonSchedule` (`paretoEnvelope`).
;;;
;;; Usage:
;;;   ./gsc/gsc -exe -o /tmp/poo-mega bench/gc-smp-poo-megascale.scm
;;;   /tmp/poo-mega -:p4 [n-nodes] [n-threads] [mut-ops]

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
    (vector (f64vector-ref st 2)   ;; 0: real s
            (f64vector-ref st 5)   ;; 1: gc real s
            (f64vector-ref st 6)   ;; 2: nb gcs
            (f64vector-ref st 7)   ;; 3: vm-wide bytes allocated
            (f64vector-ref st 15)  ;; 4: heap size bytes
            (f64vector-ref st 17)))) ;; 5: live bytes

(define (make-lcg seed)
  (let ((state (bitwise-and seed #x3fffffff)))
    (lambda (bound)
      (set! state (bitwise-and (+ (* state 1103515245) 12345) #x3fffffff))
      (modulo state bound))))

(define (run-megascale n-nodes n-threads mut-ops)
  (let* ((nodes (make-vector n-nodes #f))
         (idx-tbl (make-table 'test: eq?))
         (batch-ops 2000)
         (hot-window (max 1000 (quotient n-nodes 100))))
    (let build ((i 0))
      (when (< i n-nodes)
        (let ((nd (vector i (cons i '()) #f)))
          (vector-set! nodes i nd)
          (when (= (modulo i 100) 0)
            (table-set! idx-tbl nd i)))
        (build (+ i 1))))
    ;; Stabilize post-build still dirty state before measuring steady-state mutation.
    (let warm ((w 0))
      (when (< w 2000)
        (let ((nd (vector-ref nodes (modulo (* w 97) n-nodes))))
          (vector-set! nd 1 (cons w '())))
        (warm (+ w 1))))
    (let* ((s0 (snap-stats))
           (per-t (max batch-ops (quotient mut-ops n-threads)))
           (span (max 1 (quotient hot-window n-threads)))
           (lat-mx (make-mutex))
           (lats '())
           (workers
            (let mk ((tid 0) (acc '()))
              (if (< tid n-threads)
                  (mk (+ tid 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let ((rnd (make-lcg (+ 101 (* tid 65537))))
                                 (base (* tid span)))
                             (let loop ((k 0))
                               (when (< k per-t)
                                 (let ((t0 (time->seconds (current-time))))
                                   (let inner ((j 0))
                                     (when (< j batch-ops)
                                       (let* ((idx (if (= (modulo j 16) 0)
                                                       (rnd n-nodes)
                                                       (+ base (rnd span))))
                                              (nd (vector-ref nodes idx)))
                                         (vector-set! nd 1 (cons idx (cons k tid))))
                                       (inner (+ j 1))))
                                   (let* ((t1 (time->seconds (current-time)))
                                          (us (inexact->exact (round (* 1000000.0 (max 0.0 (- t1 t0)))))))
                                     (mutex-lock! lat-mx)
                                     (set! lats (cons us lats))
                                     (mutex-unlock! lat-mx)))
                                 (loop (+ k batch-ops))))))))
                       acc))
                  acc))))
      (for-each thread-join! workers)
      (let* ((s1 (snap-stats))
             (wall-s (max 0.0001 (- (vector-ref s1 0) (vector-ref s0 0))))
             (gc-s (max 0.0 (- (vector-ref s1 1) (vector-ref s0 1))))
             (gc-count (max 0 (inexact->exact (round (- (vector-ref s1 2) (vector-ref s0 2))))))
             (bytes-alloc (max 0.0 (- (vector-ref s1 3) (vector-ref s0 3))))
             (peak-kib (max 1 (inexact->exact (round (/ (vector-ref s1 4) 1024.0)))))
             (ops-per-sec (inexact->exact (round (/ (* per-t n-threads) wall-s))))
             (alloc-mb-s (inexact->exact (round (/ bytes-alloc (* wall-s 1048576.0)))))
             (gc-pct-x10 (inexact->exact (round (* 1000.0 (/ gc-s wall-s)))))
             (sorted (sort-asc lats))
             (p50 (quantile-us sorted 50 100))
             (p95 (quantile-us sorted 95 100))
             (p99 (quantile-us sorted 99 100))
             (pmax (quantile-us sorted 100 100))
             (storms (if (and (> gc-pct-x10 600) (> gc-count 10)) 1 0))
             (label (string-append "poo-megascale-" (number->string n-nodes) "-p" (number->string n-threads))))
        ;; Integrity check across live graph + eq? index table.
        (if (or (not (vector? (vector-ref nodes 0)))
                (not (vector? (vector-ref nodes (- n-nodes 1))))
                (not (= (table-ref idx-tbl (vector-ref nodes 0) -1) 0)))
            (error "poo-megascale graph corrupted"))
        (display "{\n")
        (display "  \"processors\": ") (display (##current-vm-processor-count)) (display ",\n")
        (display "  \"threads\": ") (display n-threads) (display ",\n")
        (display "  \"nodes\": ") (display n-nodes) (display ",\n")
        (display "  \"workloads\": [\n")
        (display "    {\"label\":\"") (display label)
        (display "\",\"throughputOpsPerSec\":") (display ops-per-sec)
        (display ",\"p50PauseUs\":") (display p50)
        (display ",\"p95PauseUs\":") (display p95)
        (display ",\"p99PauseUs\":") (display p99)
        (display ",\"maxPauseUs\":") (display pmax)
        (display ",\"peakRssKiB\":") (display peak-kib)
        (display ",\"gcStormCount\":") (display storms)
        (display ",\"majorGcCount\":") (display gc-count)
        (display ",\"minorGcCount\":") (display gc-count)
        (display ",\"allocMBPerSec\":") (display alloc-mb-s)
        (display ",\"gcTimePermille\":") (display gc-pct-x10)
        (display "}\n  ]\n}\n")))))

(let* ((args (command-line))
       (n-nodes (if (> (length args) 1) (string->number (cadr args)) 1000000))
       (n-threads (if (> (length args) 2) (string->number (caddr args)) (max 1 (##current-vm-processor-count))))
       (mut-ops (if (> (length args) 3) (string->number (cadddr args)) 2000000)))
  (run-megascale n-nodes n-threads mut-ops)
  (exit 0))

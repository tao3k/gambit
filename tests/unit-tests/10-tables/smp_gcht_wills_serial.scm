(include "#.scm")

;;; Concurrent GC-keyed hash-table rehash/cursor pinning, multi-core will
;;; finalization, and concurrent object->serial-number assignment under SMP.

;; 1. Concurrent eq? hash-table readers + table-for-each cursors racing GC key moves & rehash
(define (test-concurrent-gcht-rehash-and-cursors)
  (let* ((tbl (make-table test: eq?))
         (stop? (vector #f))
         (read-ok (vector #t))
         (sentinel-keys (map (lambda (i) (cons 'pinned i)) '(1 2 3 4 5 6 7 8)))
         (extra-keys
          (let mk ((i 0) (acc '()))
            (if (< i 200)
                (mk (+ i 1) (cons (vector 'k i) acc))
                acc))))
    (for-each (lambda (k) (table-set! tbl k (cdr k))) sentinel-keys)
    (for-each (lambda (k) (table-set! tbl k (vector-ref k 1))) extra-keys)
    (let* ((expected-count (+ (length sentinel-keys) (length extra-keys)))
           (gc-churners
            (map (lambda (_)
                   (thread-start!
                    (make-thread
                     (lambda ()
                       (let loop ((i 0))
                         (if (< i 40)
                             (begin
                               ;; Allocate temporary garbage and trigger GC to move eq? keys
                               (let alloc ((j 0) (acc '()))
                                 (if (< j 150)
                                     (alloc (+ j 1) (cons (make-vector 16 j) acc))
                                     acc))
                               (##gc)
                               (thread-yield!)
                               (loop (+ i 1)))))))))
                 '(1 2)))
           (readers
            (map (lambda (_)
                   (thread-start!
                    (make-thread
                     (lambda ()
                       (let loop ()
                         (if (not (##vector-ref-acquire stop? 0))
                             (begin
                               (let ((cnt 0))
                                 (table-for-each
                                  (lambda (k v)
                                    (set! cnt (+ cnt 1)))
                                  tbl)
                                 (if (not (= cnt expected-count))
                                     (##vector-cas! read-ok 0 #f #t)))
                               (for-each
                                (lambda (k)
                                  (if (not (equal? (cdr k) (table-ref tbl k #f)))
                                      (##vector-cas! read-ok 0 #f #t)))
                                sentinel-keys)
                               (thread-yield!)
                               (loop))))))))
                 '(1 2 3 4))))
      (for-each thread-join! gc-churners)
      (##vector-cas! stop? 0 #t #f)
      (for-each thread-join! readers)
      (test-assert (##vector-ref-acquire read-ok 0))
      (for-each (lambda (k) (test-equal (cdr k) (table-ref tbl k #f))) sentinel-keys))))

(test-concurrent-gcht-rehash-and-cursors)

;; 2. Multi-core will creation & finalization under GC pressure
(define (test-multicore-will-finalization)
  (let* ((n-workers 4)
         (per-worker 50)
         (total (* n-workers per-worker))
         (finalized 0)
         (fin-m (make-mutex))
         (workers
          (map (lambda (w)
                 (thread-start!
                  (make-thread
                   (lambda ()
                     (let loop ((i 0))
                       (if (< i per-worker)
                           (let ((obj (vector 'will-target w i)))
                             (make-will
                              obj
                              (lambda (_)
                                (mutex-lock! fin-m)
                                (set! finalized (+ finalized 1))
                                (mutex-unlock! fin-m)))
                             (loop (+ i 1)))))))))
               '(1 2 3 4))))
    (for-each thread-join! workers)
    ;; Trigger several GCs and yields so all processor will queues drain
    (let gc-loop ((i 0))
      (let ((cur (begin (mutex-lock! fin-m)
                        (let ((v finalized)) (mutex-unlock! fin-m) v))))
        (if (and (< i 25) (< cur total))
            (begin
              (##gc)
              (thread-sleep! 0.01)
              (gc-loop (+ i 1))))))
    (test-equal total (begin (mutex-lock! fin-m)
                             (let ((v finalized)) (mutex-unlock! fin-m) v)))))

(test-multicore-will-finalization)

;; 2b. Will action escaping via outer call/cc must unwind finalization guard
(define (test-will-callcc-escape-unwinds-guard)
  (let* ((second-ran #f)
         (keep-will1 #f)
         (keep-will2 #f)
         (arm (lambda (setter action)
                (let ((obj (vector 'will-escape-target)))
                  (setter (make-will obj action)))))
         (escaped
          (call/cc
           (lambda (escape)
             (arm (lambda (w) (set! keep-will1 w))
                  (lambda (_) (escape 'escaped)))
             (let gc-loop ((i 0))
               (if (< i 20)
                   (begin
                     (##gc)
                     (thread-sleep! 0.005)
                     (gc-loop (+ i 1)))))
             'not-escaped))))
    (test-eq 'escaped escaped)
    (test-assert (not (##memq (current-thread)
                              (##vector-ref ##gc-finalizing-threads 0))))
    (arm (lambda (w) (set! keep-will2 w))
         (lambda (_) (set! second-ran #t)))
    (let gc-loop ((i 0))
      (if (and (< i 20) (not second-ran))
          (begin
            (##gc)
            (thread-sleep! 0.005)
            (gc-loop (+ i 1)))))
    (test-assert second-ran)
    (test-assert (and keep-will1 keep-will2 #t))
    (test-assert (not (##memq (current-thread)
                              (##vector-ref ##gc-finalizing-threads 0))))))

(test-will-callcc-escape-unwinds-guard)

;; 3. Concurrent object->serial-number / serial-number->object consistency
(define (test-concurrent-serial-numbers)
  (let* ((shared-objs (list->vector (map (lambda (i) (vector 'shared i)) '(0 1 2 3 4 5 6 7))))
         (n-threads 6)
         (shared-results (make-vector n-threads #f))
         (private-results (make-vector n-threads #f))
         (workers
          (let mk ((t 0) (acc '()))
            (if (< t n-threads)
                (mk (+ t 1)
                    (cons
                     (thread-start!
                      (make-thread
                       (lambda ()
                         (let ((s-sns
                                (let sloop ((i 0) (out '()))
                                  (if (< i (vector-length shared-objs))
                                      (sloop (+ i 1)
                                             (cons (object->serial-number
                                                    (vector-ref shared-objs i))
                                                   out))
                                      (reverse out))))
                               (p-pairs
                                (let ploop ((i 0) (out '()))
                                  (if (< i 60)
                                      (let* ((o (cons t i))
                                             (sn (object->serial-number o)))
                                        (ploop (+ i 1) (cons (cons o sn) out)))
                                      out))))
                           (vector-set! shared-results t s-sns)
                           (vector-set! private-results t p-pairs)))))
                     acc))
                acc))))
    (for-each thread-join! workers)
    ;; Every thread must observe the EXACT same serial numbers for shared objects
    (let ((ref (vector-ref shared-results 0)))
      (let chk ((t 1))
        (if (< t n-threads)
            (begin
              (test-equal ref (vector-ref shared-results t))
              (chk (+ t 1))))))
    ;; All private object serial numbers must be unique and round-trip cleanly
    (let ((seen (make-table)))
      (let chk ((t 0))
        (if (< t n-threads)
            (begin
              (for-each
               (lambda (pair)
                 (let ((o (car pair))
                       (sn (cdr pair)))
                   (test-assert (not (table-ref seen sn #f)))
                   (table-set! seen sn o)
                   (test-eq o (serial-number->object sn))))
               (vector-ref private-results t))
              (chk (+ t 1))))))))

(test-concurrent-serial-numbers)

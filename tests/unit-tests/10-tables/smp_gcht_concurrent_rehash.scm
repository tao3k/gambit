(include "#.scm")

;; Concurrent GC-keyed hash-table lookup/rehash and multi-core will
;; finalization under SMP GC pressure.

;; 1. Concurrent eq? hash-table readers racing GC key moves and in-situ rehash.
(define (test-concurrent-gcht-rehash)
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
    (let* ((gc-churners
            (map (lambda (_)
                   (thread-start!
                    (make-thread
                     (lambda ()
                       (let loop ((i 0))
                         (when (< i 40)
                           (let alloc ((j 0) (acc '()))
                             (if (< j 150)
                                 (alloc (+ j 1) (cons (make-vector 16 j) acc))
                                 acc))
                           (##gc)
                           (thread-yield!)
                           (loop (+ i 1))))))))
                 '(1 2)))
           (readers
            (map (lambda (_)
                   (thread-start!
                    (make-thread
                     (lambda ()
                       (let loop ()
                         (when (not (##vector-ref-acquire stop? 0))
                           (for-each
                            (lambda (k)
                              (when (not (equal? (cdr k) (table-ref tbl k #f)))
                                (##vector-cas! read-ok 0 #f #t)))
                            sentinel-keys)
                           (for-each
                            (lambda (k)
                              (when (not (equal? (vector-ref k 1) (table-ref tbl k #f)))
                                (##vector-cas! read-ok 0 #f #t)))
                            extra-keys)
                           (thread-yield!)
                           (loop)))))))
                 '(1 2 3 4))))
      (for-each thread-join! gc-churners)
      (##vector-cas! stop? 0 #t #f)
      (for-each thread-join! readers)
      (test-assert (##vector-ref-acquire read-ok 0))
      (for-each (lambda (k) (test-equal (cdr k) (table-ref tbl k #f))) sentinel-keys))))

(test-concurrent-gcht-rehash)

;; 2. Multi-core will creation and finalization under GC pressure.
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
                       (when (< i per-worker)
                         (let ((obj (vector 'will-target w i)))
                           (make-will
                            obj
                            (lambda (_)
                              (mutex-lock! fin-m)
                              (set! finalized (+ finalized 1))
                              (mutex-unlock! fin-m)))
                           (loop (+ i 1)))))
                     ;; Trigger GC on each worker's processor to drain its local will queue.
                     (##gc)
                     (thread-yield!)))))
               '(1 2 3 4))))
    (for-each thread-join! workers)
    (let gc-loop ((i 0))
      (let ((cur (begin (mutex-lock! fin-m)
                        (let ((v finalized)) (mutex-unlock! fin-m) v))))
        (when (and (< i 25) (< cur total))
          (##gc)
          (thread-sleep! 0.01)
          (gc-loop (+ i 1)))))
    (test-equal total (begin (mutex-lock! fin-m)
                             (let ((v finalized)) (mutex-unlock! fin-m) v)))))

(test-multicore-will-finalization)

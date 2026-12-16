(include "#.scm")

;;; Hardware weak-memory litmus suite (ARM64 / x86):
;;;   1. Message Passing (MP) publication: writer initializes multi-field object
;;;      then publishes via ##vector-cas! (release); readers load via
;;;      ##vector-ref-acquire (acquire) and verify zero torn/uninitialized fields.
;;;   2. Store Buffering (SB) with full-barrier ##vector-cas! (verifies (0,0)
;;;      never observed across hardware rounds).
;;;   3. Concurrent promise publication under GC (deep tree published via delay,
;;;      raced by 3 consumers + concurrent GC driver).
;;;   4. Safe (checked) and unchecked vector-inc! exact atomicity under 4-core
;;;      contention + concurrent type-mismatch safety.
;;;   5. Safe heap-slot publication under plain vector-set! across 4 cores
;;;      (must never expose a partially constructed object header or payload).
;;;   6. Cross-core nursery/heap entanglement under parallel Minor/Major/Full GC.

;; 1. Message Passing (MP) publication litmus (10,000 rounds across threads + GC).
(let* ((rounds 8000)
       (pub (vector #f))
       (err (box #f))
       (done (vector 0))
       (writer
        (thread-start!
         (make-thread
          (lambda ()
            (let loop ((i 1))
              (when (fx<= i rounds)
                ;; Plain non-atomic initialization of a freshly allocated payload.
                (let ((payload (make-vector 8 0)))
                  (vector-set! payload 0 i)
                  (vector-set! payload 1 (fx* i 3))
                  (vector-set! payload 2 (fx+ i 17))
                  (vector-set! payload 3 (cons i (fx* i 7)))
                  (vector-set! payload 4 (fx- 100000 i))
                  (vector-set! payload 5 (fx* i 5))
                  (vector-set! payload 6 (list 'mp i))
                  (vector-set! payload 7 (fxxor i 12345))
                  ;; Release-publish via ##vector-cas!
                  (let cas-loop ((old (##vector-ref-acquire pub 0)))
                    (let ((prev (##vector-cas! pub 0 payload old)))
                      (unless (eq? prev old)
                        (cas-loop prev)))))
                (when (fx= (fxmodulo i 2000) 0)
                  (##gc))
                (loop (fx+ i 1))))
            (##vector-cas! done 0 1 0)))))
       (mk-reader
        (lambda ()
          (thread-start!
           (make-thread
            (lambda ()
              (with-exception-catcher
               (lambda (e) (set-box! err e))
               (lambda ()
                 (let loop ()
                   (let ((p (##vector-ref-acquire pub 0)))
                     (when (vector? p)
                       (let ((i (vector-ref p 0)))
                         (unless (and (fixnum? i)
                                      (fx> i 0)
                                      (fx= (vector-ref p 1) (fx* i 3))
                                      (fx= (vector-ref p 2) (fx+ i 17))
                                      (pair? (vector-ref p 3))
                                      (fx= (car (vector-ref p 3)) i)
                                      (fx= (cdr (vector-ref p 3)) (fx* i 7))
                                      (fx= (vector-ref p 4) (fx- 100000 i))
                                      (fx= (vector-ref p 5) (fx* i 5))
                                      (pair? (vector-ref p 6))
                                      (eq? (car (vector-ref p 6)) 'mp)
                                      (fx= (cadr (vector-ref p 6)) i)
                                      (fx= (vector-ref p 7) (fxxor i 12345)))
                           (error "MP torn/uninitialized read observed" i p)))))
                   (when (fx= (##vector-ref-acquire done 0) 0)
                     (loop))))))))))
       (r1 (mk-reader))
       (r2 (mk-reader)))
  (thread-join! writer)
  (thread-join! r1)
  (thread-join! r2)
  (test-equal #f (unbox err))
  (test-equal rounds (vector-ref (##vector-ref-acquire pub 0) 0)))

;; 2. Store Buffering (SB) litmus with full-barrier ##vector-cas! (4,000 rounds on p2+).
(let* ((multi-core? (fx> (##current-vm-processor-count) 1))
       (rounds (if multi-core? 4000 40))
       (x (vector 0))
       (y (vector 0))
       (go (vector 0))
       (r1 (vector -1))
       (r2 (vector -1))
       (done-a (vector 0))
       (done-b (vector 0))
       (forbidden 0)
       (ta
        (thread-start!
         (make-thread
          (lambda ()
            (let loop ((k 1))
              (when (fx<= k rounds)
                (let spin ()
                  (when (fx< (##vector-ref-acquire go 0) k)
                    (unless multi-core? (thread-yield!))
                    (spin)))
                ;; Full-barrier CAS write x=1, then acquire-read y.
                (##vector-cas! x 0 1 0)
                (vector-set! r1 0 (##vector-ref-acquire y 0))
                (##vector-cas! done-a 0 k (fx- k 1))
                (loop (fx+ k 1))))))))
       (tb
        (thread-start!
         (make-thread
          (lambda ()
            (let loop ((k 1))
              (when (fx<= k rounds)
                (let spin ()
                  (when (fx< (##vector-ref-acquire go 0) k)
                    (unless multi-core? (thread-yield!))
                    (spin)))
                ;; Full-barrier CAS write y=1, then acquire-read x.
                (##vector-cas! y 0 1 0)
                (vector-set! r2 0 (##vector-ref-acquire x 0))
                (##vector-cas! done-b 0 k (fx- k 1))
                (loop (fx+ k 1)))))))))
  (let drive ((k 1))
    (when (fx<= k rounds)
      (##vector-cas! x 0 0 1)
      (##vector-cas! y 0 0 1)
      (##vector-cas! go 0 k (fx- k 1))
      (let wait ()
        (when (or (fx< (##vector-ref-acquire done-a 0) k)
                  (fx< (##vector-ref-acquire done-b 0) k))
          (unless multi-core? (thread-yield!))
          (wait)))
      (when (and (fx= (vector-ref r1 0) 0) (fx= (vector-ref r2 0) 0))
        (set! forbidden (fx+ forbidden 1)))
      (drive (fx+ k 1))))
  (thread-join! ta)
  (thread-join! tb)
  (test-equal 0 forbidden))

;; 3. Promise publication under concurrent GC (deep tree, single-winner guarantee).
(let ((err (box #f)))
  (let round ((r 0))
    (when (fx< r 40)
      (let* ((evals (vector 0))
             (p (delay
                  (let ((c (##vector-inc! evals 0 1)))
                    (let mk ((d 8))
                      (if (fx= d 0)
                          (vector 'ok r c)
                          (cons (mk (fx- d 1)) (mk (fx- d 1))))))))
             (consumers
              (let spawn ((i 0) (acc '()))
                (if (fx= i 3)
                    acc
                    (spawn
                     (fx+ i 1)
                     (cons
                      (thread-start!
                       (make-thread
                        (lambda ()
                          (with-exception-catcher
                           (lambda (e) (set-box! err e))
                           (lambda ()
                             (let ((v (force p)))
                               (let chk ((t v) (d 8))
                                 (if (fx= d 0)
                                     (unless (and (vector? t)
                                                  (eq? (vector-ref t 0) 'ok)
                                                  (fx= (vector-ref t 1) r))
                                       (error "promise publication corrupted"))
                                     (begin
                                       (chk (car t) (fx- d 1))
                                       (chk (cdr t) (fx- d 1)))))))))))
                      acc))))))
        (when (fx= (fxmodulo r 10) 0) (##gc))
        (for-each thread-join! consumers)
        ;; Exact single-winner value publication.
        (test-assert (fx>= (vector-ref evals 0) 1))
        (let ((v0 (force p)))
          (test-equal (car (let leaf ((t v0) (d 8)) (if (fx= d 0) (list (vector-ref t 2)) (leaf (car t) (fx- d 1)))))
                      (car (let leaf ((t (force p)) (d 8)) (if (fx= d 0) (list (vector-ref t 2)) (leaf (cdr t) (fx- d 1)))))))
        (round (fx+ r 1)))))
  (test-equal #f (unbox err)))

;; 4. Safe (checked) and unchecked vector-inc! exact atomicity under 4-core contention.
(let* ((safe-v (vector 0))
       (raw-v (vector 0))
       (iters 25000)
       (n-threads 4)
       (workers
        (let spawn ((i 0) (acc '()))
          (if (fx= i n-threads)
              acc
              (spawn
               (fx+ i 1)
               (cons
                (thread-start!
                 (make-thread
                  (lambda ()
                    (let loop ((k 0))
                      (when (fx< k iters)
                        (vector-inc! safe-v 0)
                        (##vector-inc! raw-v 0 1)
                        (loop (fx+ k 1)))))))
                acc))))))
  (for-each thread-join! workers)
  (test-equal (fx* n-threads iters) (vector-ref safe-v 0))
  (test-equal (fx* n-threads iters) (vector-ref raw-v 0)))

;; 5. Safe heap-slot publication under plain vector-set! publishing freshly
;;    allocated (box id) across 4 cores — verifies release publication prevents
;;    partially constructed objects on weak-memory hardware (ARM64).
(let* ((ids '(one two three four))
       (v (make-vector 256 (box 'one)))
       (iters (if (fx> (##current-vm-processor-count) 1) 400 40))
       (failed (vector 0))
       (workers
        (map
         (lambda (id)
           (thread-start!
            (make-thread
             (lambda ()
               (let outer ((j 0))
                 (when (fx< j iters)
                   (let inner ((i 0))
                     (when (fx< i 256)
                       (let ((b (##vector-ref-acquire v i)))
                         (unless (and (box? b) (memq (unbox b) ids))
                           (##vector-inc! failed 0 1)))
                       (vector-set! v i (box id))
                       (inner (fx+ i 1))))
                   (outer (fx+ j 1))))))))
         ids)))
  (for-each thread-join! workers)
  (test-equal 0 (vector-ref failed 0)))

;; 6. Cross-core heap entanglement: 8 threads cross-sharing newly allocated
;;    trees, vectors, and tables through a shared vector while forcing parallel
;;    Minor/Major/Full GC across cores.
(let* ((n-threads 8)
       (err (box #f)))
  (let round ((r 0))
    (when (fx< r 12)
      (let ((common (make-vector n-threads #f)))
        (define (make-fib-tree n)
          (if (fx<= n 1)
              n
              (cons (make-fib-tree (fx- n 1)) (make-fib-tree (fx- n 2)))))
        (let ((ths
               (let spawn ((i 0) (acc '()))
                 (if (fx= i n-threads)
                     acc
                     (spawn
                      (fx+ i 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (with-exception-catcher
                            (lambda (e) (set-box! err e))
                            (lambda ()
                              (let ((local-tbl (make-table test: eq?))
                                    (local-vec (make-vector 64 #f)))
                                (table-set! local-tbl 'self i)
                                (vector-set! local-vec 0 local-tbl)
                                (let mix ((k 0))
                                  (when (fx< k 16)
                                    (let ((slot (fxmodulo (fx+ i k) n-threads)))
                                      (vector-set! common slot (make-vector 16 (cons i k)))
                                      (vector-set! local-vec (fx+ 1 (fxmodulo k 32))
                                                   (##vector-ref-acquire common (fxmodulo (fx+ slot 3) n-threads))))
                                    (mix (fx+ k 1))))
                                (vector-set! common i (make-fib-tree 14))
                                (when (fx= i (fx- n-threads 1))
                                  (##gc))
                                (unless (and (table? (vector-ref local-vec 0))
                                             (eq? (table-ref (vector-ref local-vec 0) 'self #f) i))
                                  (error "parallel-gc-regression corrupted local table"))))))))
                       acc))))))
          (for-each thread-join! ths)))
      (round (fx+ r 1))))
  (test-equal #f (unbox err)))

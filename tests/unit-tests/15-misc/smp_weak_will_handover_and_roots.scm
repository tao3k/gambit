(include "#.scm")

;;; Parallel will/finaliser handover across thread exit & VM shrink,
;;; concurrent weak-key/weak-value/weak-both tables under SATB Remark/Rehash,
;;; and parallel large still/RC root churn under Full Immix GC.

(define (make-tree d v)
  (if (fx= d 0)
      (vector 'leaf v)
      (let ((d1 (fx- d 1)))
        (cons (make-tree d1 v) (make-tree d1 (fx+ v 1))))))

(define (check-tree t d)
  (if (fx= d 0)
      (and (vector? t) (eq? (vector-ref t 0) 'leaf))
      (and (pair? t)
           (check-tree (car t) (fx- d 1))
           (check-tree (cdr t) (fx- d 1)))))

;; 1. Finaliser handover across exiting worker threads AND online VM shrink (##cvmr).
(let* ((orig-n (##current-vm-processor-count))
       (created (vector 0))
       (fired (vector 0))
       (bad (vector 0))
       (n-threads 4)
       (per-thread 80))
  (let loop-round ((r 0))
    (when (fx< r 3)
      (when (fx>= orig-n 2)
        (##thread-migrate-to! 0)
        (##current-vm-resize ##startup-processor! (fx+ orig-n 1)))
      (let ((workers
             (let spawn ((i 0) (acc '()))
               (if (fx= i n-threads)
                   acc
                   (spawn
                    (fx+ i 1)
                    (cons
                     (thread-start!
                      (make-thread
                       (lambda ()
                         (let alloc ((k 0))
                           (when (fx< k per-thread)
                             (let ((tr (make-tree 5 k)))
                               (make-will
                                tr
                                (lambda (obj)
                                  (unless (check-tree obj 5)
                                    (##vector-inc! bad 0 1))
                                  (##vector-inc! fired 0 1)))
                               (##vector-inc! created 0 1))
                             (alloc (fx+ k 1)))))))
                     acc))))))
        (for-each thread-join! workers))
      ;; Shrink back while wills registered on the extra processor are still pending!
      (when (fx>= orig-n 2)
        (let shrink ((t 0))
          (when (and (fx< t 20) (not (fx= (##current-vm-processor-count) orig-n)))
            (##thread-migrate-to! 0)
            (##current-vm-resize ##startup-processor! orig-n)
            (unless (fx= (##current-vm-processor-count) orig-n)
              (thread-sleep! 0.01)
              (shrink (fx+ t 1))))))
      (loop-round (fx+ r 1))))
  ;; Drain all pending wills via explicit full GCs (never lose a will on shrink!).
  (let drain ((k 0))
    (when (and (fx< k 20) (fx< (vector-ref fired 0) (vector-ref created 0)))
      (##gc)
      (thread-sleep! 0.005)
      (drain (fx+ k 1))))
  (test-equal 0 (vector-ref bad 0))
  (test-equal (vector-ref created 0) (vector-ref fired 0))
  (test-equal orig-n (##current-vm-processor-count)))

;; 2. Concurrent weak-key / weak-value / weak-both tables + concurrent SATB Remark & rehash.
;;    Gambit tables are single-writer (table-resize! replaces gcht), so synchronize
;;    table writes with a per-table mutex while hammering concurrent SATB Major GC,
;;    rehash, and parallel per-thread weak tables simultaneously.
(let* ((wk (make-table test: eq? weak-keys: #t))
       (wv (make-table test: eq? weak-values: #t))
       (wb (make-table test: eq? weak-keys: #t weak-values: #t))
       (tbl-mu (make-mutex 'weak-tbl-mu))
       (pinned-keys (make-vector 64 #f))
       (pinned-vals (make-vector 64 #f))
       (err (box #f)))
  (let init ((i 0))
    (when (fx< i 64)
      (let ((k (vector 'pin-k i))
            (v (vector 'pin-v i)))
        (vector-set! pinned-keys i k)
        (vector-set! pinned-vals i v)
        (table-set! wk k v)
        (table-set! wv i v)
        (table-set! wb k v))
      (init (fx+ i 1))))
  (##gc)
  (let* ((mk-worker
          (lambda (id)
            (thread-start!
             (make-thread
              (lambda ()
                (with-exception-catcher
                 (lambda (e) (set-box! err e))
                 (lambda ()
                   (let ((local-wk (make-table test: eq? weak-keys: #t)))
                     (let loop ((j 0))
                       (when (fx< j 400)
                         (let ((dk (vector 'dead-k id j))
                               (dv (vector 'dead-v id j))
                               (slot (fxmodulo j 64)))
                           (table-set! local-wk dk dv)
                           (mutex-lock! tbl-mu)
                           (table-set! wk dk dv)
                           (table-set! wv (fx+ 1000 (fx+ (fx* id 1000) j)) dv)
                           (table-set! wb dk dv)
                           (let ((rk (table-ref wk (vector-ref pinned-keys slot) #f))
                                 (rv (table-ref wv slot #f))
                                 (rb (table-ref wb (vector-ref pinned-keys slot) #f)))
                             (mutex-unlock! tbl-mu)
                             (unless (eq? rk (vector-ref pinned-vals slot))
                               (error "weak-key pinned entry corrupted"))
                             (unless (eq? rv (vector-ref pinned-vals slot))
                               (error "weak-value pinned entry corrupted"))
                             (unless (eq? rb (vector-ref pinned-vals slot))
                               (error "weak-both pinned entry corrupted"))))
                         (loop (fx+ j 1))))))))))))
         (gc-driver
          (thread-start!
           (make-thread
            (lambda ()
              (let loop ((g 0))
                (when (fx< g 25)
                  (let ((tmp (make-vector 128 #f)))
                    (let f ((k 0))
                      (when (fx< k 128)
                        (vector-set! tmp k (make-u8vector 2048 (fxmodulo k 251)))
                        (f (fx+ k 1)))))
                  (when (fx= (fxmodulo g 5) 0) (##gc))
                  (thread-yield!)
                  (loop (fx+ g 1))))))))
         (ws (list (mk-worker 0) (mk-worker 1) (mk-worker 2))))
    (for-each thread-join! ws)
    (thread-join! gc-driver))
  (test-equal #f (unbox err))
  ;; Two explicit full GCs clear all ephemeral dead entries while retaining all 64 pinned.
  (##gc)
  (##gc)
  (test-equal 64 (table-length wk))
  (test-equal 64 (table-length wv))
  (test-equal 64 (table-length wb))
  ;; Keep pinned-keys / pinned-vals live past the GCs under optimizing gsc liveness.
  (test-equal 64 (vector-length pinned-keys))
  (test-equal 64 (vector-length pinned-vals)))

;; 3. Parallel large still-object (pointer-bearing + leaf) root churn × Full Immix GC.
(let* ((err (box #f))
       (n-workers 4)
       (workers
        (let spawn ((w 0) (acc '()))
          (if (fx= w n-workers)
              acc
              (spawn
               (fx+ w 1)
               (cons
                (thread-start!
                 (make-thread
                  (lambda ()
                    (with-exception-catcher
                     (lambda (e) (set-box! err e))
                     (lambda ()
                       (let ((hold (make-vector 12 #f)))
                         (let loop ((i 0))
                           (when (fx< i 80)
                             (let ((sv (make-vector 2048 w))
                                   (lv (make-u8vector 16384 (fxmodulo (fx+ w i) 251))))
                               (vector-set! sv 0 (list 'still-head w i))
                               (vector-set! sv 2047 (cons w i))
                               (vector-set! hold (fxmodulo i 12) (cons sv lv))
                               (when (fx= (fxmodulo i 20) 0)
                                 (##gc))
                               (let ((prev (vector-ref hold (fxmodulo i 12))))
                                 (unless (and (equal? (vector-ref (car prev) 0) (list 'still-head w i))
                                              (equal? (vector-ref (car prev) 2047) (cons w i))
                                              (fx= (u8vector-ref (cdr prev) 0) (fxmodulo (fx+ w i) 251))
                                              (fx= (u8vector-ref (cdr prev) 16383) (fxmodulo (fx+ w i) 251)))
                                   (error "still root corrupted"))))
                             (loop (fx+ i 1))))))))))
                acc))))))
  (for-each thread-join! workers)
  (##gc)
  (test-equal #f (unbox err)))

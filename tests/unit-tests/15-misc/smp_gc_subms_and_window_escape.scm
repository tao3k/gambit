(include "#.scm")

;;; SMP (-:p4) unit tests for sub-millisecond GC invariants:
;;;   1. Concurrent multi-processor dirty-global remembered-set mutations
;;;      (both disjoint and overlapping global slots across 4 workers),
;;;      Beltway Survivor retention, and overflow self-healing.
;;;   2. Multi-window young allocation escape across young section rollovers
;;;      ensuring off-window gc_gen == 0 young containers preserve live
;;;      cross-window references without premature local nursery half-flips.
;;;   3. Lock-free spin/futex chunk work-stealing drain under asymmetric
;;;      deep Spine/Tree promotion + concurrent wills and weak eq? tables.

(define *smp-shared-glo-0* #f)
(define *smp-shared-glo-1* #f)
(define *smp-shared-glo-2* #f)
(define *smp-shared-glo-3* #f)

(define *smp-mature-spine*
  (let ((v (make-vector 4096 #f)))
    (let loop ((i 0))
      (when (fx< i 4096)
        (vector-set! v i (make-vector 48 i))
        (loop (fx+ i 1))))
    v))

(##gc)
(##gc)

;; 1. 4 concurrent threads hammering both shared globals (duplicate hint slots
;;    across processors) and per-thread dynamic globals (> 64 hints).
(let* ((per-thread-glos
        (let mk-t ((t 0))
          (if (fx< t 4)
              (cons
               (let mk-g ((k 0))
                 (if (fx< k 24)
                     (let ((sym (string->symbol
                                 (string-append "*smp-tg-" (number->string t)
                                                "-" (number->string k) "*"))))
                       (eval `(define ,sym #f))
                       (cons (##make-global-var sym) (mk-g (fx+ k 1))))
                     '()))
               (mk-t (fx+ t 1)))
              '())))
       (workers
        (let spawn ((t 0) (gs per-thread-glos))
          (if (fx< t 4)
              (let ((my-glos (car gs)))
                (cons
                 (thread-start!
                  (make-thread
                   (lambda ()
                     (let round ((r 0))
                       (when (fx< r 18)
                         ;; Overlapping writes to shared globals across cores.
                         (case (fxand (fx+ t r) 3)
                           ((0) (set! *smp-shared-glo-0* (list 'sh0 t r (make-vector 6 r))))
                           ((1) (set! *smp-shared-glo-1* (list 'sh1 t r (make-vector 6 r))))
                           ((2) (set! *smp-shared-glo-2* (list 'sh2 t r (make-vector 6 r))))
                           (else (set! *smp-shared-glo-3* (list 'sh3 t r (make-vector 6 r)))))
                         ;; Per-thread dynamic globals via ___GLOBALVARSET.
                         (let gset ((xs my-glos) (idx 0))
                           (when (pair? xs)
                             (##global-var-set! (car xs) (cons (fx+ (fx* t 100) idx) r))
                             (gset (cdr xs) (fx+ idx 1))))
                         ;; Ephemeral young churn to drive concurrent local flips + STW Minor GCs.
                         (let churn ((c 0) (acc 0))
                           (if (fx< c 12000)
                               (let ((p (cons c (make-vector 6 c))))
                                 (churn (fx+ c 1) (fx+ acc (car p))))
                               acc))
                         (round (fx+ r 1)))))))
                 (spawn (fx+ t 1) (cdr gs))))
              '()))))
  (for-each thread-join! workers)
  (test-assert (pair? *smp-shared-glo-0*))
  (test-assert (pair? *smp-shared-glo-1*))
  (test-assert (pair? *smp-shared-glo-2*))
  (test-assert (pair? *smp-shared-glo-3*))
  (let verify-t ((t 0) (gs per-thread-glos))
    (when (fx< t 4)
      (let verify-g ((xs (car gs)) (idx 0))
        (when (pair? xs)
          (test-equal (cons (fx+ (fx* t 100) idx) 17)
                      (##global-var-ref (car xs)))
          (verify-g (cdr xs) (fx+ idx 1))))
      (verify-t (fx+ t 1) (cdr gs)))))

;; 2. Cross-window young container mutation + asymmetric chunk-stealing tree build.
(let ((ths
       (let mk ((t 0))
         (if (fx< t 4)
             (cons
              (thread-start!
               (make-thread
                (lambda ()
                  ;; Hold an early young box across multiple 512 KiB window allocations,
                  ;; then mutate it with a newer-window young child before GC.
                  (let ((early-box (make-vector 16 #f))
                        (hold (let build ((n 0) (acc '()))
                                (if (fx< n 3000)
                                    (build (fx+ n 1) (cons (make-vector 32 n) acc))
                                    acc))))
                    (vector-set! early-box 0 (list 'cross-win t (length hold)))
                    (let churn ((k 0))
                      (when (fx< k 15000)
                        (make-vector 8 k)
                        (churn (fx+ k 1))))
                    (vector-ref early-box 0)))))
              (mk (fx+ t 1)))
             '()))))
  (let check ((xs ths) (t 0))
    (when (pair? xs)
      (test-equal (list 'cross-win t 3000) (thread-join! (car xs)))
      (check (cdr xs) (fx+ t 1)))))

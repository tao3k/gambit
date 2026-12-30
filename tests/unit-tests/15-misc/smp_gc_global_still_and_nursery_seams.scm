(include "#.scm")

;; Regression coverage for global-var write/SATB/local-nursery escape barriers,
;; external still refcount pinning across Concurrent SATB Remark/Sweep,
;; non-negative stack-spill allocation accounting, and online VM resize across
;; concurrent major GC phases.

;; 1. Interpreted ##global-var-set! (___GLOBALVARSET) local-nursery escape & SATB.
(define *global-escape-slot* #f)
(define *global-satb-slot* #f)

(let ()
  (##gc)
  (let ((p (cons 111111 222222)))
    (set! *global-escape-slot* p))
  (let loop ((i 0) (acc 0))
    (if (fx< i 250000)
        (let ((junk (cons i (fx+ i 1))))
          (loop (fx+ i 1) (fx+ acc (car junk))))
        acc))
  (test-equal *global-escape-slot* (cons 111111 222222)))

;; 2. External still refcount pin survival across Concurrent SATB Remark & Sweep.
(let ((anchor (make-vector 4000 #f))
      (wt (make-table test: eq? weak-keys: #t)))
  (let init ((i 0))
    (when (fx< i 4000)
      (vector-set! anchor i (make-vector 128 i))
      (init (fx+ i 1))))
  (let ((s (make-u8vector 4096 77)))
    (table-set! wt s 'pinned-ok)
    (##gc)
    (##still-obj-refcount-inc! s)
    (set! s #f))
  ;; Churn through multiple Minor + Concurrent SATB Major cycles while only
  ;; the external still refcount keeps `s` alive.
  (let churn ((n 0))
    (when (fx< n 300000)
      (let ((tmp (make-vector 64 n)))
        (set! *global-satb-slot* tmp)
        (churn (fx+ n 1)))))
  (set! *global-satb-slot* #f)
  (test-equal (table-length wt) 1)
  ;; Recover pinned object from weak table, unpin, and confirm reclamation.
  (let ((recovered #f))
    (table-for-each (lambda (k v) (set! recovered k)) wt)
    (test-assert (u8vector? recovered))
    (test-equal (u8vector-ref recovered 0) 77)
    (test-equal (u8vector-ref recovered 4095) 77)
    (##still-obj-refcount-dec! recovered)
    (set! recovered #f))
  ;; First ##gc drains any active Concurrent SATB snapshot that retained
  ;; `recovered` at `(set! recovered #f)`; second ##gc reclaims it.
  (##gc)
  (##gc)
  (test-equal (table-length wt) 0)
  (test-equal (vector-length anchor) 4000))

;; 3. Deep threaded stack spills preserve strictly non-negative allocation stats.
(let ()
  (define (tfib n)
    (if (fx< n 2)
        1
        (let ((t (thread-start! (make-thread (lambda () (tfib (fx- n 1)))))))
          (fx+ (tfib (fx- n 2)) (thread-join! t)))))
  (let ((s0 (##process-statistics)))
    (let ((r (tfib 15)))
      (test-equal r 987))
    (##gc)
    (let ((s1 (##process-statistics)))
      (test-assert (fl>= (f64vector-ref s1 16) 0.0))
      (test-assert (fl>= (f64vector-ref s1 16) (f64vector-ref s0 16))))))

;; 4. Concurrent SATB + local-nursery + SMP thread context switching & VM resize.
(let ((orig-np (##current-vm-processor-count)))
  (let* ((live (make-vector 3000 #f))
         (done (box 0))
         (m (make-mutex)))
    (let init ((i 0))
      (when (fx< i 3000)
        (vector-set! live i (cons i (make-vector 64 i)))
        (init (fx+ i 1))))
    (##gc)
    (let ((workers
           (let spawn ((w 0) (acc '()))
             (if (fx< w 4)
                 (spawn (fx+ w 1)
                        (cons (thread-start!
                               (make-thread
                                (lambda ()
                                  (let loop ((k 0))
                                    (when (fx< k 25000)
                                      (let ((p (cons w k)))
                                        (when (fx= (fxmodulo k 257) 0)
                                          (mutex-lock! m)
                                          (set! *global-escape-slot* p)
                                          (mutex-unlock! m)
                                          (thread-yield!)))
                                      (loop (fx+ k 1))))
                                  (mutex-lock! m)
                                  (set-box! done (fx+ (unbox done) 1))
                                  (mutex-unlock! m))))
                              acc))
                 acc))))
      (when (fx> orig-np 1)
        (##cvmr (fx+ orig-np 1))
        (thread-yield!)
        (##cvmr orig-np))
      (for-each thread-join! workers))
    (test-equal (unbox done) 4)
    (test-assert (pair? *global-escape-slot*))
    (let verify ((i 0))
      (when (fx< i 3000)
        (test-equal (car (vector-ref live i)) i)
        (verify (fx+ i 1))))))

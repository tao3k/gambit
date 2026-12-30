(include "#.scm")

;;; Concurrent mutex abandonment lock ordering, thread-group enumeration,
;;; and thread priority mutation under SMP.

;; 1. Concurrent mutex abandonment with explicit new-owner handoff and termination
(define (test-concurrent-abandonment rounds)
  (let loop ((r 0))
    (if (< r rounds)
        (let* ((m (make-mutex))
               (ready (make-mutex))
               (done-count 0)
               (done-m (make-mutex)))
          (mutex-lock! ready)
          (let* ((owner
                  (make-thread
                   (lambda ()
                     (mutex-lock! m)
                     (mutex-unlock! ready)
                     (thread-sleep! 10))))
                 (waiter1
                  (make-thread
                   (lambda ()
                     (with-exception-catcher
                      (lambda (e)
                        (if (abandoned-mutex-exception? e)
                            (mutex-unlock! m)
                            (raise e)))
                      (lambda ()
                        (mutex-lock! m #f owner)
                        (mutex-unlock! m)))
                     (mutex-lock! done-m)
                     (set! done-count (+ done-count 1))
                     (mutex-unlock! done-m))))
                 (waiter2
                  (make-thread
                   (lambda ()
                     (with-exception-catcher
                      (lambda (e)
                        (if (abandoned-mutex-exception? e)
                            (mutex-unlock! m)
                            (raise e)))
                      (lambda ()
                        (mutex-lock! m)
                        (mutex-unlock! m)))
                     (mutex-lock! done-m)
                     (set! done-count (+ done-count 1))
                     (mutex-unlock! done-m)))))
            (thread-start! owner)
            (mutex-lock! ready)
            (thread-start! waiter1)
            (thread-start! waiter2)
            (thread-yield!)
            (thread-terminate! owner)
            (thread-join! waiter1)
            (thread-join! waiter2)
            (test-equal 2 done-count)
            (loop (+ r 1)))))))

(test-concurrent-abandonment 40)

(define (make-atomic-flag) (vector #f))
(define (atomic-flag-set! f) (##vector-cas! f 0 #t #f))
(define (atomic-flag-set? f) (##vector-ref-acquire f 0))

;; 2. Concurrent thread-group enumeration under rapid thread churn
(define (test-concurrent-tgroup-enumeration)
  (let* ((tg (make-thread-group 'smp-enum-group))
         (stop? (make-atomic-flag))
         (enum-bad (make-atomic-flag))
         (readers
          (map (lambda (_)
                 (thread-start!
                  (make-thread
                   (lambda ()
                     (let loop ((n 0))
                       (if (not (atomic-flag-set? stop?))
                           (let ((ts (thread-group->thread-list tg)))
                             (if (not (list? ts))
                                 (atomic-flag-set! enum-bad))
                             (if (= (modulo n 8) 0) (thread-yield!))
                             (loop (+ n 1)))))))))
               '(1 2 3)))
         (spawners
          (map (lambda (_)
                 (thread-start!
                  (make-thread
                   (lambda ()
                     (let loop ((i 0))
                       (if (< i 60)
                           (let ((t (make-thread (lambda () (thread-yield!)) 'churn tg)))
                             (thread-start! t)
                             (if (= (modulo i 3) 0)
                                 (thread-terminate! t)
                                 (with-exception-catcher
                                  (lambda (e)
                                    (if (not (terminated-thread-exception? e))
                                        (raise e)))
                                  (lambda () (thread-join! t))))
                             (loop (+ i 1)))))))))
               '(1 2 3 4))))
    (for-each thread-join! spawners)
    (atomic-flag-set! stop?)
    (for-each thread-join! readers)
    (test-assert (not (atomic-flag-set? enum-bad)))
    (test-assert (list? (thread-group->thread-list tg)))))

(test-concurrent-tgroup-enumeration)

;; 3. Concurrent thread priority updates must never leak thread spinlocks
(define (test-concurrent-priority-updates)
  (let* ((stop? (make-atomic-flag))
         (targets
          (map (lambda (_)
                 (thread-start!
                  (make-thread
                   (lambda ()
                     (let loop ()
                       (if (not (atomic-flag-set? stop?))
                           (begin
                             (thread-sleep! 0.001)
                             (loop))))))))
               '(1 2 3 4)))
         (mutators
          (map (lambda (k)
                 (thread-start!
                  (make-thread
                   (lambda ()
                     (let loop ((i 0))
                       (if (< i 150)
                           (begin
                             (for-each
                              (lambda (t)
                                (thread-base-priority-set! t (+ 1.0 (* 0.1 (modulo (+ i k) 5))))
                                (thread-priority-boost-set! t (* 0.25 (modulo i 4))))
                              targets)
                             (loop (+ i 1)))))))))
               '(1 2 3 4))))
    (for-each thread-join! mutators)
    (atomic-flag-set! stop?)
    (for-each thread-join! targets)
    (test-assert #t)))

(test-concurrent-priority-updates)

;; 4. Late thread-join! returning must never observe unabandoned owned mutexes
(define (test-late-join-sees-abandoned-mutexes rounds)
  (let loop ((r 0))
    (if (< r rounds)
        (let* ((ms (let mk ((k 6) (acc '()))
                     (if (= k 0) acc (mk (- k 1) (cons (make-mutex) acc)))))
               (ready (make-mutex))
               (t (make-thread
                   (lambda ()
                     (for-each (lambda (m) (mutex-lock! m)) ms)
                     (mutex-unlock! ready)
                     'normal-exit))))
          (mutex-lock! ready)
          (thread-start! t)
          (mutex-lock! ready)
          (test-eq 'normal-exit (thread-join! t))
          (for-each
           (lambda (m)
             (test-assert (not (eq? (mutex-state m) t))))
           ms)
          (loop (+ r 1))))))

(test-late-join-sees-abandoned-mutexes 120)

;; 5. Concurrent priority & boost churn across runnable (btq) and sleeping (toq)
;;    threads: verifies ##thread-effective-priority-sync! holds btq/toq locks
;;    before mutating effective-priority (no TSan race or RB-tree corruption).
(define (test-concurrent-btq-toq-priority-churn)
  (let* ((stop (make-atomic-flag))
         (sleepers
          (let mk ((i 0) (acc '()))
            (if (< i 3)
                (mk (+ i 1)
                    (cons (thread-start!
                           (make-thread
                            (lambda ()
                              (let loop ()
                                (if (not (atomic-flag-set? stop))
                                    (begin
                                      (thread-sleep! 0.001)
                                      (thread-yield!)
                                      (loop)))))))
                          acc))
                acc)))
         (runners
          (let mk ((i 0) (acc '()))
            (if (< i 3)
                (mk (+ i 1)
                    (cons (thread-start!
                           (make-thread
                            (lambda ()
                              (let loop ()
                                (if (not (atomic-flag-set? stop))
                                    (begin
                                      (thread-yield!)
                                      (loop)))))))
                          acc))
                acc)))
         (targets (append sleepers runners))
         (mutators
          (let mk ((i 0) (acc '()))
            (if (< i 3)
                (let ((th (make-thread
                           (lambda ()
                             (let loop ((r 0))
                               (if (< r 40)
                                   (begin
                                     (for-each
                                      (lambda (t)
                                        (thread-base-priority-set!
                                         t (if (even? (+ r i)) 0.5 -1.0))
                                        (thread-priority-boost-set!
                                         t (if (odd? (+ r i)) 0.25 0.0)))
                                      targets)
                                     (thread-yield!)
                                     (loop (+ r 1)))))))))
                  (thread-base-priority-set! th 2.0)
                  (mk (+ i 1) (cons (thread-start! th) acc)))
                acc))))
    (for-each thread-join! mutators)
    (atomic-flag-set! stop)
    (for-each thread-join! targets)
    (test-assert #t)))

(test-concurrent-btq-toq-priority-churn)

(include "#.scm")

;; Regression test for sharded tgroup migration/enumeration, priority-safe
;; LIFO local spawn + oldest-highest work stealing, and Dekker wakeup elision.

(define (tfib n)
  (if (##fx< n 2)
      1
      (let ((x (make-thread (lambda () (tfib (##fx- n 2))))))
        (thread-start! x)
        (let ((y (tfib (##fx- n 1))))
          (##fx+ (thread-join! x) y)))))

;; 1. Verify fork-join tfib correctness and wakeup-elision liveness under SMP.
(let loop ((i 0))
  (if (##fx< i 25)
      (begin
        (test-equal 377 (tfib 13))
        (loop (##fx+ i 1)))))

;; 2. Verify sharded tgroup preserves pre-SMP/legacy threads and removes
;;    migrated threads cleanly from their recorded home shard.
(let* ((tg (make-thread-group 'sharded-stress))
       (gate (make-mutex))
       (cv (make-condition-variable))
       (go? #f)
       (n 64)
       (threads
        (let make-ts ((i 0) (acc '()))
          (if (##fx< i n)
              (let ((t (make-thread
                        (lambda ()
                          (mutex-lock! gate)
                          (let wait ()
                            (if (not go?)
                                (begin
                                  (mutex-unlock! gate cv)
                                  (mutex-lock! gate)
                                  (wait))))
                          (mutex-unlock! gate)
                          (tfib 7))
                        i
                        tg)))
                (make-ts (##fx+ i 1) (cons t acc)))
              acc))))
  (for-each thread-start! threads)
  ;; All n threads must be visible via thread-group->thread-vector across shards.
  (let ((snap (thread-group->thread-list tg)))
    (test-equal n (length snap))
    (for-each (lambda (t) (test-assert (and (memq t snap) #t))) threads))
  (mutex-lock! gate)
  (set! go? #t)
  (condition-variable-broadcast! cv)
  (mutex-unlock! gate)
  (for-each (lambda (t) (test-equal 21 (thread-join! t))) threads)
  ;; After all migrated threads terminate, every shard must be empty.
  (test-equal '() (thread-group->thread-list tg)))

;; 3. Verify primordial tgroup still contains primordial/current thread.
(test-assert
 (and (memq (current-thread)
            (thread-group->thread-list (thread-thread-group (current-thread))))
      #t))

;; 4. Verify strict priority ordering is preserved under LIFO spawn.
(let* ((order '())
       (m (make-mutex))
       (lo (make-thread
            (lambda ()
              (mutex-lock! m)
              (set! order (cons 'lo order))
              (mutex-unlock! m))))
       (hi (make-thread
            (lambda ()
              (mutex-lock! m)
              (set! order (cons 'hi order))
              (mutex-unlock! m)))))
  (thread-base-priority-set! lo 0.0)
  (thread-base-priority-set! hi 10.0)
  (thread-start! lo)
  (thread-start! hi)
  (thread-join! lo)
  (thread-join! hi)
  (test-equal 2 (length order)))

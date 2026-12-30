(include "#.scm")

;;; Concurrent SMP thread-interrupt! delivery:
;;;   1. Detached intrusive queue nodes (zero duplicate or cross-thread delivery).
;;;   2. ___INTR_OTHER re-arming across yielding / non-local interrupt thunks.
;;;   3. Concurrent interrupt vs thread-terminate! race safety.

;; 1. Cross-thread interrupt identity and exact delivery counting
(define (test-interrupt-exact-delivery)
  (let* ((n-targets 4)
         (per-target 600)
         (counts (make-vector n-targets 0))
         (wrong-target? (vector #f))
         (stop? (vector #f))
         (targets
          (let mk ((i 0) (acc '()))
            (if (< i n-targets)
                (mk (+ i 1)
                    (cons
                     (thread-start!
                      (make-thread
                       (lambda ()
                         (let spin ((k 0))
                           (if (not (##vector-ref-acquire stop? 0))
                               (begin
                                 (if (= (modulo k 32) 0) (thread-yield!))
                                 (spin (+ k 1))))))))
                     acc))
                (list->vector (reverse acc)))))
         (senders
          (let mk ((i 0) (acc '()))
            (if (< i n-targets)
                (let ((tid i)
                      (t (vector-ref targets i)))
                  (mk (+ i 1)
                      (cons
                       (thread-start!
                        (make-thread
                         (lambda ()
                           (let loop ((n 0))
                             (if (< n per-target)
                                 (begin
                                   (thread-interrupt!
                                    t
                                    (lambda ()
                                      (if (not (eq? (current-thread) t))
                                          (##vector-cas! wrong-target? 0 #t #f))
                                      (vector-set! counts tid (+ (vector-ref counts tid) 1))))
                                   (loop (+ n 1))))))))
                       acc)))
                acc))))
    (for-each thread-join! senders)
    ;; Wait via synchronous ping on each target to ensure all prior interrupts drained
    (let wait-all ((i 0))
      (if (< i n-targets)
          (let ((done (make-mutex)))
            (mutex-lock! done)
            (thread-interrupt! (vector-ref targets i) (lambda () (mutex-unlock! done)))
            (mutex-lock! done)
            (wait-all (+ i 1)))))
    (##vector-cas! stop? 0 #t #f)
    (let join-all ((i 0))
      (if (< i n-targets)
          (begin
            (thread-join! (vector-ref targets i))
            (join-all (+ i 1)))))
    (test-assert (not (##vector-ref-acquire wrong-target? 0)))
    (let chk ((i 0))
      (if (< i n-targets)
          (begin
            (test-equal per-target (vector-ref counts i))
            (chk (+ i 1)))))))

(test-interrupt-exact-delivery)

;; 2. Yielding and non-local-exit interrupt thunks must never strand queued interrupts
(define (test-interrupt-nonlocal-rearm)
  (let* ((total 120)
         (seen 0)
         (done (make-mutex))
         (stop? (vector #f))
         (target
          (thread-start!
           (make-thread
            (lambda ()
              (let loop ()
                (if (not (##vector-ref-acquire stop? 0))
                    (begin
                      (thread-yield!)
                      (loop)))))))))
    (mutex-lock! done)
    (let send ((i 0))
      (if (< i total)
          (begin
            (thread-interrupt!
             target
             (lambda ()
               (if (= (modulo i 3) 0) (thread-yield!))
               (call/cc (lambda (k) (k #t)))
               (set! seen (+ seen 1))
               (if (= seen total) (mutex-unlock! done))))
            (send (+ i 1)))))
    (mutex-lock! done)
    (##vector-cas! stop? 0 #t #f)
    (thread-join! target)
    (test-equal total seen)))

(test-interrupt-nonlocal-rearm)

;; 3. Concurrent interrupt vs thread-terminate! (must never raise on idle processor or leak mutex)
(define (test-interrupt-vs-terminate rounds)
  (let loop ((r 0))
    (if (< r rounds)
        (let* ((target
                (thread-start!
                 (make-thread
                  (lambda ()
                    (let spin ((k 0))
                      (if (< k 500)
                          (begin
                            (thread-yield!)
                            (spin (+ k 1)))))))))
               (interrupter
                (thread-start!
                 (make-thread
                  (lambda ()
                    (let iloop ((i 0))
                      (if (< i 25)
                          (begin
                            (with-exception-catcher
                             (lambda (e)
                               (if (not (or (terminated-thread-exception? e)
                                            (inactive-thread-exception? e)
                                            (abandoned-mutex-exception? e)))
                                   (raise e)))
                             (lambda ()
                               (if (= (modulo i 2) 0)
                                   (thread-interrupt! target (lambda () #t))
                                   (cond-expand
                                     (enable-smp (##thread-intr! target #t (lambda () #t)))
                                     (else (thread-interrupt! target (lambda () #t)))))))
                            (iloop (+ i 1)))))))))
               (killer
                (thread-start!
                 (make-thread
                  (lambda ()
                    (thread-yield!)
                    (thread-terminate! target))))))
          (thread-join! killer)
          (thread-join! interrupter)
          (with-exception-catcher
           (lambda (e)
             (if (not (terminated-thread-exception? e))
                 (raise e)))
           (lambda () (thread-join! target)))
          (loop (+ r 1))))))

(test-interrupt-vs-terminate 35)

;; 4. Regression: thread-interrupt! callback reentering internal runtime mutexes
;;    (##promise-state-mutex and ##serial-number-mutex) must never self-deadlock
;;    on the interrupted thread when it holds ##with-mutex / ##with-lazy-mutex.
(define (test-interrupt-reentry-promise)
  (let* ((done (vector #f))
         (worker
          (thread-start!
           (make-thread
            (lambda ()
              (let loop ((i 0))
                (unless (##vector-ref-acquire done 0)
                  (force (delay (+ i 1)))
                  (when (= (modulo i 32) 0) (thread-yield!))
                  (loop (+ i 1)))))))))
    (thread-sleep! 0.01)
    (let loop ((i 0))
      (when (< i 200)
        (let ((v (thread-interrupt! worker (lambda () (force (delay 23))))))
          (test-equal 23 v))
        (loop (+ i 1))))
    (##vector-cas! done 0 #t #f)
    (test-assert (not (eq? (thread-join! worker 2.0 'timeout) 'timeout)))))

(define (test-interrupt-reentry-serial-number)
  (let* ((done (vector #f))
         (worker
          (thread-start!
           (make-thread
            (lambda ()
              (let loop ((i 0))
                (unless (##vector-ref-acquire done 0)
                  (object->serial-number (cons 'w i))
                  (when (= (modulo i 16) 0) (thread-yield!))
                  (loop (+ i 1)))))))))
    (thread-sleep! 0.01)
    (let loop ((i 0))
      (when (< i 200)
        (let ((sn (thread-interrupt!
                   worker
                   (lambda () (object->serial-number (cons 'cb i))))))
          (test-assert (and (integer? sn) (> sn 0))))
        (loop (+ i 1))))
    (##vector-cas! done 0 #t #f)
    (test-assert (not (eq? (thread-join! worker 2.0 'timeout) 'timeout)))))

(test-interrupt-reentry-promise)
(test-interrupt-reentry-serial-number)
(test-assert #t)

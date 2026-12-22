(include "#.scm")

;;; Verify interrupt deferral covers the entire ##with-mutex ownership interval,
;;; including contended mutex handoff before the waiter resumes, while leaving
;;; a merely blocked waiter interruptible and keeping intr-defer balanced on
;;; abandoned-mutex unwind and continuation escape/re-entry.

;; 1. Contended ##promise-state-mutex handoff + interrupt before waiter resumes.
(let* ((m (##lazy-mutex-get ##promise-state-mutex))
       (orig-prio (thread-base-priority (current-thread)))
       (owns-in-intr 'unset)
       (keep-alive (make-mutex 'keep-alive-1)))
  (dynamic-wind
   (lambda () #f)
   (lambda ()
     (mutex-lock! keep-alive)
     (mutex-lock! m)
     (let ((worker
            (thread-start!
             (make-thread
              (lambda ()
                (let ((r (force (delay 42))))
                  (mutex-lock! keep-alive)
                  (mutex-unlock! keep-alive)
                  r))))))
       (thread-sleep! 0.02)
       (thread-base-priority-set! (current-thread) 100.0)
       (mutex-unlock! m)
       (let ((intr-res
              (thread-interrupt!
               worker
               (lambda ()
                 (set! owns-in-intr (eq? (mutex-state m) (current-thread)))
                 (force (delay 23))))))
         (mutex-unlock! keep-alive)
         (test-equal 23 intr-res)
         (test-equal #f owns-in-intr)
         (test-equal 42 (thread-join! worker 2.0 'timeout)))))
   (lambda ()
     (thread-base-priority-set! (current-thread) orig-prio))))

;; 2. Contended handoff on a private ##with-mutex critical section (20 rounds).
(let ((m (make-mutex 'handoff-test))
      (orig-prio (thread-base-priority (current-thread))))
  (dynamic-wind
   (lambda () #f)
   (lambda ()
     (let loop ((i 0))
       (if (< i 20)
           (let ((owns-in-intr 'unset)
                 (reacquired #f)
                 (keep-alive (make-mutex 'keep-alive)))
             (mutex-lock! keep-alive)
             (mutex-lock! m)
             (let ((worker
                    (thread-start!
                     (make-thread
                      (lambda ()
                        (let ((r (##with-mutex m (lambda () (+ i 100)))))
                          ;; Stay alive until main thread finishes dispatching
                          ;; thread-interrupt! so p4 cannot exit before delivery.
                          (mutex-lock! keep-alive)
                          (mutex-unlock! keep-alive)
                          r))))))
               (thread-sleep! 0.005)
               (thread-base-priority-set! (current-thread) 100.0)
               (mutex-unlock! m)
               (let ((intr-res
                      (thread-interrupt!
                       worker
                       (lambda ()
                         (set! owns-in-intr (eq? (mutex-state m) (current-thread)))
                         (##with-mutex m (lambda () (set! reacquired #t) (+ i 200)))))))
                 (mutex-unlock! keep-alive)
                 (test-equal (+ i 200) intr-res)
                 (test-equal #f owns-in-intr)
                 (test-equal #t reacquired)
                 (test-equal (+ i 100) (thread-join! worker 2.0 'timeout))))
             (loop (+ i 1))))))
   (lambda ()
     (thread-base-priority-set! (current-thread) orig-prio))))

;; 3. Waiter blocked BEFORE handoff remains interruptible without deadlocking.
(let ((m (make-mutex 'pre-handoff-intr)))
  (mutex-lock! m)
  (let ((worker
         (thread-start!
          (make-thread
           (lambda ()
             (##with-mutex m (lambda () 'acquired)))))))
    (thread-sleep! 0.01)
    ;; Main thread still owns m; interrupting worker with a callback that does
    ;; not touch m must succeed immediately because worker does not own m yet.
    (test-equal 'while-waiting
                (thread-interrupt! worker (lambda () 'while-waiting)))
    (mutex-unlock! m)
    (test-equal 'acquired (thread-join! worker 2.0 'timeout))))

;; 4. Abandoned-mutex unwind inside ##with-mutex balances lock and intr-defer.
(let ((m (make-mutex 'abandoned-handoff))
      (locked-m (make-mutex 'locked-m))
      (worker-done (make-mutex 'worker-done)))
  (mutex-lock! locked-m)
  (mutex-lock! worker-done)
  (let ((holder
         (thread-start!
          (make-thread
           (lambda ()
             (mutex-lock! m)
             (mutex-unlock! locked-m)
             (thread-sleep! 0.05))))))
    (mutex-lock! locked-m)
    (mutex-unlock! locked-m)
    (let* ((caught #f)
           (worker
            (thread-start!
             (make-thread
              (lambda ()
                (with-exception-catcher
                 (lambda (e) (set! caught (abandoned-mutex-exception? e)))
                 (lambda () (##with-mutex m (lambda () 'unreachable))))
                (mutex-unlock! worker-done)
                (thread-sleep! 0.05)
                'done)))))
      (thread-join! holder 2.0 'timeout)
      ;; Wait until worker finishes unwinding the abandoned mutex.
      (mutex-lock! worker-done)
      (mutex-unlock! worker-done)
      (test-equal #t caught)
      ;; Mutex must not remain locked by worker, and interrupts must not stay deferred.
      (test-equal 'not-abandoned (mutex-state m))
      (test-equal 'delivered (thread-interrupt! worker (lambda () 'delivered)))
      (test-equal 'done (thread-join! worker 2.0 'timeout)))))

;; 5. Continuation escape out of ##with-mutex balances lock and intr-defer.
(let ((m (make-mutex 'escape-test))
      (self (current-thread)))
  (let ((res
         (call-with-current-continuation
          (lambda (escape)
            (##with-mutex m (lambda () (escape 'escaped)))))))
    (test-equal 'escaped res)
    (test-equal 'not-abandoned (mutex-state m))
    ;; Verify current thread can still receive an async interrupt after escape.
    (let ((helper
           (thread-start!
            (make-thread
             (lambda ()
               (thread-interrupt! self (lambda () 'ok)))))))
      (test-equal 'ok (thread-join! helper 2.0 'timeout)))))

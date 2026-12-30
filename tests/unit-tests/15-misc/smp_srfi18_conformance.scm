(include "#.scm")

;;; Comprehensive SRFI-18 SMP Conformance Edge-Case Matrix:
;;;   1. Locking an already-abandoned mutex raises abandoned-mutex-exception & transfers ownership
;;;   2. Locking a mutex with an already-terminated new-owner sets state to abandoned & raises
;;;   3. Anonymous mutex-lock! (#f owner) -> state is 'not-owned; non-owner unlock works
;;;   4. Immediate zero-timeout mutex-lock! returns #f without blocking or altering owner
;;;   5. thread-terminate! on a not-yet-started thread -> thread-join! raises terminated-thread-exception
;;;   6. Concurrent joiners on an uncaught-exception thread all observe uncaught-exception-reason
;;;   7. thread-join! timeout with default (raises join-timeout-exception) and custom timeout-val
;;;   8. condition-variable-broadcast! wakes all waiters + mutex-unlock! timeout returns #f

;; 1. Already-abandoned mutex: fast/slow acquisition raises abandoned-mutex-exception and transfers ownership.
(let ((m (make-mutex 'srfi18-abandoned)))
  (let ((t (thread-start! (make-thread (lambda () (mutex-lock! m) 'exit-holding)))))
    (test-equal 'exit-holding (thread-join! t 2.0 'timeout)))
  (test-equal 'abandoned (mutex-state m))
  (let ((raised #f))
    (with-exception-catcher
     (lambda (e) (set! raised (abandoned-mutex-exception? e)))
     (lambda () (mutex-lock! m)))
    (test-equal #t raised)
    (test-equal (current-thread) (mutex-state m))
    (mutex-unlock! m)
    (test-equal 'not-abandoned (mutex-state m))))

;; 2. Delegating ownership to an already-terminated thread immediately abandons the mutex.
(let ((m (make-mutex 'srfi18-dead-owner))
      (dead (thread-start! (make-thread (lambda () 'done)))))
  (test-equal 'done (thread-join! dead 2.0 'timeout))
  (let ((raised #f))
    (with-exception-catcher
     (lambda (e) (set! raised (abandoned-mutex-exception? e)))
     (lambda () (mutex-lock! m #f dead)))
    (test-equal #t raised)
    (test-equal 'abandoned (mutex-state m))))

;; 3. Anonymous lock (#f owner) -> 'not-owned; non-owner thread may unlock per SRFI-18.
(let ((m (make-mutex 'srfi18-anon)))
  (test-equal #t (mutex-lock! m #f #f))
  (test-equal 'not-owned (mutex-state m))
  (test-equal #f (mutex-lock! m 0))
  (let ((unlocker (thread-start! (make-thread (lambda () (mutex-unlock! m) 'unlocked)))))
    (test-equal 'unlocked (thread-join! unlocker 2.0 'timeout)))
  (test-equal 'not-abandoned (mutex-state m)))

;; 4. Non-owner unlock of an owned mutex (SRFI-18 explicitly allows unlocking another thread's mutex).
(let ((m (make-mutex 'srfi18-nonowner-unlock)))
  (mutex-lock! m)
  (test-equal (current-thread) (mutex-state m))
  (test-equal #f (mutex-lock! m 0))
  (let ((unlocker (thread-start! (make-thread (lambda () (mutex-unlock! m))))))
    (thread-join! unlocker 2.0 'timeout))
  (test-equal 'not-abandoned (mutex-state m)))

;; 5. thread-terminate! on a not-yet-started thread.
(let ((unstarted (make-thread (lambda () 'never-runs))))
  (thread-terminate! unstarted)
  (let ((saw-term #f))
    (with-exception-catcher
     (lambda (e) (set! saw-term (terminated-thread-exception? e)))
     (lambda () (thread-join! unstarted 2.0)))
    (test-equal #t saw-term)))

;; 6. Multiple concurrent joiners on an uncaught-exception thread all observe exact reason.
(let* ((boom (list 'srfi18-boom 123))
       (failing (thread-start! (make-thread (lambda () (thread-sleep! 0.01) (raise boom)))))
       (joiners
        (let mk ((i 0) (acc '()))
          (if (fx= i 4)
              acc
              (mk (fx+ i 1)
                  (cons
                   (thread-start!
                    (make-thread
                     (lambda ()
                       (with-exception-catcher
                        (lambda (e)
                          (and (uncaught-exception? e)
                               (eq? (uncaught-exception-reason e) boom)))
                        (lambda () (thread-join! failing 2.0) #f)))))
                   acc))))))
  (for-each (lambda (j) (test-equal #t (thread-join! j 2.0 'timeout))) joiners))

;; 7. thread-join! timeout (default raises join-timeout-exception; custom timeout-val returns val).
(let ((sleeper (thread-start! (make-thread (lambda () (thread-sleep! 0.15) 'awake)))))
  (let ((saw-jto #f))
    (with-exception-catcher
     (lambda (e) (set! saw-jto (join-timeout-exception? e)))
     (lambda () (thread-join! sleeper 0.01)))
    (test-equal #t saw-jto))
  (test-equal 'custom-timeout (thread-join! sleeper 0.01 'custom-timeout))
  (test-equal 'awake (thread-join! sleeper 2.0 'timeout)))

;; 8. condition-variable-broadcast! wakes all 6 waiters & mutex-unlock! timeout returns #f.
(let ((m (make-mutex 'srfi18-cv-m))
      (cv (make-condition-variable 'srfi18-cv))
      (ready (vector 0))
      (go #f))
  ;; Timeout paths on mutex-unlock! return #f (both immediate zero timeout and
  ;; absolute deadline loop resilient to spurious OS timer EINTR wakeups).
  (mutex-lock! m)
  (test-equal #f (mutex-unlock! m cv 0))
  (test-equal 'not-abandoned (mutex-state m))
  (let ((deadline (seconds->time (+ (time->seconds (current-time)) 0.02))))
    (let wait-to ()
      (mutex-lock! m)
      (when (mutex-unlock! m cv deadline)
        (wait-to)))
    (test-equal 'not-abandoned (mutex-state m)))
  ;; Broadcast wakes all 6 waiters.
  (let ((waiters
         (let mk ((i 0) (acc '()))
           (if (fx= i 6)
               acc
               (mk (fx+ i 1)
                   (cons
                    (thread-start!
                     (make-thread
                      (lambda ()
                        (mutex-lock! m)
                        (##vector-inc! ready 0 1)
                        (let wait ()
                          (unless go
                            (mutex-unlock! m cv)
                            (mutex-lock! m)
                            (wait)))
                        (mutex-unlock! m)
                        i)))
                    acc))))))
    (let wait-ready ()
      (when (fx< (##vector-ref-acquire ready 0) 6)
        (thread-sleep! 0.002)
        (wait-ready)))
    (mutex-lock! m)
    (set! go #t)
    (condition-variable-broadcast! cv)
    (mutex-unlock! m)
    (let ((sum 0))
      (for-each (lambda (w) (set! sum (fx+ sum (thread-join! w 2.0 -1000)))) waiters)
      (test-equal 15 sum))))

;;; ---------------------------------------------------------------------------
;;; 9. Atomic mutex-unlock! + condvar wait mutual exclusion under peer signaling
;;;    Verifies that ##mutex-signal-and-condvar-wait! unlocks mutex before
;;;    releasing condvar so a peer signaler + third-thread mutex contender
;;;    cannot observe mutual exclusion broken (in-cs > 1).
;;; ---------------------------------------------------------------------------
(let ((m (make-mutex 'cv-me-mutex))
      (cv (make-condition-variable 'cv-me))
      (in-cs (vector 0))
      (violations (vector 0))
      (stop (vector 0))
      (rounds 400))
  (let ((signaler
         (thread-start!
          (make-thread
           (lambda ()
             (let loop ()
               (when (fx= (##vector-ref-acquire stop 0) 0)
                 (condition-variable-broadcast! cv)
                 (thread-yield!)
                 (loop)))))))
        (contender
         (thread-start!
          (make-thread
           (lambda ()
             (let loop ()
               (when (fx= (##vector-ref-acquire stop 0) 0)
                 (mutex-lock! m)
                 (let ((c (##vector-inc! in-cs 0 1)))
                   (when (fx> c 0)
                     (##vector-inc! violations 0 1)))
                 (thread-yield!)
                 (##vector-inc! in-cs 0 -1)
                 (mutex-unlock! m)
                 (loop))))))))
    (let loop ((i 0))
      (when (fx< i rounds)
        (mutex-lock! m)
        (let ((c (##vector-inc! in-cs 0 1)))
          (when (fx> c 0)
            (##vector-inc! violations 0 1)))
        (##vector-inc! in-cs 0 -1)
        (mutex-unlock! m cv 0.001)
        (loop (fx+ i 1))))
    (##vector-inc! stop 0 1)
    (thread-join! signaler 2.0 #f)
    (thread-join! contender 2.0 #f)
    (test-equal 0 (##vector-ref-acquire violations 0))))

;;; ---------------------------------------------------------------------------
;;; 10. ##with-mutex on abandoned mutex: raises AND preserves intr-defer balance
;;;     Verifies that catching abandoned-mutex-exception out of ##with-mutex
;;;     releases ownership and does not leak intr-defer (a subsequent
;;;     thread-interrupt! is delivered promptly).
;;; ---------------------------------------------------------------------------
(let* ((m (make-mutex 'with-mutex-abandoned))
       (holder (thread-start! (make-thread (lambda () (mutex-lock! m) 'die)))))
  (thread-join! holder 2.0 #f)
  (test-equal 'abandoned (mutex-state m))
  (let ((intr-hit (vector 0))
        (worker-ready (make-mutex 'wr))
        (caught #f))
    (mutex-lock! worker-ready)
    (let ((w (thread-start!
              (make-thread
               (lambda ()
                 (set! caught
                   (with-exception-catcher
                    (lambda (e) (abandoned-mutex-exception? e))
                    (lambda ()
                      (##with-mutex m (lambda () 'unreachable)))))
                 (mutex-unlock! worker-ready)
                 (let spin ((n 0))
                   (when (and (fx< n 500000) (fx= (##vector-ref-acquire intr-hit 0) 0))
                     (thread-yield!)
                     (spin (fx+ n 1))))
                 caught)))))
      (mutex-lock! worker-ready)
      (thread-interrupt! w (lambda () (##vector-inc! intr-hit 0 1)))
      (test-equal #t (thread-join! w 2.0 #f))
      (test-equal 1 (##vector-ref-acquire intr-hit 0))
      (test-equal 'not-abandoned (mutex-state m)))))

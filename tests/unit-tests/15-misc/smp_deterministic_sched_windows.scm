(include "#.scm")

;;; Deterministic single-core priority-pinned window stress:
;;; pins priorities on p1 (and also runs on p4) to deterministically hit narrow
;;; 1-step scheduling windows across mutex handoff, promise chains, will escape,
;;; condvar signal/interrupt, and thread termination.

;; Helper: temporarily boost caller priority to deterministically control
;; single-core wakeup ordering across a critical window.
(define (with-high-priority thunk)
  (let ((orig (thread-base-priority (current-thread))))
    (dynamic-wind
     (lambda () #f)
     (lambda ()
       (thread-base-priority-set! (current-thread) 100.0)
       (thunk))
     (lambda ()
       (thread-base-priority-set! (current-thread) orig)))))

;; 1. Contended serial-number-mutex & promise-state-mutex handoff window.
(let ((orig (thread-base-priority (current-thread))))
  (dynamic-wind
   (lambda () #f)
   (lambda ()
     (let* ((sm (##lazy-mutex-get ##serial-number-mutex))
            (keep (make-mutex 'keep-sn))
            (owns-in-intr 'unset)
            (obj (vector 'sn-target)))
       (mutex-lock! keep)
       (mutex-lock! sm)
       (let ((worker
              (thread-start!
               (make-thread
                (lambda ()
                  (let ((sn (object->serial-number obj)))
                    (mutex-lock! keep)
                    (mutex-unlock! keep)
                    sn))))))
         (thread-sleep! 0.015)
         (thread-base-priority-set! (current-thread) 100.0)
         (mutex-unlock! sm)
         (let ((intr-sn
                (thread-interrupt!
                 worker
                 (lambda ()
                   (set! owns-in-intr (eq? (mutex-state sm) (current-thread)))
                   (object->serial-number (vector 'nested-sn))))))
           (mutex-unlock! keep)
           (test-equal #f owns-in-intr)
           (test-assert (fixnum? intr-sn))
           (let ((w-sn (thread-join! worker 2.0 'timeout)))
             (test-assert (fixnum? w-sn))
             (test-assert (not (= intr-sn w-sn)))
             (test-equal obj (serial-number->object w-sn)))))))
   (lambda ()
     (thread-base-priority-set! (current-thread) orig))))

;; 2. Multi-hop delay-force chain memoization (4 hops) + exception + re-entry.
(let* ((calls 0)
       (leaf (delay 77))
       (mid2 (delay-force (begin (set! calls (+ calls 1)) leaf)))
       (mid1 (delay-force mid2))
       (root (delay-force mid1)))
  (test-equal 77 (force root))
  (test-equal 77 (force mid1))
  (test-equal 77 (force mid2))
  (test-equal 77 (force leaf))
  (test-equal 1 calls))

;; Re-entrant force of same promise from inside its own thunk (R7RS semantics).
(let* ((count 0)
       (p #f))
  (set! p (delay (begin
                   (set! count (+ count 1))
                   (if (> count 5)
                       count
                       (force p)))))
  (test-equal 6 (force p))
  (test-equal 6 (force p))
  (test-equal 6 count))

;; 3. Will finalizer escaping via call/cc must clear ##gc-finalizing guard
;;    so subsequent wills on the same thread still drain cleanly.
(let ((keep-w1 #f)
      (keep-w2 #f)
      (w2-ran #f))
  ;; Pass action from outside the (let ((o ...))) frame so interpreted closures
  ;; do not retain o in their lexical environment.
  (define (arm-will1 action)
    (let ((o (vector 'will-escape-obj)))
      (set! keep-w1 (make-will o action))))
  (define (arm-will2 action)
    (let ((o (vector 'will-second-obj)))
      (set! keep-w2 (make-will o action))))
  (let ((outcome
         (call-with-current-continuation
          (lambda (escape)
            (arm-will1 (lambda (_) (escape 'escaped-from-will)))
            (let loop ((n 0))
              (if (= n 15)
                  'timed-out
                  (begin
                    (##gc)
                    (thread-sleep! 0.005)
                    (loop (+ n 1)))))))))
    (test-equal 'escaped-from-will outcome))
  ;; Second will on the SAME thread must run (guard was not leaked on escape).
  (arm-will2 (lambda (_) (set! w2-ran #t)))
  (let loop ((n 0))
    (when (and (< n 15) (not w2-ran))
      (##gc)
      (thread-sleep! 0.005)
      (loop (+ n 1))))
  (test-equal #t w2-ran))

;; 4. Condvar wait + signal + priority-pinned interrupt window (zero lost wakeup).
(let ((m (make-mutex 'cv-win-m))
      (cv (make-condition-variable 'cv-win))
      (flag #f)
      (orig (thread-base-priority (current-thread))))
  (dynamic-wind
   (lambda () #f)
   (lambda ()
     (let loop ((round 0))
       (when (< round 15)
         (set! flag #f)
         (let* ((intr-ran #f)
                (waiter
                 (thread-start!
                  (make-thread
                   (lambda ()
                     (mutex-lock! m)
                     (let wait-loop ()
                       (unless flag
                         (mutex-unlock! m cv)
                         (mutex-lock! m)
                         (wait-loop)))
                     (mutex-unlock! m)
                     'woke)))))
           (thread-sleep! 0.005)
           (thread-base-priority-set! (current-thread) 100.0)
           (mutex-lock! m)
           (set! flag #t)
           (condition-variable-signal! cv)
           (mutex-unlock! m)
           (let ((res
                  (with-exception-catcher
                   (lambda (_) 'already-ended)
                   (lambda ()
                     (thread-interrupt! waiter (lambda () (set! intr-ran #t) 'intr-ok))))))
             (test-assert (or (eq? res 'intr-ok) (eq? res waiter) (eq? res 'already-ended)))
             (test-equal 'woke (thread-join! waiter 2.0 'timeout))))
         (loop (+ round 1)))))
   (lambda ()
     (thread-base-priority-set! (current-thread) orig))))

;; 5. thread-terminate! on a thread holding a mutex vs blocked on mutex-lock!.
(let ((m (make-mutex 'term-m))
      (locked-signal (make-mutex 'term-sig)))
  (mutex-lock! locked-signal)
  (let ((holder
         (thread-start!
          (make-thread
           (lambda ()
             (mutex-lock! m)
             (mutex-unlock! locked-signal)
             (thread-sleep! 5.0))))))
    (mutex-lock! locked-signal)
    (mutex-unlock! locked-signal)
    (thread-terminate! holder)
    (with-exception-catcher
     (lambda (e) (test-assert (terminated-thread-exception? e)))
     (lambda () (thread-join! holder 2.0)))
    (test-equal 'abandoned (mutex-state m))
    ;; Acquiring an abandoned mutex raises abandoned-mutex-exception and transfers ownership.
    (let ((saw-abandoned #f))
      (with-exception-catcher
       (lambda (e) (set! saw-abandoned (abandoned-mutex-exception? e)))
       (lambda () (mutex-lock! m)))
      (test-equal #t saw-abandoned)
      (test-equal (current-thread) (mutex-state m))
      (mutex-unlock! m)
      (test-equal 'not-abandoned (mutex-state m)))))

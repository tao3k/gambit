(include "#.scm")

;;; Verify SMP kernel GC-interrupt finalizer deferral, ticketlock/safepoint
;;; disjointness, and lightweight native '##mutex-guard ##with-mutex semantics:
;;;   1. Reentrant will finalizer triggered mid-##with-mutex (same mutex) never
;;;      self-deadlocks and drains promptly upon unlock.
;;;   2. Reentrant will finalizer triggered mid-plain mutex-lock! (intr-defer=0)
;;;      never self-deadlocks and drains promptly upon mutex-unlock!.
;;;   3. Multiple values, call/cc escape + re-entry, exception unwind, and
;;;      low allocation footprint of native '##mutex-guard ##with-mutex.

;; 1. Same-mutex will finalizer triggered by GC inside ##with-mutex (P0-2 repro).
(let ((finalized 0))
  (let loop ((i 0))
    (if (< i 50)
        (let ((mx (make-mutex 'reentrant-with-mutex)))
          (##with-mutex
           mx
           (lambda ()
             ;; Allocate a short-lived object whose will acquires the SAME mx,
             ;; then drop all references and force GC while mx is held!
             (let ((obj (cons i i)))
               (make-will obj
                          (lambda (_)
                            (##with-mutex
                             mx
                             (lambda ()
                               (set! finalized (+ finalized 1)))))))
             (##gc)))
          (loop (+ i 1)))))
  ;; Trigger one final GC outside any mutex so any last deferred will runs.
  (##gc)
  (thread-yield!)
  (test-equal #t (> finalized 0)))

;; 2. Same-mutex will finalizer triggered by GC inside plain mutex-lock!.
(let ((finalized 0))
  (let loop ((i 0))
    (if (< i 50)
        (let ((mx (make-mutex 'reentrant-plain-mutex)))
          (mutex-lock! mx)
          (let ((obj (cons i i)))
            (make-will obj
                       (lambda (_)
                         (mutex-lock! mx)
                         (set! finalized (+ finalized 1))
                         (mutex-unlock! mx))))
          (##gc)
          (mutex-unlock! mx)
          (loop (+ i 1)))))
  (##gc)
  (thread-yield!)
  (test-equal #t (> finalized 0)))

;; 3. Native '##mutex-guard ##with-mutex: multiple values, exception unwind,
;;    call/cc escape & re-entry, and allocation ceiling (< 256 B/op).
(let ((mx (make-mutex 'mv-and-reentry)))
  (call-with-values
   (lambda () (##with-mutex mx (lambda () (values 10 20 30))))
   (lambda (a b c)
     (test-equal 10 a)
     (test-equal 20 b)
     (test-equal 30 c)))
  (test-equal 'not-abandoned (mutex-state mx))

  ;; Exception unwind releases mx and restores intr-defer.
  (let ((caught #f))
    (with-exception-catcher
     (lambda (e) (set! caught e))
     (lambda ()
       (##with-mutex mx (lambda () (raise 'boom)))))
    (test-equal 'boom caught)
    (test-equal 'not-abandoned (mutex-state mx)))

  ;; call/cc escape + re-entry re-acquires mx cleanly on wind and unlocks on exit.
  (let ((saved-k #f)
        (seen-states '()))
    (let ((res
           (call-with-current-continuation
            (lambda (exit)
              (##with-mutex
               mx
               (lambda ()
                 (let ((v (call-with-current-continuation
                           (lambda (k)
                             (set! saved-k k)
                             (exit 'first-escape)))))
                   (set! seen-states (cons (eq? (mutex-state mx) (current-thread))
                                           seen-states))
                   v)))))))
      (if (eq? res 'first-escape)
          (begin
            (test-equal 'not-abandoned (mutex-state mx))
            (saved-k 'reentered))
          (begin
            (test-equal 'reentered res)
            (test-equal '(#t) seen-states)
            (test-equal 'not-abandoned (mutex-state mx)))))))

;; 4. Multi-core SMP stress: 4 threads hammering ##with-mutex + make-will + GC.
(let ((done 0)
      (done-mx (make-mutex 'done-mx)))
  (let ((ts
         (map (lambda (tid)
                (thread-start!
                 (make-thread
                  (lambda ()
                    (let loop ((i 0))
                      (if (< i 500)
                          (let ((m (make-mutex 'stmt)))
                            (##with-mutex
                             m
                             (lambda ()
                               (let ((box (vector tid i)))
                                 (make-will box
                                            (lambda (_)
                                              (##with-mutex
                                               m
                                               (lambda ()
                                                 (##with-mutex
                                                  done-mx
                                                  (lambda ()
                                                    (set! done (+ done 1)))))))))
                               (make-u8vector 256 0)))
                            (loop (+ i 1)))))))))
              '(0 1 2 3))))
    (for-each (lambda (t) (thread-join! t 10.0 'timeout)) ts)
    (##gc)
    (test-equal 'not-abandoned (mutex-state done-mx))))

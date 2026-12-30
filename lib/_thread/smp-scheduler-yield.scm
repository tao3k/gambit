;;;----------------------------------------------------------------------------

;; The procedure thread-yield! is called by a running thread when it
;; wants to allow other runnable threads of equal or higher priority,
;; on the same processor, to run.  thread-yield! is called when the
;; thread's quantum is over, and it can also be called explicitly by
;; the program.  The current thread will keep on running if there are
;; no other runnable threads of equal or higher priority.

(define-prim (thread-yield!)

  (##declare (not interrupts-enabled))

  (##thread-yield!))

(define-prim (##thread-yield!)

  (##declare (not interrupts-enabled))

  ;; acquire low-level lock of the thread
  (macro-lock-current-thread!)

  ;; acquire low-level lock of the processor
  (macro-lock-current-processor!)

  ;; Check if there are other runnable threads.

  (macro-if-btq-next
   (macro-current-processor)
   next-thread

   (begin

     ;; There are other runnable threads, so switch to running
     ;; the next runnable thread.

     (macro-thread-save!

      (lambda (current-thread)

        ;;TODO: reenable
        ;;(macro-thread-unboost-and-clear-quantum-used! current-thread)

        (macro-thread-resume-thunk-set!
         current-thread
         ##thread-void-action!)

        (macro-add-thread-to-run-queue-of-current-processor-without-locking! current-thread)

        ;; thread is no longer the current thread
        (macro-processor-current-thread-set!
         (macro-current-processor)
         #f)

        ;; release low-level lock of the thread
        (macro-unlock-thread! current-thread)

        ;; schedule next runnable thread
        (##thread-schedule-with-acquired-processor!))))

   (begin

     ;; Fast case where only the current thread is runnable.

     ;;TODO: reenable
     ;;(macro-thread-unboost-and-clear-quantum-used! (macro-current-thread))

     ;; release low-level lock of processor
     (macro-unlock-current-processor!)

     ;; release low-level lock of the thread
     (macro-unlock-current-thread!)

     (##void))))

;;;----------------------------------------------------------------------------

;; The procedure thread-sleep! causes the current thread to suspend
;; execution until the timeout is reached. The timeout can be a real
;; number expressing a relative time in seconds, or a time object
;; representing an absolute time on the time line.

(define-prim (thread-sleep! absrel-timeout)

  (##declare (not interrupts-enabled))

  (macro-force-vars (absrel-timeout)
    (macro-check-absrel-time
     absrel-timeout
     1
     (thread-sleep! absrel-timeout)
     (##thread-sleep! absrel-timeout))))

(define-prim (##thread-sleep! absrel-timeout)

  (##declare (not interrupts-enabled))

  ;; convert absrel-timeout to an absolute timeout and check if
  ;; timeout has already been reached.

  (let ((timeout (##absrel-timeout->timeout absrel-timeout)))
    (if timeout ;; timeout not reached yet?

        (let try-again ()

          ;; acquire low-level lock of the current thread
          (macro-lock-current-thread!)

          (let ((result
                 (macro-thread-save!

                  (lambda (current-thread timeout)

                    ;; setup restart of sleep as default action
                    (macro-thread-resume-thunk-set!
                     current-thread
                     ##thread-void-action!)

                    ;;TODO:reenable
                    #;
                    (macro-thread-unboost-and-clear-quantum-used!
                    current-thread)

                    ;; acquire low-level lock of processor
                    (macro-lock-current-processor!)

                    ;; thread is no longer the current thread
                    (macro-processor-current-thread-set!
                     (macro-current-processor)
                     #f)

                    ;; When timeout = #t it means there is "no timeout".
                    ;; This should never happen, but for symmetry with
                    ;; other time limited operations it is tested here.

                    (if (##not (##eq? timeout #t))
                        (begin

                          ;; save current thread's timeout
                          (macro-thread-timeout-set!
                           current-thread
                           timeout)

                          ;; add current thread to timeout queue
                          (##toq-insert!
                           (macro-current-processor)
                           current-thread)))

                    ;; release low-level lock of the current thread
                    (macro-unlock-thread! current-thread)

                    ;; schedule next runnable thread
                    (##thread-schedule-with-acquired-processor!))

                  timeout)))

            (if (##eq? result (##void))
                (try-again)
                (##void))))

          (##void))))

;;;----------------------------------------------------------------------------

;; The procedure thread-state returns the state of the thread, which
;; is one of the following:
;;
;;  - thread-state-uninitialized          thread is uninitialized
;;  - thread-state-initialized            thread is initialized but not started
;;  - thread-state-waiting                thread is started and waiting
;;  - thread-state-running                thread is running on a processor
;;  - thread-state-normally-terminated    thread terminated normally
;;  - thread-state-abnormally-terminated  thread terminated with an exception

(define-prim (thread-state thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-state thread)
      (##thread-state thread))))

(define-prim (##thread-state thread)

  (##declare (not interrupts-enabled))

  ;; acquire low-level lock of the thread
  (macro-lock-thread! thread)

  (cond ((##not (macro-initialized-thread? thread))

         ;; release low-level lock of the thread
         (macro-unlock-thread! thread)

         (macro-make-constant-thread-state-uninitialized))

        ((##not (macro-started-thread? thread))

         ;; release low-level lock of the thread
         (macro-unlock-thread! thread)

         (macro-make-constant-thread-state-initialized))

        ((macro-terminated-thread-given-initialized? thread)
         (if (macro-thread-exception? thread)

             (let ((result (macro-thread-result thread)))

               ;; release low-level lock of the thread
               (macro-unlock-thread! thread)

               (macro-make-thread-state-abnormally-terminated result))

             (let ((result (macro-thread-result thread)))

               ;; release low-level lock of the thread
               (macro-unlock-thread! thread)

               (macro-make-thread-state-normally-terminated result))))

        (else
         (let ((last-processor (macro-thread-last-processor thread)))
           (macro-lock-processor! last-processor)
           (let ((last-processor-current-thread
                  (macro-processor-current-thread last-processor)))
             (macro-unlock-processor! last-processor)
             (if (##eq? thread last-processor-current-thread)

                 (begin

                   ;; release low-level lock of the thread
                   (macro-unlock-thread! thread)

                   (macro-make-thread-state-running last-processor))

                 (let* ((btq
                         (macro-thread->btq thread))
                        (toq
                         (macro-thread->toq thread))
                        (timeout
                         (and toq
                              (macro-timeout (macro-thread-floats thread))))
                        (waiting-for
                         (if (and (macro-condvar? btq)
                                  (##io-condvar? btq))
                             (##io-condvar-port btq)
                             btq)))

                   ;; release low-level lock of the thread
                   (macro-unlock-thread! thread)

                   (macro-make-thread-state-waiting
                    waiting-for
                    (and timeout
                         (macro-make-time timeout #f #f #f))))))))))

;;;----------------------------------------------------------------------------

;; The procedure thread-quantum returns the quantum of the thread.

(define-prim (thread-quantum thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-quantum thread)
      (begin
        (macro-lock-thread! thread)
        (macro-check-initialized-thread thread (thread-quantum thread)
          (let ((result (macro-thread-quantum thread)))
            (macro-unlock-thread! thread)
            result))))))

;; The procedure thread-quantum-set! changes the quantum of the thread
;; and reschedules the thread according to its new quantum.

(define-prim (thread-quantum-set! thread quantum)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread quantum)
    (macro-check-thread thread 1 (thread-quantum-set! thread quantum)
      (macro-check-real
        quantum
        2
        (thread-quantum-set! thread quantum)
        (let ((q (macro-real->inexact quantum)))
          (if (##flnegative? q)
              (##raise-range-exception 2 thread-quantum-set! thread quantum)
              (begin
                (macro-lock-thread! thread)
                (macro-check-initialized-thread
                  thread
                  (thread-quantum-set! thread quantum)
                  (##thread-quantum-set-locked! thread q)))))))))

(define-prim (##thread-quantum-set! thread quantum)

  (##declare (not interrupts-enabled))

  ;; acquire low-level lock of the thread
  (macro-lock-thread! thread)

  (##thread-quantum-set-locked! thread quantum))

(define-prim (##thread-quantum-set-locked! thread quantum)

  (##declare (not interrupts-enabled))

  ;; Assumes that exclusive access to the thread has been acquired.

  (macro-thread-quantum-set! thread quantum)

  ;; release low-level lock of the thread
  (macro-unlock-thread! thread)

  ;; check if the current thread's quantum is now over

  (if (and (##eq? thread (macro-current-thread))
           (##not (##fl< (macro-thread-quantum-used thread) quantum)))
      (##thread-yield!)
      (##void)))

;;;----------------------------------------------------------------------------

;; The procedure thread-base-priority returns the base priority of the
;; thread.

(define-prim (thread-base-priority thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-base-priority thread)
      (begin
        (macro-lock-thread! thread)
        (macro-check-initialized-thread thread (thread-base-priority thread)
          (let ((result (macro-thread-base-priority thread)))
            (macro-unlock-thread! thread)
            result))))))

;; The procedure thread-base-priority-set! changes the base priority
;; of the thread and reschedules the thread according to its new
;; effective priority.

(define-prim (thread-base-priority-set! thread base-priority)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread base-priority)
    (macro-check-thread
      thread
      1
      (thread-base-priority-set! thread base-priority)
      (macro-check-real
        base-priority
        2
        (thread-base-priority-set! thread base-priority)
        (begin
          (macro-lock-thread! thread)
          (macro-check-initialized-thread
            thread
            (thread-base-priority-set! thread base-priority)
            (##thread-base-priority-set-locked!
             thread
             (macro-real->inexact base-priority))))))))

(define-prim (##thread-base-priority-set! thread base-priority)

  (##declare (not interrupts-enabled))

  ;; acquire low-level lock of the thread
  (macro-lock-thread! thread)

  (##thread-base-priority-set-locked! thread base-priority))

(define-prim (##thread-base-priority-set-locked! thread base-priority)

  (##declare (not interrupts-enabled))

  ;; Assumes that exclusive access to the thread has been acquired.

  (let ((floats (macro-thread-floats thread)))

    ;; save old boosted priority for ##thread-boosted-priority-changed!

    (macro-temp-set!
     (macro-thread-floats (macro-current-processor))
     (macro-boosted-priority floats))

    (if (##fl= (macro-base-priority floats)
               (macro-boosted-priority floats))
        (macro-boosted-priority-set!
         floats
         base-priority)
        (macro-boosted-priority-set!
         floats
         (##fl+ base-priority
                (macro-priority-boost floats))))

    (macro-base-priority-set! floats base-priority)

    (##thread-boosted-priority-changed! thread) ;;TOO:integrate rescheduling

    ;; the change of priority may have made a higher priority
    ;; thread runnable, check for this

    (macro-thread-reschedule-if-needed!)))

;; The procedure thread-priority-boot returns the priority boost of
;; the thread.

(define-prim (thread-priority-boost thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-priority-boost thread)
      (begin
        (macro-lock-thread! thread)
        (macro-check-initialized-thread thread (thread-priority-boost thread)
          (let ((result (macro-thread-priority-boost thread)))
            (macro-unlock-thread! thread)
            result))))))

;; The procedure thread-priority-boost-set! changes the priority boost
;; of the thread and reschedules the thread according to its new
;; effective priority.

(define-prim (thread-priority-boost-set! thread priority-boost)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread priority-boost)
    (macro-check-thread
     thread
     1
     (thread-priority-boost-set! thread priority-boost)
     (macro-check-real
      priority-boost
      2
      (thread-priority-boost-set! thread priority-boost)
      (let ((b (macro-real->inexact priority-boost)))
        (if (##flnegative? b)
          (##raise-range-exception 2
                                   thread-priority-boost-set!
                                   thread
                                   priority-boost)
          (begin
            (macro-lock-thread! thread)
            (macro-check-initialized-thread
              thread
              (thread-priority-boost-set! thread priority-boost)
              (##thread-priority-boost-set-locked! thread b)))))))))

(define-prim (##thread-priority-boost-set! thread priority-boost)

  (##declare (not interrupts-enabled))

  ;; acquire low-level lock of the thread
  (macro-lock-thread! thread)

  (##thread-priority-boost-set-locked! thread priority-boost))

(define-prim (##thread-priority-boost-set-locked! thread priority-boost)

  (##declare (not interrupts-enabled))

  ;; Assumes that exclusive access to the thread has been acquired.

  (let ((floats (macro-thread-floats thread)))

    (macro-priority-boost-set! floats priority-boost)

    (if (##fl= (macro-base-priority floats)
               (macro-boosted-priority floats))

      (##void)

      (begin

        ;; save old boosted priority for ##thread-boosted-priority-changed!

        (macro-temp-set!
         (macro-thread-floats (macro-current-processor))
         (macro-boosted-priority floats))

        (macro-boosted-priority-set!
         floats
         (##fl+ (macro-base-priority floats)
                priority-boost))

        (##thread-boosted-priority-changed! thread)

        ;; the change of priority may have made a higher priority
        ;; thread runnable, check for this

        (macro-thread-reschedule-if-needed!)))))

(define-prim (##thread-boosted-priority-changed! thread)

  (##declare (not interrupts-enabled))

  (let ((floats (macro-thread-floats thread)))
    (cond ((##fl<
            (macro-effective-priority floats)
            (macro-boosted-priority floats))
           (macro-effective-priority-set!
            floats
            (macro-boosted-priority floats))
           (##thread-effective-priority-changed! thread #t))
          ((##fl=
            (macro-effective-priority floats)
            (macro-temp (macro-thread-floats (macro-current-processor))))
           (##thread-effective-priority-downgrade! thread)))))

(define-prim (##thread-effective-priority-changed! thread effective-priority-increased?)

  (##declare (not interrupts-enabled))

  (if (macro-toq-parent thread)
    (##toq-reposition! thread)) ;; reposition thread in the toq it is in

  (if (macro-btq-parent thread)
    (begin
      (##btq-reposition! thread) ;; reposition thread in the btq it is in

      ;; make sure the owner of the blocked thread queue
      ;; (i.e. mutex, condvar, etc) inherits the thread's effective
      ;; priority

      (let ((owner (macro-btq-owner (macro-thread->btq thread))))
        (if (macro-thread? owner)
          (if effective-priority-increased?
            (macro-thread-inherit-priority! owner thread)
            (##thread-effective-priority-downgrade! owner)))))))

;; (##thread-effective-priority-downgrade! thread) is called to
;; recompute the effective priority of a thread.  It is only called in
;; situations where the new effective priority is no more than the old
;; one.

(define-prim (##thread-effective-priority-downgrade! thread)

  (##declare (not interrupts-enabled))

  (let ((floats (macro-thread-floats thread)))

    ;; save old effective priority for later

    (macro-temp-set!
     (macro-thread-floats (macro-current-processor))
     (macro-effective-priority floats))

    ;; compute the maximum of the boosted priority and the
    ;; effective priority of all the threads in blocked thread
    ;; queues (i.e. mutexes, condvars, etc) owned by the thread

    (macro-effective-priority-set!
     floats
     (macro-boosted-priority floats))

    (let loop ((btq (macro-btq-deq-next thread)))
      (if (##not (##eq? btq thread))
          (macro-if-btq-next
           btq
           next
           (let ((next-floats (macro-thread-floats next)))
             (if (##fl< (macro-effective-priority floats)
                        (macro-effective-priority next-floats))
                 (macro-effective-priority-set!
                  floats
                  (macro-effective-priority next-floats)))))
          (loop (macro-btq-deq-next btq))))

    (if (##not (##fl=
                (macro-temp (macro-thread-floats (macro-current-processor)))
                (macro-effective-priority floats)))
      (##thread-effective-priority-changed! thread #f))))


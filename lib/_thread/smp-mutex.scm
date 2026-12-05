;;;----------------------------------------------------------------------------

;;; Implementation of mutexes.

(define-prim (make-mutex #!optional (n (macro-absent-obj)))

  (##declare (not interrupts-enabled))

  (macro-force-vars (n)
    (let ((name
           (if (##eq? n (macro-absent-obj))
             (##void)
             n)))
      (##make-mutex name))))

(define-prim (##make-mutex name)

  (##declare (not interrupts-enabled))

  (macro-make-mutex name))

(define-prim (mutex? obj)

  (##declare (not interrupts-enabled))

  (macro-force-vars (obj)
    (macro-mutex? obj)))

(define-prim (mutex-name mutex)

  (##declare (not interrupts-enabled))

  (macro-force-vars (mutex)
    (macro-check-mutex mutex 1 (mutex-name mutex)
      (macro-mutex-name mutex))))

(define-prim (mutex-specific mutex)

  (##declare (not interrupts-enabled))

  (macro-force-vars (mutex)
    (macro-check-mutex mutex 1 (mutex-specific mutex)
      (macro-mutex-specific mutex))))

(define-prim (mutex-specific-set! mutex obj)

  (##declare (not interrupts-enabled))

  (macro-force-vars (mutex)
    (macro-check-mutex mutex 1 (mutex-specific-set! mutex obj)
      (begin
        (macro-mutex-specific-set! mutex obj)
        (##void)))))

(define-prim (##mutex-state mutex)

  (##declare (not interrupts-enabled))

  (macro-lock-mutex! mutex)
  (let ((result (macro-btq-owner mutex)))
    (macro-unlock-mutex! mutex)
    result))

(define-prim (mutex-state mutex)

  (##declare (not interrupts-enabled))

  (macro-force-vars (mutex)
    (macro-check-mutex mutex 1 (mutex-state mutex)
      (##mutex-state mutex))))

(define-prim (##mutex-lock-public-slow! mutex absrel-timeout thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (mutex absrel-timeout thread)
    (macro-check-mutex mutex 1 (mutex-lock! mutex absrel-timeout thread)
      (cond ((##eq? absrel-timeout (macro-absent-obj))
             (macro-mutex-lock! mutex #f (macro-current-thread)))
            ((##not absrel-timeout)
             (cond ((##eq? thread (macro-absent-obj))
                    (macro-mutex-lock! mutex #f (macro-current-thread)))
                   ((##not thread)
                    (macro-mutex-lock-anonymously! mutex absrel-timeout))
                   (else
                    (macro-check-thread
                     thread
                     1
                     (mutex-lock! mutex absrel-timeout thread)
                     (begin
                       (macro-lock-thread! thread)
                       (macro-check-initialized-thread
                         thread
                         (mutex-lock! mutex absrel-timeout thread)
                         (begin
                           (macro-unlock-thread! thread)
                           (macro-mutex-lock! mutex absrel-timeout thread))))))));;TODO: merge unlock and lock
            ((macro-absrel-time? absrel-timeout)
             (cond ((##eq? thread (macro-absent-obj))
                    (macro-mutex-lock!
                     mutex
                     absrel-timeout
                     (macro-current-thread)))
                   ((##not thread)
                    (macro-mutex-lock-anonymously!
                     mutex
                     absrel-timeout))
                   (else
                    (macro-check-thread
                     thread
                     3
                     (mutex-lock! mutex absrel-timeout thread)
                     (begin
                       (macro-lock-thread! thread)
                       (macro-check-initialized-thread
                         thread
                         (mutex-lock! mutex absrel-timeout thread)
                         (begin
                           (macro-unlock-thread! thread)
                           ;;TODO:merge unlock and lock
                           (macro-mutex-lock!
                            mutex
                            absrel-timeout
                            thread))))))))
            (else
             (##fail-check-absrel-time-or-false
              2
              mutex-lock!
              mutex
              absrel-timeout
              thread))))))

(define-prim (mutex-lock!
              mutex
              #!optional
              (absrel-timeout (macro-absent-obj))
              (thread (macro-absent-obj)))

  (##declare (not interrupts-enabled))

  (if (##eq? absrel-timeout (macro-absent-obj))
      (if (macro-mutex-direct? mutex)
          (macro-mutex-lock! mutex #f (macro-current-thread))
          (##mutex-lock-public-slow! mutex (macro-absent-obj) (macro-absent-obj)))
      (##mutex-lock-public-slow! mutex absrel-timeout thread)))

(define-prim (##mutex-unlock-public-slow! mutex condvar absrel-timeout)

  (##declare (not interrupts-enabled))

  (macro-force-vars (mutex condvar absrel-timeout)
    (macro-check-mutex
     mutex
     1
     (mutex-unlock! mutex condvar absrel-timeout)
     (if (##eq? condvar (macro-absent-obj))
       (macro-mutex-unlock! mutex)
       (macro-check-condvar
        condvar
        2
        (mutex-unlock! mutex condvar absrel-timeout)
        (cond ((or (##eq? absrel-timeout (macro-absent-obj))
                   (##not absrel-timeout))
               (##mutex-signal-and-condvar-wait! mutex condvar #t))
              ((macro-absrel-time? absrel-timeout)
               (let ((timeout (##absrel-timeout->timeout absrel-timeout)))
                 (##mutex-signal-and-condvar-wait!
                  mutex
                  condvar
                  timeout)))
              (else
               (##fail-check-absrel-time-or-false
                3
                mutex-unlock!
                mutex
                condvar
                absrel-timeout))))))))

(define-prim (mutex-unlock!
              mutex
              #!optional
              (condvar (macro-absent-obj))
              (absrel-timeout (macro-absent-obj)))

  (##declare (not interrupts-enabled))

  (if (##eq? condvar (macro-absent-obj))
      (if (macro-mutex-direct? mutex)
          (macro-mutex-unlock! mutex)
          (##mutex-unlock-public-slow! mutex (macro-absent-obj) (macro-absent-obj)))
      (##mutex-unlock-public-slow! mutex condvar absrel-timeout)))

;; Defensive cold helper invoked by macro-mutex-unlock-anonymous! if an
;; anonymously unlocked mutex unexpectedly carries a thread owner.
(define-prim (##mutex-unlock-thread-owner-slow! mutex owner)

  (##declare (not interrupts-enabled))

  (macro-lock-thread! owner)
  (macro-btq-deq-remove! mutex)
  (macro-btq-unlink! mutex (macro-mutex-state-not-abandoned))
  (macro-unlock-thread! owner)
  (macro-unlock-mutex! mutex)
  (##void))

;; The call (##mutex-lock-out-of-line! mutex absrel-timeout new-owner)
;; causes the current thread to attempt locking the mutex.  The
;; current thread will wait up to the indicated timeout for the mutex
;; to be in an unlocked state, and ##mutex-lock-out-of-line! will
;; return #f if the timeout is reached.  Otherwise the mutex will be
;; locked and ##mutex-lock-out-of-line! will return #t after the
;; thread passed in the new-owner parameter (if not #f) has been made
;; the mutex's owner.

(define-prim (##mutex-lock-anonymously-out-of-line! mutex absrel-timeout)
  (##declare (not interrupts-enabled))
  (##mutex-lock-unlocked-owner-out-of-line! mutex absrel-timeout #f))

(define-prim (##mutex-lock-out-of-line! mutex absrel-timeout new-owner)

  (##declare (not interrupts-enabled))

  ;; Assumes that the low-level lock of the mutex is acquired and, when
  ;; new-owner is not #f, the low-level lock of new-owner is acquired.

  (if new-owner
      (macro-unlock-thread! new-owner))

  (##mutex-lock-unlocked-owner-out-of-line! mutex absrel-timeout new-owner))

(define-prim (##mutex-lock-unlocked-owner-out-of-line! mutex absrel-timeout new-owner)

  (##declare (not interrupts-enabled))

  ;; Assumes that only the low-level lock of the mutex is acquired.

  (let ((timeout
         (if (##not absrel-timeout)

             #t ;; no timeout

             (begin

               ;; The timeout must be computed with a call to
               ;; ##absrel-timeout->timeout, but because this might be
               ;; interrupted, we must release all locks currently
               ;; held.

               ;; release low-level lock of mutex
               (macro-unlock-mutex! mutex)

               (let ((timeout (##absrel-timeout->timeout absrel-timeout)))

                 ;; acquire low-level lock of mutex
                 (macro-lock-mutex! mutex)

                 timeout)))))

    ;; Immediate outcomes use the same ownership transfer as registration.
    ;; A real wait captures its caller once, after releasing the mutex lock.
    (let ((owner (macro-btq-owner mutex)))
      (cond ((or (##eq? owner (macro-mutex-state-not-abandoned))
                 (##eq? owner (macro-mutex-state-abandoned)))
             (##mutex-acquire-with-acquired-lock! mutex new-owner))
            ((##not timeout)
             (macro-unlock-mutex! mutex)
             #f)
            (else
             (macro-unlock-mutex! mutex)
             (##mutex-wait! mutex timeout new-owner))))))

(define-prim (##mutex-acquire-with-acquired-lock! mutex new-owner)
  (##declare (not interrupts-enabled))
  (let ((current-thread (macro-current-thread)))
    (cond ((and current-thread new-owner)
           (##lock-2-threads! current-thread new-owner))
          (new-owner
           (macro-lock-thread! new-owner))
          (current-thread
           (macro-lock-thread! current-thread)))

    (let ((state
           (if new-owner

               ;; check if new owner thread is terminated
               (if (macro-thread-end-condvar new-owner)

                   (begin

                     ;; Thread is not terminated.

                     ;; thread becomes the mutex's owner
                     (macro-btq-link! mutex new-owner)

                     ;; release low-level lock of thread
                     (if (##not (##eq? new-owner
                                       current-thread))
                         (macro-unlock-thread! new-owner))

                     new-owner)

                   (begin

                     ;; Thread is terminated.

                     ;; release low-level lock of thread
                     (if (##not (##eq? new-owner
                                       current-thread))
                         (macro-unlock-thread! new-owner))

                     ;; change the mutex's state to
                     ;; abandoned
                     (macro-btq-owner-set!
                      mutex
                      (macro-mutex-state-abandoned))

                     (macro-mutex-state-abandoned)))

               (begin

                 ;; change the mutex's state to not-owned
                 (macro-btq-owner-set!
                  mutex
                  (macro-mutex-state-not-owned))

                 (macro-mutex-state-not-owned)))))

      ;; release low-level lock of current thread
      (if current-thread
          (macro-unlock-thread! current-thread))

      ;; release low-level lock of mutex
      (macro-unlock-mutex! mutex)

      ;; check if abandoned mutex exception needs
      ;; to be raised
      (if (##eq? state (macro-mutex-state-abandoned))
          (##thread-abandoned-mutex-action!)
          #t))))

(define-prim (##mutex-wait! mutex timeout new-owner)
  (##declare (not interrupts-enabled))
  (##continuation-capture
   (lambda (wait mutex timeout new-owner)
     ;; Internal frame root, like Thread.cont; user captures retain denv.
     (##continuation-denv-set! wait #f)
     (letrec ((resume
               (lambda (#!optional (current-thread #f))
                 (if current-thread
                     (##mutex-wait-register! current-thread mutex timeout
                                            new-owner resume)
                     (##thread-park! wait resume)))))
       (resume)))
   mutex timeout new-owner))

(define-prim (##mutex-wait-register! current-thread mutex timeout new-owner resume)
  (##declare (not interrupts-enabled))
  ;; Physical registration uses the current live Thread; the logical owner
  ;; argument remains captured independently, including after multi-shot reentry.
  (macro-lock-mutex! mutex)
  (let ((owner (macro-btq-owner mutex)))
    (cond ((or (##eq? owner (macro-mutex-state-not-abandoned))
               (##eq? owner (macro-mutex-state-abandoned)))
           (macro-thread-resume-thunk-set! current-thread ##thread-void-action!)
           (macro-thread-restore!
            current-thread
            (lambda (mutex new-owner)
              (##mutex-acquire-with-acquired-lock! mutex new-owner))
            mutex new-owner))
          ((##not timeout)
           (macro-thread-resume-thunk-set! current-thread ##thread-void-action!)
           (macro-unlock-mutex! mutex)
           (macro-thread-restore! current-thread ##thread-timeout-action!))
          (else
           (if new-owner
               (##lock-2-threads! current-thread new-owner)
               (macro-lock-thread! current-thread))
           (macro-thread-result-set! current-thread new-owner)
           (##thread-btq-insert! mutex current-thread)
           (macro-lock-current-processor!)
           (macro-processor-current-thread-set! (macro-current-processor) #f)
           (if (##not (##eq? timeout #t))
               (begin
                 (macro-thread-timeout-set! current-thread timeout)
                 (##toq-insert! (macro-current-processor) current-thread)))
           (macro-thread-resume-thunk-set! current-thread resume)
           (if (and new-owner (##not (##eq? new-owner current-thread)))
               (macro-unlock-thread! new-owner))
           (macro-unlock-thread! current-thread)
           (macro-unlock-mutex! mutex)
           (##thread-schedule-with-acquired-processor!)))))


(define-prim (##mutex-unlock-toq-remove! thread)
  (##declare (not interrupts-enabled))
  ;; Assumes mutex and thread low-level locks are held.
  (macro-thread-toq-remove-if-in-toq! thread))

(define-prim (##mutex-unlock-out-of-line-general! mutex first-thread)

  (##declare (not interrupts-enabled))

  ;; Assumes that the low-level lock of the mutex is acquired.

  (let* ((new-owner (macro-thread-result first-thread)) ;; fetch saved new owner
         (x (macro-btq-owner mutex)) ;; get current owner if any
         (current-owner (and (macro-mutex-thread-owner? x) x)))

    ;; acquire low-level locks of first-thread, new-owner and current-owner
    (##lock-3-threads! first-thread new-owner current-owner)

    ;; remove mutex from the set of mutexes owned by the owner thread
    (if current-owner
        (macro-btq-deq-remove! mutex))

    ;; remove first-thread from mutex's blocked thread queue
    (##thread-btq-remove! first-thread)

    ;; if first-thread was blocked doing a time limited mutex-lock! then
    ;; remove it from the timeout queue
    (macro-thread-toq-remove-if-in-toq! first-thread)

    (if new-owner

        (begin

          ;; The mutex-lock! operation specified a new-owner thread.

          ;; check if the new-owner thread terminated
          (if (macro-thread-end-condvar new-owner)

              (begin

                ;; The new-owner thread is not terminated.

                ;; new-owner becomes the mutex's owner
                (macro-btq-link! mutex new-owner)

                ;; the new-owner inherits the priority of the thread
                ;; that is next in line to wake up on the mutex
                ;;TODO: reenable
                #;
                (macro-if-btq-next
                mutex
                new-next-thread
                (macro-thread-inherit-priority! new-owner new-next-thread))

                (macro-thread-resume-thunk-set!
                 first-thread
                 ##thread-locked-mutex-action!))

              (begin

                ;; The new-owner thread is terminated.

                ;; change mutex state to unlocked/abandoned
                (macro-btq-unlink! mutex (macro-mutex-state-abandoned))

                (macro-thread-resume-thunk-set!
                 first-thread
                 ##thread-abandoned-mutex-action!))))

        (begin

          ;; The mutex-lock! operation did not specify a new-owner thread.

          ;; change mutex state to locked/not-owned
          (macro-btq-unlink! mutex (macro-mutex-state-not-owned))

          (macro-thread-resume-thunk-set!
           first-thread
           ##thread-locked-mutex-action!)))

    (macro-add-thread-to-run-queue-of-current-processor-preferably! first-thread)

    ;;TODO: this seems slower
    #;(macro-add-thread-to-run-queue-of-some-processor! first-thread)

    ;; release low-level locks of first-thread, new-owner and current-owner
    (##unlock-3-threads! first-thread new-owner current-owner)

    ;; release low-level lock of mutex
    (macro-unlock-mutex! mutex)

    (##void)))

(define-prim (##mutex-unlock-out-of-line! mutex first-thread)

  (##declare (not interrupts-enabled))

  ;; Assumes that the low-level lock of the mutex is acquired.

  ;; There is at least one thread waiting on the mutex, and
  ;; first-thread is the next in line to wake up.

  (if (##c-code
       "___RESULT = (___conc_mutex_unlock_handoff_kind(
                       (___ARG1 != ___FAL) ? 1 : 0,
                       ___SYMBOLP(___ARG2) ? 0 : 1,
                       0) == 0u) ? ___TRU : ___FAL;"
       (macro-thread-result first-thread)
       (macro-btq-owner mutex))
      (begin
        ;; Fast anonymous handoff (mailbox / unowned mutex): lock only
        ;; first-thread, check timeout-queue membership while locked, unlink
        ;; mutex directly to not-owned, and enqueue waiter locally.
        (macro-lock-thread! first-thread)
        (if (##c-code
             "___RESULT = (___conc_mutex_unlock_handoff_kind(
                             0, 0,
                             (___ARG1 != ___FAL) ? 1 : 0) != 0u) ? ___TRU : ___FAL;"
             (macro-toq-parent first-thread))
            (##mutex-unlock-toq-remove! first-thread))
        (##thread-btq-remove! first-thread)
        (macro-btq-unlink! mutex (macro-mutex-state-not-owned))
        (macro-thread-resume-thunk-set!
         first-thread
         ##thread-locked-mutex-action!)
        (macro-add-thread-to-run-queue-of-current-processor-preferably! first-thread)
        (macro-unlock-thread! first-thread)
        (macro-unlock-mutex! mutex)
        (##void))
      (##mutex-unlock-out-of-line-general! mutex first-thread)))

(define-prim (##mutex-signal! mutex thread abandoned?)

  (##declare (not interrupts-enabled))

  ;; Assumes that the low-level locks of the mutex and thread are acquired.

  (##mutex-signal-no-reschedule! mutex thread abandoned?)

  ;; check if the call to ##mutex-signal-no-reschedule! caused a
  ;; higher priority thread to become runnable

  ;;TODO: fix me
  #;
  (macro-thread-reschedule-if-needed!))

(define-prim (##mutex-signal-no-reschedule! mutex thread abandoned?)

  (##declare (not interrupts-enabled))

  ;; Assumes that the low-level locks of the mutex and thread are acquired.

  (let ((new-owner (macro-thread-result thread))) ;; fetch saved new owner

    ;; Acquire (thread, new-owner) in canonical ##object-before? order while
    ;; keeping mutex locked so thread cannot be concurrently removed from btq.
    (if (and new-owner (##not (##eq? new-owner thread)))
        (begin
          (macro-unlock-thread! thread)
          (##lock-2-threads! thread new-owner)))

    ;; remove thread from mutex's blocked thread queue
    (##thread-btq-remove! thread)

    (macro-btq-owner-set! mutex (macro-mutex-state-not-owned))

    (if new-owner

        (begin

          ;; the mutex-lock! operation specified a new-owner thread

          ;; is the new-owner thread terminated?
          (if (macro-thread-end-condvar new-owner)

              (begin

                ;; the new-owner thread is not terminated

                ;; new-owner becomes the mutex's owner
                (macro-btq-link! mutex new-owner)

                ;; the new-owner inherits the priority of the thread
                ;; that is next in line to wake up on the mutex
                ;;TODO: reenable
                #;
                (macro-if-btq-next
                mutex
                new-next-thread
                (macro-thread-inherit-priority! new-owner new-next-thread)))

              (begin

                ;; the new-owner thread is terminated

                ;; change mutex state to unlocked/abandoned
                (macro-btq-unlink! mutex (macro-mutex-state-abandoned))))

          (if (##not (##eq? new-owner thread))
              (macro-unlock-thread! new-owner)))

        (begin

          ;; the mutex-lock! operation did not specify a new-owner thread

          ;; change mutex state to locked/not-owned
          (macro-btq-unlink! mutex (macro-mutex-state-not-owned)))))

  ;; release low-level lock of mutex
  (macro-unlock-mutex! mutex)

  (macro-thread-result-set! thread #f)

  (macro-thread-resume-thunk-set!
   thread
   (if abandoned?
       ##thread-abandoned-mutex-action!
       ##thread-locked-mutex-action!))

  ;; if thread was blocked doing a time limited mutex-lock! then
  ;; remove it from the timeout queue
  (macro-thread-toq-remove-if-in-toq! thread)

  (macro-add-thread-to-run-queue-of-current-processor-preferably! thread)

  ;; release low-level lock of thread
  (macro-unlock-thread! thread))

(define-prim (##mutex-signal-and-condvar-wait! mutex condvar timeout)

  (##declare (not interrupts-enabled))

  ;; acquire low-level lock of condition variable
  (macro-lock-condvar! condvar)

  (if timeout

      (macro-thread-save!
              (lambda (current-thread mutex condvar timeout)

                ;; acquire low-level lock of the current thread
                (macro-lock-thread! current-thread)

                ;;TODO: reenable
                #;
                (macro-thread-boost-and-clear-quantum-used!
                 current-thread)

                ;; add current thread to blocked thread queue
                ;; of the condition variable
                (##thread-btq-insert! condvar current-thread)

                ;; acquire low-level lock of processor
                (macro-lock-current-processor!)

                ;; thread is no longer the current thread
                (macro-processor-current-thread-set!
                 (macro-current-processor)
                 #f)

                ;; also add current thread to timeout queue
                ;; if the lock operation is time-limited
                (if (##not (##eq? timeout #t)) ;; finite timeout?
                    (begin

                      ;; save current thread's timeout
                      (macro-thread-timeout-set!
                       current-thread
                       timeout)

                      ;; add current thread to timeout queue
                      (##toq-insert!
                       (macro-current-processor)
                       current-thread)))

                ;; release low-level lock of processor
                (macro-unlock-current-processor!)

                ;; interruption aborts this wait; it does not certify a signal
                (macro-thread-resume-thunk-set!
                 current-thread
                 ##thread-interrupted-wait-action!)

                ;; release low-level lock of the current thread
                (macro-unlock-thread! current-thread)

                ;; release low-level lock of condition variable
                (macro-unlock-condvar! condvar)

                ;; unlock mutex
                (macro-mutex-unlock-no-reschedule! mutex)

                ;; schedule next runnable thread
                (##thread-schedule!))
              mutex
              condvar
              timeout) ;; interruption aborts this CV wait with #t

      (begin

        ;; release low-level lock of condition variable
        (macro-unlock-condvar! condvar)

        ;; unlock mutex
        (macro-mutex-unlock-no-reschedule! mutex)

        ;;TODO:reenable
        ;;(macro-thread-reschedule-if-needed!)

        #f)))

(define-prim (##wait-for-io! condvar timeout)

  (##declare (not interrupts-enabled))

  (if timeout

      (let ((result
             (macro-thread-save!
              (lambda (current-thread condvar timeout)

                ;; acquire low-level lock of condition variable
                (macro-lock-condvar! condvar)

                ;; acquire low-level lock of current thread
                (macro-lock-current-thread!)

                (macro-thread-resume-thunk-set!
                 current-thread
                 ##thread-interrupted-wait-action!)

                ;;TODO: reenable
                #;
                (macro-thread-boost-and-clear-quantum-used!
                current-thread)

                (##thread-btq-insert! condvar current-thread)

                ;; acquire low-level lock of processor
                (macro-lock-current-processor!)

                ;; thread is no longer the current thread
                (macro-processor-current-thread-set!
                 (macro-current-processor)
                 #f)

                (if (##not (##eq? timeout #t))
                    (begin

                      (macro-thread-timeout-set!
                       current-thread
                       timeout)

                      ;; add current thread to timeout queue
                      (##toq-insert!
                       (macro-current-processor)
                       current-thread)))

                ;; add condvar to the set of devices being monitored
                ;; by this processor, if it isn't already being
                ;; monitored
                (if (##eq? (macro-btq-deq-prev condvar) condvar)
                    (macro-btq-deq-insert-at-tail!
                     (macro-current-processor)
                     condvar))

                ;; release low-level lock of current thread
                (macro-unlock-thread! current-thread)

                ;; release low-level lock of condition variable
                (macro-unlock-condvar! condvar)

                ;; schedule next runnable thread
                (##thread-schedule-with-acquired-processor!))
              condvar
              timeout)))

        (##thread-check-interrupts!) ;; catch any user interrupts

        result) ;; preserve the post-wake interrupt check above

      (begin
        (macro-thread-reschedule-if-needed!)
        #f)))

(define-prim (##device-condvar-broadcast-no-reschedule! condvar)
  (##declare (not interrupts-enabled))

  ;; Assumes that exclusive access to the processor has been acquired.

  (macro-btq-deq-remove! condvar)
  (macro-btq-deq-init! condvar)

  (##condvar-signal-no-reschedule! condvar #t))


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

(define-prim (##mutex-lock! mutex)
  (##declare (not interrupts-enabled))
  (let ((ct (macro-current-thread)))
    (if ct
        (macro-mutex-lock! mutex #f ct)
        (macro-mutex-lock-anonymously! mutex #f))))

(define-prim (##mutex-unlock! mutex)
  (##declare (not interrupts-enabled))
  (macro-mutex-unlock! mutex)
  (if (macro-vm-gc-intr-pending?)
      (let ((ct (macro-current-thread)))
        (if (and ct (macro-thread-safe-for-gc-finalizers? ct))
            (##gc-interrupt-drain-pending!))))
  (##void))

(define-prim (##mutex-unlock-defer! mutex)
  (##declare (not interrupts-enabled))
  (macro-mutex-unlock! mutex)
  (let ((ct (macro-current-thread)))
    (if ct
        (let ((d (##fx- (macro-thread-intr-defer ct) 1)))
          (macro-thread-intr-defer-set! ct d)
          (if (##fx= d 0)
              (##thread-drain-interrupts!)))))
  (##void))

(define-prim (##mutex-lock-defer! mutex)
  (##declare (not interrupts-enabled))
  (let ((ct (macro-current-thread)))
    (if ct
        (begin
          (##check-heap-limit)
          (macro-lock-mutex! mutex)
          (macro-lock-thread! ct)
          (let ((owner (macro-btq-owner mutex)))
            (if (and (##eq? owner (macro-mutex-state-not-abandoned))
                     (##not (macro-terminated-thread-given-initialized? ct)))
                (begin
                  (macro-btq-link! mutex ct)
                  (macro-thread-intr-defer-set!
                   ct
                   (##fx+ (macro-thread-intr-defer ct) 1))
                  (macro-unlock-thread! ct)
                  (macro-unlock-mutex! mutex)
                  #t)
                (##mutex-lock-out-of-line-impl! mutex #f ct #t))))
        (macro-mutex-lock-anonymously! mutex #f))))

(define-prim (##with-mutex mutex thunk)
  (##declare (not interrupts-enabled))
  (##mutex-lock-defer! mutex)
  (let ((ct (macro-current-thread)))
    (if ct
        (let* ((denv (macro-thread-denv ct))
               (dynwind (macro-denv-dynwind denv))
               (new-dynwind
                (macro-make-dynwind
                 (##fx+ (macro-dynwind-level dynwind) 1)
                 mutex
                 '##mutex-guard
                 dynwind))
               (results
                (##dynamic-env-bind
                 (macro-denv-set denv dynwind new-dynwind)
                 thunk)))
          (##mutex-unlock-defer! mutex)
          results)
        (let ((results (thunk)))
          (macro-mutex-unlock! mutex)
          results))))

(##threading-ready-set!)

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

(define-prim (mutex-lock!
              mutex
              #!optional
              (absrel-timeout (macro-absent-obj))
              (thread (macro-absent-obj)))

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

(define-prim (mutex-unlock!
              mutex
              #!optional
              (condvar (macro-absent-obj))
              (absrel-timeout (macro-absent-obj)))

  (##declare (not interrupts-enabled))

  (macro-force-vars (mutex condvar absrel-timeout)
    (macro-check-mutex
     mutex
     1
     (mutex-unlock! mutex condvar absrel-timeout)
     (if (##eq? condvar (macro-absent-obj))
       (##mutex-unlock! mutex)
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
  (##mutex-lock-out-of-line! mutex absrel-timeout #f))

(define-prim (##mutex-lock-out-of-line! mutex absrel-timeout new-owner)
  (##declare (not interrupts-enabled))
  (##mutex-lock-out-of-line-impl! mutex absrel-timeout new-owner #f))

(define-prim (##mutex-lock-save-body! current-thread mutex timeout new-owner defer?)

  (##declare (not interrupts-enabled))

  ;; check the state of the mutex
  (let ((owner (macro-btq-owner mutex)))
    (cond ((or (##eq? owner (macro-mutex-state-not-abandoned))
               (##eq? owner (macro-mutex-state-abandoned)))

           ;; Mutex is unlocked, so lock it.

           ;; acquire low-level locks of threads (handles #f new-owner)
           (##lock-3-threads! current-thread new-owner #f)

           (let ((state
                  (if new-owner

                      ;; check if new owner thread is exiting or terminated
                      (if (and (macro-thread-end-condvar new-owner)
                               (##not (##eq? (macro-thread-cont new-owner) #t)))

                          (begin

                            ;; Thread is not terminated.

                            ;; thread becomes the mutex's owner
                            (macro-btq-link! mutex new-owner)

                            (if (and defer?
                                     (##eq? new-owner current-thread))
                                (macro-thread-intr-defer-set!
                                 current-thread
                                 (##fx+ (macro-thread-intr-defer current-thread) 1)))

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
             (macro-unlock-thread! current-thread)

             ;; release low-level lock of mutex
             (macro-unlock-mutex! mutex)

             ;; check if abandoned mutex exception needs
             ;; to be raised (SRFI-18: acquiring an abandoned
             ;; mutex transfers ownership and raises; for ##with-mutex's
             ;; deferred acquisition, roll back ownership and intr-defer
             ;; before raising so no ##with-exception-catcher is needed).
             (if (or (##eq? owner (macro-mutex-state-abandoned))
                     (##eq? state (macro-mutex-state-abandoned)))
                 (begin
                   (if (and defer? (##eq? state current-thread))
                       (##mutex-unlock-defer! mutex))
                   (##thread-abandoned-mutex-action!))
                 #t))) ;; signal success

          ((##not timeout)

           ;; Mutex is locked and timeout is already
           ;; reached, so don't wait.

           ;; release low-level lock of mutex
           (macro-unlock-mutex! mutex)

           #f) ;; signal failure

          (else

           ;; Mutex is locked, so current thread needs
           ;; to wait on the blocked thread queue of the
           ;; mutex.

           ;; acquire low-level locks of threads (handles #f new-owner)
           (##lock-3-threads! current-thread new-owner #f)

           ;;TODO: reenable
           #;
           (macro-thread-boost-and-clear-quantum-used!
            current-thread)

           ;; save new-owner in thread so that mutex-unlock!
           ;; can use this information when thread ends waiting
           (macro-thread-result-set!
            current-thread
            new-owner)

           ;; add current thread to blocked thread queue
           ;; of the mutex
           (##thread-btq-insert! mutex current-thread)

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

           ;; by default resuming thread should return void
           ;; (use ##thread-void-defer-action! sentinel when ##with-mutex
           ;; requires intr-defer to begin atomically upon ownership handoff)
           (macro-thread-resume-thunk-set!
            current-thread
            (if defer?
                ##thread-void-defer-action!
                ##thread-void-action!))

           ;; release low-level lock of new owner thread
           (if (and new-owner
                    (##not (##eq? new-owner
                                  current-thread)))
               (macro-unlock-thread! new-owner))

           ;; release low-level lock of current thread
           (macro-unlock-thread! current-thread)

           ;; release low-level lock of mutex
           (macro-unlock-mutex! mutex)

           ;; schedule next runnable thread
           (##thread-schedule-with-acquired-processor!)))))

(define-prim (##mutex-lock-out-of-line-impl! mutex absrel-timeout new-owner defer?)

  (##declare (not interrupts-enabled))

  ;; Assumes that the low-level locks of the mutex and new-owner are acquired.

  (if new-owner
      (macro-unlock-thread! new-owner))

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

    (let try-again ()

      ;; Try to lock mutex. Both callbacks have zero free variables so no
      ;; closure allocation or ___CHECK_HEAP can happen while holding the
      ;; mutex spinlock (preventing STW barrier / spinlock deadlock).

      (let ((result
             (if defer?
                 (macro-thread-save!
                  (lambda (current-thread mutex timeout new-owner)
                    (##mutex-lock-save-body! current-thread mutex timeout new-owner #t))
                  mutex
                  timeout
                  new-owner)
                 (macro-thread-save!
                  (lambda (current-thread mutex timeout new-owner)
                    (##mutex-lock-save-body! current-thread mutex timeout new-owner #f))
                  mutex
                  timeout
                  new-owner))))

        ;; When result is void, it means the scheduler woke up the
        ;; thread not because the lock was unlocked or the timeout
        ;; was reached, but because the thread needed to be
        ;; interrupted to perform some other work.  In this case
        ;; the lock operation must be restarted.

        (if (##eq? result (##void))

            (begin

              ;;(##c-code "printf(\"try-again\\n\");")

              ;; acquire low-level lock of mutex
              (macro-lock-mutex! mutex)

              (try-again))

            result)))))

(define-prim (##mutex-unlock-out-of-line! mutex first-thread)

  (##declare (not interrupts-enabled))

  ;; Assumes that the low-level lock of the mutex is acquired.

  ;; There is at least one thread waiting on the mutex, and
  ;; first-thread is the next in line to wake up.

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

          ;; check if the new-owner thread is exiting or terminated
          (if (and (macro-thread-end-condvar new-owner)
                   (##not (##eq? (macro-thread-cont new-owner) #t)))

              (begin

                ;; The new-owner thread is not terminated.

                ;; new-owner becomes the mutex's owner
                (macro-btq-link! mutex new-owner)

                (if (and (##eq? new-owner first-thread)
                         (##eq? (macro-thread-resume-thunk first-thread)
                                ##thread-void-defer-action!))
                    (macro-thread-intr-defer-set!
                     first-thread
                     (##fx+ (macro-thread-intr-defer first-thread) 1)))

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
  ;; Keep all bindings immutable (no set! -> no ___BOX / ___CHECK_HEAP)
  ;; while holding the mutex and thread spinlocks.

  (let ((new-owner (macro-thread-result thread)) ;; fetch saved new owner
        (was-defer? (##eq? (macro-thread-resume-thunk thread)
                           ##thread-void-defer-action!)))

    ;; Acquire (thread, new-owner) in canonical ##object-before? order while
    ;; keeping mutex locked so thread cannot be concurrently removed from btq.
    (if (and new-owner (##not (##eq? new-owner thread)))
        (begin
          (macro-unlock-thread! thread)
          (##lock-2-threads! thread new-owner)))

    ;; remove thread from mutex's blocked thread queue
    (##thread-btq-remove! thread)

    (macro-btq-owner-set! mutex (macro-mutex-state-not-owned))

    (let ((effective-abandoned?
           (if new-owner

               (let ((res
                      ;; the mutex-lock! operation specified a new-owner thread
                      ;; is the new-owner thread exiting or terminated?
                      (if (and (macro-thread-end-condvar new-owner)
                               (##not (##eq? (macro-thread-cont new-owner) #t)))

                          (begin

                            ;; the new-owner thread is not terminated

                            ;; new-owner becomes the mutex's owner
                            (macro-btq-link! mutex new-owner)

                            (if (and (##eq? new-owner thread) was-defer?)
                                (macro-thread-intr-defer-set!
                                 thread
                                 (##fx+ (macro-thread-intr-defer thread) 1)))

                            ;; the new-owner inherits the priority of the thread
                            ;; that is next in line to wake up on the mutex
                            ;;TODO: reenable
                            #;
                            (macro-if-btq-next
                            mutex
                            new-next-thread
                            (macro-thread-inherit-priority! new-owner new-next-thread))

                            abandoned?)

                          (begin

                            ;; the new-owner thread is terminated

                            ;; change mutex state to unlocked/abandoned
                            (macro-btq-unlink! mutex (macro-mutex-state-abandoned))
                            #t))))

                 (if (##not (##eq? new-owner thread))
                     (macro-unlock-thread! new-owner))

                 res)

               (begin

                 ;; the mutex-lock! operation did not specify a new-owner thread

                 ;; change mutex state to locked/not-owned
                 (macro-btq-unlink! mutex (macro-mutex-state-not-owned))
                 abandoned?))))

      (let ((handoff-defer-abandoned?
             (and effective-abandoned?
                  was-defer?
                  (##eq? new-owner thread)
                  (##eq? (macro-btq-owner mutex) thread))))

        ;; release low-level lock of mutex
        (macro-unlock-mutex! mutex)

        (macro-thread-result-set!
         thread
         (if handoff-defer-abandoned? mutex #f))

        (macro-thread-resume-thunk-set!
         thread
         (if effective-abandoned?
             (if handoff-defer-abandoned?
                 ##thread-abandoned-mutex-defer-action!
                 ##thread-abandoned-mutex-action!)
             ##thread-locked-mutex-action!)))))

  ;; if thread was blocked doing a time limited mutex-lock! then
  ;; remove it from the timeout queue
  (macro-thread-toq-remove-if-in-toq! thread)

  (macro-add-thread-to-run-queue-of-current-processor-preferably! thread)

  ;; release low-level lock of thread
  (macro-unlock-thread! thread))

(define-prim (##mutex-signal-and-condvar-wait! mutex condvar timeout)

  (##declare (not interrupts-enabled))

  (##check-heap-limit) ;; prevent GC while condvar and mutex locks are held

  ;; acquire low-level lock of condition variable
  (macro-lock-condvar! condvar)

  (if timeout

      (let ((result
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

                ;; by default resuming thread should return void
                (macro-thread-resume-thunk-set!
                 current-thread
                 ##thread-void-action!)

                ;; release low-level lock of the current thread
                (macro-unlock-thread! current-thread)

                ;; Unlock mutex BEFORE releasing condvar (lock DAG:
                ;; condvar -> mutex -> ordered-threads -> processor) so a peer
                ;; signaling condvar cannot wake current-thread and let another
                ;; thread acquire mutex before this unlock executes.
                (macro-mutex-unlock-locked-safe! mutex)

                ;; release low-level lock of condition variable
                (macro-unlock-condvar! condvar)

                ;; schedule next runnable thread
                (##thread-schedule!))
              mutex
              condvar
              timeout)))
        (if (##eq? result (##void))
            #t ;; abort wait when interrupted
            result))

      (begin

        ;; unlock mutex before releasing condvar
        (macro-mutex-unlock-locked-safe! mutex)

        ;; release low-level lock of condition variable
        (macro-unlock-condvar! condvar)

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
                 ##thread-void-action!)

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

        (if (##eq? result (##void))
            #t
            result))

      (begin
        (macro-thread-reschedule-if-needed!)
        #f)))


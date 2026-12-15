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


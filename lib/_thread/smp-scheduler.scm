;;;----------------------------------------------------------------------------

(define-prim (##thread-btq-insert! btq thread)
  (##declare (not interrupts-enabled))
  (##btq-insert! btq thread)
  ;;TODO: fix me
  #;
  (let ((owner (macro-btq-owner btq)))
    (if (macro-thread? owner)
      (macro-thread-inherit-priority! owner thread))))

(define-prim (##thread-btq-remove! thread)

  (##declare (not interrupts-enabled))

  ;; Assumes the btq containing the thread has an acquired low-level lock.

  (##btq-remove! thread)
  ;;TODO:fix priority inheritance
  #;
  (let ((owner (macro-btq-owner (macro-thread->btq thread))))
    (if (macro-thread? owner)
      (if (##fl= (macro-thread-effective-priority thread)
                 (macro-thread-effective-priority owner))
        (##thread-effective-priority-downgrade! owner)))))

(define-prim (##thread-toq-remove! thread)
  (##declare (not interrupts-enabled))
  (##toq-remove! thread))

;; The procedure ##thread-check-timeouts! checks if any of the threads
;; with a limited time wait have expired their timeout and wakes up
;; these threads by transferring them to the run queue.

(define-prim (##thread-check-timeouts!)

  (##declare (not interrupts-enabled))

  ;; Assumes that exclusive access to the processor has been acquired.

  (macro-if-toq-next
   (macro-current-processor)
   next

   (begin

     ;; The processor's timeout queue is non-empty.

     (macro-update-current-time!) ;; update time (in floats of processor)

     (let loop ()
       (macro-if-toq-next
        (macro-current-processor)
        next-thread

        (if (##not (macro-thread-sooner? (macro-current-processor)
                                         next-thread))

            (let ()

              ;; Found a thread with limited time wait with a timeout
              ;; earlier than the current time. Consequently, that
              ;; thread must wake up.

              (define (done)

                (##thread-toq-remove! next-thread)

                (macro-thread-resume-thunk-set!
                 next-thread
                 ##thread-timeout-action!)

                (macro-add-thread-to-run-queue-of-current-processor-without-locking! next-thread)

                (macro-unlock-thread! next-thread)

                (loop))

              ;; Caller holds the current processor lock, which sits below
              ;; btq and thread in the global btq -> thread(s) -> processor
              ;; hierarchy; trylock is required here to prevent AB/BA deadlock.
              ;; If busy, the next heartbeat or schedule iteration retries.
              (if (macro-trylock-thread! next-thread)
                  (let ((btq (macro-thread->btq next-thread)))
                    (cond ((##not btq)
                           (done))

                          ((macro-trylock-btq! btq)
                           (##thread-btq-remove! next-thread)
                           (macro-unlock-btq! btq)
                           (done))

                          (else
                           (macro-unlock-thread! next-thread))))))))))))

(define-prim (##wait! devices timeout)

  (##declare (not interrupts-enabled))

  (let ((processor (macro-current-processor))
        (vm (macro-current-vm)))

    (macro-lock-current-vm!)
    (if (##eq? (macro-processor-deq-next processor) processor)
        (begin
          (macro-processor-deq-insert-at-tail! vm processor)
          (macro-vm-idle-processor-count-release-set!
           vm
           (##fx+ (macro-vm-idle-processor-count vm) 1))))
    (macro-unlock-current-vm!)

    (let ((code (##os-condvar-select! devices timeout)))

      (macro-lock-current-vm!)
      (if (##not (##eq? (macro-processor-deq-next processor) processor))
          (begin
            (macro-processor-deq-remove! processor)
            (macro-processor-deq-init! processor)
            (macro-vm-idle-processor-count-release-set!
             vm
             (##fx- (macro-vm-idle-processor-count vm) 1))))
      (macro-unlock-current-vm!)

      code)))

(define-prim (##wait-idle-if-unchanged! expected-epoch)

  (##declare (not interrupts-enabled))

  (let ((processor (macro-current-processor))
        (vm (macro-current-vm)))

    (macro-lock-current-vm!)
    (if (##eq? (macro-processor-deq-next processor) processor)
        (begin
          (macro-processor-deq-insert-at-tail! vm processor)
          (macro-vm-idle-processor-count-release-set!
           vm
           (##fx+ (macro-vm-idle-processor-count vm) 1))))
    (macro-unlock-current-vm!)

    ;; Dekker store-load fence: idle publication must be globally visible
    ;; before checking own queue, per-processor unpinned-enqueue epochs,
    ;; and pending processor interrupts / high-level interrupt queue.
    (macro-shared-memory-barrier!)

    (if (or (macro-processor-runq-nonempty? processor)
            (##not (##fx= (##vm-enqueue-epoch-sum) expected-epoch))
            (##not (##null? (macro-struct-slot-acquire processor 20)))
            (##c-code "___RESULT = ___BOOLEAN(___INTERRUPT_REQ(___INTERRUPT_FLAGS()));"))
        (begin
          (macro-lock-current-vm!)
          (if (##not (##eq? (macro-processor-deq-next processor) processor))
              (begin
                (macro-processor-deq-remove! processor)
                (macro-processor-deq-init! processor)
                (macro-vm-idle-processor-count-release-set!
                 vm
                 (##fx- (macro-vm-idle-processor-count vm) 1))))
          (macro-unlock-current-vm!)
          0)
        (let ((code (##os-condvar-select! #f #t)))

          (macro-lock-current-vm!)
          (if (##not (##eq? (macro-processor-deq-next processor) processor))
              (begin
                (macro-processor-deq-remove! processor)
                (macro-processor-deq-init! processor)
                (macro-vm-idle-processor-count-release-set!
                 vm
                 (##fx- (macro-vm-idle-processor-count vm) 1))))
          (macro-unlock-current-vm!)

          code))))

(define-prim (##wait-abort! processor)

  (##declare (not interrupts-enabled))

  (let ((vm (macro-current-vm)))
    (macro-lock-current-vm!)
    (if (##not (##eq? (macro-processor-deq-next processor) processor))
        (begin
          (macro-processor-deq-remove! processor)
          (macro-processor-deq-init! processor)
          (macro-vm-idle-processor-count-release-set!
           vm
           (##fx- (macro-vm-idle-processor-count vm) 1))))
    (macro-unlock-current-vm!))

  (##wait-abort-no-remove! processor))

(define-prim (##wait-abort-no-remove! processor)

  (##declare (not interrupts-enabled))

  (##device-select-abort! (macro-processor-id processor)))

(define-prim (##wake-up-one-processor)

  (##declare (not interrupts-enabled))

  (let ((vm (macro-current-vm)))
    (if (##fx<= (macro-vm-idle-processor-count-acquire vm) 0)
        #f
        (begin
          ;; Single VM lock hold: atomically pop head idle processor so
          ;; concurrent producers cannot peek and wake the same core twice.
          (macro-lock-current-vm!)
          (let ((processor (macro-processor-deq-head vm)))
            (if (##not (##eq? processor vm))
                (begin
                  (macro-processor-deq-remove! processor)
                  (macro-processor-deq-init! processor)
                  (macro-vm-idle-processor-count-release-set!
                   vm
                   (##fx- (macro-vm-idle-processor-count vm) 1))
                  (macro-unlock-current-vm!)
                  (##wait-abort-no-remove! processor)
                  #t)
                (begin
                  (macro-unlock-current-vm!)
                  #f)))))))

(define-prim (##waiting-processors);;;;for debugging
  (macro-lock-current-vm!)
  (let loop ((lst '())
             (processor (macro-processor-deq-head (macro-current-vm))))
    (if (##eq? processor (macro-current-vm))
        (begin
          (macro-unlock-current-vm!)
          lst)
        (loop (##cons processor lst)
              (macro-processor-deq-next processor)))))

;; The procedure ##thread-poll-devices! checks without blocking if any
;; of the devices on which the processor is waiting for an IO
;; operation to become possible are now ready to perform the IO
;; operation.  Any thread waiting for one of these devices to be ready
;; to perform the IO operation will become runnable when the IO
;; operation becomes possible.

(define-prim (##thread-poll-devices!)

  (##declare (not interrupts-enabled))

  ;; Assumes that exclusive access to the processor has been acquired.

  ;; The set of devices on which the scheduler is waiting for an IO
  ;; are held in the processor's queue of blocked thread queues.

  (if (##eq? (macro-btq-deq-next (macro-current-processor))
             (macro-current-processor)) ;; not waiting on devices?
      0 ;; "no error" code
      (##thread-check-devices! #f)))

;; The procedure ##thread-check-devices! checks if any of the devices
;; on which the processor is waiting for an IO operation to become
;; possible are now ready to perform the IO operation.  The timeout
;; parameter indicates how long to wait for any of the IO operations
;; to become possible.  When timeout is #f, there is no waiting.

(define-prim (##thread-check-devices! timeout)

  (##declare (not interrupts-enabled))

  ;; Assumes that exclusive access to the processor has been acquired.

  ;;(##c-code "printf(\"P%d ##wait! in ##thread-check-devices!\\n\",___INT(___ARG1));" (##current-processor-id));;TODO: remove

  (let ((code (##wait! (macro-current-processor) timeout))) ;; wait for IO

    ;; For each device, check if the IO operation is now possible.

    (let loop ((condvar (macro-btq-deq-next (macro-current-processor))))
      (if (##eq? condvar (macro-current-processor))
          code
          (let ((next (macro-btq-deq-next condvar)))

            ;; Wakeup waiting threads when IO becomes possible on a
            ;; device.
            ;;(##c-code "printf(\"(macro-btq-owner condvar)=%d\\n\",___INT(___ARG1));" (macro-btq-owner condvar));;TODO: remove
            (if (##fxodd? (macro-btq-owner condvar)) ;; IO now possible?
                (begin
                  ;;(##c-code "printf(\"P%d calling ##device-condvar-broadcast-no-reschedule!\\n\",___INT(___ARG1));" (##current-processor-id));;TODO: remove
                  ;;TODO: remove possibility of deadlock!
                  (macro-unlock-current-processor!)
                  (##device-condvar-broadcast-no-reschedule! condvar)
                  (macro-lock-current-processor!))
                ;;(##c-code "printf(\"P%d NOT calling ##device-condvar-broadcast-no-reschedule!\\n\",___INT(___ARG1));" (##current-processor-id))
                );;TODO: remove

            (loop next))))))

;; The procedure ##thread-heartbeat! is called periodically, by each
;; non-waiting processor, to perform periodic tasks such as waking up
;; threads that have elapsed their sleep period, preempting the
;; currently running thread, etc.

(define-prim (##thread-heartbeat!)

  (##declare (not interrupts-enabled))

  ;; acquire low-level lock of the processor
  (macro-lock-current-processor!)

  (let ((code (##thread-poll-devices!)))

    (##thread-check-timeouts!)

    (macro-unlock-current-processor!)

    (if (and (##fx< code 0)
             (##not (##fx= code ##err-code-EINTR)))

        ;; there was an error that cannot be handled, so force the
        ;; primordial thread to wakeup and raise a "scheduler
        ;; error" exception

        ;;TODO: find a better way to report a scheduler error
        (##thread-report-scheduler-error! code))

    (if (macro-current-thread) ;; if currently executing a thread

        (let* ((current-processor-floats
                (macro-thread-floats (macro-current-processor)))
               (current-thread-floats
                (macro-thread-floats (macro-current-thread))))
          (if (and (##f64vector? current-processor-floats)
                   (##f64vector? current-thread-floats))
              (let* ((heartbeat-interval
                      (macro-get-heartbeat-interval current-processor-floats))
                     (quantum-used
                      (##fl+ (macro-quantum-used current-thread-floats)
                             heartbeat-interval)))
                (macro-quantum-used-set! current-thread-floats quantum-used)
                (if (##fl< quantum-used
                           (macro-quantum current-thread-floats))
                    (macro-thread-reschedule-if-needed!)
                    (##thread-yield!)))
              (##void))))))

(define-prim (##thread-reschedule!)

  (##declare (not interrupts-enabled))

  (macro-thread-save!
   (lambda (current-thread)
     (macro-thread-resume-thunk-set! current-thread ##thread-void-action!)
     (macro-processor-current-thread-set! (macro-current-processor) #f)
     ;; schedule next runnable thread
     (##thread-schedule!))))

(define-prim (##service-interrupts!)

  (##declare (interrupts-enabled))

  (##declare (not inline))

  (define (dummy) #f)

  (dummy)) ;; this call will generate an interrupt check

(define-prim (##thread-resume-execution!)

  (##declare (not interrupts-enabled))

  (let ((resume-thunk (macro-thread-resume-thunk (macro-current-thread))))
    (let loop ()
      (macro-lock-current-thread!)
      (macro-thread-interrupts-remove-from-head!
       interrupt
       (begin
         (macro-unlock-current-thread!)
         (##thread-intr-dispatch! interrupt)
         (loop))
       (begin
         (macro-unlock-current-thread!)
         (resume-thunk))))))

;;; The procedure ##thread-schedule! implements the central logic of
;;; the thread scheduler.  It is called by a processor when it needs
;;; to select a runnable thread to continue executing.  If no runnable
;;; threads can be found, the processor will enter a wait state.

(define-prim (##thread-schedule!)

  (##declare (not interrupts-enabled))

  ;; acquire low-level lock of processor
  (macro-lock-current-processor!)

  (##thread-schedule-with-acquired-processor!))

(define-prim (##thread-schedule-with-acquired-processor!)

  (##declare (not interrupts-enabled))

  (##thread-schedule-with-acquired-processor-retry! 0))

(define-prim (##thread-schedule-with-acquired-processor-retry! steal-retry)

  (##declare (not interrupts-enabled))

  ;; Assumes that exclusive access to the processor has been acquired.

  ;; Try extracting the thread at the head of this processor's run queue.

  (macro-if-btq-next
   (macro-current-processor)
   next-thread

   (begin

     ;; There is at least one thread on the run queue of this
     ;; processor, and next-thread is the one with highest priority
     ;; and next in line. However, because this thread must be locked
     ;; before it can be removed from the run queue, and it is
     ;; possible that some other processor has locked it since the
     ;; moment it was observed at the head of the run queue (to
     ;; terminate it, interrupt it, or do some other operation on it),
     ;; we must attempt to lock it but without blocking, otherwise
     ;; this could lead to a deadlock due to a cross locking of two
     ;; locks in opposite orders (i.e. processor followed by thread
     ;; and thread followed by processor). If the thread can't be
     ;; locked, the processor's lock is released and the thread
     ;; scheduling is retried. This leaves a window for completing
     ;; the operation of the other processor.

     (cond ((##not (macro-trylock-thread! next-thread))

            ;; The thread is currently locked by some other processor
            ;; to perform an operation on the thread.  The processor's
            ;; low-level lock must be released to allow other
            ;; processor to complete its operation on the thread.

            ;; release low-level lock of processor
            (macro-unlock-current-processor!)

            ;; Try again... next-thread may or may not be in the run
            ;; queue, and if it is it might no longer be at the head
            ;; (if its priority has changed).

            (##thread-schedule!))

           ;; Commented out because it is impossible to find a terminated
           ;; thread in a run queue.

           #;
           ((macro-terminated-thread-given-initialized? next-thread)

            ;; The thread is not runnable because it is terminated.

            ;; remove thread from processor's run queue
            (##btq-remove! next-thread)

            ;; release low-level lock of thread
            (macro-unlock-thread! next-thread)

            ;; release low-level lock of processor
            (macro-unlock-current-processor!)

            ;; Try again to find a runnable thread.

            (##thread-schedule!))

           (else

            ;; The next thread in the run queue is now locked, so
            ;; continue executing it.

            ;; remove thread from processor's run queue
            (macro-processor-runq-remove! (macro-current-processor) next-thread)

            ;; resume execution of the thread (this sets the processor's
            ;; current thread, and the thread's last-processor field)
            (macro-thread-restore!
             next-thread
             (lambda ()

               ;; release low-level lock of thread
               (macro-unlock-current-thread!)

               ;; release low-level lock of processor
               (macro-unlock-current-processor!)

               (##thread-resume-execution!))))))

   (begin

     ;; There are no runnable threads locally, so try to steal a
     ;; thread from the run queue of another processor.
     ;;
     ;; Tier 3.2 work-stealing improvements:
     ;; 1. Snapshot global unpinned-enqueue epoch BEFORE scanning victims
     ;;    so ##wait-idle-if-unchanged! forms a complete Dekker fence.
     ;; 2. Advance per-processor rotating victim cursor to prevent convoying.
     ;; 3. Lock-free acquire peek (##processor-runq-nonempty?) skips empty
     ;;    victims with zero ticket-lock RMW / cache-line invalidations.
     ;; 4. Bounded rbtree successor scan (up to 4 nodes) bypasses pinned
     ;;    head-of-line threads when stealing from a non-empty victim.
     ;; 5. Bounded retry (up to 3 passes) when a non-empty victim was
     ;;    transiently contended, avoiding premature kernel select() sleep.

     (let* ((np (##current-vm-processor-count))
            (self-proc (macro-current-processor))
            (self-id (##current-processor-id))
            (epoch0 (if (##fx> np 1) (##vm-enqueue-epoch-sum) 0))
            (span (##fx- np 1))
            (start (if (##fx> span 0)
                       (macro-processor-steal-cursor-advance! self-proc np)
                       0))
            (word-bits (##c-code "___RESULT = ___FIX(___WORD_WIDTH);"))
            (any-nonempty?
             (if (##fx<= np 1)
                 #f
                 (##c-code
                  "___virtual_machine_state ___vm = ___VMSTATE_FROM_PSTATE(___ps);
                   ___WORD ___np = ___INT(___ARG1);
                   ___WORD ___sid = ___INT(___ARG2);
                   ___UWORD ___mask = ___CAST(___UWORD, ___WORD_LOAD_ACQUIRE(&___vm->mem.runq_nonempty_mask_));
                   ___UWORD ___valid = (___np >= ___WORD_WIDTH)
                     ? ~___CAST(___UWORD, 0)
                     : ((___CAST(___UWORD, 1) << ___np) - ___CAST(___UWORD, 1));
                   ___UWORD ___peers = ___mask & ___valid;
                   if (___sid >= 0 && ___sid < ___WORD_WIDTH)
                     ___peers &= ~(___CAST(___UWORD, 1) << ___sid);
                   if (___peers != 0)
                     ___RESULT = ___TRU;
                   else if (___np > ___WORD_WIDTH &&
                            ___WORD_LOAD_ACQUIRE(&___vm->mem.runq_nonempty_hi_) > 0)
                     ___RESULT = ___TRU;
                   else
                     ___RESULT = ___FAL;"
                  np self-id))))

       (let loop ((k (if any-nonempty? 0 span)) (saw-contended? #f))
         (if (##fx< k span)

             (let* ((off (let ((s (##fx+ start k)))
                           (##fx+ 1 (if (##fx>= s span) (##fx- s span) s))))
                    (id (let ((s (##fx+ self-id off)))
                          (if (##fx>= s np) (##fx- s np) s)))
                    (bit-set?
                     (if (##fx< id word-bits)
                         (##c-code
                          "___UWORD ___m = ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->mem.runq_nonempty_mask_));
                           ___RESULT = ___BOOLEAN((___m & (___CAST(___UWORD, 1) << ___INT(___ARG1))) != 0);"
                          id)
                         #t)))

               (if (##not bit-set?)
                   ;; Bitmask indicates peer queue is empty: skip touching its cache line.
                   (loop (##fx+ k 1) saw-contended?)

                   (let ((victim-processor (##processor id)))

                     (if (##not (macro-processor-runq-nonempty? victim-processor))

                         ;; Empty victim queue: skip without touching its lock.
                         (loop (##fx+ k 1) saw-contended?)

                         ;; Victim appears non-empty; attempt non-blocking lock.
                         (if (##not (macro-trylock-processor! victim-processor))

                             (loop (##fx+ k 1) #t)

                             ;; Walk up to 4 in-order candidates to bypass pinned
                             ;; head-of-line threads or momentarily locked threads.
                             (let scan ((cand (macro-btq-leftmost victim-processor))
                                        (hops 0)
                                        (local-contended? saw-contended?))
                               (cond ((or (##eq? cand victim-processor)
                                          (##fx>= hops 4))
                                      (macro-processor-runq-clear-if-empty! victim-processor)
                                      (macro-unlock-processor! victim-processor)
                                      (loop (##fx+ k 1) local-contended?))

                                     ((macro-thread-pinned cand)
                                      (scan (##thread-priority-successor
                                             cand
                                             victim-processor)
                                            (##fx+ hops 1)
                                            local-contended?))

                                     ((##not (macro-trylock-thread! cand))
                                      (scan (##thread-priority-successor
                                             cand
                                             victim-processor)
                                            (##fx+ hops 1)
                                            #t))

                                     (else
                                      ;; remove the thread from the victim run queue
                                      (macro-processor-runq-remove! victim-processor cand)

                                      ;; release low-level lock of victim processor
                                      (macro-unlock-processor! victim-processor)

                                      ;; resume execution of the stolen thread
                                      (macro-thread-restore!
                                       cand
                                       (lambda ()

                                         ;; release low-level lock of stolen thread
                                         (macro-unlock-current-thread!)

                                         ;; release low-level lock of processor
                                         (macro-unlock-current-processor!)

                                         (##thread-resume-execution!)))))))))))

             ;; No thread stolen on this pass.
             (if (and saw-contended? (##fx< steal-retry 3))

                 (begin
                   ;; A non-empty victim was transiently contended; briefly
                   ;; yield our processor lock, relax, and retry before
                   ;; falling into kernel wait.
                   (macro-unlock-current-processor!)
                   (macro-cpu-relax!)
                   (macro-lock-current-processor!)
                   (##thread-schedule-with-acquired-processor-retry!
                    (##fx+ steal-retry 1)))

                 (begin

                   ;; Self-clean this processor's runqueue summary bit under
                   ;; lock(self-proc) before entering idle or device wait.
                   (macro-processor-runq-clear-if-empty! self-proc)

                   ;; Check if there are threads waiting for a timeout
                   ;; or for a device to become ready.

                   (let ((next-sleeper
                          (macro-toq-leftmost (macro-current-processor)))
                         (next-condvar
                          (macro-btq-deq-next (macro-current-processor))))

                     (if (and (##eq? next-sleeper (macro-current-processor))
                              (##eq? next-condvar (macro-current-processor)))

                         (begin

                           ;; This processor has no runnable threads
                           ;; and no sleeping threads and it is not
                           ;; waiting for a device to become ready.
                           ;; Release processor lock and sleep only if no
                           ;; concurrent unpinned enqueue bumped epoch0.

                           (macro-unlock-current-processor!)

                           ;; Slice 2 v2: before sleeping, perform one bounded cooperative
                           ;; concurrent Major GC mark slice if marking is active.
                           (if (##c-code "___RESULT = ___BOOLEAN(___EXT(___gc_major_mark_idle_slice)(___ps));")
                               (begin
                                 (##c-code "___STACK_TRIP_ON_IF_INTERRUPT_REQ(); ___RESULT = ___VOID;")
                                 (##service-interrupts!)
                                 (if (##not (##null? (macro-struct-slot-acquire (macro-current-processor) 20)))
                                     (##other-interrupt!))
                                 (##thread-schedule!))
                               (begin
                                 (if (##fx> np 1)
                                     (##wait-idle-if-unchanged! epoch0)
                                     (##wait! #f #t))

                                 (##c-code "___STACK_TRIP_ON_IF_INTERRUPT_REQ(); ___RESULT = ___VOID;")
                                 (##service-interrupts!) ;;TODO:remove
                                 (if (##not (##null? (macro-struct-slot-acquire (macro-current-processor) 20)))
                                     (##other-interrupt!))

                                 ;; schedule next runnable thread
                                 (##thread-schedule!))))

                         (begin

                           ;; Wait for the next timeout or for a device
                           ;; to become ready.

                           (let ((code
                                  (##thread-check-devices!
                                   (if (##eq? next-sleeper
                                              (macro-current-processor))
                                       #t ;; no sleeper -> use infinite timeout
                                       (macro-thread-floats next-sleeper)))))

                             ;; ##thread-check-devices! only returns
                             ;; after a device becomes ready or the
                             ;; timeout is reached or an interrupt is
                             ;; received or an error is detected.

                             (##thread-check-timeouts!)

                             ;; release low-level lock of processor
                             (macro-unlock-current-processor!)

                             (##c-code "___STACK_TRIP_ON_IF_INTERRUPT_REQ(); ___RESULT = ___VOID;")
                             (##service-interrupts!) ;;TODO:remove
                             (if (##not (##null? (macro-struct-slot-acquire (macro-current-processor) 20)))
                                 (##other-interrupt!))

                             (cond ((##not (##fx< code 0)) ;; no error?
                                    (##thread-schedule!))

                                   ((##fx= code ##err-code-EINTR)

                                    (##thread-schedule!))

                                   (else

                                    ;; there was an error that cannot
                                    ;; be handled, so force the
                                    ;; primordial thread to wakeup and
                                    ;; raise a "scheduler error"
                                    ;; exception

                                    (##thread-report-scheduler-error! code)

                                    ;; schedule next runnable thread
                                    (##thread-schedule!)))))))))))))))

(define-prim (##thread-report-scheduler-error! code)

  (##declare (not interrupts-enabled))

  ;; Deliver asynchronously: callers in ##thread-schedule-with-acquired-processor!
  ;; and ##thread-heartbeat! may execute on an idle processor with
  ;; (macro-current-thread) == #f (or on ##primordial-thread itself), where
  ;; synchronous waiting in ##mutex-wait! would dereference #f or self-deadlock.
  (##thread-intr!
   (macro-primordial-thread)
   #t
   (lambda ()

     (macro-raise
      (macro-make-scheduler-exception
       (macro-make-os-exception #f #f #f code)))

     ;; return void so that primordial thread will continue
     ;; normally if exception handler returns

     (##void))))

;;;----------------------------------------------------------------------------

(define-prim (##thread-execute-and-end! thunk)

  (##declare (not interrupts-enabled))

  (##thread-end-current-thread! #f (thunk)))

(define-prim (##thread-check-interrupts!)
  (##declare (interrupts-enabled))
  (##declare (not inline))
  (##thread-void-action!)) ;; interrupts will be checked here

(define-prim (##thread-void-action!)
  (##declare (not interrupts-enabled))
  (##void))

(define-prim (##thread-abandoned-mutex-action!)
  (##declare (not interrupts-enabled))
  (macro-raise (macro-make-constant-abandoned-mutex-exception)))

(define-prim (##thread-locked-mutex-action!)
  (##declare (not interrupts-enabled))
  #t)

(define-prim (##thread-interrupted-wait-action!)
  (##declare (not interrupts-enabled))
  #t)

(define-prim (##thread-signaled-condvar-action!)
  (##declare (not interrupts-enabled))
  #t)

(define-prim (##thread-timeout-action!)
  (##declare (not interrupts-enabled))
  #f)

(define-prim (##thread-deadlock-action!)

  (##declare (not interrupts-enabled))

  (macro-raise (macro-make-constant-deadlock-exception))

  ;; return void so that primordial thread will continue normally
  ;; if exception handler returns

  (##void))

(define-prim (##thread-suspend! thread)
  (##declare (not interrupts-enabled))
  (macro-not-yet-implemented));;;;;;;;;;;;;;;;

(define-prim (##thread-resume! thread)
  (##declare (not interrupts-enabled))
  (macro-not-yet-implemented));;;;;;;;;;;;;;

(define-prim (##primordial-exception-handler exc)
  (##declare (not interrupts-enabled))
  (let ((handler ##primordial-exception-handler-hook))
    (if (##procedure? handler)
      (handler exc ##thread-end-with-uncaught-exception!)
      (##thread-end-with-uncaught-exception! exc))))

(define ##primordial-thread #f)

(define primordial-exception-handler ##primordial-exception-handler)

(define ##primordial-exception-handler-hook #f)

(define (##primordial-exception-handler-hook-set! handler)
  (set! ##primordial-exception-handler-hook handler))

(define (##startup-processor!)

  (declare (not interrupts-enabled))

  ;; Assumes that exclusive access to the processor has been acquired.
  ;; Note: this is done when the low-level runtime system creates the
  ;; processor object.

  ;; initialize fields of the processor object
  (macro-processor-init! (##current-processor) (##current-processor-id))

  ;; enable interrupting this processor
  (if (##not (##startup-ready!)) (##error "stale startup activation"))

  (##enable-interrupts!)

  ;; start scheduling threads on this processor
  (##thread-schedule-with-acquired-processor!))

(##c-return-on-other-processor-hook-set!
 (lambda (id)
   (##thread-migrate-to! id)))

(define-prim (##thread-migrate-to! id)
  (##declare (not interrupts-enabled))
  (if (##not (##fx= id (##current-processor-id)))
      (let ((old-pinned (macro-thread-pinned (macro-current-thread))))
        ;; A runnable publication transfers the saved activation, not a live caller.
        ;; Retain the Thread lease through both destination insertion and source
        ;; current-thread withdrawal, and pin the migrating thread to target
        ;; processor `p` before insertion so neither the source processor nor an
        ;; idle peer can work-steal it back before `p` wakes up (preventing
        ;; self-steal livelock and unbounded stack msection growth on cross-core
        ;; C returns). Restore `old-pinned` immediately upon resuming on `p`.
        (macro-lock-current-thread!)
        (macro-thread-save!
         (lambda (current-thread id)
           (let ((p (##processor id)))
             (macro-thread-pinned-set! current-thread p)
             (macro-lock-processor! p)
             ;;TODO: reenable
             ;;(macro-thread-unboost-and-clear-quantum-used! current-thread)
             (macro-thread-resume-thunk-set! current-thread ##thread-void-action!)
             (macro-processor-runq-insert! p current-thread)
             (macro-unlock-processor! p)
             ;; Never hold two processor locks: opposite migrations must not form a
             ;; processor->processor cycle. Thread ownership covers this interval.
             (macro-lock-current-processor!)
             (macro-processor-current-thread-set! (macro-current-processor) #f)
             (macro-unlock-thread! current-thread)
             (##wait-abort! p)
             (##thread-schedule-with-acquired-processor!)))
         id)
        (macro-lock-current-thread!)
        (macro-thread-pinned-set! (macro-current-thread) old-pinned)
        (macro-unlock-current-thread!))))

(define-prim (##thread-start-on! id thread)
  (##declare (not interrupts-enabled))
  ;; Same initialization/start authority as thread-start!, with an explicit
  ;; destination. Direct insertion without either lease is not an entry API.
  (macro-lock-thread! thread)
  (macro-check-initialized-thread thread (thread-start! thread)
    (macro-check-not-started-thread thread (thread-start! thread)
      (let ((p (##processor id)))
        (macro-thread-exception?-set! thread #f)
        (macro-lock-processor! p)
        (macro-processor-runq-insert! p thread)
        (macro-unlock-processor! p)
        (macro-unlock-thread! thread)
        (##wait-abort! p)
        thread))))

(define (##cvmr n)
  (##current-vm-resize-ready ##startup-processor! n))

(define (##startup-parallelism!)
  (let* ((level
          (##get-parallelism-level))
         (nb-procs
          (if (##fx> level 0) level (##fx+ (##cpu-count) level))))
    (if (##fx> nb-procs 1)
        (##cvmr nb-procs))))

;; The ##startup-threading! procedure initializes the thread system.
;; It creates the primordial thread, the primordial thread group and
;; the run queue of processor 0.  The run queue of a processor
;; contains the runnable threads that are waiting for the processor to
;; be available to execute them.  A thread is "running" when a
;; processor is currently executing it.  When a processor starts
;; executing a thread, the thread is removed from the processor's run
;; queue.  Since the primordial thread is initially the only runnable
;; thread, ##startup-threading! creates an empty run queue and the
;; primordial thread becomes the current thread of processor 0.

(define-prim (##startup-threading!)

  (##declare (not interrupts-enabled))

  (macro-vm-init! (macro-current-vm))
  (macro-unlock-current-vm!)

  (macro-processor-init! (##current-processor) (##current-processor-id))
  (macro-unlock-current-processor!)

  (let* ((primordial-tgroup
          (##make-tgroup 'primordial #f))
         (input-port
          (macro-parameter-descr-value
           (macro-parameter-descr ##current-input-port)))
         (output-port
          (macro-parameter-descr-value
           (macro-parameter-descr ##current-output-port)))
         (primordial-thread
          (##make-root-thread
           #f
           'primordial
           primordial-tgroup
           input-port
           output-port)))

    (macro-thread-exception?-set! primordial-thread #f) ;; indicate started

    (macro-processor-current-thread-set!
     (macro-current-processor)
     primordial-thread)

    (set! ##primordial-thread primordial-thread)

    ;; These parameters are locally bound in all threads, so the value
    ;; field of the parameter descriptors are of no use and can be cleared.
    (macro-parameter-descr-value-set!
     (macro-parameter-descr ##current-exception-handler)
     #f)
    (macro-parameter-descr-value-set!
     (macro-parameter-descr ##current-input-port)
     #f)
    (macro-parameter-descr-value-set!
     (macro-parameter-descr ##current-output-port)
     #f)

    ;; assign serial number 1 to primordial thread
    (##object->serial-number primordial-thread)

    ;;(##set-heartbeat-interval! 1.0)
    (##set-heartbeat-interval! (macro-default-heartbeat-interval))

    (##interrupt-vector-set! 2 ##thread-heartbeat!) ;; ___INTR_HEARTBEAT
    (##interrupt-vector-set! 3 ##user-interrupt!) ;; ___INTR_USER
    (##interrupt-vector-set! 4 ##gc-interrupt!) ;; ___INTR_GC
    (##interrupt-vector-set! 5 ##other-interrupt!) ;; ___INTR_OTHER

    (##void)))

(define-prim (##gc-interrupt!)

  (##declare (not interrupts-enabled))

  (##interrupt-some-thread-async! ##handle-gc-interrupt!))

(define-prim (##interrupt-some-thread-async! thunk)

  (##declare (not interrupts-enabled))

  (if (macro-current-thread)
      (thunk)
      (##thread-intr! ##primordial-thread #t thunk)))


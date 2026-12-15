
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

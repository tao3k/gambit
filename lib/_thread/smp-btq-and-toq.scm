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

     (let loop ((retries 0))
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

                (loop 0))

              (define (contended)
                ;; Uphold btq -> thread -> processor lock order: briefly yield
                ;; processor lock so a peer waker holding btq/thread can finish
                ;; removing next-thread from toq instead of stranding expired timers.
                (if (##fx< retries 4)
                    (begin
                      (macro-unlock-current-processor!)
                      (macro-cpu-relax!)
                      (macro-lock-current-processor!)
                      (loop (##fx+ retries 1)))))

              (if (macro-trylock-thread! next-thread)
                  (let ((btq (macro-thread->btq next-thread)))
                    (cond ((##not btq)
                           (done))

                          ((macro-trylock-btq! btq)
                           (##thread-btq-remove! next-thread)
                           (macro-unlock-btq! btq)
                           (done))

                          (else
                           (macro-unlock-thread! next-thread)
                           (contended))))
                  (contended)))))))))

(define-prim (##wait! devices timeout)

  (##declare (not interrupts-enabled))

  (if (##not timeout)

      ;; Non-blocking poll (##thread-poll-devices!): never advertise a running
      ;; processor as idle on vm's processor-deq or contend on the global vm lock.
      (##os-condvar-select! devices #f)

      (let ((processor (macro-current-processor))
            (vm (macro-current-vm)))

        (macro-lock-current-vm!)
        (if (##eq? (macro-processor-deq-next processor) processor)
            (begin
              (macro-processor-deq-insert-at-tail! vm processor)
              (macro-vm-idle-processor-count-release-set!
               vm
               (##fx+ (macro-vm-idle-processor-count-acquire vm) 1))))
        (macro-unlock-current-vm!)

        (let ((code (##os-condvar-select! devices timeout)))

          (macro-lock-current-vm!)
          (if (##not (##eq? (macro-processor-deq-next processor) processor))
              (begin
                (macro-processor-deq-remove! processor)
                (macro-processor-deq-init! processor)
                (macro-vm-idle-processor-count-release-set!
                 vm
                 (##fx- (macro-vm-idle-processor-count-acquire vm) 1))))
          (macro-unlock-current-vm!)

          code))))

(define-prim (##wait-idle-if-unchanged! expected-epoch)

  (##declare (not interrupts-enabled))

  (let ((futex-res
         (macro-case-target
          ((c C) (##vm-work-park-wait-if-unchanged! expected-epoch))
          (else -1))))
    (if (##fx>= futex-res 0)
        0
        (let ((processor (macro-current-processor))
              (vm (macro-current-vm)))

          (macro-lock-current-vm!)
          (if (##eq? (macro-processor-deq-next processor) processor)
              (begin
                (macro-processor-deq-insert-at-tail! vm processor)
                (macro-vm-idle-processor-count-release-set!
                 vm
                 (##fx+ (macro-vm-idle-processor-count-acquire vm) 1))))
          (macro-unlock-current-vm!)

          ;; Dekker store-load fence: idle publication must be globally visible
          ;; before checking own atomic runq-bit, work-parker epoch, and
          ;; pending processor interrupts.
          (macro-shared-memory-barrier!)

          (if (or (macro-current-processor-runq-bit-active?)
                  (##not (##fx= (##vm-enqueue-epoch-sum) expected-epoch))
                  (macro-case-target
                   ((c C)
                    (##c-code "___RESULT = ___BOOLEAN(___INTERRUPT_REQ(___INTERRUPT_FLAGS()));"))
                   (else #f)))
              (begin
                (macro-lock-current-vm!)
                (if (##not (##eq? (macro-processor-deq-next processor) processor))
                    (begin
                      (macro-processor-deq-remove! processor)
                      (macro-processor-deq-init! processor)
                      (macro-vm-idle-processor-count-release-set!
                       vm
                       (##fx- (macro-vm-idle-processor-count-acquire vm) 1))))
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
                       (##fx- (macro-vm-idle-processor-count-acquire vm) 1))))
                (macro-unlock-current-vm!)

                code))))))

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
           (##fx- (macro-vm-idle-processor-count-acquire vm) 1))))
    (macro-unlock-current-vm!))

  (##wait-abort-no-remove! processor))

(define-prim (##wait-abort-no-remove! processor)

  (##declare (not interrupts-enabled))

  (##device-select-abort! (macro-processor-id processor)))

(define-prim (##wake-up-one-processor)

  (##declare (not interrupts-enabled))

  (let ((vm (macro-current-vm)))
    (macro-lock-current-vm!)
    (let ((processor (macro-processor-deq-head vm)))
      (if (##not (##eq? processor vm))
          (begin
            (if (##not (##eq? (macro-processor-deq-next processor) processor))
                (begin
                  (macro-processor-deq-remove! processor)
                  (macro-processor-deq-init! processor)
                  (macro-vm-idle-processor-count-release-set!
                   vm
                   (##fx- (macro-vm-idle-processor-count-acquire vm) 1))))
            (macro-unlock-current-vm!)
            (##wait-abort-no-remove! processor)
            #t)
          (begin
            (macro-unlock-current-vm!)
            #f)))))

(define-prim (##waiting-processors);;;;for debugging
  (##declare (not interrupts-enabled))
  ;; Pre-allocate buffer BEFORE acquiring vm->lock so no ___CHECK_HEAP
  ;; can trigger a STW GC barrier while holding the VM ticketlock.
  (let* ((np (##current-vm-processor-count))
         (buf (##make-vector np #f)))
    (macro-lock-current-vm!)
    (let ((count
           (let loop ((i 0)
                      (processor (macro-processor-deq-head (macro-current-vm))))
             (if (or (##eq? processor (macro-current-vm))
                     (##fx>= i np))
                 i
                 (begin
                   (##vector-set! buf i processor)
                   (loop (##fx+ i 1)
                         (macro-processor-deq-next processor)))))))
      (macro-unlock-current-vm!)
      (let ((deq-list
             (let build ((i 0) (acc '()))
               (if (##fx< i count)
                   (build (##fx+ i 1) (##cons (##vector-ref buf i) acc))
                   acc))))
        (macro-case-target
         ((c C)
          (let loop ((i 0) (acc deq-list))
            (if (##fx< i np)
                (let ((p (##processor i)))
                  (if (and (##c-code
                            "___RESULT = ___BOOLEAN(___AW_LOAD_ACQUIRE(&___PSTATE_FROM_PROCESSOR_ID(___INT(___ARG1), ___VMSTATE_FROM_PSTATE(___ps))->idle_parked_) != 0);"
                            i)
                           (##not (##memq p acc)))
                      (loop (##fx+ i 1) (##cons p acc))
                      (loop (##fx+ i 1) acc)))
                acc)))
         (else deq-list))))))

;; Waiting for devices with epoll is only supported by the scheduler for
;; a single processor.

(define-prim (##io-epoll-set! enable?)
  #f)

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
            (if (##fxodd? (##btq-owner-acquire condvar)) ;; IO now possible?
                (begin
                  ;; Release processor lock before broadcasting to uphold the
                  ;; global condvar -> thread -> processor lock hierarchy.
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

  (let* ((code (##thread-poll-devices!))
         (p (macro-current-processor))
         (flush-peer?
          (macro-case-target
           ((c C)
            (and (##c-code
                  "___WORD ___u = ___AW_LOAD_RELAXED(&___ps->unnotified_local_work_);
                   if (___u != 0) ___AW_STORE_RELEASE(&___ps->unnotified_local_work_, 0);
                   ___RESULT = ___BOOLEAN(___u != 0);")
                 (##not (##eq? (macro-btq-leftmost p) p))))
           (else #f))))

    (##thread-check-timeouts!)

    (macro-unlock-current-processor!)

    (if flush-peer?
        (macro-notify-idle-after-local-enqueue! p))

    (if (macro-vm-gc-intr-pending?)
        (##gc-interrupt-drain-pending!))

    (if (and (##fx< code 0)
             (##not (##fx= code ##err-code-EINTR)))

        ;; there was an error that cannot be handled, so force the
        ;; primordial thread to wakeup and raise a "scheduler
        ;; error" exception

        ;;TODO: find a better way to report a scheduler error
        (##thread-report-scheduler-error! code))

    (if (macro-current-thread) ;; if currently executing a thread

        (let* ((current-processor-floats ;; to get heartbeat interval
                (macro-thread-floats (macro-current-processor)))
               (current-thread-floats ;; to get current thread's quantum used
                (macro-thread-floats (macro-current-thread)))
               (heartbeat-interval
                (macro-get-heartbeat-interval current-processor-floats))
               (quantum-used
                (##fl+ (macro-quantum-used current-thread-floats)
                       heartbeat-interval)))

          (macro-quantum-used-set! current-thread-floats quantum-used)

          (if (##fl< quantum-used
                     (macro-quantum current-thread-floats))
              (macro-thread-reschedule-if-needed!) ;;TODO: check what this does
              (##thread-yield!))))))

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

(define-prim (##thread-drain-interrupts!)

  (##declare (not interrupts-enabled))

  (let loop ()
    (let ((ct (macro-current-thread)))
      (if (##fx= (macro-thread-intr-defer ct) 0)
          (begin
            (macro-lock-current-thread!)
            (macro-thread-interrupts-remove-from-head!
             interrupt
             (begin
               (macro-unlock-current-thread!)
               (let ((x (##vector-ref interrupt 1)))
                 (cond ((##procedure? x)
                        (x interrupt))
                       ((macro-mutex? x)
                        ;; mutex-specific is thread to interrupt and result
                        ;; mutex-name is thunk
                        (let ((thunk (macro-mutex-name x)))
                          (macro-mutex-specific-set! x (thunk))
                          (macro-mutex-unlock! x)))))
               (loop))
             (macro-unlock-current-thread!))))
      (if (and ct
               (macro-vm-gc-intr-pending?)
               (macro-thread-safe-for-gc-finalizers? ct))
          (##gc-interrupt-drain-pending!)))))

(define-prim (##thread-resume-execution!)

  (##declare (not interrupts-enabled))

  (let* ((ct (macro-current-thread))
         (resume-thunk (macro-thread-resume-thunk ct)))
    (if (##fx= (macro-thread-intr-defer ct) 0)
        (##thread-drain-interrupts!))
    ;; Poll stack limit after releasing scheduler locks so rapid
    ;; thread-switch chains (___THREAD_SAVE break frames) cannot march
    ;; stack_break past alloc_stack_limit without refilling a stack msection.
    (let ()
      (##declare (interrupts-enabled))
      (resume-thunk))))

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

  ;; Non-returning scheduler entry: once the current thread has been saved and
  ;; detached (___CURRENTTHREAD == #f), sever stale continuation links below
  ;; stack_break so an idle processor never pins migrated/exited thread frames,
  ;; while any subsequent stack overflow inside idle waits keeps its own live
  ;; return break frame intact.
  (macro-case-target
   ((c C)
    (##c-code
     "if (___CURRENTTHREAD == ___FAL && ___ps->stack_break != 0) {
        ___WORD *___sb = ___ps->stack_break;
        ___GC_SATB_STACK_BREAK_BARRIER(___ps, ___FP_STK(___sb, -___BREAK_FRAME_NEXT), ___END_OF_CONT_MARKER);
        ___FP_SET_STK(___sb, -___BREAK_FRAME_NEXT, ___END_OF_CONT_MARKER)
        ___FORBID_STACK_OVERFLOW_UNDO(___sb)
      }
      ___RESULT = ___VOID;"))
   (else (##void)))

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

            (let* ((p (macro-current-processor))
                   (still-has-work? (##not (##eq? (macro-btq-leftmost p) p)))
                   (flush-peer?
                    (macro-case-target
                     ((c C)
                      (##c-code
                       "___WORD ___u = ___AW_LOAD_RELAXED(&___ps->unnotified_local_work_);
                        if (___u != 0) ___AW_STORE_RELEASE(&___ps->unnotified_local_work_, 0);
                        ___RESULT = ___BOOLEAN(___u != 0 && ___ARG1 != ___FAL);"
                       still-has-work?))
                     (else #f))))

              ;; resume execution of the thread (this sets the processor's
              ;; current thread, and the thread's last-processor field)
              (macro-thread-restore!
               next-thread
               (lambda ()

                 ;; release low-level lock of thread
                 (macro-unlock-current-thread!)

                 ;; release low-level lock of processor
                 (macro-unlock-current-processor!)

                 (if flush-peer?
                     (macro-notify-idle-after-local-enqueue! p))

                 (##thread-resume-execution!)))))))

   (begin

     ;; There are no runnable threads locally, so try to steal an unpinned
     ;; thread from another processor:
     ;; 1. Snapshot global unpinned-enqueue epoch BEFORE scanning victims so
     ;;    ##wait-idle-if-unchanged! forms a complete Dekker fence.
     ;; 2. Advance per-processor rotating victim cursor to prevent convoying.
     ;; 3. Lock-free multi-word runq_nonempty_bits_ peeks skip empty
     ;;    victims with zero ticket-lock RMWs / cache-line invalidations.
     ;; 4. Bounded 4-hop rbtree successor scan bypasses pinned head-of-line
     ;;    threads or momentarily locked threads.
     ;; 5. Bounded 3-pass retry when a non-empty victim was transiently
     ;;    contended before falling into kernel wait.

     (let* ((np (##current-vm-processor-count))
            (self-proc (macro-current-processor))
            (self-id (##current-processor-id))
            (epoch0 (if (##fx> np 1) (##vm-enqueue-epoch-sum) 0))
            (span (##fx- np 1))
            (start (if (##fx> span 0)
                       (macro-processor-steal-cursor-advance! self-proc np)
                       0))
            (any-nonempty?
             (if (##fx<= np 1)
                 #f
                 (macro-case-target
                  ((c C)
                   (##c-code
                    "___virtual_machine_state ___vm = ___VMSTATE_FROM_PSTATE(___ps);
                     ___WORD ___np = ___INT(___ARG1);
                     ___WORD ___sid = ___INT(___ARG2);
                     ___WORD ___nwords = (___np + ___WORD_WIDTH - 1) / ___WORD_WIDTH;
                     ___WORD ___w;
                     ___BOOL ___found = 0;
                     if (___nwords > ___RUNQ_BITMAP_WORDS)
                       ___nwords = ___RUNQ_BITMAP_WORDS;
                     for (___w = 0; ___w < ___nwords; ___w++) {
                       ___UWORD ___bits = ___CAST(___UWORD, ___AW_LOAD_ACQUIRE(&___vm->runq_nonempty_bits_[___w]));
                       ___WORD ___base = ___w * ___WORD_WIDTH;
                       ___WORD ___rem = ___np - ___base;
                       if (___rem < ___WORD_WIDTH)
                         ___bits &= (___CAST(___UWORD, 1) << ___rem) - ___CAST(___UWORD, 1);
                       if (___sid >= ___base && ___sid < ___base + ___WORD_WIDTH)
                         ___bits &= ~(___CAST(___UWORD, 1) << (___sid - ___base));
                       if (___bits != 0) {
                         ___found = 1;
                         break;
                       }
                     }
                     ___RESULT = ___BOOLEAN(___found);"
                    np self-id))
                  (else #t)))))

       (let loop ((k (if any-nonempty? 0 span)) (saw-contended? #f))
         (if (##fx< k span)

             (let* ((off (let ((s (##fx+ start k)))
                           (##fx+ 1 (if (##fx>= s span) (##fx- s span) s))))
                    (id (let ((s (##fx+ self-id off)))
                          (if (##fx>= s np) (##fx- s np) s)))
                    (bit-set?
                     (macro-case-target
                      ((c C)
                       (##c-code
                        "___WORD ___id = ___INT(___ARG1);
                         ___WORD ___widx = ___id / ___WORD_WIDTH;
                         ___WORD ___bit = ___id % ___WORD_WIDTH;
                         ___UWORD ___m = ___CAST(___UWORD, ___AW_LOAD_RELAXED(&___VMSTATE_FROM_PSTATE(___ps)->runq_nonempty_bits_[___widx]));
                         ___RESULT = ___BOOLEAN((___m & (___CAST(___UWORD, 1) << ___bit)) != 0);"
                        id))
                      (else #t))))

               (if (##not bit-set?)
                   ;; Bitmask indicates peer queue is empty: skip touching its cache line.
                   (loop (##fx+ k 1) saw-contended?)

                   (let ((victim-processor (##processor id)))

                     ;; Bitmask indicates victim may have work; attempt non-blocking lock
                     ;; before reading victim's btq (which also lazily clears stale bits).
                     (if (##not (macro-trylock-processor! victim-processor))

                         (loop (##fx+ k 1) #t)

                         ;; Steal oldest thread in the highest-priority band first
                         ;; (coarse-grained subtree stealing paired with LIFO local
                         ;; spawn), walking predecessor within the top priority band
                         ;; and falling back to successor if top-band threads are
                         ;; pinned or transiently locked.
                         (let ((oldest-top (##thread-priority-oldest-highest victim-processor)))
                           (let scan ((cand oldest-top)
                                      (dir-pred? #t)
                                      (hops 0)
                                      (local-contended? saw-contended?))
                             (cond ((##fx>= hops 4)
                                    (macro-processor-runq-clear-if-empty! victim-processor)
                                    (macro-unlock-processor! victim-processor)
                                    (loop (##fx+ k 1) local-contended?))

                                   ((##eq? cand victim-processor)
                                    (if (and dir-pred? (##not (##eq? oldest-top victim-processor)))
                                        (scan (##thread-priority-successor
                                               oldest-top
                                               victim-processor)
                                              #f
                                              hops
                                              local-contended?)
                                        (begin
                                          (macro-processor-runq-clear-if-empty! victim-processor)
                                          (macro-unlock-processor! victim-processor)
                                          (loop (##fx+ k 1) local-contended?))))

                                   ((macro-thread-pinned cand)
                                    (scan (if dir-pred?
                                              (##thread-priority-predecessor
                                               cand
                                               victim-processor)
                                              (##thread-priority-successor
                                               cand
                                               victim-processor))
                                          dir-pred?
                                          (##fx+ hops 1)
                                          local-contended?))

                                   ((##not (macro-trylock-thread! cand))
                                    (scan (if dir-pred?
                                              (##thread-priority-predecessor
                                               cand
                                               victim-processor)
                                              (##thread-priority-successor
                                               cand
                                               victim-processor))
                                          dir-pred?
                                          (##fx+ hops 1)
                                          #t))

                                   (else
                                    ;; remove the thread from the victim run queue
                                    (macro-processor-runq-remove! victim-processor cand)

                                    (let* ((victim-still-has-work?
                                            (##not (##eq? (macro-btq-leftmost victim-processor)
                                                          victim-processor)))
                                           (cascade-peer?
                                            (macro-case-target
                                             ((c C)
                                              (##c-code
                                               "___processor_state ___vps =
                                                  ___PSTATE_FROM_PROCESSOR_ID(___INT(___ARG1),
                                                                              ___VMSTATE_FROM_PSTATE(___ps));
                                                ___WORD ___u = ___AW_LOAD_RELAXED(&___vps->unnotified_local_work_);
                                                if (___u != 0) ___AW_STORE_RELEASE(&___vps->unnotified_local_work_, 0);
                                                ___RESULT = ___BOOLEAN(___u != 0 && ___ARG2 != ___FAL);"
                                               (macro-processor-id victim-processor)
                                               victim-still-has-work?))
                                             (else #f))))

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

                                         (if cascade-peer?
                                             (macro-notify-idle-after-local-enqueue! self-proc))

                                         (##thread-resume-execution!))))))))))))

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

                           (if (##fx> np 1)
                               (##wait-idle-if-unchanged! epoch0)
                               (##wait! #f #t))
                           (macro-case-target
                            ((c C)
                             (##c-code "___STACK_TRIP_ON_IF_INTERRUPT_REQ(); ___RESULT = ___VOID;"))
                            (else
                             (##void)))
                           (##service-interrupts!)
                           (##other-interrupt!)
                           (##thread-schedule!))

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

                             (macro-case-target
                              ((c C)
                               (##c-code "___STACK_TRIP_ON_IF_INTERRUPT_REQ(); ___RESULT = ___VOID;"))
                              (else
                               (##void)))
                             (##service-interrupts!)

                             (cond ((##not (##fx< code 0)) ;; no error?
                                    (##thread-schedule!))

                                   ((##fx= code ##err-code-EINTR)

                                    (##thread-schedule!))

                                   (else

                                    ;; there was an error that cannot
                                    ;; be handled, so force the
                                    ;; primordial thread to wakeup (it
                                    ;; can't be currently runnable) and
                                    ;; raise a "scheduler error"
                                    ;; exception

                                    (##thread-report-scheduler-error! code)

                                    ;; schedule next runnable thread
                                    (##thread-schedule!)))))))))))))))

(define-prim (##thread-report-scheduler-error! code)

  (##declare (not interrupts-enabled))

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


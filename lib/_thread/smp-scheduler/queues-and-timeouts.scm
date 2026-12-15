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

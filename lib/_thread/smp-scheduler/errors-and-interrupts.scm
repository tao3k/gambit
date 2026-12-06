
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


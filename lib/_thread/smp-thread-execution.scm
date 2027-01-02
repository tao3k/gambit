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

(define-prim (##thread-void-defer-action!)
  (##declare (not interrupts-enabled))
  (##void))

(define-prim (##thread-abandoned-mutex-action!)
  (##declare (not interrupts-enabled))
  (macro-raise (macro-make-constant-abandoned-mutex-exception)))

(define-prim (##thread-abandoned-mutex-defer-action!)
  (##declare (not interrupts-enabled))
  (let* ((ct (macro-current-thread))
         (m (if ct (macro-thread-result ct) #f)))
    (if ct
        (begin
          (macro-thread-result-set! ct #f)
          (if (macro-mutex? m)
              (##mutex-unlock-defer! m)
              (let ((d (macro-thread-intr-defer ct)))
                (if (##fx> d 0)
                    (let ((nd (##fx- d 1)))
                      (macro-thread-intr-defer-set! ct nd)
                      (if (##fx= nd 0)
                          (##thread-drain-interrupts!))))))))
    (macro-raise (macro-make-constant-abandoned-mutex-exception))))

(define-prim (##thread-locked-mutex-action!)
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

  ;; Assumes that exclusive access to the processor has been acquired by
  ;; setup_processor_scmobj_pstate before spawning this processor thread.
  ;; Initialize all non-allocating fields while locked, then release the
  ;; processor lock BEFORE allocating the per-processor floats f64vector:
  ;; triggering ___CHECK_HEAP -> ___garbage_collect -> barrier_sync_op while
  ;; holding the processor ticket lock deadlocks with any peer processor
  ;; spinning on macro-lock-processor! with interrupts disabled (e.g.
  ;; ##thread-migrate-to! during VM resize). Placing (##enable-interrupts!)
  ;; between (macro-make-floats) and (macro-lock-processor! p) establishes a
  ;; GVM call boundary so ___CHECK_HEAP executes while p is unlocked, never
  ;; deferred past the re-lock. Only (macro-current-processor) accesses its
  ;; own floats vector, and no thread executes here until
  ;; ##thread-schedule-with-acquired-processor!.
  (let ((p (##current-processor)))
    (macro-processor-init-no-alloc! p (##current-processor-id))
    (macro-unlock-processor! p)
    (let ((floats (macro-make-floats)))
      (##enable-interrupts!)
      (macro-lock-processor! p)
      (macro-processor-floats-set! p floats)
      (##thread-schedule-with-acquired-processor!))))

(macro-case-target
 ((c C)
  (##c-return-on-other-processor-hook-set!
   (lambda (id)
     (##thread-migrate-to! id)))
  ;; Evacuate unpinned peer threads from the calling processor's local runqueue
  ;; AND sleeping timer threads from its local timeout queue (`toq`) onto
  ;; unblocked sibling processors before entering an unpreemptable Zero-GC
  ;; enclave or a blocking off-heap futex wait.
  ;; Lock discipline: holds at most one processor lock at a time, uses
  ;; non-blocking trylock on victim threads, obeys canonical
  ;; `thread_lock < processor_lock` on re-insertion, and serializes
  ;; `zero_gc_blocking_wait_ = 1` publication and target admission under the
  ;; target processor's lock (eliminating TOCTOU races where two concurrent
  ;; blockers could otherwise hand a timer to each other). Zero heap allocation.
  (define-prim (##processor-evacuate-unpinned-runq!)
    (##declare (not interrupts-enabled))
    (let ((np (##current-vm-processor-count)))
      (if (##fx<= np 1)
          (##c-code
           "___AW_STORE_RELEASE(&___ps->zero_gc_blocking_wait_, 1);
            ___RESULT = ___VOID;")
          (let* ((self (macro-current-processor))
                 (self-id (##current-processor-id))
                 (is-unblocked?
                  (lambda (tid)
                    (##c-code
                     "___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
                      ___processor_state ___cps = ___PSTATE_FROM_PROCESSOR_ID(___INT(___ARG1), ___vms);
                      ___RESULT = ___BOOLEAN(___AW_LOAD_ACQUIRE(&___cps->zero_gc_blocking_wait_) == 0);"
                     tid)))
                 (pick-sibling
                  (lambda (rr)
                    (##c-code
                     "___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
                      ___WORD ___self_id = ___INT(___ARG1);
                      ___WORD ___np = ___INT(___ARG2);
                      ___WORD ___rr = ___INT(___ARG3);
                      ___WORD ___span = ___np - 1;
                      ___WORD ___chosen = (___self_id + 1 + (___rr % ___span)) % ___np;
                      ___WORD ___k;
                      for (___k = 0; ___k < ___span; ___k++)
                        {
                          ___WORD ___cand = (___self_id + 1 + ((___rr + ___k) % ___span)) % ___np;
                          ___processor_state ___cps = ___PSTATE_FROM_PROCESSOR_ID(___cand, ___vms);
                          if (___AW_LOAD_ACQUIRE(&___cps->zero_gc_blocking_wait_) == 0)
                            {
                              ___chosen = ___cand;
                              break;
                            }
                        }
                      ___RESULT = ___FIX(___chosen);"
                     self-id np rr)))
                 (insert-runq-unblocked!
                  (lambda (t rr0)
                    (let retry ((rr rr0) (attempts 0))
                      (let* ((tid (pick-sibling rr))
                             (target (##processor tid)))
                        (macro-lock-processor! target)
                        (if (or (is-unblocked? tid) (##fx>= attempts np))
                            (begin
                              (macro-processor-runq-insert! target t)
                              (macro-unlock-processor! target)
                              (macro-unlock-thread! t)
                              (##wait-abort! target)
                              (##vm-work-notify-one!))
                            (begin
                              (macro-unlock-processor! target)
                              (retry (##fx+ rr 1) (##fx+ attempts 1))))))))
                 (insert-toq-unblocked!
                  (lambda (t rr0)
                    (let retry ((rr rr0) (attempts 0))
                      (let* ((tid (pick-sibling rr))
                             (target (##processor tid)))
                        (macro-lock-processor! target)
                        (if (or (is-unblocked? tid) (##fx>= attempts np))
                            (begin
                              (##toq-insert! target t)
                              (macro-unlock-processor! target)
                              (macro-unlock-thread! t)
                              (##wait-abort! target)
                              (##vm-work-notify-all!))
                            (begin
                              (macro-unlock-processor! target)
                              (retry (##fx+ rr 1) (##fx+ attempts 1)))))))))
            ;; Publish zero_gc_blocking_wait_ = 1 strictly under self's processor lock
            ;; so any concurrent evacuator targeting self either inserts before this
            ;; lock (and is drained below) or observes 1 under self's lock and skips self.
            (macro-lock-processor! self)
            (##c-code
             "___AW_STORE_RELEASE(&___ps->zero_gc_blocking_wait_, 1);
              ___RESULT = ___VOID;")
            (let ((has-runq? (##not (##eq? (macro-btq-leftmost self) self)))
                  (has-toq? (##not (##eq? (macro-toq-leftmost self) self))))
              (macro-unlock-processor! self)
              (if has-runq?
                  (let loop ((rr 0))
                    (macro-lock-processor! self)
                    (let ((t (let scan ((cand (macro-btq-leftmost self))
                                        (hops 0))
                               (cond ((or (##eq? cand self) (##fx>= hops 8))
                                      #f)
                                     ((macro-thread-pinned cand)
                                      (scan (##thread-priority-successor cand self)
                                            (##fx+ hops 1)))
                                     ((##not (macro-trylock-thread! cand))
                                      (scan (##thread-priority-successor cand self)
                                            (##fx+ hops 1)))
                                     (else
                                      (macro-processor-runq-remove! self cand)
                                      cand)))))
                      (macro-processor-runq-clear-if-empty! self)
                      (macro-unlock-processor! self)
                      (if t
                          (begin
                            (insert-runq-unblocked! t rr)
                            (loop (##fx+ rr 1)))))))
              (if has-toq?
                  (let tloop ((rr 0) (tries 0))
                    (if (##fx< tries 2048)
                        (begin
                          (macro-lock-processor! self)
                          (let* ((cand (macro-toq-leftmost self))
                                 (t (cond ((##eq? cand self)
                                           #f)
                                          ((##not (macro-trylock-thread! cand))
                                           'busy)
                                          (else
                                           (##toq-remove! cand)
                                           cand))))
                            (macro-unlock-processor! self)
                            (cond ((##eq? t #f)
                                   (##void))
                                  ((##eq? t 'busy)
                                   (tloop rr (##fx+ tries 1)))
                                  (else
                                   (insert-toq-unblocked! t rr)
                                   (tloop (##fx+ rr 1) (##fx+ tries 1))))))))))))))
  (##zero-gc-pre-enter-hook-set! ##processor-evacuate-unpinned-runq!))
 (else
  (##void)))

(define-prim (##thread-migrate-to! id)
  (##declare (not interrupts-enabled))
  (if (##not (##fx= id (##current-processor-id)))
      (let ((old-pinned (macro-thread-pinned (macro-current-thread))))
        ;; Pin the migrating thread to target processor `p` before insertion
        ;; so neither the source processor nor an idle peer can work-steal it
        ;; back before `p` wakes up. Restore `old-pinned` on resume.
        (##check-heap-limit)
        (macro-lock-current-thread!)
        (macro-thread-save!
         (lambda (current-thread id)
           (let ((p (##processor id)))
             (macro-thread-pinned-set! current-thread p)
             (macro-lock-processor! p)
             (macro-thread-resume-thunk-set! current-thread ##thread-void-action!)
             (macro-processor-runq-insert! p current-thread)
             (macro-unlock-processor! p)
             ;; Never hold two processor locks simultaneously.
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
  (let ((p (##processor id)))
    (macro-lock-processor! p)
    (macro-processor-runq-insert! p thread)
    (macro-unlock-processor! p)
    (##wait-abort! p)
    ;;(macro-thread-reschedule-if-needed!)
    thread))

(define (##cvmr n)
  (##declare (not interrupts-enabled))
  (if (and (##fx> n 0)
           (##fx>= (##current-processor-id) n))
      (##thread-migrate-to! 0))
  (let ((res (##current-vm-resize ##startup-processor! n)))
    (if (and (##fx> (##current-vm-processor-count) 1)
             ##primordial-thread)
        (##tgroup-ensure-shards! (macro-thread-tgroup ##primordial-thread)))
    res))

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

(define-prim (##gc-interrupt-drain-pending!)

  (##declare (not interrupts-enabled))

  (let ((ct (macro-current-thread)))
    (if ct
        (if (macro-thread-safe-for-gc-finalizers? ct)
            (if (macro-vm-gc-intr-take-pending!)
                (##handle-gc-interrupt!)))
        (if (and ##primordial-thread
                 (macro-vm-gc-intr-take-pending!))
            (##thread-intr! ##primordial-thread #t ##gc-interrupt-run-or-defer!)))))

(define-prim (##gc-interrupt-run-or-defer!)

  (##declare (not interrupts-enabled))

  (let ((ct (macro-current-thread)))
    (if ct
        (if (macro-thread-safe-for-gc-finalizers? ct)
            (begin
              (macro-vm-gc-intr-take-pending!)
              (##handle-gc-interrupt!))
            ;; Thread holds intr-defer > 0 or owns a mutex: coalesce into the
            ;; VM-wide pending flag so arbitrary will finalizers never run
            ;; reentrantly on a lock-holding stack (prevents self-deadlock/ABBA).
            (macro-vm-gc-intr-mark-pending!))
        (begin
          (macro-vm-gc-intr-mark-pending!)
          (if ##primordial-thread
              (##thread-intr! ##primordial-thread #t ##gc-interrupt-drain-pending!))))))

(define-prim (##gc-interrupt!)

  (##declare (not interrupts-enabled))

  (##gc-interrupt-run-or-defer!))

(define-prim (##interrupt-some-thread-async! thunk)

  (##declare (not interrupts-enabled))

  (if (macro-current-thread)
      (thunk)
      (##thread-intr! ##primordial-thread #t thunk)))

;;;----------------------------------------------------------------------------

;;; Mailbox operations.

(define-prim (##thread-mailbox-get! thread)
  (##declare (not interrupts-enabled))
  (macro-lock-thread! thread)
  (let ((mb (macro-thread-mailbox thread)))
    (macro-unlock-thread! thread)
    (or mb
        (let ((candidate (macro-make-mailbox)))
          (##check-heap-limit)
          (macro-lock-thread! thread)
          (let ((mb (macro-thread-mailbox thread)))
            (if (##not mb)
                (macro-thread-mailbox-set! thread candidate))
            (macro-unlock-thread! thread)
            (or mb candidate))))))

(define-prim (##thread-mailbox-rewind)
  (##declare (not interrupts-enabled))
  (let ((mb (##thread-mailbox-get! (macro-current-thread))))
    (macro-mailbox-cursor-set! mb #f)
    (##void)))

(define-prim (thread-mailbox-rewind)
  (##thread-mailbox-rewind))

(define-prim (##thread-mailbox-extract-and-rewind)
  (##declare (not interrupts-enabled))
  (let* ((mb
          (##thread-mailbox-get! (macro-current-thread)))
         (mutex
          (macro-mailbox-mutex mb)))
    (macro-mutex-lock! mutex #f (macro-current-thread))
    (let ((cursor (macro-mailbox-cursor mb)))
      (if cursor
        (let* ((next (macro-fifo-next cursor))
               (next2 (macro-fifo-next next)))
          (macro-fifo-next-set! cursor next2)
          (if (##not (##pair? next2))
            (macro-fifo-tail-set! (macro-mailbox-fifo mb) cursor))
          (macro-mailbox-cursor-set! mb #f))))
    (macro-mutex-unlock! mutex)
    (##void)))

(define-prim (thread-mailbox-extract-and-rewind)
  (##thread-mailbox-extract-and-rewind))

(define-prim (##thread-mailbox-next-or-receive
              extract-and-rewind?
              prim
              absrel-timeout
              timeout-val)
  (##declare (not interrupts-enabled))
  (let ((timeout (macro-absent-obj)))
    (let loop ()
      (let* ((mb
              (##thread-mailbox-get! (macro-current-thread)))
             (mutex
              (macro-mailbox-mutex mb)))
        (macro-mutex-lock! mutex #f (macro-current-thread))
        (let* ((cursor
                (macro-mailbox-cursor mb))
               (next
                (if cursor
                  (macro-fifo-next cursor)
                  (macro-mailbox-fifo mb)))
               (next2
                (macro-fifo-next next)))
          (if (##pair? next2)
            (let ((result (macro-fifo-elem next2)))
              (if extract-and-rewind?
                (let ((next3 (macro-fifo-next next2)))
                  (macro-fifo-next-set! next next3)
                  (if (##not (##pair? next3))
                    (macro-fifo-tail-set! (macro-mailbox-fifo mb) next))
                  (macro-mailbox-cursor-set! mb #f))
                (macro-mailbox-cursor-set! mb next))
              (macro-mutex-unlock! mutex)
              (let ()
                (declare (interrupts-enabled))
                result))
            (begin
              (if (##eq? timeout (macro-absent-obj))
                (set! timeout
                  (##absrel-timeout->timeout
                   (if (##eq? absrel-timeout (macro-absent-obj))
                     #f
                     absrel-timeout))))
              (if (##mutex-signal-and-condvar-wait!
                   mutex
                   (macro-mailbox-condvar mb)
                   timeout)
                (loop)
                (if (##eq? timeout-val (macro-absent-obj))
                  (##raise-mailbox-receive-timeout-exception
                   prim
                   absrel-timeout
                   timeout-val)
                  timeout-val)))))))))

(define-prim (thread-mailbox-next
              #!optional
              (absrel-timeout (macro-absent-obj))
              (timeout-val (macro-absent-obj)))
  (macro-force-vars (absrel-timeout)
    (if (or (##eq? absrel-timeout (macro-absent-obj))
            (macro-absrel-time-or-false? absrel-timeout))
      (##thread-mailbox-next-or-receive
       #f
       thread-mailbox-next
       absrel-timeout
       timeout-val)
      (##fail-check-absrel-time-or-false
       1
       thread-mailbox-next
       absrel-timeout
       timeout-val))))

(define-prim (thread-receive
              #!optional
              (absrel-timeout (macro-absent-obj))
              (timeout-val (macro-absent-obj)))
  (macro-force-vars (absrel-timeout)
    (if (or (##eq? absrel-timeout (macro-absent-obj))
            (macro-absrel-time-or-false? absrel-timeout))
      (##thread-mailbox-next-or-receive
       #t
       thread-receive
       absrel-timeout
       timeout-val)
      (##fail-check-absrel-time-or-false
       1
       thread-receive
       absrel-timeout
       timeout-val))))

(define-prim (##thread-send thread obj)
  (##declare (not interrupts-enabled))
  (let* ((mb
          (##thread-mailbox-get! thread))
         (mutex
          (macro-mailbox-mutex mb)))
    (##check-heap-limit) ;; prevent GC while mutex is locked
    (macro-mutex-lock! mutex #f (macro-current-thread))
    (macro-fifo-insert-at-tail! (macro-mailbox-fifo mb) obj)
    (macro-mutex-unlock! mutex)
    (##condvar-signal! (macro-mailbox-condvar mb) #f)
    (##void)))

(define-prim (thread-send thread obj)
  (##declare (not interrupts-enabled))
  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-send thread obj)
      (begin
        (macro-lock-thread! thread)
        (macro-check-initialized-thread thread (thread-send thread obj)
          (begin
            (macro-unlock-thread! thread)
            (##thread-send thread obj)))))));;TODO: merge unlock and lock


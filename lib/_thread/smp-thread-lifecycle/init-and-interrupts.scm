;;;----------------------------------------------------------------------------

;; The procedure thread-init! initializes an uninitialized thread (so
;; that it is suitable for calling the procedure thread-start! to make
;; it runnable) and returns the thread.

;; Uninitialized threads can be created when using the special form
;; define-type-of-thread, which defines subtypes of the basic thread
;; type.  When the constructor of a thread subtype is called, it
;; creates an uninitialized thread (i.e. it doesn't yet have a thunk
;; to run, a name, and a thread group).
;;
;; For example:

#;
(begin

 (define-type-of-thread mythread
   myfield)

 (define t (make-mythread "hello")) ;; create an uninitialized thread

 (thread-init! ;; initialize the thread
  t
  (lambda () (println (mythread-myfield (current-thread)))))

 (thread-join! (thread-start! t)) ;; prints "hello"
)

(define-prim (thread-init!
              thread
              thunk
              #!optional
              (n (macro-absent-obj))
              (tg (macro-absent-obj)))

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread thunk n tg)
    (let* ((name
            (if (##eq? n (macro-absent-obj))
                (##void)
                n))
           (tgroup
            (if (##eq? tg (macro-absent-obj))
                (macro-thread-tgroup (macro-current-thread))
                tg)))
      (macro-check-thread thread 1 (thread-init! thread thunk n tg)
        (macro-check-procedure thunk 2 (thread-init! thread thunk n tg)
          (macro-check-tgroup tgroup 4 (thread-init! thread thunk n tg)
            (begin
              (macro-lock-thread! thread)
              (macro-check-not-initialized-thread
                thread
                (thread-init! thread thunk n tg)
                (begin
                  (macro-thread-init! thread thunk name tgroup)
                  (macro-unlock-thread! thread)
                  thread)))))))))

;;;----------------------------------------------------------------------------

;; The procedure thread-name returns the name of the thread parameter,
;; which must be an initialized thread.

(define-prim (thread-name thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-name thread)
      (begin
        (macro-lock-thread! thread)
        (macro-check-initialized-thread thread (thread-name thread)
          (let ((result (macro-thread-name thread)))
            (macro-unlock-thread! thread)
            result))))))

;;;----------------------------------------------------------------------------

;; The procedure thread-thread-group returns the thread-group of the
;; thread parameter, which must be an initialized thread.

(define-prim (thread-thread-group thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-thread-group thread)
      (begin
        (macro-lock-thread! thread)
        (macro-check-initialized-thread thread (thread-thread-group thread)
          (let ((result (macro-thread-tgroup thread)))
            (macro-unlock-thread! thread)
            result))))))

;;;----------------------------------------------------------------------------

;; The procedure thread-specific returns the content of the
;; thread's specific field.

(define-prim (thread-specific thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-specific thread)
      (macro-thread-specific thread))))

;; The procedure thread-specific-set! stores a value into the
;; thread's specific field.

(define-prim (thread-specific-set! thread obj)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-specific-set! thread obj)
      (begin
        (macro-thread-specific-set! thread obj)
        (##void)))))

(define-prim (##thread-control-state)
  (##declare (not interrupts-enabled))
  (macro-thread-control-state (macro-current-thread)))

(define-prim (##thread-control-state-set! obj)
  (##declare (not interrupts-enabled))
  (macro-thread-control-state-set! (macro-current-thread) obj)
  (##void))

;;;----------------------------------------------------------------------------

;; The procedure thread-interrupt! causes the target thread to either
;; be interrupted in the midst of execution, or, if it was blocked, to
;; wake up temporarily, to execute a thunk.

(define-prim (thread-interrupt!
              thread
              #!optional
              (thunk (macro-absent-obj)))

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread thunk)
    (macro-check-thread thread 1 (thread-interrupt! thread thunk)
      (if (##eq? thunk (macro-absent-obj))
          (##thread-interrupt! thread)
          (macro-check-procedure thunk 2 (thread-interrupt! thread thunk)
            (##thread-interrupt! thread thunk))))))

(define-prim (##thread-interrupt!
              thread
              #!optional
              (act (macro-absent-obj)))

  (##declare (not interrupts-enabled))

  (let ((action
         (if (##eq? act (macro-absent-obj))
             ##user-interrupt!
             act)))

    (if (##eq? thread (macro-current-thread))

        (action)

        (begin

          ;; Check if the thread is interruptable (it must be active,
          ;; i.e. started but not terminated). Note that the thread
          ;; may subsequently terminate before the interrupt reaches
          ;; it and is handled. However this will cause the result
          ;; mutex in ##thread-intr! to be abandoned, and thus raise
          ;; an abandoned-mutex exception.

          ;; acquire low-level lock of thread
          (macro-lock-thread! thread)

          (if (or (##not (macro-started-thread? thread))
                  (macro-terminated-thread-given-initialized? thread))
              (begin

                ;; Thread is inactive.

                ;; release low-level lock of thread
                (macro-unlock-thread! thread)

                (##raise-inactive-thread-exception thread-interrupt! thread act))
              (begin

                ;; Thread is active and can be interrupted.

                ;; release low-level lock of thread
                (macro-unlock-thread! thread)

                (##thread-intr! thread #f action)))))))

(define-prim (##thread-intr! thread async? thunk)

  (##declare (not interrupts-enabled))

  ;; Separate immutable service identity from the caller's wait state. The
  ;; target owns completion until normal return or its existing mutex-abandon
  ;; protocol; notification and queue removal do not constitute completion.
  (let* ((completion (##make-mutex #f))
         (request (macro-make-thread-request
                   thread thunk completion 'queued (##void)))
         (interrupt request))
    (if async?
        ;; Async delivery may execute on an idle processor where
        ;; (macro-current-thread) is #f (e.g. ##gc-interrupt!,
        ;; ##user-interrupt!, ##thread-report-scheduler-error!).
        ;; Never enter ##mutex-acquire-with-acquired-lock! or ##mutex-wait!
        ;; without a live current thread.
        (begin
          (##check-heap-limit)
          (macro-lock-mutex! completion)
          (macro-lock-thread! thread)
          (if (macro-terminated-thread-given-initialized? thread)
              (begin
                (macro-unlock-thread! thread)
                (macro-unlock-mutex! completion)
                (##void))
              (begin
                (macro-btq-link! completion thread)
                (macro-unlock-thread! thread)
                (macro-unlock-mutex! completion)
                (##thread-intr-propagate! interrupt)
                (##void))))
        (begin
          (macro-mutex-lock! completion #f thread)
          (##thread-intr-propagate! interrupt)
          ;; Waiting grants no service ownership. Anonymous acquisition also
          ;; avoids leaving a private completion mutex owned by an exception
          ;; catcher when target termination wakes the requester.
          (macro-mutex-lock-anonymously! completion #f)
          (macro-lock-mutex! completion)
          (let ((returned? (##eq? (macro-thread-request-state request) 'returned))
                (result (macro-thread-request-result request)))
            (if (##not returned?)
                (macro-thread-request-state-set! request 'abandoned))
            (macro-mutex-unlock-with-acquired-lock! completion)
            (if returned?
                result
                (##thread-abandoned-mutex-action!)))))))

(define-prim (##thread-intr-service! request)
  (##declare (not interrupts-enabled))
  (let ((completion (macro-thread-request-completion request)))
    ;; Claim under the same lock that publishes the terminal result. Neither
    ;; the waiter's saved continuation nor a processor notification owns it.
    (macro-lock-mutex! completion)
    (let* ((queued? (##eq? (macro-thread-request-state request) 'queued))
           (owner? (##eq? (macro-btq-owner completion)
                          (macro-thread-request-target request)))
           (claim? (and queued? owner?)))
      (if queued?
          (macro-thread-request-state-set! request
                                           (if owner? 'running 'abandoned)))
      (macro-unlock-mutex! completion)
      (if claim?
          (let ((result ((macro-thread-request-thunk request))))
            ;; A user multi-shot continuation can reenter this suffix after
            ;; completion. Preserve its control flow but never unlock another
            ;; owner's mutex or publish the same request's result twice.
            (##check-heap-limit)
            (macro-lock-mutex! completion)
            (let* ((running? (##eq? (macro-thread-request-state request) 'running))
                   (owner? (##eq? (macro-btq-owner completion)
                                  (macro-thread-request-target request)))
                   (commit? (and running? owner?)))
              ;; Termination may have transferred the physical completion
              ;; mutex while a user continuation retained this activation.
              (if (and running? (##not owner?))
                  (macro-thread-request-state-set! request 'abandoned))
              (if commit?
                  (begin
                    (macro-thread-request-result-set! request result)
                    (macro-thread-request-state-set! request 'returned)))
              (if commit?
                  (macro-mutex-unlock-with-acquired-lock! completion)
                  (macro-unlock-mutex! completion))))))))

(define-prim (##thread-intr-dispatch! interrupt)
  (##declare (not interrupts-enabled))
  (let ((payload (##vector-ref interrupt 1)))
    (cond ((##procedure? payload) (payload interrupt))
          ((macro-thread-request? interrupt)
           (if (##eq? (macro-thread-request-target interrupt)
                      (macro-current-thread))
               (##thread-intr-service! interrupt)
               (##thread-intr-propagate! interrupt))))))

(define-prim (##thread-intr-propagate-locked! interrupt)

  (##declare (not interrupts-enabled))

  ;; Hoisted out of ##thread-intr-propagate! to avoid allocating a closure
  ;; capturing `thread` on every interrupt propagation.
  (let ((thread (macro-thread-request-target interrupt)))
    (if (macro-terminated-thread-given-initialized? thread)
        #f
        (let ((last-processor (macro-thread-last-processor thread)))
          (macro-lock-processor! last-processor)
          (let ((running?
                 (##eq? thread
                        (macro-processor-current-thread last-processor)))
                (id (macro-processor-id last-processor)))
            (macro-unlock-processor! last-processor)
            (if running?
                id
                (begin
                  (let ((tail (macro-thread-interrupts-tail thread)))
                    (macro-thread-interrupts-tail-set! thread interrupt)
                    (if (##null? tail)
                        (macro-thread-interrupts-head-set! thread interrupt)
                        (##vector-set! tail 0 interrupt)))
                  (macro-add-thread-to-run-queue-of-current-processor-preferably! thread)
                  #f)))))))

(define-prim (##thread-intr-propagate! interrupt)

  (##declare (not interrupts-enabled))

  ;; Decide under the thread lock; dispatch only after its sole owner has
  ;; released it.  Every outcome, including termination, returns through
  ;; ##thread-lock-remove-btq-toq! and therefore closes the same lock lease.
  (let* ((thread (macro-thread-request-target interrupt))
         (processor
          (##thread-lock-remove-btq-toq!
           thread
           ##thread-intr-propagate-locked!
           interrupt)))
    (if processor
        (##raise-high-level-interrupt processor interrupt))))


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

;; Local inline macros (compiled inside _thread.c only, never exported to
;; interpreted _thread#.scm): atomic acquire/release access to request[4],
;; which exclusively holds permanent symbols ('queued/'running/'returned/'abandoned)
;; so SATB pre-store logging suffices with zero generational WB slow-path calls.
(##define-macro (macro-thread-request-state-acq request)
  `(##c-code
    "___RESULT = ___WORD_LOAD_ACQUIRE(&___BODY_AS(___ARG1, ___tVECTOR)[4]);"
    ,request))

(##define-macro (macro-thread-request-state-rel-set! request val)
  `(##c-code
    "___WORD *___slot = &___BODY_AS(___ARG1, ___tVECTOR)[4];
     if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
       ___SCMOBJ ___old = ___WORD_LOAD_RELAXED(___slot);
       if (___MEM_ALLOCATED(___old))
         ___EXT(___gc_satb_barrier_val)(___ps, ___old);
     }
     ___WORD_STORE_RELEASE(___slot, ___ARG2);
     ___RESULT = ___VOID;"
    ,request
    ,val))

(##define-macro (macro-thread-intr-wait-completion! request completion dispatch)
  `(let ((request ,request) (completion ,completion) (dispatch ,dispatch))
     (let ((p (macro-current-processor)))
       (##c-code
        "___SCMOBJ ___req = ___ARG1;
         ___SCMOBJ ___pid = ___ARG2;
         ___SCMOBJ ___ret_sym = ___ARG3;
         int ___local_empty = (___ARG4 != ___FAL) ? 1 : 0;
         ___virtual_machine_state ___vm = ___VMSTATE_FROM_PSTATE(___ps);
         unsigned int ___budget = ___conc_intr_spin_budget(
           ___CAST(int, ___vm->processor_count),
           ___FIXNUMP(___pid) ? 1 : 0,
           ___local_empty);
         if (___budget > 0u) {
           ___WORD *___slot = &___BODY_AS(___req, ___tVECTOR)[4];
           unsigned int ___step = 0u;
           for (;;) {
             ___SCMOBJ ___st = ___WORD_LOAD_ACQUIRE(___slot);
             int ___done = (___st == ___ret_sym) ? 1 : 0;
             uint64_t ___intr =
               ___CAST(uint64_t, ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___ps->intr_flag[___INTR_SYNC_OP]))) |
               ___CAST(uint64_t, ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___ps->intr_flag[___INTR_OTHER])));
             if (!___conc_intr_spin_continue(___step, ___budget, ___done, ___intr))
               break;
             ___CPU_RELAX();
             ___step++;
           }
         }
         ___RESULT = ___VOID;"
        request
        dispatch
        'returned
        (##eq? (macro-btq-leftmost-atomic-ref p) p)))
     (##check-heap-limit)
     (macro-lock-mutex! completion)
     (let ((owner (macro-btq-owner completion)))
       (if (or (##eq? owner (macro-mutex-state-not-abandoned))
               (##eq? owner (macro-mutex-state-abandoned)))
           ;; Target already settled completion (returned or terminated) before
           ;; we needed to park: inspect terminal state and release in ONE lock.
           (let ((returned? (##eq? (macro-thread-request-state-acq request) 'returned))
                 (result (macro-thread-request-result request)))
             (if (##not returned?)
                 (macro-thread-request-state-rel-set! request 'abandoned))
             (macro-unlock-mutex! completion)
             (if returned?
                 result
                 (##thread-abandoned-mutex-action!)))
           (begin
             ;; Target still owns completion: park anonymously without leaving
             ;; completion owned by an exception catcher on abandonment.
             (macro-unlock-mutex! completion)
             (##mutex-wait! completion #t #f)
             (##check-heap-limit)
             (macro-lock-mutex! completion)
             (let ((returned? (##eq? (macro-thread-request-state-acq request) 'returned))
                   (result (macro-thread-request-result request)))
               (if (##not returned?)
                   (macro-thread-request-state-rel-set! request 'abandoned))
               (macro-mutex-unlock-with-acquired-lock! completion)
               (if returned?
                   result
                   (##thread-abandoned-mutex-action!))))))))

(define-prim (##thread-intr-attach-propagate-active-locked! request)
  (##declare (not interrupts-enabled))
  (let ((thread (macro-thread-request-target request)))
    (if (or (##not (macro-started-thread? thread))
            (macro-terminated-thread-given-initialized? thread))
        'inactive
        (begin
          (macro-btq-link! (macro-thread-request-completion request) thread)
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
                      (macro-thread-interrupts-tail-set! thread request)
                      (if (##null? tail)
                          (macro-thread-interrupts-head-set! thread request)
                          (##vector-set! tail 0 request)))
                    (macro-add-thread-to-run-queue-of-current-processor-preferably! thread)
                    #f))))))))

(define-prim (##thread-intr-attach-propagate-locked! request)
  (##declare (not interrupts-enabled))
  (let ((thread (macro-thread-request-target request)))
    (if (macro-terminated-thread-given-initialized? thread)
        'terminated
        (begin
          (macro-btq-link! (macro-thread-request-completion request) thread)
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
                      (macro-thread-interrupts-tail-set! thread request)
                      (if (##null? tail)
                          (macro-thread-interrupts-head-set! thread request)
                          (##vector-set! tail 0 request)))
                    (macro-add-thread-to-run-queue-of-current-processor-preferably! thread)
                    #f))))))))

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

        (let* ((completion (##make-mutex #f))
               (request (macro-make-thread-request
                         thread action completion 'queued (##void)))
               (dispatch
                (##thread-lock-remove-btq-toq!
                 thread
                 ##thread-intr-attach-propagate-active-locked!
                 request)))
          (if (##eq? dispatch 'inactive)
              (##raise-inactive-thread-exception thread-interrupt! thread act)
              (begin
                (if (##fixnum? dispatch)
                    (##raise-high-level-interrupt dispatch request))
                (macro-thread-intr-wait-completion! request completion dispatch)))))))

(define-prim (##thread-intr! thread async? thunk)

  (##declare (not interrupts-enabled))

  ;; Separate immutable service identity from the caller's wait state. The
  ;; target owns completion until normal return or its existing mutex-abandon
  ;; protocol; notification and queue removal do not constitute completion.
  (let* ((completion (##make-mutex #f))
         (request (macro-make-thread-request
                   thread thunk completion 'queued (##void)))
         (dispatch
          (##thread-lock-remove-btq-toq!
           thread
           ##thread-intr-attach-propagate-locked!
           request)))
    (if async?
        ;; Async delivery may execute on an idle processor where
        ;; (macro-current-thread) is #f (e.g. ##gc-interrupt!,
        ;; ##user-interrupt!, ##thread-report-scheduler-error!).
        ;; Never enter ##mutex-acquire-with-acquired-lock! or ##mutex-wait!
        ;; without a live current thread.
        (begin
          (if (##fixnum? dispatch)
              (##raise-high-level-interrupt dispatch request))
          (##void))
        (if (##eq? dispatch 'terminated)
            (##thread-abandoned-mutex-action!)
            (begin
              (if (##fixnum? dispatch)
                  (##raise-high-level-interrupt dispatch request))
              (macro-thread-intr-wait-completion! request completion dispatch))))))

(define-prim (##thread-intr-service! request)
  (##declare (not interrupts-enabled))
  (let ((completion (macro-thread-request-completion request)))
    ;; Claim under the same lock that publishes the terminal result. Neither
    ;; the waiter's saved continuation nor a processor notification owns it.
    (macro-lock-mutex! completion)
    (let* ((queued? (##eq? (macro-thread-request-state-acq request) 'queued))
           (owner? (##eq? (macro-btq-owner completion)
                          (macro-thread-request-target request)))
           (claim? (and queued? owner?)))
      (if queued?
          (macro-thread-request-state-rel-set!
           request
           (if owner? 'running 'abandoned)))
      (macro-unlock-mutex! completion)
      (if claim?
          (let ((result ((macro-thread-request-thunk request))))
            ;; A user multi-shot continuation can reenter this suffix after
            ;; completion. Preserve its control flow but never unlock another
            ;; owner's mutex or publish the same request's result twice.
            (##check-heap-limit)
            (macro-lock-mutex! completion)
            (let* ((running? (##eq? (macro-thread-request-state-acq request) 'running))
                   (owner? (##eq? (macro-btq-owner completion)
                                  (macro-thread-request-target request)))
                   (commit? (and running? owner?)))
              ;; Termination may have transferred the physical completion
              ;; mutex while a user continuation retained this activation.
              (if (and running? (##not owner?))
                  (macro-thread-request-state-rel-set! request 'abandoned))
              (if commit?
                  (begin
                    (macro-thread-request-result-set! request result)
                    (macro-thread-request-state-rel-set! request 'returned)))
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


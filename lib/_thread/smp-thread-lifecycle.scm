;;;----------------------------------------------------------------------------

;;; Utilities for locking multiple threads.

;;; The procedures ##lock-2-threads! and ##lock-3-threads! acquire
;;; the low-level locks of 2 or 3 threads (with possible duplicates)
;;; in an ordered way to avoid cross locking. The procedures
;;; ##unlock-2-threads! and ##unlock-3-threads! release the low-level
;;; locks of 2 or 3 threads.

(define-prim (##lock-2-threads! thread1 thread2)

  (##declare (not interrupts-enabled))

  ;; This procedure acquires the low-level locks of thread1 and
  ;; thread2, that must be threads.  It is permitted for the
  ;; parameters to refer to the same thread. The implementation orders
  ;; the lock acquisitions to prevent cross locking.

  (define (ordered-locking t1 t2)
    (macro-lock-thread! t1)
    (if (##not (##eq? t1 t2)) (macro-lock-thread! t2)))

  (if (##object-before? thread1 thread2)
      (ordered-locking thread1 thread2)
      (ordered-locking thread2 thread1)))

(define-prim (##unlock-2-threads! thread1 thread2)

  (##declare (not interrupts-enabled))

  ;; This procedure releases the low-level locks of thread1 and
  ;; thread2, that must be threads.  It is permitted for the
  ;; parameters to refer to the same thread.

  (macro-unlock-thread! thread1)
  (if (##not (##eq? thread1 thread2)) (macro-unlock-thread! thread2)))

(define-prim (##lock-3-threads! thread1 thread2 thread3)

  (##declare (not interrupts-enabled))

  ;; This procedure acquires the low-level locks of thread1, thread2
  ;; and thread3, that can be threads or #f.  It is permitted for any
  ;; pair of parameters to refer to the same thread. The
  ;; implementation orders the lock acquisitions to prevent cross
  ;; locking, and also checks for a thread appearing more than once.

  (define (ordered-locking t1 t2 t3)
    (if t1 (macro-lock-thread! t1))
    (if (and t2 (##not (##eq? t1 t2))) (macro-lock-thread! t2))
    (if (and t3 (##not (##eq? t2 t3))) (macro-lock-thread! t3)))

  (if (##object-before? thread1 thread2)
      (if (##object-before? thread2 thread3)
          (ordered-locking thread1 thread2 thread3)
          (if (##object-before? thread1 thread3)
              (ordered-locking thread1 thread3 thread2)
              (ordered-locking thread3 thread1 thread2)))
      (if (##object-before? thread1 thread3)
          (ordered-locking thread2 thread1 thread3)
          (if (##object-before? thread2 thread3)
              (ordered-locking thread2 thread3 thread1)
              (ordered-locking thread3 thread2 thread1)))))

(define-prim (##unlock-3-threads! thread1 thread2 thread3)

  (##declare (not interrupts-enabled))

  ;; This procedure releases the low-level locks of thread1, thread2
  ;; and thread3, that can be threads or #f.  It is permitted for any
  ;; pair of parameters to refer to the same thread. The
  ;; implementation checks for a thread appearing more than once.

  (if thread1
      (macro-unlock-thread! thread1))

  (if (and thread2
           (##not (##eq? thread1 thread2)))
      (macro-unlock-thread! thread2))

  (if (and thread3
           (##not (##eq? thread1 thread3))
           (##not (##eq? thread2 thread3)))
      (macro-unlock-thread! thread3)))

;;;----------------------------------------------------------------------------

;; The procedure current-processor returns the processor executing the
;; current thread.

(define-prim (current-processor)

  (##declare (not interrupts-enabled))

  (macro-current-processor))

;;;----------------------------------------------------------------------------

;; The procedure processor? returns #t when the parameter is a processor
;; and #f otherwise.

(define-prim (processor? obj)

  (##declare (not interrupts-enabled))

  (macro-force-vars (obj)
    (macro-processor? obj)))

;;;----------------------------------------------------------------------------

;; The procedure processor? returns #t when the parameter is a processor
;; and #f otherwise.

(define-prim (processor-id processor)

  (##declare (not interrupts-enabled))

  (macro-force-vars (processor)
    (macro-check-processor processor 1 (processor-id processor)
      (macro-processor-id processor))))

;;;----------------------------------------------------------------------------

;; The procedure current-thread returns the thread currently executing
;; on the current processor.

(define-prim (current-thread)

  (##declare (not interrupts-enabled))

  (macro-current-thread))

;;;----------------------------------------------------------------------------

;; The procedure thread? returns #t when the parameter is a thread
;; and #f otherwise.

(define-prim (thread? obj)

  (##declare (not interrupts-enabled))

  (macro-force-vars (obj)
    (macro-thread? obj)))

;;;----------------------------------------------------------------------------

;; The procedure thread creates and returns a started thread
;; (i.e. there's an implicit call to the procedure thread-start!
;; after the thread is created and initialized).

(define-prim (thread thunk)
  (##declare (not interrupts-enabled))
  (macro-force-vars (thunk)
    (macro-check-procedure thunk 1 (thread thunk)
      (##thread thunk))))

(define-prim (##thread thunk)
  (##declare (not interrupts-enabled))
  (##thread-start! (##make-thread thunk)))

;;;----------------------------------------------------------------------------

;; The procedure make-thread creates and returns an initialized
;; thread.  This thread is not automatically made runnable (the
;; procedure thread-start! must be used for this).

(define-prim (make-thread
              thunk
              #!optional
              (n (macro-absent-obj))
              (tg (macro-absent-obj)))

  (##declare (not interrupts-enabled))

  (macro-force-vars (thunk n tg)
    (let* ((name
            (if (##eq? n (macro-absent-obj))
                (##void)
                n))
           (tgroup
            (if (##eq? tg (macro-absent-obj))
                (macro-thread-tgroup (macro-current-thread))
                tg)))
      (macro-check-procedure thunk 1 (make-thread thunk n tg)
        (macro-check-tgroup tgroup 3 (make-thread thunk n tg)
          (##make-thread thunk name tgroup))))))

(define-prim (##make-thread
              thunk
              #!optional
              (name (##void))
              (tgroup (macro-thread-tgroup (macro-current-thread))))
  (##declare (not interrupts-enabled))
  (macro-make-thread thunk name tgroup))

;; The procedure make-root-thread creates and returns an initialized
;; thread, like the procedure make-thread. However, the created thread
;; does not inherit the dynamic environment from the current thread
;; and the base priority, the priority boost and the quantum are set
;; to specific values rather than being inherited from the parent
;; thread. Similarly, the dynamic environment of the thread is not
;; inherited. It has the global bindings of the parameter objects,
;; except current-input-port and current-output-port (which are
;; specified by the parameters) and current-directory (which is bound
;; to the initial current working directory of the current process).

(define-prim (make-root-thread
              thunk
              #!optional
              (n (macro-absent-obj))
              (tg (macro-absent-obj))
              (ip (macro-absent-obj))
              (op (macro-absent-obj)))

  (##declare (not interrupts-enabled))

  (macro-force-vars (thunk n tg ip op)
    (let* ((name
            (if (##eq? n (macro-absent-obj))
                (##void)
                n))
           (tgroup
            (if (##eq? tg (macro-absent-obj))
                (macro-thread-tgroup (macro-current-thread))
                tg))
           (input-port
            (if (##eq? ip (macro-absent-obj))
                ##stdin-port
                ip))
           (output-port
            (if (##eq? op (macro-absent-obj))
                ##stdout-port
                op)))
      (macro-check-procedure thunk 1 (make-root-thread thunk n tg ip op)
        (macro-check-tgroup tgroup 3 (make-root-thread thunk n tg ip op)
          (macro-check-input-port input-port 4 (make-root-thread thunk n tg ip op)
            (macro-check-output-port output-port 5 (make-root-thread thunk n tg ip op)
              (##make-root-thread thunk name tgroup input-port output-port))))))))

(define-prim (##make-root-thread
              thunk
              #!optional
              (name (##void))
              (tgroup (macro-thread-tgroup ##primordial-thread))
              (input-port ##stdin-port)
              (output-port ##stdout-port))

  (##declare (not interrupts-enabled))

  (let* ((interrupt-mask
          0)
         (debugging-settings
          0)
         (local-binding
          (##cons ##current-directory
                  (macro-parameter-descr-value
                   (macro-parameter-descr ##current-directory)))))

    ;; these macros are defined to prevent the normal thread
    ;; inheritance mechanism when a root thread is created

    (##define-macro (macro-current-thread)
      `#f)

    (##define-macro (macro-thread-denv thread)
      `#f)

    (##define-macro (macro-denv-local denv)
      `(macro-make-env local-binding '() '()))

    (##define-macro (macro-denv-dynwind denv)
      `##initial-dynwind)

    (##define-macro (macro-denv-interrupt-mask denv)
      `interrupt-mask)

    (##define-macro (macro-denv-debugging-settings denv)
      `debugging-settings)

    (##define-macro (macro-denv-input-port denv)
      `(##cons ##current-input-port input-port))

    (##define-macro (macro-denv-output-port denv)
      `(##cons ##current-output-port output-port))

    (##define-macro (macro-thread-denv-cache1 thread)
      `local-binding)

    (##define-macro (macro-thread-denv-cache2 thread)
      `local-binding)

    (##define-macro (macro-thread-denv-cache3 thread)
      `local-binding)

    (##define-macro (macro-thread-floats thread)
      `#f)

    (##define-macro (macro-base-priority floats)
      `(macro-thread-root-base-priority))

    (##define-macro (macro-quantum floats)
      `(macro-thread-root-quantum))

    (##define-macro (macro-priority-boost floats)
      `(macro-thread-root-priority-boost))

    ;; create root thread

    (macro-make-thread thunk name tgroup)))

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

(define-prim (##other-interrupt!)

  (##declare (not interrupts-enabled))

  ;; This procedure is called by a processor to handle the processor's
  ;; high-level interrupts (generated from Scheme code).

  (let loop ()
    (let ((interrupt (##get-next-high-level-interrupt)))
      (if (##null? interrupt)
          #f
          (begin
            (##thread-intr-dispatch! interrupt)
            (loop))))))

;;TODO:deprecated
(define-prim (##thread-call thread thunk)

  (##declare (not interrupts-enabled))

  (##thread-interrupt! thread thunk))

;;TODO: move to _repl.scm
(define-prim (##thread-continuation-capture thread)

  (##declare (not interrupts-enabled))

  (##thread-interrupt!
   thread
   (lambda ()
     (##continuation-capture (lambda (k) k)))))

;;;----------------------------------------------------------------------------

;; The procedure thread-start! makes a thread runnable.  The thread
;; must be initialized and not started yet.

(define-prim (thread-start! thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-start! thread)
      (##thread-start! thread))))

;;TODO: find better interface
(define-prim (##thread-pin! thread processor)
  (macro-thread-pinned-set! thread processor)
  (##void))

;;TODO: enable this interface
#;
(define-prim (thread-start! thread #!optional (processor (macro-absent-obj)))

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread processor)
    (macro-check-thread thread 1 (thread-start! thread processor)
      (if (##eq? processor (macro-absent-obj))
          (##thread-start! thread processor)
          (macro-check-processor processor 2 (thread-start! thread processor)
            (##thread-start! thread processor))))))

(define-prim (##thread-start! thread)

  (##declare (not interrupts-enabled))

  ;; acquire low-level lock of thread
  (macro-lock-thread! thread)

  (macro-check-initialized-thread thread (thread-start! thread)
    (macro-check-not-started-thread
      thread
      (thread-start! thread)
      (begin

        ;; set the exception? field to something other than
        ;; 'not-started to indicate thread is started
        (macro-thread-exception?-set! thread #f)

        (macro-add-thread-to-run-queue-of-some-processor! thread)
        #;(macro-add-thread-to-run-queue-of-current-processor-preferably! thread)

        ;;TODO: rethink use of reschedule-if-needed!
        ;;(macro-thread-reschedule-if-needed!)

        ;; release low-level lock of thread
        (macro-unlock-thread! thread)

        thread))))

;;;----------------------------------------------------------------------------

;; The procedure thread-terminate! causes an abnormal termination of
;; the thread parameter, which must be an initialized thread.

(define-prim (thread-terminate! thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-terminate! thread)
      (begin
        (macro-lock-thread! thread)
        (macro-check-initialized-thread thread (thread-terminate! thread)
          (begin
            (macro-unlock-thread! thread)
            (##thread-terminate! thread)))))));;TODO: merge unlock and lock

(define-prim (##thread-terminate! thread)

  (##declare (not interrupts-enabled))

  (##thread-end!
   thread
   'terminated-thread-exception
   #f))

(define-prim (##thread-end-with-uncaught-exception! exc)

  (##declare (not interrupts-enabled))

  (##thread-end-current-thread!
   'uncaught-exception
   exc))

(define-prim (##thread-end! thread exception? result)

  (##declare (not interrupts-enabled))

  (if (##eq? thread (macro-current-thread))

      (##thread-end-current-thread! exception? result)

      (begin

        ;; acquire low-level lock of thread
        (macro-lock-thread! thread)

        (if (##not (macro-started-thread? thread))

            (begin

              ;; The thread is not yet started, so just undo what
              ;; macro-thread-init! did.

              (##thread-end-locked! thread exception? result))

            (begin

              ;; release low-level lock of thread
              (macro-unlock-thread! thread)

              (##with-exception-catcher
               (lambda (exc)

                 ;; It is possible that exc is an
                 ;; inactive-thread-exception or an
                 ;; abandoned-mutex-exception, which happen when the
                 ;; thread is terminated or in the process of
                 ;; terminating.  Just ignore the exception.

                 #f)
               (lambda ()
                 (##thread-interrupt!
                  thread
                  (lambda ()
                    (##thread-end-current-thread! exception? result)))))

              (##void))))))

(define-prim (##thread-end-current-thread! exception? result)

  (##declare (not interrupts-enabled))

  ;; acquire low-level lock of thread
  (macro-lock-current-thread!)

  (##thread-end-locked! (macro-current-thread) exception? result)

  (let ((p (macro-current-processor)))
    (macro-lock-processor! p)
    (macro-processor-current-thread-set! p #f)
    (macro-unlock-processor! p))
  (##thread-schedule!))

(define-prim (##thread-end-locked! thread exception? result)

  (##declare (not interrupts-enabled))

  ;; Assumes that exclusive access to the thread has been acquired.

  (let ((end-condvar (macro-thread-end-condvar thread))) ;; check state

    (cond ((##not end-condvar)

           ;; Thread is already terminated.

           ;; this case is impossible, but keep test for now

           ;; release low-level lock of thread
           (macro-unlock-thread! thread)

           (##void))

          ((##eq? thread (macro-primordial-thread))

           ;; Termination of the primordial thread causes the program
           ;; to terminate.

           ;; release low-level lock of thread
           (macro-unlock-thread! thread)

           (if (##eq? exception? 'uncaught-exception)
               (##exit-with-exception result)
               (##exit)))

          (else

           ;; Change state of thread.

           (macro-thread-end-condvar-set! thread #f)
           (macro-thread-exception?-set! thread exception?)
           (macro-thread-result-set! thread result)
           (macro-thread-cont-set! thread #t)
           (macro-thread-denv-set! thread #f)
           (macro-thread-denv-cache1-set! thread #f)
           (macro-thread-denv-cache2-set! thread #f)
           (macro-thread-denv-cache3-set! thread #f)

           ;; Because the thread is currently executing, it can't be in
           ;; a blocked thread queue or a timeout queue.

           ;; Remove thread from its thread group.

           (let ((tgroup (macro-thread-tgroup thread)))
             (macro-lock-tgroup! tgroup)
             (macro-tgroup-threads-deq-remove! thread)
             (macro-tgroup-threads-deq-init! thread)
             (macro-unlock-tgroup! tgroup))

           ;; The thread must abandon all the blocked thread queues
           ;; (i.e. mutexes, condvars, etc) it owns. end-condvar is
           ;; already #f so no new btq can be linked to this thread;
           ;; release thread's lock before locking each btq to uphold
           ;; the global btq -> ordered-threads lock hierarchy.

           (let loop ()
             (let ((next-btq (macro-btq-deq-next thread)))
               (if (##not (##eq? next-btq thread))
                   (begin
                     (macro-unlock-thread! thread)
                     (##btq-abandon-owned! next-btq thread)
                     (macro-lock-thread! thread)
                     (loop)))))

           ;; release low-level lock of thread
           (macro-unlock-thread! thread)

           (##condvar-signal-no-reschedule! end-condvar #t)

           (##void)))))

(define-prim (##btq-abandon-owned! btq owner-thread)

  (##declare (not interrupts-enabled))

  (macro-lock-btq! btq)
  (if (##not (##eq? (macro-btq-owner btq) owner-thread))
      (macro-unlock-btq! btq)
      (macro-if-btq-next
       btq
       next-thread

       (if (macro-mutex? btq)
           (let ((new-owner (macro-thread-result next-thread)))
             ;; Acquire all involved threads in canonical ##object-before?
             ;; order. Handles new-owner == owner-thread (preventing
             ;; self-deadlock) and cross-thread AB/BA races.
             (##lock-3-threads! next-thread new-owner owner-thread)
             (if (##eq? (macro-btq-owner btq) owner-thread)
                 (begin
                   (macro-btq-deq-remove! btq)
                   (##thread-btq-remove! next-thread)
                   (if new-owner
                       (if (macro-thread-end-condvar new-owner)
                           (macro-btq-link! btq new-owner)
                           (macro-btq-unlink! btq (macro-mutex-state-abandoned)))
                       (macro-btq-unlink! btq (macro-mutex-state-not-owned)))
                   (macro-thread-result-set! next-thread #f)
                   (macro-thread-resume-thunk-set!
                    next-thread
                    ##thread-abandoned-mutex-action!)
                   (macro-thread-toq-remove-if-in-toq! next-thread)
                   (macro-add-thread-to-run-queue-of-current-processor-preferably! next-thread)))
             (##unlock-3-threads! next-thread new-owner owner-thread)
             (macro-unlock-btq! btq))
           (begin
             (macro-lock-thread! owner-thread)
             (if (##eq? (macro-btq-owner btq) owner-thread)
                 (begin
                   (macro-btq-deq-remove! btq)
                   (macro-btq-unlink! btq (macro-mutex-state-abandoned))))
             (macro-unlock-thread! owner-thread)
             (macro-unlock-btq! btq)))

       (begin
         (macro-lock-thread! owner-thread)
         (if (##eq? (macro-btq-owner btq) owner-thread)
             (begin
               (macro-btq-deq-remove! btq)
               (macro-btq-unlink! btq (macro-mutex-state-abandoned))))
         (macro-unlock-thread! owner-thread)
         (macro-unlock-btq! btq)))))

(define-prim (##btq-abandon! btq)

  (##declare (not interrupts-enabled))

  (macro-lock-btq! btq)
  (let ((owner (macro-btq-owner btq)))
    (macro-unlock-btq! btq)
    (if (macro-thread? owner)
        (##btq-abandon-owned! btq owner))))


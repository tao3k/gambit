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
              (if (and (##not (macro-tgroup-shards-acquire tgroup))
                       (##fx> (##current-vm-processor-count) 1))
                  (##tgroup-ensure-shards! tgroup))
              ;; Pre-allocate thread state BEFORE acquiring thread->lock so no
              ;; ___CHECK_HEAP / STW GC safepoint can execute under spinlock.
              (let* ((p (macro-current-thread))
                     (floats (macro-make-thread-floats p))
                     (end-condvar (macro-make-thread-end-condvar p))
                     (resume-thunk (lambda () (##thread-execute-and-end! thunk)))
                     (cont (macro-make-thread-cont p))
                     (denv (macro-make-thread-denv p))
                     (c1 (macro-make-thread-denv-cache1 p))
                     (c2 (macro-make-thread-denv-cache2 p))
                     (c3 (macro-make-thread-denv-cache3 p))
                     (shards (macro-tgroup-shards-acquire tgroup))
                     (shard
                      (if shards
                          (##vector-ref
                           shards
                           (##fxmodulo (##current-processor-id)
                                       (##vector-length shards)))
                          tgroup)))
                (macro-lock-thread! thread)
                (macro-check-not-initialized-thread
                  thread
                  (thread-init! thread thunk n tg)
                  (begin
                    (macro-thread-tgroup-set! thread tgroup)
                    (macro-thread-floats-set! thread floats)
                    (macro-thread-name-set! thread name)
                    (macro-thread-end-condvar-set! thread end-condvar)
                    (macro-thread-resume-thunk-set! thread resume-thunk)
                    (macro-thread-cont-set! thread cont)
                    (macro-thread-denv-set! thread denv)
                    (macro-thread-denv-cache1-set! thread c1)
                    (macro-thread-denv-cache2-set! thread c2)
                    (macro-thread-denv-cache3-set! thread c3)
                    (macro-btq-deq-init! thread)
                    (macro-thread-tgroup-shard-set! thread shard)
                    (macro-lock-tgroup! shard)
                    (macro-tgroup-threads-deq-insert-at-tail! shard thread)
                    (macro-unlock-tgroup! shard)
                    (macro-thread-last-processor-set! thread (macro-current-processor))
                    (macro-unlock-thread! thread)
                    thread))))))))))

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

(define-prim (##thread-control-state thread)
  (##declare (not interrupts-enabled))
  (macro-thread-control-state thread))

(define-prim (##thread-control-state-set! thread obj)
  (##declare (not interrupts-enabled))
  (macro-thread-control-state-set! thread obj)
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

  ;; Construct a "result mutex" to manage the transfer of the
  ;; interrupt request to the interrupted thread and, when async? is
  ;; #f, to transfer the result back to the requesting thread.  The
  ;; mutex's name is the thunk to call and the specific field is the
  ;; target thread and the thunk's result. Note that if the target
  ;; thread is terminated or it terminates while the interrupt is
  ;; being sent, an abandoned mutex exception will be raised.

  (let* ((result-mutex (##make-mutex thunk))
         (interrupt (##vector '() result-mutex)))
    (macro-mutex-specific-set! result-mutex thread)
    (if async?
        ;; Async interrupts may be raised from an idle processor where
        ;; (macro-current-thread) is #f; never enter ##mutex-lock-out-of-line!.
        (begin
          (##check-heap-limit)
          (macro-lock-mutex! result-mutex)
          (macro-lock-thread! thread)
          (if (macro-terminated-thread-given-initialized? thread)
              (begin
                (macro-unlock-thread! thread)
                (macro-unlock-mutex! result-mutex)
                (##void))
              (begin
                (macro-btq-link! result-mutex thread)
                (macro-unlock-thread! thread)
                (macro-unlock-mutex! result-mutex)
                (##thread-intr-propagate! interrupt)
                (##void))))
        (begin
          (macro-mutex-lock! result-mutex #f thread)
          (##thread-intr-propagate! interrupt)
          ;; Lock anonymously so an abandoned-mutex-exception on target
          ;; termination cannot leave result-mutex owned by the caller.
          (macro-mutex-lock-anonymously! result-mutex #f)
          (macro-mutex-unlock! result-mutex)
          (macro-mutex-specific result-mutex)))))

(define-prim (##thread-intr-propagate! interrupt)

  (##declare (not interrupts-enabled))

  (##thread-lock-remove-btq-toq!

   (macro-mutex-specific (##vector-ref interrupt 1)) ;; target thread of interrupt

   (lambda (interrupt)

     (let ((thread (macro-mutex-specific (##vector-ref interrupt 1))))
       (if (##not (macro-terminated-thread-given-initialized? thread))

           (let ((last-processor (macro-thread-last-processor thread)))
             (macro-lock-processor! last-processor)
             (let ((last-processor-current-thread
                    (macro-processor-current-thread last-processor))
                   (last-processor-id (macro-processor-id last-processor)))
               (macro-unlock-processor! last-processor)

               (if (##eq? thread last-processor-current-thread)

                   (begin

                     ;; The thread is currently executing on last-processor,
                     ;; so propagate interrupt to that processor.

                     ;; release low-level lock of thread
                     (macro-unlock-thread! thread)

                     ;; propagate interrupt
                     (##raise-high-level-interrupt last-processor-id interrupt))

                   (begin

                     ;; The thread is not currently executing, so schedule
                     ;; its execution on the current processor.

                     ;; add interrupt to thread's interrupt queue
                     (macro-thread-interrupts-insert-at-tail! thread interrupt)

                     (macro-add-thread-to-run-queue-of-current-processor-preferably! thread)

                     ;; release low-level lock of thread
                     (macro-unlock-thread! thread)))))

           ;; thread terminated concurrently; release low-level lock
           (macro-unlock-thread! thread))))

   interrupt))

(define-prim (##other-interrupt!)

  (##declare (not interrupts-enabled))

  ;; This procedure is called by a processor to handle the processor's
  ;; high-level interrupts (generated from Scheme code).

  (let loop ()
    (let ((interrupt (##get-next-high-level-interrupt)))
      (if (##null? interrupt)
          #f
          (begin
            (let ((x (##vector-ref interrupt 1)))

              ;; There are two types of interrupts:
              ;;
              ;; - procedure: interrupt targets the processor
              ;;
              ;; - mutex: interrupt targets a specific thread

              (cond ((##procedure? x)
                     (x interrupt))

                    ((macro-mutex? x)
                     ;; mutex-specific is thread to interrupt and result
                     ;; mutex-name is thunk
                     (let ((target-thread (macro-mutex-specific x)))
                       (if (##eq? target-thread (macro-current-thread))
                           (if (##fx> (macro-thread-intr-defer target-thread) 0)
                               (begin
                                 (macro-lock-current-thread!)
                                 (macro-thread-interrupts-insert-at-tail!
                                  target-thread
                                  interrupt)
                                 (macro-unlock-current-thread!))
                               (let ((thunk (macro-mutex-name x)))
                                 (macro-mutex-specific-set! x (thunk))
                                 (macro-mutex-unlock! x)))
                           (##thread-intr-propagate! interrupt))))))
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


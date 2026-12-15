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


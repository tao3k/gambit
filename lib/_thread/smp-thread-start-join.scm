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

    (cond ((or (##not end-condvar)
               (##eq? (macro-thread-cont thread) #t))

           ;; Thread is already exiting or terminated.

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

           ;; Stage 1: mark thread as exiting (cont = #t) so no new mutex can
           ;; be linked to it, while keeping end-condvar non-#f so late joiners
           ;; wait until all owned mutexes have been abandoned.

           (macro-thread-exception?-set! thread exception?)
           (macro-thread-result-set! thread result)
           (macro-thread-cont-set! thread #t)
           (macro-thread-denv-set! thread #f)
           (macro-thread-denv-cache1-set! thread #f)
           (macro-thread-denv-cache2-set! thread #f)
           (macro-thread-denv-cache3-set! thread #f)

           ;; Because the thread is currently executing, it can't be in
           ;; a blocked thread queue or a timeout queue.

           ;; Remove thread from its recorded thread-group shard (home shard
           ;; where macro-thread-init! inserted it, regardless of migration).

           (let ((shard (or (macro-thread-tgroup-shard thread)
                            (macro-thread-tgroup thread))))
             (macro-lock-tgroup! shard)
             (macro-tgroup-threads-deq-remove! thread)
             (macro-tgroup-threads-deq-init! thread)
             (macro-unlock-tgroup! shard))

           ;; Stage 2: abandon all owned blocked thread queues (mutexes,
           ;; condvars, etc). Release thread's lock before locking each btq to
           ;; uphold the global btq -> ordered-threads lock hierarchy.

           (let loop ()
             (let ((next-btq (macro-btq-deq-next thread)))
               (if (##not (##eq? next-btq thread))
                   (begin
                     (macro-unlock-thread! thread)
                     (##btq-abandon-owned! next-btq thread)
                     (macro-lock-thread! thread)
                     (loop)))))

           ;; Stage 3: publish join completion now that every owned mutex has
           ;; been abandoned, then wake all joiners waiting on end-condvar.

           (macro-thread-end-condvar-set! thread #f)

           ;; release low-level lock of thread
           (macro-unlock-thread! thread)

           (##condvar-signal-no-reschedule! end-condvar #t)

           (if (and (macro-vm-gc-intr-pending?)
                    ##primordial-thread
                    (##not (##eq? thread ##primordial-thread)))
               (##thread-intr! ##primordial-thread #t ##gc-interrupt-drain-pending!))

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
             ;; order, avoiding self-deadlock and AB/BA inversion.
             (##lock-3-threads! next-thread new-owner owner-thread)
             (if (##eq? (macro-btq-owner btq) owner-thread)
                 (let ((was-defer?
                        (and (##eq? new-owner next-thread)
                             (##eq? (macro-thread-resume-thunk next-thread)
                                    ##thread-void-defer-action!))))
                   (macro-btq-deq-remove! btq)
                   (##thread-btq-remove! next-thread)
                   (if new-owner
                       (if (and (macro-thread-end-condvar new-owner)
                                (##not (##eq? (macro-thread-cont new-owner) #t)))
                           (begin
                             (macro-btq-link! btq new-owner)
                             (if was-defer?
                                 (macro-thread-intr-defer-set!
                                  next-thread
                                  (##fx+ (macro-thread-intr-defer next-thread) 1))))
                           (macro-btq-unlink! btq (macro-mutex-state-abandoned)))
                       (macro-btq-unlink! btq (macro-mutex-state-not-owned)))
                   (macro-thread-result-set!
                    next-thread
                    (if (and was-defer?
                             (##eq? (macro-btq-owner btq) next-thread))
                        btq
                        #f))
                   (macro-thread-resume-thunk-set!
                    next-thread
                    (if was-defer?
                        ##thread-abandoned-mutex-defer-action!
                        ##thread-abandoned-mutex-action!))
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

;;;----------------------------------------------------------------------------

;; The procedure thread-join! causes the current thread to wait until
;; the targeted thread terminates (normally or not) or until the
;; timeout is reached if a timeout parameter is supplied.

(define-prim (thread-join!
              thread
              #!optional
              (absrel-timeout (macro-absent-obj))
              (timeout-val (macro-absent-obj)))

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread absrel-timeout)
    (macro-check-thread
     thread
     1
     (thread-join! thread absrel-timeout timeout-val)
     (if (or (##eq? absrel-timeout (macro-absent-obj))
             (macro-absrel-time-or-false? absrel-timeout))
         (begin
           (macro-lock-thread! thread)
           (macro-check-initialized-thread
             thread
             (thread-join! thread absrel-timeout timeout-val)
             (begin
               (macro-unlock-thread! thread)
               (##thread-join! thread absrel-timeout timeout-val))));;TODO: merge unlock and lock
       (##fail-check-absrel-time-or-false
        2
        thread-join!
        thread
        absrel-timeout
        timeout-val)))))

(define-prim (##thread-join! thread absrel-timeout timeout-val)

  (##declare (not interrupts-enabled))

  (define (done thread absrel-timeout timeout-val joined-before-timeout?)
    (if joined-before-timeout?
        (case (macro-thread-exception? thread)
          ((uncaught-exception)
           (##raise-uncaught-exception
            (macro-thread-result thread)
            thread-join!
            thread
            absrel-timeout
            timeout-val))
          ((terminated-thread-exception)
           (##raise-terminated-thread-exception
            thread-join!
            thread
            absrel-timeout
            timeout-val))
          (else
           (macro-thread-result thread)))
        (if (##eq? timeout-val (macro-absent-obj))
            (##raise-join-timeout-exception
             thread-join!
             thread
             absrel-timeout
             timeout-val)
            timeout-val)))

  (let ((timeout
         (##absrel-timeout->timeout
          (if (##eq? absrel-timeout (macro-absent-obj))
              #f
              absrel-timeout))))

    (let try-again ()

      ;; acquire low-level lock of the thread
      (macro-lock-thread! thread)

      (let ((end-condvar (macro-thread-end-condvar thread)))

        ;; release low-level lock of the thread
        (macro-unlock-thread! thread)

        (if end-condvar

            (if (##not timeout) ;; timeout already reached?

                (done thread absrel-timeout timeout-val #f)

                (begin

                  ;; acquire low-level lock of end-condvar
                  (macro-lock-condvar! end-condvar)

                  ;; acquire low-level locks of threads
                  (##lock-2-threads! (macro-current-thread) thread)

                  ;; make sure thread is still not terminated
                  (if (macro-thread-end-condvar thread)

                      (let ((result
                             (macro-thread-save!
                              (lambda (current-thread thread timeout end-condvar)

                                ;; setup restart of join as default action
                                (macro-thread-resume-thunk-set!
                                 current-thread
                                 ##thread-void-action!)

                                ;;TODO: reenable
                                ;;(macro-thread-unboost-and-clear-quantum-used! current-thread)

                                ;; suspend current thread on end-condvar
                                (##thread-btq-insert! end-condvar current-thread)

                                ;; acquire low-level lock of processor
                                (macro-lock-current-processor!)

                                ;; thread is no longer the current thread
                                (macro-processor-current-thread-set!
                                 (macro-current-processor)
                                 #f)

                                (if (##not (##eq? timeout #t))
                                    (begin

                                      ;; save current thread's timeout
                                      (macro-thread-timeout-set!
                                       current-thread
                                       timeout)

                                      ;; add current thread to timeout queue
                                      (##toq-insert!
                                       (macro-current-processor)
                                       current-thread)))

                                ;; release low-level locks of threads
                                (##unlock-2-threads! current-thread thread)

                                ;; release low-level lock of end-condvar
                                (macro-unlock-condvar! end-condvar)

                                ;; schedule next runnable thread
                                (##thread-schedule-with-acquired-processor!))
                              thread
                              timeout
                              end-condvar)))

                        (if (##eq? result (##void))
                            (try-again)
                            (done thread absrel-timeout timeout-val result)))

                      (begin

                        ;; release low-level locks of threads
                        (##unlock-2-threads! (macro-current-thread) thread)

                        ;; release low-level lock of end-condvar
                        (macro-unlock-condvar! end-condvar)

                        (done thread absrel-timeout timeout-val #t)))))

            (done thread absrel-timeout timeout-val #t))))))


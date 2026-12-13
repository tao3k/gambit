(define-prim (##mutex-lock-anonymously-out-of-line! mutex absrel-timeout)
  (##declare (not interrupts-enabled))
  (##mutex-lock-unlocked-owner-out-of-line! mutex absrel-timeout #f))

(define-prim (##mutex-lock-out-of-line! mutex absrel-timeout new-owner)

  (##declare (not interrupts-enabled))

  ;; Assumes that the low-level lock of the mutex is acquired and, when
  ;; new-owner is not #f, the low-level lock of new-owner is acquired.

  (if new-owner
      (macro-unlock-thread! new-owner))

  (##mutex-lock-unlocked-owner-out-of-line! mutex absrel-timeout new-owner))

(define-prim (##mutex-lock-unlocked-owner-out-of-line! mutex absrel-timeout new-owner)

  (##declare (not interrupts-enabled))

  ;; Assumes that only the low-level lock of the mutex is acquired.

  (let ((timeout
         (if (##not absrel-timeout)

             #t ;; no timeout

             (begin

               ;; The timeout must be computed with a call to
               ;; ##absrel-timeout->timeout, but because this might be
               ;; interrupted, we must release all locks currently
               ;; held.

               ;; release low-level lock of mutex
               (macro-unlock-mutex! mutex)

               (let ((timeout (##absrel-timeout->timeout absrel-timeout)))

                 ;; acquire low-level lock of mutex
                 (macro-lock-mutex! mutex)

                 timeout)))))

    ;; Immediate outcomes use the same ownership transfer as registration.
    ;; A real wait captures its caller once, after releasing the mutex lock.
    (let ((owner (macro-btq-owner mutex)))
      (cond ((or (##eq? owner (macro-mutex-state-not-abandoned))
                 (##eq? owner (macro-mutex-state-abandoned)))
             (##mutex-acquire-with-acquired-lock! mutex new-owner))
            ((##not timeout)
             (macro-unlock-mutex! mutex)
             #f)
            (else
             (macro-unlock-mutex! mutex)
             (##mutex-wait! mutex timeout new-owner))))))

(define-prim (##mutex-acquire-with-acquired-lock! mutex new-owner)
  (##declare (not interrupts-enabled))
  (let ((current-thread (macro-current-thread)))
    (cond ((and current-thread new-owner)
           (##lock-2-threads! current-thread new-owner))
          (new-owner
           (macro-lock-thread! new-owner))
          (current-thread
           (macro-lock-thread! current-thread)))

    (let ((state
           (if new-owner

               ;; check if new owner thread is terminated
               (if (macro-thread-end-condvar new-owner)

                   (begin

                     ;; Thread is not terminated.

                     ;; thread becomes the mutex's owner
                     (macro-btq-link! mutex new-owner)

                     ;; release low-level lock of thread
                     (if (##not (##eq? new-owner
                                       current-thread))
                         (macro-unlock-thread! new-owner))

                     new-owner)

                   (begin

                     ;; Thread is terminated.

                     ;; release low-level lock of thread
                     (if (##not (##eq? new-owner
                                       current-thread))
                         (macro-unlock-thread! new-owner))

                     ;; change the mutex's state to
                     ;; abandoned
                     (macro-btq-owner-set!
                      mutex
                      (macro-mutex-state-abandoned))

                     (macro-mutex-state-abandoned)))

               (begin

                 ;; change the mutex's state to not-owned
                 (macro-btq-owner-set!
                  mutex
                  (macro-mutex-state-not-owned))

                 (macro-mutex-state-not-owned)))))

      ;; release low-level lock of current thread
      (if current-thread
          (macro-unlock-thread! current-thread))

      ;; release low-level lock of mutex
      (macro-unlock-mutex! mutex)

      ;; check if abandoned mutex exception needs
      ;; to be raised
      (if (##eq? state (macro-mutex-state-abandoned))
          (##thread-abandoned-mutex-action!)
          #t))))

(define-prim (##mutex-wait! mutex timeout new-owner)
  (##declare (not interrupts-enabled))
  (##continuation-capture
   (lambda (wait mutex timeout new-owner)
     ;; Internal frame root, like Thread.cont; user captures retain denv.
     (##continuation-denv-set! wait #f)
     (letrec ((resume
               (lambda (#!optional (current-thread #f))
                 (if current-thread
                     (##mutex-wait-register! current-thread mutex timeout
                                            new-owner resume)
                     (##thread-park! wait resume)))))
       (resume)))
   mutex timeout new-owner))

(define-prim (##mutex-wait-register! current-thread mutex timeout new-owner resume)
  (##declare (not interrupts-enabled))
  ;; Physical registration uses the current live Thread; the logical owner
  ;; argument remains captured independently, including after multi-shot reentry.
  (macro-lock-mutex! mutex)
  (let ((owner (macro-btq-owner mutex)))
    (cond ((or (##eq? owner (macro-mutex-state-not-abandoned))
               (##eq? owner (macro-mutex-state-abandoned)))
           (macro-thread-resume-thunk-set! current-thread ##thread-void-action!)
           (macro-thread-restore!
            current-thread
            (lambda (mutex new-owner)
              (##mutex-acquire-with-acquired-lock! mutex new-owner))
            mutex new-owner))
          ((##not timeout)
           (macro-thread-resume-thunk-set! current-thread ##thread-void-action!)
           (macro-unlock-mutex! mutex)
           (macro-thread-restore! current-thread ##thread-timeout-action!))
          (else
           (if new-owner
               (##lock-2-threads! current-thread new-owner)
               (macro-lock-thread! current-thread))
           (macro-thread-result-set! current-thread new-owner)
           (##thread-btq-insert! mutex current-thread)
           (macro-lock-current-processor!)
           (macro-processor-current-thread-set! (macro-current-processor) #f)
           (if (##not (##eq? timeout #t))
               (begin
                 (macro-thread-timeout-set! current-thread timeout)
                 (##toq-insert! (macro-current-processor) current-thread)))
           (macro-thread-resume-thunk-set! current-thread resume)
           (if (and new-owner (##not (##eq? new-owner current-thread)))
               (macro-unlock-thread! new-owner))
           (macro-unlock-thread! current-thread)
           (macro-unlock-mutex! mutex)
           (##thread-schedule-with-acquired-processor!)))))



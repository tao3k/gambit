;;;----------------------------------------------------------------------------

;;; Implementation of mutexes.

(define-prim (##make-mutex name)
  (##declare (not interrupts-enabled))
  (macro-make-mutex name))

(define-prim (##mutex-lock! mutex)
  (##declare (not interrupts-enabled))
  (macro-mutex-lock! mutex #f (macro-current-thread)))

(define-prim (##mutex-unlock! mutex)
  (##declare (not interrupts-enabled))
  (macro-mutex-unlock! mutex))

(define-prim (##mutex-unlock-defer! mutex)
  (##declare (not interrupts-enabled))
  (macro-mutex-unlock! mutex)
  (let ((ct (macro-current-thread)))
    (if ct
        (let ((d (##fx- (macro-thread-intr-defer ct) 1)))
          (macro-thread-intr-defer-set! ct d)
          (if (##fx= d 0)
              (##thread-drain-interrupts!)))))
  (##void))

(define-prim (##mutex-lock-defer! mutex)
  (##declare (not interrupts-enabled))
  (let ((ct (macro-current-thread)))
    (if ct
        (begin
          (##primitive-lock! mutex 1 9)
          (let ((owner (macro-btq-owner mutex)))
            (if (##eq? owner (macro-mutex-state-not-abandoned))
                (begin
                  (macro-btq-link! mutex ct)
                  (macro-thread-intr-defer-set!
                   ct
                   (##fx+ (macro-thread-intr-defer ct) 1))
                  (##primitive-unlock! mutex 1 9)
                  #t)
                (begin
                  (##primitive-unlock! mutex 1 9)
                  (##mutex-lock-out-of-line-impl! mutex #f owner ct #t)))))
        (macro-mutex-lock-anonymously! mutex #f))))

(define-prim (##with-mutex mutex thunk)
  (##declare (not interrupts-enabled))
  (##mutex-lock-defer! mutex)
  (let ((ct (macro-current-thread)))
    (if ct
        (let* ((denv (macro-thread-denv ct))
               (dynwind (macro-denv-dynwind denv))
               (new-dynwind
                (macro-make-dynwind
                 (##fx+ (macro-dynwind-level dynwind) 1)
                 mutex
                 '##mutex-guard
                 dynwind))
               (results
                (##dynamic-env-bind
                 (macro-denv-set denv dynwind new-dynwind)
                 thunk)))
          (##mutex-unlock-defer! mutex)
          results)
        (let ((results (thunk)))
          (macro-mutex-unlock! mutex)
          results))))

(##threading-ready-set!)

(define-prim (##mutex-lock-out-of-line! mutex absrel-timeout owner new-owner)
  (##declare (not interrupts-enabled))
  (##mutex-lock-out-of-line-impl! mutex absrel-timeout owner new-owner #f))

(define-prim (##mutex-lock-out-of-line-impl! mutex absrel-timeout owner new-owner defer?)
  (##declare (not interrupts-enabled))
  (let ((timeout (##absrel-timeout->timeout absrel-timeout)))
    (if timeout
        (let loop ()
          (let ((result
                 (macro-thread-save!
                  (lambda (current-thread mutex timeout new-owner)
                    (##primitive-lock! mutex 1 9)
                    (let ((owner (macro-btq-owner mutex)))

                      ;; do a final check of the state of the
                      ;; mutex and suspend if can't lock the
                      ;; mutex (this double check is necessary
                      ;; because a thread-switch may occur during
                      ;; the capturing of the continuation by
                      ;; macro-thread-save!)

                      (if (or (##eq? owner (macro-mutex-state-not-abandoned))
                              (##eq? owner (macro-mutex-state-abandoned)))

                          (let ((state
                                 (if new-owner
                                     (if (macro-thread-end-condvar new-owner)
                                         (begin
                                           (macro-btq-link! mutex new-owner)
                                           (if (and defer?
                                                    (##eq? new-owner current-thread))
                                               (macro-thread-intr-defer-set!
                                                current-thread
                                                (##fx+ (macro-thread-intr-defer current-thread) 1)))
                                           new-owner)
                                         (begin
                                           (macro-btq-owner-set! mutex (macro-mutex-state-abandoned))
                                           (macro-mutex-state-abandoned)))
                                     (begin
                                       (macro-btq-owner-set! mutex (macro-mutex-state-not-owned))
                                       (macro-mutex-state-not-owned)))))
                            (##primitive-unlock! mutex 1 9)
                            (if (or (##eq? owner (macro-mutex-state-abandoned))
                                    (##eq? state (macro-mutex-state-abandoned)))
                                (begin
                                  (if (and defer? (##eq? state current-thread))
                                      (##mutex-unlock-defer! mutex))
                                  (##thread-abandoned-mutex-action!))
                                #t))

                          (begin
                            (macro-thread-resume-thunk-set!
                             current-thread
                             (if defer?
                                 ##thread-void-defer-action!
                                 ##thread-void-action!))
                            (##btq-remove! current-thread)
                            (macro-thread-boost-and-clear-quantum-used!
                             current-thread)
                            (macro-thread-result-set!
                             current-thread
                             new-owner)
                            (##thread-btq-insert! mutex current-thread)
                            (if (##not (##eq? timeout #t))
                                (begin
                                  (macro-thread-timeout-set!
                                   current-thread
                                   timeout)
                                  (##toq-insert!
                                   (macro-current-processor)
                                   current-thread)))
                            (macro-btq-owner-set! mutex owner)
                            (##primitive-unlock! mutex 1 9)
                            (##thread-schedule!)))))

                  mutex
                  timeout
                  new-owner)))
            (if (##eq? result (##void))
                (loop)
                result)))
        #f)))

(define-prim (##mutex-signal! mutex thread abandoned?)

  (##declare (not interrupts-enabled))

  (##mutex-signal-no-reschedule! mutex thread abandoned?)

  ;; check if the call to ##mutex-signal-no-reschedule! caused a
  ;; higher priority thread to become runnable

  (macro-thread-reschedule-if-needed!))

(define-prim (##mutex-signal-no-reschedule! mutex thread abandoned?)

  (##declare (not interrupts-enabled))

  (thread-trace 8 (##thread-btq-remove! thread))

  (##primitive-unlock! mutex 1 9)

  (let ((new-owner (macro-thread-result thread))
        (was-defer? (##eq? (macro-thread-resume-thunk thread)
                           ##thread-void-defer-action!))
        (effective-abandoned? abandoned?))
    (if new-owner
        (if (macro-thread-end-condvar new-owner)
            (begin
              (macro-btq-link! mutex new-owner)
              (if (and (##eq? new-owner thread) was-defer?)
                  (macro-thread-intr-defer-set!
                   thread
                   (##fx+ (macro-thread-intr-defer thread) 1)))
              (let ((new-leftmost (macro-btq-leftmost mutex)))
                (if (##not (##eq? new-leftmost mutex))
                    (macro-thread-inherit-priority! new-owner new-leftmost))))
            (begin
              (macro-btq-unlink! mutex (macro-mutex-state-abandoned))
              (set! effective-abandoned? #t)))
        (macro-btq-unlink! mutex (macro-mutex-state-not-owned)))

    (let ((handoff-defer-abandoned?
           (and effective-abandoned?
                was-defer?
                (##eq? new-owner thread)
                (##eq? (macro-btq-owner mutex) thread))))
      (macro-thread-result-set!
       thread
       (if handoff-defer-abandoned? mutex #f))

      (macro-thread-resume-thunk-set!
       thread
       (if effective-abandoned?
           (if handoff-defer-abandoned?
               ##thread-abandoned-mutex-defer-action!
               ##thread-abandoned-mutex-action!)
           ##thread-locked-mutex-action!))))

  (macro-thread-toq-remove-if-in-toq! thread)

  (##btq-insert! (macro-current-processor) thread))

(define-prim (##mutex-signal-and-condvar-wait! mutex condvar timeout)

  (##declare (not interrupts-enabled))

  (if timeout
    (let ((result
           (macro-thread-save!
            (lambda (current-thread mutex condvar timeout)
              (macro-thread-resume-thunk-set! current-thread ##thread-void-action!)

              (##btq-remove! current-thread)
              (macro-thread-boost-and-clear-quantum-used!
               current-thread)
              (##thread-btq-insert! condvar current-thread)
              (if (##not (##eq? timeout #t))
                (begin
                  (macro-thread-timeout-set!
                   current-thread
                   timeout)
                  (##toq-insert!
                   (macro-current-processor)
                   current-thread)))
              (macro-mutex-unlock-no-reschedule! mutex)
              (##thread-schedule!))
            mutex
            condvar
            timeout)))
      (if (##eq? result (##void))
        #t ;; abort wait when interrupted
        result))
    (begin
      (macro-mutex-unlock-no-reschedule! mutex)
      (macro-thread-reschedule-if-needed!)
      #f)))

(define-prim (##wait-for-io! condvar timeout)
  (##declare (not interrupts-enabled))
  (if timeout
    (let ((result
           (macro-thread-save!
            (lambda (current-thread condvar timeout)
              (macro-thread-resume-thunk-set! current-thread ##thread-void-action!)
              (##btq-remove! current-thread)
              (macro-thread-boost-and-clear-quantum-used!
               current-thread)
              (##thread-btq-insert! condvar current-thread)
              (if (##not (##eq? timeout #t))
                (begin
                  (macro-thread-timeout-set!
                   current-thread
                   timeout)
                  (##toq-insert!
                   (macro-current-processor)
                   current-thread)))
              (if (##not (macro-condvar-in-epoll? condvar))
                (begin
                  (macro-btq-deq-remove! condvar)
                  (macro-btq-deq-insert-at-tail!
                   (macro-current-processor)
                   condvar)))
              (##thread-schedule!))
            condvar
            timeout)))
      (##thread-check-interrupts!) ;; catch any user interrupts
      (if (##eq? result (##void))
          #t
          result))
    (begin
      (macro-thread-reschedule-if-needed!)
      #f)))

(define-prim (##device-condvar-broadcast-no-reschedule! condvar)
  (##declare (not interrupts-enabled))
  (macro-btq-deq-remove! condvar)
  (macro-btq-deq-init! condvar)
  (if (macro-condvar-in-epoll? condvar)
    (##epoll-condvar-remove! condvar))
  (##condvar-signal-no-reschedule! condvar #t))

;;;----------------------------------------------------------------------------

;;; Implementation of condition variables.

(define-prim (##make-condvar name)
  (##declare (not interrupts-enabled))
  (macro-make-condvar name))

(define-prim (##condvar-signal! condvar broadcast?)
  (##declare (not interrupts-enabled))
  (##condvar-signal-no-reschedule! condvar broadcast?)
  (macro-thread-reschedule-if-needed!))

(define-prim (##condvar-signal-no-reschedule! condvar broadcast?)
  (##declare (not interrupts-enabled))
  (let loop ()
    (let ((leftmost (macro-btq-leftmost condvar)))
      (if (##not (##eq? leftmost condvar))
        (begin
          (macro-thread-resume-thunk-set!
           leftmost
           ##thread-signaled-condvar-action!)
          (thread-trace 9 (##thread-btq-remove! leftmost))
          (macro-thread-toq-remove-if-in-toq! leftmost)
          (##btq-insert! (macro-current-processor) leftmost)
          (if broadcast?
            (loop)
            (##void)))
        (##void)))))

;;;----------------------------------------------------------------------------

;;; Implementation of thread groups.

(define-prim (##make-tgroup name parent)
  (##declare (not interrupts-enabled))
  (macro-make-tgroup name parent))

(define-prim (##tgroup-suspend! tgroup)
  (##declare (not interrupts-enabled))
  (macro-not-yet-implemented))

(define-prim (##tgroup-resume! tgroup)
  (##declare (not interrupts-enabled))
  (macro-not-yet-implemented))

(define-prim (##tgroup-terminate! tgroup)
  (##declare (not interrupts-enabled))
  (macro-not-yet-implemented))

(define-prim (##tgroup->tgroup-vector tgroup)
  (##declare (not interrupts-enabled))
  (let ((deq (macro-tgroup-tgroups tgroup)))
    (let loop1 ((probe deq) (n 0))
      (let ((next (macro-tgroup-tgroups-deq-next probe)))
        (if (##not (##eq? next deq))
            (loop1 next (##fx+ n 1))
            (let ((v (##make-vector n)))
              (let loop2 ((probe deq) (i 0))
                (let ((next (macro-tgroup-tgroups-deq-next probe)))
                  (if (##not (##eq? next deq))
                      (if (##fx= i n) ;; more elements this time around?
                          (loop1 next (##fx+ i 1))
                          (begin
                            (##vector-set! v i next)
                            (loop2 next (##fx+ i 1))))
                      (begin
                        (##vector-shrink! v i) ;; there may be fewer elements!
                        v))))))))))

(define-prim (##tgroup->tgroup-list tgroup)
  (##declare (not interrupts-enabled))
  (##vector->list (##tgroup->tgroup-vector tgroup)))

(define-prim (##tgroup->thread-vector tgroup)
  (##declare (not interrupts-enabled))
  (let ((deq tgroup))
    (let loop1 ((probe deq) (n 0))
      (let ((next (macro-tgroup-threads-deq-next probe)))
        (if (##not (##eq? next deq))
            (loop1 next (##fx+ n 1))
            (let ((v (##make-vector n)))
              (let loop2 ((probe deq) (i 0))
                (let ((next (macro-tgroup-threads-deq-next probe)))
                  (if (##not (##eq? next deq))
                      (if (##fx= i n) ;; more elements this time around?
                          (loop1 next (##fx+ i 1))
                          (begin
                            (##vector-set! v i next)
                            (loop2 next (##fx+ i 1))))
                      (begin
                        (##vector-shrink! v i) ;; there may be fewer elements!
                        v))))))))))

(define-prim (##tgroup->thread-list tgroup)
  (##declare (not interrupts-enabled))
  (##vector->list (##tgroup->thread-vector tgroup)))

;;;----------------------------------------------------------------------------

;;; User accessible primitives for time objects.

(##define-macro (macro-current-time-point)
  `(begin
     (macro-update-current-time!)
     (macro-current-time (macro-thread-floats (macro-current-processor)))))

(define-prim (##current-time-point)
  (macro-current-time-point))

(define-prim (##current-time)
  (macro-make-time (macro-current-time-point) #f #f #f))

(define-prim (current-time)
  (##current-time))

(define-prim (##time? obj)
  (macro-time? obj))

(define-prim (time? obj)
  (macro-time? obj))

(define-prim (##time->seconds t)
  (macro-time-point t))

(define-prim (time->seconds t)
  (macro-force-vars (t)
    (macro-check-time t 1 (time->seconds t)
      (macro-time-point t))))

(define-prim (##seconds->time s)
  (macro-make-time (macro-real->inexact s) #f #f #f))

(define-prim (seconds->time s)
  (macro-force-vars (s)
    (macro-check-real s 1 (seconds->time s)
      (##seconds->time s))))

(define-prim (timeout->time absrel-timeout)
  (macro-force-vars (absrel-timeout)
    (##timeout->time absrel-timeout)))

(define-prim (current-second)
  (macro-current-time-point))

(define-prim (current-jiffy)
  (macro-update-current-time!)
  (##inexact->exact (##flround (##fl* 1e6 (macro-current-time-point)))))

(define-prim (jiffies-per-second)
  1000000)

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

;; The procedure processor-id returns the integer id of the processor
;; (0, 1, ...).

(define-prim (processor-id processor)

  (##declare (not interrupts-enabled))

  (macro-force-vars (processor)
    (macro-check-processor processor 1 (processor-id processor)
      (macro-processor-id processor))))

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
              (cond ((##procedure? x)
                     (x interrupt))))
            (loop))))))


;;;----------------------------------------------------------------------------

;;; Implementation of condition variables.

(define-prim (make-condition-variable #!optional (n (macro-absent-obj)))

  (##declare (not interrupts-enabled))

  (macro-force-vars (n)
    (let ((name
           (if (##eq? n (macro-absent-obj))
             (##void)
             n)))
      (##make-condvar name))))

(define-prim (##make-condvar name)

  (##declare (not interrupts-enabled))

  (macro-make-condvar name))

(define-prim (condition-variable? obj)

  (##declare (not interrupts-enabled))

  (macro-force-vars (obj)
    (macro-condvar? obj)))

(define-prim (##condvar-signal! condvar broadcast?)
  (##declare (not interrupts-enabled))
  (##condvar-signal-no-reschedule! condvar broadcast?)
  (macro-thread-reschedule-if-needed!))

(define-prim (##condvar-signal-no-reschedule! condvar broadcast?)

  (##declare (not interrupts-enabled))
  ;;(##c-code "printf(\"##condvar-signal-no-reschedule!\\n\");") ;;TODO:remove

  ;; acquire low-level lock of condvar
  (macro-lock-condvar! condvar)

  (let loop ()
    (macro-if-btq-next
     condvar
     next-thread

     (begin
       ;;(##c-code "printf(\"waking up thread\\n\");") ;;TODO:remove

       ;; acquire low-level lock of thread
       (macro-lock-thread! next-thread)

       (macro-thread-resume-thunk-set!
        next-thread
        ##thread-signaled-condvar-action!)

       (##thread-btq-remove! next-thread)
       (if (macro-toq-parent next-thread)
           (##mutex-unlock-toq-remove! next-thread))

       (macro-add-thread-to-run-queue-of-some-processor! next-thread)

       ;; release low-level lock of thread
       (macro-unlock-thread! next-thread)

       (if broadcast?
           (loop)
           (begin

             ;; release low-level lock of condvar
             (macro-unlock-condvar! condvar)

             (##void))))

     (begin

       ;; release low-level lock of condvar
       (macro-unlock-condvar! condvar)

       (##void)))))

;;;----------------------------------------------------------------------------

;;; Implementation of thread groups.

(define-prim (make-thread-group
              #!optional
              (n (macro-absent-obj))
              (p (macro-absent-obj)))

  (##declare (not interrupts-enabled))

  (macro-force-vars (n p)
    (let ((name
           (if (##eq? n (macro-absent-obj))
             (##void)
             n)))
      (cond ((##eq? p (macro-absent-obj))
             (##make-tgroup
              name
              (macro-thread-tgroup (macro-current-thread))))
            (p
             (macro-check-tgroup p 2 (make-thread-group n p)
               (##make-tgroup name p)))
            (else
             (##make-tgroup name #f))))))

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
    (let retry ((cap 8))
      (let ((v (##make-vector cap)))
        (macro-lock-tgroup! tgroup)
        (let loop ((probe deq) (i 0))
          (let ((next (macro-tgroup-tgroups-deq-next probe)))
            (if (##not (##eq? next deq))
                (if (##fx= i cap)
                    (let count ((p next) (n (##fx+ i 1)))
                      (let ((nx (macro-tgroup-tgroups-deq-next p)))
                        (if (##not (##eq? nx deq))
                            (count nx (##fx+ n 1))
                            (begin
                              (macro-unlock-tgroup! tgroup)
                              (retry (##fx+ n 4))))))
                    (begin
                      (##vector-set! v i next)
                      (loop next (##fx+ i 1))))
                (begin
                  (macro-unlock-tgroup! tgroup)
                  (##vector-shrink! v i)
                  v))))))))

(define-prim (##tgroup->tgroup-list tgroup)
  (##declare (not interrupts-enabled))
  (##vector->list (##tgroup->tgroup-vector tgroup)))

(define-prim (##tgroup->thread-vector tgroup)
  (##declare (not interrupts-enabled))
  (let ((deq tgroup))
    (let retry ((cap 8))
      (let ((v (##make-vector cap)))
        (macro-lock-tgroup! tgroup)
        (let loop ((probe deq) (i 0))
          (let ((next (macro-tgroup-threads-deq-next probe)))
            (if (##not (##eq? next deq))
                (if (##fx= i cap)
                    (let count ((p next) (n (##fx+ i 1)))
                      (let ((nx (macro-tgroup-threads-deq-next p)))
                        (if (##not (##eq? nx deq))
                            (count nx (##fx+ n 1))
                            (begin
                              (macro-unlock-tgroup! tgroup)
                              (retry (##fx+ n 4))))))
                    (begin
                      (##vector-set! v i next)
                      (loop next (##fx+ i 1))))
                (begin
                  (macro-unlock-tgroup! tgroup)
                  (##vector-shrink! v i)
                  v))))))))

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
  (##declare (not interrupts-enabled))
  (macro-current-time-point))

(define-prim (##current-time-nanoseconds)
  (##declare (not interrupts-enabled))
  (##c-code
   "___RESULT = ___FIX(___CAST(___WORD, ___EXT(___time_get_monotonic_ns)() & ___CAST(___U64, ___MAX_FIX)));"))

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
  (##inexact->exact (##flround (##fl* 1e6 (macro-current-time-point)))))

(define-prim (jiffies-per-second)
  1000000)

;;;----------------------------------------------------------------------------

;;; User accessible primitives for threads.

;;TODO:deprecated
(define-prim (thread-suspend! thread)
  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-suspend! thread)
      (begin
        (macro-lock-thread! thread)
        (macro-check-initialized-thread thread (thread-suspend! thread)
          (begin
            (macro-unlock-thread! thread)
            (##thread-suspend! thread)))))))

;;TODO:deprecated
(define-prim (thread-resume! thread)
  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-resume! thread)
      (begin
        (macro-lock-thread! thread)
        (macro-check-initialized-thread thread (thread-resume! thread)
          (begin
            (macro-unlock-thread! thread)
            (##thread-resume! thread)))))))

;;;----------------------------------------------------------------------------

;;; User accessible primitives for condition variables

(define-prim (condition-variable-name condvar)
  (macro-force-vars (condvar)
    (macro-check-condvar condvar 1 (condition-variable-name condvar)
      (macro-condvar-name condvar))))

(define-prim (condition-variable-specific condvar)
  (macro-force-vars (condvar)
    (macro-check-condvar condvar 1 (condition-variable-specific condvar)
      (macro-condvar-specific condvar))))

(define-prim (condition-variable-specific-set! condvar obj)
  (macro-force-vars (condvar)
    (macro-check-condvar condvar 1 (condition-variable-specific-set! condvar obj)
      (begin
        (macro-condvar-specific-set! condvar obj)
        (##void)))))

(define-prim (condition-variable-signal! condvar)
  (macro-force-vars (condvar)
    (macro-check-condvar condvar 1 (condition-variable-signal! condvar)
      (##condvar-signal! condvar #f))))

(define-prim (condition-variable-broadcast! condvar)
  (macro-force-vars (condvar)
    (macro-check-condvar condvar 1 (condition-variable-broadcast! condvar)
      (##condvar-signal! condvar #t))))

;;; User accessible primitives for thread groups.

(define-prim (thread-group? obj)
  (macro-force-vars (obj)
    (macro-tgroup? obj)))

(define-prim (thread-group-name tgroup)
  (macro-force-vars (tgroup)
    (macro-check-tgroup tgroup 1 (thread-group-name tgroup)
      (macro-tgroup-name tgroup))))

(define-prim (thread-group-parent tgroup)
  (macro-force-vars (tgroup)
    (macro-check-tgroup tgroup 1 (thread-group-parent tgroup)
      (macro-tgroup-parent tgroup))))

(define-prim (thread-group-specific tgroup)
  (macro-force-vars (tgroup)
    (macro-check-tgroup tgroup 1 (thread-group-specific tgroup)
      (macro-tgroup-specific tgroup))))

(define-prim (thread-group-specific-set! tgroup obj)
  (macro-force-vars (tgroup)
    (macro-check-tgroup tgroup 1 (thread-group-specific-set! tgroup obj)
      (begin
        (macro-tgroup-specific-set! tgroup obj)
        (##void)))))

(define-prim (thread-group-suspend! tgroup)
  (macro-force-vars (tgroup)
    (macro-check-tgroup tgroup 1 (thread-group-suspend! tgroup)
      (##tgroup-suspend! tgroup))))

(define-prim (thread-group-resume! tgroup)
  (macro-force-vars (tgroup)
    (macro-check-tgroup tgroup 1 (thread-group-resume! tgroup)
      (##tgroup-resume! tgroup))))

(define-prim (thread-group-terminate! tgroup)
  (macro-force-vars (tgroup)
    (macro-check-tgroup tgroup 1 (thread-group-terminate! tgroup)
      (##tgroup-terminate! tgroup))))

(define-prim (thread-group->thread-group-vector tgroup)
  (macro-force-vars (tgroup)
    (macro-check-tgroup tgroup 1 (thread-group->thread-group-vector tgroup)
      (##tgroup->tgroup-vector tgroup))))

(define-prim (thread-group->thread-group-list tgroup)
  (macro-force-vars (tgroup)
    (macro-check-tgroup tgroup 1 (thread-group->thread-group-list tgroup)
      (##tgroup->tgroup-list tgroup))))

(define-prim (thread-group->thread-vector tgroup)
  (macro-force-vars (tgroup)
    (macro-check-tgroup tgroup 1 (thread-group->thread-vector tgroup)
      (##tgroup->thread-vector tgroup))))

(define-prim (thread-group->thread-list tgroup)
  (macro-force-vars (tgroup)
    (macro-check-tgroup tgroup 1 (thread-group->thread-list tgroup)
      (##tgroup->thread-list tgroup))))


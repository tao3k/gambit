(define-prim (##device-condvar-broadcast-no-reschedule! condvar)
  (##declare (not interrupts-enabled))

  ;; Assumes that exclusive access to the processor has NOT been acquired
  ;; (caller released it to uphold condvar -> thread -> processor lock order).
  ;; Hold condvar's lock across both btq-deq removal and waiter broadcast so
  ;; concurrent ##wait-for-io! on another processor cannot observe torn
  ;; btq-deq-next/prev links or miss a wakeup between detach and signal.

  (macro-lock-condvar! condvar)

  (macro-lock-current-processor!)
  (if (##not (##eq? (macro-btq-deq-prev condvar) condvar))
      (begin
        (macro-btq-deq-remove! condvar)
        (macro-btq-deq-init! condvar)))
  (macro-unlock-current-processor!)

  (##condvar-signal-locked-no-reschedule! condvar #t))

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

  ;; acquire low-level lock of condvar
  (macro-lock-condvar! condvar)

  (##condvar-signal-locked-no-reschedule! condvar broadcast?))

(define-prim (##condvar-signal-locked-no-reschedule! condvar broadcast?)

  (##declare (not interrupts-enabled))

  ;; Assumes low-level lock of condvar is already held; releases it on exit.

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
       (macro-thread-toq-remove-if-in-toq! next-thread)

       (macro-add-thread-to-run-queue-of-current-processor-preferably! next-thread)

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

(define-prim (##tgroup-ensure-shards! tgroup)
  (##declare (not interrupts-enabled))
  (let ((cur (macro-tgroup-shards-acquire tgroup)))
    (if cur
        cur
        (let ((np (##current-vm-processor-count)))
          (if (##fx<= np 1)
              #f
              (let* ((k (##fxmax np (##cpu-count)))
                     (v (##make-vector k)))
                (let init ((i 0))
                  (if (##fx< i k)
                      (begin
                        (##vector-set! v i (macro-make-tgroup-shard))
                        (init (##fx+ i 1)))))
                (##check-heap-limit)
                (macro-lock-tgroup! tgroup)
                (let ((existing (macro-tgroup-shards tgroup)))
                  (if existing
                      (begin
                        (macro-unlock-tgroup! tgroup)
                        existing)
                      (begin
                        (macro-tgroup-shards-release-set! tgroup v)
                        (macro-unlock-tgroup! tgroup)
                        v)))))))))

(define-prim (##tgroup-deq->thread-vector deq)
  (##declare (not interrupts-enabled))
  (let retry ((cap 8))
    (let ((v (##make-vector cap)))
      (##check-heap-limit)
      (macro-lock-tgroup! deq)
      (let loop ((probe deq) (i 0))
        (let ((next (macro-tgroup-threads-deq-next probe)))
          (if (##not (##eq? next deq))
              (if (##fx= i cap)
                  (let count ((p next) (n (##fx+ i 1)))
                    (let ((nx (macro-tgroup-threads-deq-next p)))
                      (if (##not (##eq? nx deq))
                          (count nx (##fx+ n 1))
                          (begin
                            (macro-unlock-tgroup! deq)
                            (retry (##fx+ n 4))))))
                  (begin
                    (##vector-set! v i next)
                    (loop next (##fx+ i 1))))
              (begin
                (macro-unlock-tgroup! deq)
                (##vector-shrink! v i)
                v)))))))

(define-prim (##tgroup->thread-vector tgroup)
  (##declare (not interrupts-enabled))
  (let ((shards (macro-tgroup-shards-acquire tgroup)))
    (if (##not shards)
        (##tgroup-deq->thread-vector tgroup)
        (let* ((k (##vector-length shards))
               (parts (##make-vector (##fx+ k 1)))
               (v0 (##tgroup-deq->thread-vector tgroup)))
          (##vector-set! parts 0 v0)
          (let gather ((s 0) (total (##vector-length v0)))
            (if (##fx< s k)
                (let ((vs (##tgroup-deq->thread-vector (##vector-ref shards s))))
                  (##vector-set! parts (##fx+ s 1) vs)
                  (gather (##fx+ s 1) (##fx+ total (##vector-length vs))))
                (let ((out (##make-vector total)))
                  (let copy-part ((p 0) (dst 0))
                    (if (##fx<= p k)
                        (let* ((vp (##vector-ref parts p))
                               (len (##vector-length vp)))
                          (let copy-elem ((j 0) (d dst))
                            (if (##fx< j len)
                                (begin
                                  (##vector-set! out d (##vector-ref vp j))
                                  (copy-elem (##fx+ j 1) (##fx+ d 1)))
                                (copy-part (##fx+ p 1) d))))
                        out)))))))))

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

;;; User accessible primitives for threads.

;;TODO:deprecated
(define-prim (thread-suspend! thread)
  (##declare (not interrupts-enabled))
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
  (##declare (not interrupts-enabled))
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

;;;----------------------------------------------------------------------------

;;; User accessible primitives for exception handling.

(define-prim (##with-exception-handler handler thunk)
  (macro-dynamic-bind exception-handler
   handler
   thunk))

(define-prim (with-exception-handler handler thunk)
  (macro-force-vars (handler thunk)
    (macro-check-procedure handler 1 (with-exception-handler handler thunk)
      (macro-check-procedure thunk 2 (with-exception-handler handler thunk)
        (macro-dynamic-bind exception-handler
         handler
         thunk)))))

(define-prim (##with-exception-catcher catcher thunk)
  (##continuation-capture
   (lambda (cont)
     (macro-dynamic-bind exception-handler
      (lambda (exc)
        (##continuation-graft cont catcher exc))
      thunk))))

(define-prim (with-exception-catcher catcher thunk)
  (macro-force-vars (catcher thunk)
    (macro-check-procedure catcher 1 (with-exception-catcher catcher thunk)
      (macro-check-procedure thunk 2 (with-exception-catcher catcher thunk)
        (##with-exception-catcher catcher thunk)))))

(define-prim (##raise obj);;;;;;;;;;;;;;;;;;
  (macro-raise obj))

(define-prim (raise obj)
  (macro-raise obj))

(define-prim (##abort obj);;;;;;;;;;;;;;;;;;;;;;;;;;
  (macro-abort obj))

(define-prim (abort obj)
  (macro-abort obj))

(define (##r7rs-with-exception-handler handler thunk)
  (let ((original-eh (macro-current-exception-handler)))
    (macro-dynamic-bind
     exception-handler
     (lambda (exc)
       (macro-dynamic-bind
        exception-handler
        original-eh
        (lambda ()
          (handler exc))))
     thunk)))

(define-prim (r7rs-with-exception-handler handler thunk)
  (macro-force-vars (handler thunk)
    (macro-check-procedure handler 1 (r7rs-with-exception-handler handler thunk)
      (macro-check-procedure thunk 2 (r7rs-with-exception-handler handler thunk)
        (##r7rs-with-exception-handler handler thunk)))))

(define (##r7rs-with-exception-catcher handler thunk)
  (##continuation-capture
   (lambda (cont)
     (macro-dynamic-bind
      exception-handler
      (lambda (exc)
        (##continuation-capture
         (lambda (reraise-cont)
           (##continuation-graft cont handler exc reraise-cont))))
      thunk))))

(define (##r7rs-reraise exc cont)
  (let ((original-eh (macro-current-exception-handler)))
    (##continuation-graft
     cont
     (lambda ()
       (macro-dynamic-bind
        exception-handler
        original-eh
        (lambda ()
          (##raise exc)))))))

(define (##r7rs-raise exc) ;; raise noncontinuable exception
  (##abort exc))

(define-prim (r7rs-raise exc)
  (##r7rs-raise exc))

(define (##r7rs-raise-continuable exc) ;; raise continuable exception
  (##raise exc))

(define-prim (r7rs-raise-continuable exc)
  (##r7rs-raise-continuable exc))


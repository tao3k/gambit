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


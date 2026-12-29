;;;============================================================================

;;; File: "impl-threads.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Official SRFI 226 Times, Thread-Locals, Threads, Mutexes, Condition
;;; Variables, and Interrupts built natively on Gambit's DRF-0 SMP runtime.

;;;----------------------------------------------------------------------------
;;; Time Objects (SRFI 226 §5.14)

(define (time? obj)
  (##time? obj))

(define (current-time)
  (##current-time))

(define (seconds+ tm x)
  (if (not (##time? tm))
      (error "seconds+: expected time" tm))
  (if (not (real? x))
      (error "seconds+: expected real number" x))
  (##seconds->time (+ (##time->seconds tm) x)))

;;;----------------------------------------------------------------------------
;;; Thread-Locals (SRFI 226 §5.16)

(define-type thread-local
  id: 8B1F3A70-9C24-4D6B-A5E1-226300000001
  opaque:
  constructor: %make-thread-local
  predicate: thread-local?
  (default      %tl-default)
  (inheritable? %tl-inheritable?))

(define (make-thread-local default #!optional (inheritable? #f))
  (%make-thread-local default (if inheritable? #t #f)))

(define (%make-tl-storage #!optional (parent-storage #f))
  (let ((tbl (##make-table test: ##eq? weak-keys: #t)))
    (if parent-storage
        (##table-for-each
         (lambda (tl val)
           (if (%tl-inheritable? tl)
               (##table-set! tbl tl val)))
         parent-storage))
    tbl))

(define (%current-tl-storage)
  (%thread-impl-storage (%srfi226-thread-impl (current-thread))))

(define (tlref tl)
  (if (not (thread-local? tl))
      (error "tlref: expected thread-local" tl))
  (let ((st (%current-tl-storage)))
    (let ((v (##table-ref st tl %ABSENT)))
      (if (eq? v %ABSENT)
          (%tl-default tl)
          v))))

(define (tlset! tl val)
  (if (not (thread-local? tl))
      (error "tlset!: expected thread-local" tl))
  (##table-set! (%current-tl-storage) tl val)
  (##void))

;;;----------------------------------------------------------------------------
;;; Threads (SRFI 226 §5.15 — Extensible `thread` record type)

(define-type %thread-impl
  id: 8B1F3A70-9C24-4D6B-A5E1-226300000002
  opaque:
  constructor: %make-thread-impl
  predicate: %thread-impl?
  (thunk          %thread-impl-thunk          %thread-impl-thunk-set!)
  (gambit-thread  %thread-impl-gthread        %thread-impl-gthread-set!)
  (name           %thread-impl-name)
  (state          %thread-impl-state          %thread-impl-state-set!)
  (end-result     %thread-impl-end-result     %thread-impl-end-result-set!)
  (end-exception  %thread-impl-end-exception  %thread-impl-end-exception-set!)
  (mutex          %thread-impl-mutex)
  (condvar        %thread-impl-condvar)
  (storage        %thread-impl-storage)
  (pending-intrs  %thread-impl-pending-intrs  %thread-impl-pending-intrs-set!))

;; Extensible SRFI 226 `thread` record type (allows subtypes per SRFI 226).
(define-type thread
  id: 8B1F3A70-9C24-4D6B-A5E1-226300000003
  extender: %define-type-of-srfi226-thread
  type-exhibitor: %type-srfi226-thread
  constructor: %construct-srfi226-thread
  predicate: %maybe-srfi226-thread?
  (impl %srfi226-thread-impl))

(define (thread? obj)
  (and (%maybe-srfi226-thread? obj)
       (%thread-impl? (%srfi226-thread-impl obj))))

;; Map native Gambit thread -> SRFI 226 thread wrapper (bi-weak eq-table).
;; Using BOTH `weak-keys: #t` and `weak-values: #t` eliminates the ephemeron
;; `val (sthr) -> impl -> key (gthr)` retention cycle while a live `gthr`
;; strongly anchors `sthr` through `%tc-state`'s `srfi-thread` slot (`O(1)`
;; lock-free `(current-thread)`). On thread termination, `%finalize-srfi-thread-exit!`
;; severs both edges immediately so even retained `sthr` handles release the
;; terminated Gambit thread, its `%tc-state`, and its captured thunk closure.
(define %gthread->srfi-table (##make-table test: ##eq? weak-keys: #t weak-values: #t))
(define %gthread-table-mutex (##make-mutex 'srfi226-thread-map))

(define (%register-srfi-thread! gthr sthr)
  (##mutex-lock! %gthread-table-mutex)
  (##table-set! %gthread->srfi-table gthr sthr)
  (##mutex-unlock! %gthread-table-mutex)
  sthr)

(define (%unregister-srfi-thread! gthr)
  (if gthr
      (begin
        (##mutex-lock! %gthread-table-mutex)
        (##table-set! %gthread->srfi-table gthr)
        (##mutex-unlock! %gthread-table-mutex))))

(define (%finalize-srfi-thread-exit! gthr impl)
  (%thread-impl-thunk-set! impl #f)
  (%thread-impl-gthread-set! impl #f)
  (%unregister-srfi-thread! gthr)
  (if gthr (macro-thread-control-state-set! gthr #f)))

(define (current-thread)
  (let* ((tc (%tc-fast))
         (cached (%st-srfi-thread tc)))
    (if cached
        cached
        (let ((gthr (##current-thread)))
          (##mutex-lock! %gthread-table-mutex)
          (let ((sthr (##table-ref %gthread->srfi-table gthr #f)))
            (if sthr
                (begin
                  (%st-srfi-thread-set! tc sthr)
                  (##mutex-unlock! %gthread-table-mutex)
                  sthr)
                (let* ((impl (%make-thread-impl
                              #f gthr (macro-thread-name gthr) 'runnable '() #f
                              (##make-mutex 'srfi226-thr)
                              (##make-condvar 'srfi226-thr-cv)
                              (%make-tl-storage #f)
                              '()))
                       (prim (%construct-srfi226-thread impl)))
                  (%st-srfi-thread-set! tc prim)
                  (##table-set! %gthread->srfi-table gthr prim)
                  (##mutex-unlock! %gthread-table-mutex)
                  prim)))))))

(define (%make-thread-runner sthr ps thunk)
  (lambda ()
    (let* ((impl (%srfi226-thread-impl sthr))
           (mtx (%thread-impl-mutex impl))
           (cv  (%thread-impl-condvar impl))
           (gthr (##current-thread)))
      (%st-srfi-thread-set! (%tc-fast) sthr)
      (%register-srfi-thread! gthr sthr)
      (call-with-continuation-prompt
       (lambda ()
         (%call-with-continuation-mark
          %parameterization-mark-key ps
          (lambda ()
            (%call-with-exception-handler-stack
             (list
              (lambda (exc)
                (abort-current-continuation
                 %default-prompt-tag
                 (lambda ()
                   (##mutex-lock! mtx)
                   (if (not (eq? (%thread-impl-state impl) 'terminated))
                       (begin
                         (%thread-impl-end-exception-set!
                          impl (make-uncaught-exception-condition exc))
                         (%thread-impl-state-set! impl 'terminated)))
                   (##condvar-signal! cv #t)
                   (##mutex-unlock! mtx)
                   (%finalize-srfi-thread-exit! gthr impl)))))
             (lambda ()
               (##with-exception-catcher
                (lambda (g-exc)
                  (##mutex-lock! mtx)
                  (if (not (eq? (%thread-impl-state impl) 'terminated))
                      (begin
                        (%thread-impl-end-exception-set!
                         impl (make-uncaught-exception-condition g-exc))
                        (%thread-impl-state-set! impl 'terminated)))
                  (##condvar-signal! cv #t)
                  (##mutex-unlock! mtx)
                  (%finalize-srfi-thread-exit! gthr impl))
                (lambda ()
                  (call-with-values
                      (lambda ()
                        (call-with-continuation-prompt thunk %default-prompt-tag))
                    (lambda vals
                      (##mutex-lock! mtx)
                      (if (not (eq? (%thread-impl-state impl) 'terminated))
                          (begin
                            (%thread-impl-end-result-set! impl vals)
                            (%thread-impl-state-set! impl 'terminated)))
                      (##condvar-signal! cv #t)
                      (##mutex-unlock! mtx)
                      (%finalize-srfi-thread-exit! gthr impl))))))))))
       %default-prompt-tag
       (lambda (abort-thunk) (abort-thunk))))))

(define (make-thread thunk #!optional (name #f))
  (if (not (procedure? thunk))
      (error "make-thread: expected procedure" thunk))
  (let* ((ps (current-parameterization))
         (storage (%make-tl-storage (%current-tl-storage)))
         (impl (%make-thread-impl
                #f #f name 'new '() #f
                (##make-mutex 'srfi226-thr)
                (##make-condvar 'srfi226-thr-cv)
                storage
                '()))
         (sthr (%construct-srfi226-thread impl)))
    (%thread-impl-thunk-set! impl (%make-thread-runner sthr ps thunk))
    sthr))

(define (thread-start! sthr)
  (if (not (thread? sthr))
      (error "thread-start!: expected thread" sthr))
  (let* ((impl (%srfi226-thread-impl sthr))
         (mtx (%thread-impl-mutex impl))
         (gcur (##current-thread)))
    (##mutex-lock! mtx)
    (if (not (eq? (%thread-impl-state impl) 'new))
        (begin
          (##mutex-unlock! mtx)
          (error "thread-start!: thread already started" sthr)))
    (let ((gt (##make-thread (%thread-impl-thunk impl) (%thread-impl-name impl))))
      (%thread-impl-thunk-set! impl #f)
      (%thread-impl-gthread-set! impl gt)
      (%thread-impl-state-set! impl 'runnable)
      (%register-srfi-thread! gt sthr)
      (##mutex-unlock! mtx)
      (##thread-start! gt)
      sthr)))

(define (thread-yield!)
  (##thread-yield!))

(define (thread-sleep! timeout)
  (cond
    ((##time? timeout) (##thread-sleep! timeout))
    ((real? timeout)   (##thread-sleep! (seconds+ (current-time) timeout)))
    (else (error "thread-sleep!: expected time or real" timeout))))

(define (thread-schedule-terminate! sthr)
  (if (not (thread? sthr))
      (error "thread-schedule-terminate!: expected thread" sthr))
  (let* ((impl (%srfi226-thread-impl sthr))
         (mtx (%thread-impl-mutex impl))
         (cv  (%thread-impl-condvar impl)))
    (##mutex-lock! mtx)
    (let ((s (%thread-impl-state impl))
          (gt (%thread-impl-gthread impl)))
      (if (not (eq? s 'terminated))
          (begin
            (%thread-impl-state-set! impl 'terminated)
            (%thread-impl-thunk-set! impl #f)
            (%thread-impl-gthread-set! impl #f)
            (%thread-impl-end-exception-set! impl (make-thread-already-terminated-condition))
            (##condvar-signal! cv #t)
            (##mutex-unlock! mtx)
            (if (and gt (not (eq? s 'new)))
                (begin
                  (%unregister-srfi-thread! gt)
                  (##thread-terminate! gt)
                  (macro-thread-control-state-set! gt #f))))
          (##mutex-unlock! mtx)))
    (##void)))

(define (thread-terminate! sthr)
  (if (not (thread? sthr))
      (error "thread-terminate!: expected thread" sthr))
  (let ((gt (%thread-impl-gthread (%srfi226-thread-impl sthr))))
    (thread-schedule-terminate! sthr)
    (if (and gt (not (eq? gt (##current-thread))))
        (##with-exception-catcher
         (lambda (e) (##void))
         (lambda () (##thread-join! gt (macro-absent-obj) (macro-absent-obj))))))
  (##void))

(define (thread-join! sthr #!optional (timeout %ABSENT))
  (if (not (thread? sthr))
      (error "thread-join!: expected thread" sthr))
  (let* ((impl (%srfi226-thread-impl sthr))
         (mtx (%thread-impl-mutex impl))
         (cv  (%thread-impl-condvar impl))
         (gcur (##current-thread))
         (abs-to (cond
                   ((eq? timeout %ABSENT) #f)
                   ((eq? timeout #f) #f)
                   ((##time? timeout) timeout)
                   ((real? timeout) (seconds+ (current-time) timeout))
                   (else (error "thread-join!: invalid timeout" timeout)))))
    (##mutex-lock! mtx)
    (let wait ()
      (if (eq? (%thread-impl-state impl) 'terminated)
          (let ((ex (%thread-impl-end-exception impl))
                (res (%thread-impl-end-result impl)))
            (##mutex-unlock! mtx)
            (if ex
                (raise-continuable ex)
                (apply values res)))
          (let ((ok (%gambit-mutex-unlock! mtx cv abs-to)))
            (if (not ok)
                (raise-continuable (make-thread-timeout-condition))
                (begin
                  (##mutex-lock! mtx)
                  (wait))))))))

;;;----------------------------------------------------------------------------
;;; Mutexes & Condition Variables (SRFI 226 §5.15)

(define (make-mutex #!optional (name #f))
  (##make-mutex name))

(define (mutex? obj)
  (macro-mutex? obj))

(define (mutex-state mtx)
  (if (not (macro-mutex? mtx))
      (error "mutex-state: expected mutex" mtx))
  (let ((st (##mutex-state mtx)))
    (cond
      ((macro-thread? st)
       (##mutex-lock! %gthread-table-mutex)
       (let ((w (##table-ref %gthread->srfi-table st st)))
         (##mutex-unlock! %gthread-table-mutex)
         w))
      (else st))))

(define (mutex-lock! mtx #!optional (timeout #f) (owner %ABSENT))
  (if (not (macro-mutex? mtx))
      (error "mutex-lock!: expected mutex" mtx))
  (let* ((abs-to (cond
                   ((eq? timeout #f) #f)
                   ((##time? timeout) timeout)
                   ((real? timeout) (seconds+ (current-time) timeout))
                   (else (error "mutex-lock!: invalid timeout" timeout))))
         (gowner (cond
                   ((eq? owner %ABSENT) (##current-thread))
                   ((eq? owner #f) #f)
                   ((thread? owner) (%thread-impl-gthread (%srfi226-thread-impl owner)))
                   ((macro-thread? owner) owner)
                   (else (error "mutex-lock!: invalid owner" owner)))))
    (##with-exception-catcher
     (lambda (e)
       (if (macro-abandoned-mutex-exception? e)
           (raise-continuable (make-thread-abandoned-mutex-condition))
           (##raise e)))
     (lambda ()
       (%gambit-mutex-lock! mtx abs-to gowner)))))

(define (mutex-unlock! mtx #!optional (cv %ABSENT) (timeout #f))
  (if (not (macro-mutex? mtx))
      (error "mutex-unlock!: expected mutex" mtx))
  (if (eq? cv %ABSENT)
      (##mutex-unlock! mtx)
      (let ((abs-to (cond
                      ((eq? timeout #f) #f)
                      ((##time? timeout) timeout)
                      ((real? timeout) (seconds+ (current-time) timeout))
                      (else (error "mutex-unlock!: invalid timeout" timeout)))))
        (%gambit-mutex-unlock! mtx cv abs-to))))

(define (make-condition-variable #!optional (name #f))
  (##make-condvar name))

(define (condition-variable? obj)
  (macro-condvar? obj))

(define (condition-variable-signal! cv)
  (if (not (macro-condvar? cv))
      (error "condition-variable-signal!: expected condition-variable" cv))
  (##condvar-signal! cv #f)
  (##void))

(define (condition-variable-broadcast! cv)
  (if (not (macro-condvar? cv))
      (error "condition-variable-broadcast!: expected condition-variable" cv))
  (##condvar-signal! cv #t)
  (##void))

;;;----------------------------------------------------------------------------
;;; Interrupts (SRFI 226 §5.17)

(define current-interrupt-level
  (make-thread-parameter
   0
   (lambda (x)
     (if (and (fixnum? x) (fx>= x 0))
         x
         (error "current-interrupt-level: expected non-negative exact integer" x)))))

(define (%drain-pending-interrupts!)
  (if (fx= (current-interrupt-level) 0)
      (let* ((sthr (current-thread))
             (impl (%srfi226-thread-impl sthr))
             (mtx (%thread-impl-mutex impl))
             (gcur (##current-thread)))
        (let loop ()
          (##mutex-lock! mtx)
          (let ((q (%thread-impl-pending-intrs impl)))
            (if (null? q)
                (##mutex-unlock! mtx)
                (let ((th (car q)))
                  (%thread-impl-pending-intrs-set! impl (cdr q))
                  (##mutex-unlock! mtx)
                  (th)
                  (if (fx= (current-interrupt-level) 0)
                      (loop)))))))))

(define (disable-interrupts!)
  (current-interrupt-level (fx+ (current-interrupt-level) 1))
  (##void))

(define (enable-interrupts!)
  (let ((lvl (current-interrupt-level)))
    (if (fx<= lvl 0)
        (error "enable-interrupts!: interrupt level already zero"))
    (current-interrupt-level (fx- lvl 1))
    (if (fx= lvl 1)
        (%drain-pending-interrupts!))
    (##void)))

(define (thread-interrupt! sthr thunk)
  (if (not (thread? sthr))
      (error "thread-interrupt!: expected thread" sthr))
  (if (not (procedure? thunk))
      (error "thread-interrupt!: expected procedure" thunk))
  (let* ((impl (%srfi226-thread-impl sthr))
         (s (%thread-impl-state impl))
         (gt (%thread-impl-gthread impl)))
    (cond
      ((eq? s 'new)
       (error "thread-interrupt!: thread has not been started" sthr))
      ((or (eq? s 'terminated) (not gt))
       (##void))
      (else
       (##thread-interrupt!
        gt
        (lambda ()
          (if (fx= (current-interrupt-level) 0)
              (thunk)
              (let ((mtx (%thread-impl-mutex impl)))
                (##mutex-lock! mtx)
                (%thread-impl-pending-intrs-set!
                 impl (append (%thread-impl-pending-intrs impl) (list thunk)))
                (##mutex-unlock! mtx)))))
       (##void)))))

;;;============================================================================

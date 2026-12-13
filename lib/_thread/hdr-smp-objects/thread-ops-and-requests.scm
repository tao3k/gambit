(##define-macro (macro-thread-init! thread thunk name tgroup)
  `(let ((thread ,thread) (thunk ,thunk) (name ,name) (tgroup ,tgroup))

     (##declare (not interrupts-enabled))

     (let ((p (macro-current-thread)))
       (macro-thread-tgroup-set! thread tgroup)
       (macro-thread-floats-set! thread (macro-make-thread-floats p))
       (macro-thread-name-set! thread name)
       (macro-thread-end-condvar-set! thread (macro-make-thread-end-condvar p))
       (macro-thread-resume-thunk-set! thread
        (lambda ()
          (##thread-execute-and-end! thunk)))
       (macro-thread-cont-set! thread (macro-make-thread-cont p))
       (macro-thread-denv-set! thread (macro-make-thread-denv p))
       (macro-thread-denv-cache1-set! thread (macro-make-thread-denv-cache1 p))
       (macro-thread-denv-cache2-set! thread (macro-make-thread-denv-cache2 p))
       (macro-thread-denv-cache3-set! thread (macro-make-thread-denv-cache3 p))
       (macro-btq-deq-init! thread)
       (macro-lock-tgroup! tgroup)
       (macro-tgroup-threads-deq-insert-at-tail! tgroup thread)
       (macro-unlock-tgroup! tgroup)
       (macro-thread-last-processor-set! thread (macro-current-processor))
       thread)))

(##define-macro (macro-make-thread thunk name tgroup)
  `(let ((thunk ,thunk) (name ,name) (tgroup ,tgroup))

     (##declare (not interrupts-enabled))

     (macro-thread-init! (macro-construct-thread) thunk name tgroup)))

(##define-macro (macro-thread-btq-remove-if-in-btq! thread)
  `(let ((thread ,thread))

     (##declare (not interrupts-enabled))

     ;; Assumes that the thread's low-level lock is acquired.

     (let ((parent (macro-btq-parent thread)))
       (if parent
           (begin

             ;; btq is either a mutex or a condition variable

             ;;TODO: find way to combine the btq lock!/unlock! with caller
             (let ((btq (macro-thread->btq thread)))
               ;;TODO: don't busy wait!
               (let loop ()
                 (if (##not (macro-trylock-btq! btq))
                     (begin
                       ;;(##c-code "printf(\"macro-thread-btq-remove-if-in-btq! couldn't lock btq...\\n\");");;TODO: remove
                       (loop))))
               (##thread-btq-remove! thread)
               (macro-unlock-btq! btq)))))))

(##define-macro (macro-thread-toq-remove-if-in-toq! thread)
  `(let ((thread ,thread))

     (##declare (not interrupts-enabled))

     ;; Assumes that the thread's low-level lock is acquired.

     (let ((parent (macro-toq-parent thread)))
       (if parent
           (begin

             ;; toq is a processor

             ;;TODO: find way to combine the toq lock!/unlock! with caller
             (let ((toq (macro-thread->toq thread)))
               (macro-lock-toq! toq)
               (##thread-toq-remove! thread)
               (macro-unlock-toq! toq)))))))

(##define-macro (macro-thread-reschedule-if-needed!)
  `(let ()

     (##declare (not interrupts-enabled))

     ;;TODO: update this (running threads are no longer in the current-processor)
     (##void)#;
     (let ((leftmost (macro-btq-leftmost (macro-current-processor))))
       (if (##not (##eq? leftmost (macro-current-thread)))
         (##thread-reschedule!)
         (##void)))))

(macro-define-syntax macro-thread-save!
  (lambda (stx)
    (syntax-case stx ()
      ((_ proc args ...)
       #'(##thread-save! proc args ...)))))

(macro-define-syntax macro-thread-restore!
  (lambda (stx)
    (syntax-case stx ()
      ((_ thread proc args ...)
       #'(##thread-restore! thread proc args ...)))))

(##define-macro (macro-primordial-thread)
  `##primordial-thread)

(##define-macro (macro-current-thread)
  `(##current-thread))

(##define-macro (macro-lock-current-thread!)
  `(macro-lock-thread! (macro-current-thread)))

(##define-macro (macro-unlock-current-thread!)
  `(macro-unlock-thread! (macro-current-thread)))

(##define-macro (macro-current-processor)
  `(##current-processor))

(##define-macro (macro-lock-current-processor!)
  `(macro-lock-processor! (macro-current-processor)))

(##define-macro (macro-unlock-current-processor!)
  `(macro-unlock-processor! (macro-current-processor)))

(##define-macro (macro-current-vm)
  `(##current-vm))

(##define-macro (macro-lock-current-vm!)
  `(macro-lock-vm! (macro-current-vm)))

(##define-macro (macro-trylock-current-vm!)
  `(macro-trylock-vm! (macro-current-vm)))

(##define-macro (macro-unlock-current-vm!)
  `(macro-unlock-vm! (macro-current-vm)))

(##define-macro (macro-primordial-exception-handler)
  `##primordial-exception-handler)

(##define-macro (macro-thread-higher-prio? t1 t2)
  `(let ((t1 ,t1) (t2 ,t2))
     (let ((floats1 (macro-thread-floats t1))
           (floats2 (macro-thread-floats t2)))
       (##fl< (macro-effective-priority floats2) ;; high priority first
              (macro-effective-priority floats1)))))

(##define-macro (macro-thread-sooner? t1 t2)
  `(let ((t1 ,t1) (t2 ,t2))
     (let ((floats1 (macro-thread-floats t1))
           (floats2 (macro-thread-floats t2)))
       (##fl< (macro-timeout floats1)
              (macro-timeout floats2)))))

(##define-macro (macro-thread-sooner-or-simultaneous-and-higher-prio? t1 t2)
  `(let ((t1 ,t1) (t2 ,t2))
     (let ((floats1 (macro-thread-floats t1))
           (floats2 (macro-thread-floats t2)))
       (if (##not (##fl= (macro-timeout floats1)
                         (macro-timeout floats2)))
         (##fl< (macro-timeout floats1)
                (macro-timeout floats2))
         (##fl< (macro-effective-priority floats2) ;; high priority first
                (macro-effective-priority floats1))))))

(##define-macro (macro-thread-boost-and-clear-quantum-used! thread)
  `(##thread-priority-update! ,thread #f 2))

(##define-macro (macro-thread-unboost-and-clear-quantum-used! thread)
  `(##thread-priority-update! ,thread #f 3))

(##define-macro (macro-thread-inherit-priority! thread parent)
  ;; Recompute from the actual owned queues, not a stale parent's scalar.
  `(let ((thread ,thread) (parent ,parent))
     (##thread-priority-update! thread #f 4)))

;;; Representation of thread mailboxes.

(define-type priority-update
  id: 824803b3-2917-4ad5-953e-eb0e6717635d
  constructor: macro-make-priority-update
  implementer: implement-type-priority-update
  opaque:
  macros:
  prefix: macro-
  unprintable:

  (lock1 init: 0)
  (lock2 init: 0)
  (floats read-only: no-functional-setter:)
  (queues read-only: no-functional-setter:)
  (threads read-only: no-functional-setter:)
  (owners read-only: no-functional-setter:)
  (offsets read-only: no-functional-setter:)
  (counts read-only: no-functional-setter:)
  (next read-only: no-functional-setter:)
)

;; PRIMITIVELOCK addresses STRUCTURE fields. A vector may carry a different
;; primary tag; it is not a lock record even when its body has ticket words.
(##define-macro (macro-trylock-priority-update! work)
  `(##primitive-trylock! ,work 1 2))

(##define-macro (macro-unlock-priority-update! work)
  `(##primitive-unlock! ,work 1 2))

(define-type mailbox
  id: f1bd59e2-25fc-49af-b624-e00f0c5975f8
  type-exhibitor: macro-type-mailbox
  constructor: macro-construct-mailbox
  implementer: implement-type-mailbox
  predicate: macro-mailbox?
  opaque:
  macros:
  prefix: macro-

  unprintable:

  mutex
  condvar
  fifo
  cursor
)

(##define-macro (macro-make-mailbox)
  `(let ((mutex (macro-make-mutex #f))
         (condvar (macro-make-condvar #f))
         (fifo (macro-make-fifo)))
     (macro-construct-mailbox mutex condvar fifo #f)))

;;; Representation of mutexes.

(##define-macro (macro-make-thread-request target thunk completion state result)
  ;; Same intrusive vector prefix as processor callbacks. Slot0 is queue-owned;
  ;; target/thunk/completion are immutable; completion's lock owns state/result.
  `(##vector '() ,target ,thunk ,completion ,state ,result))

(##define-macro (macro-thread-request? obj)
  `(let ((obj ,obj))
     (and (##vector? obj)
          (##fx= (##vector-length obj) 6)
          (macro-thread? (##vector-ref obj 1))
          (macro-mutex? (##vector-ref obj 3)))))

(##define-macro (macro-thread-request-target request) `(##vector-ref ,request 1))
(##define-macro (macro-thread-request-thunk request) `(##vector-ref ,request 2))
(##define-macro (macro-thread-request-completion request) `(##vector-ref ,request 3))
(##define-macro (macro-thread-request-state request) `(##vector-ref ,request 4))
(##define-macro (macro-thread-request-state-set! request value) `(##vector-set! ,request 4 ,value))
(##define-macro (macro-thread-request-result request) `(##vector-ref ,request 5))
(##define-macro (macro-thread-request-result-set! request value) `(##vector-set! ,request 5 ,value))


;;;----------------------------------------------------------------------------

;;; Double-ended-queue generator macro.

(##define-macro (define-deq
                 init!
                 insert-at-head!
                 insert-at-tail!
                 remove!
                 empty?
                 head
                 tail
                 next
                 next-set!
                 prev
                 prev-set!)

  `(begin

     (##define-macro (,init! deq)
       `(let ((deq ,deq))

          (##declare (not interrupts-enabled))

          ;; Initialize a deq.

          (,',next-set! deq deq)
          (,',prev-set! deq deq)))

     (##define-macro (,insert-at-head! deq item)
       `(let ((deq ,deq) (item ,item))

          (##declare (not interrupts-enabled))

          ;; Add item to head of deq.

          (let ((deq-first (,',next deq)))
            (,',next-set! item deq-first)
            (,',prev-set! item deq)
            (,',next-set! deq item)
            (,',prev-set! deq-first item))))

     (##define-macro (,insert-at-tail! deq item)
       `(let ((deq ,deq) (item ,item))

          (##declare (not interrupts-enabled))

          ;; Add item to tail of deq.

          (let ((deq-last (,',prev deq)))
            (,',next-set! deq-last item)
            (,',prev-set! deq item)
            (,',next-set! item deq)
            (,',prev-set! item deq-last))))

     (##define-macro (,remove! item)
       `(let ((item ,item))

          (##declare (not interrupts-enabled))

          ;; Remove an item from the deq containing it and self-link it so
          ;; repeated removals on an already-detached node are idempotent and
          ;; cannot corrupt live neighbors through stale links.

          (let ((item-next (,',next item))
                (item-prev (,',prev item)))
            (,',next-set! item-prev item-next)
            (,',prev-set! item-next item-prev)
            (,',next-set! item item)
            (,',prev-set! item item))))

     (##define-macro (,empty? deq)
       `(let ((deq ,deq))

          (##declare (not interrupts-enabled))

          ;; Test if deq is empty.

          (##eq? (,',next deq) deq)))

     (##define-macro (,head deq)
       `(let ((deq ,deq))

          (##declare (not interrupts-enabled))

          ;; Get head of non-empty deq.

          (,',next deq)))

     (##define-macro (,tail deq)
       `(let ((deq ,deq))

          (##declare (not interrupts-enabled))

          ;; Get tail of non-empty deq.

          (,',prev deq)))))

;;;----------------------------------------------------------------------------

;;; Representation of dynamic environments.

;; The dynamic environment contains the set of dynamically bound
;; "parameters" (such as the current input port and current exception
;; handler) that is attached to a continuation, and thereby to a
;; thread.

;; The dynamic environment stores the bindings of normal parameters in
;; a binary tree ordered using an integer identifier attached to the
;; parameter.  Some frequently used parameters (such as the current
;; input port and exception handler) are stored separately.

(##define-macro (macro-make-denv local dynwind im ds eh ip op rc)
  `(##vector ,local ,dynwind ,im ,ds ,eh ,ip ,op ,rc))
(##define-macro (macro-denv-local d)                    `(macro-vector-slot 0 ,d))
(##define-macro (macro-denv-local-set! d x)             `(macro-vector-slot 0 ,d ,x))
(##define-macro (macro-denv-dynwind d)                  `(macro-vector-slot 1 ,d))
(##define-macro (macro-denv-dynwind-set! d x)           `(macro-vector-slot 1 ,d ,x))
(##define-macro (macro-denv-interrupt-mask d)           `(macro-vector-slot 2 ,d))
(##define-macro (macro-denv-interrupt-mask-set! d x)    `(macro-vector-slot 2 ,d ,x))
(##define-macro (macro-denv-debugging-settings d)       `(macro-vector-slot 3 ,d))
(##define-macro (macro-denv-debugging-settings-set! d x)`(macro-vector-slot 3 ,d ,x))
(##define-macro (macro-denv-exception-handler d)        `(macro-vector-slot 4 ,d))
(##define-macro (macro-denv-exception-handler-set! d x) `(macro-vector-slot 4 ,d ,x))
(##define-macro (macro-denv-input-port d)               `(macro-vector-slot 5 ,d))
(##define-macro (macro-denv-input-port-set! d x)        `(macro-vector-slot 5 ,d ,x))
(##define-macro (macro-denv-output-port d)              `(macro-vector-slot 6 ,d))
(##define-macro (macro-denv-output-port-set! d x)       `(macro-vector-slot 6 ,d ,x))
(##define-macro (macro-denv-repl-context d)             `(macro-vector-slot 7 ,d))
(##define-macro (macro-denv-repl-context-set! d x)      `(macro-vector-slot 7 ,d ,x))

;;; Environment tree nodes.

(##define-macro (macro-make-env pv l r)        `(##vector ,pv ,l ,r))
(##define-macro (macro-env-param-val e)        `(macro-vector-slot 0 ,e))
(##define-macro (macro-env-param-val-set! e x) `(macro-vector-slot 0 ,e ,x))
(##define-macro (macro-env-left e)             `(macro-vector-slot 1 ,e))
(##define-macro (macro-env-left-set! e x)      `(macro-vector-slot 1 ,e ,x))
(##define-macro (macro-env-right e)            `(macro-vector-slot 2 ,e))
(##define-macro (macro-env-right-set! e x)     `(macro-vector-slot 2 ,e ,x))

;;; Dynamic-wind frames.

(##define-macro (macro-make-dynwind level before after cont)
  `(##vector ,level ,before ,after ,cont))
(##define-macro (macro-dynwind-level d)         `(macro-vector-slot 0 ,d))
(##define-macro (macro-dynwind-level-set! d x)  `(macro-vector-slot 0 ,d ,x))
(##define-macro (macro-dynwind-before d)        `(macro-vector-slot 1 ,d))
(##define-macro (macro-dynwind-before-set! d x) `(macro-vector-slot 1 ,d ,x))
(##define-macro (macro-dynwind-after d)         `(macro-vector-slot 2 ,d))
(##define-macro (macro-dynwind-after-set! d x)  `(macro-vector-slot 2 ,d ,x))
(##define-macro (macro-dynwind-cont d)          `(macro-vector-slot 3 ,d))
(##define-macro (macro-dynwind-cont-set! d x)   `(macro-vector-slot 3 ,d ,x))
(##define-macro (macro-dynwind-mutex-guard? d)  `(##eq? (macro-dynwind-after ,d) '##mutex-guard))
(##define-macro (macro-dynwind-parent d)
  `(let ((d ,d))
     (if (macro-dynwind-mutex-guard? d)
         (macro-dynwind-cont d)
         (macro-denv-dynwind (macro-continuation-denv (macro-dynwind-cont d))))))

;;; Parameter descriptors.

(##define-macro (macro-make-parameter-descr value hash set-filter get-filter)
  `(##vector ,value ,hash ,set-filter ,get-filter))

(##define-macro (macro-parameter-descr-value p)         `(macro-vector-slot 0 ,p))
(##define-macro (macro-parameter-descr-value-set! p x)  `(macro-vector-slot 0 ,p ,x))
(##define-macro (macro-parameter-descr-hash p)          `(macro-vector-slot 1 ,p))
(##define-macro (macro-parameter-descr-hash-set! p x)   `(macro-vector-slot 1 ,p ,x))
(##define-macro (macro-parameter-descr-set-filter p)    `(macro-vector-slot 2 ,p))
(##define-macro (macro-parameter-descr-set-filter-set! p x) `(macro-vector-slot 2 ,p ,x))
(##define-macro (macro-parameter-descr-get-filter p)    `(macro-vector-slot 3 ,p))
(##define-macro (macro-parameter-descr-get-filter-set! p x) `(macro-vector-slot 3 ,p ,x))

;;; Binding of special dynamic variables.

(##define-macro (macro-denv-set denv var val)
  `(let ((denv ,denv) (val ,val))

     (##declare (not interrupts-enabled))

     (macro-make-denv
      (macro-denv-local denv)
      ,(if (eq? var 'dynwind)
           `val
           `(macro-denv-dynwind denv))
      ,(if (eq? var 'interrupt-mask)
           `val
           `(macro-denv-interrupt-mask denv))
      ,(if (eq? var 'debugging-settings)
           `val
           `(macro-denv-debugging-settings denv))
      ,(if (eq? var 'exception-handler)
           `(##cons ##current-exception-handler val)
           `(macro-denv-exception-handler denv))
      ,(if (eq? var 'input-port)
           `(##cons ##current-input-port val)
           `(macro-denv-input-port denv))
      ,(if (eq? var 'output-port)
           `(##cons ##current-output-port val)
           `(macro-denv-output-port denv))
      ,(if (eq? var 'repl-context)
           `(##cons #f val)
           `(macro-denv-repl-context denv)))))

(##define-macro (macro-dynamic-bind var val thunk)
  `(##dynamic-env-bind
    (macro-denv-set (macro-thread-denv (macro-current-thread)) ,var ,val)
    ,thunk))

(##define-macro (macro-current-interrupt-mask)
  `(macro-denv-interrupt-mask (macro-thread-denv (macro-current-thread))))

(##define-macro (macro-debugging-settings-port)
  `(macro-denv-debugging-settings (macro-thread-denv (macro-current-thread))))

(##define-macro (macro-current-exception-handler)
  `(##cdr
    (macro-denv-exception-handler (macro-thread-denv (macro-current-thread)))))

(##define-macro (macro-current-exception-handler-set! val)
  `(##set-cdr!
    (macro-denv-exception-handler (macro-thread-denv (macro-current-thread)))
    ,val))

(##define-macro (macro-current-input-port)
  `(##cdr
    (macro-denv-input-port (macro-thread-denv (macro-current-thread)))))

(##define-macro (macro-current-input-port-set! val)
  `(##set-cdr!
    (macro-denv-input-port (macro-thread-denv (macro-current-thread)))
    ,val))

(##define-macro (macro-current-output-port)
  `(##cdr
    (macro-denv-output-port (macro-thread-denv (macro-current-thread)))))

(##define-macro (macro-current-output-port-set! val)
  `(##set-cdr!
    (macro-denv-output-port (macro-thread-denv (macro-current-thread)))
    ,val))

(##define-macro (macro-current-repl-context)
  `(##cdr
    (macro-denv-repl-context (macro-thread-denv (macro-current-thread)))))

(##define-macro (macro-current-repl-context-set! val)
  `(##set-cdr!
    (macro-denv-repl-context (macro-thread-denv (macro-current-thread)))
    ,val))

;;; Exception raising.

(##define-macro (macro-raise obj)
  `(let ((obj ,obj))
     (##declare
      (not safe) ;; avoid procedure check on the call to the handler
      (interrupts-enabled)) ;; make sure exceptions can be interrupted
     (if (macro-current-thread)
         ((macro-current-exception-handler) obj)
         (##exit-with-exception obj)))) ;; exit when exception is raised
                                        ;; before thread system is initialized

(##define-macro (macro-abort obj)
  `(let ((obj ,obj))
     (macro-raise obj)
     (##abort (macro-make-noncontinuable-exception obj))))

;;;----------------------------------------------------------------------------

;;; Representation of time objects.

(define-type time
  id: 9700b02a-724f-4888-8da8-9b0501836d8e
  type-exhibitor: macro-type-time
  constructor: macro-make-time
  implementer: implement-type-time
  opaque:
  macros:
  prefix: macro-

  unprintable:
  no-functional-setter:

  point
  ;; the following fields are for eventual compatibility with srfi-19
  type
  second
  nanosecond
)

(##define-macro (macro-absrel-time? obj)
  `(let ((obj ,obj))
     (or (##real? obj)
         (macro-time? obj))))

(##define-macro (macro-absrel-time-or-false? obj)
  `(let ((obj ,obj))
     (or (##not obj)
         (macro-absrel-time? obj))))

;;;----------------------------------------------------------------------------

;;; Root thread settings.

(##define-macro (macro-thread-root-base-priority)
  (exact->inexact 0))

(##define-macro (macro-thread-root-quantum)
  (exact->inexact 2/100))

(##define-macro (macro-thread-root-priority-boost)
  (exact->inexact (expt 10 -6)))

(##define-macro (macro-default-heartbeat-interval)
  (exact->inexact 1/100))

;;;----------------------------------------------------------------------------

;;; Representation of thread groups, threads, mutexes and condition variables.

;; A thread group contains a double-ended-queue of the threads that are
;; in the group and a double-ended-queue of the thread groups that are
;; in the group.  A thread contains a double-ended-queue of the mutexes
;; that are owned by the thread.  Conversely, a mutex contains a queue
;; of the threads blocked on the mutex.  A condition variable also
;; contains a queue of the threads blocked on the condition variable.

;;; Representation of blocked thread queues.

(##define-macro (macro-btq-lock1 node)          `(macro-struct-slot 1 ,node))
(##define-macro (macro-btq-lock1-set! node x)   `(macro-struct-slot 1 ,node ,x))
(##define-macro (macro-btq-deq-next node)       `(macro-struct-slot 2 ,node))
(##define-macro (macro-btq-deq-next-set! node x)`(macro-struct-slot 2 ,node ,x))
(##define-macro (macro-btq-deq-prev node)       `(macro-struct-slot 3 ,node))
(##define-macro (macro-btq-deq-prev-set! node x)`(macro-struct-slot 3 ,node ,x))
(##define-macro (macro-btq-color node)          `(macro-struct-slot 4 ,node))
(##define-macro (macro-btq-color-set! node x)   `(macro-struct-slot 4 ,node ,x))
(##define-macro (macro-btq-parent node)         `(macro-struct-slot 5 ,node))
(##define-macro (macro-btq-parent-set! node x)  `(macro-struct-slot 5 ,node ,x))
(##define-macro (macro-btq-left node)           `(macro-struct-slot 6 ,node))
(##define-macro (macro-btq-left-set! node x)    `(macro-struct-slot 6 ,node ,x))
(##define-macro (macro-btq-right node)          `(macro-struct-slot 7 ,node))
(##define-macro (macro-btq-right-set! node x)   `(macro-struct-slot 7 ,node ,x))
(##define-macro (macro-btq-leftmost node)       `(macro-struct-slot 7 ,node))
(##define-macro (macro-btq-leftmost-set! node x)`(macro-struct-slot 7 ,node ,x))
(##define-macro (macro-btq-owner node)          `(macro-struct-slot 8 ,node))
(##define-macro (macro-btq-owner-set! node x)   `(macro-struct-slot 8 ,node ,x))
(##define-macro (macro-btq-lock2 node)          `(macro-struct-slot 9 ,node))
(##define-macro (macro-btq-lock2-set! node x)   `(macro-struct-slot 9 ,node ,x))

(define-rbtree
 implement-btq
 macro-btq-init!
 macro-thread->btq
 ##btq-insert!
 ##btq-remove!
 ##btq-reposition!
 macro-btq-singleton?
 macro-btq-color
 macro-btq-color-set!
 macro-btq-parent
 macro-btq-parent-set!
 macro-btq-left
 macro-btq-left-set!
 macro-btq-right
 macro-btq-right-set!
 macro-thread-higher-prio?
 #f
 #f
 macro-btq-leftmost
 macro-btq-leftmost-set!
 #f
 #f
 macro-thread-btq-container
 macro-thread-btq-container-set!
)

(define-rbtree-insert-variant
 implement-btq-lifo
 ##btq-insert-lifo!
 macro-btq-color
 macro-btq-color-set!
 macro-btq-parent
 macro-btq-parent-set!
 macro-btq-left
 macro-btq-left-set!
 macro-btq-right
 macro-btq-right-set!
 macro-thread-higher-or-equal-prio?
 macro-btq-leftmost
 macro-btq-leftmost-set!
 macro-thread-btq-container-set!
)

(macro-define-syntax macro-if-btq-next
  (lambda (stx)
    (syntax-case stx ()
      ((_ btq next yes)
       #'(let* ((next (macro-btq-leftmost btq)))
           (if (##not (##eq? next btq))
               yes)))
      ((_ btq next yes no)
       #'(let* ((next (macro-btq-leftmost btq)))
           (if (##not (##eq? next btq))
               yes
               no))))))

(##define-macro (macro-lock-btq! btq)    `(##primitive-lock! ,btq 1 9))
(##define-macro (macro-trylock-btq! btq) `(##primitive-trylock! ,btq 1 9))
(##define-macro (macro-unlock-btq! btq)  `(##primitive-unlock! ,btq 1 9))

(##define-macro (macro-lock-toq! toq)    `(##primitive-lock! ,toq 1 9))
(##define-macro (macro-trylock-toq! toq) `(##primitive-trylock! ,toq 1 9))
(##define-macro (macro-unlock-toq! toq)  `(##primitive-unlock! ,toq 1 9))

(##define-macro (macro-lock-mutex! mutex)    `(macro-lock-btq! ,mutex))
(##define-macro (macro-trylock-mutex! mutex) `(macro-trylock-btq! ,mutex))
(##define-macro (macro-unlock-mutex! mutex)  `(macro-unlock-btq! ,mutex))

(##define-macro (macro-lock-condvar! condvar)    `(macro-lock-btq! ,condvar))
(##define-macro (macro-trylock-condvar! condvar) `(macro-trylock-btq! ,condvar))
(##define-macro (macro-unlock-condvar! condvar)  `(macro-unlock-btq! ,condvar))

(##define-macro (macro-lock-thread! thread)    `(macro-lock-btq! ,thread))
(##define-macro (macro-trylock-thread! thread) `(macro-trylock-btq! ,thread))
(##define-macro (macro-unlock-thread! thread)  `(macro-unlock-btq! ,thread))

(##define-macro (macro-lock-tgroup! tgroup)    `(macro-lock-btq! ,tgroup))
(##define-macro (macro-trylock-tgroup! tgroup) `(macro-trylock-btq! ,tgroup))
(##define-macro (macro-unlock-tgroup! tgroup)  `(macro-unlock-btq! ,tgroup))

(##define-macro (macro-lock-processor! proc)    `(macro-lock-btq! ,proc))
(##define-macro (macro-trylock-processor! proc) `(macro-trylock-btq! ,proc))
(##define-macro (macro-unlock-processor! proc)  `(macro-unlock-btq! ,proc))

(##define-macro (macro-lock-vm! vm)    `(macro-lock-btq! ,vm))
(##define-macro (macro-trylock-vm! vm) `(macro-trylock-btq! ,vm))
(##define-macro (macro-unlock-vm! vm)  `(macro-unlock-btq! ,vm))

;;; Define operations on blocked thread queue double-ended-queues.

(define-deq
 macro-btq-deq-init!
 macro-btq-deq-insert-at-head!
 macro-btq-deq-insert-at-tail!
 macro-btq-deq-remove!
 macro-btq-deq-empty?
 macro-btq-deq-head
 macro-btq-deq-tail
 macro-btq-deq-next
 macro-btq-deq-next-set!
 macro-btq-deq-prev
 macro-btq-deq-prev-set!)

(##define-macro (macro-btq-link! mutex thread)
  `(let ((mutex ,mutex) (thread ,thread))

     (##declare (not interrupts-enabled) (not safe))

     ;; Add the mutex to the set of mutexes owned by the thread
     ;; and remember which thread owns the mutex.
     ;;
     ;; Assumes that the mutex's low-level lock is acquired and
     ;; the thread's low-level lock is acquired.

     (macro-btq-deq-insert-at-tail! thread mutex)
     (macro-btq-owner-set! mutex thread)))

(##define-macro (macro-btq-unlink! mutex state)
  `(let ((mutex ,mutex) (state ,state))

     (##declare (not interrupts-enabled) (not safe))

     ;; Cleanup deq links of the mutex and set the new mutex state.
     ;;
     ;; Assumes that the mutex's low-level lock is acquired.

     (macro-btq-deq-init! mutex)
     (macro-btq-owner-set! mutex state)))

;; VM-wide coalesced GC interrupt pending flag + lock-free finalizer safety predicate.
(##define-macro (macro-vm-gc-intr-mark-pending!)
  `(macro-case-target
    ((c C)
     (##c-code
      "___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
       ___AW_STORE_RELEASE(&___vms->gc_intr_pending_, 1);
       ___SHARED_MEMORY_BARRIER();
       ___RESULT = ___VOID;"))
    (else (##void))))

(##define-macro (macro-vm-gc-intr-pending?)
  `(macro-case-target
    ((c C)
     (##c-code
      "___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
       ___RESULT = ___BOOLEAN(___AW_LOAD_RELAXED(&___vms->gc_intr_pending_) != 0);"))
    (else #f)))

(##define-macro (macro-vm-gc-intr-take-pending!)
  `(macro-case-target
    ((c C)
     (##c-code
      "___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
       ___SHARED_MEMORY_BARRIER();
       if (___EXPECT_FALSE(___AW_LOAD_ACQUIRE(&___vms->gc_intr_pending_) != 0))
         ___RESULT = ___BOOLEAN(___AW_CAS(&___vms->gc_intr_pending_, 1, 0) == 1);
       else
         ___RESULT = ___FAL;"))
    (else #f)))

;; A thread may execute arbitrary user GC finalizers (wills) synchronously only
;; when it holds zero deferred-interrupt guards, owns zero Gambit mutexes, AND
;; still has a live dynamic environment (not exiting in ##thread-end!).
(##define-macro (macro-thread-safe-for-gc-finalizers? ct)
  `(let ((ct ,ct))
     (and (##fx= (macro-thread-intr-defer ct) 0)
          (##eq? (macro-btq-deq-next ct) ct)
          (macro-thread-denv ct))))

;;; Representation of timeout queues.

(##define-macro (macro-toq-color node)         `(macro-struct-slot 10 ,node))
(##define-macro (macro-toq-color-set! node x)  `(macro-struct-slot 10 ,node ,x))
(##define-macro (macro-toq-parent node)        `(macro-struct-slot 11 ,node))
(##define-macro (macro-toq-parent-set! node x) `(macro-struct-slot 11 ,node ,x))
(##define-macro (macro-toq-left node)          `(macro-struct-slot 12 ,node))
(##define-macro (macro-toq-left-set! node x)   `(macro-struct-slot 12 ,node ,x))
(##define-macro (macro-toq-right node)         `(macro-struct-slot 13 ,node))
(##define-macro (macro-toq-right-set! node x)  `(macro-struct-slot 13 ,node ,x))
(##define-macro (macro-toq-leftmost node)      `(macro-struct-slot 13 ,node))
(##define-macro (macro-toq-leftmost-set! node x)`(macro-struct-slot 13 ,node ,x))

(define-rbtree
 implement-toq
 macro-toq-init!
 macro-thread->toq
 ##toq-insert!
 ##toq-remove!
 ##toq-reposition!
 macro-toq-singleton?
 macro-toq-color
 macro-toq-color-set!
 macro-toq-parent
 macro-toq-parent-set!
 macro-toq-left
 macro-toq-left-set!
 macro-toq-right
 macro-toq-right-set!
 macro-thread-sooner-or-simultaneous-and-higher-prio?
 #f
 #f
 macro-toq-leftmost
 macro-toq-leftmost-set!
 #f
 #f
 macro-thread-toq-container
 macro-thread-toq-container-set!
)

(macro-define-syntax macro-if-toq-next
  (lambda (stx)
    (syntax-case stx ()
      ((_ toq next yes)
       #'(let* ((next (macro-toq-leftmost toq)))
           (if (##not (##eq? next toq))
               yes)))
      ((_ toq next yes no)
       #'(let* ((next (macro-toq-leftmost toq)))
           (if (##not (##eq? next toq))
               yes
               no))))))

;;; Representation of threads.

;; The state of a thread is determined by the content of the
;; "end-condvar", "exception?" and "result" fields:
;;
;;  thread state               "end-condvar" "exception?" "result"
;;  not yet started            condvar       'not-started #f
;;  started                    condvar       #f           #f
;;  terminated with result     #f            #f           result object
;;  terminated with exception  #f            #t           exception object

(define-type thread
  id: d05e0aa7-e235-441d-aa41-c1ac02065460
  extender: macro-define-type-of-thread
  type-exhibitor: macro-type-thread
  constructor: macro-construct-thread
  implementer: implement-type-thread
  opaque:
  macros:
  prefix: macro-

  unprintable:

  (lock1            init: 0)

  (btq-deq-next     init: #f) ;; blocked thread queues owned by thread
  (btq-deq-prev     init: #f)

  (btq-color        init: #f) ;; to keep thread in a blocked thread queue
  (btq-parent       init: #f)
  (btq-left         init: #f)
  (btq-leftmost     init: #f)

  (tgroup           init: #f) ;; thread-group this thread belongs to

  (lock2            init: 0)

  (toq-color        init: #f) ;; to keep thread in a timeout queue
  (toq-parent       init: #f)
  (toq-left         init: #f)
  (toq-leftmost     init: #f)

  (threads-deq-next init: #f) ;; threads in this thread group
  (threads-deq-prev init: #f)

  (floats           init: #f)

  (btq-container    init: #f) ;; processor, mutex or condvar whose blocked thread queue contains this thread or #f

  (toq-container    init: #f) ;; processor whose timeout queue contains this thread or #f

  (name             init: #f)
  (end-condvar      init: #f)
  (exception?       init: 'not-started)
  (result           init: #f)
  (cont             init: #f)
  (denv             init: #f)
  (denv-cache1      init: #f)
  (denv-cache2      init: #f)
  (denv-cache3      init: #f)
  (repl-channel     init: #f)
  (mailbox          init: #f)
  (specific         init: '#!void)
  (resume-thunk     init: #f)
  (interrupts-head  init: '())
  (interrupts-tail  init: '())
  (last-processor   init: #f)
  (pinned           init: #f)
  (intr-defer       init: 0)
  (tgroup-shard     init: #f)
  (control-state    init: #f)
)

;;; Access to floating point fields.

(##define-macro (macro-timeout f)                  `(##f64vector-ref ,f 0))
(##define-macro (macro-timeout-set! f x)           `(##f64vector-set! ,f 0 ,x))
(##define-macro (macro-base-priority f)            `(##f64vector-ref ,f 1))
(##define-macro (macro-base-priority-set! f x)     `(##f64vector-set! ,f 1 ,x))
(##define-macro (macro-quantum f)                  `(##f64vector-ref ,f 2))
(##define-macro (macro-quantum-set! f x)           `(##f64vector-set! ,f 2 ,x))
(##define-macro (macro-quantum-used f)             `(##f64vector-ref ,f 3))
(##define-macro (macro-quantum-used-set! f x)      `(##f64vector-set! ,f 3 ,x))
(##define-macro (macro-priority-boost f)           `(##f64vector-ref ,f 4))
(##define-macro (macro-priority-boost-set! f x)    `(##f64vector-set! ,f 4 ,x))
(##define-macro (macro-boosted-priority f)         `(##f64vector-ref ,f 5))
(##define-macro (macro-boosted-priority-set! f x)  `(##f64vector-set! ,f 5 ,x))
(##define-macro (macro-effective-priority f)       `(##f64vector-ref ,f 6))
(##define-macro (macro-effective-priority-set! f x)`(##f64vector-set! ,f 6 ,x))

(##define-macro (macro-thread-timeout t)
  `(macro-timeout (macro-thread-floats ,t)))

(##define-macro (macro-thread-timeout-set! t x)
  `(macro-timeout-set! (macro-thread-floats ,t) ,x))

(##define-macro (macro-thread-base-priority t)
  `(macro-base-priority (macro-thread-floats ,t)))

(##define-macro (macro-thread-base-priority-set! t x)
  `(macro-base-priority-set! (macro-thread-floats ,t) ,x))

(##define-macro (macro-thread-quantum t)
  `(macro-quantum (macro-thread-floats ,t)))

(##define-macro (macro-thread-quantum-set! t x)
  `(macro-quantum-set! (macro-thread-floats ,t) ,x))

(##define-macro (macro-thread-quantum-used t)
  `(macro-quantum-used (macro-thread-floats ,t)))

(##define-macro (macro-thread-quantum-used-set! t x)
  `(macro-quantum-used-set! (macro-thread-floats ,t) ,x))

(##define-macro (macro-thread-priority-boost t)
  `(macro-priority-boost (macro-thread-floats ,t)))

(##define-macro (macro-thread-priority-boost-set! t x)
  `(macro-priority-boost-set! (macro-thread-floats ,t) ,x))

(##define-macro (macro-thread-boosted-priority t)
  `(macro-boosted-priority (macro-thread-floats ,t)))

(##define-macro (macro-thread-boosted-priority-set! t x)
  `(macro-boosted-priority-set! (macro-thread-floats ,t) ,x))

(##define-macro (macro-thread-effective-priority t)
  `(macro-effective-priority (macro-thread-floats ,t)))

(##define-macro (macro-thread-effective-priority-set! t x)
  `(macro-effective-priority-set! (macro-thread-floats ,t) ,x))

(##define-macro (macro-make-thread-floats parent-thread)
  `(let* ((floats
           (macro-thread-floats ,parent-thread))
          (base-priority
           (macro-base-priority floats))
          (priority-boost
           (macro-priority-boost floats)))
     (##f64vector
      (macro-inexact-+0)
      base-priority
      (macro-quantum floats)
      (macro-inexact-+0)
      priority-boost
      base-priority
      base-priority)))

(##define-macro (macro-make-thread-end-condvar parent-thread)
  `(macro-make-condvar #f))

(##define-macro (macro-make-thread-cont parent-thread)
  `(macro-make-continuation (macro-end-of-cont-marker) #f))

(##define-macro (macro-make-thread-denv parent-thread)
  `(let ((denv (macro-thread-denv ,parent-thread)))
     (macro-make-denv
      (macro-denv-local denv)
      ##initial-dynwind
      (macro-denv-interrupt-mask denv)
      (macro-denv-debugging-settings denv)
      (##cons ##current-exception-handler
              (macro-primordial-exception-handler))
      (macro-denv-input-port denv)
      (macro-denv-output-port denv)
      (##cons #f
              #f))))

(##define-macro (macro-make-thread-denv-cache1 parent-thread)
  `(macro-thread-denv-cache1 ,parent-thread))

(##define-macro (macro-make-thread-denv-cache2 parent-thread)
  `(macro-thread-denv-cache2 ,parent-thread))

(##define-macro (macro-make-thread-denv-cache3 parent-thread)
  `(macro-thread-denv-cache3 ,parent-thread))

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
       (let* ((shards (macro-tgroup-shards-acquire tgroup))
              (shard
               (if shards
                   (##vector-ref
                    shards
                    (##fxmodulo (##current-processor-id)
                                (##vector-length shards)))
                   tgroup)))
         (macro-thread-tgroup-shard-set! thread shard)
         (macro-lock-tgroup! shard)
         (macro-tgroup-threads-deq-insert-at-tail! shard thread)
         (macro-unlock-tgroup! shard))
       (macro-thread-last-processor-set! thread (macro-current-processor))
       thread)))

(##define-macro (macro-make-thread thunk name tgroup)
  `(let ((thunk ,thunk) (name ,name) (tgroup ,tgroup))

     (##declare (not interrupts-enabled))

     (if (and (##not (macro-tgroup-shards-acquire tgroup))
              (##fx> (##current-vm-processor-count) 1))
         (##tgroup-ensure-shards! tgroup))
     (macro-thread-init! (macro-construct-thread) thunk name tgroup)))

(##define-macro (macro-thread-btq-remove-if-in-btq! thread)
  `(let ((thread ,thread))

     (##declare (not interrupts-enabled) (not safe))

     ;; Assumes that the thread's low-level lock is acquired.

     (let ((parent (macro-btq-parent thread)))
       (if parent
           (begin

             ;; btq is either a mutex or a condition variable.
             ;; Uphold btq -> thread lock order via trylock with thread-lock
             ;; backoff so peer wakers holding btq and waiting on thread cannot
             ;; AB/BA spinlock-deadlock.
             (let loop ()
               (let ((btq (macro-thread->btq thread)))
                 (if btq
                     (if (macro-trylock-btq! btq)
                         (begin
                           (##thread-btq-remove! thread)
                           (macro-unlock-btq! btq))
                         (begin
                           (macro-unlock-thread! thread)
                           (macro-cpu-relax!)
                           (macro-lock-thread! thread)
                           (loop)))))))))))


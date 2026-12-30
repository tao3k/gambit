(##define-macro (macro-thread-toq-remove-if-in-toq! thread)
  `(let ((thread ,thread))

     (##declare (not interrupts-enabled) (not safe))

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

;; LIFO tie-breaking within equal priority (prio(t1) >= prio(t2) goes left)
;; while strictly preserving priority order across distinct priorities.
(##define-macro (macro-thread-higher-or-equal-prio? t1 t2)
  `(let ((t1 ,t1) (t2 ,t2))
     (let ((floats1 (macro-thread-floats t1))
           (floats2 (macro-thread-floats t2)))
       (##not (##fl< (macro-effective-priority floats1)
                     (macro-effective-priority floats2))))))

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
  `(let ((thread ,thread))

     (##declare (not interrupts-enabled))

     (let ((floats (macro-thread-floats thread)))
       (macro-quantum-used-set! floats (macro-inexact-+0))
       (if (##not (##fl= (##fl+ (macro-base-priority floats)
                                (macro-priority-boost floats))
                         (macro-boosted-priority floats)))
         (begin

           ;; save old boosted priority for ##thread-boosted-priority-changed!

           (macro-temp-set!
            (macro-thread-floats (macro-current-processor))
            (macro-boosted-priority floats))

           (macro-boosted-priority-set!
            floats
            (##fl+ (macro-base-priority floats)
                   (macro-priority-boost floats)))

            (##thread-boosted-priority-changed! thread))))))

(##define-macro (macro-thread-unboost-and-clear-quantum-used! thread)
  `(let ((thread ,thread))

     (##declare (not interrupts-enabled))

     (let ((floats (macro-thread-floats thread)))
       (macro-quantum-used-set! floats (macro-inexact-+0))
       (if (##not (##fl= (macro-base-priority floats)
                         (macro-boosted-priority floats)))
         (begin

           ;; save old boosted priority for ##thread-boosted-priority-changed!

           (macro-temp-set!
            (macro-thread-floats (macro-current-processor))
            (macro-boosted-priority floats))

           (macro-boosted-priority-set!
            floats
            (macro-base-priority floats))

           (##thread-boosted-priority-changed! thread))))))

(##define-macro (macro-thread-inherit-priority! thread parent);;;;;;;;;;;;;;;
  `(let ((thread ,thread) (parent ,parent))

     (##declare (not interrupts-enabled))

     (let ((thread-floats (macro-thread-floats thread))
           (parent-floats (macro-thread-floats parent)))
       (if (##fl< (macro-effective-priority thread-floats)
                  (macro-effective-priority parent-floats))
         (begin
           (macro-effective-priority-set!
            thread-floats
            (macro-effective-priority parent-floats))
           (##thread-effective-priority-changed! thread #t))))))

;;; Representation of thread mailboxes.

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

(define-type mutex
  id: 42fe9aac-e9c6-4227-893e-a0ad76f58932
  type-exhibitor: macro-type-mutex
  constructor: macro-construct-mutex
  implementer: implement-type-mutex
  opaque:
  macros:
  prefix: macro-

  unprintable:

  ;; fields 1 and 9 are for locking in a multiprocessor system
  ;; fields 2 and 3 are for maintaining this mutex in a deq of btqs
  ;; fields 4 to 6 are for maintaining a queue of blocked threads
  ;; field 7 is the leftmost thread in the queue of blocked threads
  ;; field 8 is the owner of the mutex (or 'not-owned or 'abandoned
  ;; or 'not-abandoned)
  (lock1        init: 0)
  (btq-deq-next init: #f)
  (btq-deq-prev init: #f)
  (btq-color    init: #f)
  (btq-parent   init: #f)
  (btq-left     init: #f)
  (btq-leftmost init: #f)
  (btq-owner    init: 'not-abandoned) ;; see (macro-mutex-state-not-abandoned)
  (lock2        init: 0)

  (name
   macro-mutex-name
   macro-mutex-name-set!)
  (specific
   macro-mutex-specific
   macro-mutex-specific-set!)
)

;; Mutex states (aside from "owned")

(##define-macro (macro-mutex-state-not-owned)     ''not-owned)
(##define-macro (macro-mutex-state-abandoned)     ''abandoned)
(##define-macro (macro-mutex-state-not-abandoned) ''not-abandoned)

(##define-macro (macro-mutex-thread-owner? owner)
  `(##not (##symbol? ,owner)))

(##define-macro (macro-make-mutex name)
  `(let ((name ,name))
     (let ((mutex (macro-construct-mutex name (##void))))
       (macro-btq-deq-init! mutex)
       (macro-btq-init! mutex)
       mutex)))

(##define-macro (macro-mutex-unlocked-not-abandoned-and-not-multiprocessor? mutex)
  `(##eq? (macro-btq-owner ,mutex)
          (macro-mutex-state-not-abandoned)))

(##define-macro (macro-mutex-lock! mutex absrel-timeout new-owner)
  `(let ((mutex ,mutex) (absrel-timeout ,absrel-timeout) (new-owner ,new-owner))

     (##declare (not interrupts-enabled) (not safe))

     ;; The call
     ;;
     ;;   (macro-mutex-lock! mutex absrel-timeout new-owner)
     ;;
     ;; where new-owner is a thread, has the same effect as
     ;;
     ;;   (begin
     ;;     (macro-lock-mutex! mutex)
     ;;     (macro-lock-thread! new-owner)
     ;;     (##mutex-lock-out-of-line! mutex absrel-timeout new-owner))
     ;;
     ;; However, the macro special cases the situation where the mutex's
     ;; state is unlocked/not-abandoned, allowing this common situation
     ;; to be handled without a function call.

     (##check-heap-limit) ;; prevent GC while mutex is locked

     ;; acquire low-level lock of mutex
     (macro-lock-mutex! mutex)

     ;; acquire low-level lock of thread
     (macro-lock-thread! new-owner)

     (let ((owner (macro-btq-owner mutex)))
       (if (and (##eq? owner (macro-mutex-state-not-abandoned))
                (##not (macro-terminated-thread-given-initialized? new-owner)))
           (begin

             ;; Fast path... the mutex's state is unlocked/not-abandoned.

             ;; thread becomes the mutex's owner
             (macro-btq-link! mutex new-owner)

             ;; release low-level lock of thread
             (macro-unlock-thread! new-owner)

             ;; release low-level lock of mutex
             (macro-unlock-mutex! mutex)

             #t) ;; signal success

           (begin

             ;; Slow path... the mutex's state is not unlocked/not-abandoned.

             ;; handle this case out of line
             (##mutex-lock-out-of-line! mutex absrel-timeout new-owner))))))

(##define-macro (macro-mutex-lock-anonymously! mutex absrel-timeout)
  `(let ((mutex ,mutex) (absrel-timeout ,absrel-timeout))

     (##declare (not interrupts-enabled) (not safe))

     ;; The call
     ;;
     ;;   (macro-mutex-lock-anonymously! mutex absrel-timeout)
     ;;
     ;; has the same effect as the call
     ;;
     ;;   (begin
     ;;     (macro-lock-mutex! mutex)
     ;;     (##mutex-lock-anonymously-out-of-line! mutex absrel-timeout))
     ;;
     ;; However, the macro special cases the situation where the mutex's
     ;; state is unlocked/not-abandoned, allowing this common situation
     ;; to be handled without a function call.

     (##check-heap-limit) ;; prevent GC while mutex is locked

     ;; acquire low-level lock of mutex
     (macro-lock-mutex! mutex)

     (let ((owner (macro-btq-owner mutex)))
       (if (##eq? owner (macro-mutex-state-not-abandoned))

           (begin

             ;; Fast path... the mutex's state is unlocked/not-abandoned.

             ;; change the mutex's state to not-owned
             (macro-btq-owner-set! mutex (macro-mutex-state-not-owned))

             ;; release low-level lock of mutex
             (macro-unlock-mutex! mutex)

             #t) ;; signal success

           (begin

             ;; Slow path... the mutex's state is not unlocked/not-abandoned.

             ;; handle this case out of line
             (##mutex-lock-anonymously-out-of-line! mutex absrel-timeout))))))

(##define-macro (macro-mutex-unlock-locked-safe! mutex)
  `(let ((mutex ,mutex))

     (##declare (not interrupts-enabled) (not safe))

     ;; Caller must have already performed (##check-heap-limit) before acquiring
     ;; any outer spinlock (e.g., condvar) so GC cannot trigger while locked.

     ;; acquire low-level lock of mutex
     (macro-lock-mutex! mutex)

     ;; get first waiting thread
     (macro-if-btq-next
      mutex
      first-thread

      (begin

        ;; Slow path... at least one thread is waiting on the mutex.

        ;; handle this case out of line
        (##mutex-unlock-out-of-line! mutex first-thread))

      (begin

        ;; Fast path... there are no threads waiting on the mutex.

        (let ((owner (macro-btq-owner mutex)))
          (if (macro-mutex-thread-owner? owner)

              (begin

                ;; Mutex is owned by a thread.

                ;; acquire low-level lock of owner
                (macro-lock-thread! owner)

                ;; remove mutex from the set of mutexes owned by the
                ;; thread
                (macro-btq-deq-remove! mutex)

                ;; change mutex state to unlocked/not-abandoned
                (macro-btq-unlink!
                 mutex
                 (macro-mutex-state-not-abandoned))

                ;; release low-level lock of thread
                (macro-unlock-thread! owner)

                ;; release low-level lock of mutex
                (macro-unlock-mutex! mutex)

                (##void))

              (begin

                ;; Mutex is not owned by a thread.

                ;; change mutex state to unlocked/not-abandoned
                (macro-btq-unlink!
                 mutex
                 (macro-mutex-state-not-abandoned))

                ;; release low-level lock of mutex
                (macro-unlock-mutex! mutex)

                (##void))))))))

(##define-macro (macro-mutex-unlock! mutex)
  `(begin
     (##check-heap-limit) ;; prevent GC while mutex is locked
     (macro-mutex-unlock-locked-safe! ,mutex)))

(##define-macro (macro-mutex-unlock-no-reschedule! mutex)
  `(macro-mutex-unlock! ,mutex));;TODO: update

;;; Representation of condition variables.

(define-type condition-variable
  id: 6bd864f0-27ec-4639-8044-cf7c0135d716
  type-exhibitor: macro-type-condvar
  constructor: macro-construct-condvar
  implementer: implement-type-condvar
  predicate: macro-condvar?
  opaque:
  macros:
  prefix: macro-

  unprintable:

  ;; fields 1 and 9 are for locking in a multiprocessor system
  ;; fields 2 and 3 are for maintaining this condition variable in a deq of btqs
  ;; fields 4 to 6 are for maintaining a queue of blocked threads
  ;; field 7 is the leftmost thread in the queue of blocked threads
  ;; field 8 is the owner of the condition variable
  (lock1        init: 0)
  (btq-deq-next init: #f)
  (btq-deq-prev init: #f)
  (btq-color    init: #f)
  (btq-parent   init: #f)
  (btq-left     init: #f)
  (btq-leftmost init: #f)
  (btq-owner    init: #f)
  (lock2        init: 0)

  (name
   macro-condvar-name
   macro-condvar-name-set!)
  (specific
   macro-condvar-specific
   macro-condvar-specific-set!)
)

(##define-macro (macro-make-condvar name)
  `(let ((name ,name))
     (let ((condvar (macro-construct-condvar name (##void))))
       (macro-btq-deq-init! condvar)
       (macro-btq-init! condvar)
       condvar)))

;;; Representation of thread groups.

(define-type thread-groups
  id: EACE4200-EB43-4891-852A-03C7B5D385E4
  type-exhibitor: macro-type-tgroups
  constructor: macro-construct-tgroups
  implementer: implement-type-tgroups
  predicate: macro-tgroups?
  opaque:
  macros:
  prefix: macro-

  unprintable:

  (lock1
   macro-tgroups-lock1)

  (tgroups-deq-next
   macro-tgroups-tgroups-deq-next
   macro-tgroups-tgroups-deq-next-set!)
  (tgroups-deq-prev
   macro-tgroups-tgroups-deq-prev
   macro-tgroups-tgroups-deq-prev-set!)
)

(define-type tgroup-shard
  id: 8c6d2c1e-4b3a-4f19-9a72-5e3f1b8d4c0a
  type-exhibitor: macro-type-tgroup-shard
  constructor: macro-construct-tgroup-shard
  implementer: implement-type-tgroup-shard
  predicate: macro-tgroup-shard?
  opaque:
  macros:
  prefix: macro-

  unprintable:

  ;; Slot positions match thread-group and thread:
  ;; lock1 = 1, lock2 = 9, threads-deq-next = 14, threads-deq-prev = 15.
  ;; 1 header + 15 fields = 16 words (128 bytes) prevents false sharing
  ;; across 64-byte and 128-byte cache lines.
  (lock1            init: 0)
  (pad2             init: #f)
  (pad3             init: #f)
  (pad4             init: #f)
  (pad5             init: #f)
  (pad6             init: #f)
  (pad7             init: #f)
  (pad8             init: #f)
  (lock2            init: 0)
  (pad10            init: #f)
  (pad11            init: #f)
  (pad12            init: #f)
  (pad13            init: #f)
  (threads-deq-next init: #f)
  (threads-deq-prev init: #f)
)

(##define-macro (macro-make-tgroup-shard)
  `(let ((shard (macro-construct-tgroup-shard)))
     (macro-tgroup-threads-deq-init! shard)
     shard))

(define-type thread-group
  id: 713f0ba8-1d76-4a68-8dfa-eaebd4aef1e3
  type-exhibitor: macro-type-tgroup
  constructor: macro-construct-tgroup
  implementer: implement-type-tgroup
  predicate: macro-tgroup?
  opaque:
  macros:
  prefix: macro-

  unprintable:

  (lock1
   macro-tgroup-lock1)

  (tgroups-deq-next
   macro-tgroup-tgroups-deq-next
   macro-tgroup-tgroups-deq-next-set!)
  (tgroups-deq-prev
   macro-tgroup-tgroups-deq-prev
   macro-tgroup-tgroups-deq-prev-set!)

  (tgroups
   macro-tgroup-tgroups)
  (name
   macro-tgroup-name)
  (specific
   macro-tgroup-specific
   macro-tgroup-specific-set!)

  unused-field7

  (parent ;; thread-group this thread-group belongs to
   macro-tgroup-parent)

  (lock2
   macro-tgroup-lock2)

  (shards
   macro-tgroup-shards
   macro-tgroup-shards-set!)
  unused-field11
  unused-field12
  unused-field13

  (threads-deq-next ;; must be at same pos as those fields in a thread
   macro-tgroup-threads-deq-next
   macro-tgroup-threads-deq-next-set!)
  (threads-deq-prev
   macro-tgroup-threads-deq-prev
   macro-tgroup-threads-deq-prev-set!)
)

(##define-macro (macro-make-tgroup name parent)
  `(let ((name ,name) (parent ,parent))
     (##declare (not interrupts-enabled))
     (let* ((tgroups
             (macro-construct-tgroups #f #f #f))
            (tgroup
             (macro-construct-tgroup
              0
              #f
              #f
              tgroups
              name
              #f
              #f
              parent
              0
              #f
              #f
              #f
              #f
              #f
              #f)))
       (macro-tgroup-tgroups-deq-init! tgroups)
       (macro-tgroup-threads-deq-init! tgroup)
       (if parent
         (begin
           (macro-lock-tgroup! parent)
           (macro-tgroup-tgroups-deq-insert-at-tail!
            (macro-tgroup-tgroups parent)
            tgroup)
           (macro-unlock-tgroup! parent)))
       tgroup)))

(##define-macro (macro-tgroup-shards-acquire tgroup)
  `(macro-struct-slot-acquire ,tgroup 10))

(##define-macro (macro-tgroup-shards-release-set! tgroup val)
  `(macro-struct-slot-release-set! ,tgroup 10 ,val))

(define-deq
 macro-tgroup-tgroups-deq-init!
 macro-tgroup-tgroups-deq-insert-at-head!
 macro-tgroup-tgroups-deq-insert-at-tail!
 macro-tgroup-tgroups-deq-remove!
 macro-tgroup-tgroups-deq-empty?
 macro-tgroup-tgroups-deq-head
 macro-tgroup-tgroups-deq-tail
 macro-tgroup-tgroups-deq-next
 macro-tgroup-tgroups-deq-next-set!
 macro-tgroup-tgroups-deq-prev
 macro-tgroup-tgroups-deq-prev-set!)

(define-deq
 macro-tgroup-threads-deq-init!
 macro-tgroup-threads-deq-insert-at-head!
 macro-tgroup-threads-deq-insert-at-tail!
 macro-tgroup-threads-deq-remove!
 macro-tgroup-threads-deq-empty?
 macro-tgroup-threads-deq-head
 macro-tgroup-threads-deq-tail
 macro-tgroup-threads-deq-next
 macro-tgroup-threads-deq-next-set!
 macro-tgroup-threads-deq-prev
 macro-tgroup-threads-deq-prev-set!)


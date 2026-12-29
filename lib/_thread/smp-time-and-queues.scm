;;;----------------------------------------------------------------------------

;;; Implementation of time objects.

(define-prim (##absrel-timeout->timeout absrel-timeout)
  (cond ((##not absrel-timeout)
         #t)
        ((macro-time? absrel-timeout)
         (macro-update-current-time!)
         (let ((current-time
                (macro-current-time
                 (macro-thread-floats (macro-current-processor))))
               (point
                (macro-time-point absrel-timeout)))
           (and (##fl< current-time point)
                point)))
        ((and (##fixnum? absrel-timeout)
              (##not (##fx< 0 absrel-timeout)))
         #f)
        (else
         (let ((flonum-absrel-timeout
                (macro-real->inexact absrel-timeout)))
           (and (##flpositive? flonum-absrel-timeout)
                (begin
                  (macro-update-current-time!)
                  (let ((current-time
                         (macro-current-time
                          (macro-thread-floats (macro-current-processor)))))
                    (##fl+ current-time
                           flonum-absrel-timeout))))))))

(define-prim (##timeout->time absrel-timeout)
  (cond ((##not absrel-timeout)
         (macro-make-time (macro-inexact-+inf) #f #f #f))
        ((macro-time? absrel-timeout)
         absrel-timeout)
        ((##real? absrel-timeout)
         (let ((flonum-absrel-timeout
                (macro-real->inexact absrel-timeout)))
           (macro-update-current-time!)
           (let ((current-time
                  (macro-current-time
                   (macro-thread-floats (macro-current-processor)))))
             (macro-make-time
              (##fl+ current-time flonum-absrel-timeout)
              #f
              #f
              #f))))
        (else
         (##fail-check-absrel-time-or-false
          1
          timeout->time
          absrel-timeout))))

;;;----------------------------------------------------------------------------

;;; Implementation of blocked thread queues and timeout queues.

(implement-btq) ;; defines ##btq-insert!, etc
(implement-btq-lifo) ;; defines ##btq-insert-lifo! for depth-first fork-join spawn
(implement-toq) ;; defines ##toq-insert!, etc

;;;----------------------------------------------------------------------------

;;; Inlined thread primitives.

(define-prim (##current-thread))
(define-prim (##current-processor))
(define-prim (##current-processor-id))
(define-prim (##processor id))
(define-prim (##current-vm))

(define-prim (##primitive-lock! btq i j))
(define-prim (##primitive-trylock! btq i j))
(define-prim (##primitive-unlock! btq i j))

(define-prim (##object-before? x y))

;;;----------------------------------------------------------------------------

;;; Atomic scheduler primitives (Dekker epoch parker & lock-free steal peek).
;;; Uses existing processor slot 15 (unused-field15, sole writer = owning proc):
;;;   bits 0..21  (#x3fffff)  : monotonic unpinned-enqueue epoch (sole writer)
;;;   bits 22..28 (#x1fc00000): per-processor rotating steal cursor (sole writer)
;;; All values stay within positive 29-bit fixnum range (32-bit & 64-bit safe).

(##define-macro (macro-struct-slot-acquire obj idx)
  `(macro-case-target
    ((c C)
     (##c-code
      "___RESULT = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ___FXINDX_WORD(___BODY_AS(___ARG1, ___tSTRUCTURE), ___ARG2)));"
      ,obj ,idx))
    (else
     (##unchecked-structure-ref ,obj ,idx #f #f))))

(##define-macro (macro-struct-slot-release-set! obj idx val)
  `(macro-case-target
    ((c C)
     (##c-code
      "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tSTRUCTURE), ___ARG2);
       ___GC_WRITE_BARRIER(___ps, ___ARG1, ___s, ___ARG3);
       ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, ___s), ___ARG3);
       ___RESULT = ___VOID;"
      ,obj ,idx ,val))
    (else
     (##unchecked-structure-set! ,obj ,val ,idx #f #f))))

(##define-macro (macro-shared-memory-barrier!)
  `(macro-case-target
    ((c C)
     (##c-code "___SHARED_MEMORY_BARRIER(); ___RESULT = ___VOID;"))
    (else
     (##void))))

(##define-macro (macro-cpu-relax!)
  `(macro-case-target
    ((c C)
     (##c-code "___CPU_RELAX(); ___RESULT = ___VOID;"))
    (else
     (##void))))

(##define-macro (macro-current-processor-runq-bit-active?)
  `(macro-case-target
    ((c C)
     (##c-code
      "___RESULT = ___BOOLEAN(___AW_LOAD_ACQUIRE(&___ps->runq_bit_active_) != 0);"))
    (else #f)))

;; Lazy self-cleaning wait-free multi-word runqueue non-empty bitmap updates
;; (always called while holding the target processor's low-level lock,
;; serializing transitions per id while keeping distinct processor bits
;; interference-free across all 0 <= id < ___MAX_PROCESSORS).
(##define-macro (macro-processor-runq-insert! proc thread)
  `(let ((p ,proc))
     (##btq-insert! p ,thread)
     (macro-case-target
      ((c C)
       (##c-code
        "if (___EXPECT_FALSE(___ps->mem.smp_active_ != 0)) {
           ___WORD id = ___INT(___ARG1);
           ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
           ___processor_state tps = ___PSTATE_FROM_PROCESSOR_ID(id, vm);
           if (___AW_LOAD_ACQUIRE(&tps->runq_bit_active_) == 0) {
             ___AW_STORE_RELEASE(&tps->runq_bit_active_, 1);
             if (id >= 0 && id < ___MAX_PROCESSORS) {
               ___WORD widx = id / ___WORD_WIDTH;
               ___WORD bit = id % ___WORD_WIDTH;
               ___AW_FETCH_OR_RELEASE(
                 &vm->runq_nonempty_bits_[widx],
                 ___CAST(___WORD, ___CAST(___UWORD, 1) << bit));
             }
           }
         }
         ___RESULT = ___VOID;"
        (macro-processor-id p)))
      (else
       (##void)))))

(##define-macro (macro-processor-runq-insert-lifo! proc thread)
  `(let ((p ,proc))
     (##btq-insert-lifo! p ,thread)
     (macro-case-target
      ((c C)
       (##c-code
        "if (___EXPECT_FALSE(___ps->mem.smp_active_ != 0)) {
           ___WORD id = ___INT(___ARG1);
           ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
           ___processor_state tps = ___PSTATE_FROM_PROCESSOR_ID(id, vm);
           if (___AW_LOAD_ACQUIRE(&tps->runq_bit_active_) == 0) {
             ___AW_STORE_RELEASE(&tps->runq_bit_active_, 1);
             if (id >= 0 && id < ___MAX_PROCESSORS) {
               ___WORD widx = id / ___WORD_WIDTH;
               ___WORD bit = id % ___WORD_WIDTH;
               ___AW_FETCH_OR_RELEASE(
                 &vm->runq_nonempty_bits_[widx],
                 ___CAST(___WORD, ___CAST(___UWORD, 1) << bit));
             }
           }
         }
         ___RESULT = ___VOID;"
        (macro-processor-id p)))
      (else
       (##void)))))

(##define-macro (macro-processor-runq-remove! proc thread)
  `(##btq-remove! ,thread))

(##define-macro (macro-processor-runq-clear-if-empty! proc)
  `(let ((p ,proc))
     (if (##eq? (macro-btq-leftmost p) p)
         (macro-case-target
          ((c C)
           (##c-code
            "if (___EXPECT_FALSE(___ps->mem.smp_active_ != 0)) {
               ___WORD id = ___INT(___ARG1);
               ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
               ___processor_state tps = ___PSTATE_FROM_PROCESSOR_ID(id, vm);
               if (___AW_LOAD_ACQUIRE(&tps->runq_bit_active_) != 0) {
                 ___AW_STORE_RELEASE(&tps->runq_bit_active_, 0);
                 if (id >= 0 && id < ___MAX_PROCESSORS) {
                   ___WORD widx = id / ___WORD_WIDTH;
                   ___WORD bit = id % ___WORD_WIDTH;
                   ___AW_FETCH_AND_RELEASE(
                     &vm->runq_nonempty_bits_[widx],
                     ___CAST(___WORD, ~(___CAST(___UWORD, 1) << bit)));
                 }
               }
             }
             ___RESULT = ___VOID;"
            (macro-processor-id p)))
          (else
           (##void))))))

(##define-macro (macro-vm-idle-processor-count-acquire vm)
  `(macro-struct-slot-acquire ,vm 19))

(##define-macro (macro-vm-idle-processor-count-release-set! vm count)
  `(macro-struct-slot-release-set! ,vm 19 ,count))

(##define-macro (macro-processor-enqueue-epoch-acquire proc)
  `(let ((w (macro-struct-slot-acquire ,proc 15)))
     (if (##fixnum? w) (##fxand w #x3fffff) 0)))

(##define-macro (macro-processor-steal-cursor-advance! proc np)
  `(macro-case-target
    ((c C)
     (##c-code
      "___SCMOBJ p = ___ARG1;
       ___WORD span = ___INT(___ARG2) - 1;
       ___VOLATILE ___WORD *slot15 =
         ___CAST(___VOLATILE ___WORD*, &___BODY_AS(p, ___tSTRUCTURE)[15]);
       ___WORD raw = ___WORD_LOAD_RELAXED(slot15);
       ___WORD bits = ___FIXNUMP(raw) ? raw : ___FIX(0);
       ___WORD epoch = ___FIXAND(bits, ___FIX(0x3fffff));
       ___WORD cur = (___INT(bits) >> 22) & 0x7f;
       ___WORD next = (span > 0) ? ((cur + 1 >= span) ? 0 : cur + 1) : 0;
       ___WORD_STORE_RELAXED(slot15, ___FIXIOR(___FIX(next << 22), epoch));
       ___RESULT = ___FIX(next);"
      ,proc ,np))
    (else 0)))

(define-prim (##vm-enqueue-epoch-sum)
  (##declare (not interrupts-enabled))
  (macro-case-target
   ((c C) (##vm-work-park-epoch))
   (else 0)))

(##define-macro (macro-notify-idle-after-local-enqueue! proc)
  `(macro-case-target
    ((c C)
     (let ((flags
            (##c-code
             "___WORD ___f = 0;
              if (___EXPECT_FALSE(___ps->mem.smp_active_ != 0)) {
                ___virtual_machine_state ___vms = ___VMSTATE_FROM_PSTATE(___ps);
                ___SCMOBJ ___vm = ___ARG1;
                ___SHARED_MEMORY_BARRIER();
                if (___EXPECT_FALSE((___AU32_LOAD_ACQUIRE(&___vms->work_parker_word_) & 0xffffu) != 0u))
                  ___f |= 1;
                {
                  ___WORD ___idle = ___WORD_LOAD_ACQUIRE(
                    ___CAST(___VOLATILE ___WORD*, &___BODY_AS(___vm, ___tSTRUCTURE)[19]));
                  if (___EXPECT_FALSE(___FIXNUMP(___idle) && ___FIXGT(___idle, ___FIX(0))))
                    ___f |= 2;
                }
              }
              ___RESULT = ___FIX(___f);"
             (macro-current-vm))))
       (if (##not (##fx= flags 0))
           (if (##not (##fx= (##fxand flags 1) 0))
               (##vm-work-notify-one!)
               (if (##not (##fx= (##fxand flags 2) 0))
                   (##wake-up-one-processor))))))
    (else
     (##void))))

;; In-order successor inside an already-locked btq red-black tree.
;; Tail-recursive, zero allocation; sentinel parent links stop at `queue`.
(define-prim (##thread-priority-successor node queue)
  (##declare (not interrupts-enabled) (not safe))
  (let ((right (macro-btq-right node)))
    (if (##not (##eq? right queue))
        (let descend ((node right))
          (let ((left (macro-btq-left node)))
            (if (##eq? left queue) node (descend left))))
        (let ascend ((node node) (parent (macro-btq-parent node)))
          (cond ((##eq? parent queue) queue)
                ((##eq? node (macro-btq-left parent)) parent)
                (else (ascend parent (macro-btq-parent parent))))))))

;; In-order predecessor inside an already-locked btq red-black tree.
(define-prim (##thread-priority-predecessor node queue)
  (##declare (not interrupts-enabled) (not safe))
  (let ((left (macro-btq-left node)))
    (if (##not (##eq? left queue))
        (let descend ((node left))
          (let ((right (macro-btq-right node)))
            (if (##eq? right queue) node (descend right))))
        (let ascend ((node node) (parent (macro-btq-parent node)))
          (cond ((##eq? parent queue) queue)
                ((##eq? node (macro-btq-right parent)) parent)
                (else (ascend parent (macro-btq-parent parent))))))))

;; Rightmost (oldest) thread sharing the highest effective priority in `queue`.
;; O(log N), strictly zero heap allocation (never box top-prio across loop,
;; because callers hold victim's processor spinlock!).
(define-prim (##thread-priority-oldest-highest queue)
  (##declare (not interrupts-enabled) (not safe))
  (let ((top (macro-btq-leftmost queue)))
    (if (##eq? top queue)
        queue
        (let ((top-floats (macro-thread-floats top)))
          (let walk ((node (macro-btq-left queue)) (best top))
            (if (##eq? node queue)
                best
                (if (##fl< (macro-effective-priority (macro-thread-floats node))
                           (macro-effective-priority top-floats))
                    (walk (macro-btq-left node) best)
                    (walk (macro-btq-right node) node))))))))

;;;----------------------------------------------------------------------------

;;; Operations on processor run queues.

(##define-macro (macro-add-thread-to-run-queue-of-current-processor-without-locking! thread)
  `(macro-processor-runq-insert! (macro-current-processor) ,thread))

(##define-macro (macro-add-thread-to-run-queue-of-current-processor! thread)
  `(let ((thread ,thread))
     (macro-lock-current-processor!)
     (macro-add-thread-to-run-queue-of-current-processor-without-locking! thread)
     (macro-unlock-current-processor!)))

(define-prim (##add-thread-to-run-queue-of-current-processor-preferably-out-of-line! thread)

  (##declare (not interrupts-enabled))

  (let ((pinned (macro-thread-pinned thread)))
    (if pinned
        (begin
          ;; the thread is pinned to a processor, so add it to that run queue
          (let ((processor pinned))
            (macro-lock-processor! processor)
            (macro-processor-runq-insert! processor thread)
            (macro-unlock-processor! processor)
            (##wait-abort! processor)))
        (let ((p (macro-current-processor)))
          ;; Single-waiter local L1 handoff (`0 -> 1`): defer kernel wakeup so
          ;; ping-pong / mailbox / mutex handoffs stay in L1 cache with 0 syscalls;
          ;; multi-waiter (`>= 1 -> >= 2`) immediately notifies one idle peer.
          (macro-lock-current-processor!)
          (let ((was-empty? (##eq? (macro-btq-leftmost p) p)))
            (macro-add-thread-to-run-queue-of-current-processor-without-locking! thread)
            (if was-empty?
                (macro-case-target
                 ((c C)
                  (##c-code
                   "if (___EXPECT_FALSE(___ps->mem.smp_active_ != 0))
                      ___AW_STORE_RELEASE(&___ps->unnotified_local_work_, 1);
                    ___RESULT = ___VOID;"))
                 (else (##void))))
            (macro-unlock-current-processor!)
            (if (##not was-empty?)
                (macro-notify-idle-after-local-enqueue! p)))))))

(##define-macro (macro-add-thread-to-run-queue-of-current-processor-preferably! thread)
  `(##add-thread-to-run-queue-of-current-processor-preferably-out-of-line! ,thread))

(define-prim (##add-thread-to-run-queue-of-some-processor-out-of-line! thread)

  (##declare (not interrupts-enabled))

  (define (add-to-current-processor!)
    (macro-lock-current-processor!)
    (macro-processor-runq-insert-lifo! (macro-current-processor) thread)
    (macro-unlock-current-processor!)
    (macro-notify-idle-after-local-enqueue! (macro-current-processor)))

  (let ((pinned (macro-thread-pinned thread)))
    (if pinned
        (begin
          ;; the thread is pinned to a processor, so add it to that run queue
          (let ((processor pinned))
            (macro-lock-processor! processor)
            (macro-processor-runq-insert! processor thread)
            (macro-unlock-processor! processor)
            (##wait-abort! processor)))
        (let ((vm (macro-current-vm)))
          (if (or (##not (##fx> (macro-vm-idle-processor-count-acquire vm) 0))
                  (##not (macro-trylock-current-vm!)))
              (add-to-current-processor!)
              (let ((processor (macro-processor-deq-head vm)))
                (if (##eq? processor vm)
                    (begin
                      ;; no processor is currently idle
                      (macro-unlock-current-vm!)
                      (add-to-current-processor!))
                    (begin
                      ;; a processor that is currently idle was found
                      (if (##not (##eq? (macro-processor-deq-next processor) processor))
                          (begin
                            (macro-processor-deq-remove! processor)
                            (macro-processor-deq-init! processor)
                            (macro-vm-idle-processor-count-release-set!
                             vm
                             (##fx- (macro-vm-idle-processor-count-acquire vm) 1))))
                      (macro-unlock-current-vm!)
                      (macro-lock-processor! processor)
                      (macro-processor-runq-insert! processor thread)
                      (macro-unlock-processor! processor)
                      (##wait-abort-no-remove! processor)))))))))

(##define-macro (macro-add-thread-to-run-queue-of-some-processor! thread)
  `(##add-thread-to-run-queue-of-some-processor-out-of-line! ,thread))

;;;----------------------------------------------------------------------------

;; The procedure ##thread-lock-remove-btq-toq! acquires the low-level
;; lock of a thread and also removes the thread from any blocked
;; thread queue (processor run queue, mutex or condition variable) and
;; timeout queue containing the thread.

(define-prim (##thread-lock-remove-btq-toq! thread proc arg1)

  (##declare (not interrupts-enabled))

  (let try-again ()

    (define (continue)

      ;; Remove thread from any timeout queue.

      (let ((toq (macro-thread-toq-container thread)))
        (if toq
            (begin
              (macro-lock-toq! toq)
              (##toq-remove! thread) ;; remove thread from toq
              (macro-unlock-toq! toq))))

      (proc arg1))

    ;; acquire low-level lock of thread
    (macro-lock-thread! thread)

    ;; Remove thread from any blocked thread queue (run queue, mutex or
    ;; condition variable).

    (let ((btq (macro-thread-btq-container thread)))
      (if (##not btq)

          (continue)

          (if (macro-processor? btq)

              (begin

                ;; The blocked thread queue is the run queue of a processor.

                (macro-lock-processor! btq)
                (##btq-remove! thread) ;; remove thread from btq
                (macro-unlock-processor! btq)

                (continue))

              (begin

                ;; The blocked thread queue is a mutex or condition variable.

                ;; To prevent cross-locking, the mutex or condition
                ;; variable must be acquired using a trylock.

                (if (##not (macro-trylock-btq! btq))

                    (begin

                      ;; release low-level lock of thread
                      (macro-unlock-thread! thread)

                      (try-again))

                    (begin

                      (##btq-remove! thread) ;; remove thread from btq

                      ;; release low-level lock of mutex or condition variable
                      (macro-unlock-btq! btq)

                      (continue)))))))))

;;;----------------------------------------------------------------------------

;;; Utilities for locking multiple threads.

;;; The procedures ##lock-2-threads! and ##lock-3-threads! acquire
;;; the low-level locks of 2 or 3 threads (with possible duplicates)
;;; in an ordered way to avoid cross locking. The procedures
;;; ##unlock-2-threads! and ##unlock-3-threads! release the low-level
;;; locks of 2 or 3 threads.

(define-prim (##lock-2-threads! thread1 thread2)

  (##declare (not interrupts-enabled))

  ;; This procedure acquires the low-level locks of thread1 and
  ;; thread2, that must be threads.  It is permitted for the
  ;; parameters to refer to the same thread. The implementation orders
  ;; the lock acquisitions to prevent cross locking.

  (define (ordered-locking t1 t2)
    (macro-lock-thread! t1)
    (if (##not (##eq? t1 t2)) (macro-lock-thread! t2)))

  (if (##object-before? thread1 thread2)
      (ordered-locking thread1 thread2)
      (ordered-locking thread2 thread1)))

(define-prim (##unlock-2-threads! thread1 thread2)

  (##declare (not interrupts-enabled))

  ;; This procedure releases the low-level locks of thread1 and
  ;; thread2, that must be threads.  It is permitted for the
  ;; parameters to refer to the same thread.

  (macro-unlock-thread! thread1)
  (if (##not (##eq? thread1 thread2)) (macro-unlock-thread! thread2)))

(define-prim (##lock-3-threads! thread1 thread2 thread3)

  (##declare (not interrupts-enabled))

  ;; This procedure acquires the low-level locks of thread1, thread2
  ;; and thread3, that can be threads or #f.  It is permitted for any
  ;; pair of parameters to refer to the same thread. The
  ;; implementation orders the lock acquisitions to prevent cross
  ;; locking, and also checks for a thread appearing more than once.

  (define (ordered-locking t1 t2 t3)
    (if t1 (macro-lock-thread! t1))
    (if (and t2 (##not (##eq? t1 t2))) (macro-lock-thread! t2))
    (if (and t3 (##not (##eq? t2 t3))) (macro-lock-thread! t3)))

  (if (##object-before? thread1 thread2)
      (if (##object-before? thread2 thread3)
          (ordered-locking thread1 thread2 thread3)
          (if (##object-before? thread1 thread3)
              (ordered-locking thread1 thread3 thread2)
              (ordered-locking thread3 thread1 thread2)))
      (if (##object-before? thread1 thread3)
          (ordered-locking thread2 thread1 thread3)
          (if (##object-before? thread2 thread3)
              (ordered-locking thread2 thread3 thread1)
              (ordered-locking thread3 thread2 thread1)))))

(define-prim (##unlock-3-threads! thread1 thread2 thread3)

  (##declare (not interrupts-enabled))

  ;; This procedure releases the low-level locks of thread1, thread2
  ;; and thread3, that can be threads or #f.  It is permitted for any
  ;; pair of parameters to refer to the same thread. The
  ;; implementation checks for a thread appearing more than once.

  (if thread1
      (macro-unlock-thread! thread1))

  (if (and thread2
           (##not (##eq? thread1 thread2)))
      (macro-unlock-thread! thread2))

  (if (and thread3
           (##not (##eq? thread1 thread3))
           (##not (##eq? thread2 thread3)))
      (macro-unlock-thread! thread3)))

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

;; The procedure processor? returns #t when the parameter is a processor
;; and #f otherwise.

(define-prim (processor-id processor)

  (##declare (not interrupts-enabled))

  (macro-force-vars (processor)
    (macro-check-processor processor 1 (processor-id processor)
      (macro-processor-id processor))))

;;;----------------------------------------------------------------------------

;; The procedure current-thread returns the thread currently executing
;; on the current processor.

(define-prim (current-thread)

  (##declare (not interrupts-enabled))

  (macro-current-thread))

;;;----------------------------------------------------------------------------

;; The procedure thread? returns #t when the parameter is a thread
;; and #f otherwise.

(define-prim (thread? obj)

  (##declare (not interrupts-enabled))

  (macro-force-vars (obj)
    (macro-thread? obj)))

;;;----------------------------------------------------------------------------

;; The procedure thread creates and returns a started thread
;; (i.e. there's an implicit call to the procedure thread-start!
;; after the thread is created and initialized).

(define-prim (thread thunk)
  (##declare (not interrupts-enabled))
  (macro-force-vars (thunk)
    (macro-check-procedure thunk 1 (thread thunk)
      (##thread thunk))))

(define-prim (##thread thunk)
  (##declare (not interrupts-enabled))
  (##thread-start! (##make-thread thunk)))


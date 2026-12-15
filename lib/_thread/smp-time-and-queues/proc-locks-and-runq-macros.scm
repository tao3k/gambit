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

;;; Tier 3.2 atomic scheduler primitives (Dekker wakeup & lock-free steal peek).
;;; Uses existing processor slot 15 (unused-field15, sole writer = owning proc):
;;;   bits 0..21  (#x3fffff)  : monotonic unpinned-enqueue epoch (sole writer)
;;;   bits 22..28 (#x1fc00000): per-processor rotating steal cursor (sole writer)
;;; All values stay within positive 29-bit fixnum range (32-bit & 64-bit safe).

(##define-macro (macro-struct-slot-acquire obj idx)
  `(##c-code
    "___RESULT = ___WORD_LOAD_ACQUIRE(___CAST(___VOLATILE ___WORD*, ___FXINDX_WORD(___BODY_AS(___ARG1, ___tSTRUCTURE), ___ARG2)));"
    ,obj ,idx))

(##define-macro (macro-struct-slot-release-set! obj idx val)
  `(##c-code
    "___WORD *___s = ___FXINDX_WORD(___BODY_AS(___ARG1, ___tSTRUCTURE), ___ARG2);
     ___GC_WRITE_BARRIER(___ps, ___ARG1, ___s, ___ARG3);
     ___WORD_STORE_RELEASE(___CAST(___VOLATILE ___WORD*, ___s), ___ARG3);
     ___RESULT = ___VOID;"
    ,obj ,idx ,val))

(##define-macro (macro-shared-memory-barrier!)
  `(##c-code "___SHARED_MEMORY_BARRIER(); ___RESULT = ___VOID;"))

(##define-macro (macro-cpu-relax!)
  `(##c-code "___CPU_RELAX(); ___RESULT = ___VOID;"))

(##define-macro (macro-processor-runq-nonempty? proc)
  `(let ((p ,proc))
     (##not (##eq? (macro-struct-slot-acquire p 7) p))))

;; Lazy self-cleaning wait-free runqueue non-empty summary updates (always
;; called while holding the target processor's low-level lock, serializing
;; transitions per id while keeping distinct processor bits interference-free;
;; id >= word bits updates the unbounded runq_nonempty_hi_ counter).
;; Hot local dequeues perform zero global RMWs; stale bits are cleared lazily
;; under lock(proc) upon idle entry or when a thief observes an empty victim.
(##define-macro (macro-processor-runq-insert! proc thread)
  `(let ((p ,proc))
     (##btq-insert! p ,thread)
     (##c-code
      "___WORD id = ___INT(___ARG1);
       ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
       ___processor_state tps = ___PSTATE_FROM_PROCESSOR_ID(id, vm);
       if (___WORD_LOAD_RELAXED(&tps->mem.runq_bit_active_) == 0) {
         ___WORD_STORE_RELAXED(&tps->mem.runq_bit_active_, 1);
         if (id >= 0 && id < ___WORD_WIDTH)
           ___WORD_FETCH_OR_RELEASE(
             &vm->mem.runq_nonempty_mask_,
             ___CAST(___WORD, ___CAST(___UWORD, 1) << id));
         else if (id >= ___WORD_WIDTH)
           ___WORD_FETCH_ADD_RELEASE(&vm->mem.runq_nonempty_hi_, 1);
       }
       ___RESULT = ___VOID;"
      (macro-processor-id p))))

(##define-macro (macro-processor-runq-remove! proc thread)
  `(##btq-remove! ,thread))

(##define-macro (macro-processor-runq-clear-if-empty! proc)
  `(let ((p ,proc))
     (if (##eq? (macro-btq-leftmost p) p)
         (##c-code
          "___WORD id = ___INT(___ARG1);
           ___virtual_machine_state vm = ___VMSTATE_FROM_PSTATE(___ps);
           ___processor_state tps = ___PSTATE_FROM_PROCESSOR_ID(id, vm);
           if (___WORD_LOAD_RELAXED(&tps->mem.runq_bit_active_) != 0) {
             ___WORD_STORE_RELAXED(&tps->mem.runq_bit_active_, 0);
             if (id >= 0 && id < ___WORD_WIDTH)
               ___WORD_FETCH_AND_RELEASE(
                 &vm->mem.runq_nonempty_mask_,
                 ___CAST(___WORD, ~(___CAST(___UWORD, 1) << id)));
             else if (id >= ___WORD_WIDTH)
               ___WORD_FETCH_ADD_RELEASE(&vm->mem.runq_nonempty_hi_, -1);
           }
           ___RESULT = ___VOID;"
          (macro-processor-id p)))))

(##define-macro (macro-vm-idle-processor-count-acquire vm)
  `(macro-struct-slot-acquire ,vm 19))

(##define-macro (macro-vm-idle-processor-count-release-set! vm count)
  `(macro-struct-slot-release-set! ,vm 19 ,count))

(##define-macro (macro-processor-enqueue-epoch-acquire proc)
  `(let ((w (macro-struct-slot-acquire ,proc 15)))
     (if (##fixnum? w) (##fxand w #x3fffff) 0)))

(##define-macro (macro-processor-steal-cursor-advance! proc np)
  `(##c-code
    "___SCMOBJ p = ___ARG1;
     ___WORD span = ___INT(___ARG2) - 1;
     ___VOLATILE ___WORD *slot15 =
       ___CAST(___VOLATILE ___WORD*, &___BODY_AS(p, ___tSTRUCTURE)[15]);
     ___WORD raw = *slot15;
     ___WORD bits = ___FIXNUMP(raw) ? raw : ___FIX(0);
     ___WORD epoch = ___FIXAND(bits, ___FIX(0x3fffff));
     ___WORD cur = (___INT(bits) >> 22) & 0x7f;
     ___WORD next = (span > 0) ? ((cur + 1 >= span) ? 0 : cur + 1) : 0;
     ___WORD_STORE_RELAXED(slot15, ___FIXIOR(___FIX(next << 22), epoch));
     ___RESULT = ___FIX(next);"
    ,proc ,np))

(define-prim (##vm-enqueue-epoch-sum)
  (##declare (not interrupts-enabled))
  (let ((np (##current-vm-processor-count)))
    (let loop ((i 0) (acc 0))
      (if (##fx< i np)
          (loop (##fx+ i 1)
                (##fxand (##fx+ acc (macro-processor-enqueue-epoch-acquire (##processor i)))
                         #x3ffffff))
          acc))))

(##define-macro (macro-notify-idle-after-local-enqueue! proc)
  `(if (##c-code
        "___SCMOBJ proc = ___ARG1;
         ___SCMOBJ vm = ___ARG2;
         ___VOLATILE ___WORD *slot15 =
           ___CAST(___VOLATILE ___WORD*, &___BODY_AS(proc, ___tSTRUCTURE)[15]);
         ___WORD raw = *slot15;
         ___WORD bits = ___FIXNUMP(raw) ? raw : ___FIX(0);
         ___WORD epoch = ___FIXAND(___FIXADD(___FIXAND(bits, ___FIX(0x3fffff)), ___FIX(1)), ___FIX(0x3fffff));
         ___WORD cursor = ___FIXAND(bits, ___FIX(0x1fc00000));
         ___WORD_STORE_RELEASE(slot15, ___FIXIOR(cursor, epoch));
         ___SHARED_MEMORY_BARRIER();
         ___WORD idle = ___WORD_LOAD_ACQUIRE(
           ___CAST(___VOLATILE ___WORD*, &___BODY_AS(vm, ___tSTRUCTURE)[19]));
         ___RESULT = ___BOOLEAN(___FIXGT(idle, ___FIX(0)));"
        ,proc
        (macro-current-vm))
       (##wake-up-one-processor)))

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
        (begin
          ;; Preserve L1 cache/cohort locality for synchronous mutex and
          ;; thread-interrupt handoffs without cross-core wake storms;
          ;; active siblings can still steal via lock-free peek + HoL bypass.
          (macro-add-thread-to-run-queue-of-current-processor! thread)))))


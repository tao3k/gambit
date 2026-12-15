(define-prim (##thread-yield-local-switch!)
  (##declare (not interrupts-enabled) (not inline))
  ;; Cooperative spin-yield convoy guard: execute any OS scheduler hint
  ;; strictly BEFORE acquiring thread/processor ticket locks so lock holders
  ;; are never preempted, while pure zero-allocation spinning run queues yield
  ;; periodically to preempted peer processors on oversubscribed hosts.
  (##c-code
   "#ifndef ___SINGLE_THREADED_VMS
    int ___same_hp = (___hp == ___ps->mem.last_empty_yield_hp_);
    if (!___same_hp)
      ___ps->mem.last_empty_yield_hp_ = ___hp;
    ___virtual_machine_state ___vm = ___VMSTATE_FROM_PSTATE(___ps);
    ___WORD ___raw = ___WORD_LOAD_RELAXED(&___vm->mem.yield_os_hint_threshold_);
    unsigned int ___thr = ___conc_unpack_yield_thr(
      ___CAST(uint64_t, ___CAST(___UWORD, ___raw)));
    ___conc_local_switch_decision ___ld = ___conc_yield_local_switch_os_hint(
      ___same_hp, ___ps->mem.empty_yield_streak_, ___thr);
    ___ps->mem.empty_yield_streak_ = ___ld.next_streak;
    if (__builtin_expect(___ld.emit_os_hint != 0, 0)) {
      ___U64 ___t0 = ___EXT(___time_get_monotonic_ns)();
      ___EXT(___gc_yield_os_hint)();
      ___U64 ___t1 = ___EXT(___time_get_monotonic_ns)();
      uint64_t ___dt = ___conc_monotonic_elapsed_ns(
        ___CAST(uint64_t, ___t0), ___CAST(uint64_t, ___t1));
      unsigned int ___nxt = ___conc_yield_adapt_threshold_calm512_hyst2(
        ___thr, ___dt,
        ___CAST(int64_t, ___vm->processor_count),
        ___CAST(int64_t, ___vm->mem.host_cpu_count_));
      if (___nxt != ___thr) {
        int ___ct;
        ___raw = ___WORD_LOAD_RELAXED(&___vm->mem.yield_os_hint_threshold_);
        for (___ct = 0; ___ct < 4; ___ct++) {
          ___WORD ___rnxt = ___CAST(___WORD,
            ___conc_replace_yield_thr(
              ___CAST(uint64_t, ___CAST(___UWORD, ___raw)), ___nxt));
          #if defined(__ATOMIC_RELAXED)
          if (__atomic_compare_exchange_n(
                &___vm->mem.yield_os_hint_threshold_,
                &___raw, ___rnxt, 0, __ATOMIC_RELAXED, __ATOMIC_RELAXED))
            break;
          #else
          ___WORD ___got = ___COMPARE_AND_SWAP_WORD(
            &___vm->mem.yield_os_hint_threshold_, ___raw, ___rnxt);
          if (___got == ___raw)
            break;
          ___raw = ___got;
          #endif
        }
      }
    }
    #else
    ___ps->mem.empty_yield_streak_ = 0u;
    #endif
    ___RESULT = ___VOID;")
  ;; acquire low-level lock of the thread
  (macro-lock-current-thread!)

  ;; acquire low-level lock of the processor
  (macro-lock-current-processor!)

  ;; Check if there are other runnable threads.

  (macro-if-btq-next
   (macro-current-processor)
   next-thread

   (begin

     ;; There are other runnable threads, so switch to running
     ;; the next runnable thread.

     (macro-thread-save!

      (lambda (current-thread)

        ;;TODO: reenable
        ;;(macro-thread-unboost-and-clear-quantum-used! current-thread)

        (macro-thread-resume-thunk-set!
         current-thread
         ##thread-void-action!)

        (macro-add-thread-to-run-queue-of-current-processor-without-locking! current-thread)

        ;; thread is no longer the current thread
        (macro-processor-current-thread-set!
         (macro-current-processor)
         #f)

        ;; release low-level lock of the thread
        (macro-unlock-thread! current-thread)

        ;; schedule next runnable thread
        (##thread-schedule-with-acquired-processor!))))

   (begin

     ;; Fast case where only the current thread is runnable.

     ;;TODO: reenable
     ;;(macro-thread-unboost-and-clear-quantum-used! (macro-current-thread))

     (macro-processor-runq-clear-if-empty! (macro-current-processor))

     ;; release low-level lock of processor
     (macro-unlock-current-processor!)

     ;; release low-level lock of the thread
     (macro-unlock-current-thread!)

     (##void))))

(define-prim (##thread-yield!)

  (##declare (not interrupts-enabled))

  ;; Zero-call leaf fast path: lock-free acquire peek of current processor's
  ;; run-queue leftmost entry; when locally empty, read processor_count and
  ;; processor id directly from VM/processor state (avoiding cross-module FFI
  ;; calls and stack frame allocation), dispatch rare OS hints / remote steals
  ;; via tail calls to outlined cold hosts.
  (let ((p (macro-current-processor)))
    (if (##eq? (macro-btq-leftmost-atomic-ref p) p)
        (let ((action
               (##c-code
                "uint64_t ___intr_or =
                   ___CAST(uint64_t, ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___ps->intr_flag[0]))) |
                   ___CAST(uint64_t, ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___ps->intr_flag[1]))) |
                   ___CAST(uint64_t, ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___ps->intr_flag[2]))) |
                   ___CAST(uint64_t, ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___ps->intr_flag[3]))) |
                   ___CAST(uint64_t, ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___ps->intr_flag[4]))) |
                   ___CAST(uint64_t, ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___ps->intr_flag[5])));
                 if (___EXPECT_FALSE(___conc_yield_intr_abort_needed(___intr_or))) {
                   ___ps->mem.empty_yield_streak_ = 0u;
                   ___RESULT = ___FAL;
                 } else {
                   if (___hp != ___ps->mem.last_empty_yield_hp_) {
                     ___ps->mem.empty_yield_streak_ = 0u;
                     ___ps->mem.last_empty_yield_hp_ = ___hp;
                   }
                   unsigned int ___s = ___ps->mem.empty_yield_streak_ + 1u;
                   ___virtual_machine_state ___vm = ___VMSTATE_FROM_PSTATE(___ps);
                   unsigned int ___thr = ___conc_unpack_yield_thr(
                     ___CAST(uint64_t, ___CAST(___UWORD,
                       ___WORD_LOAD_RELAXED(&___vm->mem.yield_os_hint_threshold_))));
                   if (__builtin_expect(___conc_yield_fast_relax_due(___s, ___thr), 1)) {
                     unsigned int ___rn = ___conc_yield_relax_iters_dual(___s, ___thr);
                     unsigned int ___k;
                     ___ps->mem.empty_yield_streak_ = ___s;
                     for (___k = 0u; ___k < ___rn; ___k++) {
                       ___CPU_RELAX();
                       if (___EXPECT_FALSE(
                             ___conc_yield_intr_abort_needed(
                               ___CAST(uint64_t, ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___ps->intr_flag[___INTR_OTHER]))) |
                               ___CAST(uint64_t, ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___ps->intr_flag[___INTR_SYNC_OP])))))) {
                         ___ps->mem.empty_yield_streak_ = 0u;
                         break;
                       }
                     }
                     ___RESULT = ___FAL;
                   } else {
                     ___WORD ___np = ___CAST(___WORD, ___vm->processor_count);
                     ___WORD ___sid = ___CAST(___WORD, ___PROCESSOR_ID(___ps, ___vm));
                     uint64_t ___mask = 0u;
                     int64_t ___hi = 0;
                     if (___np > 1 && (___s == 1u || (___s & 7u) == 0u)) {
                       ___mask = ___CAST(uint64_t, ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___vm->mem.runq_nonempty_mask_)));
                       if (___np > ___WORD_WIDTH)
                         ___hi = ___CAST(int64_t, ___WORD_LOAD_RELAXED(&___vm->mem.runq_nonempty_hi_));
                     }
                     ___conc_yield_decision ___d = ___conc_yield_decide(
                       ___s, ___thr, ___CAST(int64_t, ___np), ___CAST(int64_t, ___sid),
                       ___CAST(unsigned int, ___WORD_WIDTH), ___mask, ___hi);
                     ___ps->mem.empty_yield_streak_ = ___d.next_streak;
                     if (___d.kind == ___CONC_YIELD_STEAL_LO || ___d.kind == ___CONC_YIELD_STEAL_HI) {
                       ___RESULT = ___FIX(___CAST(___WORD, ___d.target));
                     } else if (___d.kind == ___CONC_YIELD_OS_HINT) {
                       ___RESULT = ___TRU;
                     } else {
                       unsigned int ___rn = ___conc_yield_relax_iters_dual(___s, ___thr);
                       unsigned int ___k;
                       for (___k = 0u; ___k < ___rn; ___k++) {
                         ___CPU_RELAX();
                         if (___EXPECT_FALSE(
                               ___conc_yield_intr_abort_needed(
                                 ___CAST(uint64_t, ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___ps->intr_flag[___INTR_OTHER]))) |
                                 ___CAST(uint64_t, ___CAST(___UWORD, ___WORD_LOAD_RELAXED(&___ps->intr_flag[___INTR_SYNC_OP])))))) {
                           ___ps->mem.empty_yield_streak_ = 0u;
                           break;
                         }
                       }
                       ___RESULT = ___FAL;
                     }
                   }
                 }")))
          (cond ((##not action)
                 (##void))
                ((##eq? action #t)
                 (##thread-yield-os-hint!))
                ((##fx>= action 0)
                 (##thread-yield-steal! (##processor action)))
                (else
                 (##thread-yield-steal-hi! action))))
        (##thread-yield-local-switch!))))

;;;----------------------------------------------------------------------------

;; The procedure thread-sleep! causes the current thread to suspend
;; execution until the timeout is reached. The timeout can be a real
;; number expressing a relative time in seconds, or a time object
;; representing an absolute time on the time line.

(define-prim (thread-sleep! absrel-timeout)

  (##declare (not interrupts-enabled))

  (macro-force-vars (absrel-timeout)
    (macro-check-absrel-time
     absrel-timeout
     1
     (thread-sleep! absrel-timeout)
     (##thread-sleep! absrel-timeout))))

(define-prim (##thread-sleep! absrel-timeout)
  (##declare (not interrupts-enabled))
  (let ((timeout (##absrel-timeout->timeout absrel-timeout)))
    (if timeout (##thread-sleep-wait! timeout))
    (##void)))

(define-prim (##thread-sleep-wait! timeout)
  (##declare (not interrupts-enabled))
  (##continuation-capture
   (lambda (wait timeout)
     ;; Internal frame root, like Thread.cont; user captures retain denv.
     (##continuation-denv-set! wait #f)
     (letrec ((resume
               (lambda ()
                 (##thread-park! wait ##thread-sleep-register! timeout resume))))
       (resume)))
   timeout))

(define-prim (##thread-sleep-register! current-thread timeout resume)
  (##declare (not interrupts-enabled))
  (macro-lock-thread! current-thread)
  (macro-thread-resume-thunk-set! current-thread resume)
  (macro-lock-current-processor!)
  (macro-processor-current-thread-set! (macro-current-processor) #f)
  ;; The deadline is the original absolute value, including after interruption.
  (if (##not (##eq? timeout #t))
      (begin
        (macro-thread-timeout-set! current-thread timeout)
        (##toq-insert! (macro-current-processor) current-thread)))
  (macro-unlock-thread! current-thread)
  (##thread-schedule-with-acquired-processor!))

;;;----------------------------------------------------------------------------

;; The procedure thread-state returns the state of the thread, which
;; is one of the following:
;;
;;  - thread-state-uninitialized          thread is uninitialized
;;  - thread-state-initialized            thread is initialized but not started
;;  - thread-state-waiting                thread is started and waiting
;;  - thread-state-running                thread is running on a processor
;;  - thread-state-normally-terminated    thread terminated normally
;;  - thread-state-abnormally-terminated  thread terminated with an exception

(define-prim (thread-state thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-state thread)
      (##thread-state thread))))

(define-prim (##thread-state thread)

  (##declare (not interrupts-enabled))

  ;; acquire low-level lock of the thread
  (macro-lock-thread! thread)

  (cond ((##not (macro-initialized-thread? thread))

         ;; release low-level lock of the thread
         (macro-unlock-thread! thread)

         (macro-make-constant-thread-state-uninitialized))

        ((##not (macro-started-thread? thread))

         ;; release low-level lock of the thread
         (macro-unlock-thread! thread)

         (macro-make-constant-thread-state-initialized))

        ((macro-terminated-thread-given-initialized? thread)
         (if (macro-thread-exception? thread)

             (let ((result (macro-thread-result thread)))

               ;; release low-level lock of the thread
               (macro-unlock-thread! thread)

               (macro-make-thread-state-abnormally-terminated result))

             (let ((result (macro-thread-result thread)))

               ;; release low-level lock of the thread
               (macro-unlock-thread! thread)

               (macro-make-thread-state-normally-terminated result))))

        (else
         (let ((last-processor (macro-thread-last-processor thread)))
           (macro-lock-processor! last-processor)
           (let ((last-processor-current-thread
                  (macro-processor-current-thread last-processor)))
             (macro-unlock-processor! last-processor)
             (if (##eq? thread last-processor-current-thread)

                 (begin

                   ;; release low-level lock of the thread
                   (macro-unlock-thread! thread)

                   (macro-make-thread-state-running last-processor))

                 (let* ((btq
                         (macro-thread->btq thread))
                        (toq
                         (macro-thread->toq thread))
                        (timeout
                         (and toq
                              (macro-timeout (macro-thread-floats thread))))
                        (waiting-for
                         (if (and (macro-condvar? btq)
                                  (##io-condvar? btq))
                             (##io-condvar-port btq)
                             btq)))

                   ;; release low-level lock of the thread
                   (macro-unlock-thread! thread)

                   (macro-make-thread-state-waiting
                    waiting-for
                    (and timeout
                         (macro-make-time timeout #f #f #f))))))))))

;;;----------------------------------------------------------------------------

;; The procedure thread-quantum returns the quantum of the thread.

(define-prim (thread-quantum thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-quantum thread)
      (begin
        (macro-lock-thread! thread)
        (macro-check-initialized-thread thread (thread-quantum thread)
          (let ((result (macro-thread-quantum thread)))
            (macro-unlock-thread! thread)
            result))))))

;; The procedure thread-quantum-set! changes the quantum of the thread
;; and reschedules the thread according to its new quantum.

(define-prim (thread-quantum-set! thread quantum)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread quantum)
    (macro-check-thread thread 1 (thread-quantum-set! thread quantum)
      (macro-check-real
        quantum
        2
        (thread-quantum-set! thread quantum)
        (let ((q (macro-real->inexact quantum)))
          (if (##flnegative? q)
              (##raise-range-exception 2 thread-quantum-set! thread quantum)
              (begin
                (macro-lock-thread! thread)
                (macro-check-initialized-thread
                  thread
                  (thread-quantum-set! thread quantum)
                  (##thread-quantum-set-locked! thread q)))))))))

(define-prim (##thread-quantum-set! thread quantum)

  (##declare (not interrupts-enabled))

  ;; acquire low-level lock of the thread
  (macro-lock-thread! thread)

  (##thread-quantum-set-locked! thread quantum))

(define-prim (##thread-quantum-set-locked! thread quantum)

  (##declare (not interrupts-enabled))

  ;; Assumes that exclusive access to the thread has been acquired.

  (macro-thread-quantum-set! thread quantum)

  ;; release low-level lock of the thread
  (macro-unlock-thread! thread)

  ;; check if the current thread's quantum is now over

  (if (and (##eq? thread (macro-current-thread))
           (##not (##fl< (macro-thread-quantum-used thread) quantum)))
      (##thread-yield!)
      (##void)))

;;;----------------------------------------------------------------------------

;; The procedure thread-base-priority returns the base priority of the
;; thread.


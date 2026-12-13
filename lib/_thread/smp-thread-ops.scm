(macro-case-target
 ((C)
  (c-declare "#include \"_conc/sched_yield.h\"
#include \"_conc/kernel_rest.h\"" procedure-host)))

;;;----------------------------------------------------------------------------

;; The procedure thread-join! causes the current thread to wait until
;; the targeted thread terminates (normally or not) or until the
;; timeout is reached if a timeout parameter is supplied.

(define-prim (thread-join!
              thread
              #!optional
              (absrel-timeout (macro-absent-obj))
              (timeout-val (macro-absent-obj)))

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread absrel-timeout)
    (macro-check-thread
     thread
     1
     (thread-join! thread absrel-timeout timeout-val)
     (if (or (##eq? absrel-timeout (macro-absent-obj))
             (macro-absrel-time-or-false? absrel-timeout))
         (begin
           (macro-lock-thread! thread)
           (macro-check-initialized-thread
             thread
             (thread-join! thread absrel-timeout timeout-val)
             (begin
               (macro-unlock-thread! thread)
               (##thread-join! thread absrel-timeout timeout-val))));;TODO: merge unlock and lock
       (##fail-check-absrel-time-or-false
        2
        thread-join!
        thread
        absrel-timeout
        timeout-val)))))

(define-prim (##thread-join! thread absrel-timeout timeout-val)

  (##declare (not interrupts-enabled))

  (define (done thread absrel-timeout timeout-val joined-before-timeout?)
    (if joined-before-timeout?
        (case (macro-thread-exception? thread)
          ((uncaught-exception)
           (##raise-uncaught-exception
            (macro-thread-result thread)
            thread-join!
            thread
            absrel-timeout
            timeout-val))
          ((terminated-thread-exception)
           (##raise-terminated-thread-exception
            thread-join!
            thread
            absrel-timeout
            timeout-val))
          (else
           (macro-thread-result thread)))
        (if (##eq? timeout-val (macro-absent-obj))
            (##raise-join-timeout-exception
             thread-join!
             thread
             absrel-timeout
             timeout-val)
            timeout-val)))

  (let* ((timeout
          (if (or (##not absrel-timeout)
                  (##eq? absrel-timeout (macro-absent-obj)))
              #t
              (##absrel-timeout->timeout absrel-timeout)))
         (joined? (##thread-join-wait! thread timeout)))
    (done thread absrel-timeout timeout-val joined?)))

(define-prim (##thread-join-wait! thread timeout)
  (##declare (not interrupts-enabled))
  (macro-lock-thread! thread)
  (let ((pending? (macro-thread-end-condvar thread)))
    (macro-unlock-thread! thread)
    (cond ((##not pending?) #t)
          ((##not timeout) #f)
          (else
           (##continuation-capture
            (lambda (wait thread timeout)
              ;; Internal frame root, like Thread.cont; user captures retain denv.
              (##continuation-denv-set! wait #f)
              (cond-expand
                (dev-restore-join
                 (if (##c-code
                      "extern int ___dev_restore_at_join(___processor_state);
                       ___RESULT = ___BOOLEAN(___dev_restore_at_join(___ps));")
                     (if (##gc-without-exceptions)
                         (##error "join restoration diagnostic overflow"))))
                (else (##void)))
              (letrec ((resume
                        (lambda ()
                          (##thread-park! wait ##thread-join-register!
                                          thread timeout resume))))
                (resume)))
            thread timeout)))))

(define-prim (##thread-wait-return! current-thread result)
  (##declare (not interrupts-enabled))
  (macro-thread-resume-thunk-set! current-thread ##thread-void-action!)
  (macro-thread-restore! current-thread (lambda (result) result) result))

(define-prim (##thread-join-register! current-thread thread timeout resume)
  (##declare (not interrupts-enabled))
  (macro-lock-thread! thread)
  (let ((end-condvar (macro-thread-end-condvar thread)))
    (macro-unlock-thread! thread)
    (cond ((##not end-condvar) (##thread-wait-return! current-thread #t))
          ((##not timeout) (##thread-wait-return! current-thread #f))
          (else
           ;; End publication and queue insertion share the original lock order.
           ;; A target ending during service is detected before another park.
           (macro-lock-condvar! end-condvar)
           (##lock-2-threads! current-thread thread)
           (if (macro-thread-end-condvar thread)
               (begin
                 (macro-thread-resume-thunk-set! current-thread resume)
                 (##thread-btq-insert! end-condvar current-thread)
                 (macro-lock-current-processor!)
                 (macro-processor-current-thread-set! (macro-current-processor) #f)
                 (if (##not (##eq? timeout #t))
                     (begin
                       (macro-thread-timeout-set! current-thread timeout)
                       (##toq-insert! (macro-current-processor) current-thread)))
                 (##unlock-2-threads! current-thread thread)
                 (macro-unlock-condvar! end-condvar)
                 (##thread-schedule-with-acquired-processor!))
               (begin
                 (##unlock-2-threads! current-thread thread)
                 (macro-unlock-condvar! end-condvar)
                 (##thread-wait-return! current-thread #t)))))))

;;;----------------------------------------------------------------------------

;; The procedure thread-yield! is called by a running thread when it
;; wants to allow other runnable threads of equal or higher priority,
;; on the same processor, to run.  thread-yield! is called when the
;; thread's quantum is over, and it can also be called explicitly by
;; the program.  The current thread will keep on running if there are
;; no other runnable threads of equal or higher priority.

(define-prim (thread-yield!)

  (##declare (not interrupts-enabled))

  (##thread-yield!))

(define-prim (##thread-yield-steal-local-switch!)
  (##declare (not interrupts-enabled) (not inline))
  ;; Outlined local yield when current processor's runqueue became non-empty
  ;; while acquiring current-thread and current-processor locks.
  (macro-thread-save!
   (lambda (current-thread)
     (macro-thread-resume-thunk-set! current-thread ##thread-void-action!)
     (macro-add-thread-to-run-queue-of-current-processor-without-locking! current-thread)
     (macro-processor-current-thread-set! (macro-current-processor) #f)
     (macro-unlock-thread! current-thread)
     (##thread-schedule-with-acquired-processor!))))

(define-prim (##thread-yield-steal-switch! cand)
  (##declare (not interrupts-enabled) (not inline))
  ;; Outlined context switch after removing stolen `cand` from unlocked victim.
  (##c-code "___ps->mem.empty_yield_streak_ = 0u; ___RESULT = ___VOID;")
  (macro-thread-save!
   (lambda (current-thread)
     (macro-thread-resume-thunk-set! current-thread ##thread-void-action!)
     (macro-add-thread-to-run-queue-of-current-processor-without-locking! current-thread)
     (macro-processor-current-thread-set! (macro-current-processor) #f)
     (macro-unlock-thread! current-thread)
     (macro-thread-restore!
      cand
      (lambda ()
        (macro-unlock-current-thread!)
        (macro-unlock-current-processor!)
        (##thread-resume-execution!))))))

(define-prim (##thread-yield-steal-scan! victim cand)
  (##declare (not interrupts-enabled) (not inline))
  ;; Outlined multi-hop fallback when hop-0 candidate is pinned or locked.
  ;; Entered with current-thread, current-processor, and victim locked.
  (let scan ((cand (##thread-priority-successor cand victim)) (hops 1))
    (cond ((or (##eq? cand victim) (##fx>= hops 4))
           (macro-processor-runq-clear-if-empty! victim)
           (macro-unlock-processor! victim)
           (macro-unlock-current-processor!)
           (macro-unlock-current-thread!)
           (##void))
          ((macro-thread-pinned cand)
           (scan (##thread-priority-successor cand victim) (##fx+ hops 1)))
          ((##not (macro-trylock-thread! cand))
           (scan (##thread-priority-successor cand victim) (##fx+ hops 1)))
          (else
           (macro-processor-runq-remove! victim cand)
           (macro-unlock-processor! victim)
           (##thread-yield-steal-switch! cand)))))

(define-prim (##thread-yield-steal-clear-stale! victim)
  (##declare (not interrupts-enabled) (not inline))
  ;; Outlined single-lock stale summary-bit clearer invoked when lock-free
  ;; pre-flight observes an unlocked empty victim with an active bitmap bit.
  (if (macro-trylock-processor! victim)
      (begin
        (macro-processor-runq-clear-if-empty! victim)
        (macro-unlock-processor! victim)))
  (##void))

(define-prim (##thread-yield-steal! victim)

  (##declare (not interrupts-enabled))

  ;; Lock-free pre-flight gate: avoid acquiring two SEQ_CST local ticket locks
  ;; (current thread and current processor) and issuing a failing victim CAS
  ;; when victim's lock is already held or its run queue is empty. When victim
  ;; is unlocked and empty with a stale summary bit, tail-call the outlined
  ;; single-lock clearer that re-verifies emptiness under victim's lock.
  (let ((preflight
         (##c-code
          "#ifndef ___SINGLE_THREADED_VMS
           ___SCMOBJ ___v = ___ARG1;
           ___WORD *___vb = ___BODY_AS(___v, ___tSTRUCTURE);
           ___WORD ___nxt = ___WORD_LOAD_RELAXED(___vb + 1);
           ___WORD ___cur = ___WORD_LOAD_RELAXED(___vb + 9);
           int ___vne = 0;
           int ___ba = 0;
           if (___nxt == ___cur) {
             ___WORD ___lm = ___gc_atomic_slot_load(___vb + 7, 1);
             ___vne = (___lm != ___v);
             if (!___vne) {
               ___WORD ___vid = ___INT(___ARG2);
               ___virtual_machine_state ___vm = ___VMSTATE_FROM_PSTATE(___ps);
               ___processor_state ___vps = ___PSTATE_FROM_PROCESSOR_ID(___vid, ___vm);
               ___ba = (___WORD_LOAD_RELAXED(&___vps->mem.runq_bit_active_) != 0);
             }
           }
           ___RESULT = ___FIX(___CAST(___WORD,
             ___conc_steal_preflight(
               ___vne,
               ___CAST(uint64_t, ___CAST(___UWORD, ___nxt)),
               ___CAST(uint64_t, ___CAST(___UWORD, ___cur)),
               ___ba)));
           #else
           ___RESULT = ___FIX(___CONC_STEAL_PREFLIGHT_SKIP);
           #endif"
          victim
          (macro-processor-id victim))))
    (cond ((##fx= preflight 0)
           (##void))
          ((##fx= preflight 1)
           (##thread-yield-steal-clear-stale! victim))
          (else
           (macro-lock-current-thread!)
           (macro-lock-current-processor!)

           (macro-if-btq-next
            (macro-current-processor)
            next-thread

            (##thread-yield-steal-local-switch!)

            (if (##not (macro-trylock-processor! victim))
                (begin
                  (macro-unlock-current-processor!)
                  (macro-unlock-current-thread!)
                  (##void))
                (let ((cand (macro-btq-leftmost victim)))
                  (cond ((##eq? cand victim)
                         (macro-processor-runq-clear-if-empty! victim)
                         (macro-unlock-processor! victim)
                         (macro-unlock-current-processor!)
                         (macro-unlock-current-thread!)
                         (##void))
                        ((or (macro-thread-pinned cand)
                             (##not (macro-trylock-thread! cand)))
                         (##thread-yield-steal-scan! victim cand))
                        (else
                         (macro-processor-runq-remove! victim cand)
                         (macro-unlock-processor! victim)
                         (##thread-yield-steal-switch! cand))))))))))

(define-prim (##thread-yield-os-hint!)
  (##declare (not interrupts-enabled) (not inline))
  ;; Outlined OS scheduler hint invoked once per `yield_os_hint_threshold_`
  ;; empty-runqueue polls so `##thread-yield!` stays a zero-call leaf host.
  ;; Measures actual OS yield latency via monotonic clock and adapts
  ;; `yield_os_hint_threshold_` with AIMD feedback (halving toward 16/32 when
  ;; kernel preemption is detected, recovering +32/+64 toward 512 when quiet
  ;; on non-oversubscribed hosts, capped at 32 when oversubscribed).
  (##c-code
   "#ifndef ___SINGLE_THREADED_VMS
    ___virtual_machine_state ___vm = ___VMSTATE_FROM_PSTATE(___ps);
    if (___conc_os_hint_escalate(
          1u,
          ___CAST(int64_t, ___vm->processor_count),
          ___CAST(int64_t, ___vm->mem.host_cpu_count_),
          1u)) {
      ___U64 ___t0 = ___EXT(___time_get_monotonic_ns)();
      ___EXT(___gc_yield_os_hint)();
      ___U64 ___t1 = ___EXT(___time_get_monotonic_ns)();
      uint64_t ___dt = ___conc_monotonic_elapsed_ns(
        ___CAST(uint64_t, ___t0), ___CAST(uint64_t, ___t1));
      ___WORD ___raw = ___WORD_LOAD_RELAXED(&___vm->mem.yield_os_hint_threshold_);
      unsigned int ___cur = ___conc_unpack_yield_thr(
        ___CAST(uint64_t, ___CAST(___UWORD, ___raw)));
      unsigned int ___nxt = ___conc_yield_adapt_threshold_calm512_hyst2(
        ___cur, ___dt,
        ___CAST(int64_t, ___vm->processor_count),
        ___CAST(int64_t, ___vm->mem.host_cpu_count_));
      if (___nxt != ___cur) {
        int ___ct;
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
    ___EXT(___gc_yield_os_hint)();
    #endif
    ___RESULT = ___VOID;"))

(define-prim (##thread-yield-steal-hi! victim-or-hi)
  (##declare (not interrupts-enabled) (not inline))
  ;; Unbounded overflow scan for processor ids >= word bits.
  (let* ((np (##current-vm-processor-count))
         (word-bits (##c-code "___RESULT = ___FIX(___WORD_WIDTH);"))
         (hi-span (##fx- np word-bits))
         (limit (if (##fx< hi-span 4) hi-span 4))
         (cursor (##fx- -1 victim-or-hi))
         (start (##fxremainder cursor hi-span))
         (self-id (##current-processor-id)))
    (let loop ((k 0))
      (if (##fx< k limit)
          (let* ((off (let ((s (##fx+ start k)))
                        (if (##fx>= s hi-span) (##fx- s hi-span) s)))
                 (id (##fx+ word-bits off)))
            (if (##fx= id self-id)
                (loop (##fx+ k 1))
                (let ((victim (##processor id)))
                  (if (macro-processor-runq-nonempty? victim)
                      (##thread-yield-steal! victim)
                      (loop (##fx+ k 1))))))
          (##void)))))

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

(define-prim (thread-base-priority thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-base-priority thread)
      (begin
        (macro-lock-thread! thread)
        (macro-check-initialized-thread thread (thread-base-priority thread)
          (let ((result (macro-thread-base-priority thread)))
            (macro-unlock-thread! thread)
            result))))))

;; The procedure thread-base-priority-set! changes the base priority
;; of the thread and reschedules the thread according to its new
;; effective priority.

(define-prim (thread-base-priority-set! thread base-priority)
  (##declare (not interrupts-enabled))
  (macro-force-vars (thread base-priority)
    (macro-check-thread thread 1 (thread-base-priority-set! thread base-priority)
      (macro-check-real base-priority 2 (thread-base-priority-set! thread base-priority)
        (begin
          ;; Conversion and all preparation can allocate or raise, before leases.
          (##thread-priority-validate! thread thread-base-priority-set! base-priority)
          (##thread-base-priority-set! thread (macro-real->inexact base-priority)))))))

(define-prim (##thread-base-priority-set! thread base-priority)
  (##declare (not interrupts-enabled))
  (##thread-priority-update! thread base-priority 0))

;; The procedure thread-priority-boot returns the priority boost of
;; the thread.

(define-prim (thread-priority-boost thread)

  (##declare (not interrupts-enabled))

  (macro-force-vars (thread)
    (macro-check-thread thread 1 (thread-priority-boost thread)
      (begin
        (macro-lock-thread! thread)
        (macro-check-initialized-thread thread (thread-priority-boost thread)
          (let ((result (macro-thread-priority-boost thread)))
            (macro-unlock-thread! thread)
            result))))))

;; The procedure thread-priority-boost-set! changes the priority boost
;; of the thread and reschedules the thread according to its new
;; effective priority.

(define-prim (thread-priority-boost-set! thread priority-boost)
  (##declare (not interrupts-enabled))
  (macro-force-vars (thread priority-boost)
    (macro-check-thread thread 1 (thread-priority-boost-set! thread priority-boost)
      (macro-check-real priority-boost 2 (thread-priority-boost-set! thread priority-boost)
        (let ((b (macro-real->inexact priority-boost)))
          (if (##flnegative? b)
              (##raise-range-exception 2 thread-priority-boost-set! thread priority-boost)
              (begin
                (##thread-priority-validate! thread thread-priority-boost-set! priority-boost)
                (##thread-priority-boost-set! thread b))))))))

(define-prim (##thread-priority-boost-set! thread priority-boost)
  (##declare (not interrupts-enabled))
  (##thread-priority-update! thread priority-boost 1))

;; Priority preparation is interruptible and owns no mutation lease. The two
;; queue entries precede the owned-mutex snapshot. This count is revalidated by
;; try!, never treated as a frozen view across allocation, GC or callbacks.
(define-prim (##thread-priority-capacity thread)
  (##declare (not interrupts-enabled) (not safe))
  (if (##not (macro-trylock-thread! thread))
      #f
      (let ((answer
             (if (macro-initialized-thread? thread)
                 (let loop ((q (macro-btq-deq-next thread)) (n 2))
                   (cond ((##eq? q thread) n)
                         ((##fx= n (##greatest-fixnum)) -2)
                         (else (loop (macro-btq-deq-next q) (##fx+ n 1)))))
                 -1)))
        (macro-unlock-thread! thread)
        answer)))

(define-prim (##thread-priority-validate! thread proc value)
  (##declare (not interrupts-enabled))
  (let loop ()
    (##service-interrupts!)
    (let ((n (##thread-priority-capacity thread)))
      (cond ((##not n) (loop))
            ((##fx= n -1) (##raise-uninitialized-thread-exception proc thread value))
            ((##fx= n -2) (##raise-heap-overflow-exception))
            (else (##void))))))

;; Discovery owns no shared mutation. The caller allocates its observation
;; before acquiring either lock, and classifies the rooted owner after release.
(define-prim (##thread-priority-observe! thread observation)
  (##declare (not interrupts-enabled) (not safe))
  (if (##not (macro-trylock-thread! thread))
      #f
      (if (##not (macro-initialized-thread? thread))
          (begin (macro-unlock-thread! thread) -1)
          (let ((btq (macro-thread-btq-container thread)))
            (if (and btq (##not (##eq? btq thread))
                     (##not (macro-trylock-btq! btq)))
                (begin (macro-unlock-thread! thread) #f)
                (let loop ((q (macro-btq-deq-next thread)) (n 2))
                  (if (and (##not (##eq? q thread))
                           (##not (##fx= n (##greatest-fixnum))))
                      (loop (macro-btq-deq-next q) (##fx+ n 1))
                      (let ((answer (if (##eq? q thread) n -2)))
                        (##vector-set! observation 0 answer)
                        (##vector-set! observation 1 (and btq (macro-btq-owner btq)))
                        (if (and btq (##not (##eq? btq thread))) (macro-unlock-btq! btq))
                        (macro-unlock-thread! thread)
                        answer))))))))

;; All graph discovery and allocation precede shared key publication. A finite
;; chain is represented once even when it contains a cycle. Successors preserve
;; the ordered scheduling-key closure. NaN payloads are preserved separately;
;; bottom and max make equality reflexive and cyclic propagation quiescent.
;; No arbitrary maximum chain length or polling inside mutation is introduced.
(define-prim (##thread-priority-plan thread value kind)
  (##declare (not interrupts-enabled))
  (let discover ((target thread) (nodes '()) (total 0))
    (##service-interrupts!)
    (let* ((observation (##make-vector 2 #f))
           (capacity (##thread-priority-observe! target observation)))
      (cond ((##not capacity) (discover target nodes total))
            ((##fx= capacity -1)
             (##raise-uninitialized-thread-exception
              (if (##fx= kind 1) thread-priority-boost-set! thread-base-priority-set!) target value))
            ((or (##fx= capacity -2)
                 (##fx> capacity (##fx- (##greatest-fixnum) total)))
             (##raise-heap-overflow-exception))
            (else
             (let* ((owner (##vector-ref observation 1))
                    (nodes (##cons (##vector target owner capacity) nodes))
                    (total (##fx+ total capacity)))
               (if (and (macro-thread? owner)
                        (let absent ((xs nodes))
                          (or (##null? xs)
                              (and (##not (##eq? owner (##vector-ref (##car xs) 0)))
                                   (absent (##cdr xs))))))
                   (discover owner nodes total)
                   (let* ((nodes (##reverse nodes))
                          (n (##length nodes))
                          (threads (##make-vector n #f))
                          (owners (##make-vector n #f))
                          (offsets (##make-vector (##fx+ n 1) 0))
                          (counts (##make-vector n 0))
                          (next (##make-vector n -1)))
                     (let fill ((xs nodes) (i 0) (offset 0))
                       (if (##pair? xs)
                           (let ((node (##car xs)))
                             (##vector-set! threads i (##vector-ref node 0))
                             (##vector-set! owners i (##vector-ref node 1))
                             (##vector-set! offsets i offset)
                             (fill (##cdr xs) (##fx+ i 1)
                                   (##fx+ offset (##vector-ref node 2))))
                           (##vector-set! offsets n offset)))
                     (let edges ((i 0))
                       (if (##fx< i n)
                           (begin
                             (if (##not (##eq? (##vector-ref threads i) (##vector-ref owners i)))
                                 (let find ((j 0))
                                   (if (##fx< j n)
                                       (if (##eq? (##vector-ref threads j) (##vector-ref owners i))
                                           (##vector-set! next i j)
                                           (find (##fx+ j 1))))))
                             (edges (##fx+ i 1)))))
                     (macro-make-priority-update
                      (##make-f64vector (##fx+ n 7) (macro-inexact-+0))
                      (##make-vector total #f) threads owners offsets counts next)))))))))

;; A queue may alias any planned thread or an earlier queue. The unified set
;; is acquired once, and only by trylock, so competing plans cannot deadlock by
;; waiting for a lock while retaining a partial set. Storage is already reserved.
(define-prim (##thread-priority-duplicate? work i)
  (##declare (not interrupts-enabled) (not safe))
  (let ((q (##vector-ref (macro-priority-update-queues work) i)))
    (or (##not q)
        (let threads ((j 0))
          (and (##fx< j (##vector-length (macro-priority-update-threads work)))
               (or (##eq? q (##vector-ref (macro-priority-update-threads work) j))
                   (threads (##fx+ j 1)))))
        (let queues ((j 0))
          (and (##fx< j i)
               (or (##eq? q (##vector-ref (macro-priority-update-queues work) j))
                   (queues (##fx+ j 1))))))))

(define-prim (##thread-priority-release! work threads queues answer)
  (##declare (not interrupts-enabled) (not safe))
  (let release-queues ((i (##fx- queues 1)))
    (if (##fx>= i 0)
        (begin
          (if (##not (##thread-priority-duplicate? work i))
              (macro-unlock-btq! (##vector-ref (macro-priority-update-queues work) i)))
          (release-queues (##fx- i 1)))))
  (let release-threads ((i (##fx- threads 1)))
    (if (##fx>= i 0)
        (begin (macro-unlock-thread! (##vector-ref (macro-priority-update-threads work) i))
               (release-threads (##fx- i 1)))))
  (let clear ((i (##fx- (##vector-length (macro-priority-update-queues work)) 1)))
    (if (##fx>= i 0)
        (begin (##vector-set! (macro-priority-update-queues work) i #f)
               (clear (##fx- i 1)))))
  ;; Retained continuations may keep the workspace alive. Retire the graph
  ;; before releasing its claim: snapshots are borrowed roots, not durable
  ;; ownership of every former mutex owner. A resumed attempt must replan.
  (let retire ((i (##fx- (##vector-length (macro-priority-update-threads work)) 1)))
    (if (##fx>= i 0)
        (begin
          (##vector-set! (macro-priority-update-threads work) i #f)
          (##vector-set! (macro-priority-update-owners work) i #f)
          (retire (##fx- i 1)))))
  (macro-unlock-priority-update! work)
  answer)

;; Membership is about frozen logical thread identity, not IEEE equality.
(define-prim (##thread-priority-member? work node)
  (##declare (not interrupts-enabled) (not safe))
  (let ((threads (macro-priority-update-threads work)))
    (let loop ((i 0))
      (and (##fx< i (##vector-length threads))
           (or (##eq? node (##vector-ref threads i))
               (loop (##fx+ i 1)))))))

;; In-order successor under the already-held queue lease. Sentinel parent
;; links are never followed beyond the containing queue. Every loop is a tail
;; loop over the existing tree; it creates no traversal stack or work object.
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

;; A planned waiter is an internal dependency, not an external constant of the
;; inheritance equation. Skip it instead of feeding its old inherited key back
;; into a cycle. The first external waiter is the maximum external queue key.
(define-prim (##thread-priority-external-head work queue)
  (##declare (not interrupts-enabled) (not safe))
  (let loop ((node (macro-btq-leftmost queue)))
    (cond ((##eq? node queue) #f)
          ((##thread-priority-member? work node)
           (loop (##thread-priority-successor node queue)))
          (else node))))

;; Compute the complete least closure before any shared key write. Each thread
;; has at most one owner edge: discovery therefore yields a simple prefix and
;; at most one cycle. Prefix keys are accumulated once. The cycle's least
;; solution is one join of its external constants and the incoming prefix key,
;; assigned once to every cycle member. No iterative convergence is required.
(define-prim (##thread-priority-prepare! work value kind)
  (##declare (not interrupts-enabled) (not safe))
  (let* ((threads (macro-priority-update-threads work))
         (queues (macro-priority-update-queues work))
         (offsets (macro-priority-update-offsets work))
         (scratch (macro-priority-update-floats work))
         (root (macro-thread-floats (##vector-ref threads 0)))
         (n (##vector-length threads)))
    (let copy ((i 0))
      (if (##fx< i 7)
          (begin (##f64vector-set! scratch i (##f64vector-ref root i))
                 (copy (##fx+ i 1)))))
    (cond ((##fx= kind 0)
           (if (##fl= (macro-base-priority scratch) (macro-boosted-priority scratch))
               (macro-boosted-priority-set! scratch value)
               (macro-boosted-priority-set! scratch (##fl+ value (macro-priority-boost scratch))))
           (macro-base-priority-set! scratch value))
          ((##fx= kind 1)
           (macro-priority-boost-set! scratch value)
           (if (##not (##fl= (macro-base-priority scratch) (macro-boosted-priority scratch)))
               (macro-boosted-priority-set! scratch (##fl+ (macro-base-priority scratch) value))))
          ((##fx= kind 2)
           (macro-quantum-used-set! scratch (macro-inexact-+0))
           (macro-boosted-priority-set! scratch (##fl+ (macro-base-priority scratch) (macro-priority-boost scratch))))
          ((##fx= kind 3)
           (macro-quantum-used-set! scratch (macro-inexact-+0))
           (macro-boosted-priority-set! scratch (macro-base-priority scratch))))
    (let constants ((i 0))
      (if (##fx< i n)
          (let ((key (##fx+ i 7))
                (offset (##vector-ref offsets i)))
            (if (##fx= i 0)
                (macro-priority-key-set! scratch key (macro-boosted-priority scratch))
                (macro-priority-key-set! scratch key
                 (macro-thread-boosted-priority (##vector-ref threads i))))
            (let maximum ((j (##fx+ offset 2)))
              (if (##fx< j (##fx+ offset (##vector-ref (macro-priority-update-counts work) i)))
                  (let ((head (##thread-priority-external-head work (##vector-ref queues j))))
                    (if (and head (##fl< (##f64vector-ref scratch key) (macro-thread-effective-priority head)))
                        (##f64vector-set! scratch key (macro-thread-effective-priority head)))
                    (maximum (##fx+ j 1)))))
            (constants (##fx+ i 1)))))
    (let* ((cycle (##vector-ref (macro-priority-update-next work) (##fx- n 1)))
           (end (if (##fx< cycle 0) n cycle)))
      (let prefix ((i 0))
        (if (##fx< i end)
            (begin
              (if (and (##fx> i 0)
                       (##fl< (##f64vector-ref scratch (##fx+ i 7))
                              (##f64vector-ref scratch (##fx+ i 6))))
                  (##f64vector-set! scratch (##fx+ i 7) (##f64vector-ref scratch (##fx+ i 6))))
              (prefix (##fx+ i 1)))))
      (if (##fx>= cycle 0)
          (begin
            (if (##fx> cycle 0)
                (##f64vector-set! scratch 6 (##f64vector-ref scratch (##fx+ cycle 6)))
                (##f64vector-set! scratch 6 -inf.0))
            (let maximum ((i cycle))
              (if (##fx< i n)
                  (begin
                    (if (##fl< (##f64vector-ref scratch 6) (##f64vector-ref scratch (##fx+ i 7)))
                        (##f64vector-set! scratch 6 (##f64vector-ref scratch (##fx+ i 7))))
                    (maximum (##fx+ i 1)))))
            (let assign ((i cycle))
              (if (##fx< i n)
                  (begin
                    (##f64vector-set! scratch (##fx+ i 7) (##f64vector-ref scratch 6))
                    (assign (##fx+ i 1))))))))))

;; Publish one already-solved key. Every owner is visited once, independent of
;; whether an IEEE public payload is self-equal or a cycle loses priority.
(define-prim (##thread-priority-apply! work index)
  (##declare (not interrupts-enabled) (not safe))
  (let* ((thread (##vector-ref (macro-priority-update-threads work) index))
         (queues (macro-priority-update-queues work))
         (offset (##vector-ref (macro-priority-update-offsets work) index))
         (floats (macro-thread-floats thread))
         (scratch (macro-priority-update-floats work))
         (changed? (##not (##fl= (macro-effective-priority floats)
                                (##f64vector-ref scratch (##fx+ index 7))))))
    (if (##fx= index 0)
        (begin
          (macro-base-priority-set! floats (macro-base-priority scratch))
          (macro-priority-boost-set! floats (macro-priority-boost scratch))
          (macro-quantum-used-set! floats (macro-quantum-used scratch))
          (macro-boosted-priority-set! floats (macro-boosted-priority scratch))))
    (macro-effective-priority-set! floats (##f64vector-ref scratch (##fx+ index 7)))
    (if changed?
        (begin
          (if (##vector-ref queues (##fx+ offset 1)) (##toq-reposition! thread))
          (if (##vector-ref queues offset) (##btq-reposition! thread))))))

;; Validate the entire source graph and reserve all physical mutation leases
;; before the first key store. Every failure releases without shared mutation.
(define-prim (##thread-priority-try! value kind work)
  (##declare (not interrupts-enabled) (not safe))
  (if (##not (macro-trylock-priority-update! work))
      #f
      (let* ((threads (macro-priority-update-threads work))
             (queues (macro-priority-update-queues work))
             (offsets (macro-priority-update-offsets work))
             (n (##vector-length threads))
             (size (##vector-length queues)))
        (if (##not (##vector-ref threads 0))
            (begin (macro-unlock-priority-update! work) #f)
            (let acquire-threads ((i 0))
          (cond ((##fx< i n)
                 (let ((thread (##vector-ref threads i)))
                   (if (macro-trylock-thread! thread)
                       (if (macro-initialized-thread? thread)
                           (acquire-threads (##fx+ i 1))
                           (##thread-priority-release! work (##fx+ i 1) 0 #f))
                       (##thread-priority-release! work i 0 #f))))
                (else
                 (let fill ((i 0))
                   (if (##fx< i n)
                       (let* ((thread (##vector-ref threads i))
                              (offset (##vector-ref offsets i))
                              (limit (##vector-ref offsets (##fx+ i 1))))
                         (##vector-set! queues offset (macro-thread-btq-container thread))
                         (##vector-set! queues (##fx+ offset 1) (macro-thread-toq-container thread))
                         (let owned ((q (macro-btq-deq-next thread)) (j (##fx+ offset 2)))
                           (cond ((##eq? q thread)
                                  (##vector-set! (macro-priority-update-counts work) i (##fx- j offset))
                                  (fill (##fx+ i 1)))
                                 ((##fx= j limit) (##thread-priority-release! work n 0 #f))
                                 (else (##vector-set! queues j q)
                                       (owned (macro-btq-deq-next q) (##fx+ j 1))))))
                       (let acquire-queues ((i 0))
                         (cond ((##fx< i size)
                                (if (or (##thread-priority-duplicate? work i)
                                        (macro-trylock-btq! (##vector-ref queues i)))
                                    (acquire-queues (##fx+ i 1))
                                    (##thread-priority-release! work n i #f)))
                               (else
                                (let validate ((i 0))
                                  (if (##fx< i n)
                                      (let ((btq (##vector-ref queues (##vector-ref offsets i))))
                                        (if (##eq? (and btq (macro-btq-owner btq))
                                                   (##vector-ref (macro-priority-update-owners work) i))
                                            (validate (##fx+ i 1))
                                            (##thread-priority-release! work n size #f)))
                                      (begin
                                        (##thread-priority-prepare! work value kind)
                                        (let commit ((i 0))
                                          (if (##fx< i n)
                                              (begin (##thread-priority-apply! work i)
                                                     (commit (##fx+ i 1)))
                                              (##thread-priority-release! work n size #t))))))))))))))))))

(define-prim (##thread-priority-update! thread value kind)
  (##declare (not interrupts-enabled))
  (let retry ()
    (let ((work (##thread-priority-plan thread value kind)))
      (##service-interrupts!)
      (if (##thread-priority-try! value kind work)
          (macro-thread-reschedule-if-needed!)
          (retry)))))


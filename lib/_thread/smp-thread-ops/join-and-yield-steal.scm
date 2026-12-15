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


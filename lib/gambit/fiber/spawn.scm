;;;============================================================================

;;; File: "spawn.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Resource Cleanup, Direct O(1) Fiber Spawn, Fused Yield & One-Shot Return

;;;----------------------------------------------------------------------------
;;; Continuation-Safe Resource Cleanup, Direct O(1) Fiber Spawn & Fused Yield

;; Shared cold escaping exception-handler body for `with-finally` and
;; `%with-finally-1`: unwinds deeper dynamic-wind frames in strict LIFO order,
;; pops any active unwind-guard frame, executes cleanup strictly once, and
;; delegates to `cur-eh`.
(define (%fiber-finally-eh-invoke! cur-eh entry-dw done-box gf cleanup arg exc)
  (let ((cur-dw (macro-denv-dynwind (macro-thread-denv (macro-current-thread)))))
    (if (and (not (eq? cur-dw entry-dw))
             (fx> (macro-dynwind-level cur-dw) (macro-dynwind-level entry-dw)))
        (%mc-unwind-dw-to!
         cur-dw
         entry-dw
         (lambda ()
           (let ((eh-tc (%get-tc)))
             (if eh-tc (%tc-rewind-escape-set-fast! eh-tc #f)))
           (if gf (%mc-pop-guard-fast! gf))
           (if (not (car done-box))
               (begin
                 (set-car! done-box #t)
                 (if arg (cleanup arg) (cleanup))))
           (macro-dynamic-bind exception-handler cur-eh (lambda () (cur-eh exc)))))
        (begin
          (let ((eh-tc (%get-tc)))
            (if eh-tc (%tc-rewind-escape-set-fast! eh-tc #f)))
          (if gf (%mc-pop-guard-fast! gf))
          (if (not (car done-box))
              (begin
                (set-car! done-box #t)
                (if arg (cleanup arg) (cleanup))))
          (macro-dynamic-bind exception-handler cur-eh (lambda () (cur-eh exc)))))))

(define (%make-fiber-finally-eh0 cur-eh entry-dw done-box finally-thunk)
  (lambda (exc)
    (%fiber-finally-eh-invoke! cur-eh entry-dw done-box #f finally-thunk #f exc)))

(define (%make-fiber-finally-eh1 cur-eh entry-dw done-box cleanup-proc cleanup-arg)
  (lambda (exc)
    (%fiber-finally-eh-invoke! cur-eh entry-dw done-box #f cleanup-proc cleanup-arg exc)))

(define (%make-fiber-finally-eh0-gf cur-eh entry-dw done-box gf finally-thunk)
  (lambda (exc)
    (%fiber-finally-eh-invoke! cur-eh entry-dw done-box gf finally-thunk #f exc)))

(define (%make-fiber-finally-eh1-gf cur-eh entry-dw done-box gf cleanup-proc cleanup-arg)
  (lambda (exc)
    (%fiber-finally-eh-invoke! cur-eh entry-dw done-box gf cleanup-proc cleanup-arg exc)))

(define %fiber-finally-eh0-code
  (let ((eh (let () (declare (inlining-limit 0)) (%make-fiber-finally-eh0 #f #f #f #f))))
    (let ((code (and (##closure? eh) (##closure-code eh))))
      (%mc-register-escaping-eh-code! code)
      code)))

(define %fiber-finally-eh1-code
  (let ((eh (let () (declare (inlining-limit 0)) (%make-fiber-finally-eh1 #f #f #f #f #f))))
    (let ((code (and (##closure? eh) (##closure-code eh))))
      (%mc-register-escaping-eh-code! code)
      code)))

(define %fiber-finally-eh0-gf-code
  (let ((eh (let () (declare (inlining-limit 0)) (%make-fiber-finally-eh0-gf #f #f #f #f #f))))
    (let ((code (and (##closure? eh) (##closure-code eh))))
      (%mc-register-escaping-eh-code! code)
      code)))

(define %fiber-finally-eh1-gf-code
  (let ((eh (let () (declare (inlining-limit 0)) (%make-fiber-finally-eh1-gf #f #f #f #f #f #f))))
    (let ((code (and (##closure? eh) (##closure-code eh))))
      (%mc-register-escaping-eh-code! code)
      code)))

;; Continuation-safe resource cleanup: guarantees finally-thunk runs strictly
;; once on normal return (including multiple values), escaping exception/nursery
;; abort, or non-local prompt/call1cc unwind, preserves continuable exceptions
;; (with-exception-handler returning a value without premature cleanup), and
;; never fires during fiber-yield, channel park/resume, or algebraic effect
;; perform/resume suspension (zero continuation-capture & zero dynamic-wind on
;; the normal execution path).
(define (with-finally thunk finally-thunk)
  (if (not (procedure? thunk))
      (error "with-finally: expected thunk" thunk))
  (if (not (procedure? finally-thunk))
      (error "with-finally: expected finally-thunk" finally-thunk))
  (let* ((tc (%get-tc))
         (cur-denv (macro-thread-denv (##current-thread)))
         (cur-eh (##cdr (macro-denv-exception-handler cur-denv))))
    (cond
      ((and tc
            (%fiber-eh-trampoline-fast? tc cur-eh)
            (%fiber-escaping-eh-fast? (%fiber-eh-trampoline-prev-fast cur-eh)))
       (let* ((done-box (cons #f #f))
              (gf (%make-unwind-guard-frame-fast
                   tc
                   (lambda (phase)
                     (if (and (eq? phase 'unwind) (not (car done-box)))
                         (begin
                           (set-car! done-box #t)
                           (finally-thunk)))))))
         (%tc-mc-set-fast! tc (cons gf (%tc-mc-fast tc)))
         (let ((res (thunk)))
           (%mc-pop-guard-fast! gf)
           (if (not (car done-box))
               (begin
                 (set-car! done-box #t)
                 (finally-thunk)))
           res)))
      ((%fiber-escaping-eh-fast? cur-eh)
       (let* ((done-box (cons #f #f))
              (entry-dw (macro-denv-dynwind cur-denv))
              (gf (if tc
                      (let ((g (%make-unwind-guard-frame-fast
                                tc
                                (lambda (phase)
                                  (if (and (eq? phase 'unwind) (not (car done-box)))
                                      (begin
                                        (set-car! done-box #t)
                                        (finally-thunk)))))))
                        (%tc-mc-set-fast! tc (cons g (%tc-mc-fast tc)))
                        g)
                      #f))
              (eh (if gf
                      (let ()
                        (declare (inlining-limit 0))
                        (%make-fiber-finally-eh0-gf cur-eh entry-dw done-box gf finally-thunk))
                      (let ()
                        (declare (inlining-limit 0))
                        (%make-fiber-finally-eh0 cur-eh entry-dw done-box finally-thunk))))
              (res (##dynamic-env-bind
                    (macro-denv-set cur-denv exception-handler eh)
                    thunk)))
         (if gf (%mc-pop-guard-fast! gf))
         (if (not (car done-box))
             (begin
               (set-car! done-box #t)
               (finally-thunk)))
         res))
      (else
       (let* ((done-box (cons #f #f))
              (in-eh? #f)
              (suspended? #f)
              (guard-frame
               (if tc
                   (let ((gf (%make-unwind-guard-frame-fast
                              tc
                              (lambda (phase)
                                (cond
                                  ((eq? phase 'unwind)
                                   (if (and (not in-eh?) (not (car done-box)))
                                       (begin
                                         (set-car! done-box #t)
                                         (finally-thunk))))
                                  ((eq? phase 'suspend)
                                   (set! suspended? #t))
                                  ((eq? phase 'restore)
                                   (set! suspended? #f)))))))
                     (%tc-mc-set-fast! tc (cons gf (%tc-mc-fast tc)))
                     gf)
                   #f))
              (res (##dynamic-env-bind
                    (macro-denv-set
                     cur-denv
                     exception-handler
                     (lambda (exc)
                       (if (and guard-frame (%mc-trampoline-escaping? cur-eh))
                           (cur-eh exc)
                           (let ((returned? #f)
                                 (prev-in-eh? in-eh?)
                                 (eh-tc (%get-tc)))
                             (if eh-tc (%tc-rewind-escape-set-fast! eh-tc #f))
                             (set! in-eh? #t)
                             (dynamic-wind
                              (lambda () #!void)
                              (lambda ()
                                (let ((r (macro-dynamic-bind
                                          exception-handler
                                          cur-eh
                                          (lambda () (cur-eh exc)))))
                                  (set! returned? #t)
                                  r))
                              (lambda ()
                                (set! in-eh? prev-in-eh?)
                                (let ((cur-tc (%get-tc)))
                                  (if (and (not returned?)
                                           (not suspended?)
                                           (not (%tc-rewind-suspending? cur-tc)))
                                      (begin
                                        (if guard-frame (%mc-pop-guard-fast! guard-frame))
                                        (if (not (car done-box))
                                            (begin
                                              (set-car! done-box #t)
                                              (finally-thunk))))))))))))
                    thunk)))
         (if guard-frame (%mc-pop-guard-fast! guard-frame))
         (if (not (car done-box))
             (begin
               (set-car! done-box #t)
               (finally-thunk)))
         res)))))

;; Specialized zero-closure 1-argument resource cleanup used by
;; `with-fiber-mutex`, `with-fiber-semaphore` (count=1), and `with-fiber-*-lock`.
;; `cleanup-arg` MUST be truthy (a lock/semaphore structure).
(define (%with-finally-1 thunk cleanup-proc cleanup-arg)
  (let* ((tc (%get-tc))
         (cur-denv (macro-thread-denv (##current-thread)))
         (cur-eh (##cdr (macro-denv-exception-handler cur-denv))))
    (cond
      ((and tc
            (%fiber-eh-trampoline-fast? tc cur-eh)
            (%fiber-escaping-eh-fast? (%fiber-eh-trampoline-prev-fast cur-eh)))
       (let* ((done-box (cons #f #f))
              (gf (%make-unwind-guard-frame-fast
                   tc
                   (lambda (phase)
                     (if (and (eq? phase 'unwind) (not (car done-box)))
                         (begin
                           (set-car! done-box #t)
                           (cleanup-proc cleanup-arg)))))))
         (%tc-mc-set-fast! tc (cons gf (%tc-mc-fast tc)))
         (let ((res (thunk)))
           (%mc-pop-guard-fast! gf)
           (if (not (car done-box))
               (begin
                 (set-car! done-box #t)
                 (cleanup-proc cleanup-arg)))
           res)))
      ((%fiber-escaping-eh-fast? cur-eh)
       (let* ((done-box (cons #f #f))
              (entry-dw (macro-denv-dynwind cur-denv))
              (gf (if tc
                      (let ((g (%make-unwind-guard-frame-fast
                                tc
                                (lambda (phase)
                                  (if (and (eq? phase 'unwind) (not (car done-box)))
                                      (begin
                                        (set-car! done-box #t)
                                        (cleanup-proc cleanup-arg)))))))
                        (%tc-mc-set-fast! tc (cons g (%tc-mc-fast tc)))
                        g)
                      #f))
              (eh (if gf
                      (let ()
                        (declare (inlining-limit 0))
                        (%make-fiber-finally-eh1-gf cur-eh entry-dw done-box gf cleanup-proc cleanup-arg))
                      (let ()
                        (declare (inlining-limit 0))
                        (%make-fiber-finally-eh1 cur-eh entry-dw done-box cleanup-proc cleanup-arg))))
              (res (##dynamic-env-bind
                    (macro-denv-set cur-denv exception-handler eh)
                    thunk)))
         (if gf (%mc-pop-guard-fast! gf))
         (if (not (car done-box))
             (begin
               (set-car! done-box #t)
               (cleanup-proc cleanup-arg)))
         res))
      (else
       (with-finally thunk (lambda () (cleanup-proc cleanup-arg)))))))

(define (fiber-worker-count)
  (%sched-num-workers (%wctx-sched (%current-wctx))))

;; Single-C-block fused yield: pop %fiber-k from private freelist, push to local
;; runqueue with release tail, and immediately claim next runnable task from
;; LIFO or CAS(dq.head).
;; Returns:
;;   %fiber-k / task : next runnable task already popped
;;   1               : yielded fk pushed; caller dispatches via %sched-switch-next!
;;   2               : fk-pool empty or dq full; caller uses slow path
(define (%yield-push-and-pop-c! ctx raw-k)
  (##declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "do {
     ___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___fk = ___ctx_f[10];
     if (___fk == ___FAL ||
         fiber_fk_pool_flush_if_mature(___ps, ___ARG1, ___ctx_f, ___BODY_AS(___fk, ___tSTRUCTURE))) {
       ___RESULT = ___FIX(2);
     } else {
       ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
       ___SCMOBJ ___buf = ___dq_f[1];
       ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
       ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
       ___WORD ___t = ___INT(___atomic_word_load(___tail_p, 0));
       ___WORD ___h = ___INT(___atomic_word_load(___head_p, 1));
       if (___t - ___h >= 4096) {
         ___RESULT = ___FIX(2);
       } else {
         ___WORD *___fk_f = ___BODY_AS(___fk, ___tSTRUCTURE);
         ___SCMOBJ ___fk_type = ___fk_f[0];
         ___WORD ___ticks = ___INT(___ctx_f[8]);
         /* Never publish raw-k to deque while still on raw-k's stack unless
          * an inline zero-hop %fiber-k switch is eligible with stack headroom. */
         ___WORD *___sch0 = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
         if (fiber_tick_needs_sched(___ctx_f, ___sch0, ___ticks, 1)) {
           ___RESULT = ___FIX(2);
           break;
         }
         if (!___ps->context || !___ps->context->stack_break || !___ps->mem.alloc_stack_limit_ ||
             ___ps->context->stack_break <= ___ps->mem.alloc_stack_limit_ + 768) {
           ___RESULT = ___FIX(2);
           break;
         }
         ___SCMOBJ ___lifo0 = ___ctx_f[6];
         ___WORD ___str0 = ___INT(___ctx_f[7]);
         if (___lifo0 != ___FAL && ___str0 < 8) {
           if (!___STRUCTUREP(___lifo0)) {
             ___RESULT = ___FIX(2);
             break;
           }
           ___WORD *___lf0 = ___BODY_AS(___lifo0, ___tSTRUCTURE);
           if (___lf0[0] != ___fk_type || ___lf0[2] != ___FAL) {
             ___RESULT = ___FIX(2);
             break;
           }
         } else {
           ___WORD *___sch_ib = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
           int ___wid_ib = (int)___INT(___ctx_f[2]);
           if (___sch_ib[11] != ___FAL && ___wid_ib < FIBER_MAX_DIRECT_WORKERS) {
             fiber_os_parker_t *___pp_ib = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___sch_ib[11], ___tU64VECTOR)))[0];
             if (___pp_ib && __atomic_load_n(&___pp_ib->workers[___wid_ib].inbox_count, __ATOMIC_ACQUIRE) > 0) {
               ___RESULT = ___FIX(2);
               break;
             }
           }
           if (___h >= ___t) {
             /* No other local work: fast in-place self-rewind without publishing raw-k!
              * Avoids unnecessary dq publication, sched-k graft, and stack growth when a
              * carrier has only one yielding fiber (e.g. open-loop pacing loops). */
             ___ctx_f[8] = ___FIX(___ticks + 1);
             {
               ___WORD ___ra;
               ___WORD *___new_fp;
               if (___EXT(___try_return_oneshot_fiber_cont)(___ps, ___ARG2, &___ra, &___new_fp)) {
                 ___SET_FP(___new_fp)
                 ___SET_R1(___VOID)
#if ___NB_GVM_REGS > 2
                 ___SET_R2(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 3
                 ___SET_R3(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 4
                 ___SET_R4(___FIX(0L))
#endif
                 ___JUMPEXTPRM(___NOTHING, ___ra)
               }
             }
             ___RESULT = ___FIX(2);
             break;
           }
           ___SCMOBJ ___peek = ___gc_atomic_slot_load(___BODY_AS(___buf, ___tVECTOR) + (___h & 4095), 1);
           if (!___STRUCTUREP(___peek)) {
             ___RESULT = ___FIX(2);
             break;
           }
           ___WORD *___pf0 = ___BODY_AS(___peek, ___tSTRUCTURE);
           if (___pf0[0] != ___fk_type || ___pf0[2] != ___FAL) {
             ___RESULT = ___FIX(2);
             break;
           }
         }
         /* Defer ctx.fk_pool pop across push+pop so direct switch uses single-barrier pool swap */
         ___SCMOBJ ___pool_nxt = ___fk_f[4];
         ___WORD ___saved_plen = ___INT(___ctx_f[11]);
         int ___satb = (___ps->mem.satb_active_ != 0);
         if (___EXPECT_FALSE(___satb)) {
           ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[1], ___ARG2);
           ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[2], ___FAL);
           ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[3], ___VOID);
           ___GC_WRITE_BARRIER(___ps, ___fk, &___fk_f[4], ___FAL);
         }
         ___WORD_STORE_RELAXED(&___fk_f[1], ___ARG2);
         ___WORD_STORE_RELAXED(&___fk_f[2], ___FAL);
         ___WORD_STORE_RELAXED(&___fk_f[3], ___VOID);
         ___WORD_STORE_RELAXED(&___fk_f[4], ___FAL);
         ___fk_f[6] = ___ctx_f[2];
         /* Push fk onto local runqueue (with nbuf = #f) and release tail */
         ___SCMOBJ ___nbuf = ___dq_f[4];
         ___WORD *___buf_p  = ___BODY_AS(___buf, ___tVECTOR);
         ___WORD *___nbuf_p = ___BODY_AS(___nbuf, ___tVECTOR);
         ___WORD ___pidx = ___t & 4095;
         ___WORD *___pslot  = ___buf_p + ___pidx;
         ___WORD *___pnslot = ___nbuf_p + ___pidx;
         ___GC_WRITE_BARRIER(___ps, ___buf, ___pslot, ___fk);
         ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___pslot), ___CAST(___WORD, ___fk), 0);
         if (___EXPECT_FALSE(___satb)) {
           ___GC_WRITE_BARRIER(___ps, ___nbuf, ___pnslot, ___FAL);
         }
         ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___pnslot), ___CAST(___WORD, ___FAL), 0);
         ___atomic_word_store(___tail_p, ___FIX(___t + 1), 2);
         /* Tick-gate already verified before publishing raw-k; claim next runnable task directly. */
         ___WORD *___sch_f = ___sch0;
         {
           ___SCMOBJ ___next_task = ___FIX(1);
           ___SCMOBJ ___lifo = ___ctx_f[6];
           ___WORD ___streak = ___INT(___ctx_f[7]);
           if (___lifo != ___FAL && ___streak < 8) {
             ___SCMOBJ ___lifo_n = ___ctx_f[15];
             ___ctx_f[8] = ___FIX(___ticks + 1);
             if (___EXPECT_FALSE(___satb)) {
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___FAL);
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[15], ___FAL);
             }
             ___WORD_STORE_RELAXED(&___ctx_f[6], ___FAL);
             ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
             if (___ctx_f[16] != ___lifo_n) {
               if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___lifo_n)) {
                 ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___lifo_n);
               }
               ___WORD_STORE_RELAXED(&___ctx_f[16], ___lifo_n);
             }
             ___ctx_f[7] = ___FIX(___streak + 1);
             ___next_task = ___lifo;
           } else {
             ___SCMOBJ ___picked_n = ___FAL;
             /* Drain local affinity inbox before dq so I/O wakeups never starve behind yield loops */
             if (___sch_f[11] != ___FAL) {
               fiber_os_parker_t *___pp = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___sch_f[11], ___tU64VECTOR)))[0];
               int ___wid = (int)___INT(___ctx_f[2]);
               if (___pp != NULL && ___wid >= 0 && ___wid < FIBER_MAX_DIRECT_WORKERS &&
                   __atomic_load_n(&___pp->workers[___wid].inbox_count, __ATOMIC_ACQUIRE) > 0) {
                 ___SCMOBJ ___ib = fiber_inbox_try_pop(___ps, ___sch_f[31], ___pp, ___wid);
                 if (___ib != ___FAL) {
                   ___ctx_f[8] = ___FIX(___ticks + 1);
                   ___ctx_f[7] = ___FIX(0);
                   ___next_task = ___ib;
                 }
               }
             }
             if (___next_task == ___FIX(1)) {
               ___WORD ___nt = ___t + 1;
               int ___tries;
               for (___tries = 0; ___tries < 16; ___tries++) {
                 ___WORD ___ch = ___INT(___atomic_word_load(___head_p, 1));
                 if (___ch >= ___nt) break;
                 ___WORD ___cidx = ___ch & 4095;
                 ___WORD *___s  = ___buf_p + ___cidx;
                 ___WORD *___ns = ___nbuf_p + ___cidx;
                 ___SCMOBJ ___item = ___gc_atomic_slot_load(___s, 1);
                 ___SCMOBJ ___item_n = ___gc_atomic_slot_load(___ns, 1);
                 if (___atomic_word_cas(___head_p, ___FIX(___ch), ___FIX(___ch + 1), 3) == ___FIX(___ch)) {
                   if (___EXPECT_FALSE(___satb)) {
                     ___GC_WRITE_BARRIER(___ps, ___buf, ___s, ___FAL);
                     ___GC_WRITE_BARRIER(___ps, ___nbuf, ___ns, ___FAL);
                   }
                   ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___FAL), 0);
                   ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___ns), ___CAST(___WORD, ___FAL), 0);
                   ___ctx_f[8] = ___FIX(___ticks + 1);
                   ___ctx_f[7] = ___FIX(0);
                   ___next_task = ___item;
                   ___picked_n = ___item_n;
                   break;
                 }
               }
             }
             if (___ctx_f[16] != ___picked_n) {
               if (___EXPECT_FALSE(___satb) || ___MEM_ALLOCATED(___picked_n)) {
                 ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___picked_n);
               }
               ___WORD_STORE_RELAXED(&___ctx_f[16], ___picked_n);
             }
           }
           /* Direct zero-hop switch with fused single-barrier pool swap; wake
            * an idle sleeper when local deque holds surplus work so peers steal. */
           if ((___ticks & 15) == 15 && ___t > ___h && ___sch_f[11] != ___FAL) {
             fiber_os_parker_t *___ppw = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___sch_f[11], ___tU64VECTOR)))[0];
             ___VOLATILE ___WORD *___srch_pw = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch_f[9], ___tVECTOR));
             if (fiber_parker_io_armed(___ppw)) {
               fiber_io_wake_sleeper_elastic(___ppw, ___srch_pw, (int)___INT(___sch_f[12]), (int)___INT(___sch_f[1]), ___t - ___h);
             } else {
               fiber_parker_wake_one_ptr(___ppw, ___srch_pw);
             }
           }
           int ___pool_committed = 0;
           if (___STRUCTUREP(___next_task)) {
             ___WORD *___nf = ___BODY_AS(___next_task, ___tSTRUCTURE);
             if (___nf[0] == ___fk_type && ___nf[2] == ___FAL) {
               ___pool_committed = 1;
               FIBER_FK_SWAP_POOL_AND_TRY_ONESHOT_RETURN(___ps, ___ARG1, ___ctx_f, ___next_task, ___nf, ___pool_nxt, ___saved_plen - 1);
             }
           }
           if (!___pool_committed) {
             ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[10], ___pool_nxt);
             ___WORD_STORE_RELAXED(&___ctx_f[10], ___pool_nxt);
             ___ctx_f[11] = ___FIX(___saved_plen - 1);
           }
           ___RESULT = ___next_task;
         }
       }
     }
    } while (0);"
    ctx raw-k)
   2))

(define (%yield-slow! ctx raw-k tc)
  (let ((fk (%alloc-fk! ctx raw-k tc #!void)))
    (%sched-push-dq! ctx fk)
    (%sched-switch-next! ctx)))

;; Direct linear one-shot fiber continuation return with zero-copy in-place
;; rewind or full-span reclamation. Falls back to ##continuation-return-no-winding
;; whenever concurrent SATB marking is active, denv changed, or the span is
;; aliased / heap-promoted / > 4 KiB.
(define (%return-oneshot! cont val)
  (##declare (not interrupts-enabled))
  (macro-if-c-compiled
   (if (##c-code
        "___SCMOBJ ___cont = ___ARG1;
         ___SCMOBJ ___val = ___ARG2;
         ___WORD ___ra;
         ___WORD *___new_fp;
         if (___EXT(___try_return_oneshot_fiber_cont)(___ps, ___cont, &___ra, &___new_fp)) {
           ___SET_FP(___new_fp)
           ___SET_R1(___val)
#if ___NB_GVM_REGS > 2
           ___SET_R2(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 3
           ___SET_R3(___FIX(0L))
#endif
#if ___NB_GVM_REGS > 4
           ___SET_R4(___FIX(0L))
#endif
           ___JUMPEXTPRM(___NOTHING, ___ra)
         }
         ___RESULT = ___FAL;"
        cont val)
       (##void)
       (##continuation-return-no-winding cont val))
   (##continuation-return-no-winding cont val)))

(define (%yield-fast-dispatch! ctx raw-k)
  (##declare (not interrupts-enabled))
  (let ((res (%yield-push-and-pop-c! ctx raw-k)))
    (cond
      ((fixnum? res)
       (if (fx= res 1)
           (##continuation-graft-no-winding (%wctx-sched-k ctx) %sched-switch-next! ctx)
           (##continuation-graft-no-winding (%wctx-sched-k ctx) %yield-slow! ctx raw-k #f)))
      (else
       (##continuation-graft-no-winding
        (%wctx-sched-k ctx) %worker-run-task ctx res (%wctx-picked-n ctx))))))

;; Zero-closure multi-arg continuation receiver for fiber-yield.
(define (%yield-cont! raw-k)
  (let ((ctx (%carrier-wctx))
        (tc (%get-tc)))
    (if tc
        (begin
          (%set-tc! #f)
          (##continuation-graft-no-winding (%wctx-sched-k ctx) %yield-slow! ctx raw-k tc))
        (%yield-fast-dispatch! ctx raw-k))))

(define (fiber-yield)
  (let ((ctx (%carrier-wctx)))
    (if (not (%worker-ctx? ctx))
        (%outside-run-fibers-error!)
        (if (macro-if-c-compiled
             (##c-code
              "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
               ___SCMOBJ ___out = ___FAL;
               if (___ARG2 == ___FAL && ___ctx_f[6] == ___FAL) {
                 ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
                 ___WORD ___h = ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR)), 1));
                 ___WORD ___t = ___INT(___atomic_word_load(___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR)), 0));
                 if (___h >= ___t) {
                   ___WORD ___ticks = ___INT(___ctx_f[8]);
                   ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
                   int ___wid = (int)___INT(___ctx_f[2]);
                   fiber_os_parker_t *___pp = (___sch_f[11] != ___FAL)
                     ? (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___sch_f[11], ___tU64VECTOR)))[0] : NULL;
                   int ___has_ib = (___pp && ___wid < FIBER_MAX_DIRECT_WORKERS &&
                                    __atomic_load_n(&___pp->workers[___wid].inbox_count, __ATOMIC_ACQUIRE) > 0);
                   if (!___has_ib && !fiber_tick_needs_sched(___ctx_f, ___sch_f, ___ticks, 1)) {
                     ___ctx_f[8] = ___FIX(___ticks + 1);
#if defined(__aarch64__)
                     for (int ___p = 0; ___p < 4; ___p++) __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
                     for (int ___p = 0; ___p < 4; ___p++) __asm__ __volatile__(\"pause\");
#endif
                     ___out = ___TRU;
                   }
                 }
               }
               ___RESULT = ___out;"
              ctx (%get-tc))
             #f)
            #!void
            (##continuation-capture %yield-cont!)))))

;; Single-C-block fused zero-cons fiber-spawn with pre-reserved +32 nursery credits:
;; - Consumes 1 pre-reserved credit (0 atomics!) when ctx.nursery-cur == n && credit >= 1.
;; - Otherwise refills +32 via a linearizable non-zero CAS (cur > 0 -> cur + 32),
;;   failing closed (returns 2) once n.active reaches the absorbing 0 state so no
;;   concurrent external spawn can ever resurrect a torn-down nursery (returns 1 if
;;   switching away from a different nursery with un-flushed credit).
;; - Publishes (thunk, n) into private (lifo, lifo-n) and evicts any prior occupant
;;   to the flat dual-array (buf, nbuf) runqueue with release tail (0 heap pairs!).
;; Returns:
;;   #f       : pushed cleanly
;;   1        : must flush different ctx.nursery-cur credit before spawning into n
;;   2        : nursery already closed (n.active == 0)
;;   prev-obj : local 4096-slot runqueue full; caller spills (prev-obj, ctx.picked-n) to global-q
(define (%fiber-spawn-push-c! ctx thunk n)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     int ___status = 0;
     if (___ARG3 != ___FAL) {
       ___SCMOBJ ___cur_n = ___ctx_f[13];
       ___WORD ___cred = ___INT(___ctx_f[14]);
       if (___cur_n == ___ARG3 && ___cred >= 1) {
         ___ctx_f[14] = ___FIX(___cred - 1);
       } else if (___cur_n != ___FAL && ___cur_n != ___ARG3 && ___cred > 0) {
         ___status = 1;
       } else {
         ___WORD *___n_f = ___BODY_AS(___ARG3, ___tSTRUCTURE);
         ___VOLATILE ___WORD *___canc_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___n_f[8], ___tVECTOR));
         if (___INT(___atomic_word_load(___canc_p, 1)) == 2) {
           ___status = 2;
         } else {
           ___VOLATILE ___WORD *___act_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___n_f[2], ___tVECTOR));
           for (;;) {
             ___WORD ___cur = ___INT(___atomic_word_load(___act_p, 1));
             if (___cur <= 0) {
               ___status = 2;
               break;
             }
             if (___atomic_word_cas(___act_p, ___FIX(___cur), ___FIX(___cur + 32), 3) == ___FIX(___cur)) {
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[13], ___ARG3);
               ___WORD_STORE_RELAXED(&___ctx_f[13], ___ARG3);
               ___ctx_f[14] = ___FIX(31);
               break;
             }
           }
         }
       }
     }
     if (___status != 0) {
       ___RESULT = ___FIX(___status);
     } else {
       ___VOLATILE ___WORD *___sp_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ctx_f[4], ___tVECTOR));
       ___WORD ___cur_sp = ___INT(___WORD_LOAD_RELAXED(___CAST(___WORD*, ___sp_p)));
       ___atomic_word_store(___sp_p, ___FIX(___cur_sp + 1), 0);
       ___SCMOBJ ___prev   = ___ctx_f[6];
       ___SCMOBJ ___prev_n = ___ctx_f[15];
       int ___satb = (___ps->mem.satb_active_ != 0);
       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___ARG2);
       ___WORD_STORE_RELAXED(&___ctx_f[6], ___ARG2);
       if (___prev_n != ___ARG3) {
         if (___EXPECT_FALSE(___satb) || ___ARG3 != ___FAL) {
           ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[15], ___ARG3);
         }
         ___WORD_STORE_RELAXED(&___ctx_f[15], ___ARG3);
       }
       if (___prev == ___FAL) {
         ___RESULT = ___FAL;
       } else {
         ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
         ___SCMOBJ ___buf  = ___dq_f[1];
         ___SCMOBJ ___nbuf = ___dq_f[4];
         ___VOLATILE ___WORD *___head_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
         ___VOLATILE ___WORD *___tail_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
         ___WORD ___t = ___INT(___atomic_word_load(___tail_p, 0));
         ___WORD ___h = ___INT(___atomic_word_load(___head_p, 1));
         if (___t - ___h >= 4096) {
           if (___ctx_f[16] != ___prev_n) {
             if (___EXPECT_FALSE(___satb) || ___prev_n != ___FAL) {
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___prev_n);
             }
             ___WORD_STORE_RELAXED(&___ctx_f[16], ___prev_n);
           }
           ___RESULT = ___prev;
         } else {
           ___WORD ___idx = ___t & 4095;
           ___WORD *___s  = ___BODY_AS(___buf, ___tVECTOR) + ___idx;
           ___WORD *___ns = ___BODY_AS(___nbuf, ___tVECTOR) + ___idx;
           ___GC_WRITE_BARRIER(___ps, ___buf, ___s, ___prev);
           ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___prev), 0);
           if (___EXPECT_FALSE(___satb) || ___prev_n != ___FAL) {
             ___GC_WRITE_BARRIER(___ps, ___nbuf, ___ns, ___prev_n);
           }
           ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___ns), ___CAST(___WORD, ___prev_n), 0);
           ___atomic_word_store(___tail_p, ___FIX(___t + 1), 2);
           {
             ___WORD ___qlen = ___t - ___h + 1;
             int ___batch_wake = ((___qlen >= 2 && ___qlen <= 16) || (___qlen > 16 && (___t & 15) == 0));
             if (___batch_wake || ___qlen == 1) {
               ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
               ___SCMOBJ ___pk = ___sch_f[11];
               if (___pk != ___FAL) {
                 fiber_os_parker_t *___pp = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___pk, ___tU64VECTOR)))[0];
                 int ___io_live = fiber_parker_io_armed(___pp);
                 if (___batch_wake) {
                   int ___want = (___qlen > 16) ? 16 : (int)___qlen;
                   if (___io_live && ___qlen < 64) fiber_io_spawn_wake_elastic(___pp, (int)___INT(___sch_f[12]), (int)___INT(___sch_f[1]), (int)___qlen);
                   else fiber_parker_wake_n_ptr(___pp, ___want);
                 } else {
                   ___VOLATILE ___WORD *___srch_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch_f[9], ___tVECTOR));
                   if (___io_live) {
                     fiber_io_wake_sleeper_elastic(___pp, ___srch_p, (int)___INT(___sch_f[12]), (int)___INT(___sch_f[1]), 1);
                   } else {
                     fiber_parker_wake_one_ptr(___pp, ___srch_p);
                   }
                 }
               }
             }
           }
           ___RESULT = ___FAL;
         }
       }
     }"
    ctx thunk n)
   (let ((closed?
          (if n
              (let ((act (%nursery-active n)))
                (let loop ()
                  (let ((cur (%fxatom-load-acq act)))
                    (if (fx<= cur 0)
                        #t
                        (if (fx= (%fxatom-cas-seq! act cur (fx+ cur 1)) cur)
                            #f
                            (loop))))))
              #f)))
     (if closed?
         2
         (begin
           (%fxatom-inc-owner-rel! (%wctx-spawned ctx))
           (let ((prev (%wctx-lifo ctx))
                 (prev-n (%wctx-lifo-n ctx)))
             (%wctx-lifo-set! ctx thunk)
             (%wctx-lifo-n-set! ctx n)
             (if (and prev (not (%dq-push-pair! (%wctx-dq ctx) prev prev-n)))
                 (begin (%wctx-picked-n-set! ctx prev-n) prev)
                 #f)))))))

(define (%fiber-spawn-slow! ctx thunk n res)
  (cond
    ((eq? res 1)
     (%nursery-flush! ctx)
     (let ((spill (%fiber-spawn-push-c! ctx thunk n)))
       (if spill
           (%fiber-spawn-slow! ctx thunk n spill)
           #!void)))
    ((eq? res 2)
     (error "fiber-spawn: nursery already closed" n))
    (else
     (let ((prev-n (%wctx-picked-n ctx)))
       (%sched-enqueue-global! (%wctx-sched ctx) (if prev-n (cons res prev-n) res))
       #!void))))

(define (fiber-spawn thunk #!optional (n #f))
  (if (not (procedure? thunk))
      (error "fiber-spawn: expected thunk" thunk)
      (let ((ctx (macro-thread-specific (##current-thread))))
        (if (not (%worker-ctx? ctx))
            (%outside-run-fibers-error!)
            (let* ((tc (%get-tc))
                   (pctx (if tc
                             (let ((ms (%tc-marks-fast tc))
                                   (hs (%tc-handlers-fast tc)))
                               (if (and (null? ms) (null? hs))
                                   #f
                                   (cons ms hs)))
                             #f))
                   (task (if pctx
                             (lambda ()
                               (let* ((wctx (%carrier-wctx))
                                      (ctc (%wctx-tc-cache wctx)))
                                 (if ctc
                                     (begin
                                       (%wctx-tc-cache-set! wctx #f)
                                       (if (%get-tc)
                                           (%tc-run-fiber-with-parallel-ctx pctx thunk ctc)
                                           (let ((cur-denv (macro-thread-denv (##current-thread))))
                                             (%tc-marks-set-fast! ctc (car pctx))
                                             (%tc-handlers-set-fast! ctc (cdr pctx))
                                             (%tc-pctx-eh-set-fast! ctc (##cdr (macro-denv-exception-handler cur-denv)))
                                             (%tc-pctx-dw-set-fast! ctc (macro-denv-dynwind cur-denv))
                                             (%set-tc! ctc)
                                             (thunk))))
                                     (%tc-run-fiber-with-parallel-ctx pctx thunk #f))))
                             thunk)))
              (if n
                  (if (not (nursery? n))
                      (error "fiber-spawn: expected nursery" n)
                      (if (not (eq? (%nursery-sched n) (%wctx-sched ctx)))
                          (error "fiber-spawn: nursery belongs to a different scheduler" n)
                          (let ((res (%fiber-spawn-push-c! ctx task n)))
                            (if res (%fiber-spawn-slow! ctx task n res) #!void))))
                  (let ((res (%fiber-spawn-push-c! ctx task #f)))
                    (if res (%fiber-spawn-slow! ctx task #f res) #!void))))))))

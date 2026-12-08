;;;============================================================================

;;; File: "scheduler.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Multi-Core M:N Work-Stealing Trampoline, Cascade Wakeup & run-fibers

;;;----------------------------------------------------------------------------
;;; Multi-Core M:N Work-Stealing Direct-Switch Trampoline
;;; (Sticky Victim Locality + Inline Chase-Lev Deque + Recycled %fiber-k)

(define (%worker-try-steal ctx sched num-workers deques)
  (if (or (fx<= num-workers 1)
          (not (%sched-try-acquire-search! sched)))
      #f
      (let ((wid (%wctx-wid ctx))
            (start (%wctx-steal-cursor ctx)))
        (let loop ((tried 1) (victim start))
          (if (fx>= tried num-workers)
              (begin
                ;; Advance cursor pseudorandomly on full miss to desynchronize thieves
                (%wctx-steal-cursor-set!
                 ctx (fxmodulo (fx+ (fx* start 5) 1) num-workers))
                (%sched-release-search! sched)
                #f)
              (let ((v (if (fx= victim wid)
                           (let ((n (fx+ victim 1)))
                             (if (fx>= n num-workers) 0 n))
                           victim)))
                (let* ((vdq (##vector-ref deques v))
                       (vlen (%dq-len-rlx vdq))
                       (e-skip? (and (fx>= wid (%sched-pcores sched)) (%sched-parker sched)
                                     (macro-if-c-compiled
                                      (##c-code
                                       "fiber_os_parker_t *___p = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___ARG1, ___tU64VECTOR)))[0];
                                        ___RESULT = fiber_ecore_io_steal_skip(___p, (int)___INT(___ARG2), (int)___INT(___ARG3)) ? ___TRU : ___FAL;"
                                       (%sched-parker sched) (%sched-pcores sched) vlen)
                                      #f)))
                       (task (if e-skip? #f (%dq-steal-batch! vdq ctx))))
                  (if task
                      (begin
                        (%wctx-steal-cursor-set! ctx v) (%sched-release-search! sched)
                        (let* ((vrem (%dq-len-rlx vdq)) (orem (%dq-len-rlx (%wctx-dq ctx)))
                               (rem (if (fx> vrem orem) vrem orem)))
                          (if (fx> rem 0)
                              (if (and (%sched-io sched) (fx> (%io-c-io-status (%ior-ptr-vec (%sched-io sched))) 0))
                                  (%parker-wake-sleeper-only! sched)
                                  (if (fx>= rem 2) (%parker-wake-n! sched (if (fx> rem 8) 8 rem)) (%parker-wake-one! sched)))))
                        task)
                      (let ((nxt (fx+ v 1))) (loop (fx+ tried 1) (if (fx>= nxt num-workers) 0 nxt)))))))))))

(define (%worker-poll-task ctx poll-io?)
  (let* ((sched (%wctx-sched ctx))
         (ticks (%wctx-ticks ctx))
         (task #f))
    (%wctx-ticks-set! ctx (fx+ ticks 1))
    (%wctx-picked-n-set! ctx #f)
    ;; 0. Every 16 ticks poll home I/O shard (if free) & local timer shard; every 32 ticks poll global-q
    (if (fx= (fxand ticks 15) 15)
        (begin
          (let ((ior (%sched-io sched)))
            (if (and (fx= (fxand ticks 31) 31) ior (%io-c-driver-free? (%ior-ptr-vec ior) (%wctx-wid ctx)))
                (%io-poll-ready! ior ctx #t)))
          (if (%sched-timer sched)
              (%timer-poll-all-due! sched))
          (if (fx= (fxand ticks 31) 31)
              (let ((t (%sched-try-dequeue-global! sched)))
                (if t
                    (begin
                      (%wctx-lifo-streak-set! ctx 0)
                      (if (fx> (%fxatom-load-rlx (%sched-global-pending sched)) 0)
                          (%parker-wake-one! sched))
                      (set! task t)))))))
    ;; 1. Fastest path: private LIFO slot (0 atomics, 0 fences!) if streak < 8
    (if (and (not task)
             (%wctx-lifo ctx)
             (fx< (%wctx-lifo-streak ctx) %MAX-LIFO-STREAK))
        (begin
          (set! task (%wctx-lifo ctx))
          (%wctx-picked-n-set! ctx (%wctx-lifo-n ctx))
          (%wctx-lifo-set! ctx #f)
          (%wctx-lifo-n-set! ctx #f)
          (%wctx-lifo-streak-set! ctx (fx+ (%wctx-lifo-streak ctx) 1))))
    ;; 1.5. Home-carrier stack-affinity inbox (O(1) fast skip when empty)
    (if (not task)
        (let ((t (%sched-inbox-pop-local! ctx sched)))
          (if t (begin (%wctx-lifo-streak-set! ctx 0) (set! task t)))))
    ;; 2. Local inline work-stealing deque (populates ctx.picked-n)
    (if (not task)
        (let ((t (%dq-pop! ctx)))
          (if t
              (begin
                (%wctx-lifo-streak-set! ctx 0)
                (set! task t)))))
    ;; 3. Fallback to LIFO slot if streak hit limit but local-dq was empty
    (if (and (not task) (%wctx-lifo ctx))
        (begin
          (set! task (%wctx-lifo ctx))
          (%wctx-picked-n-set! ctx (%wctx-lifo-n ctx))
          (%wctx-lifo-set! ctx #f)
          (%wctx-lifo-n-set! ctx #f)
          (%wctx-lifo-streak-set! ctx 0)))
    ;; 4. Global lock-free wakeup/overflow queue (fast-skipped when pending == 0)
    (if (not task)
        (let ((t (%sched-try-dequeue-global! sched)))
          (if t
              (begin
                (%wctx-lifo-streak-set! ctx 0)
                (%wctx-picked-n-set! ctx #f)
                ;; Cascade wakeup when additional global tasks remain for parked peers
                (if (fx> (%fxatom-load-rlx (%sched-global-pending sched)) 0)
                    (%parker-wake-one! sched))
                (set! task t)))))
    ;; 5. Sticky victim-locality FIFO batch work-steal (before in-band kevent(0)).
    (if (not task)
        (let ((stolen (%worker-try-steal ctx
                                         sched
                                         (%sched-num-workers sched)
                                         (%sched-deques sched))))
          (if stolen
              (begin
                (%wctx-lifo-streak-set! ctx 0)
                (set! task stolen)))))
    ;; 6. Cooperative sharded in-band I/O & timer poll when queues are empty.
    (if (and (not task) poll-io?)
        (begin
          (let ((ior (%sched-io sched)))
            (if ior (%io-poll-ready! ior ctx poll-io?)))
          (if (%sched-timer sched)
              (%timer-poll-local! ctx))
          (if (%wctx-lifo ctx)
              (begin
                (set! task (%wctx-lifo ctx))
                (%wctx-picked-n-set! ctx (%wctx-lifo-n ctx))
                (%wctx-lifo-set! ctx #f)
                (%wctx-lifo-n-set! ctx #f)
                (%wctx-lifo-streak-set! ctx 0)))))
    task))

;; Direct coroutine handoff with %fiber-k recycling and 32-tick global fairness.
(define (%sched-switch-next! ctx)
  (let ((ticks (%wctx-ticks ctx)))
    (if (fx= (fxand ticks 15) 15)
        (let ((sched (%wctx-sched ctx)))
          (if (and (fx= (%wctx-wid ctx) 0)
                   (%sched-persistent? sched)
                   (not (fx= (%fxatom-load-rlx (%sched-caller-done sched)) 0)))
              (##continuation-return-no-winding (%wctx-sched-k ctx) #!void))
          (if (fx> (%wctx-nursery-batch ctx) 0)
              (%nursery-flush! ctx))
          (let ((ior (%sched-io sched)))
            (if (and (fx= (fxand ticks 31) 31) ior (%io-c-driver-free? (%ior-ptr-vec ior) (%wctx-wid ctx)))
                (%io-poll-ready! ior ctx #t)))
          (if (%sched-timer sched)
              (%timer-poll-all-due! sched))))
    (let* ((lifo (%wctx-lifo ctx))
           (streak (%wctx-lifo-streak ctx))
           (dq (%wctx-dq ctx))
           (dq-empty? (%dq-empty-rlx? dq))
           (need-global (and (fx= (fxand ticks 31) 31)
                             (fx> (%fxatom-load-rlx (%sched-global-pending (%wctx-sched ctx))) 0))))
      (if (not dq-empty?)
          (let ((sched (%wctx-sched ctx)))
            (if (%sched-io sched)
                (if (fx= (%fxatom-load-seq (%sched-searching sched)) 0)
                    (%parker-wake-sleepers-n! sched 1))
                (%parker-wake-one! sched))))
      (if (and lifo
               (not need-global)
               (or (fx< streak %MAX-LIFO-STREAK) dq-empty?))
          (let ((lifo-n (%wctx-lifo-n ctx)))
            (%wctx-ticks-set! ctx (fx+ ticks 1))
            (%wctx-lifo-set! ctx #f)
            (%wctx-lifo-n-set! ctx #f)
            (%wctx-lifo-streak-set! ctx
              (if (fx< streak %MAX-LIFO-STREAK) (fx+ streak 1) 1))
            (if (%fiber-k? lifo)
                (let ((raw-k (%fk-raw-k lifo))
                      (tc (%fk-tc lifo))
                      (val (%fk-val lifo)))
                  (%free-fk! ctx lifo)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k val))
                (##continuation-graft-no-winding
                 (%wctx-sched-k ctx) %worker-run-task ctx lifo lifo-n)))
          (if (not need-global)
              (let* ((ib (%sched-inbox-pop-local! ctx (%wctx-sched ctx)))
                     (t (if ib
                            (begin (%wctx-picked-n-set! ctx #f) ib)
                            (and (not (%dq-empty-rlx? dq)) (%dq-pop! ctx)))))
                (if t
                    (begin
                      (%wctx-ticks-set! ctx (fx+ ticks 1))
                      (%wctx-lifo-streak-set! ctx 0)
                      (if (%fiber-k? t)
                          (let ((raw-k (%fk-raw-k t))
                                (tc (%fk-tc t))
                                (val (%fk-val t)))
                            (%free-fk! ctx t)
                            (if tc (%set-tc! tc))
                            (%return-oneshot! raw-k val))
                          (##continuation-graft-no-winding
                           (%wctx-sched-k ctx) %worker-run-task ctx t (%wctx-picked-n ctx))))
                    (##continuation-graft-no-winding (%wctx-sched-k ctx) %worker-dispatch ctx 0)))
              (##continuation-graft-no-winding (%wctx-sched-k ctx) %worker-dispatch ctx 0))))))

;; Detached fiber exception handler & trampoline abort.
(define (%detached-fiber-abort! exc)
  (let ((cur-ctx (%current-wctx)))
    (%nursery-flush! cur-ctx)
    (%release-tc! cur-ctx)
    (%fxatom-inc-owner-rel! (%wctx-completed cur-ctx))
    (%worker-dispatch cur-ctx 0)))

(define (%detached-err-handler exc)
  (let ((cur-ctx (%current-wctx)))
    (##continuation-graft (%wctx-sched-k cur-ctx)
                          %detached-fiber-abort! exc)))

(%mc-register-escaping-eh-code! %detached-err-handler)

;; Fused nursery child completion + next-task pop + zero-hop %fiber-k jump.
(define (%worker-finish-nursery-and-next-c! ctx n fk-proto)
  (##declare (not interrupts-enabled))
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___SCMOBJ ___cur_n = ___ctx_f[13];
     ___WORD ___batch = ___INT(___ctx_f[14]);
     if (___cur_n == ___FAL && ___batch == 0) {
       ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[13], ___ARG2);
       ___WORD_STORE_RELAXED(&___ctx_f[13], ___ARG2);
       ___cur_n = ___ARG2;
     }
     if (___cur_n != ___ARG2 || ___batch >= 31) {
       ___RESULT = ___FIX(2);
     } else {
       ___ctx_f[14] = ___FIX(___batch + 1);
       ___VOLATILE ___WORD *___comp_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___ctx_f[5], ___tVECTOR));
       ___WORD ___cur_c = ___INT(___WORD_LOAD_RELAXED(___CAST(___WORD*, ___comp_p)));
       ___atomic_word_store(___comp_p, ___FIX(___cur_c + 1), 2);
       ___WORD ___ticks = ___INT(___ctx_f[8]);
       if ((___ticks & 15) == 15) {
         ___RESULT = ___FIX(1);
       } else {
         int ___need_global = 0;
         if ((___ticks & 31) == 31) {
           ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
           ___VOLATILE ___WORD *___gp_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sch_f[4], ___tVECTOR));
           if (___INT(___atomic_word_load(___gp_p, 0)) > 0) ___need_global = 1;
         }
         if (___need_global) {
           ___RESULT = ___FIX(1);
         } else {
           ___SCMOBJ ___next_task = ___FIX(1);
           ___SCMOBJ ___picked_n = ___FAL;
           ___SCMOBJ ___lifo = ___ctx_f[6];
           ___WORD ___streak = ___INT(___ctx_f[7]);
           ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
           ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
           ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
           if (___lifo != ___FAL &&
               (___streak < 8 || ___atomic_word_load(___dh_p, 0) == ___atomic_word_load(___dt_p, 0))) {
             ___picked_n = ___ctx_f[15];
             ___ctx_f[8] = ___FIX(___ticks + 1);
             if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[6], ___FAL);
               ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[15], ___FAL);
             }
             ___WORD_STORE_RELAXED(&___ctx_f[6], ___FAL);
             ___WORD_STORE_RELAXED(&___ctx_f[15], ___FAL);
             ___ctx_f[7] = ___FIX((___streak < 8) ? (___streak + 1) : 8);
             ___next_task = ___lifo;
           } else {
             ___WORD ___dt = ___INT(___atomic_word_load(___dt_p, 0));
             ___SCMOBJ ___buf  = ___dq_f[1];
             ___SCMOBJ ___nbuf = ___dq_f[4];
             ___WORD *___buf_p  = ___BODY_AS(___buf, ___tVECTOR);
             ___WORD *___nbuf_p = ___BODY_AS(___nbuf, ___tVECTOR);
             int ___tries;
             for (___tries = 0; ___tries < 16; ___tries++) {
               ___WORD ___ch = ___INT(___atomic_word_load(___dh_p, 1));
               if (___ch >= ___dt) break;
               ___WORD ___cidx = ___ch & 4095;
               ___WORD *___s  = ___buf_p + ___cidx;
               ___WORD *___ns = ___nbuf_p + ___cidx;
               ___SCMOBJ ___item   = ___gc_atomic_slot_load(___s, 1);
               ___SCMOBJ ___item_n = ___gc_atomic_slot_load(___ns, 1);
               if (___atomic_word_cas(___dh_p, ___FIX(___ch), ___FIX(___ch + 1), 3) == ___FIX(___ch)) {
                 if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0)) {
                   ___GC_WRITE_BARRIER(___ps, ___buf, ___s, ___FAL);
                   ___GC_WRITE_BARRIER(___ps, ___nbuf, ___ns, ___FAL);
                 }
                 ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___s), ___CAST(___WORD, ___FAL), 0);
                 ___atomic_word_store(___CAST(___VOLATILE ___WORD*, ___ns), ___CAST(___WORD, ___FAL), 0);
                 ___ctx_f[8] = ___FIX(___ticks + 1);
                 ___ctx_f[7] = ___FIX(0);
                 ___next_task = ___item;
                 ___picked_n = ___item_n;
                 if (___dt - (___ch + 1) > 0) {
                   ___WORD *___sw = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
                   if (___sw[11] != ___FAL) {
                     fiber_os_parker_t *___ppw = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___sw[11], ___tU64VECTOR)))[0];
                     if (((uint32_t)__atomic_load_n(&___ppw->p_bits, __ATOMIC_RELAXED) | (uint32_t)__atomic_load_n(&___ppw->e_bits, __ATOMIC_RELAXED)) != 0u) {
                       ___WORD ___rem = ___dt - (___ch + 1);
                       if (!fiber_parker_io_armed(___ppw)) fiber_parker_wake_n_ptr(___ppw, (___rem > 8) ? 8 : (int)___rem);
                       else fiber_io_wake_sleeper_elastic(___ppw, ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___sw[9], ___tVECTOR)), (int)___INT(___sw[12]), ___rem);
                     }
                   }
                 }
                 break;
               }
             }
             if (___next_task == ___FIX(1) && ___BODY_AS(___ctx_f[1], ___tSTRUCTURE)[11] != ___FAL) {
               ___WORD *___sf1 = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
               fiber_os_parker_t *___pp1 = (fiber_os_parker_t *)(uintptr_t)(___CAST(___U64*, ___BODY_AS(___sf1[11], ___tU64VECTOR)))[0];
               ___SCMOBJ ___ib1 = fiber_inbox_try_pop(___ps, ___sf1[31], ___pp1, (int)___INT(___ctx_f[2]));
               if (___ib1 != ___FAL) { ___ctx_f[8] = ___FIX(___ticks + 1); ___ctx_f[7] = ___FIX(0); ___next_task = ___ib1; }
             }
           }
           if (___next_task != ___FIX(1)) {
             if (___STRUCTUREP(___next_task)) {
               ___WORD *___nf = ___BODY_AS(___next_task, ___tSTRUCTURE);
               ___SCMOBJ ___fk_type = ___BODY_AS(___ARG3, ___tSTRUCTURE)[0];
               if (___nf[0] == ___fk_type && ___nf[2] == ___FAL) {
                 FIBER_FK_RECYCLE_AND_TRY_ONESHOT_RETURN(___ps, ___ARG1, ___ctx_f, ___next_task, ___nf);
               }
             }
             if (___ctx_f[16] != ___picked_n) {
               if (___EXPECT_FALSE(___ps->mem.satb_active_ != 0) || ___picked_n != ___FAL) ___GC_WRITE_BARRIER(___ps, ___ARG1, &___ctx_f[16], ___picked_n);
               ___WORD_STORE_RELAXED(&___ctx_f[16], ___picked_n);
             }
           }
           ___RESULT = ___next_task;
         }
       }
     }"
    ctx n fk-proto)
   2))

(define %FK-TYPE-PROTO (%make-fiber-k #f #f #f #f #f -1))

(define (%worker-run-nursery-loop n first-task)
  (let loop ((t first-task))
    (t)
    (let ((cur-ctx (%carrier-wctx)))
      (if (%get-tc) (%release-tc! cur-ctx))
      (let ((nxt (%worker-finish-nursery-and-next-c! cur-ctx n %FK-TYPE-PROTO)))
        (cond
          ((fixnum? nxt)
           (if (fx= nxt 2)
               (begin
                 (%nursery-child-done-batched! cur-ctx n)
                 (%fxatom-inc-owner-rel! (%wctx-completed cur-ctx))))
           (%sched-switch-next! cur-ctx))
          ((and (eq? (%wctx-picked-n cur-ctx) n) (not (%fiber-k? nxt)))
           (loop nxt))
          (else
           (cons cur-ctx nxt)))))))

(define (%worker-run-task ctx task n)
  (cond
    ((%fiber-k? task)
     (let ((raw-k (%fk-raw-k task))
           (tc (%fk-tc task))
           (val (%fk-val task)))
       (%free-fk! ctx task)
       (if tc (%set-tc! tc))
       (%return-oneshot! raw-k val)))
    (n
     ;; Zero-cons, zero-graft same-nursery burst trampoline loop
     (let ((handoff (##with-exception-handler
                     (%nursery-err-handler n)
                     (lambda () (%worker-run-nursery-loop n task)))))
       (if (pair? handoff)
           (let ((cur-ctx (car handoff))
                 (nxt (cdr handoff)))
             (%worker-run-task cur-ctx nxt (%wctx-picked-n cur-ctx))))))
    ((pair? task)
     ;; Overflow-queue nursery child: (thunk . nursery)
     (let ((fn (car task))
           (pn (cdr task)))
       (let ((handoff (##with-exception-handler
                       (%nursery-err-handler pn)
                       (lambda () (%worker-run-nursery-loop pn fn)))))
         (if (pair? handoff)
             (let ((cur-ctx (car handoff))
                   (nxt (cdr handoff)))
               (%worker-run-task cur-ctx nxt (%wctx-picked-n cur-ctx)))))))
    (else
     ;; Detached fiber thunk: isolate exceptions so carriers survive.
     (##with-exception-handler %detached-err-handler task)
     (let ((cur-ctx (%carrier-wctx)))
       (if (%get-tc) (%release-tc! cur-ctx))
       (%fxatom-inc-owner-rel! (%wctx-completed cur-ctx))
       (%sched-switch-next! cur-ctx)))))

(define (%sched-any-work-visible? sched #!optional (own-wid #f))
  (let ((w (%sched-num-workers sched)))
    (if (or (fx> (%fxatom-load-seq (%sched-global-pending sched)) 0)
            (if own-wid
                (%parker-own-inbox? (%sched-parker sched) own-wid)
                (%parker-any-inbox? (%sched-parker sched) w)))
        #t
        (let ((deques (%sched-deques sched)))
          (let loop ((i 0))
            (if (fx< i w)
                (if (%dq-nonempty-seq? (##vector-ref deques i)) #t (loop (fx+ i 1)))
                #f))))))

;; Green-thread epoch condvar helpers for persistent fiber-runtime join!/shutdown!
(define (%ep-wake-all! ep)
  (if (and ep (fx> (%fxatom-load-seq (##vector-ref ep 2)) 0))
      (let ((mtx (##vector-ref ep 0)))
        (mutex-lock! mtx)
        (condition-variable-broadcast! (##vector-ref ep 1))
        (mutex-unlock! mtx))))

(define (%ep-wait! ep pred)
  (let ((mtx (##vector-ref ep 0))
        (cv (##vector-ref ep 1))
        (waiters (##vector-ref ep 2)))
    (mutex-lock! mtx)
    (%fxatom-add-acqrel! waiters 1)
    (%seq-cst-fence!)
    (if (pred)
        (begin
          (%fxatom-sub-acqrel! waiters 1)
          (mutex-unlock! mtx))
        (begin
          (mutex-unlock! mtx cv)
          (%fxatom-sub-acqrel! waiters 1)))))

;; Returns #t when persistent runtime caller slot 0 observes root thunk completion.
(define (%sched-caller0-done? ctx sched)
  (and (%sched-persistent? sched)
       (fx= (%wctx-wid ctx) 0)
       (not (fx= (%fxatom-load-seq (%sched-caller-done sched)) 0))))

;; Returns #t if this carrier should exit its dispatch loop (one-shot or persistent).
(define (%sched-check-quiescent-or-exit! sched)
  (if (%sched-persistent? sched)
      (begin
        (if (not (fx= (%fxatom-load-acq (%sched-draining sched)) 0))
            (if (and (fx= (%fxatom-load-acq (%sched-drain-done sched)) 0)
                     (%sched-quiescent? sched))
                (if (fx= (%fxatom-cas-seq! (%sched-drain-done sched) 0 1) 0)
                    (%ep-wake-all! (%sched-epoch-parker sched)))))
        (not (fx= (%fxatom-load-acq (%sched-shutdown sched)) 0)))
      (%sched-quiescent? sched)))

(define (%worker-dispatch ctx idle-spins)
  (let ((sched (%wctx-sched ctx)))
    (if (%sched-caller0-done? ctx sched)
        #!void
        (let* ((deep-idle-ready? (fx= idle-spins -2))
               (poll-mode (if (and (not (%sched-parker sched)) (fx= idle-spins 0)) 2 #f))
               (idle-spins (if (fx< idle-spins 0) 0 idle-spins))
               (task (%worker-poll-task ctx poll-mode)))
          (if task
              (%worker-run-task ctx task (%wctx-picked-n ctx))
              (begin
                (if (fx> (%wctx-nursery-batch ctx) 0) (%nursery-flush! ctx))
                (if (%sched-caller0-done? ctx sched)
                    #!void
                    (if (%wctx-lifo ctx)
                        (%worker-dispatch ctx 0)
                        (if (%sched-check-quiescent-or-exit! sched)
                            (begin
                              (%parker-wake-all! (%sched-parker sched))
                              (let ((bp (%sched-blocking sched)))
                                (if bp (%bp-wake-all-carriers! bp)))
                              #!void)
                            (let* ((ior (%sched-io sched))
                                   (io-st (if ior (%io-c-io-status (%ior-ptr-vec ior)) 0))
                                   (ior-armed? (fx> io-st 0))
                                   (bp (%sched-blocking sched))
                                   (bp-active? (and bp (fx> (%fxatom-load-rlx (%bp-pending bp)) 0)))
                                   (parker (%sched-parker sched))
                                   (single-worker? (fx= (%sched-num-workers sched) 1))
                                   (rt-idle? (and (%sched-persistent? sched)
                                                  (fx= (%fxatom-load-rlx (%sched-caller-slot sched)) 0)))
                                   (is-ecore (fx>= (%wctx-wid ctx) (%sched-pcores sched)))
                                   (pause-limit (if (or single-worker? bp-active? rt-idle? (fx= io-st 2))
                                                    0
                                                    (if ior-armed?
                                                        (if is-ecore 0 4)
                                                        (if is-ecore 8 48)))))
                              (if (and parker (fx>= idle-spins pause-limit))
                                  (let ((stolen-ib (%sched-steal-peer-inbox! ctx sched)))
                                    (if stolen-ib
                                        (%worker-run-task ctx stolen-ib #f)
                                        (if (and ior-armed?
                                                 (or (not is-ecore) (and (fx= io-st 2) (not (%parker-tier0-waiters? parker))))
                                                 (%io-park-and-poll-driver! ior ctx sched (fx= io-st 2)))
                                      (let ((t (%wctx-lifo ctx)))
                                        (if (and t
                                                 (%fiber-k? t)
                                                 (not (%sched-caller0-done? ctx sched)))
                                            (let ((raw-k (%fk-raw-k t))
                                                  (tc (%fk-tc t))
                                                  (val (%fk-val t)))
                                              (%wctx-lifo-set! ctx #f)
                                              (%wctx-lifo-n-set! ctx #f)
                                              (%wctx-lifo-streak-set! ctx 0)
                                              (%wctx-ticks-set! ctx (fx+ (%wctx-ticks ctx) 1))
                                              (%free-fk! ctx t)
                                              (if tc (%set-tc! tc))
                                              (%return-oneshot! raw-k val))
                                            (%worker-dispatch ctx 0)))
                                      (if (and bp-active?
                                               (not (and (fx= (%wctx-wid ctx) 0)
                                                         (%timer-any-pending? sched))))
                                          (if (and (not single-worker?)
                                                   (fx= (%wctx-wid ctx) 0)
                                                   (fx< (fx- (%timer-now-us) (%fxatom-load-rlx (%bp-busy-since bp))) 25))
                                              (begin (%idle-pause-c! 1) (%worker-dispatch ctx 0))
                                              (begin (%bp-carrier-park! bp sched) (%worker-dispatch ctx 0)))
                                          (let ((di (%sched-deep-idle sched)))
                                            (if (and di rt-idle? deep-idle-ready? (not ior-armed?)
                                                     (not (%timer-any-pending? sched))
                                                     (fx= (%fxatom-load-seq (%sched-rt-admit sched)) 0)
                                                     (fx= (%fxatom-load-seq (%sched-draining sched)) 0)
                                                     (fx= (%fxatom-load-seq (%sched-shutdown sched)) 0)
                                                     (%sched-quiescent? sched)
                                                     (not (%sched-any-work-visible? sched #f)))
                                                (begin
                                                  (%ep-wait!
                                                   di
                                                   (lambda ()
                                                     (or (not (fx= (%fxatom-load-seq (%sched-rt-admit sched)) 0))
                                                         (not (fx= (%fxatom-load-seq (%sched-draining sched)) 0))
                                                         (not (fx= (%fxatom-load-seq (%sched-shutdown sched)) 0))
                                                         (not (%sched-quiescent? sched))
                                                         (%sched-any-work-visible? sched #f))))
                                                  (%worker-dispatch ctx 0))
                                                (begin
                                                  (if (and (%sched-timer sched)
                                                           (or (not is-ecore) (not (%parker-tier0-waiters? parker))))
                                                      (%timer-poll-all-due! sched))
                                                  (if (or (not ior-armed?) rt-idle?) (thread-yield!))
                                                  (let* ((ptier (if is-ecore 1 0)) (pwid (%wctx-wid ctx))
                                                         (seq (%parker-begin-wait! parker ptier pwid)))
                                                    (cond
                                                      ((%sched-caller0-done? ctx sched) (%parker-abort-wait! parker ptier pwid) #!void)
                                                      ((%sched-check-quiescent-or-exit! sched)
                                                       (%parker-abort-wait! parker ptier pwid) (%parker-wake-all! parker) #!void)
                                                      ((%sched-any-work-visible? sched pwid)
                                                       (if (and (not (fx= (%parker-abort-wait! parker ptier pwid) 0)) ior)
                                                           (%io-c-ensure-covered! (%ior-ptr-vec ior)))
                                                       (%worker-dispatch ctx 0))
                                                      ((and ior (fx= (%io-c-io-status (%ior-ptr-vec ior)) 2))
                                                       (let ((cov (%parker-abort-wait! parker ptier pwid)))
                                                         (%io-park-and-poll-driver! ior ctx sched #t (if (fx> cov 0) (fx- cov 1) -1)))
                                                       (%worker-dispatch ctx 0))
                                                      ((let ((bp2 (%sched-blocking sched)))
                                                         (and bp2 (fx> (%fxatom-load-acq (%bp-pending bp2)) 0)
                                                              (not (and (fx= pwid 0) (%timer-any-pending? sched)))))
                                                       (if (and (not (fx= (%parker-abort-wait! parker ptier pwid) 0)) ior)
                                                           (%io-c-ensure-covered! (%ior-ptr-vec ior)))
                                                       (%bp-carrier-park! (%sched-blocking sched) sched) (%worker-dispatch ctx 0))
                                                      (else
                                                       (let* ((ecore-defer? (and is-ecore (%parker-tier0-waiters? parker)))
                                                              (wait-us (if ecore-defer? 10000 (%timer-earliest-wait-us sched 2000))))
                                                         (if (fx= wait-us 0)
                                                             (begin (if (and (not (fx= (%parker-abort-wait! parker ptier pwid) 0)) ior)
                                                                        (%io-c-ensure-covered! (%ior-ptr-vec ior)))
                                                                    (%timer-poll-all-due! sched) (%worker-dispatch ctx 0))
                                                             (let ((cov (%parker-finish-wait! parker seq wait-us ptier pwid)))
                                                               (if (and (%sched-timer sched) (not ecore-defer?))
                                                                   (%timer-poll-all-due! sched))
                                                               (if (and (not (fx= cov 0)) ior)
                                                                   (%io-park-and-poll-driver! ior ctx sched #t (fx- cov 1)))
                                                               (%worker-dispatch ctx (if rt-idle? -2 0)))))))))))))))
                                  (if (fx< idle-spins pause-limit)
                                      (begin
                                        (%idle-pause-c! idle-spins)
                                        (%worker-dispatch ctx (fx+ idle-spins 1)))
                                      (begin
                                        (thread-yield!)
                                        (%worker-dispatch ctx 0))))))))))))))

(define (%worker-loop sched wid)
  (let* ((w (%sched-num-workers sched))
         (deques (%sched-deques sched))
         (local-dq (##vector-ref deques wid))
         (spawned (##vector-ref (%sched-spawned-vec sched) wid))
         (completed (##vector-ref (%sched-completed-vec sched) wid))
         (init-victim (if (fx> w 1)
                          (let ((n (fx+ wid 1))) (if (fx>= n w) 0 n))
                          0))
         (ctx (%make-worker-ctx sched wid local-dq spawned completed
                                #f 0 0 #f #f 0 init-victim #f 0 #f #f #f #f #f 0)))
    (%set-carrier-qos!)
    (macro-thread-specific-set! (##current-thread) ctx)
    (if (%get-tc) (%set-tc! #f))
    ;; Capture the carrier's single reusable trampoline continuation once
    (##continuation-capture
     (lambda (base-k)
       (%wctx-sched-k-set! ctx base-k)
       (%worker-dispatch ctx 0)))))

(define (%make-w-vec w mk)
  (let ((v (make-vector w #f)))
    (let loop ((i 0))
      (if (fx< i w) (begin (##vector-set! v i (mk)) (loop (fx+ i 1)))))
    v))

(define (%create-scheduler w persistent?)
  (let* ((pcores (fiber-performance-core-count))
         (deques (%make-w-vec w %make-local-dq))
         (spawned-vec (%make-w-vec w (lambda () (%make-padded-fxatom 0))))
         (completed-vec (%make-w-vec w (lambda () (%make-padded-fxatom 0))))
         (global-q (make-lf-queue))
         (global-pending (%make-padded-fxatom 0))
         (root-done (%make-fxatom (if persistent? 1 0)))
         (root-box (cons #f #f))
         (searching (%make-padded-fxatom 0))
         (max-searching (max 1 (fxarithmetic-shift-right w 1)))
         (parker (%make-parker))
         (ext-spawned (%make-padded-fxatom (if persistent? 0 1)))
         (shutdown (%make-fxatom 0))
         (rt-admit (%make-fxatom 0))
         (epoch-parker (if persistent?
                           (vector (make-mutex) (make-condition-variable) (%make-padded-fxatom 0))
                           #f))
         (draining (%make-fxatom 0))
         (drain-done (%make-fxatom 0))
         (ep-ref (%make-fxatom 0))
         (caller-slot (%make-padded-fxatom 0))
         (caller-done (%make-padded-fxatom 0))
         (deep-idle (if persistent?
                        (vector (make-mutex) (make-condition-variable) (%make-padded-fxatom 0))
                        #f))
         (inboxes (%make-w-vec w (lambda () (make-vector 8 #f))))
         (sched
          (%make-scheduler w deques global-q global-pending
                           spawned-vec completed-vec root-done root-box
                           searching max-searching parker pcores
                           (%make-fxatom 0) #f
                           (%make-fxatom 0) #f
                           (%make-fxatom 0) #f
                           ext-spawned persistent? shutdown rt-admit epoch-parker
                           draining drain-done ep-ref
                           caller-slot caller-done #f deep-idle inboxes)))
    (if (and persistent? (fx>= w 2))
        (%sched-caller-wctx-set!
         sched
         (%make-worker-ctx sched 0
                           (##vector-ref deques 0)
                           (##vector-ref spawned-vec 0)
                           (##vector-ref completed-vec 0)
                           #f 0 0 #f #f 0 1 #f 0 #f #f #f #f #f 0)))
    sched))

(define (%start-scheduler-threads sched)
  (let ((w (%sched-num-workers sched)))
    (let loop ((i 0) (acc '()))
      (if (fx= i w)
          acc
          (loop (fx+ i 1)
                (cons (thread-start!
                       (make-thread
                        (lambda () (%worker-loop sched i))))
                      acc))))))

;; Persistent runtime (w >= 2) spawns w - 1 background carriers (1..w-1); slot 0 is borrowed.
(define (%start-persistent-threads sched)
  (let* ((w (%sched-num-workers sched))
         (start (if (fx>= w 2) 1 0)))
    (let loop ((i start) (acc '()))
      (if (fx= i w)
          acc
          (loop (fx+ i 1)
                (cons (thread-start!
                       (make-thread
                        (lambda () (%worker-loop sched i))))
                      acc))))))

(define (run-fibers thunk #!key (workers (fiber-performance-core-count)))
  (if (not (procedure? thunk))
      (error "run-fibers: expected thunk" thunk))
  (let* ((w (max 1 (if (fixnum? workers) workers 1)))
         (sched (%create-scheduler w #f))
         (root-box (%sched-root-box sched))
         (root-done (%sched-root-done sched))
         (parker (%sched-parker sched)))
    (%sched-enqueue-global!
     sched
     (lambda ()
       (with-exception-catcher
        (lambda (e)
          (set-car! root-box #f)
          (set-cdr! root-box e)
          (%fxatom-set-rel! root-done 1)
          (%parker-wake-all! parker))
        (lambda ()
          (let ((res (thunk)))
            (set-car! root-box #t)
            (set-cdr! root-box res)
            (%fxatom-set-rel! root-done 1)
            (%parker-wake-all! parker))))))
    (let ((threads (%start-scheduler-threads sched)))
      (with-exception-catcher
       (lambda (e)
         (%io-shutdown! sched)
         (%blocking-shutdown! sched)
         (%timer-shutdown! sched)
         (%destroy-parker! parker)
         (raise e))
       (lambda ()
         (for-each thread-join! threads))))
    (%io-shutdown! sched)
    (%blocking-shutdown! sched)
    (%timer-shutdown! sched)
    (%destroy-parker! parker)
    (if (car root-box)
        (cdr root-box)
        (raise (cdr root-box)))))

;;;----------------------------------------------------------------------------
;;; Persistent Fiber Runtime (Lock-Free External Spawn, Join & Block-On)

(define-type fiber-runtime
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000034
  constructor: %make-fiber-runtime
  predicate: fiber-runtime?
  (sched   %frt-sched)
  (threads %frt-threads %frt-threads-set!)
  (gate    %frt-gate))

(define-type fiber-runtime-join-handle
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000035
  constructor: %make-fiber-runtime-join-handle
  predicate: fiber-runtime-join-handle?
  (sched %frh-sched)
  (state %frh-state)         ;; fxatom: 0=PENDING, 1=OK, 2=ERR
  (val   %frh-val %frh-val-set!))

(define (make-fiber-runtime #!key (workers (fiber-performance-core-count)))
  (let* ((w (max 1 (if (fixnum? workers) workers 1)))
         (sched (%create-scheduler w #t))
         (threads (%start-persistent-threads sched)))
    (%make-fiber-runtime sched threads (make-mutex 'fiber-runtime))))

(define (fiber-runtime-workers rt)
  (if (not (fiber-runtime? rt))
      (error "fiber-runtime-workers: expected fiber-runtime" rt))
  (%sched-num-workers (%frt-sched rt)))

(define (fiber-runtime-closed? rt)
  (if (not (fiber-runtime? rt))
      (error "fiber-runtime-closed?: expected fiber-runtime" rt))
  (not (fx= (fxand (%fxatom-load-acq (%sched-rt-admit (%frt-sched rt))) 1) 0)))

;; Lock-free admission-counted external task submission.
(define (%frt-spawn! rt thunk who)
  (let* ((sched (%frt-sched rt))
         (admit (%sched-rt-admit sched))
         (ep (%sched-epoch-parker sched)))
    (let admit-lp ()
      (let ((cur (%fxatom-load-acq admit)))
        (if (not (fx= (fxand cur 1) 0))
            (error (string-append who ": runtime is shut down") rt)
            (if (not (fx= (%fxatom-cas-seq! admit cur (fx+ cur 2)) cur))
                (admit-lp)))))
    (let* ((handle (%make-fiber-runtime-join-handle sched (%make-fxatom 0) #f))
           (st (%frh-state handle)))
      (%fxatom-add-acqrel! (%sched-ext-spawned sched) 1)
      (%sched-enqueue-global!
       sched
       (lambda ()
         (with-exception-catcher
          (lambda (e)
            (%frh-val-set! handle e)
            (%fxatom-set-seq! st 2)
            (%ep-wake-all! ep))
          (lambda ()
            (let ((res (thunk)))
              (%frh-val-set! handle res)
              (%fxatom-set-seq! st 1)
              (%ep-wake-all! ep))))))
      (%ep-wake-all! (%sched-deep-idle sched))
      (let ((now (fx- (%fxatom-sub-seq! admit 2) 2)))
        (if (fx= now 1)
            (%ep-wake-all! ep)))
      handle)))

(define (fiber-runtime-spawn rt thunk)
  (if (not (fiber-runtime? rt))
      (error "fiber-runtime-spawn: expected fiber-runtime" rt))
  (if (not (procedure? thunk))
      (error "fiber-runtime-spawn: expected thunk" thunk))
  (%frt-spawn! rt thunk "fiber-runtime-spawn"))

(define (fiber-runtime-join! handle)
  (if (not (fiber-runtime-join-handle? handle))
      (error "fiber-runtime-join!: expected fiber-runtime-join-handle" handle))
  (if (%worker-ctx? (%carrier-wctx))
      (error "fiber-runtime-join!: cannot block an active fiber carrier"))
  (let* ((st (%frh-state handle))
         (s0 (%fxatom-load-acq st)))
    (if (fx= s0 0)
        (let* ((sched (%frh-sched handle))
               (ep (%sched-epoch-parker sched))
               (s1 (if (fx> (%sched-num-workers sched) 1)
                       (let spin ((i 0))
                         (let ((cur (%fxatom-load-acq st)))
                           (if (or (not (fx= cur 0)) (fx>= i 16))
                               cur
                               (begin
                                 (%idle-pause-c! i)
                                 (spin (fx+ i 1))))))
                       0)))
          (if (fx= s1 0)
              (let wlp ()
                (if (fx= (%fxatom-load-acq st) 0)
                    (begin
                      (%ep-wait! ep (lambda () (not (fx= (%fxatom-load-acq st) 0))))
                      (wlp)))))))
    (if (fx= (%fxatom-load-acq st) 1)
        (%frh-val handle)
        (raise (%frh-val handle)))))

;; Zero-oversubscription caller-borrows-carrier-0 fast path for persistent runtimes.
(define (%frt-block-on-borrowed! rt sched ctx0 thunk)
  (let* ((admit (%sched-rt-admit sched))
         (ep (%sched-epoch-parker sched))
         (slot (%sched-caller-slot sched))
         (cdone (%sched-caller-done sched))
         (parker (%sched-parker sched)))
    (let admit-lp ()
      (let ((cur (%fxatom-load-acq admit)))
        (if (not (fx= (fxand cur 1) 0))
            (error "fiber-runtime-block-on: runtime is shut down" rt)
            (if (not (fx= (%fxatom-cas-seq! admit cur (fx+ cur 2)) cur))
                (admit-lp)))))
    (if (not (fx= (%fxatom-cas-seq! slot 0 1) 0))
        (begin
          (let ((now (fx- (%fxatom-sub-seq! admit 2) 2)))
            (if (fx= now 1) (%ep-wake-all! ep)))
          (fiber-runtime-join! (%frt-spawn! rt thunk "fiber-runtime-block-on")))
        (let* ((prev-ts (macro-thread-specific (##current-thread)))
               (prev-tc (%get-tc))
               (res-box (cons #f #f)))
          (%ep-wake-all! (%sched-deep-idle sched))
          (%fxatom-set-seq! cdone 0)
          (%wctx-lifo-streak-set! ctx0 0)
          (macro-thread-specific-set! (##current-thread) ctx0)
          (if prev-tc (%set-tc! #f))
          (%fxatom-inc-owner-rel! (%wctx-spawned ctx0))
          (##continuation-capture
           (lambda (base-k)
             (%wctx-sched-k-set! ctx0 base-k)
             (let ((ok? #f)
                   (val #f))
               (with-exception-catcher
                (lambda (e) (set! val e))
                (lambda ()
                  (set! val (thunk))
                  (set! ok? #t)))
               (set-car! res-box ok?)
               (set-cdr! res-box val)
               (let ((cur-ctx (%carrier-wctx)))
                 (if (%get-tc) (%release-tc! cur-ctx))
                 (if (fx> (%wctx-nursery-batch cur-ctx) 0)
                     (%nursery-flush! cur-ctx))
                 (%fxatom-inc-owner-rel! (%wctx-completed cur-ctx))
                 (%fxatom-set-seq! cdone (if ok? 1 2))
                 (if (not (fx= (%wctx-wid cur-ctx) 0))
                     (begin
                       (%parker-wake-all! parker)
                       (let ((bp (%sched-blocking sched)))
                         (if bp (%bp-wake-all-carriers! bp)))
                       (%sched-switch-next! cur-ctx)))))))
          (if (fx> (%wctx-nursery-batch ctx0) 0)
              (%nursery-flush! ctx0))
          (if (%get-tc) (%release-tc! ctx0))
          (let ((lf (%wctx-lifo ctx0))
                (lfn (%wctx-lifo-n ctx0)))
            (if lf
                (begin
                  (%wctx-lifo-set! ctx0 #f)
                  (%wctx-lifo-n-set! ctx0 #f)
                  (%sched-push-dq-pair! ctx0 lf lfn))))
          (%wctx-sched-k-set! ctx0 #f)
          (%wctx-fk-pool-set! ctx0 #f)
          (%wctx-fk-pool-len-set! ctx0 0)
          (%wctx-picked-n-set! ctx0 #f)
          (%wctx-tc-cache-set! ctx0 #f)
          (%wctx-carrier-tls-set! ctx0 #f)
          (if (%dq-nonempty-seq? (%wctx-dq ctx0))
              (%parker-wake-one! sched))
          (%set-tc! prev-tc)
          (macro-thread-specific-set! (##current-thread) prev-ts)
          (%fxatom-set-seq! slot 0)
          (let ((now (fx- (%fxatom-sub-seq! admit 2) 2)))
            (if (fx= now 1) (%ep-wake-all! ep)))
          (if (car res-box)
              (cdr res-box)
              (raise (cdr res-box)))))))

(define (fiber-runtime-block-on rt thunk)
  (if (not (fiber-runtime? rt))
      (error "fiber-runtime-block-on: expected fiber-runtime" rt))
  (if (not (procedure? thunk))
      (error "fiber-runtime-block-on: expected thunk" thunk))
  (if (%worker-ctx? (%carrier-wctx))
      (error "fiber-runtime-block-on: cannot nest inside an active fiber carrier"))
  (let* ((sched (%frt-sched rt))
         (ctx0 (%sched-caller-wctx sched)))
    (if ctx0
        (%frt-block-on-borrowed! rt sched ctx0 thunk)
        (fiber-runtime-join! (%frt-spawn! rt thunk "fiber-runtime-block-on")))))

(define (fiber-runtime-shutdown! rt)
  (if (not (fiber-runtime? rt))
      (error "fiber-runtime-shutdown!: expected fiber-runtime" rt))
  (if (%worker-ctx? (%carrier-wctx))
      (error "fiber-runtime-shutdown!: cannot shut down from inside an active fiber carrier"))
  (let ((gate (%frt-gate rt))
        (sched (%frt-sched rt)))
    (mutex-lock! gate)
    (with-exception-catcher
     (lambda (e)
       (mutex-unlock! gate)
       (raise e))
     (lambda ()
       (let ((threads (%frt-threads rt)))
         (if (pair? threads)
             (let ((admit (%sched-rt-admit sched))
                   (parker (%sched-parker sched))
                   (ep (%sched-epoch-parker sched))
                   (drain-done (%sched-drain-done sched)))
               ;; 1. Seal external admissions (set bit 0 = CLOSED on rt-admit)
               (let seal-lp ()
                 (let ((cur (%fxatom-load-acq admit)))
                   (if (fx= (fxand cur 1) 0)
                       (if (not (fx= (%fxatom-cas-seq! admit cur (fxior cur 1)) cur))
                           (seal-lp)))))
               ;; 2. Drain all in-flight external submissions (in_flight == 0)
               (let dlp ()
                 (if (not (fx= (%fxatom-load-acq admit) 1))
                     (begin
                       (%ep-wait! ep (lambda () (fx= (%fxatom-load-acq admit) 1)))
                       (dlp))))
               ;; 3. Drain all admitted and spawned tasks (completed == spawned)
               (%fxatom-set-seq! (%sched-draining sched) 1)
               (%ep-wake-all! (%sched-deep-idle sched))
               (%parker-wake-all! parker)
               (let ((bp (%sched-blocking sched)))
                 (if bp (%bp-wake-all-carriers! bp)))
               (let tlp ()
                 (if (and (fx= (%fxatom-load-acq drain-done) 0)
                          (not (%sched-quiescent? sched)))
                     (begin
                       (%ep-wake-all! (%sched-deep-idle sched))
                       (%parker-wake-all! parker)
                       (let ((bp (%sched-blocking sched)))
                         (if bp (%bp-wake-all-carriers! bp)))
                       (%ep-wait! ep (lambda ()
                                       (or (not (fx= (%fxatom-load-acq drain-done) 0))
                                           (%sched-quiescent? sched))))
                       (tlp))))
               ;; 4. Stop all carrier OS threads and join them
               (%fxatom-set-seq! (%sched-shutdown sched) 1)
               (%ep-wake-all! (%sched-deep-idle sched))
               (%parker-wake-all! parker)
               (let ((bp (%sched-blocking sched)))
                 (if bp (%bp-wake-all-carriers! bp)))
               (for-each thread-join! threads)
               (%frt-threads-set! rt '())
               ;; 5. Wake any join! threads and clean up subsystems (ep is GC-managed)
               (%ep-wake-all! ep)
               (%io-shutdown! sched)
               (%blocking-shutdown! sched)
               (%timer-shutdown! sched)
               (%destroy-parker! parker))))))
    (mutex-unlock! gate)
    #!void))

(define (with-fiber-runtime proc #!key (workers (fiber-performance-core-count)))
  (if (not (procedure? proc))
      (error "with-fiber-runtime: expected procedure" proc))
  (let ((rt (make-fiber-runtime workers: workers)))
    (with-exception-catcher
     (lambda (e)
       (fiber-runtime-shutdown! rt)
       (raise e))
     (lambda ()
       (let ((res (proc rt)))
         (fiber-runtime-shutdown! rt)
         res)))))

;;;============================================================================

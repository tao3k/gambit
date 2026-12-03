;;;============================================================================

;;; File: "task.scm"

;;; Copyright (c) 2026 by Gambit Contributors, All Rights Reserved.

;;;============================================================================

;;; Structured Async Tasks (fiber-task) & Lock-Free One-Shot Promise (fiber-promise)


;;; Structured Async Tasks (fiber-async / fiber-await), Lock-Free One-Shot
;;; Promise (fiber-promise), Structured Timeout Scope (with-nursery-timeout),
;;; and Structured Parallel Combinators (fiber-join-all / fiber-race).

;;;----------------------------------------------------------------------------
;;; Structured Async Tasks (Lazy Channel + Direct Single-Waiter Parking)
;;;
;;; Single-waiter `fiber-await` and `fiber-await-timeout` park directly in
;;; `waiter-fk` without ever allocating `done-ch` (timed waits use a 5-state
;;; entry with stale-waiter cleanup on timeout). Multi-waiter awaits and
;;; `fiber-task-channel` lazily materialize the broadcast `done-ch` on demand
;;; and close it immediately if the task is already complete.

(define %FTASK-ERR-WRAP (list 'ftask-err))

(define-type fiber-task
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B000000008
  constructor: %make-fiber-task
  predicate: fiber-task?
  (state      %ftask-state)                           ;; fxatom: 0=RUN, 1=RUN_WAITERS, 2=WRITING, 3=OK, 4=ERR, 5=ABORTED
  (val        %ftask-val        %ftask-val-set!)      ;; result value or captured/cancel exception
  (lock       %ftask-lock)                            ;; fxatom spinlock for waiters/done-ch/sel-rx/cancel-tok
  (waiter-fk  %ftask-waiter-fk  %ftask-waiter-fk-set!) ;; single parked %fiber-k, #(est fk #f), or #f
  (done-ch    %ftask-done-ch    %ftask-done-ch-set!)  ;; lazily created broadcast channel or #f
  (sel-rx     %ftask-sel-rx     %ftask-sel-rx-set!)   ;; list of 4-state fiber-select entries
  (cancel-tok %ftask-cancel-tok %ftask-cancel-tok-set!)) ;; optional/lazy fiber-cancel-token or #f

(define (%new-fiber-task)
  (%make-fiber-task (%make-fxatom 0) #f (%make-fxatom 0) #f #f '() #f))

;; Lock-free uncontended task completion:
;;   1  = completed cleanly from RUN(0) -> WRITING(2) -> new-state(3/4), zero waiters
;;   0  = already terminal (>= 3)
;;  -1  = waiters present (1) or transient WRITING(2) contention -> caller runs locked slow path
(define (%ftask-complete-fast-c! task new-state val)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___WORD ___out = -1;
     int ___tr;
     for (___tr = 0; ___tr < 32; ___tr++) {
       ___WORD ___cur = ___atomic_word_load(___p, 1);
       ___WORD ___s = ___INT(___cur);
       if (___s == 0) {
         if (___atomic_word_cas(___p, ___FIX(0), ___FIX(2), 3) == ___FIX(0)) {
           ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[2], ___ARG3);
           ___WORD_STORE_RELAXED(&___f[2], ___ARG3);
           ___atomic_word_store(___p, ___ARG2, 2);
           ___out = 1;
           break;
         }
       } else if (___s == 1) {
         ___out = -1;
         break;
       } else if (___s == 2) {
#if defined(__aarch64__)
         __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
         __asm__ __volatile__(\"pause\");
#endif
       } else {
         ___out = 0;
         break;
       }
     }
     ___RESULT = ___FIX(___out);"
    task new-state val)
   -1))

;; Must be called under `(%ftask-lock task)`.
;; Marks state RUN(0) -> RUN_WAITERS(1) via seq_cst CAS; returns #t if task is
;; still running (waiter registered safely) or #f if already terminal (>= 3).
(define (%ftask-mark-waiters! task)
  (let ((state (%ftask-state task)))
    (let loop ()
      (let ((s (%fxatom-load-seq state)))
        (cond
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! state 0 1) 0)
               #t
               (loop)))
          ((fx= s 1) #t)
          ((fx= s 2) (thread-yield!) (loop))
          (else #f))))))

;; Bounded SMP idle micro-spin for `fiber-await` / `fiber-timeout`:
;; polls `state >= 3` relaxed (with acquire confirmation) only when
;; `num_workers > 1` and current worker `lifo`/`dq` are empty.
;; Returns observed terminal state (3/4/5) or 0 if still running / bailed.
(define (%ftask-spin-wait-c! task ctx)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___ctx_f = ___BODY_AS(___ARG2, ___tSTRUCTURE);
     ___WORD *___sch_f = ___BODY_AS(___ctx_f[1], ___tSTRUCTURE);
     ___WORD ___out = 0;
     if (___INT(___sch_f[1]) > 1 && ___ctx_f[6] == ___FAL) {
       ___WORD *___dq_f = ___BODY_AS(___ctx_f[3], ___tSTRUCTURE);
       ___VOLATILE ___WORD *___dh_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[2], ___tVECTOR));
       ___VOLATILE ___WORD *___dt_p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___dq_f[3], ___tVECTOR));
       if (___INT(___atomic_word_load(___dt_p, 0)) <= ___INT(___atomic_word_load(___dh_p, 0))) {
         ___WORD *___tf = ___BODY_AS(___ARG1, ___tSTRUCTURE);
         ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___tf[1], ___tVECTOR));
         int ___sp;
         for (___sp = 0; ___sp < 64; ___sp++) {
           ___WORD ___s = ___INT(___atomic_word_load(___p, 1));
           if (___s >= 3) {
             ___out = ___s;
             break;
           }
           ___WORD ___pmax = (___sp < 4) ? (((___WORD)1) << ___sp) : 16;
           ___WORD ___i;
           for (___i = 0; ___i < ___pmax; ___i++) {
#if defined(__aarch64__)
             __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
             __asm__ __volatile__(\"pause\");
#endif
           }
           if (___ctx_f[6] != ___FAL ||
               ___INT(___atomic_word_load(___dt_p, 0)) > ___INT(___atomic_word_load(___dh_p, 0))) {
             ___WORD ___s2 = ___INT(___atomic_word_load(___p, 1));
             if (___s2 >= 3) ___out = ___s2;
             break;
           }
         }
       }
     }
     ___RESULT = ___FIX(___out);"
    task ctx)
   0))

(define (%ftask-complete! task new-state val)
  (let ((rc (%ftask-complete-fast-c! task new-state val)))
    (cond
      ((fx= rc 1) #t)
      ((fx= rc 0) #f)
      (else
       (let ((state (%ftask-state task))
             (lock (%ftask-lock task))
             (won? #f)
             (wfk #f)
             (ch #f)
             (sels '()))
         (%spin-lock! lock)
         (let loop ()
           (let ((s (%fxatom-load-acq state)))
             (cond
               ((or (fx= s 0) (fx= s 1))
                (if (fx= (%fxatom-cas-seq! state s 2) s)
                    (begin
                      (%ftask-val-set! task val)
                      (%fxatom-set-seq! state new-state)
                      (set! won? #t)
                      (set! wfk (%ftask-waiter-fk task))
                      (if wfk (%ftask-waiter-fk-set! task #f))
                      (set! ch (%ftask-done-ch task))
                      (set! sels (%ftask-sel-rx task))
                      (if (pair? sels) (%ftask-sel-rx-set! task '())))
                    (loop)))
               ((fx= s 2) (thread-yield!) (loop))
               (else #!void))))
         (%spin-unlock! lock)
         (if won?
             (begin
               (if wfk
                   (if (%fiber-k? wfk)
                       (begin
                         (%fk-val-set! wfk #t)
                         (%wake-fk! wfk))
                       (let ((c (%timed-entry-claim! wfk)))
                         (if (%fiber-k? c)
                             (begin
                               (%fk-val-set! c #t)
                               (%wake-fk! c))))))
               (if ch
                   (fiber-channel-close! ch))
               (%wake-select-list! sels)))
         won?)))))

(define (fiber-async thunk #!optional (nursery #f))
  (if (not (procedure? thunk))
      (error "fiber-async: expected procedure" thunk))
  (if (and nursery (not (nursery? nursery)))
      (error "fiber-async: expected nursery or #f" nursery))
  (let ((task (%new-fiber-task)))
    (fiber-spawn
     (lambda ()
       (let ((res (with-exception-catcher
                   (lambda (e) (cons %FTASK-ERR-WRAP e))
                   thunk)))
         (if (and (pair? res) (eq? (car res) %FTASK-ERR-WRAP))
             (let* ((e (cdr res))
                    (won? (%ftask-complete! task 4 e)))
               (if (and nursery won?) (raise e)))
             (%ftask-complete! task 3 res))))
     nursery)
    task))

;; Spawns a cancelable async task bound to an isolated child `fiber-cancel-token`
;; (linked to the active `(fiber-current-cancel-token)` if any) and passes that
;; token to `(proc tok)` while installing it as the fiber-local cancel token.
;; Both `(fiber-task-abort! task)` and cancelling the enclosing cancel scope
;; immediately cancel `tok` and wake any interruptible waits inside `proc`.
(define (fiber-async-cancelable proc #!optional (nursery #f))
  (if (not (procedure? proc))
      (error "fiber-async-cancelable: expected procedure" proc))
  (if (and nursery (not (nursery? nursery)))
      (error "fiber-async-cancelable: expected nursery or #f" nursery))
  (let* ((par (fiber-current-cancel-token))
         (tok (if (fiber-cancel-token? par)
                  (fiber-cancel-token-child par)
                  (make-fiber-cancel-token)))
         (task (%new-fiber-task)))
    (%ftask-cancel-tok-set! task tok)
    (fiber-spawn
     (lambda ()
       (let ((ok? #f)
             (out #f))
         (with-finally
          (lambda ()
            (with-exception-catcher
             (lambda (e)
               (let ((won? (%ftask-complete! task 4 e)))
                 (if (and nursery won? (not (fiber-cancelled-exception? e)))
                     (raise e))))
             (lambda ()
               (with-fiber-local
                %FCANCEL-LOCAL-KEY
                tok
                (lambda ()
                  (set! out (proc tok))
                  (set! ok? #t))))))
          (lambda ()
            (if (fiber-cancel-token? par)
                (%fctok-detach-child! par tok))))
         (if ok?
             (%ftask-complete! task 3 out))))
     nursery)
    task))

(define (fiber-task-done? task)
  (if (not (fiber-task? task))
      (error "fiber-task-done?: expected fiber-task" task))
  (fx>= (%fxatom-load-acq (%ftask-state task)) 3))

(define (fiber-task-aborted? task)
  (if (not (fiber-task? task))
      (error "fiber-task-aborted?: expected fiber-task" task))
  (fx= (%fxatom-load-acq (%ftask-state task)) 5))

(define (fiber-task-cancel-token task)
  (if (not (fiber-task? task))
      (error "fiber-task-cancel-token: expected fiber-task" task))
  (let ((lock (%ftask-lock task))
        (tok #f))
    (%spin-lock! lock)
    (set! tok (%ftask-cancel-tok task))
    (%spin-unlock! lock)
    (if tok
        tok
        (let ((fresh (make-fiber-cancel-token))
              (aborted? #f))
          (%spin-lock! lock)
          (let ((cur (%ftask-cancel-tok task)))
            (if cur
                (set! tok cur)
                (begin
                  (set! tok fresh)
                  (%ftask-cancel-tok-set! task fresh))))
          (set! aborted? (fx= (%fxatom-load-acq (%ftask-state task)) 5))
          (%spin-unlock! lock)
          (if aborted?
              (fiber-cancel-token-cancel! tok))
          tok))))

;; Atomically aborts a RUNNING task (`0|1 -> 2 -> 5`), cancels any attached
;; `fiber-cancel-token`, and wakes all parked `fiber-await`,
;; `fiber-await-timeout`, `fiber-task-channel`, and `fiber-select` waiters with
;; a `fiber-cancelled-exception`. Returns `#t` if this call aborted the task,
;; or `#f` if the task had already completed or been aborted.
(define (fiber-task-abort! task #!optional (reason 'aborted))
  (if (not (fiber-task? task))
      (error "fiber-task-abort!: expected fiber-task" task))
  (let ((state (%ftask-state task))
        (lock (%ftask-lock task))
        (won? #f)
        (tok #f)
        (wfk #f)
        (ch #f)
        (sels '()))
    (%spin-lock! lock)
    (let loop ()
      (let ((s (%fxatom-load-acq state)))
        (cond
          ((or (fx= s 0) (fx= s 1))
           (if (fx= (%fxatom-cas-seq! state s 2) s)
               (begin
                 (%ftask-val-set! task (make-fiber-cancelled-exception reason))
                 (%fxatom-set-seq! state 5)
                 (set! won? #t)
                 (set! tok (%ftask-cancel-tok task))
                 (set! wfk (%ftask-waiter-fk task))
                 (if wfk (%ftask-waiter-fk-set! task #f))
                 (set! ch (%ftask-done-ch task))
                 (set! sels (%ftask-sel-rx task))
                 (if (pair? sels) (%ftask-sel-rx-set! task '())))
               (loop)))
          ((fx= s 2) (thread-yield!) (loop))
          (else #!void))))
    (%spin-unlock! lock)
    (if won?
        (begin
          (if tok (fiber-cancel-token-cancel! tok))
          (if wfk
              (if (%fiber-k? wfk)
                  (begin
                    (%fk-val-set! wfk #t)
                    (%wake-fk! wfk))
                  (let ((c (%timed-entry-claim! wfk)))
                    (if (%fiber-k? c)
                        (begin
                          (%fk-val-set! c #t)
                          (%wake-fk! c))))))
          (if ch
              (fiber-channel-close! ch))
          (%wake-select-list! sels)))
    won?))

(define (fiber-task-channel task)
  (if (not (fiber-task? task))
      (error "fiber-task-channel: expected fiber-task" task))
  (let ((lock (%ftask-lock task))
        (ch #f))
    (%spin-lock! lock)
    (set! ch (%ftask-done-ch task))
    (%spin-unlock! lock)
    (if ch
        ch
        (let ((fresh (make-fiber-channel 0))
              (done? #f))
          (if (fx>= (%fxatom-load-acq (%ftask-state task)) 3)
              (fiber-channel-close! fresh))
          (%spin-lock! lock)
          (let ((cur (%ftask-done-ch task)))
            (if cur
                (set! ch cur)
                (begin
                  (set! ch fresh)
                  (%ftask-done-ch-set! task fresh))))
          (set! done? (not (%ftask-mark-waiters! task)))
          (%spin-unlock! lock)
          (if done?
              (fiber-channel-close! ch))
          ch))))

(define (%ftask-park-on-sched! ctx raw-k task)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%ftask-lock task))
         (parked? #f)
         (done? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (cond
      ((not (%ftask-mark-waiters! task))
       (set! done? #t))
      ((and (not (%ftask-waiter-fk task))
            (not (%ftask-done-ch task)))
       (%ftask-waiter-fk-set! task fk)
       (set! parked? #t))
      (else #!void))
    (%spin-unlock! lock)
    (if parked?
        (%sched-switch-next! ctx)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k done?)))))

(define (%ftask-park-cont! raw-k task)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %ftask-park-on-sched! ctx raw-k task)))

(define (fiber-await task)
  (if (not (fiber-task? task))
      (error "fiber-await: expected fiber-task" task))
  (let ((st (%fxatom-load-acq (%ftask-state task))))
    (if (fx< st 3)
        (let ((w (%carrier-wctx)))
          (if (%worker-ctx? w)
              (let ((sp (%ftask-spin-wait-c! task w)))
                (if (fx>= sp 3)
                    (set! st sp)
                    (let ((already-done? (##continuation-capture %ftask-park-cont! task)))
                      (if (not already-done?)
                          (fiber-recv! (fiber-task-channel task)))
                      (set! st (%fxatom-load-acq (%ftask-state task))))))
              (begin
                (fiber-recv! (fiber-task-channel task))
                (set! st (%fxatom-load-acq (%ftask-state task)))))))
    (if (fx= st 3)
        (%ftask-val task)
        (raise (%ftask-val task)))))

(define (fiber-try-await task #!optional (default #f))
  (if (not (fiber-task? task))
      (error "fiber-try-await: expected fiber-task" task))
  (let ((st (%fxatom-load-acq (%ftask-state task))))
    (cond
      ((fx< st 3) default)
      ((fx= st 3) (%ftask-val task))
      (else (raise (%ftask-val task))))))

(define (%ftask-park-timeout-on-sched! ctx raw-k args)
  (let* ((task (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (lock (%ftask-lock task))
         (parked? #f)
         (status 'fallback))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (cond
      ((not (%ftask-mark-waiters! task))
       (set! status #t))
      ((and (not (%ftask-waiter-fk task))
            (not (%ftask-done-ch task)))
       (%ftask-waiter-fk-set! task entry)
       (set! parked? #t))
      (else #!void))
    (%spin-unlock! lock)
    (if (not parked?)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k status))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (not (fx= prev 3))
                      (begin
                        (%spin-lock! lock)
                        (if (eq? (%ftask-waiter-fk task) entry)
                            (%ftask-waiter-fk-set! task #f))
                        (%spin-unlock! lock)))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (fx= prev 3)))))))))

(define (%ftask-park-timeout-cont! raw-k task info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %ftask-park-timeout-on-sched! ctx raw-k (cons task info))))

(define (fiber-await-timeout task timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-task? task))
      (error "fiber-await-timeout: expected fiber-task" task))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-await-timeout: expected non-negative real timeout" timeout-secs))
  (let ((st (%fxatom-load-acq (%ftask-state task))))
    (cond
      ((fx= st 3) (%ftask-val task))
      ((fx>= st 4) (raise (%ftask-val task)))
      ((= timeout-secs 0) timeout-val)
      ((%worker-ctx? (%carrier-wctx))
       (let* ((deadline (+ (real-time) timeout-secs))
              (entry (vector (%make-fxatom 0) #f #f))
              (tbox (cons #f #f))
              (info (vector entry deadline tbox))
              (res (##continuation-capture %ftask-park-timeout-cont! task info)))
         (if (car tbox)
             (begin
               (%timer-cancel! (car tbox))
               (set-car! tbox #f)))
         (cond
           ((eq? res #t)
            (let ((st2 (%fxatom-load-acq (%ftask-state task))))
              (if (fx= st2 3)
                  (%ftask-val task)
                  (raise (%ftask-val task)))))
           ((eq? res #f)
            (let ((lock (%ftask-lock task)))
              (%spin-lock! lock)
              (if (eq? (%ftask-waiter-fk task) entry)
                  (%ftask-waiter-fk-set! task #f))
              (%spin-unlock! lock))
            timeout-val)
           (else
            (let ((st2 (%fxatom-load-acq (%ftask-state task))))
              (cond
                ((fx= st2 3) (%ftask-val task))
                ((fx>= st2 4) (raise (%ftask-val task)))
                (else
                 (let ((rem (- deadline (real-time))))
                   (if (<= rem 0.0)
                       timeout-val
                       (let ((ch (fiber-task-channel task)))
                         (fiber-select
                           (recv: ch (_)
                             (let ((st3 (%fxatom-load-acq (%ftask-state task))))
                               (if (fx= st3 3)
                                   (%ftask-val task)
                                   (raise (%ftask-val task)))))
                           (timeout: rem timeout-val))))))))))))
      (else
       (let ((ch (fiber-task-channel task)))
         (fiber-select
           (recv: ch (_)
             (let ((st2 (%fxatom-load-acq (%ftask-state task))))
               (if (fx= st2 3)
                   (%ftask-val task)
                   (raise (%ftask-val task)))))
           (timeout: timeout-secs timeout-val)))))))

;; Run `thunk` asynchronously with a relative deadline of `seconds`:
;; records unboxed monotonic start microseconds, uses idle SMP spin or single
;; cooperative LIFO yield so fast/cache-hot thunks complete with zero
;; `real-time` syscalls, zero flonum boxing, zero channel allocation, and zero
;; timer registration; falls back to `fiber-await-timeout` with exact remaining
;; budget when still pending.
(define (fiber-timeout seconds thunk #!optional (timeout-val #f))
  (if (or (not (real? seconds)) (< seconds 0))
      (error "fiber-timeout: expected non-negative real seconds" seconds))
  (if (not (procedure? thunk))
      (error "fiber-timeout: expected procedure" thunk))
  (if (= seconds 0)
      timeout-val
      (let* ((t0-us (%timer-now-us))
             (task (fiber-async thunk))
             (st (%fxatom-load-acq (%ftask-state task))))
        (if (fx< st 3)
            (let ((w (%carrier-wctx)))
              (if (%worker-ctx? w)
                  (let ((sp (%ftask-spin-wait-c! task w)))
                    (if (fx>= sp 3)
                        (set! st sp)
                        (begin
                          (fiber-yield)
                          (set! st (%fxatom-load-acq (%ftask-state task)))))))))
        (cond
          ((fx= st 3) (%ftask-val task))
          ((fx>= st 4) (raise (%ftask-val task)))
          (else
           (let ((rem (- seconds (* (fx- (%timer-now-us) t0-us) 1e-6))))
             (if (<= rem 0.0)
                 timeout-val
                 (fiber-await-timeout task rem timeout-val))))))))

;;;----------------------------------------------------------------------------
;;; Lock-Free One-Shot Fiber Promise (5-State Waiter-Bit CAS + Lazy Channel)
;;;
;;; State encoding:
;;;   0 = PENDING (no waiters/channel/select -> lock-free completion)
;;;   1 = PENDING_WAITERS (waiters/channel/select registered -> locked wakeup)
;;;   2 = WRITING (unique CAS winner publishing val)
;;;   3 = FULFILLED_OK
;;;   4 = FULFILLED_ERR

(define-type fiber-promise
  id: 8B1F3A70-9C24-4D6B-A5E1-F1B00000000E
  constructor: %make-fiber-promise
  predicate: fiber-promise?
  (state     %fprom-state)
  (val       %fprom-val       %fprom-val-set!)
  (lock      %fprom-lock)
  (waiter-fk %fprom-waiter-fk %fprom-waiter-fk-set!)
  (done-ch   %fprom-done-ch   %fprom-done-ch-set!)
  (sel-rx    %fprom-sel-rx    %fprom-sel-rx-set!))

(define (make-fiber-promise)
  (%make-fiber-promise (%make-fxatom 0) #f (%make-fxatom 0) #f #f '()))

;; Lock-free uncontended promise completion (bounded retry for GC safepoint safety):
;;   1  = completed cleanly from PENDING(0) -> WRITING(2) -> new-state(3/4), zero waiters
;;   0  = already terminal (>= 3)
;;  -1  = waiters present (1) or transient WRITING(2) contention -> caller runs locked slow path
(define (%fprom-complete-fast-c! p new-state val)
  (macro-if-c-compiled
   (##c-code
    "___WORD *___f = ___BODY_AS(___ARG1, ___tSTRUCTURE);
     ___VOLATILE ___WORD *___p = ___CAST(___VOLATILE ___WORD*, ___BODY_AS(___f[1], ___tVECTOR));
     ___WORD ___out = -1;
     int ___tr;
     for (___tr = 0; ___tr < 32; ___tr++) {
       ___WORD ___cur = ___atomic_word_load(___p, 1);
       ___WORD ___s = ___INT(___cur);
       if (___s == 0) {
         if (___atomic_word_cas(___p, ___FIX(0), ___FIX(2), 3) == ___FIX(0)) {
           ___GC_WRITE_BARRIER(___ps, ___ARG1, &___f[2], ___ARG3);
           ___WORD_STORE_RELAXED(&___f[2], ___ARG3);
           ___atomic_word_store(___p, ___ARG2, 2);
           ___out = 1;
           break;
         }
       } else if (___s == 1) {
         ___out = -1;
         break;
       } else if (___s == 2) {
#if defined(__aarch64__)
         __asm__ __volatile__(\"yield\");
#elif defined(__x86_64__) || defined(__i386__)
         __asm__ __volatile__(\"pause\");
#endif
       } else {
         ___out = 0;
         break;
       }
     }
     ___RESULT = ___FIX(___out);"
    p new-state val)
   -1))

;; Must be called under `(%fprom-lock p)`.
;; Marks state PENDING(0) -> PENDING_WAITERS(1) via seq_cst CAS; returns #t if
;; promise is still pending (waiter registered safely) or #f if already terminal (>= 3).
(define (%fprom-mark-waiters! p)
  (let ((state (%fprom-state p)))
    (let loop ()
      (let ((s (%fxatom-load-seq state)))
        (cond
          ((fx= s 0)
           (if (fx= (%fxatom-cas-seq! state 0 1) 0)
               #t
               (loop)))
          ((fx= s 1) #t)
          ((fx= s 2) (thread-yield!) (loop))
          (else #f))))))

(define (fiber-promise-fulfilled? p)
  (if (not (fiber-promise? p))
      (error "fiber-promise-fulfilled?: expected fiber-promise" p))
  (fx>= (%fxatom-load-acq (%fprom-state p)) 3))

(define (fiber-promise-channel p)
  (if (not (fiber-promise? p))
      (error "fiber-promise-channel: expected fiber-promise" p))
  (let ((lock (%fprom-lock p))
        (ch #f))
    (%spin-lock! lock)
    (set! ch (%fprom-done-ch p))
    (%spin-unlock! lock)
    (if ch
        ch
        (let ((fresh (make-fiber-channel 0))
              (done? #f))
          (if (fx>= (%fxatom-load-acq (%fprom-state p)) 3)
              (fiber-channel-close! fresh))
          (%spin-lock! lock)
          (let ((cur (%fprom-done-ch p)))
            (if cur
                (set! ch cur)
                (begin
                  (set! ch fresh)
                  (%fprom-done-ch-set! p fresh))))
          (set! done? (not (%fprom-mark-waiters! p)))
          (%spin-unlock! lock)
          (if done?
              (fiber-channel-close! ch))
          ch))))

(define (%fprom-complete! p new-state val)
  (let ((rc (%fprom-complete-fast-c! p new-state val)))
    (cond
      ((fx= rc 1) #t)
      ((fx= rc 0) #f)
      (else
       (let ((state (%fprom-state p))
             (lock (%fprom-lock p))
             (won? #f)
             (wfk #f)
             (ch #f)
             (sels '()))
         (%spin-lock! lock)
         (let loop ()
           (let ((s (%fxatom-load-acq state)))
             (cond
               ((or (fx= s 0) (fx= s 1))
                (if (fx= (%fxatom-cas-seq! state s 2) s)
                    (begin
                      (%fprom-val-set! p val)
                      (%fxatom-set-seq! state new-state)
                      (set! won? #t)
                      (set! wfk (%fprom-waiter-fk p))
                      (if wfk (%fprom-waiter-fk-set! p #f))
                      (set! ch (%fprom-done-ch p))
                      (set! sels (%fprom-sel-rx p))
                      (if (pair? sels) (%fprom-sel-rx-set! p '())))
                    (loop)))
               ((fx= s 2) (thread-yield!) (loop))
               (else #!void))))
         (%spin-unlock! lock)
         (if won?
             (begin
               (if wfk
                   (if (%fiber-k? wfk)
                       (begin
                         (%fk-val-set! wfk #t)
                         (%wake-fk! wfk))
                       (let ((c (%timed-entry-claim! wfk)))
                         (if (%fiber-k? c)
                             (begin
                               (%fk-val-set! c #t)
                               (%wake-fk! c))))))
               (if ch
                   (fiber-channel-close! ch))
               (let swake ((ss sels))
                 (if (pair? ss)
                     (begin
                       (%ch-sel-wake-entry! (car ss))
                       (swake (cdr ss)))))))
         won?)))))

(define (fiber-promise-deliver! p val)
  (if (not (fiber-promise? p))
      (error "fiber-promise-deliver!: expected fiber-promise" p))
  (%fprom-complete! p 3 val))

(define (fiber-promise-fail! p exc)
  (if (not (fiber-promise? p))
      (error "fiber-promise-fail!: expected fiber-promise" p))
  (%fprom-complete! p 4 exc))

(define (%fprom-park-on-sched! ctx raw-k p)
  (let* ((tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (lock (%fprom-lock p))
         (state (%fprom-state p))
         (parked? #f)
         (done? #f))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (%spin-lock! lock)
    (cond
      ((fx>= (%fxatom-load-acq state) 3)
       (set! done? #t))
      ((and (not (%fprom-waiter-fk p))
            (not (%fprom-done-ch p)))
       (if (%fprom-mark-waiters! p)
           (begin
             (%fprom-waiter-fk-set! p fk)
             (set! parked? #t))
           (set! done? #t)))
      (else #!void))
    (%spin-unlock! lock)
    (if parked?
        (%sched-switch-next! ctx)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k done?)))))

(define (%fprom-park-cont! raw-k p)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fprom-park-on-sched! ctx raw-k p)))

(define (fiber-promise-await p)
  (if (not (fiber-promise? p))
      (error "fiber-promise-await: expected fiber-promise" p))
  (let ((st (%fxatom-load-acq (%fprom-state p))))
    (if (fx< st 3)
        (begin
          (if (%worker-ctx? (%carrier-wctx))
              (let ((already-done? (##continuation-capture %fprom-park-cont! p)))
                (if (not already-done?)
                    (fiber-recv! (fiber-promise-channel p))))
              (fiber-recv! (fiber-promise-channel p)))
          (set! st (%fxatom-load-acq (%fprom-state p)))))
    (if (fx= st 3)
        (%fprom-val p)
        (raise (%fprom-val p)))))

(define (fiber-promise-try-await p #!optional (default #f))
  (if (not (fiber-promise? p))
      (error "fiber-promise-try-await: expected fiber-promise" p))
  (let ((st (%fxatom-load-acq (%fprom-state p))))
    (cond
      ((fx= st 3) (%fprom-val p))
      ((fx= st 4) (raise (%fprom-val p)))
      (else default))))

(define (%fprom-park-timeout-on-sched! ctx raw-k args)
  (let* ((p (car args))
         (info (cdr args))
         (tc (%get-tc))
         (fk (%alloc-fk! ctx raw-k tc #f))
         (entry (vector-ref info 0))
         (deadline (vector-ref info 1))
         (tbox (vector-ref info 2))
         (est (vector-ref entry 0))
         (lock (%fprom-lock p))
         (state (%fprom-state p))
         (parked? #f)
         (status 'fallback))
    (%nursery-flush! ctx)
    (if tc (%set-tc! #f))
    (vector-set! entry 1 fk)
    (%spin-lock! lock)
    (cond
      ((fx>= (%fxatom-load-acq state) 3)
       (set! status #t))
      ((and (not (%fprom-waiter-fk p))
            (not (%fprom-done-ch p)))
       (if (%fprom-mark-waiters! p)
           (begin
             (%fprom-waiter-fk-set! p entry)
             (set! parked? #t))
           (set! status #t)))
      (else #!void))
    (%spin-unlock! lock)
    (if (not parked?)
        (begin
          (%free-fk! ctx fk)
          (if tc (%set-tc! tc))
          (%return-oneshot! raw-k status))
        (let ((tn (%timer-schedule! (%wctx-sched ctx) deadline 'timed-entry entry)))
          (set-car! tbox tn)
          (let ((prev (%fxatom-cas-seq! est 0 1)))
            (if (fx= prev 0)
                (%sched-switch-next! ctx)
                (begin
                  (%timer-cancel! tn)
                  (set-car! tbox #f)
                  (if (not (fx= prev 3))
                      (begin
                        (%spin-lock! lock)
                        (if (eq? (%fprom-waiter-fk p) entry)
                            (%fprom-waiter-fk-set! p #f))
                        (%spin-unlock! lock)))
                  (%free-fk! ctx fk)
                  (if tc (%set-tc! tc))
                  (%return-oneshot! raw-k (fx= prev 3)))))))))

(define (%fprom-park-timeout-cont! raw-k p info)
  (let ((ctx (%current-wctx)))
    (##continuation-graft-no-winding
     (%wctx-sched-k ctx) %fprom-park-timeout-on-sched! ctx raw-k (cons p info))))

(define (fiber-promise-await-timeout p timeout-secs #!optional (timeout-val #f))
  (if (not (fiber-promise? p))
      (error "fiber-promise-await-timeout: expected fiber-promise" p))
  (if (or (not (real? timeout-secs)) (< timeout-secs 0))
      (error "fiber-promise-await-timeout: expected non-negative real timeout" timeout-secs))
  (let ((st (%fxatom-load-acq (%fprom-state p))))
    (cond
      ((fx= st 3) (%fprom-val p))
      ((fx= st 4) (raise (%fprom-val p)))
      ((= timeout-secs 0) timeout-val)
      ((%worker-ctx? (%carrier-wctx))
       (let* ((dl-us (%timer-deadline-us timeout-secs))
              (entry (vector (%make-fxatom 0) #f #f))
              (tbox (cons #f #f))
              (info (vector entry dl-us tbox))
              (res (##continuation-capture %fprom-park-timeout-cont! p info)))
         (if (car tbox)
             (begin
               (%timer-cancel! (car tbox))
               (set-car! tbox #f)))
         (cond
           ((eq? res #t)
            (let ((st2 (%fxatom-load-acq (%fprom-state p))))
              (if (fx= st2 3)
                  (%fprom-val p)
                  (raise (%fprom-val p)))))
           ((eq? res #f)
            (let ((lock (%fprom-lock p)))
              (%spin-lock! lock)
              (if (eq? (%fprom-waiter-fk p) entry)
                  (%fprom-waiter-fk-set! p #f))
              (%spin-unlock! lock))
            timeout-val)
           (else
            (let ((st2 (%fxatom-load-acq (%fprom-state p))))
              (cond
                ((fx= st2 3) (%fprom-val p))
                ((fx= st2 4) (raise (%fprom-val p)))
                (else
                 (let ((rem-us (fx- dl-us (%timer-now-us))))
                   (if (fx<= rem-us 0)
                       timeout-val
                       (let ((ch (fiber-promise-channel p)))
                         (fiber-select
                           (recv: ch (_)
                             (let ((st3 (%fxatom-load-acq (%fprom-state p))))
                               (if (fx= st3 3)
                                   (%fprom-val p)
                                   (raise (%fprom-val p)))))
                           (timeout: (* rem-us 1e-6) timeout-val))))))))))))
      (else
       (let ((ch (fiber-promise-channel p)))
         (fiber-select
           (recv: ch (_)
             (let ((st2 (%fxatom-load-acq (%fprom-state p))))
               (if (fx= st2 3)
                   (%fprom-val p)
                   (raise (%fprom-val p)))))
           (timeout: timeout-secs timeout-val)))))))
;;;============================================================================
